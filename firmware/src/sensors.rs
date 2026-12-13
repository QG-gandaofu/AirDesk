use crate::protocol::{self, Reading};
use esp_hal::{delay::Delay, i2c::master::I2c, uart::Uart, Blocking};
use esp_println::println;
type Bus = I2c<'static, Blocking>;

pub struct Sensors {
    pub air: Bus,
    pub dust: Bus,
    pub cm: Uart<'static, Blocking>,
    pub values: Reading,
    pub raw: Option<(i16, u16)>,
    pub sgp_start: Option<u64>,
    pub sgp_dust_bus: bool,
    pub pm_length: usize,
    pub pm_last: Option<u64>,
    pub pm_started: bool,
    pub last_cm: Option<u64>,
}
impl Sensors {
    fn sgp(&mut self, sec: u64) -> Option<u16> {
        if self.sgp_start.is_none() {
            if sec % 10 != 0 {
                return None;
            }
            let start = &[0x20, 3];
            if self.air.write(0x58, start).is_ok() {
                self.sgp_dust_bus = false;
            } else if self.dust.write(0x58, start).is_ok() {
                self.sgp_dust_bus = true;
            } else {
                return None;
            }
            println!(
                "SGP30 on {}",
                if self.sgp_dust_bus { "23/22" } else { "19/21" }
            );
            self.sgp_start = Some(sec);
            return None;
        }
        let bus = if self.sgp_dust_bus {
            &mut self.dust
        } else {
            &mut self.air
        };
        let mut data = [0; 6];
        let ok = bus.write(0x58, &[0x20, 8]).is_ok() && {
            Delay::new().delay_millis(13);
            bus.read(0x58, &mut data).is_ok()
        };
        if !ok {
            self.sgp_start = None;
            return None;
        }
        if sec - self.sgp_start? <= 15 {
            return None;
        }
        protocol::voc(&data)
    }
    fn particles(&mut self, sec: u64) {
        if !self.pm_started && sec % 10 == 0 {
            // Continuous sampling, parameter 0xffff. Never issue calibration commands.
            self.pm_started = self
                .dust
                .write(0x28, &[22, 7, 3, 255, 255, 0, 22 ^ 7 ^ 3])
                .is_ok();
            return;
        }
        if self.pm_last.is_some_and(|s| sec - s > 45) {
            self.values.pm = None;
        }
        let mut data = [0u8; 23];
        let b = &mut data[..self.pm_length];
        let frame = self
            .dust
            .read(0x28, b)
            .ok()
            .and_then(|_| protocol::dust(b, false));
        if let Some(p) = frame {
            self.pm_length = if p.model == 2005 { 23 } else { 22 };
            self.values.model = Some(p.model);
            match p.state {
                128 => {
                    self.pm_last = Some(sec);
                    self.values.pm = Some((p.pm25, p.pm10));
                }
                3 => {}
                _ => {
                    self.values.pm = None;
                    self.pm_started = false;
                }
            }
        } else {
            self.pm_length = 45 - self.pm_length;
            if sec % 15 == 1 {
                println!("PM rejected or offline {:02x?}", b);
            }
        }
    }
    pub fn sample(&mut self, sec: u64, offset: f32, rh_gain: Option<i16>) {
        self.values.voc = self.sgp(sec);
        self.particles(sec);
        if sec % 5 != 0 {
            return;
        }
        let delay = Delay::new();
        // Query and do other conversions while waiting for the 9600 baud reply.
        for _ in 0..128 {
            if self.cm.read_byte().is_err() {
                break;
            }
        }
        let _ = self.cm.write_bytes(&[0x11, 1, 1, 0xed]);
        let mut th = [0u8; 4];
        self.values.climate = None;
        self.raw = None;
        if self.air.write(0x40, &[2, 0x10, 0]).is_ok() {
            delay.delay_millis(2);
            if self.air.write(0x40, &[0]).is_ok() {
                delay.delay_millis(20);
                if self.air.read(0x40, &mut th).is_ok() {
                    self.raw = protocol::climate(&th, 0., None);
                    self.values.climate = protocol::climate(&th, offset, rh_gain);
                }
            }
        }
        // IAQ init and measurement have both finished before this transfer.
        if crate::thermal::SGP30_HUMIDITY && self.sgp_start.is_some_and(|s| sec > s) {
            let cmd = protocol::absolute_command(self.values.climate);
            let sgp = if self.sgp_dust_bus {
                &mut self.dust
            } else {
                &mut self.air
            };
            if sgp.write(0x58, &cmd).is_ok() {
                delay.delay_millis(10);
            } else {
                println!("SGP30 AH write failed");
            }
        }
        let mut data = [0u8; 32];
        let mut n = 0;
        for _ in 0..40 {
            delay.delay_millis(5);
            while n < data.len() {
                if let Ok(b) = self.cm.read_byte() {
                    data[n] = b;
                    n += 1
                } else {
                    break;
                }
            }
            if let Some(ppm) = protocol::co2(&data[..n]) {
                if sec >= 180 {
                    self.values.co2 = Some(ppm);
                    self.last_cm = Some(sec);
                }
                break;
            }
        }
        if self.last_cm.is_some_and(|s| sec - s >= 10) {
            self.values.co2 = None
        }
    }
}
