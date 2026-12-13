pub const SGP30_HUMIDITY: bool = false;

// 保留 W04 的模式编号。热点期间不允许开始校准。
pub fn mode(wifi_off: bool, advertising: bool) -> u8 {
    if !wifi_off {
        0
    } else if advertising {
        2
    } else {
        1
    }
}
