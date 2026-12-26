import Cocoa
import FlutterMacOS
import ServiceManagement

class MainFlutterWindow: NSWindow, NSWindowDelegate {
  private let frameAutosaveKey = "OksanaVPNMainWindow"
  private var quickActions: MacSystemQuickActions?
  private var startupChannel: FlutterMethodChannel?
  private var hideAfterFullScreen = false

  var canQuitFromMenu: Bool { quickActions?.canTerminate ?? true }

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    let deepLinkChannel = FlutterMethodChannel(
      name: "oksanavpn/deep_links",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    (NSApplication.shared.delegate as? AppDelegate)?.registerDeepLinkChannel(deepLinkChannel)
    let sparkleChannel = FlutterMethodChannel(
      name: "oksanavpn/sparkle",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    (NSApplication.shared.delegate as? AppDelegate)?.registerSparkleChannel(sparkleChannel)


    let startup = FlutterMethodChannel(
      name: "oksanavpn/startup",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    startup.setMethodCallHandler { call, result in
      guard #available(macOS 13.0, *) else {
        if call.method == "get" { result("unavailable") }
        else if call.method == "setEnabled" {
          result(FlutterError(code: "startup", message: "Requires macOS 13", details: nil))
        } else { result(FlutterMethodNotImplemented) }
        return
      }
      let service = SMAppService.mainApp
      switch call.method {
      case "get":
        switch service.status {
        case .enabled: result("on")
        case .notRegistered: result("off")
        case .requiresApproval: result("blocked")
        case .notFound: result("unavailable")
        @unknown default: result("unavailable")
        }
      case "setEnabled":
        guard let enabled = call.arguments as? Bool else {
          result(FlutterError(code: "argument", message: "Expected a boolean", details: nil))
          return
        }
        do {
          // Register only this app as a login item; do not start VPN or change helpers.
          if enabled && service.status == .notRegistered { try service.register() }
          else if !enabled && service.status == .enabled { try service.unregister() }
          else if (enabled && service.status != .enabled) || (!enabled && service.status != .notRegistered) {
            result(FlutterError(code: "startup", message: "Login item unavailable or requires approval", details: nil))
            return
          }
          result(nil)
        } catch {
          result(FlutterError(code: "startup", message: "Login item registration unavailable", details: nil))
        }
      default: result(FlutterMethodNotImplemented)
      }
    }
    startupChannel = startup

    quickActions = MacSystemQuickActions(
      window: self,
      messenger: flutterViewController.engine.binaryMessenger
    )

    super.awakeFromNib()

    let initialContentSize = NSSize(width: 450, height: 800)
    let minimumScale: CGFloat = 1.3
    let minimumContentWidth = initialContentSize.width / minimumScale + 25
    let minimumContentSize = NSSize(
      width: minimumContentWidth,
      height: minimumContentWidth * 16 / 9
    )
    self.contentMinSize = minimumContentSize
    self.minSize = self.frameRect(
      forContentRect: NSRect(origin: .zero, size: minimumContentSize)
    ).size

    if !setFrameUsingName(frameAutosaveKey) {
      setContentSize(initialContentSize)
      center()
    }
    _ = setFrameAutosaveName(frameAutosaveKey)
    fitFrameToAvailableDisplay()
    delegate = self
  }

  // The chosen size survives quits and hiding; don't replace the normal
  // frame with the transient full-screen or minimized frame.
  func saveNormalFrame() {
    guard !styleMask.contains(.fullScreen), !isMiniaturized else { return }
    saveFrame(usingName: frameAutosaveKey)
  }

  func windowDidEndLiveResize(_ notification: Notification) {
    saveNormalFrame()
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if styleMask.contains(.fullScreen) {
      if !hideAfterFullScreen {
        hideAfterFullScreen = true
        toggleFullScreen(nil)
      }
    } else {
      hideToMenuBar()
    }
    // Never close/detach the Flutter view: the VPN and menu remain live.
    return false
  }

  func windowDidExitFullScreen(_ notification: Notification) {
    if hideAfterFullScreen {
      hideAfterFullScreen = false
      hideToMenuBar()
    }
  }

  private func hideToMenuBar() {
    saveNormalFrame()
    orderOut(nil)
    _ = NSApp.setActivationPolicy(.accessory)
  }

  func showFromMenuBar() {
    hideAfterFullScreen = false
    if NSApp.activationPolicy() != .regular {
      _ = NSApp.setActivationPolicy(.regular)
    }
    if NSApp.isHidden { NSApp.unhide(nil) }
    if isMiniaturized { deminiaturize(nil) }
    if !isVisible { fitFrameToAvailableDisplay() }
    makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  func explainBlockedQuit() {
    showFromMenuBar()
    guard attachedSheet == nil else { return }
    let alert = NSAlert()
    alert.messageText = "Сначала отключите VPN"
    alert.informativeText =
      "Выйти из Oksana VPN можно, когда соединение отключено. Если статус ещё проверяется, дождитесь результата."
    alert.addButton(withTitle: "ОК")
    alert.beginSheetModal(for: self, completionHandler: nil)
  }

  private func fitFrameToAvailableDisplay() {
    guard !styleMask.contains(.fullScreen),
          let visible = (screen ?? NSScreen.main)?.visibleFrame,
          visible.width > 0, visible.height > 0 else { return }
    let current = frame
    let width = min(max(current.width, minSize.width), visible.width)
    let height = min(max(current.height, minSize.height), visible.height)
    let fitted = NSRect(
      x: min(max(current.minX, visible.minX), visible.maxX - width),
      y: min(max(current.minY, visible.minY), visible.maxY - height),
      width: width,
      height: height
    )
    if fitted != current { setFrame(fitted, display: false) }
  }
}

// Native menu controls share Flutter's selected profile and never receive its
// credentials or VPN configuration.
private final class MacSystemQuickActions: NSObject {
  private weak var window: MainFlutterWindow?
  private let channel: FlutterMethodChannel
  private let statusItem: NSStatusItem
  private let status = NSMenuItem(title: "Отключён", action: nil, keyEquivalent: "")
  private let toggle = NSMenuItem(title: "Подключить", action: #selector(toggleConnection), keyEquivalent: "")
  private var ready = false
  private var phase = "disconnected"
  private var canConnect = false
  private var runtimeOpened = false
  private var canQuit = false

  // Before the VPN screen opens no runtime operation can have been started by
  // this process. Afterwards require a positive disconnected signal from Dart.
  var canTerminate: Bool { !runtimeOpened || (phase == "disconnected" && canQuit) }

  init(window: MainFlutterWindow, messenger: FlutterBinaryMessenger) {
    self.window = window
    channel = FlutterMethodChannel(name: "oksanavpn/quick_actions", binaryMessenger: messenger)
    statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    super.init()

    let menu = NSMenu()
    menu.autoenablesItems = false
    status.isEnabled = false
    menu.addItem(status)
    menu.addItem(.separator())
    toggle.target = self
    menu.addItem(toggle)
    menu.addItem(.separator())
    let show = NSMenuItem(title: "Открыть Oksana VPN", action: #selector(openWindow), keyEquivalent: "")
    show.target = self
    show.isEnabled = true
    menu.addItem(show)
    let quit = NSMenuItem(title: "Выйти из Oksana VPN", action: #selector(quitApplication), keyEquivalent: "")
    quit.target = self
    quit.isEnabled = true
    menu.addItem(quit)
    statusItem.menu = menu
    updateMenu()

    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { result(nil); return }
      switch call.method {
      case "ready":
        self.ready = true
        self.runtimeOpened = true
        self.canQuit = false
      case "unready":
        self.ready = false
        self.canConnect = false
      case "update":
        let values = call.arguments as? [String: Any]
        self.phase = values?["phase"] as? String ?? "disconnected"
        self.canConnect = values?["canConnect"] as? Bool ?? false
        self.canQuit = values?["canQuit"] as? Bool ?? false
      default:
        result(FlutterMethodNotImplemented)
        return
      }
      self.updateMenu()
      result(nil)
    }
  }

  deinit {
    channel.setMethodCallHandler(nil)
    NSStatusBar.system.removeStatusItem(statusItem)
  }

  private var action: String? {
    guard ready else { return nil }
    if phase == "running" { return "disconnect" }
    if canConnect && ["disconnected", "error"].contains(phase) { return "connect" }
    return nil
  }

  private func updateMenu() {
    let subtitle: String
    let symbol: String
    switch phase {
    case "running": subtitle = "Подключён"; symbol = "lock.shield.fill"
    case "starting": subtitle = "Подключение…"; symbol = "lock.shield"
    case "stopping": subtitle = "Отключение…"; symbol = "lock.shield"
    case "error": subtitle = "Ошибка подключения"; symbol = "exclamationmark.shield"
    default: subtitle = "Отключён"; symbol = "lock.shield"
    }
    status.title = "Oksana VPN: " + subtitle
    toggle.title = phase == "running" ? "Отключить" : "Подключить"
    toggle.isEnabled = action != nil
    statusItem.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: status.title)
    statusItem.button?.toolTip = status.title
  }

  @objc private func toggleConnection() {
    guard let action = action else { return }
    channel.invokeMethod("action", arguments: action)
  }

  @objc private func openWindow() {
    window?.showFromMenuBar()
  }

  @objc private func quitApplication() {
    NSApp.terminate(nil)
  }
}
