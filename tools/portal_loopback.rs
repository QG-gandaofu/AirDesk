#![cfg(test)]
use smoltcp::{
    iface::{Config, Interface, SocketSet},
    phy::{Loopback, Medium},
    socket::{tcp, udp},
    time::Instant,
    wire::{HardwareAddress, IpCidr, Ipv4Address},
};
mod calibration;
mod setup;
#[allow(dead_code)] // Host tests do not link the I2C driver.
mod thermal;
mod web;
#[test]
fn real_http() {
    let mut dev = Loopback::new(Medium::Ip);
    let mut iface = Interface::new(Config::new(HardwareAddress::Ip), &mut dev, Instant::ZERO);
    let addr = Ipv4Address::new(192, 168, 4, 1);
    iface.update_ip_addrs(|ips| ips.push(IpCidr::new(addr.into(), 24)).unwrap());
    let mut sockets = SocketSet::new(vec![]);
    let (mut rx, mut tx, mut dr, mut dt) = ([0; 2048], [0; 4096], [0; 1536], [0; 600]);
    let (mut rm, mut tm) = (
        [udp::PacketMetadata::EMPTY; 2],
        [udp::PacketMetadata::EMPTY; 2],
    );
    let mut server = web::Web::new(
        &mut sockets,
        &mut rx,
        &mut tx,
        &mut rm,
        &mut tm,
        &mut dr,
        &mut dt,
    );
    let mut ms = 0u64;
    let post_mode = |body: &str| {
        format!("POST /mode HTTP/1.1\r\nHost: 192.168.4.1\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: {}\r\n\r\n{body}",body.len())
    };
    let apply = post_mode("mode=ble");
    let bad = post_mode("mode=invalid");
    for (i,request) in ["GET / HTTP/1.1\r\nHost: 192.168.4.1\r\n\r\n",
       "POST /join HTTP/1.1\r\nHost: 192.168.4.1\r\nContent-Length: 0\r\n\r\n",
       "POST /join HTTP/1.1\r\nHost: 192.168.4.1\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: 28\r\n\r\nssid=local&password=test1234",&bad,&apply].iter().enumerate(){
        let mut c=tcp::Socket::new(tcp::SocketBuffer::new(vec![0;4096]),tcp::SocketBuffer::new(vec![0;2048]));
        c.connect(iface.context(),(addr,80),6001+i as u16).unwrap();
        let h=sockets.add(c);
        let mut result=vec![];
        let mut sent=0;
        let mut join=false;
        for _ in 0..600 {
            if let Some(mode)=server.poll(&mut sockets,ms) {
                assert_eq!(i,4);
                assert!(matches!(mode,setup::Mode::LocalBle));
                join=true;
            }
            if server.pending(){assert_eq!(i,4);}
            iface.poll(Instant::from_millis(ms as i64),&mut dev,&mut sockets);
            let sock=sockets.get_mut::<tcp::Socket>(h);
            if sock.can_send() && sent<request.len(){
                sent+=sock.send_slice(&request.as_bytes()[sent..request.len().min(sent+20)]).unwrap();
            }
            if sock.can_recv() {sock.recv(|b|{result.extend_from_slice(b);(b.len(),())}).unwrap();}
            if sock.state()==tcp::State::CloseWait {sock.close();}
            ms+=5;
        }
        let text=String::from_utf8(result).unwrap();
        assert!(text.starts_with(if i==1||i==2 {"HTTP/1.1 404"}else if i==3 {"HTTP/1.1 400"}else{"HTTP/1.1 200"}),"{i} {text}");
        let (header,body)=text.split_once("\r\n\r\n").unwrap();
        assert!(header.contains(&format!("Content-Length: {}",body.len())));
        if i==0{assert!(body.contains("action=\"/mode\""));}
        assert!(!body.contains("test1234"));
        assert_eq!(join,i==4);
        sockets.remove(h);
        assert!(!server.pending());
    }
}

mod mqtt;
mod protocol;

#[test]
fn mqtt_refusal_retry_and_disconnect() {
    let mut dev = Loopback::new(Medium::Ip);
    let mut iface = Interface::new(Config::new(HardwareAddress::Ip), &mut dev, Instant::ZERO);
    let addr = Ipv4Address::new(192, 168, 1, 20);
    iface.update_ip_addrs(|ips| ips.push(IpCidr::new(addr.into(), 24)).unwrap());
    let mut set = SocketSet::new(vec![]);
    let sock = || {
        tcp::Socket::new(
            tcp::SocketBuffer::new(vec![0; 1024]),
            tcp::SocketBuffer::new(vec![0; 1024]),
        )
    };
    let mut server = sock();
    server.listen(1883).unwrap();
    let srv = set.add(server);
    let node = set.add(sock());
    let body = "ssid=test&password=abcdefgh&broker=192.168.1.20";
    let n = setup::form(body).unwrap();
    let b = n.broker.unwrap();
    let mut link = mqtt::client::Link::default();
    let mut transmissions = vec![];
    let mut states = 0;
    let mut pending = None;
    let mut bytes = Vec::<u8>::new();
    for ms in (0u64..84_000).step_by(10) {
        iface.poll(Instant::from_millis(ms as i64), &mut dev, &mut set);
        link.poll(
            &mut iface,
            set.get_mut(node),
            &b,
            42,
            ms,
            &protocol::Reading::default(),
        );
        let s = set.get_mut::<tcp::Socket>(srv);
        if !s.is_open() {
            s.abort();
            s.listen(1883).unwrap();
        }
        if s.can_recv() {
            s.recv(|v| {
                bytes.extend_from_slice(v);
                (v.len(), ())
            })
            .unwrap();
            if bytes.starts_with(&[0x10]) {
                assert_eq!(&bytes[..], &mqtt::connect(42, &b).unwrap()[..]);
                transmissions.push(ms);
                s.send_slice(&[32, 2]).unwrap();
                pending = Some(ms + 150);
                bytes.clear();
            } else if bytes.windows(12).any(|w| w == b"\"tvoc\":null}") {
                assert!(link.connected());
                states += 1;
                assert!(transmissions.len() > 1);
                bytes.clear();
                if states == 2 {
                    s.abort();
                }
            }
        }
        if pending == Some(ms) {
            s.send_slice(&[0, if transmissions.len() == 1 { 5 } else { 0 }])
                .unwrap();
            pending = None;
        }
    }
    assert_eq!(transmissions.len(), 3);
    assert!(transmissions[1] - transmissions[0] >= 60000);
    assert!(transmissions[2] - transmissions[1] >= 15000);
    assert!(states >= 3);
}
