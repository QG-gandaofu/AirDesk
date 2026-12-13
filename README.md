# 清气 AirDesk

为大金二代 **BRY88AB151K** 空气传感器模块制作的非官方项目。ESP32 直接驱动 0.96 英寸 OLED，电脑通过 BLE 广播接收 CO₂、PM2.5、PM10、TVOC、温度和相对湿度。无需蓝牙网关、Home Assistant 或云服务。

[下载发布包](https://github.com/QG-gandaofu/AirDesk/releases/latest) · [刷写与恢复](#刷写与恢复) · [上位机](air_desk/README.md) · [温湿度校准](CALIBRATION.md) · [广播格式](RADIO.md)

![清气桌面版，界面测试样本](docs/dashboard.png)

## 下载哪个文件

| 文件 | 用途 |
| --- | --- |
| AirDesk-0.7.0-Windows-x64-Setup.exe | Windows 10/11 x64 当前用户安装包 |
| AirDesk-Windows-x64.zip | Windows 免安装版，完整解压后运行 AirDesk.exe |
| AirDesk-macOS.dmg | Intel 与 Apple Silicon 通用安装镜像，打开后将应用拖入 Applications。构建状态见 [Actions](https://github.com/QG-gandaofu/AirDesk/actions) |
| AirNode-0.6-ESP32.zip | ESP32 应用、刷写检查脚本与校准网页。已经在用 0.6 的主板无需再刷 |
| SHA256SUMS.txt | 校验下载的发布文件 |

[固件接线与首次刷写](#刷写与恢复) · [托盘与提醒选项](air_desk/README.md#托盘和超限提醒)

桌面安装包不会刷写设备。打开应用后选择蓝牙并允许蓝牙访问。只有本项目的主板固件会发送对应的 BLE 数据，原厂或 ESPHome 固件不能直接配合使用。

## 硬件与接线

已验证二代 AB 主板、经典 ESP32-WROOM-32、4 MiB Flash、SSD1306 128×64 I²C 屏（0x3C）。固件兼容 PM2005 / PM2105 两种数据布局，实测为 2105 帧。不能仅凭银色或黑色外壳确认型号。一代 AA、其他主板和屏幕控制器未验证。

**先断电。甲醛接口只有 USB 外形，绝不能接电脑 USB。** 拔掉甲醛模块。不同转接板的接头方向可能相反，按 GPIO 实测，不按 USB 脚号猜测。

| 扩展口线束（测试板） | OLED |
| --- | --- |
| 绿色 TXD，GPIO5 | SDA |
| 橙色 RXD，GPIO18 | SCL |
| 红色 VCC，实测 5 V | 先经 3.3 V 稳压模块，再接 OLED VCC |
| 黑色 GND | GND，共地 |

SDA 和 SCL 上拉只能接 3.3 V。GPIO5 是启动绑带脚，上电时保持高电平。调试另用 **UART0**，3.3 V 电平串口的 TX 接主板 RX0（GPIO3），RX 接 TX0（GPIO1），共地，串口 VCC 不接。主板用原有电源。测试使用 DAPLink CDC，115200 8N1。

## 刷写与恢复

刷写可能导致无法启动或失去原厂功能。仅适用于下文核实过的布局。**应用镜像写入 0x10000，禁止写到 0x0、整片擦除或切到另一 OTA 槽。** 关闭串口监视器，用空目录解压 AirNode 发布包。以下命令使用 Python 3 和 esptool 4.9，在该目录执行。把 COM4 换成自己的端口，macOS 可使用 python3 和 /dev/cu.*。

1. 保持串口适配器连接，主板断电，短接已确认的 GPIO0（BOOT）与 GND，上电约 2 秒再松开。之后保持供电。以下命令不自动复位，若握手失败，重新进入 BOOT 后再执行。
2. 确认普通 ESP32、4 MiB、Secure Boot 和 Flash Encryption 均未启用。经典 ESP32 可用 espefuse 的只读 summary 核查 ABS_DONE_0、ABS_DONE_1 及 FLASH_CRYPT_CNT。无法确认时停止。读两份完整备份，妥善离线保管，**不要上传**。

```sh
python -m pip install "esptool==4.9.0" PyYAML
python -m esptool --chip esp32 --port COM4 --before no_reset --after no_reset flash_id
python -m espefuse --chip esp32 --port COM4 --before no_reset summary
python -m esptool --chip esp32 --port COM4 --before no_reset --after no_reset read_flash 0 0x400000 stock-a.bin
python -m esptool --chip esp32 --port COM4 --before no_reset --after no_reset read_flash 0 0x400000 stock-b.bin
python check_layout.py stock-a.bin stock-b.bin air-node.app.bin
```

3. 仅在两份备份逐字节相同、脚本报告 PASS 且安全状态已确认时继续。脚本离线检查分区表、启动记录、预留区与发布镜像摘要，提取 rollback-app.bin 供恢复。脚本只覆盖本项目测试过的原厂布局。已有其他固件、末尾设置区非空或检测不匹配时请人工核实，勿强行套用命令。
4. 写入唯一的应用镜像并验证。保留原厂引导、分区表、NVS 和另一镜像。0.6 应用 694,736 字节，覆盖 170 个扇区，末地址 0xB9FFF。

```sh
python -m esptool --chip esp32 --port COM4 --before no_reset --after no_reset write_flash 0x10000 air-node.app.bin
python -m esptool --chip esp32 --port COM4 --before no_reset --after no_reset verify_flash 0x10000 air-node.app.bin
```

5. 断开主板电源，完全解除 BOOT 短接，等约 10 秒再正常上电。若仍进入下载模式，排查串口 TX 反向供电。串口看到 OLED Some(60) 表示 0x3C 正常应答。
6. **恢复原应用**时重新进入 BOOT，只用该主板、该次备份生成的 rollback-app.bin 写回同一范围并验证，再正常上电。恢复应用不会清除末尾的项目设置。如分区或启动配置已改变，先停止并检查完整备份。

```sh
python -m esptool --chip esp32 --port COM4 --before no_reset --after no_reset write_flash 0x10000 rollback-app.bin
python -m esptool --chip esp32 --port COM4 --before no_reset --after no_reset verify_flash 0x10000 rollback-app.bin
```

## 首次启动

- 上电 60 秒内屏幕轮显配置热点与随机密码。默认不必操作，热点自动关闭后开始 BLE 广播。若要关闭广播，连接屏幕上的 Air-XXXXXX，浏览器访问 http://192.168.4.1/ 选择「仅 OLED」。重新上电可改回。Wi-Fi 仅用于配置。
- 电脑打开蓝牙，AirDesk 选择「蓝牙」，无需系统配对。读数每 5 秒更新，CO₂ 需要预热约 180 秒。连续 16 秒无新数据时显示离线。BLE 广播公开设备编号和读数，附近设备均可接收。
- 在「连接与偏好」设置阈值和提醒方式。连续两次超限后可同时显示黄色屏幕边框、系统通知及提示音。免打扰保留应用内标记和本机记录。关闭窗口后在托盘或菜单栏继续监测，选「退出」才停止。
- 温湿度校准使用 [本地网页](tools/calibrate.html) 和串口。下载后用 Chrome / Edge 打开，待主板稳定后输入同期参考值。修正参数保存在板上，断电后继续使用。
- 本项目不提供甲醛检测、OTA 或医疗及安全保障功能。Windows 包未签名，macOS 包未做 Apple 公证。请自行核对发布摘要。

## 开发与参考

Flutter 3.44.8，Windows 需 Visual Studio C++ 桌面工具，macOS 需 Xcode。进入 air_desk 后运行 `flutter pub get`、`flutter test` 和 `flutter build windows --release` 或 `flutter build macos --release`。安装包见 [构建说明](packaging/README.md)。

固件使用 Rust esp 工具链（测试版本 1.82.0.3）、rust-src、Xtensa GCC 与 cargo-espflash 3.2.0。项目根目录运行 `python firmware/build_image.py` 只生成应用文件。自行编译的镜像需重新核对摘要和实际覆盖范围。主机测试和协议参见 [RADIO.md](RADIO.md)。

参考 [AB 主板与 ESPHome](https://github.com/louliangsheng/daikin-air-sensor)、[接口记录](https://github.com/Van64-A/airm_daikin_ss006/tree/HEAD/esp32/airm_daikin_ab)、[甲醛口改装](https://github.com/kugooer/daikin-bry88ab151k-esphome)、[ESPHome PM2005/2105 驱动](https://github.com/esphome/esphome/blob/dev/esphome/components/pm2005/pm2005.cpp)。本项目与大金无隶属关系。
