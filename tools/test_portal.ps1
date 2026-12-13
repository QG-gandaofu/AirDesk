# Reuse the exact Web implementation without linking the ESP32 radio on Windows.
$ErrorActionPreference = "Stop"
Push-Location (Split-Path $PSScriptRoot)
$originalCargoHome = $env:CARGO_HOME
try {
    if (Test-Path .cache/cargo) { $env:CARGO_HOME=(Resolve-Path .cache/cargo).Path }
    $d=".cache/portal-host"; New-Item -ItemType Directory -Path "$d/src" -Force | Out-Null
Copy-Item firmware/src/calibration.rs,firmware/src/thermal.rs,firmware/src/setup.* "$d/src" -Force
$src=Get-Content firmware/src/portal.rs -Raw
$web=$src.Substring(0,$src.IndexOf("use embedded_storage"))+$src.Substring($src.IndexOf("use heapless"),$src.IndexOf("const SLOTS")-$src.IndexOf("use heapless"))+$src.Substring($src.IndexOf("const SLOTS"),$src.IndexOf("pub struct Setup")-$src.IndexOf("const SLOTS"))
$web += $src.Substring($src.IndexOf("pub struct Setup"), $src.IndexOf("    pub fn start(")-$src.IndexOf("pub struct Setup")) + $src.Substring($src.IndexOf("    pub fn ble("))
$web += Get-Content tools/setup_mock.rs -Raw
Set-Content "$d/src/web.rs" -Value $web -Encoding utf8
@'
[package]
name="air-http-test"
version="0.1.0"
edition="2021"
[features]
beacon=[]
portal=[]
[dependencies]
libm="0.2"
heapless="0.8"
smoltcp={version="0.11",default-features=false,features=["std","medium-ethernet","medium-ip","proto-ipv4","socket-tcp","socket-udp"]}
'@ | Set-Content "$d/Cargo.toml" -Encoding utf8
Copy-Item tools/portal_loopback.rs "$d/src/lib.rs" -Force
    Copy-Item firmware/src/mqtt.rs,firmware/src/beacon.rs,firmware/src/protocol.rs "$d/src" -Force
    $mq=(Get-Content firmware/src/mqtt.rs -Raw).Replace('#[cfg(feature = "portal")]', '#[cfg(test)]').Replace('use esp_println::println;','')
    Set-Content "$d/src/mqtt.rs" -Value $mq -Encoding utf8
    Copy-Item tools/radio_simulator.rs "$d/src/main.rs" -Force
    cargo +esp test --manifest-path "$d/Cargo.toml" --lib --bin air-http-test
    if ($LASTEXITCODE -ne 0) {throw 'Firmware test failed'}
    cargo +esp build --manifest-path "$d/Cargo.toml" --bin air-http-test
    if ($LASTEXITCODE -ne 0) {throw 'Portal loopback test failed'}
} finally {
    $env:CARGO_HOME = $originalCargoHome
    Pop-Location
}
