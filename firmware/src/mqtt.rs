//! Minimal MQTT 3.1.1 publisher. No command topics, retained sensor data or TLS.
use crate::{protocol::Reading, setup::Broker};
use core::fmt::Write;
use heapless::{String, Vec};

type Packet = Vec<u8, 512>;
fn field(v: &mut Packet, s: &str) -> Option<()> {
    v.extend_from_slice(&(s.len() as u16).to_be_bytes()).ok()?;
    v.extend_from_slice(s.as_bytes()).ok()
}
fn wrap(op: u8, body: &Packet) -> Option<Packet> {
    let mut packet = Packet::new();
    packet.push(op).ok()?;
    let mut n = body.len();
    loop {
        let x = (n % 128) as u8;
        n /= 128;
        packet.push(if n > 0 { x | 128 } else { x }).ok()?;
        if n == 0 {
            break;
        }
    }
    packet.extend_from_slice(body).ok()?;
    Some(packet)
}
fn topic(id: u32, suffix: &str) -> String<40> {
    let mut t = String::new();
    write!(t, "airdesk/{id:08X}/{suffix}").unwrap();
    t
}
pub fn connect(id: u32, b: &Broker) -> Option<Packet> {
    let mut body = Packet::new();
    field(&mut body, "MQTT")?;
    let mut flags = 0x26; // clean session + retained QoS 0 Last Will
    if !b.username().is_empty() {
        flags |= 128;
    }
    if !b.password().is_empty() {
        flags |= 64;
    }
    body.extend_from_slice(&[4, flags, 0, 30]).ok()?;
    let mut client = String::<24>::new();
    write!(client, "air-node-{id:08X}").ok()?;
    field(&mut body, &client)?;
    field(&mut body, &topic(id, "status"))?;
    field(&mut body, "offline")?;
    if flags & 128 != 0 {
        field(&mut body, b.username())?;
    }
    if flags & 64 != 0 {
        field(&mut body, b.password())?;
    }
    wrap(0x10, &body)
}
fn publish(topic: &str, text: &str, retain: bool) -> Option<Packet> {
    let mut body = Packet::new();
    field(&mut body, topic)?;
    body.extend_from_slice(text.as_bytes()).ok()?;
    wrap(0x30 | retain as u8, &body)
}
pub fn online(id: u32) -> Option<Packet> {
    publish(&topic(id, "status"), "online", true)
}
struct Value(Option<u16>);
impl core::fmt::Display for Value {
    fn fmt(&self, f: &mut core::fmt::Formatter) -> core::fmt::Result {
        match self.0 {
            Some(x) => write!(f, "{x}"),
            None => f.write_str("null"),
        }
    }
}
fn decimal(v: Option<i32>) -> String<12> {
    let mut s = String::new();
    match v {
        None => s.push_str("null").unwrap(),
        Some(t) => write!(
            s,
            "{}{}.{}",
            if t < 0 { "-" } else { "" },
            t.abs() / 10,
            t.abs() % 10
        )
        .unwrap(),
    }
    s
}
pub fn state(id: u32, sec: u64, v: &Reading) -> Option<Packet> {
    let mut s = String::<256>::new();
    write!(&mut s,r#"{{"id":"{id:08X}","uptime":{sec},"model":{},"temperature":{},"humidity":{},"co2":{},"pm25":{},"pm10":{},"tvoc":{}}}"#,
        Value(v.model),decimal(v.climate.map(|p|p.0 as i32)),decimal(v.climate.map(|p|p.1 as i32)),
        Value(v.co2),Value(v.pm.map(|p|p.0)),Value(v.pm.map(|p|p.1)),Value(v.voc)).ok()?;
    publish(&topic(id, "state"), &s, false)
}

#[cfg(feature = "portal")]
pub mod client {
    use super::*;
    use esp_println::println;
    use smoltcp::{
        iface::Interface,
        socket::tcp::{Socket, State},
        wire::Ipv4Address,
    };
    #[derive(Default)]
    pub struct Link {
        phase: u8, // 0 waiting, 1 SYN, 2 CONNACK, 3 online
        ack: [u8; 4],
        used: usize,
        deadline: u64,
        port: u16,
    }
    impl Link {
        pub fn connected(&self) -> bool {
            self.phase == 3
        }
        pub fn reset(&mut self, s: &mut Socket, ms: u64) {
            s.abort();
            self.phase = 0;
            self.used = 0;
            self.deadline = ms + 10_000;
        }
        pub fn poll(
            &mut self,
            iface: &mut Interface,
            s: &mut Socket,
            b: &Broker,
            id: u32,
            ms: u64,
            v: &Reading,
        ) {
            if self.phase == 0 {
                if ms < self.deadline {
                    return;
                }
                self.port = self.port.wrapping_add(1);
                let local = 49152 + ((id as u16).wrapping_add(self.port) & 16383);
                if s.connect(
                    iface.context(),
                    (Ipv4Address::from_bytes(&b.addr), b.port),
                    local,
                )
                .is_err()
                {
                    self.reset(s, ms);
                    return;
                }
                self.phase = 1;
                self.deadline = ms + 12000;
                return;
            }
            if matches!(
                s.state(),
                State::Closed | State::CloseWait | State::TimeWait
            ) || (self.phase != 3 && ms >= self.deadline)
            {
                self.reset(s, ms);
                return;
            }
            if self.phase == 1 && s.can_send() {
                if !send(s, connect(id, b)) {
                    self.reset(s, ms);
                    return;
                }
                self.phase = 2;
            }
            if self.phase == 2 && s.can_recv() {
                self.used += s.recv_slice(&mut self.ack[self.used..]).unwrap_or(0);
                if self.used < 4 {
                    return;
                }
                if self.ack != [0x20, 2, 0, 0] {
                    println!("MQTT refused code {}", self.ack[3]);
                    self.reset(s, ms);
                    self.deadline = ms + 60000;
                    return;
                }
                if !send(s, online(id)) {
                    self.reset(s, ms);
                    return;
                }
                println!("MQTT online");
                self.phase = 3;
                self.deadline = ms;
            }
            if self.phase == 3 {
                if s.can_recv() {
                    self.reset(s, ms);
                    return;
                }
                if ms >= self.deadline {
                    if !send(s, state(id, ms / 1000, v)) {
                        self.reset(s, ms);
                        return;
                    }
                    self.deadline = ms + 5000;
                }
            }
        }
    }
    fn send(s: &mut Socket, packet: Option<Packet>) -> bool {
        packet.is_some_and(|p| s.send_slice(&p) == Ok(p.len()))
    }
}
