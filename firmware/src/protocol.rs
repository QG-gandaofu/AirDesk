#[derive(Default, Debug)]
pub struct Reading {
    pub model: Option<u16>,
    pub climate: Option<(i16, u16)>, // tenths of a degree Celsius, tenths of %RH
    pub co2: Option<u16>,
    pub pm: Option<(u16, u16)>,
    pub voc: Option<u16>,
}

#[derive(Debug, PartialEq)]
pub struct Dust {
    pub model: u16,
    pub state: u8,
    pub pm25: u16,
    pub pm10: u16,
}
fn be(bytes: &[u8]) -> u16 {
    u16::from_be_bytes([bytes[0], bytes[1]])
}

// A prefixed device needs one more byte to obtain the checksum.
// Only accept short reads on explicit opt-in for unverified revisions.
pub fn dust(wire: &[u8], short: bool) -> Option<Dust> {
    let mut found = None;
    for offset in 0..=1 {
        let b = wire.get(offset..)?;
        if b.len() < 11 || b[0] != 0x16 || !matches!(b[2], 1 | 2 | 3 | 0x80) {
            continue;
        }
        if !short && (b.len() < 22 || b[1] != 22 || b[..22].iter().fold(0, |a, v| a ^ v) != 0) {
            continue;
        }
        let pm25 = be(&b[5..]);
        let pm10 = be(&b[7..]);
        if b[2] == 0x80 && (pm25 > pm10 || pm10 > 5000) {
            continue;
        }
        if found.is_some() {
            return None;
        }
        found = Some(Dust {
            model: if offset == 1 { 2005 } else { 2105 },
            state: b[2],
            pm25,
            pm10,
        });
    }
    found
}

pub fn co2(bytes: &[u8]) -> Option<u16> {
    bytes.windows(8).find_map(|b| {
        let ppm = be(&b[3..]);
        (b.starts_with(&[0x16, 5, 1])
            && b.iter().copied().fold(0u8, u8::wrapping_add) == 0
            && (1..=10000).contains(&ppm))
        .then_some(ppm)
    })
}

fn crc8(data: &[u8]) -> u8 {
    let mut c = 0xffu8;
    for b in data {
        c ^= b;
        for _ in 0..8 {
            c = (c << 1) ^ if c & 0x80 == 0 { 0 } else { 0x31 };
        }
    }
    c
}
pub fn voc(frame: &[u8; 6]) -> Option<u16> {
    (crc8(&frame[..2]) == frame[2] && crc8(&frame[3..5]) == frame[5]).then(|| be(&frame[3..]))
}

// Sensirion SGP30, set_absolute_humidity. 0 is the disable command.
// Limit compensation to non-condensing indoor conditions. Invalid data
// clears the previous correction instead of carrying a stale humidity.
pub fn absolute_command(climate: Option<(i16, u16)>) -> [u8; 5] {
    let mut word = 0u16;
    if let Some((t, h)) = climate {
        if (0..=500).contains(&t) && (1..1000).contains(&h) {
            let t = t as f32 / 10.;
            let x = 17.62 * t / (243.12 + t);
            #[cfg(test)]
            let sat = x.exp();
            #[cfg(not(test))]
            let sat = libm::expf(x);
            let ah = 216.7 * (h as f32 / 1000.) * 6.112 * sat / (273.15 + t);
            word = ((ah * 256. + 0.5) as u16).max(1);
        }
    }
    let [hi, lo] = word.to_be_bytes();
    [0x20, 0x61, hi, lo, crc8(&[hi, lo])]
}

// 相同水汽分压下，把板内湿度换算到参考温度。
fn humidity_at(raw: f32, rh: f32, t: f32) -> f32 {
    let sat = |x: f32| 17.27 * x / (237.3 + x);
    #[cfg(test)]
    let ratio = (sat(raw) - sat(t)).exp();
    #[cfg(not(test))]
    let ratio = libm::expf(sat(raw) - sat(t));
    rh * ratio
}

pub fn climate(frame: &[u8; 4], offset: f32, rh_gain: Option<i16>) -> Option<(i16, u16)> {
    if *frame == [0xff; 4] || *frame == [0; 4] {
        return None;
    }
    let raw = be(frame) as f32 * 165.0 / 65536.0 - 40.0;
    let t = raw - offset;
    let rh = be(&frame[2..]) as f32 * 100.0 / 65536.0;
    let corrected = match rh_gain {
        Some(gain) => rh * gain as f32 / 1000.,
        None => humidity_at(raw, rh, t),
    };
    Some((
        (t * 10.0 + if t < 0.0 { -0.5 } else { 0.5 }) as i16,
        (corrected.clamp(0.0, 100.0) * 10.0 + 0.5) as u16,
    ))
}

