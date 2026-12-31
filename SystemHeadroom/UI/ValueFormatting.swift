import Foundation

enum ValueFormatting {
  /// `ByteCountFormatter` is expensive to construct on every row render and
  /// is not `Sendable`, so guard one shared instance per count style behind an
  /// `NSLock` (`ByteCountFormatStyle` formats zero as "Zero kB" instead of
  /// "0 bytes", so keep `ByteCountFormatter` with non-numeric formatting off).
  private final class LockedByteFormatter: @unchecked Sendable {
    private let lock = NSLock()
    private let formatter: ByteCountFormatter

    init(countStyle: ByteCountFormatter.CountStyle) {
      let formatter = ByteCountFormatter()
      formatter.countStyle = countStyle
      formatter.allowsNonnumericFormatting = false
      self.formatter = formatter
    }

    func string(fromByteCount value: UInt64) -> String {
      lock.withLock {
        formatter.string(fromByteCount: Int64(clamping: value))
      }
    }
  }

  private static let memoryByteFormatter = LockedByteFormatter(countStyle: .memory)
  private static let diskByteFormatter = LockedByteFormatter(countStyle: .file)

  /// Under the machine-capacity convention one full core is only ~7% on
  /// current Apple Silicon, so whole-number rounding rendered nearly every
  /// row as "0%". Keep one decimal below 10 so light usage stays legible.
  static func percent(_ value: Double?) -> String {
    guard let value, value.isFinite else { return "—" }
    let clamped = value > 0 ? value : 0
    let tenths = (clamped * 10).rounded() / 10
    if tenths < 10 {
      return String(format: "%.1f%%", tenths)
    }
    guard let whole = Int(exactly: clamped.rounded()) else { return "—" }
    return "\(whole)%"
  }

  static func bytes(_ value: UInt64) -> String {
    memoryByteFormatter.string(fromByteCount: value)
  }

  static func value(
    _ metric: MetricKind,
    for group: AppGroup,
    memoryMetric: ProcessMemoryMetric
  ) -> String {
    switch metric {
    case .cpu: percent(group.cpuPercent)
    case .memory: memory(group.memoryBytes, metric: memoryMetric)
    }
  }

  static func memory(_ value: UInt64, metric: ProcessMemoryMetric) -> String {
    let formatted = bytes(value)
    return metric == .residentSize ? "\(formatted) RSS" : formatted
  }

  static func spokenValue(
    _ metric: MetricKind,
    for group: AppGroup,
    memoryMetric: ProcessMemoryMetric
  ) -> String {
    switch metric {
    case .cpu: spokenCPU(group.cpuPercent)
    case .memory: "\(bytes(group.memoryBytes)) \(memoryMetric.accessibilityName)"
    }
  }

  static func spokenValue(
    _ metric: MetricKind,
    for measurement: ProcessMeasurement,
    memoryMetric: ProcessMemoryMetric
  ) -> String {
    switch metric {
    case .cpu: spokenCPU(measurement.cpuPercent)
    case .memory: "\(bytes(measurement.snapshot.memoryBytes)) \(memoryMetric.accessibilityName)"
    }
  }

  private static func spokenCPU(_ value: Double?) -> String {
    let formatted = percent(value)
    guard formatted != "—" else { return "CPU usage unavailable" }
    let number = formatted.hasSuffix("%") ? String(formatted.dropLast()) : formatted
    return "\(number) percent CPU"
  }

  /// Drive sizes in decimal units, the way Finder counts them. Memory
  /// uses `bytes`, which counts in binary units.
  static func diskBytes(_ value: UInt64) -> String {
    diskByteFormatter.string(fromByteCount: value)
  }

  /// Decimal megabytes, one decimal below 10 so a quiet disk still
  /// shows movement.
  static func megabytesPerSecond(_ bytesPerSecond: Double) -> String {
    guard bytesPerSecond.isFinite else { return "—" }
    let megabytes = max(bytesPerSecond, 0) / 1_000_000
    let tenths = (megabytes * 10).rounded() / 10
    if tenths < 10 {
      return String(format: "%.1f", tenths == 0 ? 0 : tenths)
    }
    guard let whole = Int(exactly: megabytes.rounded()) else { return "—" }
    return "\(whole)"
  }

