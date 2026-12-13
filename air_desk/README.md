# 清气 AirDesk 0.7.0 · Flutter 桌面版

固件 0.6 可通过 [本地串口网页](../tools/calibrate.html) 校准温湿度。AirDesk 显示和记录主板修正后的读数。

本应用直接读取 BRY88AB151K 的 AIR1 固件。Windows 和 macOS 共用同一套 Flutter / Dart 源码。仅在程序运行并收到数据时记录和提醒。新固件只用 BLE 传输读数。

## 连接方式

在右上角「连接与偏好」选择 Wi-Fi、蓝牙或 MQTT，每次使用一个数据来源。三种方式共用设备编号、趋势、提醒和 CSV。首次启动默认蓝牙，升级保留已保存的来源。使用 0.6 时请选蓝牙，开机约 1 分钟后开始广播。收到数据后记住设备号，需要换设备时可勾选重新搜索。

- 蓝牙仅适用于已启用 BLE 广播的设备，无需配对。请允许系统蓝牙权限。附近的人也能读取广播数据。
- MQTT 仅适用于已配置 Broker 的联网版。在 AirDesk 中填写 Broker 的局域网 IPv4、端口和订阅账号。默认订阅 airdesk/+/state，记住设备后会使用对应主题。密码仅保留在当前进程中。只支持可信局域网内的 MQTT 3.1.1 明文连接。
- Windows 版已通过真机 BLE 和 SQLite 内存记录测试。macOS 已在 GitHub Actions 构建 Intel 与 Apple Silicon 通用包，未验证 Mac 实机收包。完整项目中的 RADIO.md 记录了广播帧格式、旧版 MQTT 帧示例和测试方式。

## 托盘和超限提醒

- Windows 关闭窗口后留在托盘，单击图标恢复，右键可切换免打扰或退出。macOS 从菜单栏「清气」操作。窗口隐藏时继续记录，电脑休眠或应用退出时不记录。
- 右上角「连接与偏好」可设置每项阈值。黄色屏幕边框、系统通知和提示音可任意组合。默认只开声音，旧版保留声音设置。黄色边框显示在应用所在屏幕约 5 秒，不抢焦点。通知受操作系统权限和专注模式限制。
- 连续两条有效读数达到阈值时提醒一次，恢复后再次超限可再次提醒。免打扰会停用以上三种外部提醒，保留主界面标记和历史。退出免打扰不会补发此前提醒。
- 升级或卸载前请从托盘选择「退出」。Windows 安装包与便携版共用历史目录，不要同时运行两版。

## 使用

- Windows x64 解压完整的 AirDesk-Windows-x64.zip，再打开文件夹内的 AirDesk.exe。请保留旁边的 DLL 和 data 目录。用 `AirDesk.exe --self-test` 测试本机 SQLite 和 AIR1 解析，退出码 0 表示成功。
- 首屏自动搜索设备。打开后自动读取实机数据和本机历史。程序只兼容本项目对应固件或本机串口转接，不会从原厂或 ESPHome 固件获取数据。
- 旧版 Wi-Fi 模式在同一局域网每 5 秒用 IPv4 广播发送 AIR1? 到 UDP 48815，记住首个有效设备。若广播受限或有多块网卡，在“连接设置”填写 IP。要切换设备，勾选重新搜索或改地址。连续 16 秒未收到回包会清空实时值并重试。请在可信网络内使用，协议未加密或认证，不要向互联网开放端口。
- 单击指标卡，左侧读数与下方趋势图同步切换。悬停显示读数和时刻。时段为 30 分钟、6 小时、24 小时。横线表示没有有效数据。历史时间来自电脑。
- 右上角调节按钮可以选择浅色、深色或跟随系统，并设置提醒值。实测 CO₂、PM2.5、PM10、TVOC 连续两次达到阈值后变色并响一次系统提示音。默认值分别为 1000 ppm、35 µg/m³、75 µg/m³、500 ppb。声音受系统设置影响。上述数值仅为使用偏好，不用于医疗或合规判断。
- 右上角「导出 CSV」使用表格图标。选择保存位置后导出当前设备的全部历史，采用 UTF-8 BOM 和带时区的本地时间。设备离线时仍可导出已有记录。
- 顶部工具栏固定。窗口较宽时，主读数和六项指标并排，趋势图按剩余高度伸缩。小窗口可通过鼠标滚轮、触控板或滚动条查看下方内容。
- Windows 默认沿用个人目录下 AirDesk/history.sqlite3 和 settings.json，兼容旧版表结构。macOS 使用沙盒 HOME 下的 AirDesk 目录，通常在 ~/Library/Containers/dev.airdesk.airdesk/Data/AirDesk。旧 Python 版在 Mac 上的记录不会自动迁入沙盒。请勿让两版程序同时写入同一数据库。

## 从源码运行

用 Flutter stable 3.44.8 和 Dart 3.12.2 验证了 Windows 版本。Mac 需要带命令行工具的 Xcode 及 Flutter macOS 桌面环境，Windows 需要 Visual Studio 的使用 C++ 的桌面开发组件。先进入含 pubspec.yaml 的目录。

```sh
flutter pub get
flutter analyze
flutter test
flutter run -d macos
flutter build macos --release
```

macOS 输出为 build/macos/Build/Products/Release/airdesk.app，使用蓝牙时请允许蓝牙访问。工程已配置网络和用户所选文件读写权限，仅作本地临时签名，未使用 Developer ID 或公证。只有旧版局域网来源需要本地网络权限。

Windows 对应命令为 `flutter run -d windows` 和 `flutter build windows --release`。完整复制 build/windows/x64/runner/Release，目标机器需安装 Visual C++ x64 运行库或随应用提供对应的可再发行 DLL。

## 代码导览

- lib/main.dart 负责 Material 3 界面、指标联动、主题和导出入口。
- lib/graphics.dart 绘制矢量插画和带悬停提示的时间序列。
- lib/monitor.dart 负责 UDP、SQLite、数据校验、报警。lib/sources.dart 负责 BLE 和 MQTT。
- lib/settings.dart 编辑连接、阈值和外观。
- test/widget_test.dart 覆盖协议、回环、历史、导出和 UI。测试时需能临时绑定本机 127.0.0.1:48815。
- test/icon_tool.dart 用 Flutter Canvas 生成两端原生应用图标，按需用 `flutter test test/icon_tool.dart` 运行。