struct Field<T>(Option<T>);
impl<T: core::fmt::Display> core::fmt::Display for Field<T> {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        match &self.0 {
            Some(v) => v.fmt(f),
            None => f.write_str("-"),
        }
    }
}
impl Reading {
    pub fn packet(&self, out: &mut impl core::fmt::Write, id: u32, sec: u64) -> core::fmt::Result {
        write!(
            out,
            "AIR1,{:08X},{},{},{},{},{},{},{},{}",
            id,
            sec,
            Field(self.model),
            Field(self.climate.map(|v| v.0)),
            Field(self.climate.map(|v| v.1)),
            Field(self.co2),
            Field(self.pm.map(|v| v.0)),
            Field(self.pm.map(|v| v.1)),
            Field(self.voc)
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn layouts() {
        let mut b = [0u8; 23];
        b[..9].copy_from_slice(&[22, 22, 128, 0, 0, 0, 25, 0, 40]);
        b[21] = 0x80 ^ 25 ^ 40;
        assert_eq!(
            dust(&b, false),
            Some(Dust {
                model: 2105,
                state: 128,
                pm25: 25,
                pm10: 40
            })
        );
        b.rotate_right(1);
        b[0] = 0x51;
        assert_eq!(dust(&b, false).unwrap().model, 2005);
        assert!(dust(&b[..22], false).is_none());
        assert_eq!(dust(&b[..12], true).unwrap().pm25, 25);
        b[22] ^= 1;
        assert!(dust(&b, false).is_none());
        b[3] = 3;
        assert_eq!(dust(&b[..12], true).unwrap().state, 3);
        for n in 0..=23 {
            assert!(dust(&[0xff; 23][..n], false).is_none())
        }
    }
    #[test]
    fn cm_noise() {
        let mut b = [0x13, 0x16, 5, 1, 2, 0x58, 1, 0, 0x89];
        assert_eq!(co2(&b), Some(600));
        b[4] = 0;
        assert_eq!(co2(&b), None);
    }
    #[test]
    fn sensirion() {
        assert_eq!(crc8(&[0xbe, 0xef]), 0x92);
        assert_eq!(voc(&[0xbe, 0xef, 0x92, 0, 0, 0x81]), Some(0));
        assert_eq!(voc(&[0xbe, 0xef, 0x92, 0, 1, 0x81]), None);
    }
    #[test]
    fn compensation() {
        assert_eq!(climate(&[128, 0, 128, 0], 0.0, None), Some((425, 500)));
        let (t, h) = climate(&[128, 0, 128, 0], 4.0, None).unwrap();
        assert_eq!(t, 385);
        assert_eq!(h, 618);
        assert_eq!(climate(&[128, 0, 128, 0], 4., Some(1400)), Some((385, 700)));
        assert_eq!(climate(&[128, 0, 0, 1], 0., Some(1400)), Some((425, 0)));
        assert_eq!(
            climate(&[128, 0, 255, 254], 5., Some(1400)),
            Some((375, 1000))
        );
        assert!(climate(&[255; 4], 0., None).is_none());
    }
    #[test]
    fn absolute_humidity() {
        let zero = [0x20, 0x61, 0, 0, 0x81];
        assert_eq!(absolute_command(None), zero);
        for v in [(-1, 500), (501, 500), (200, 0), (200, 1000)] {
            assert_eq!(absolute_command(Some(v)), zero);
        }
        let cmd = absolute_command(Some((250, 500)));
        assert_eq!(&cmd[..4], &[0x20, 0x61, 0x0b, 0x7c]);
        assert_eq!(cmd[4], crc8(&cmd[2..4]));
    }
    #[test]
    fn packet() {
        let mut s = String::new();
        Reading {
            climate: Some((-15, 470)),
            voc: Some(0),
            ..Default::default()
        }
        .packet(&mut s, 0x1234, 12)
        .unwrap();
        assert_eq!(s, "AIR1,00001234,12,-,-15,470,-,-,-,0");
    }
}
