//! Protocols shared by the ESP32 and host-side tests. No allocations or secret logging.
const OLD: &[u8; 8] = b"AIRD-W01";
const V2: &[u8; 8] = b"AIRD-W02";
const V3: &[u8; 8] = b"AIRD-W03";
const MAGIC: &[u8; 8] = b"AIRD-W04";
pub const SIZE: usize = 256;

#[derive(Clone, PartialEq, Eq)]
pub struct Broker {
    pub addr: [u8; 4],
    pub port: u16,
    user: [u8; 32],
    secret: [u8; 64],
}
impl Broker {
    pub fn username(&self) -> &str {
        text(&self.user)
    }
    pub fn password(&self) -> &str {
        text(&self.secret)
    }
    fn valid(&self) -> bool {
        let [a, b, _, _] = self.addr;
        let private = a == 10 || (a == 192 && b == 168) || (a == 172 && (16..=31).contains(&b));
        let field = |v: &[u8]| {
            let s = text(v);
            !s.chars().any(char::is_control) && v[s.len()..].iter().all(|&c| c == 0)
        };
        private
            && self.port != 0
            && field(&self.user)
            && field(&self.secret)
            && (!self.username().is_empty() || self.password().is_empty())
    }
}

pub const SERVER: [u8; 4] = [192, 168, 4, 1];
const CLIENT: [u8; 4] = [192, 168, 4, 2];

/// 温差单位为 0.1 °C，湿度倍率以千分之一为单位。home 为常用模式（1..6），0 表示尚未校准。
#[derive(Default, Clone, Copy, PartialEq, Eq, Debug)]
pub struct Calibration {
    pub home: u8,
    pub base: i16,
    pub rh_gain: Option<i16>,
    pub delta: [i16; 6],
}
impl Calibration {
    pub fn total(self, mode: u8) -> i16 {
        self.base
            + self
                .delta
                .get(mode.wrapping_sub(1) as usize)
                .copied()
                .unwrap_or(0)
    }
    pub fn valid(&self) -> bool {
        if self.home == 0 {
            return *self == Self::default();
        }
        self.home <= 6
            && self.delta[self.home as usize - 1] == 0
            && (-100..=150).contains(&self.base)
            && self.rh_gain.map_or(true, |h| (500..=2000).contains(&h))
            && self
                .delta
                .iter()
                .all(|&d| (-100..=150).contains(&(self.base as i32 + d as i32)))
    }
    fn encode(self, data: &mut [u8]) {
        data[0] = self.home;
        data[1..3].copy_from_slice(&self.base.to_le_bytes());
        data[3..5].copy_from_slice(&self.rh_gain.unwrap_or(i16::MIN).to_le_bytes());
        for (pair, d) in data[5..].chunks_exact_mut(2).zip(self.delta) {
            pair.copy_from_slice(&d.to_le_bytes());
        }
    }
    fn decode(data: &[u8]) -> Option<Self> {
        let word = |i: usize| i16::from_le_bytes([data[i], data[i + 1]]);
        let h = word(3);
        let value = Self {
            home: data[0],
            base: word(1),
            rh_gain: (h != i16::MIN).then_some(h),
            delta: core::array::from_fn(|i| word(5 + 2 * i)),
        };
        value.valid().then_some(value)
    }
}

#[derive(Clone, PartialEq, Eq)]
pub struct Network {
    pub cal: Calibration,
    name: [u8; 32],
    pub broker: Option<Broker>,
    pub local: bool,
    pub ble: bool,
    key: [u8; 64],
}

fn text(bytes: &[u8]) -> &str {
    let n = bytes.iter().position(|&c| c == 0).unwrap_or(bytes.len());
    core::str::from_utf8(&bytes[..n]).unwrap_or("")
}

impl Network {
    pub fn ssid(&self) -> &str {
        text(&self.name)
    }
    pub fn password(&self) -> &str {
        text(&self.key)
    }

    fn valid(&self) -> bool {
        let s = self.ssid();
        let p = self.password();
        if self.local && self.name == [0; 32] {
            return self.key == [0; 64] && self.broker.is_none();
        }
        !s.is_empty()
            && !s.chars().any(char::is_control)
            && (8..=63).contains(&p.len())
            && p.bytes().all(|c| (32..=126).contains(&c))
            && self.name[s.len()..].iter().all(|v| *v == 0)
            && self.key[p.len()..].iter().all(|v| *v == 0)
    }

