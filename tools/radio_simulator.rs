//! Publish synthetic readings with the firmware encoders. Never contact a LAN host.
#![allow(dead_code)]
mod beacon;
mod mqtt;
mod protocol;
mod setup;
use std::{
    io::{Read, Write},
    net::TcpStream,
    time::Duration,
};
fn main() {
    let id = 0xdead42ef;
    let sample = protocol::Reading {
        model: Some(2105),
        climate: Some((-15, 517)),
        co2: Some(1350),
        pm: Some((14, 18)),
        voc: Some(0),
    };
    println!("{:?}", &beacon::frame(&sample, id, 900)[7..]);
    let Some(port) = std::env::args().nth(1) else {
        return;
    };
    let body =
        "ssid=dummy&password=12345678&broker=192.168.1.1&port=1883&user=node&secret=local-test";
    let net=setup::form(body).unwrap();
    let mut stream = TcpStream::connect(("127.0.0.1", port.parse::<u16>().unwrap())).unwrap();
    stream
        .set_read_timeout(Some(Duration::from_secs(4)))
        .unwrap();
    stream
        .write_all(&mqtt::connect(id, net.broker.as_ref().unwrap()).unwrap())
        .unwrap();
    let mut reply = [0; 4];
    stream.read_exact(&mut reply).unwrap();
    assert_eq!(reply, [32, 2, 0, 0]);
    stream.write_all(&mqtt::online(id).unwrap()).unwrap();
    for sec in [900, 905] {
        if sec == 905 {
            std::thread::sleep(Duration::from_secs(5));
        }
        stream
            .write_all(&mqtt::state(id, sec, &sample).unwrap())
            .unwrap();
    }
    // Allow the loopback broker to consume the final QoS 0 payload before the will.
    std::thread::sleep(Duration::from_millis(300));
    // Drop TCP without MQTT DISCONNECT, so that the broker must send our Will.
}
