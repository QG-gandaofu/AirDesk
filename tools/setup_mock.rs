// Stubs for platform operations only. The PowerShell harness inserts the
// production Setup::new, tick and ble implementations.
#[derive(Default)]
pub struct WifiController {
    stops: usize,
    fail: bool,
}
impl WifiController {
    fn stop(&mut self) -> Result<(), ()> {
        self.stops += 1;
        if self.fail {
            return Err(());
        }
        Ok(())
    }
}
// Only replace the hardware I/O. The harness includes the real load/save code.
thread_local! {
    static FLASH: std::cell::RefCell<[u8;8192]> = std::cell::RefCell::new([255;8192]);
    static INTERRUPT: std::cell::Cell<bool> = std::cell::Cell::new(false);
}
struct FlashStorage;
impl FlashStorage {
    fn new() -> Self {
        Self
    }
    fn capacity(&self) -> usize {
        0x400000
    }
    fn read(&mut self, addr: u32, buf: &mut [u8]) -> Result<(), ()> {
        let start = (addr - 0x3fe000) as usize;
        FLASH.with(|data| buf.copy_from_slice(&data.borrow()[start..start + buf.len()]));
        Ok(())
    }
    fn erase(&mut self, addr: u32, end: u32) -> Result<(), ()> {
        assert!(SLOTS.contains(&addr) && end == addr + 4096);
        let start = (addr - 0x3fe000) as usize;
        FLASH.with(|data| data.borrow_mut()[start..start + 4096].fill(255));
        Ok(())
    }
    fn write(&mut self, addr: u32, buf: &[u8]) -> Result<(), ()> {
        let start = (addr - 0x3fe000) as usize;
        let cut = INTERRUPT.with(|v| v.replace(false));
        let len = if cut { buf.len() / 2 } else { buf.len() };
        FLASH.with(|data| data.borrow_mut()[start..start + len].copy_from_slice(&buf[..len]));
        if cut {
            Err(())
        } else {
            Ok(())
        }
    }
}
#[test]
fn calibration_restart_and_interrupted_write() {
    let boot = || Setup::new(0xdead42ef, [0; 12]);
    let mut node = boot();
    assert!(node.saved.is_none());
    let mut ctrl = WifiController::default();
    node.start(&mut ctrl);
    node.tick(&mut ctrl, 10, Some(setup::Mode::Local));
    let mut session = crate::calibration::Session::default();
    session.mode(0, 1);
    session
        .command("CAL START", 0, node.calibration(), |_| panic!())
        .unwrap();
    for sec in (0..=1200).step_by(5) {
        session.sample(sec, Some((260, 400)));
    }
    session
        .command("CAL BASE 230 500", 1200, node.calibration(), |c| {
            node.store_calibration(c)
        })
        .unwrap();
    let mut restored = boot();
    restored.tick(&mut ctrl, 60000, None);
    let cal = restored.calibration();
    assert_eq!((cal.home, cal.base, cal.rh_gain), (1, 30, Some(1250)));
    // Raw sample 26 °C, 40 %RH after reboot -> 23 °C, 50 %RH.
    assert_eq!(
        crate::protocol::climate(
            &[0x66, 0x66, 0x66, 0x66],
            cal.total(1) as f32 / 10.,
            cal.rh_gain
        ),
        Some((230, 500))
    );
    let updated = setup::Calibration { base: 20, ..cal };
    INTERRUPT.with(|v| v.set(true));
    assert!(!restored.store_calibration(updated));
    assert_eq!(restored.calibration(), cal);
    let mut after_cut = boot();
    after_cut.tick(&mut ctrl, 60000, None);
    assert_eq!(after_cut.calibration(), cal);
    assert!(after_cut.store_calibration(updated));
    assert_eq!(boot().calibration(), updated);
}
impl Setup {
    fn start(&mut self, _: &mut WifiController) {
        self.active = true;
    }
}
#[test]
fn handoff_only_after_stop() {
    let mut ctrl = WifiController::default();
    let mut node = Setup::new(0xdead42ef, [0; 12]);
    node.start(&mut ctrl);
    assert_eq!(node.name.as_str(), "Air-AD42EF");
    assert_eq!(node.key.len(), 12);
    assert_eq!(node.id, 0xdead42ef);
    node.tick(&mut ctrl, 59999, None);
    assert!(!node.sleeping && node.active && ctrl.stops == 0);
    ctrl.fail = true;
    node.tick(&mut ctrl, 60000, None);
    assert!(!node.sleeping && node.active && ctrl.stops == 1);
    ctrl.fail = false;
    node.tick(&mut ctrl, 64999, None);
    assert!(!node.sleeping && ctrl.stops == 1);
    node.tick(&mut ctrl, 65000, None);
    assert!(node.sleeping && !node.active && node.ble());
    node.tick(&mut ctrl, 300000, None);
    assert_eq!(ctrl.stops, 2);
    assert!(node.saved.is_none());
    let cal = setup::Calibration {
        home: 2,
        base: 19,
        ..Default::default()
    };
    assert!(node.store_calibration(cal));
    assert_eq!(Setup::new(42, [0; 12]).calibration(), cal);
}
#[test]
fn legacy_handoff_preserves_calibration() {
    let mut old = setup::form("ssid=air&password=abcdefgh&ble=1&broker=192.168.1.20").unwrap();
    old.cal = setup::Calibration {
        home: 4,
        base: 20,
        ..Default::default()
    };
    save(&old).unwrap();
    let mut ctrl = WifiController::default();
    let mut node = Setup::new(42, [0; 12]);
    node.start(&mut ctrl);
    node.tick(&mut ctrl, 60000, None);
    assert!(node.sleeping && node.ble());
    assert!(load().unwrap() == old);
    let mut node = Setup::new(42, [0; 12]);
    node.start(&mut ctrl);
    node.tick(&mut ctrl, 2030, Some(setup::Mode::Local));
    assert!(node.sleeping && !node.ble());
    let n = load().unwrap();
    assert_eq!(n.cal, old.cal);
    assert!(n.local && !n.ble && n.broker.is_none() && n.ssid().is_empty());
    assert_eq!(crate::thermal::mode(false, true), 0);
    assert_eq!(crate::thermal::mode(true, false), 1);
    assert_eq!(crate::thermal::mode(true, true), 2);
}