    pub fn encode(&self, generation: u32) -> [u8; SIZE] {
        let mut data = [0; SIZE];
        data[..8].copy_from_slice(MAGIC);
        data[8..12].copy_from_slice(&generation.to_le_bytes());
        data[12..44].copy_from_slice(&self.name);
        data[44..108].copy_from_slice(&self.key);
        if let Some(b) = &self.broker {
            data[108..112].copy_from_slice(&b.addr);
            data[112..114].copy_from_slice(&b.port.to_le_bytes());
            data[114..146].copy_from_slice(&b.user);
            data[146..210].copy_from_slice(&b.secret);
        }
        data[210] = self.local as u8;
        data[211] = self.ble as u8;
        self.cal.encode(&mut data[212..229]);
        let crc = crc32(&data[..SIZE - 4]);
        data[SIZE - 4..].copy_from_slice(&crc.to_le_bytes());
        data
    }
}

fn crc32(data: &[u8]) -> u32 {
    let mut v = u32::MAX;
    for &b in data {
        v ^= b as u32;
        for _ in 0..8 {
            v = (v >> 1) ^ if v & 1 == 0 { 0 } else { 0xedb88320 };
        }
    }
    !v
}

pub fn decode(data: &[u8; SIZE]) -> Option<(u32, Network)> {
    let old = data.starts_with(OLD);
    let v2 = data.starts_with(V2);
    let end = if old {
        108
    } else if v2 {
        220
    } else {
        SIZE - 4
    };
    if (!old && !v2 && !data.starts_with(V3) && !data.starts_with(MAGIC))
        || (v2 && data[224..].iter().any(|&b| b != 255))
        || data[end..end + 4] != crc32(&data[..end]).to_le_bytes()
        || (old && data[112..].iter().any(|&b| b != 255))
    {
        return None;
    }
    let broker = if !old && data[108..112] != [0; 4] {
        let b = Broker {
            addr: data[108..112].try_into().ok()?,
            port: u16::from_le_bytes(data[112..114].try_into().ok()?),
            user: data[114..146].try_into().ok()?,
            secret: data[146..210].try_into().ok()?,
        };
        if !b.valid() {
            return None;
        }
        Some(b)
    } else {
        None
    };
    let current = !old && !v2;
    if current && (data[210] > 1 || data[211] > 1) {
        return None;
    }
    let n = Network {
        cal: if data.starts_with(MAGIC) {
            Calibration::decode(&data[212..229])?
        } else {
            Calibration::default()
        },
        local: current && data[210] != 0,
        ble: current && data[211] != 0,
        broker,
        name: data[12..44].try_into().ok()?,
        key: data[44..108].try_into().ok()?,
    };
    n.valid()
        .then_some((u32::from_le_bytes(data[8..12].try_into().ok()?), n))
}

pub fn latest(records: &[[u8; SIZE]; 2]) -> Option<(usize, u32, Network)> {
    records
        .iter()
        .enumerate()
        .filter_map(|(i, b)| decode(b).map(|(g, n)| (i, g, n)))
        .max_by_key(|v| v.1)
}

pub fn available(data: &[u8; SIZE]) -> bool {
    data.iter().all(|&b| b == 255)
        || data.starts_with(MAGIC)
        || data.starts_with(V3)
        || (data.starts_with(V2) && data[224..].iter().all(|&b| b == 255))
        || (data.starts_with(OLD) && data[112..].iter().all(|&b| b == 255))
}

#[cfg(not(feature = "portal"))]
fn unescape(src: &str, dest: &mut [u8]) -> Option<()> {
    let mut bytes = src.bytes();
    let mut at = 0;
    while let Some(c) = bytes.next() {
        let v = match c {
            b'+' => b' ',
            b'%' => {
                let high = (bytes.next()? as char).to_digit(16)?;
                let low = (bytes.next()? as char).to_digit(16)?;
                (high * 16 + low) as u8
            }
            _ => c,
        };
        if v == 0 {
            return None;
        }
        *dest.get_mut(at)? = v;
        at += 1;
    }
    Some(())
}

