use crate::protocol::Reading;
use core::fmt::Write;
use embedded_graphics::{
    mono_font::{ascii::FONT_8X13, MonoTextStyle},
    pixelcolor::BinaryColor,
    prelude::*,
    text::{Baseline, Text},
};
use heapless::String;

pub trait PanelBus {
    fn send(&mut self, addr: u8, data: &[u8]) -> bool;
}
pub use self::soft::Soft;
mod soft {
    use esp_hal::{
        delay::Delay,
        gpio::{GpioPin, Level, OutputOpenDrain as Od, Pull},
    };
    pub struct Soft {
        sda: Od<'static>,
        scl: Od<'static>,
    }
    fn tick() {
        Delay::new().delay_micros(4)
    }
    impl Soft {
        pub fn new(sda: GpioPin<5>, scl: GpioPin<18>) -> Self {
            Self {
                sda: Od::new(sda, Level::High, Pull::Up),
                scl: Od::new(scl, Level::High, Pull::Up),
            }
        }
        fn pulse(&mut self) -> Option<bool> {
            tick();
            self.scl.set_high();
            tick();
            // No clock stretching expected from the SSD1306. Abort on stuck SCL.
            let bit = self.scl.is_high().then(|| self.sda.is_high());
            self.scl.set_low();
            tick();
            bit
        }
        fn byte(&mut self, b: u8) -> Option<()> {
            for i in (0..8).rev() {
                if b & (1 << i) != 0 {
                    self.sda.set_high()
                } else {
                    self.sda.set_low()
                }
                self.pulse()?;
            }
            self.sda.set_high();
            (!self.pulse()?).then_some(())
        }
    }
    impl super::PanelBus for Soft {
        fn send(&mut self, addr: u8, data: &[u8]) -> bool {
            if self.scl.is_low() || self.sda.is_low() {
                return false;
            }
            self.sda.set_low();
            tick();
            self.scl.set_low();
            tick();
            let ok = self.byte(addr << 1).is_some() && data.iter().all(|v| self.byte(*v).is_some());
            self.sda.set_low();
            tick();
            self.scl.set_high();
            tick();
            self.sda.set_high();
            tick();
            ok
        }
    }
}
struct Frame([u8; 1024]);
impl OriginDimensions for Frame {
    fn size(&self) -> Size {
        Size::new(128, 64)
    }
}
impl DrawTarget for Frame {
    type Color = BinaryColor;
    type Error = core::convert::Infallible;
    fn draw_iter<I: IntoIterator<Item = Pixel<Self::Color>>>(
        &mut self,
        items: I,
    ) -> Result<(), Self::Error> {
        for Pixel(p, c) in items {
            if (0..128).contains(&p.x) && (0..64).contains(&p.y) && c.is_on() {
                self.0[(p.y / 8 * 128 + p.x) as usize] |= 1 << (p.y % 8);
            }
        }
        Ok(())
    }
}
impl Frame {
    fn line(&mut self, row: i32, s: &str) {
        let font = MonoTextStyle::new(&FONT_8X13, BinaryColor::On);
        let _ = Text::with_baseline(s, Point::new(0, row * 16), font, Baseline::Top).draw(self);
    }
}
fn val(v: Option<u16>) -> String<8> {
    let mut s = String::new();
    if let Some(v) = v {
        let _ = write!(s, "{}", v);
    } else {
        let _ = s.push_str("--");
    }
    s
}
#[derive(Default)]
pub struct Screen {
    addr: Option<u8>,
}
impl Screen {
    pub fn refresh(
        &mut self,
        bus: &mut impl PanelBus,
        v: &Reading,
        sec: u64,
        setup: &crate::portal::Setup,
    ) {
        let addr = match self.addr {
            Some(a) => a,
            None => {
                if sec % 10 != 0 {
                    return;
                }
                let init = [
                    0, 0xae, 0xd5, 0x80, 0xa8, 63, 0xd3, 0, 0x40, 0x8d, 0x14, 0x20, 0, 0xa1, 0xc8,
                    0xda, 0x12, 0x81, 0x66, 0xd9, 0xf1, 0xdb, 0x40, 0xa4, 0xa6, 0xaf,
                ];
                self.addr = [0x3c, 0x3d].into_iter().find(|a| bus.send(*a, &init));
                esp_println::println!("OLED {:?}", self.addr);
                let Some(a) = self.addr else { return };
                a
            }
        };
        let mut f = Frame([0; 1024]);
        let mut s = String::<32>::new();
        if let Some((t, h)) = v.climate {
            let _ = write!(
                s,
                "{}{}.{}C  {}.{}%RH",
                if t < 0 { "-" } else { "" },
                t.abs() / 10,
                t.abs() % 10,
                h / 10,
                h % 10
            );
        } else {
            let _ = s.push_str("--.-C   --.-%RH");
        }
        f.line(0, &s);
        s.clear();
        if sec < 180 {
            let _ = write!(s, "CO2  warm {}s", 180 - sec);
        } else {
            let _ = write!(s, "CO2  {} ppm", val(v.co2));
        }
        f.line(1, &s);
        s.clear();
        let _ = write!(s, "PM2.5 {} ug/m3", val(v.pm.map(|p| p.0)));
        f.line(2, &s);
        s.clear();
        match sec % 30 {
            4..=7 => {
                let _ = write!(s, "PM10 {} ug/m3", val(v.pm.map(|p| p.1)));
            }
            _ => {
                let _ = write!(s, "TVOC {} ppb", val(v.voc));
            }
        }
        f.line(3, &s);
        if setup.save_error && sec % 10 < 4 {
            f.0[768..].fill(0);
            f.line(3, "Save failed");
        } else if setup.active && sec % 20 < 14 {
            f = Frame([0; 1024]);
            s.clear();
            let _ = write!(s, "Setup {:08X}", setup.id);
            f.line(0, &s);
            f.line(1, &setup.name);
            s.clear();
            let _ = write!(s, "Key:{}", setup.key);
            f.line(2, &s);
            f.line(3, "192.168.4.1");
        }
        let mut block = [0x40; 17];
        if !bus.send(addr, &[0, 0x21, 0, 127, 0x22, 0, 7])
            || !f.0.chunks_exact(16).all(|chunk| {
                block[1..].copy_from_slice(chunk);
                bus.send(addr, &block)
            })
        {
            self.addr = None;
        }
    }
}
