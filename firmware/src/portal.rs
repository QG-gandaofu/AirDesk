use crate::setup::{self, Network, Request};
use core::fmt::Write;
use embedded_storage::nor_flash::{NorFlash, ReadNorFlash};
use esp_println::println;
use esp_storage::FlashStorage;
use esp_wifi::wifi::{AccessPointConfiguration, AuthMethod, Configuration, WifiController};
use heapless::String;
use smoltcp::{
    iface::{SocketHandle, SocketSet},
    socket::{tcp, udp},
    time::Duration,
    wire::Ipv4Address,
};

const SLOTS: [u32; 2] = [0x3fe000, 0x3ff000];
#[repr(align(4))]
struct Record([u8; setup::SIZE]);

fn records(flash: &mut FlashStorage) -> Option<[[u8; setup::SIZE]; 2]> {
    if flash.capacity() != 0x400000 {
        return None;
    }
    let mut result = [[0u8; setup::SIZE]; 2];
    for (i, addr) in SLOTS.into_iter().enumerate() {
        let mut r = Record([0; setup::SIZE]);
        flash.read(addr, &mut r.0).ok()?;
        result[i] = r.0;
    }
    Some(result)
}
fn load() -> Option<Network> {
    let mut f = FlashStorage::new();
    setup::latest(&records(&mut f)?).map(|(_, _, n)| n)
}
fn save(net: &Network) -> Option<()> {
    let mut f = FlashStorage::new();
    let slots = records(&mut f)?;
    let (index, generation) = match setup::latest(&slots) {
        Some((_, _, ref n)) if n == net => return Some(()),
        Some((i, g, _)) => (1 - i, g.checked_add(1)?),
        None => (slots.iter().position(setup::available)?, 1),
    };
    if !setup::available(&slots[index]) {
        return None;
    }
    let addr = SLOTS[index];
    // Only our fixed-size record can occupy this sector. Protect unrelated data.
    #[repr(align(4))]
    struct Chunk([u8; 128]);
    let mut chunk = Chunk([0; 128]);
    for offset in (0..4096).step_by(128) {
        f.read(addr + offset, &mut chunk.0).ok()?;
        let start = setup::SIZE.saturating_sub(offset as usize).min(128);
        if chunk.0[start..].iter().any(|&b| b != 255) {
            return None;
        }
    }
    let data = Record(net.encode(generation));
    f.erase(addr, addr + 4096).ok()?;
    f.write(addr, &data.0).ok()?;
    if records(&mut f)?[index] != data.0 {
        return None;
    }
    Some(())
}

const PAGE: &str = include_str!("setup.html");
const ACCEPTED:&str="<meta charset=utf-8><h2>已接收设置</h2><p>热点即将关闭。若 OLED 显示 Save failed，设备会保留上次设置，请重新上电后再试。</p>";
const BAD: &str = "<meta charset=utf-8><h2>无效模式</h2><a href='/'>重新选择</a>";

