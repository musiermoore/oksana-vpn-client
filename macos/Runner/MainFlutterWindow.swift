import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var quickActions: MacSystemQuickActions?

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

    let frameAutosaveName = "OksanaVPNMainWindow"
    _ = self.setFrameAutosaveName(frameAutosaveName)
    if !self.setFrameUsingName(frameAutosaveName) {
      self.setContentSize(initialContentSize)
      self.center()
    }
  }
}

// Native menu controls share Flutter's selected profile and never receive its
// credentials or VPN configuration. The regular app lifecycle is unchanged.
private final class MacSystemQuickActions: NSObject {
  private weak var window: NSWindow?
  private let channel: FlutterMethodChannel
  private let statusItem: NSStatusItem
  private let status = NSMenuItem(title: "Отключён", action: nil, keyEquivalent: "")
  private let toggle = NSMenuItem(title: "Подключить", action: #selector(toggleConnection), keyEquivalent: "")
  private var ready = false
  private var phase = "disconnected"
  private var canConnect = false

  init(window: NSWindow, messenger: FlutterBinaryMessenger) {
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
    statusItem.menu = menu
    updateMenu()

    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { result(nil); return }
      switch call.method {
      case "ready":
        self.ready = true
      case "unready":
        self.ready = false
        self.canConnect = false
      case "update":
        let values = call.arguments as? [String: Any]
        self.phase = values?["phase"] as? String ?? "disconnected"
        self.canConnect = values?["canConnect"] as? Bool ?? false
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
    window?.deminiaturize(nil)
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }
}
