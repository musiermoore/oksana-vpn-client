import Foundation

/// The only outcomes permitted in diagnostics. Raw core output may contain
/// credentials, domain names, route rules, or all of the profile.
enum XrayStartupReason: String {
  case addressInUse = "address_in_use"
  case permission = "xray_permission"
  case geodata = "xray_geodata"
  case invalidJson = "xray_config_json"
  case balancerSettingsArray = "xray_balancer_settings_array"
  case balancerStrategy = "xray_balancer_strategy"
  case missingDependency = "xray_config_dependency"
  case unsupportedField = "xray_config_unsupported_field"
  case invalidInbound = "xray_config_inbound"
  case invalidOutbound = "xray_config_outbound"
  case invalidCredentials = "xray_config_credentials"
  case invalidTransport = "xray_transport"
  case invalidProtocol = "xray_protocol"
  case dns = "xray_dns"
  case route = "xray_route"
  case tun = "xray_tun"
  case bind = "xray_bind"
  case missingFile = "xray_missing_file"
  case config = "xray_config"
  case unclassified = "xray_output_unclassified"
  case empty = "xray_output_empty"

  // Specific causes outrank the outer "failed to load/build config" wrappers.
  static let patterns: [(XrayStartupReason, [String])] = [
    (.addressInUse, ["address already in use", "only one usage of each socket address"]),
    (.permission, ["permission denied", "operation not permitted", "access is denied"]),
    (.geodata, ["failed to load geoip", "failed to load geosite", "geoip.dat", "geosite.dat", "failed to load geodata", "failed to find domain list", "failed to find ip list"]),
    (.balancerSettingsArray, ["cannot unmarshal array into go value of type conf.strategyemptyconfig", "cannot unmarshal array into go value of type conf.strategyleastloadconfig"]),
    (.balancerStrategy, ["failed to parse to strategy config", "failed to build balancing strategy"]),
    (.missingDependency, ["not all dependencies are resolved"]),
    (.invalidJson, ["invalid character", "unexpected end of json", "cannot unmarshal", "invalid json", "json syntax", "unexpected eof"]),
    (.unsupportedField, ["unknown field", "unsupported field", "unrecognized field", "deprecated field", "has been removed", "has been deprecated"]),
    (.invalidCredentials, ["invalid uuid", "invalid user id", "invalid id", "invalid private key", "invalid public key", "invalid password", "invalid credential"]),
    (.invalidProtocol, ["unknown protocol", "unsupported protocol", "unknown config id", "unknown protocol name", "unknown type"]),
    (.invalidTransport, ["failed to build stream settings", "failed to build transport", "unknown transport", "unsupported transport", "reality settings", "tls settings", "streamsettings"]),
    (.dns, ["failed to build dns", "failed to parse dns", "failed to start dns", "failed to create dns", "invalid dns", "dns resolution failed"]),
    (.route, ["failed to build routing", "failed to create router", "failed to add route", "failed to set route", "failed to parse routing", "invalid routing rule", "invalid cidr"]),
    (.tun, ["failed to create tun", "failed to open tun", "failed to start tun", "failed to create utun", "failed to open utun", "tun interface", "utun interface"]),
    (.bind, ["failed to listen", "failed to bind", "cannot assign requested address", "bind: "]),
    (.invalidInbound, ["failed to build inbound", "failed to parse inbound", "invalid inbound", "failed to create inbound"]),
    (.invalidOutbound, ["failed to build outbound", "failed to parse outbound", "invalid outbound", "failed to create outbound"]),
    (.missingFile, ["no such file or directory", "file not found", "cannot find the file"]),
    (.config, ["failed to load config", "failed to build config", "failed to parse config", "invalid config", "failed to read config"]),
  ]
}

/// Drains stdout/stderr without ever writing it to a file or returning it.
/// While starting, it keeps at most a short transient suffix so phrases split
/// across chunks are recognized. Retains only an enum after classification.
final class XrayStartupCapture {
  let pipe = Pipe()
  private let lock = NSLock()
  private let finished = DispatchGroup()
  private var collecting = true
  private var sawOutput = false
  private var bestRank = Int.max
  private var bestReason: XrayStartupReason?
  private var tail = ""
  private var inspectedBytes = 0
  private let maximumInspectedBytes = 128 * 1024

  func ingest(_ data: Data) {
    lock.lock()
    defer { lock.unlock() }
    guard collecting, inspectedBytes < maximumInspectedBytes else { return }
    let bounded = data.prefix(maximumInspectedBytes - inspectedBytes)
    inspectedBytes += bounded.count
    guard !bounded.isEmpty else { return }
    sawOutput = true
    let chunk = String(decoding: bounded, as: UTF8.self).lowercased()
    let scan = tail + chunk
    for (rank, item) in XrayStartupReason.patterns.enumerated() where rank < bestRank {
      if item.1.contains(where: { scan.contains($0) }) {
        bestRank = rank
        bestReason = item.0
        break
      }
    }
    tail = String(scan.suffix(160))
  }

  func beginDraining() {
    // Parent must release its writer after spawn so the reader sees EOF.
    try? pipe.fileHandleForWriting.close()
    finished.enter()
    DispatchQueue.global(qos: .utility).async { [self] in
      defer { try? pipe.fileHandleForReading.close(); finished.leave() }
      while true {
        let chunk = pipe.fileHandleForReading.readData(ofLength: 4096)
        if chunk.isEmpty { break }
        ingest(chunk)
      }
    }
  }

  func endStartup(waitForExit: Bool) -> XrayStartupReason {
    if waitForExit { _ = finished.wait(timeout: .now() + 1) }
    lock.lock()
    defer { lock.unlock() }
    collecting = false
    tail = ""
    return bestReason ?? (sawOutput ? .unclassified : .empty)
  }
}

struct XrayStartupFailure: Error {
  let code: String
  let stage: String
  let cause: XrayStartupReason?
  let status: Int32?
  let termination: String?

  var payload: [String: Any] {
    var result: [String: Any] = ["code": code, "stage": stage]
    if let cause { result["cause"] = cause.rawValue }
    if let status { result["status"] = status }
    if let termination { result["termination"] = termination }
    return result
  }
}
