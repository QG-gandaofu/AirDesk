//! Legacy non-connectable BLE advertisement. No GATT, pairing or scan response.
use crate::protocol::Reading;

pub fn frame(v: &Reading, id: u32, sec: u64) -> [u8; 31] {
    let mut a = [0u8; 31];
    // 0xFFFF is for testing, not a registered company ID.
    a[..9].copy_from_slice(&[2, 1, 6, 27, 255, 255, 255, b'A', b'1']);
    a[9] = match v.model {
        Some(2005) => 1,
        Some(2105) => 2,
        _ => 0,
    };
    a[10..14].copy_from_slice(&id.to_le_bytes());
    a[14..18].copy_from_slice(&(sec as u32).to_le_bytes());
    let values = [
        v.climate.map(|p| p.0 as u16).unwrap_or(0x8000),
        v.climate.map(|p| p.1).unwrap_or(0xffff),
        v.co2.unwrap_or(0xffff),
        v.pm.map(|p| p.0).unwrap_or(0xffff),
        v.pm.map(|p| p.1).unwrap_or(0xffff),
        v.voc.unwrap_or(0xffff),
    ];
    for (pair, x) in a[18..30].chunks_exact_mut(2).zip(values) {
        pair.copy_from_slice(&x.to_le_bytes());
    }
    let mut crc = 0u8;
    for byte in &a[7..30] {
        crc ^= byte;
        for _ in 0..8 {
            crc = (crc << 1) ^ if crc & 128 != 0 { 7 } else { 0 };
        }
    }
    a[30] = crc;
    a
}

#[cfg(feature = "beacon")]
pub mod radio {
    use embedded_io::Write;
    use esp_hal::{delay::Delay, time};
    use esp_wifi::ble::controller::BleConnector;

    fn command(hci: &mut BleConnector, op: u16, args: &[u8]) -> Result<(), u8> {
        let mut cmd = [0u8; 36];
        cmd[0] = 1;
        cmd[1..3].copy_from_slice(&op.to_le_bytes());
        cmd[3] = args.len() as u8;
        cmd[4..4 + args.len()].copy_from_slice(args);
        hci.write_all(&cmd[..4 + args.len()]).map_err(|_| 254u8)?;
        let start = time::now();
        let mut event = [0u8; 260];
        while (time::now() - start).to_millis() < 450 {
            let n = hci.next(&mut event).map_err(|_| 254u8)?;
            if n >= 7 && event[0] == 4 && event[1] == 14 && event[4..6] == op.to_le_bytes() {
                return if event[6] == 0 { Ok(()) } else { Err(event[6]) };
            }
            Delay::new().delay_millis(1);
        }
        Err(255)
    }
    pub fn advertise(hci: &mut BleConnector, first: bool, frame: [u8; 31]) -> Result<(), u8> {
        if first {
            command(hci, 0x0c03, &[])?;
            // 500 ms, ADV_NONCONN_IND, public address, channels 37-39.
            command(
                hci,
                0x2006,
                &[0x20, 3, 0x20, 3, 3, 0, 0, 0, 0, 0, 0, 0, 0, 7, 0],
            )?;
        }
        let mut data = [0; 32];
        data[0] = 31;
        data[1..].copy_from_slice(&frame);
        command(hci, 0x2008, &data)?;
        if first {
            command(hci, 0x200a, &[1])?;
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn example() {
        let values = Reading {
            climate: Some((-15, 517)),
            model: Some(2105),
            co2: Some(1350),
            pm: Some((14, 18)),
            voc: Some(0),
        };
        let a = frame(&values, 0xdead42ef, 900);
        assert_eq!(a[3] as usize + 4, a.len());
        assert_eq!(
            a[7..30],
            [
                65, 49, 2, 239, 66, 173, 222, 132, 3, 0, 0, 241, 255, 5, 2, 70, 5, 14, 0, 18, 0, 0,
                0
            ]
        );
        assert_eq!(
            frame(&Reading::default(), 1, 0)[18..30],
            [0, 128, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255]
        );
        println!("{:?}", &a[7..]);
    }
}
