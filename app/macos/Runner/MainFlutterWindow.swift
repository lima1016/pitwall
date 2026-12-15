import Cocoa
import Darwin
import FlutterMacOS
import UniformTypeIdentifiers
import UserNotifications

// macOS 창과 런너 채널 (DESIGN.md 3장 "런너 채널"). Windows 런너 desktop_channel.cpp와 같은 메서드를 연다.
// macOS는 기본 제목 표시줄과 신호등 버튼을 그대로 쓴다: `drag`·`resizeTop`은 할 일이 없다.
// 창 X·트레이 [종료]·Cmd+Q는 모두 앱 종료 요청 하나로 가서 Flutter의 종료 확인(ExitGuard)을 탄다.
class MainFlutterWindow: NSWindow, NSWindowDelegate {
  private var desktop: DesktopChannel?

  @IBAction func openSettings(_ sender: Any?) {
    desktop?.openSettings()
  }

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController
    // Windows 런너와 같은 처음 크기.
    self.setContentSize(NSSize(width: 1360, height: 860))
    self.center()
    self.title = "pitwall"

    RegisterGeneratedPlugins(registry: flutterViewController)
    desktop = DesktopChannel(window: self, messenger: flutterViewController.engine.binaryMessenger)
    self.delegate = self

    super.awakeFromNib()
  }

  // 창을 바로 닫지 않고 앱 종료를 요청한다. Flutter가 묻고 취소하면 창이 그대로 남는다.
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    NSApp.terminate(nil)
    return false
  }

  func windowDidResize(_ notification: Notification) {
    desktop?.notifyZoomed()
  }
}

final class DesktopChannel: NSObject, UNUserNotificationCenterDelegate {
  private weak var window: NSWindow?
  private let desktop: FlutterMethodChannel
  private let windowChannel: FlutterMethodChannel
  private var zoomed = false
  private var statusItem: NSStatusItem?
  private var muteTitle = ""
  private var quitTitle = ""
  private var muted = false
  private var askedPermission = false

