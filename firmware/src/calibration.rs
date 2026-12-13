//! 一次手动启动的温湿度对照。命令只从 UART0 收取。
//! 温湿度采样与温差均为十分位，始终用未补偿的 HDC1080 读数计算。
use crate::setup::Calibration;
use core::fmt::Write;

type Sample = (i16, u16);
const COUNT: usize = 61; // 5 s 间隔，首尾相隔 5 min
const WARM: u64 = 1200;
const SESSION: u64 = 3600;

#[derive(Default)]
pub struct Session {
    mode: u8,
    since: u64,
    started: Option<u64>,
    last: u64,
    samples: heapless::Vec<Sample, COUNT>,
    raw: Option<Sample>,
}
impl Session {
    pub fn mode(&mut self, sec: u64, mode: u8) {
        if self.mode != mode {
            self.since = sec;
            self.mode = mode;
            self.raw = None;
            self.stop();
        }
        if self.started.is_some_and(|s| sec - s >= SESSION) {
            self.stop();
        }
    }
    fn stop(&mut self) {
        self.started = None;
        self.samples.clear();
    }
    pub fn sample(&mut self, sec: u64, raw: Option<Sample>) {
        self.raw = raw;
        if self.started.is_none() {
            return;
        }
        if sec != self.last + 5 || raw.is_none() {
            self.samples.clear();
        }
        self.last = sec;
        if let Some(r) = raw {
            if self.samples.is_full() {
                self.samples.remove(0);
            }
            let _ = self.samples.push(r);
        }
    }
    fn wait(&self, sec: u64) -> u64 {
        (self.since + WARM)
            .saturating_sub(sec)
            .max(((COUNT - self.samples.len()) * 5) as u64)
    }
    // 空气湿度波动不妨碍只校温度。参考湿度只有在湿度也稳定时才能填写。
    fn stable(&self, sec: u64) -> Option<(i16, u16, bool)> {
        if self.started.is_none() || self.wait(sec) > 0 || sec - self.last > 6 {
            return None;
        }
        let mut t: [i16; COUNT] = core::array::from_fn(|i| self.samples[i].0);
        let mut h: [u16; COUNT] = core::array::from_fn(|i| self.samples[i].1);
        t.sort_unstable();
        h.sort_unstable();
        if t[COUNT - 1] - t[0] > 3 {
            return None;
        }
        Some((t[COUNT / 2], h[COUNT / 2], h[COUNT - 1] - h[0] <= 20))
    }