// Host-only fixtures for reading legacy configurations.
#[cfg(not(feature = "portal"))]
pub fn form(body: &str) -> Option<Network> {
    let mut result = Network {
        cal: Calibration::default(),
        local: false,
        ble: false,
        name: [0; 32],
        broker: None,
        key: [0; 64],
    };
    let mut host = [0; 15];
    let mut port = [0; 5];
    let mut b = Broker {
        addr: [0; 4],
        port: 1883,
        user: [0; 32],
        secret: [0; 64],
    };
    let mut seen = 0;
    for pair in body.split('&') {
        let (field, v) = pair.split_once('=')?;
        match field {
            "ssid" if seen & 1 == 0 => {
                unescape(v, &mut result.name)?;
                seen |= 1;
            }
            "password" if seen & 2 == 0 => {
                unescape(v, &mut result.key)?;
                seen |= 2;
            }
            "broker" if seen & 4 == 0 => {
                unescape(v, &mut host)?;
                seen |= 4;
            }
            "port" if seen & 8 == 0 => {
                unescape(v, &mut port)?;
                seen |= 8;
            }
            "user" if seen & 16 == 0 => {
                unescape(v, &mut b.user)?;
                seen |= 16;
            }
            "ble" if seen & 64 == 0 && v == "1" => {
                result.ble = true;
                seen |= 64;
            }
            "secret" if seen & 32 == 0 => {
                unescape(v, &mut b.secret)?;
                seen |= 32;
            }
            _ => return None,
        }
    }
    if host[0] != 0 {
        b.addr = core::str::from_utf8(&host)
            .ok()?
            .trim_end_matches('\0')
            .parse::<core::net::Ipv4Addr>()
            .ok()?
            .octets();
        if port[0] != 0 {
            b.port = text(&port).parse().ok()?;
        }
        if !b.valid() {
            return None;
        }
        result.broker = Some(b);
    } else if b.user[0] != 0 || b.secret[0] != 0 {
        return None;
    }
    (seen & 3 == 3 && result.valid()).then_some(result)
}

pub enum Mode {
    Local,
    LocalBle,
}

impl Mode {
    pub fn apply(self, saved: Option<&Network>) -> Network {
        // Never copy old router or broker credentials into a new record.
        Network {
            cal: saved.map(|n| n.cal).unwrap_or_default(),
            name: [0; 32],
            key: [0; 64],
            broker: None,
            local: true,
            ble: matches!(self, Self::LocalBle),
        }
    }
}

pub enum Request {
    Change(Mode),
    More,
    Page,
    Invalid,
    Missing,
}
pub fn request(bytes: &[u8]) -> Request {
    use Request::*;
    let Some(end) = bytes.windows(4).position(|v| v == b"\r\n\r\n") else {
        return More;
    };
    let Ok(head) = core::str::from_utf8(&bytes[..end]) else {
        return Invalid;
    };
    let mut lines = head.split("\r\n");
    let method = lines.next().unwrap_or("");
    let mut host = false;
    let mut length = None;
    let mut form_data = false;
    for line in lines {
        let Some((k, v)) = line.split_once(':') else {
            return Invalid;
        };
        let val = v.trim();
        if k.eq_ignore_ascii_case("Host") {
            if host || !matches!(val, "192.168.4.1" | "192.168.4.1:80") {
                return Invalid;
            }
            host = true;
        } else if k.eq_ignore_ascii_case("Origin") {
            if !matches!(val, "http://192.168.4.1" | "http://192.168.4.1:80") {
                return Invalid;
            }
        } else if k.eq_ignore_ascii_case("Content-Length") {
            if length.is_some() {
                return Invalid;
            }
            let Ok(n) = val.parse::<usize>() else {
                return Invalid;
            };
            if n > 720 {
                return Invalid;
            }
            length = Some(n);
        } else if k.eq_ignore_ascii_case("Content-Type") {
            form_data = val
                .split(';')
                .next()
                .unwrap_or("")
                .eq_ignore_ascii_case("application/x-www-form-urlencoded");
        } else if k.eq_ignore_ascii_case("Transfer-Encoding") {
            return Invalid;
        }
    }
    if !host {
        return Invalid;
    }
    if matches!(method, "GET / HTTP/1.1" | "GET / HTTP/1.0") {
        return Page;
    }
    let update = matches!(method, "POST /mode HTTP/1.1" | "POST /mode HTTP/1.0");
    if !update {
        return Missing;
    }
    let Some(n) = length else {
        return Invalid;
    };
    if !form_data {
        return Invalid;
    }
    let body = &bytes[end + 4..];
    if body.len() < n {
        return More;
    }
    if body.len() != n {
        return Invalid;
    }
    match body {
        b"mode=local" => Change(Mode::Local),
        b"mode=ble" => Change(Mode::LocalBle),
        _ => Invalid,
    }
}

