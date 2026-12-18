import Foundation

/// Pure helpers behind the Open and Copy items on a port row. Foundation
/// only, so the menu's decisions stay fixture-testable.
enum PortRowActions {
  /// Rows show up to four badges before the +N chip; the menu mirrors
  /// that cutoff so it never grows past what the row itself shows flat.
  static let flatItemLimit = 4
  /// Caps how many `/etc/hosts` aliases appear in a port row's submenu or
  /// flattened VoiceOver action list so large host files stay responsive.
  static let maxAliasItems = 25

  /// A browser can open a TCP listener; there is nothing to open on UDP.
  /// TCP 443 opens over https (and 80/443 drop their default port suffix),
  /// matching `url(for:host:)`.
  static func url(for port: ListeningPort) -> URL? {
    guard port.transport == .tcp else { return nil }
    switch port.number {
    case 443: return URL(string: "https://localhost")
    case 80: return URL(string: "http://localhost")
    default: return URL(string: "http://\(address(for: port))")
    }
  }

  /// String(port.number), never interpolation of the UInt16 directly:
  /// port numbers must not pick up locale grouping separators.
  static func address(for port: ListeningPort) -> String {
    "localhost:\(String(port.number))"
  }

  static func usesSubmenus(portCount: Int) -> Bool {
    portCount > flatItemLimit
  }

  /// Name-based routing happens on the web ports, so those rows alone
  /// offer the hosts-file names.
  static func isWebPort(_ port: ListeningPort) -> Bool {
    port.transport == .tcp && (port.number == 80 || port.number == 443)
  }

  /// https for 443, http for 80, no port suffix either way; nil for any
  /// other port or any host that is not a valid DNS hostname.
  static func url(for port: ListeningPort, host: String) -> URL? {
    guard port.transport == .tcp else { return nil }
    let scheme: String
    switch port.number {
    case 443: scheme = "https"
    case 80: scheme = "http"
    default: return nil
    }
    guard isValidHostname(host) else { return nil }
    var components = URLComponents()
    components.scheme = scheme
    components.host = host
    return components.url
  }

  /// Accepts standard DNS hostnames only (ASCII letters, digits, and interior
  /// hyphens across 1–63-byte dot-separated labels, total ≤ 253 bytes).
  /// Rejects userinfo (`@`), ports (`:`), paths (`/`), queries (`?`),
  /// fragments (`#`), whitespace, and raw IPv6 literals so `/etc/hosts`
  /// cannot inject URL components.
  private static func isValidHostname(_ host: String) -> Bool {
    guard !host.isEmpty, host.utf8.count <= 253 else { return false }
    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    return labels.allSatisfy { label in
      guard !label.isEmpty, label.utf8.count <= 63 else { return false }
      guard let first = label.unicodeScalars.first, let last = label.unicodeScalars.last,
        isASCIIAlphanumeric(first), isASCIIAlphanumeric(last)
      else { return false }
      return label.unicodeScalars.allSatisfy { isASCIIAlphanumeric($0) || $0 == "-" }
    }
  }

  private static func isASCIIAlphanumeric(_ scalar: UnicodeScalar) -> Bool {
    switch scalar.value {
    case 48...57, 65...90, 97...122: true
    default: false
    }
  }

  /// One alias entry per name, not per port: 443 wins when a row has
  /// both, because that is the URL a person would open.
  static func preferredWebPort(in ports: [ListeningPort]) -> ListeningPort? {
    let web = ports.filter(isWebPort)
    return web.first { $0.number == 443 } ?? web.first
  }
}