pub struct Web {
    dhcp: SocketHandle,
    http: SocketHandle,
    data: [u8; 2048],
    used: usize,
    connected: Option<u64>,
    pending: Option<(setup::Mode, u64)>,
}
impl Web {
    pub fn new<'a>(
        set: &mut SocketSet<'a>,
        rx: &'a mut [u8],
        tx: &'a mut [u8],
        rm: &'a mut [udp::PacketMetadata],
        tm: &'a mut [udp::PacketMetadata],
        dr: &'a mut [u8],
        dt: &'a mut [u8],
    ) -> Self {
        let mut server = udp::Socket::new(
            udp::PacketBuffer::new(rm, dr),
            udp::PacketBuffer::new(tm, dt),
        );
        server.bind(67).unwrap();
        let dhcp = set.add(server);
        let mut sock = tcp::Socket::new(tcp::SocketBuffer::new(rx), tcp::SocketBuffer::new(tx));
        sock.set_timeout(Some(Duration::from_secs(10)));
        let http = set.add(sock);
        Self {
            dhcp,
            http,
            data: [0; 2048],
            used: 0,
            connected: None,
            pending: None,
        }
    }
    pub fn poll(&mut self, set: &mut SocketSet, ms: u64) -> Option<setup::Mode> {
        let udp = set.get_mut::<udp::Socket>(self.dhcp);
        if let Ok((bytes, meta)) = udp.recv() {
            let mut reply = [0u8; 300];
            if meta.endpoint.port == 68 && setup::dhcp(bytes, &mut reply) {
                let _ = udp.send_slice(&reply, (Ipv4Address::BROADCAST, 68));
            }
        }
        let sock = set.get_mut::<tcp::Socket>(self.http);
        if let Some((_, until)) = &self.pending {
            if ms >= *until {
                sock.abort();
                self.connected = None;
                return self.pending.take().map(|v| v.0);
            }
            return None;
        }
        if !sock.is_open() {
            self.data[..self.used].fill(0);
            self.used = 0;
            self.connected = None;
            sock.abort();
            let _ = sock.listen(80);
            return None;
        }
        if sock.is_listening() {
            return None;
        }
        if ms.saturating_sub(*self.connected.get_or_insert(ms)) >= 8000 {
            sock.abort();
            self.connected = None;
            return None;
        }
        if !sock.may_send() {
            return None;
        }
        if !sock.can_recv() {
            if !sock.may_recv() {
                sock.close();
            }
            return None;
        }
        self.used += sock.recv_slice(&mut self.data[self.used..]).unwrap_or(0);
        let (status, body) = match setup::request(&self.data[..self.used]) {
            Request::More if self.used < self.data.len() => return None,
            Request::Page => ("200 OK", PAGE),
            Request::Change(mode) => {
                self.pending = Some((mode, ms + 2000));
                ("200 OK", ACCEPTED)
            }
            Request::Missing => ("404 Not Found", ""),
            _ => ("400 Bad Request", BAD),
        };
        self.data.fill(0);
        self.used = 0;
        let mut headers = String::<320>::new();
        let _=write!(headers,"HTTP/1.1 {status}\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {}\r\nCache-Control: no-store\r\nConnection: close\r\nX-Frame-Options: DENY\r\nContent-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; form-action 'self'\r\n\r\n",body.len());
        if sock.send_slice(headers.as_bytes()) != Ok(headers.len())
            || sock.send_slice(body.as_bytes()) != Ok(body.len())
        {
            self.pending = None;
            sock.abort();
        } else {
            sock.close();
        }
        None
    }
    pub fn pending(&self) -> bool {
        self.pending.is_some()
    }
}

pub struct Setup {
    pub id: u32,
    pub name: String<32>,
    pub key: String<12>,
    pub saved: Option<Network>,
    pub sleeping: bool,
    pub active: bool,
    pub save_error: bool,
    close_at: u64,
}
impl Setup {
    pub fn new(id: u32, entropy: [u8; 12]) -> Self {
        let mut name = String::new();
        let _ = write!(name, "Air-{:06X}", id & 0xffffff);
        let mut key = String::new();
        for byte in entropy {
            let _ = key.push(b"ABCDEFGHJKLMNPQRSTUVWXYZ23456789"[(byte & 31) as usize] as char);
        }
        let saved = load();
        Self {
            id,
            name,
            key,
            sleeping: false,
            saved,
            active: false,
            save_error: false,
            close_at: 60_000,
        }
    }

    pub fn start(&mut self, ctrl: &mut WifiController) {
        let config = Configuration::AccessPoint(AccessPointConfiguration {
            ssid: self.name.clone(),
            password: self.key.as_str().try_into().unwrap(),
            auth_method: AuthMethod::WPA2Personal,
            max_connections: 1,
            ..Default::default()
        });
        self.active = ctrl.set_configuration(&config).is_ok() && ctrl.start().is_ok();
        if !self.active {
            self.close_at = 0;
        }
        println!("WiFi setup active={}", self.active);
    }
    pub fn ble(&self) -> bool {
        self.saved.as_ref().map_or(true, |n| n.ble)
    }
    pub fn calibration(&self) -> setup::Calibration {
        self.saved.as_ref().map(|n| n.cal).unwrap_or_default()
    }
    pub fn store_calibration(&mut self, value: setup::Calibration) -> bool {
        if !value.valid() || !self.sleeping {
            return false;
        }
        let mode = if self.ble() {
            setup::Mode::LocalBle
        } else {
            setup::Mode::Local
        };
        let mut n = mode.apply(None);
        n.cal = value;
        if save(&n).is_none() {
            return false;
        }
        self.saved = Some(n);
        true
    }

    pub fn tick(&mut self, ctrl: &mut WifiController, ms: u64, submitted: Option<setup::Mode>) {
        if self.sleeping {
            return;
        }
        if let Some(mode) = submitted {
            let n = mode.apply(self.saved.as_ref());
            self.save_error = save(&n).is_none();
            if !self.save_error {
                self.saved = Some(n);
            }
            println!("Settings saved={}", !self.save_error);
        } else if ms < self.close_at {
            return;
        }
        // Only a successful stop allows BT initialization.
        if ctrl.stop().is_err() {
            self.close_at = ms + 5000;
            println!("WiFi stop failed");
            return;
        }
        self.active = false;
        self.sleeping = true;
        println!("WiFi off BLE={}", self.ble());
    }
}