// AP accepts a single station. Reply to DHCPDISCOVER / DHCPREQUEST by broadcast.
pub fn dhcp(input: &[u8], out: &mut [u8; 300]) -> bool {
    if input.len() < 240 || input[..3] != [1, 1, 6] || input[236..240] != [99, 130, 83, 99] {
        return false;
    }
    let mut options = &input[240..];
    let mut kind = 0;
    let mut wrong = false;
    while let Some((&tag, rest)) = options.split_first() {
        if tag == 255 {
            break;
        }
        if tag == 0 {
            options = rest;
            continue;
        }
        let Some((&len, data)) = rest.split_first() else {
            return false;
        };
        if data.len() < len as usize {
            return false;
        }
        let (v, next) = data.split_at(len as usize);
        options = next;
        match tag {
            53 if len == 1 => kind = v[0],
            54 if v != SERVER => return false,
            50 if v != CLIENT => wrong = true,
            _ => {}
        }
    }
    let ty = match kind {
        1 => 2,
        3 if wrong || (input[12..16] != [0; 4] && input[12..16] != CLIENT) => 6,
        3 => 5,
        _ => return false,
    };
    out.fill(0);
    out[..3].copy_from_slice(&[2, 1, 6]);
    out[4..8].copy_from_slice(&input[4..8]);
    out[10] = 128;
    if ty != 6 {
        out[16..20].copy_from_slice(&CLIENT);
    }
    out[20..24].copy_from_slice(&SERVER);
    out[28..34].copy_from_slice(&input[28..34]);
    out[236..240].copy_from_slice(&input[236..240]);
    out[240..245].copy_from_slice(&[53, 1, ty, 54, 4]);
    out[245..249].copy_from_slice(&SERVER);
    if ty == 6 {
        out[249] = 255;
    } else {
        out[249..261].copy_from_slice(&[51, 4, 0, 0, 2, 88, 1, 4, 255, 255, 255, 0]);
        out[261..263].copy_from_slice(&[3, 4]);
        out[263..267].copy_from_slice(&SERVER);
        out[267] = 255;
    }
    true
}

#[cfg(test)]
mod tests {
    use super::*;

