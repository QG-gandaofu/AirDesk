#![no_std]
#![no_main]
mod beacon;
mod calibration;
mod display;
mod portal;
mod protocol;
mod setup;
extern crate alloc;
mod sensors;
mod thermal;

use esp_hal::{
    delay::Delay,
    i2c::master::I2c,
    prelude::*,
    time,
    timer::timg::TimerGroup,
    uart::{Config as Serial, Uart},
};
use esp_println::println;
use heapless::String;
use smoltcp::{
    iface::{SocketSet, SocketStorage},
    socket::udp,
    time::Instant,
    wire::IpCidr,
};

#[panic_handler]
fn panic(info: &core::panic::PanicInfo) -> ! {
    println!("{}", info);
    loop {
        core::hint::spin_loop();
    }
}

#[entry]
fn main() -> ! {
    let mut config = esp_hal::Config::default();
    config.cpu_clock = CpuClock::max();
    let p = esp_hal::init(config);
    {
        // Bluetooth reserves the low 64 KiB of DRAM. Use the HAL's separate
        // uninitialized bank for the radio heap and leave room for the stack.
        esp_alloc::heap_allocator!(44 * 1024);
        const EXTRA: usize = 92 * 1024;
        #[link_section = ".dram2_uninit"]
        static mut RADIO: core::mem::MaybeUninit<[u8; EXTRA]> = core::mem::MaybeUninit::uninit();
        // SAFETY: this static has no other users and is registered once before radio init.
        unsafe {
            esp_alloc::HEAP.add_region(esp_alloc::HeapRegion::new(
                core::ptr::addr_of_mut!(RADIO).cast::<u8>(),
                EXTRA,
                esp_alloc::MemoryCapability::Internal.into(),
            ));
        }
    }
    let mac = esp_hal::efuse::Efuse::read_base_mac_address();
    let id = u32::from_be_bytes([mac[2], mac[3], mac[4], mac[5]]);
    let mut sensors = sensors::Sensors {
        air: I2c::new(p.I2C0, Default::default())
            .with_sda(p.GPIO19)
            .with_scl(p.GPIO21),
        dust: I2c::new(p.I2C1, Default::default())
            .with_sda(p.GPIO23)
            .with_scl(p.GPIO22),
        cm: Uart::new_with_config(
            p.UART1,
            Serial::default().baudrate(9600),
            p.GPIO16,
            p.GPIO17,
        )
        .unwrap(),
        values: Default::default(),
        raw: None,
        sgp_start: None,
        sgp_dust_bus: false,
        pm_length: 23,
        pm_started: false,
        pm_last: None,
        last_cm: None,
    };
    // DAPLink CDC, UART0 与原日志共用 115200 8N1。只在物理串口接受校准。
    let mut console = Uart::new_with_config(
        p.UART0,
        Serial::default().baudrate(115200),
        p.GPIO3,
        p.GPIO1,
    )
    .unwrap();
    let mut command = String::<48>::new();
    let mut overflow = false;
    let mut session = calibration::Session::default();
    let mut soft = display::Soft::new(p.GPIO5, p.GPIO18);
    let mut screen = display::Screen::default();

    let (rng, mut setup_state) = {
        let mut trng = esp_hal::rng::Trng::new(p.RNG, p.ADC1);
        let mut entropy = [0; 12];
        for byte in &mut entropy {
            Delay::new().delay_micros(100);
            *byte = trng.random() as u8;
        }
        (trng.downgrade(), portal::Setup::new(id, entropy))
    };
    let timers = TimerGroup::new(p.TIMG0);
    let mut watchdog = timers.wdt;
    watchdog.set_timeout(esp_hal::timer::timg::MwdtStage::Stage0, 15u64.secs());
    watchdog.enable();
    let init = esp_wifi::init(timers.timer0, rng, p.RADIO_CLK).unwrap();
    let (mut ap_iface, mut ap_device, mut ctrl) = esp_wifi::wifi::utils::create_network_interface(
        &init,
        p.WIFI,
        esp_wifi::wifi::WifiApDevice,
    )
    .unwrap();
    let (mut http_rx, mut http_tx, mut dhcp_rx, mut dhcp_tx) = (
        alloc::vec![0u8;2048],
        alloc::vec![0u8;4096],
        alloc::vec![0u8;1536],
        alloc::vec![0u8;600],
    );
    let (mut drm, mut dtm) = (
        [udp::PacketMetadata::EMPTY; 2],
        [udp::PacketMetadata::EMPTY; 2],
    );
    let mut ap_storage: [SocketStorage; 2] = Default::default();
    let mut ap_set = SocketSet::new(&mut ap_storage[..]);
    let mut web = {
        ap_iface.update_ip_addrs(|ips| {
            ips.push(IpCidr::new(
                smoltcp::wire::Ipv4Address::from_bytes(&setup::SERVER).into(),
                24,
            ))
            .unwrap();
        });
        setup_state.start(&mut ctrl);
        portal::Web::new(
            &mut ap_set,
            &mut http_rx,
            &mut http_tx,
            &mut drm,
            &mut dtm,
            &mut dhcp_rx,
            &mut dhcp_tx,
        )
    };
    println!("Air 0.6 {:08X} OLED 5/18", id);
    let mut bt = Some(p.BT);
    let mut ble = None;
    let (mut advertising, mut ble_next) = (false, 0);
    let mut packet = String::<112>::new();
    let mut next = 0;
    let start = time::now();
    loop {
        let ms = (time::now() - start).to_millis();
        let sec = ms / 1000;
        if ms >= next {
            next = (sec + 1) * 1000;
            let mode = thermal::mode(setup_state.sleeping, advertising);
            session.mode(sec, mode);
            let cal = setup_state.calibration();
            sensors.sample(sec, cal.total(mode) as f32 / 10., cal.rh_gain);
            if sec % 5 == 0 {
                session.sample(sec, sensors.raw);
            }
            packet.clear();
            sensors.values.packet(&mut packet, id, sec).unwrap();
            if sec % 5 == 0 {
                println!("{}", packet.as_str());
                if let Some(hci) = ble.as_mut().filter(|_| sec >= ble_next) {
                    match beacon::radio::advertise(
                        hci,
                        !advertising,
                        beacon::frame(&sensors.values, id, sec),
                    ) {
                        Ok(()) => {
                            if !advertising {
                                println!("BLE advertising");
                            }
                            advertising = true;
                        }
                        Err(status) => {
                            println!("BLE command error {}", status);
                            advertising = false;
                            ble_next = sec + 30;
                        }
                    }
                }
            }
            if sec % 2 == 0 {
                let bus = &mut soft;
                screen.refresh(bus, &sensors.values, sec, &setup_state);
            }
        }
        for _ in 0..64 {
            let Ok(b) = console.read_byte() else { break };
            if b == b'\n' {
                if !overflow && command.starts_with("CAL ") {
                    let result =
                        session.command(command.as_str(), sec, setup_state.calibration(), |c| {
                            setup_state.store_calibration(c)
                        });
                    match result {
                        Ok("status") => {}
                        Ok(s) => println!("CAL_OK,{}", s),
                        Err(e) => println!("CAL_ERR,{}", e),
                    }
                    let mut status = String::<112>::new();
                    if session
                        .status(&mut status, id, sec, setup_state.calibration())
                        .is_ok()
                    {
                        println!("{}", status.as_str());
                    }
                }
                command.clear();
                overflow = false;
            } else if b != b'\r' && (!b.is_ascii() || command.push(b as char).is_err()) {
                overflow = true;
            }
        }
        if !setup_state.sleeping {
            let submitted = if setup_state.active {
                ap_iface.poll(Instant::from_millis(ms as i64), &mut ap_device, &mut ap_set);
                web.poll(&mut ap_set, ms)
            } else {
                None
            };
            // A request accepted just before timeout may finish sending its response.
            if !web.pending() {
                setup_state.tick(&mut ctrl, ms, submitted);
            }
            if setup_state.sleeping && setup_state.ble() {
                if let Some(bt) = bt.take() {
                    ble = Some(esp_wifi::ble::controller::BleConnector::new(&init, bt));
                }
            }
        }
        watchdog.feed();
        Delay::new().delay_millis(5);
    }
}
