import Foundation

/// The loopback names in /etc/hosts: what a reverse proxy on 80 or 443
/// routes by. The parse is pure so a fixture test pins it; the read is
/// allowed inside the App Sandbox (verified with a standalone sandbox-only
/// probe; see tasks/lessons.md).
enum HostsFile {
  private static let stockNames: Set<String> = [
    "localhost", "localhost.localdomain", "broadcasthost",
  ]
  private static let loopbackAddresses: Set<String> = ["127.0.0.1", "::1"]

  /// Names on 127.0.0.1 or ::1 lines, minus the stock entries, lowercased,
  /// sorted, and de-duplicated. Full-line comments, trailing comments, and
  /// blocklist lines (0.0.0.0) are ignored.
  static func loopbackNames(in contents: String) -> [String] {
    var names: Set<String> = []
    for rawLine in contents.split(whereSeparator: \.isNewline) {
      let line = rawLine.prefix { $0 != "#" }
      let fields = line.split(whereSeparator: \.isWhitespace)
      guard fields.count >= 2, loopbackAddresses.contains(String(fields[0])) else { continue }
      for rawName in fields.dropFirst() {
        let name = rawName.lowercased()
        guard !stockNames.contains(name) else { continue }
        names.insert(name)
      }
    }
    return names.sorted()
  }

  /// Parses raw bytes line by line, skipping any line whose non-comment
  /// portion is not valid UTF-8 so a single stray byte in a comment or
  /// unrelated line does not drop the rest of the file.
  static func loopbackNames(in data: Data) -> [String] {
    let newline = UInt8(ascii: "\n")
    let hash = UInt8(ascii: "#")
    let validLines = data.split(separator: newline, omittingEmptySubsequences: true)
      .compactMap { rawLine -> String? in
        let body = rawLine.prefix { $0 != hash }
        return String(data: Data(body), encoding: .utf8)
      }
    return loopbackNames(in: validLines.joined(separator: "\n"))
  }

  /// nil when the file cannot be read, so the menu shows localhost only.
  static func readLoopbackNames(path: String = "/etc/hosts") -> [String]? {
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
    return loopbackNames(in: data)
  }
}