  static func throughput(_ activity: DiskActivity?) -> String {
    guard let activity else { return "R — · W — MB/s" }
    return "R \(megabytesPerSecond(activity.readBytesPerSecond)) · "
      + "W \(megabytesPerSecond(activity.writeBytesPerSecond)) MB/s"
  }

  static func spokenThroughput(_ activity: DiskActivity?) -> String {
    guard let activity else { return "waiting for reading" }
    let read = megabytesPerSecond(activity.readBytesPerSecond)
    let write = megabytesPerSecond(activity.writeBytesPerSecond)
    let readText = read == "—" ? "unavailable" : read
    let writeText = write == "—" ? "unavailable" : write
    return "reading \(readText), writing \(writeText) megabytes per second"
  }

  /// Human-friendly decimal network rate (`0 KB/s`, `142 KB/s`, `4.8 MB/s`, `1.2 GB/s`).
  static func networkRate(_ bytesPerSecond: Double) -> String {
    guard bytesPerSecond.isFinite else { return "—" }
    let clamped = max(bytesPerSecond, 0)
    if clamped < 1_000_000 {
      let kb = (clamped / 1_000).rounded()
      guard let whole = Int(exactly: kb) else { return "—" }
      return "\(whole) KB/s"
    }
    if clamped < 1_000_000_000 {
      let mb = clamped / 1_000_000
      let tenths = (mb * 10).rounded() / 10
      if tenths < 10 {
        return String(format: "%.1f MB/s", tenths)
      }
      guard let whole = Int(exactly: mb.rounded()) else { return "—" }
      return "\(whole) MB/s"
    }
    let gb = clamped / 1_000_000_000
    return String(format: "%.1f GB/s", (gb * 10).rounded() / 10)
  }

  static func networkThroughput(_ throughput: NetworkThroughput?) -> String {
    guard let throughput else { return "↓ — · ↑ —" }
    return "↓ \(networkRate(throughput.downloadBytesPerSecond)) · "
      + "↑ \(networkRate(throughput.uploadBytesPerSecond))"
  }

  static func spokenNetworkThroughput(_ throughput: NetworkThroughput?) -> String {
    guard let throughput else { return "measuring network throughput" }
    return "downloading \(networkRate(throughput.downloadBytesPerSecond)), "
      + "uploading \(networkRate(throughput.uploadBytesPerSecond))"
  }

  static func watts(_ value: Double) -> String {
    guard value.isFinite else { return "—" }
    let clamped = max(value, 0)
    let tenths = (clamped * 10).rounded() / 10
    if tenths < 100 {
      return String(format: "%.1f W", tenths)
    }
    guard let whole = Int(exactly: clamped.rounded()) else { return "—" }
    return "\(whole) W"
  }

  static func durationMinutes(_ minutes: Int) -> String {
    guard minutes > 0 else { return "—" }
    let hours = minutes / 60
    let remaining = minutes % 60
    if hours == 0 { return "\(remaining)m" }
    if remaining == 0 { return "\(hours)h" }
    return "\(hours)h \(remaining)m"
  }

  /// In the unit the reader's region uses for weather, so 38 C reads as
  /// 100°F in the United States.
  static func temperature(celsius: Int, locale: Locale) -> String {
    Measurement(value: Double(celsius), unit: UnitTemperature.celsius)
      .formatted(
        .measurement(
          width: .abbreviated, usage: .weather,
          numberFormatStyle: .number.precision(.fractionLength(0))
        )
        .locale(locale))
  }

  static func headroomPercent(used: Double?, capacity: Double) -> Int? {
    guard let used, used.isFinite, capacity.isFinite, capacity > 0 else { return nil }
    let remaining = min(max(1 - (used / capacity), 0), 1)
    return Int((remaining * 100).rounded())
  }

  static func updatedAgo(since date: Date?, now: Date) -> String {
    guard let date else { return "Updating…" }
    let elapsed = now.timeIntervalSince(date)
    guard elapsed.isFinite else { return "Updating…" }
    let seconds = Int(exactly: max(0, elapsed.rounded())) ?? .max
    if seconds < 1 { return "Updated just now" }
    if seconds < 60 { return "Updated \(seconds)s ago" }
    if seconds < 3600 { return "Updated \(seconds / 60)m ago" }
    return "Updated \(seconds / 3600)h ago"
  }
}
