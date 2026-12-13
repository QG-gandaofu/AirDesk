# AirDesk 0.6.1 · BLE 广播

[综合固件设置与验收](AIRNODE.md) · [温湿度对照](CALIBRATION.md)

只构建 air-node.app.bin。开机的配置热点关闭后才初始化蓝牙。主板不再连接路由器。

## 蓝牙

首次使用默认开启 BLE。电脑在「连接与偏好」选「蓝牙」，系统有提示时允许蓝牙访问。无需添加系统配对或网关。Windows 使用 WinRT 被动监听，macOS 使用 CoreBluetooth。切换来源或关闭应用时停止扫描。若附近有多块，应用会记住首个有效编号，换设备可在设置中重新搜索。非连接广播仅提供读数，没有写入控制或蓝牙配网。

**隐私**　启用 BLE 后，附近可接收设备可以读取固定编号和空气数据。广播没有认证，CRC 只能检查传输错误。没有 Wi-Fi 名称、密码或 MQTT 凭据。在设置热点改选不带 BLE 的模式即可关闭广播。0xFFFF 是本项目自测用的厂商字段，非正式分配的厂商号。

**帧格式**　广播间隔参数 500 ms，每 5 秒更新一次。31 字节传统广播包含 Flags 和厂商数据。去掉厂商号 0xFFFF 后剩余 24 字节，整数均为小端。电脑对同一设备同一启动秒数的重复广播去重。连续 16 秒没有新数据则显示离线。

| 字节 | 值 |
|---|---|
| 0–1 | ASCII A1 |
| 2 | 0 未知、1 对应 2005 帧、2 对应 2105 帧 |
| 3–6、7–10 | 设备编号、启动秒数，各 u32 |
| 11–12 | 温度 × 10，i16，缺失 0x8000 |
| 13–22 | 相对湿度 × 10、CO₂、PM2.5、PM10、TVOC，各 u16，缺失 0xFFFF |
| 23 | 对前 23 字节计算 CRC-8，初值 0，多项式 0x07，非反射 |

## 旧版 MQTT 接收兼容

0.6 主板不再发布 MQTT。上位机保留旧设备订阅功能。只用于可信局域网，未启用 TLS。旧设备每 5 秒发布到 `airdesk/<8位大写十六进制编号>/state`，QoS 0、不保留。JSON 缺失值为 null，温度为 °C，湿度为 %RH，CO₂ 为 ppm，PM 为 µg/m³，TVOC 为 ppb。以下是模拟样本。

```json
{"id":"DEAD42EF","uptime":900,"model":2105,"temperature":-1.5,"humidity":51.7,"co2":1350,"pm25":14,"pm10":18,"tvoc":0}
```

`airdesk/<编号>/status` 保留 online，断线遗嘱为 offline。AirDesk 依据新的 state 判断实时性，丢弃保留的旧数据。关掉电脑后设备可以继续发布，但不会在本地补录之前的历史。需要全天记录时由常开的订阅端保存。

## 构建和验证

在项目根目录执行以下命令。构建不访问主板，依赖 Rust esp 工具链和 cargo-espflash。

```powershell
python firmware/build_image.py
```

复测使用临时 Aedes Broker 和模拟数据。仅监听 127.0.0.1 的随机端口，测试结束自动退出。首次需要安装测试依赖和 Flutter 包。Windows 上执行如下命令。

```powershell
./tools/test_portal.ps1
npm.cmd install --prefix .cache/mqtt-lab --ignore-scripts --no-audit --no-fund aedes@0.51.3
Set-Location air_desk
flutter pub get
flutter analyze
flutter test test/widget_test.dart test/radio_test.dart test/broker_loopback.dart
```

蓝牙实机测试请在 CO₂ 预热完成后执行 `AirDesk.exe --ble-test 设备编号`，编号为屏幕显示的 8 位十六进制。30 秒内收到指定设备的广播并在内存数据库中找到至少两条启动时间不同、六项读数都有效的记录时退出码为 0，超时为 4。该检查不保存用户设置。macOS 仍需实机构建和测试。