    pub fn status(
        &self,
        out: &mut impl Write,
        id: u32,
        sec: u64,
        cal: Calibration,
    ) -> core::fmt::Result {
        let ready = self.stable(sec);
        let phase = if self.started.is_none() {
            "idle"
        } else if ready.is_some() {
            "ready"
        } else {
            "sampling"
        };
        let (t, h, rh_ok) = ready.unwrap_or_else(|| {
            let (t, h) = self.raw.unwrap_or((-999, 0));
            (t, h, false)
        });
        write!(
            out,
            "CAL,{id:08X},{},{phase},{},{t},{h},{},{},{},{},{}",
            self.mode,
            self.wait(sec),
            rh_ok as u8,
            cal.home,
            cal.base,
            cal.rh_gain.unwrap_or(i16::MIN),
            cal.total(self.mode) - cal.base
        )
    }
    // 只接受参考读数，网页不能直接指定偏差或覆盖其他模式。
    pub fn command(
        &mut self,
        line: &str,
        sec: u64,
        old: Calibration,
        store: impl FnOnce(Calibration) -> bool,
    ) -> Result<&'static str, &'static str> {
        match line {
            "CAL ?" => return Ok("status"),
            "CAL STOP" => {
                self.stop();
                return Ok("stopped");
            }
            "CAL START" => {
                if self.mode == 0 {
                    return Err("mode");
                }
                self.samples.clear();
                self.started = Some(sec);
                return Ok("started");
            }
            _ => {}
        }
        let mut fields = line.split(' ');
        if fields.next() != Some("CAL") {
            return Err("format");
        }
        let op = fields.next().ok_or("format")?;
        let reference = fields
            .next()
            .and_then(|s| s.parse::<i16>().ok())
            .ok_or("temp")?;
        let rh = fields.next().ok_or("format")?;
        if fields.next().is_some() || !matches!(op, "BASE" | "MODE") {
            return Err("format");
        }
        if !(-400..=850).contains(&reference) {
            return Err("temp");
        }
        let (t, h, rh_ok) = self.stable(sec).ok_or("unstable")?;
        let bias = t - reference;
        if !(-100..=150).contains(&bias) {
            return Err("range");
        }
        let mut next = old;
        if op == "BASE" {
            if old.home != 0 && old.home != self.mode {
                return Err("mode");
            }
            next.home = self.mode;
            next.base = bias;
            if rh != "-" {
                if !rh_ok {
                    return Err("rh_unstable");
                }
                let ref_h = rh
                    .parse::<i16>()
                    .ok()
                    .filter(|v| (1..=1000).contains(v))
                    .ok_or("rh")?;
                // 与 ESPHome 一样直接乘原始湿度，不再叠加温差换算。
                if h == 0 {
                    return Err("rh");
                }
                let gain = (i32::from(ref_h) * 1000 + i32::from(h) / 2) / i32::from(h);
                next.rh_gain = Some(i16::try_from(gain).map_err(|_| "rh")?);
            }
        } else {
            if old.home == 0 || old.home == self.mode || rh != "-" {
                return Err("mode");
            }
            next.delta[self.mode as usize - 1] = bias - old.base;
        }
        if !next.valid() {
            return Err("range");
        }
        if !store(next) {
            return Err("flash");
        }
        self.stop();
        Ok("saved")
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn ready(mode: u8) -> Session {
        let mut s = Session::default();
        s.mode(0, mode);
        assert_eq!(
            s.command("CAL START", 900, Calibration::default(), |_| panic!()),
            Ok("started")
        );
        for sec in (900..=1200).step_by(5) {
            s.sample(sec, Some((248, 321)));
        }
        s
    }
    #[test]
    fn no_automatic_writes() {
        let mut s = Session::default();
        s.mode(0, 1);
        for sec in (0..=1500).step_by(5) {
            s.sample(sec, Some((248, 321)));
        }
        assert!(s.stable(1500).is_none());
        assert!(s
            .command("CAL BASE 228 -", 1500, Default::default(), |_| panic!())
            .is_err());
        let mut s = ready(1);
        assert_eq!(s.mode, 1);
        let mut out = String::new();
        s.status(&mut out, 0xdead42ef, 1200, Default::default())
            .unwrap();
        assert_eq!(out, "CAL,DEAD42EF,1,ready,0,248,321,1,0,0,-32768,0");
        assert!(s.stable(1207).is_none());
        s.mode(1201, 2);
        assert!(s.stable(1201).is_none());
    }
    #[test]
    fn save_reference_then_mode() {
        let mut s = ready(3);
        let mut c = Calibration::default();
        assert_eq!(
            s.command("CAL BASE 228 350", 1200, c, |p| {
                c = p;
                true
            }),
            Ok("saved")
        );
        assert_eq!((c.home, c.base, c.rh_gain), (3, 20, Some(1090)));
        assert!(s
            .command("CAL BASE 228 350", 1201, c, |_| panic!())
            .is_err());
        ready(4)
            .command("CAL MODE 218 -", 1200, c, |p| {
                c = p;
                true
            })
            .unwrap();
        assert_eq!((c.total(3), c.total(4), c.total(1)), (20, 30, 20));
        ready(3)
            .command("CAL BASE 223 -", 1200, c, |p| {
                c = p;
                true
            })
            .unwrap();
        assert_eq!((c.base, c.total(4), c.rh_gain), (25, 35, Some(1090)));
        assert_eq!(
            ready(4).command("CAL BASE 218 -", 1200, c, |_| panic!()),
            Err("mode")
        );
    }
    #[test]
    fn dry_air_and_impossible_multipliers() {
        for h in [0, 1, 15, 400] {
            let mut s = ready(1);
            s.samples.fill((248, h));
            assert!(s
                .command("CAL BASE 228 1000", 1200, Default::default(), |_| panic!())
                .is_err());
        }
    }
    #[test]
    fn failed_save_and_invalid_data() {
        let mut s = ready(1);
        for bad in [
            "CAL BASE 97 -",
            "CAL BASE 223 999",
            "CAL MODE 228 -",
            "CAL BASE 221 NaN",
            "CAL BASE 221 - xxx",
        ] {
            assert!(s
                .command(bad, 1200, Default::default(), |_| panic!())
                .is_err());
        }
        assert_eq!(
            s.command("CAL BASE 228 -", 1200, Default::default(), |_| false),
            Err("flash")
        );
        assert!(s.stable(1200).is_some());
        s.sample(1205, Some((248, 365)));
        assert_eq!(
            s.command("CAL BASE 228 350", 1205, Default::default(), |_| panic!()),
            Err("rh_unstable")
        );
        assert!(s
            .command("CAL BASE 228 -", 1205, Default::default(), |_| true)
            .is_ok());
        let mut s = ready(3);
        s.sample(1205, Some((255, 320)));
        assert!(s.stable(1205).is_none());
        s.sample(1210, None);
        assert!(s.samples.is_empty());
        let mut s = ready(3);
        s.sample(1210, Some((248, 321)));
        assert_eq!(s.samples.len(), 1);
        let mut s = ready(4);
        s.mode(4500, 4);
        assert!(s.started.is_none());
    }
}
