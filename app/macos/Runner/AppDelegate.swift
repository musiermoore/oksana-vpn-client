import Cocoa
import Darwin
import FlutterMacOS
import Sparkle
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

class AppDelegate: FlutterAppDelegate, SPUUpdaterDelegate {
  private enum SparkleGate { case idle, waiting, allowed, denied }
  private var sparkleGate = SparkleGate.idle
  private var sparkleInstallIntent = false
  private var sparkleTransportFailure = false
  private var sparkleRetriedWithoutVPN = false
  private var sparkleChannel: FlutterMethodChannel?
  private var sparkleController: SPUStandardUpdaterController?

  override func applicationDidFinishLaunching(_ notification: Notification) {
    super.applicationDidFinishLaunching(notification)
    #if !DEBUG
    // Flutter schedules the same throttled checks as the other platforms.
    // Sparkle handles the signed feed, download, extraction and relaunch.
    sparkleController = SPUStandardUpdaterController(
      startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
    #endif
  }

  func registerSparkleChannel(_ channel: FlutterMethodChannel) {
    sparkleChannel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard let controller = self?.sparkleController else {
        result(false)
        return
      }
      switch call.method {
      case "check":
        if !controller.updater.sessionInProgress { self?.sparkleRetriedWithoutVPN = false }
        controller.checkForUpdates(nil)
        result(true)
      case "checkInBackground":
        if !controller.updater.sessionInProgress {
          self?.sparkleRetriedWithoutVPN = false
          controller.updater.checkForUpdatesInBackground()
        }
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice,
               forUpdate updateItem: SUAppcastItem, state: SPUUserUpdateState) {
    if choice == .install {
      sparkleInstallIntent = true
      sparkleChannel?.invokeMethod("beginInstall", arguments: nil)
    } else if choice == .skip {
      sparkleInstallIntent = false
      sparkleChannel?.invokeMethod("endInstall", arguments: nil)
    }
  }

  func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool {
    // Sparkle calls this before and after its postpone callback. Refuse any
    // unconsented update or failed preparation, rather than forcing exit.
    sparkleInstallIntent && sparkleGate != .denied
  }

  func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
               untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
    guard sparkleInstallIntent, let channel = sparkleChannel else {
      sparkleGate = .denied
      DispatchQueue.main.async(execute: installHandler)
      return true
    }
    sparkleGate = .waiting
    channel.invokeMethod("connectionState", arguments: nil) { [weak self] response in
      guard let self = self else { return }
      if (response as? String) == "running" {
        let alert = NSAlert()
        alert.messageText = "Отключить VPN для обновления?"
        alert.informativeText = "Обновление загружено. VPN будет отключён перед установкой; трафик других приложений может пойти напрямую."
        alert.addButton(withTitle: "Отключить и установить")
        alert.addButton(withTitle: "Отмена")
        if alert.runModal() != .alertFirstButtonReturn {
          self.sparkleGate = .denied
          installHandler() // pinned Sparkle aborts via updaterShouldRelaunchApplication
          return
        }
      }
      channel.invokeMethod("prepareInstall", arguments: nil) { [weak self] prepared in
        guard let self = self else { return }
        self.sparkleGate = (prepared as? Bool == true) ? .allowed : .denied
        if self.sparkleGate == .denied {
          (self.mainFlutterWindow as? MainFlutterWindow)?.explainBlockedQuit()
        }
        // Re-enter the pinned Sparkle installer. Its delegate gate denies a
        // failed preparation; no installer proceeds with an unknown VPN state.
        installHandler()
      }
    }
    return true
  }

  func updater(_ updater: SPUUpdater, failedToDownloadUpdate item: SUAppcastItem,
               error: Error) {
    guard sparkleInstallIntent, !sparkleRetriedWithoutVPN else { return }
    // Only transport failures qualify. A rejected signature, archive, TLS
    // certificate, or unrelated installation failure never changes VPN state.
    var underlying: NSError? = error as NSError
    for _ in 0..<4 {
      guard let current = underlying else { break }
      if current.domain == NSURLErrorDomain &&
          [NSURLErrorTimedOut, NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost,
           NSURLErrorNetworkConnectionLost, NSURLErrorDNSLookupFailed,
           NSURLErrorNotConnectedToInternet].contains(current.code) {
        sparkleTransportFailure = true
        break
      }
      underlying = current.userInfo[NSUnderlyingErrorKey] as? NSError
    }
  }

  func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck,
               error: Error?) {
    let offerRetry = sparkleTransportFailure && !sparkleRetriedWithoutVPN
    sparkleTransportFailure = false
    sparkleGate = .idle
    sparkleInstallIntent = false
    sparkleChannel?.invokeMethod("endInstall", arguments: nil) { [weak self] _ in
      guard offerRetry, let self = self, let channel = self.sparkleChannel else { return }
      channel.invokeMethod("connectionState", arguments: nil) { [weak self] state in
        guard let self = self, (state as? String) == "running" else { return }
        let alert = NSAlert()
        alert.messageText = "Повторить загрузку без VPN?"
        alert.informativeText = "Загрузка прервалась. Если отключить VPN, трафик других приложений может пойти напрямую."
        alert.addButton(withTitle: "Отключить и повторить")
        alert.addButton(withTitle: "Отмена")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        self.sparkleRetriedWithoutVPN = true
        channel.invokeMethod("prepareInstall", arguments: nil) { [weak self] result in
          channel.invokeMethod("endInstall", arguments: nil) { _ in
            guard let self = self, result as? Bool == true else { return }
            self.sparkleController?.checkForUpdates(nil)
          }
        }
      }
    }
  }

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
    if sparkleInstallIntent {
      guard sparkleGate == .allowed, let channel = sparkleChannel else {
        (mainFlutterWindow as? MainFlutterWindow)?.explainBlockedQuit()
        return .terminateCancel
      }
      // The installer normally sends a quit event. Recheck the live Flutter
      // runtime immediately before letting AppKit terminate, even if the
      // download already passed the earlier delegate callback.
      channel.invokeMethod("prepareInstall", arguments: nil) { [weak self] prepared in
        let allowed = prepared as? Bool == true
        if allowed { (self?.mainFlutterWindow as? MainFlutterWindow)?.saveNormalFrame() }
        else { self?.sparkleGate = .denied }
        sender.reply(toApplicationShouldTerminate: allowed)
      }
      return .terminateLater
    }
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
