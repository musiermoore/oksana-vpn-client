import Foundation

@main
struct XrayStartupDiagnosticsTests {
  static func require(_ condition: @autoclosure () -> Bool, _ label: String) {
    guard condition() else { fatalError("Diagnostic fixture failed: \(label)") }
  }

  static func classify(_ text: String) -> XrayStartupReason {
    let capture = XrayStartupCapture()
    capture.ingest(Data(text.utf8))
    return capture.endStartup(waitForExit: false)
  }

  static func main() throws {
    // Entirely synthetic text, never user configurations or output.
    let fixtures: [(String, XrayStartupReason)] = [
      ("Failed to start: failed to load config > invalid character", .invalidJson),
      ("failed to build routing configuration > failed to parse to strategy config. > json: cannot unmarshal array into Go value of type conf.strategyEmptyConfig", .balancerSettingsArray),
      ("failed to build routing configuration > failed to parse to strategy config", .balancerStrategy),
      ("failed to build outbound config > unknown field example", .unsupportedField),
      ("failed to build config > failed to build inbound", .invalidInbound),
      ("failed to build config > failed to build outbound", .invalidOutbound),
      ("failed to build outbound > unknown protocol", .invalidProtocol),
      ("failed to build outbound > invalid uuid test-secret", .invalidCredentials),
      ("failed to build stream settings", .invalidTransport),
      ("failed to load GeoSite data > no such file or directory", .geodata),
      ("failed to start DNS", .dns),
      ("failed to add route", .route),
      ("failed to create utun", .tun),
      ("failed to listen > bind: address already in use", .addressInUse),
      ("failed to open tun: operation not permitted", .permission),
      ("failed to listen", .bind),
      ("failed to load config > no such file or directory", .missingFile),
      ("arbitrary test-secret from stderr", .unclassified),
      ("", .empty),
    ]
    for (index, fixture) in fixtures.enumerated() {
      require(classify(fixture.0) == fixture.1, "category \(index)")
    }
    let split = XrayStartupCapture()
    split.ingest(Data("failed to load config > address alrea".utf8))
    split.ingest(Data("dy in use; test-secret".utf8))
    require(split.endStartup(waitForExit: false) == .addressInUse, "split chunks")
    split.ingest(Data("permission denied".utf8))
    require(split.endStartup(waitForExit: false) == .addressInUse, "stops collecting")

    // Exercise the same Pipe setup on a harmless short-lived process.
    let process = Process()
    let capture = XrayStartupCapture()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", "printf 'failed to build outbound > invalid uuid test-secret' >&2; exit 23"]
    process.standardOutput = capture.pipe
    process.standardError = capture.pipe
    try process.run()
    capture.beginDraining()
    process.waitUntilExit()
    let reason = capture.endStartup(waitForExit: true)
    require(reason == .invalidCredentials, "pipe stderr")
    require(process.terminationStatus == 23 && process.terminationReason == .exit, "exit status")
    let failure = XrayStartupFailure(code: "xray_exit", stage: "xray_start", cause: reason,
                                    status: process.terminationStatus, termination: "exit")
    let payload = try JSONSerialization.data(withJSONObject: failure.payload)
    require(!String(decoding: payload, as: UTF8.self).contains("test-secret"), "no raw input")

    if CommandLine.arguments.count > 1 {
      // Actual Xray CLI validation against generated invalid fixtures only. No
      // tunnel, remote address, real config, or network activity is requested.
      let xray = CommandLine.arguments[1]
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
      defer { try? FileManager.default.removeItem(at: root) }
      let config = root.appendingPathComponent("invalid.json")
      try Data("{\"log\":{\"loglevel\":\"none\"},\"outbounds\":[{\"protocol\":\"synthetic-unsupported-protocol\"}]}".utf8).write(to: config)
      let validation = Process()
      let nativeCapture = XrayStartupCapture()
      validation.executableURL = URL(fileURLWithPath: xray)
      validation.arguments = ["run", "-test", "-config", config.path]
      validation.standardOutput = nativeCapture.pipe
      validation.standardError = nativeCapture.pipe
      try validation.run()
      nativeCapture.beginDraining()
      validation.waitUntilExit()
      let nativeReason = nativeCapture.endStartup(waitForExit: true)
      require(validation.terminationStatus != 0, "Xray invalid fixture rejected")
      require(nativeReason == .invalidProtocol || nativeReason == .invalidOutbound, "actual CLI classified")
      print("Synthetic Xray config rejected: \(nativeReason.rawValue), exit \(validation.terminationStatus)")

      // Validate the same TUN inbound fields the Dart client produces, using
      // a synthetic freedom outbound. -test parses/builds, never starts TUN.
      let validConfig = root.appendingPathComponent("tun-validation.json")
      try Data("""
      {"log":{"loglevel":"none"},"inbounds":[{"tag":"oksana-tun","protocol":"tun","port":0,"settings":{"mtu":1500,"autoSystemRoutingTable":["0.0.0.0/0","::/0"],"autoOutboundsInterface":"auto"},"sniffing":{"enabled":true,"destOverride":["http","tls","quic"]}}],"outbounds":[{"protocol":"freedom"}]}
      """.utf8).write(to: validConfig)
      let valid = Process()
      let validCapture = XrayStartupCapture()
      valid.executableURL = URL(fileURLWithPath: xray)
      valid.arguments = ["run", "-test", "-config", validConfig.path]
      valid.standardOutput = validCapture.pipe
      valid.standardError = validCapture.pipe
      try valid.run()
      validCapture.beginDraining()
      valid.waitUntilExit()
      let validReason = validCapture.endStartup(waitForExit: true)
      print("Synthetic macOS TUN config test: exit \(valid.terminationStatus), classification \(validReason.rawValue)")
      require(valid.terminationStatus == 0, "basic client TUN fields accepted")

    }
    print("Xray startup diagnostic fixtures passed")
  }
}
