import Cocoa
import CoreBluetooth
import UserNotifications
import FlutterMacOS

class MainFlutterWindow: NSWindow, UNUserNotificationCenterDelegate {
  private var desktop: FlutterMethodChannel?
  private var tray: NSStatusItem?
  private var quietItem: NSMenuItem?
  private var framePanel: NSPanel?
  private var hideFrame: DispatchWorkItem?
  private var quiet = false
  private var activity: NSObjectProtocol?

  private let scanner = AirScanner()
  private var ble: FlutterMethodChannel?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)
    self.minSize = NSSize(width: 440, height: 440)
    let work = (self.screen ?? NSScreen.main)?.visibleFrame.size ?? NSSize(width: 1144, height: 780)
    self.setContentSize(NSSize(width: min(1144, work.width), height: min(740, work.height - 40)))
    self.center()

    RegisterGeneratedPlugins(registry: flutterViewController)

    ble = FlutterMethodChannel(name: "airdesk/ble",
       binaryMessenger: flutterViewController.engine.binaryMessenger)
    ble?.setMethodCallHandler { [scanner = self.scanner] call, result in
      scanner.handle(call, result: result)
    }
    super.awakeFromNib()
    installDesktop(flutterViewController.engine.binaryMessenger)
  }

  private func installDesktop(_ messenger: FlutterBinaryMessenger) {
    activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep],
        reason: "Receive air sensor readings while the window is hidden")
    UNUserNotificationCenter.current().delegate = self
    let channel = FlutterMethodChannel(name: "airdesk/desktop", binaryMessenger: messenger)
    desktop = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { result(nil); return }
      switch call.method {
      case "quiet":
        self.quiet = (call.arguments as? Bool) ?? false
        self.quietItem?.state = self.quiet ? .on : .off
        if self.quiet {
          self.framePanel?.orderOut(nil)
          UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        }
      case "border": if !self.quiet { self.showFrame() }
      case "notify":
        if !self.quiet, let text = call.arguments as? String { self.notifyUser(text) }
      default: result(FlutterMethodNotImplemented); return
      }
      result(nil)
    }
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    tray = item
    item.button?.title = "清气"
    let menu = NSMenu()
    menu.addItem(withTitle: "显示清气", action: #selector(restoreDesk), keyEquivalent: "").target = self
    quietItem = menu.addItem(withTitle: "免打扰", action: #selector(toggleQuiet), keyEquivalent: "")
    quietItem?.target = self
    menu.addItem(.separator())
    menu.addItem(withTitle: "退出", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q").target = NSApp
    item.menu = menu
  }

  override func performClose(_ sender: Any?) {
    if tray == nil { super.performClose(sender) } else { orderOut(nil) }
  }

  @objc func restoreDesk() {
    NSApp.activate(ignoringOtherApps: true)
    if isMiniaturized { deminiaturize(nil) }
    makeKeyAndOrderFront(nil)
  }

  @objc private func toggleQuiet() {
    desktop?.invokeMethod("toggleQuiet", arguments: nil)
  }

  private func showFrame() {
    guard let area = (screen ?? NSScreen.main)?.frame else { return }
    hideFrame?.cancel()
    framePanel?.orderOut(nil)
    let panel = NSPanel(contentRect: area, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
    panel.backgroundColor = .clear
    panel.isOpaque = false
    panel.hasShadow = false
    panel.ignoresMouseEvents = true
    panel.hidesOnDeactivate = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    panel.level = .statusBar
    panel.contentView?.wantsLayer = true
    panel.contentView?.layer?.borderColor = NSColor.systemYellow.withAlphaComponent(0.85).cgColor
    panel.contentView?.layer?.borderWidth = 7
    panel.orderFrontRegardless()
    framePanel = panel
    let end = DispatchWorkItem { [weak panel] in panel?.orderOut(nil) }
    hideFrame = end
    DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: end)
  }

  private func notifyUser(_ text: String) {
    let center = UNUserNotificationCenter.current()
    center.requestAuthorization(options: [.alert]) { [weak self] allowed, _ in
      guard allowed else { return }
      DispatchQueue.main.async {
        guard let self = self, !self.quiet else { return }
        let content = UNMutableNotificationContent()
        content.title = "清气 · 空气指标超限"
        content.body = text
        center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
      }
    }
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                              withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
    done([.alert])
  }
}

// CoreBluetooth calls and Flutter method calls are serialized on the main queue.
private final class AirScanner: NSObject, CBCentralManagerDelegate {
  private var central: CBCentralManager?
  private var frames = [Data: Data]()
  private var enabled = false

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "stop":
      enabled = false
      if central?.state == .poweredOn { central?.stopScan() }
      frames.removeAll()
      result(nil)
    case "poll":
      enabled = true
      if central == nil {
        central = CBCentralManager(delegate: self, queue: nil)
      }
      guard let manager = central else { result([]); return }
      switch manager.state {
      case .poweredOn:
        scan(manager)
        let values = frames.values.map { FlutterStandardTypedData(bytes: $0) }
        frames.removeAll()
        result(values)
      case .unknown, .resetting: result([])
      default:
        result(FlutterError(code: "bluetooth", message: "Bluetooth unavailable", details: nil))
      }
    default: result(FlutterMethodNotImplemented)
    }
  }

  private func scan(_ manager: CBCentralManager) {
    if enabled && manager.state == .poweredOn && !manager.isScanning {
      manager.scanForPeripherals(withServices: nil,
        options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }
  }

  func centralManagerDidUpdateState(_ central: CBCentralManager) {
    frames.removeAll()
    scan(central)
  }

  func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                      advertisementData: [String: Any], rssi RSSI: NSNumber) {
    guard enabled,
          let data = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data,
          data.count == 26, data.starts(with: [0xff, 0xff, 65, 49]) else { return }
    let id = data.subdata(in: 5..<9)
    if frames.count < 32 || frames[id] != nil {
      frames[id] = data.subdata(in: 2..<26)
    }
  }
}