    fn post(body: &str) -> String {
        format!("POST /mode HTTP/1.1\r\nHost: 192.168.4.1\r\nOrigin: http://192.168.4.1\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: {}\r\n\r\n{}",body.len(),body)
    }
    #[test]
    fn fragments_and_disabled_routes() {
        let msg = post("mode=ble");
        for i in 0..msg.len() {
            assert!(matches!(request(&msg.as_bytes()[..i]), Request::More));
        }
        assert!(matches!(
            request(msg.as_bytes()),
            Request::Change(Mode::LocalBle)
        ));
        assert!(matches!(
            request(msg.replace("/mode", "/join").as_bytes()),
            Request::Missing
        ));
        for body in ["mode=wifi", "mode=both", "mode=ble&cal=12"] {
            assert!(matches!(request(post(body).as_bytes()), Request::Invalid));
        }
        assert!(matches!(
            request(b"GET / HTTP/1.1\r\nHost: 192.168.4.1\r\n\r\n"),
            Request::Page
        ));
        assert!(matches!(
            request(
                msg.replace("http://192.168.4.1", "https://example.com")
                    .as_bytes()
            ),
            Request::Invalid
        ));
    }
    #[test]
    fn bounded() {
        for body in [
            "ssid=A&password=short",
            "ssid=a%00&password=password",
            "ssid=%FF&password=password",
            "ssid=abc%&password=password",
            "ssid=a&ssid=b&password=abcdefgh",
            "ssid=&password=abcdefgh",
            "ssid=123456789012345678901234567890123&password=abcdefgh",
        ] {
            assert!(form(body).is_none());
        }
        assert!(form(&format!(
            "ssid={}&password={}",
            "A".repeat(32),
            "b".repeat(63)
        ))
        .is_some());
        assert!(form(&format!("ssid=a&password={}", "b".repeat(64))).is_none());
    }
    #[test]
    fn two_slots() {
        let n = form("ssid=first&password=abcdefgh").unwrap();
        let other = form("ssid=second&password=abcdefgh").unwrap();
        let mut pair = [n.encode(1), other.encode(2)];
        assert_eq!(latest(&pair).unwrap().2.ssid(), "second");
        for i in 0..SIZE {
            pair[1][i] ^= 1;
            assert_eq!(latest(&pair).unwrap().2.ssid(), "first");
            pair[1][i] ^= 1;
        }
        assert!(available(&[255; SIZE]) && !available(&[0; SIZE]));
        assert_eq!(crc32(b"123456789"), 0xcbf43926);
    }
    #[test]
    fn broker_settings() {
        let v = "ssid=air&password=12345678&broker=192.168.1.3&port=1883&user=demo&secret=x%2By";
        let n = form(v).unwrap();
        let data = n.encode(5);
        let (_, m) = decode(&data).unwrap();
        assert!(m == n);
        assert_eq!(m.broker.unwrap().password(), "x+y");
        for bad in [
            "0.0.0.0",
            "1.1.1.1",
            "192.168.1.300",
            "10.1.1",
            "172.15.1.1",
        ] {
            assert!(form(&v.replace("192.168.1.3", bad)).is_none());
        }
        assert!(form(&v.replace("1883", "65536")).is_none());
        let mut old = [255; SIZE];
        old[..8].copy_from_slice(OLD);
        old[8..108].copy_from_slice(&data[8..108]);
        let check = crc32(&old[..108]);
        old[108..112].copy_from_slice(&check.to_le_bytes());
        let (_, back) = decode(&old).unwrap();
        assert_eq!(back.ssid(), "air");
        assert!(back.broker.is_none());
    }
    #[test]
    fn modes_and_migration() {
        let first = Mode::LocalBle.apply(None);
        assert!(first.ble && first.local);
        assert!(decode(&first.encode(8)).unwrap().1 == first);
        let bad = post("mode=local&cal=01");
        assert!(matches!(request(bad.as_bytes()), Request::Invalid));
        let n = form("ssid=air&password=12345678&broker=192.168.1.3&ble=1").unwrap();
        let mut old = n.encode(1);
        old[..8].copy_from_slice(V2);
        old[210..220].fill(0);
        let crc = crc32(&old[..220]);
        old[220..224].copy_from_slice(&crc.to_le_bytes());
        old[224..].fill(255);
        let (_, v2) = decode(&old).unwrap();
        assert!(!v2.local && !v2.ble && v2.broker.is_some());
        old[225] = 0;
        assert!(!available(&old) && decode(&old).is_none());
        let local = Mode::Local.apply(Some(&n));
        assert!(local.local && !local.ble && local.broker.is_none());
        assert!(local.ssid().is_empty() && local.password().is_empty());
    }
    #[test]
    fn calibration_roundtrip_and_rollback() {
        let mut n = Mode::LocalBle.apply(None);
        let mut v3 = n.encode(1);
        v3[..8].copy_from_slice(V3);
        v3[212..252].fill(0);
        let crc = crc32(&v3[..252]);
        v3[252..].copy_from_slice(&crc.to_le_bytes());
        assert_eq!(decode(&v3).unwrap().1.cal, Calibration::default());
        n.cal = Calibration {
            home: 2,
            base: 30,
            rh_gain: Some(1240),
            delta: [-2, 0, 4, 6, 8, 10],
        };
        let mut pair = [v3, n.encode(2)];
        assert_eq!(latest(&pair).unwrap().2.cal, n.cal);
        assert!(Mode::Local.apply(Some(&n)).cal == n.cal);
        pair[1][215] ^= 1;
        assert_eq!(latest(&pair).unwrap().2.cal, Calibration::default());
        n.cal.delta[0] = i16::MAX;
        assert!(decode(&n.encode(3)).is_none());
    }
    #[test]
    fn dhcp_sequence() {
        let mut b = [0u8; 300];
        let mut out = [0u8; 300];
        b[..3].copy_from_slice(&[1, 1, 6]);
        b[4..8].copy_from_slice(&[1, 2, 3, 4]);
        b[236..244].copy_from_slice(&[99, 130, 83, 99, 53, 1, 1, 255]);
        assert!(dhcp(&b, &mut out));
        assert_eq!(out[242], 2);
        assert_eq!(&out[16..20], &CLIENT);
        assert_eq!(&out[4..8], &b[4..8]);
        b[242] = 3;
        assert!(dhcp(&b, &mut out));
        assert_eq!(out[242], 5);
        b[243..250].copy_from_slice(&[50, 4, 192, 168, 4, 8, 255]);
        assert!(dhcp(&b, &mut out));
        assert_eq!(out[242], 6);
        assert!(!dhcp(&b[..246], &mut out));
        b[243] = 54;
        assert!(!dhcp(&b, &mut out));
    }
}
