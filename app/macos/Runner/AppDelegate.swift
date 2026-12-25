import Cocoa
import Darwin
import FlutterMacOS
import UniformTypeIdentifiers
import Vision

// Launch Services handles ordinary Finder/Dock launches. Also hold an OS-managed
// per-user lock before starting Flutter, for direct executable launches.
@main
@MainActor
private enum OksanaApplication {
  static func main() {
    switch MacApplicationInstance.acquire() {
    case let .primary(descriptor):
      defer { Darwin.close(descriptor) }
      _ = NSApplicationMain(CommandLine.argc, CommandLine.unsafeArgv)
    case .duplicate:
      DistributedNotificationCenter.default().postNotificationName(
        MacApplicationInstance.reopenNotification,
        object: nil,
        userInfo: nil,
        deliverImmediately: true
      )
    case .unavailable:
      _ = NSApplication.shared
      let alert = NSAlert()
      alert.messageText = "Не удалось открыть Oksana VPN"
      alert.informativeText = "Не удалось проверить, запущен ли уже другой экземпляр приложения."
      _ = alert.runModal()
    }
  }
}

private enum MacApplicationInstance {
  static let reopenNotification = Notification.Name(
    "ru.oksana1984.oksanaVpnDesktop.reopen.\(geteuid())"
  )

  enum Acquisition {
    case primary(Int32)
    case duplicate
    case unavailable
  }

  static func acquire() -> Acquisition {
    let directory: URL
    do {
      directory = try FileManager.default.url(
        for: .applicationSupportDirectory,
        in: .userDomainMask,
        appropriateFor: nil,
        create: true
      ).appendingPathComponent("ru.oksana1984.oksanaVpnDesktop", isDirectory: true)
      try FileManager.default.createDirectory(
        at: directory,
        withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700]
      )
    } catch {
      return .unavailable
    }
    let path = directory.appendingPathComponent("instance.lock").path
    let descriptor = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
    guard descriptor >= 0 else { return .unavailable }
    var info = stat()
    guard fstat(descriptor, &info) == 0,
          info.st_uid == geteuid(),
          info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
      Darwin.close(descriptor)
      return .unavailable
    }
    if flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
      // Keep the inode in place so competing launches always lock the same file.
      // Exit/crash releases the kernel lock without deleting any preferences.
      return .primary(descriptor)
    }
    let blocked = errno == EWOULDBLOCK || errno == EAGAIN
    Darwin.close(descriptor)
    return blocked ? .duplicate : .unavailable
  }
}

class AppDelegate: FlutterAppDelegate {
  private var deepLinkChannel: FlutterMethodChannel?
  private var pendingDeepLinks: [String] = []
  private var deepLinkHandlerReady = false

  override func applicationWillFinishLaunching(_ notification: Notification) {
    super.applicationWillFinishLaunching(notification)
    DistributedNotificationCenter.default().addObserver(
      self,
      selector: #selector(reopenNotification(_:)),
      name: MacApplicationInstance.reopenNotification,
      object: nil,
      suspensionBehavior: .deliverImmediately
    )
  }

  @objc private func reopenNotification(_ notification: Notification) {
    // The local notification carries no configuration or URL payload.
    showMainWindow()
  }

  override func applicationShouldHandleReopen(
    _ sender: NSApplication, hasVisibleWindows _: Bool
  ) -> Bool {
    showMainWindow()
    return false
  }

  private func showMainWindow() {
    (mainFlutterWindow as? MainFlutterWindow)?.showFromMenuBar()
  }

  func registerDeepLinkChannel(_ channel: FlutterMethodChannel) {
    deepLinkChannel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      if call.method == "ready" {
        self?.deepLinkHandlerReady = true
        self?.deliverPendingDeepLinks()
        result(nil)
        return
      }

      if call.method == "openTelegramLogin" {
        guard let rawURL = call.arguments as? String,
              let components = URLComponents(string: rawURL),
              components.scheme == "https",
              components.host == "oksana1984.ru",
              components.path == "/login",
              components.queryItems?.contains(where: {
                $0.name == "desktop" && $0.value == "1"
              }) == true,
              let url = components.url else {
          result(FlutterError(code: "invalid_login_url", message: nil, details: nil))
          return
        }
        result(NSWorkspace.shared.open(url))
        return
      }

      if call.method == "openExternalUrl" {
        guard let rawURL = call.arguments as? String,
              let components = URLComponents(string: rawURL),
              ["https", "http"].contains(components.scheme?.lowercased() ?? ""),
              components.host != nil,
              components.user == nil,
              let url = components.url else {
          result(FlutterError(code: "invalid_external_url", message: nil, details: nil))
          return
        }
        result(NSWorkspace.shared.open(url))
        return
      }

      if call.method == "readRoutingTemplateFile" {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType.json, UTType.plainText, UTType.image]
        panel.allowsOtherFileTypes = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Импортировать"
        panel.message = "Выберите JSON-файл с шаблоном маршрутизации"
        guard panel.runModal() == .OK, let url = panel.url else {
          result(FlutterError(code: "cancelled", message: nil, details: nil))
          return
        }
        do {
          if ["png", "jpg", "jpeg", "heic", "tiff", "bmp"].contains(url.pathExtension.lowercased()) {
            let request = VNDetectBarcodesRequest()
            request.symbologies = [.qr]
            try VNImageRequestHandler(url: url).perform([request])
            guard let payload = request.results?.first?.payloadStringValue else {
              result(FlutterError(code: "qr_not_found", message: "В изображении не найден QR-код.", details: nil))
              return
            }
            result(payload)
            return
          }
          let contents = try String(contentsOf: url, encoding: .utf8)
          result(contents)
        } catch {
          result(FlutterError(code: "read_failed", message: "Не удалось прочитать файл.", details: nil))
        }
        return
      }

      result(FlutterMethodNotImplemented)
    }
  }

  override func application(_ application: NSApplication, open urls: [URL]) {
    var hasLoginLink = false
    for url in urls {
      guard url.scheme?.lowercased() == "oksanavpn",
            url.host?.lowercased() == "auth" else {
        continue
      }
      pendingDeepLinks.append(url.absoluteString)
      hasLoginLink = true
    }
    if hasLoginLink { showMainWindow() }
    deliverPendingDeepLinks()
  }

  private func deliverPendingDeepLinks() {
    guard deepLinkHandlerReady, let channel = deepLinkChannel else { return }
    while !pendingDeepLinks.isEmpty {
      let link = pendingDeepLinks.removeFirst()
      channel.invokeMethod("onDeepLink", arguments: link)
    }
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return false
  }

  override func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if let window = mainFlutterWindow as? MainFlutterWindow {
      guard window.canQuitFromMenu else {
        window.explainBlockedQuit()
        return .terminateCancel
      }
      window.saveNormalFrame()
    }
    return super.applicationShouldTerminate(sender)
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