  init(window: NSWindow, messenger: FlutterBinaryMessenger) {
    self.window = window
    desktop = FlutterMethodChannel(name: "pitwall/desktop", binaryMessenger: messenger)
    windowChannel = FlutterMethodChannel(name: "pitwall/window", binaryMessenger: messenger)
    super.init()
    zoomed = window.isZoomed
    desktop.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { return result(nil) }
      self.handleDesktop(call, result)
    }
    windowChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { return result(nil) }
      self.handleWindow(call, result)
    }
    UNUserNotificationCenter.current().delegate = self
  }

  // MARK: pitwall/window

  func openSettings() {
    bringToFront()
    windowChannel.invokeMethod("openSettings", arguments: nil)
  }

  private func handleWindow(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    guard let window = window else { return result(nil) }
    switch call.method {
    case "isMaximized":
      result(window.isZoomed)
    case "drag", "resizeTop":
      result(nil)
    case "minimize":
      result(nil)
      window.miniaturize(nil)
    case "toggleMaximize":
      result(nil)
      window.zoom(nil)
    case "close":
      result(nil)
      window.performClose(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  func notifyZoomed() {
    guard let window = window, window.isZoomed != zoomed else { return }
    zoomed = window.isZoomed
    windowChannel.invokeMethod("maximizedChanged", arguments: ["maximized": zoomed])
  }

  // MARK: pitwall/desktop

  private func handleDesktop(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any]
    switch call.method {
    case "isForeground":
      result(isForeground())
    case "setTitle":
      guard let title = args?["title"] as? String else {
        return result(FlutterError(code: "bad_args", message: "title is required", details: nil))
      }
      window?.title = title
      statusItem?.button?.toolTip = title
      result(nil)
    case "flash":
      if !isForeground() {
        NSApp.requestUserAttention(.informationalRequest)
      }
      result(nil)
    case "bringToFront":
      bringToFront()
      result(nil)
    case "notify":
      guard let title = args?["title"] as? String, let body = args?["body"] as? String else {
        return result(FlutterError(code: "bad_args", message: "title and body are required", details: nil))
      }
      let key = (args?["key"] as? String).flatMap { $0.isEmpty ? nil : $0 }
      notify(title: title, body: body, key: key)
      result(true)
    case "setTrayMenu":
      guard let mute = args?["mute"] as? String, let quit = args?["quit"] as? String else {
        return result(FlutterError(code: "bad_args", message: "mute and quit are required", details: nil))
      }
      muteTitle = mute
      quitTitle = quit
      muted = (args?["muted"] as? Bool) ?? false
      result(ensureStatusItem())
    case "processImageName":
      guard let pid = (args?["pid"] as? NSNumber)?.int32Value else {
        return result(FlutterError(code: "bad_args", message: "pid is required", details: nil))
      }
      result(processImageName(pid))
    case "dashboardSample":
      let start = DispatchTime.now()
      let ticks = clock()
      DispatchQueue.main.asyncAfter(deadline: start + .milliseconds(600)) {
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e9
        let count = Double(ProcessInfo.processInfo.activeProcessorCount)
        let end = clock()
        let cpu = ticks >= 0 && end >= ticks && elapsed > 0 && count > 0
          ? Int((Double(end - ticks) * 1000 / Double(CLOCKS_PER_SEC) / elapsed / count).rounded()) : -1
        result([cpu, -1])
      }
    case "processMemory":
      guard let pid = (args?["pid"] as? NSNumber)?.int32Value else {
        return result(FlutterError(code: "bad_args", message: "pid is required", details: nil))
      }
      result(processMemory(pid))
    case "pickFolder":
      pick(directories: true, ext: nil, result: result)
    case "pickFile":
      pick(directories: false, ext: args?["extension"] as? String, result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func isForeground() -> Bool {
    guard let window = window else { return false }
    return NSApp.isActive && window.isVisible && !window.isMiniaturized
  }

  private func bringToFront() {
    guard let window = window else { return }
    if window.isMiniaturized {
      window.deminiaturize(nil)
    }
    NSApp.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
  }

  // MARK: 알림

  private func notify(title: String, body: String, key: String?) {
    let center = UNUserNotificationCenter.current()
    let send = {
      let content = UNMutableNotificationContent()
      content.title = title
      content.body = body
      content.sound = .default
      if let key = key {
        content.userInfo = ["key": key]
      }
      center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
    if askedPermission {
      send()
      return
    }
    // 처음 알릴 때 한 번 묻는다. 거절하면 시스템이 조용히 버린다.
    askedPermission = true
    center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
      if granted {
        DispatchQueue.main.async(execute: send)
      }
    }
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    // 앞에 있을 때 알릴지는 Dart(isForeground)가 이미 정했다.
    completionHandler([.banner, .sound])
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    let key = response.notification.request.content.userInfo["key"] as? String
    DispatchQueue.main.async {
      self.bringToFront()
      self.desktop.invokeMethod("notificationClicked", arguments: ["key": key as Any])
    }
    completionHandler()
  }

  // MARK: 메뉴 막대 아이콘 (#271: [알림 끄기]·[종료]만)

  private func ensureStatusItem() -> Bool {
    if statusItem == nil {
      let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
      if let icon = NSApp.applicationIconImage.copy() as? NSImage {
        icon.size = NSSize(width: 18, height: 18)
        item.button?.image = icon
      }
      item.button?.toolTip = window?.title
      statusItem = item
    }
    let menu = NSMenu()
    let mute = NSMenuItem(title: muteTitle, action: #selector(muteClicked), keyEquivalent: "")
    mute.target = self
    mute.state = muted ? .on : .off
    menu.addItem(mute)
    menu.addItem(.separator())
    let quit = NSMenuItem(title: quitTitle, action: #selector(quitClicked), keyEquivalent: "")
    quit.target = self
    menu.addItem(quit)
    statusItem?.menu = menu
    return true
  }

  @objc private func muteClicked() {
    desktop.invokeMethod("trayMuteToggled", arguments: nil)
  }

  @objc private func quitClicked() {
    // 창 X와 같은 길: 종료 확인이 뜰 수 있으니 창을 앞으로 가져온다.
    bringToFront()
    NSApp.terminate(nil)
  }

  // MARK: 프로세스 (DESIGN.md 7.2: 이미지 이름을 확인한 뒤에만 끈다)

  private func processImageName(_ pid: Int32) -> String? {
    guard pid > 0, kill(pid, 0) == 0 || errno == EPERM else { return nil }
    var buffer = [CChar](repeating: 0, count: 4096)
    let n = proc_pidpath(pid, &buffer, UInt32(buffer.count))
    guard n > 0 else { return nil }
    let name = (String(cString: buffer) as NSString).lastPathComponent
    return name.isEmpty ? nil : name
  }

  private func processMemory(_ pid: Int32) -> Int64? {
    guard pid > 0 else { return nil }
    var info = proc_taskinfo()
    let size = Int32(MemoryLayout<proc_taskinfo>.size)
    let n = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size)
    guard n == size else { return nil }
    return Int64(info.pti_resident_size)
  }

  // MARK: 고르기 창

  private func pick(directories: Bool, ext: String?, result: @escaping FlutterResult) {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = directories
    panel.canChooseFiles = !directories
    panel.allowsMultipleSelection = false
    panel.canCreateDirectories = directories
    if let ext = ext, let type = UTType(filenameExtension: ext) {
      panel.allowedContentTypes = [type]
    }
    let done: (NSApplication.ModalResponse) -> Void = { response in
      result(response == .OK ? panel.url?.path : nil)
    }
    if let window = window {
      panel.beginSheetModal(for: window, completionHandler: done)
    } else {
      done(panel.runModal())
    }
  }
}
