import AppKit
import Foundation

/// Caches resolved application icons on `@MainActor` so row `body` evaluations
/// do not query `NSRunningApplication` on every tick. Entries without a bundle
/// identifier are keyed by PID and start identity so a recycled PID never
/// displays the previous process's icon.
@MainActor
enum AppIconProvider {
  private static let cache: NSCache<NSString, NSImage> = {
    let cache = NSCache<NSString, NSImage>()
    cache.countLimit = 256
    return cache
  }()

  static let genericIcon: NSImage =
    NSImage(systemSymbolName: "gearshape.fill", accessibilityDescription: nil) ?? NSImage()

  static func icon(for group: AppGroup?) -> NSImage {
    guard let group else { return genericIcon }
    let key = cacheKey(for: group) as NSString
    if let cached = cache.object(forKey: key) {
      return cached
    }
    if let resolved = lookupIcon(for: group) {
      cache.setObject(resolved, forKey: key)
      return resolved
    }
    return genericIcon
  }

  private static func cacheKey(for group: AppGroup) -> String {
    if let bundleIdentifier = group.bundleIdentifier {
      return "bundle:\(bundleIdentifier)"
    }
    let startIdentity =
      group.children.first { $0.snapshot.pid == group.representativePID }?.snapshot.startIdentity
      ?? group.groupKey
    return "pid:\(group.representativePID):\(startIdentity)"
  }

  private static func lookupIcon(for group: AppGroup) -> NSImage? {
    if let bundleIdentifier = group.bundleIdentifier,
      let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
        .first,
      let icon = app.icon
    {
      return icon
    }
    return NSRunningApplication(processIdentifier: group.representativePID)?.icon
  }
}

/// Pure display and accessibility strings shared by both CPU/Memory row skins.
enum GroupRowPresentation {
  static func glossaryEntry(for group: AppGroup) -> ProcessGlossary.Entry? {
    ProcessGlossary.entry(for: group)
  }

  static func displayName(for group: AppGroup) -> String {
    glossaryEntry(for: group)?.friendlyName ?? group.name
  }

  static func subtitle(for group: AppGroup) -> String {
    if glossaryEntry(for: group) != nil {
      return group.name
    }
    let processWord = group.processCount == 1 ? "process" : "processes"
    return "\(group.processCount) \(processWord)"
  }

  static func helpText(
    for group: AppGroup,
    metric: MetricKind,
    memoryMetric: ProcessMemoryMetric
  ) -> String {
    [
      glossaryEntry(for: group)?.blurb,
      metric == .memory ? memoryMetric.helpText : nil,
    ]
    .compactMap { $0 }
    .joined(separator: "\n\n")
  }

  static func accessibilityLabel(
    for group: AppGroup,
    metric: MetricKind,
    memoryMetric: ProcessMemoryMetric
  ) -> String {
    let processWord = group.processCount == 1 ? "process" : "processes"
    let name = glossaryEntry(for: group).map { "\($0.friendlyName), \(group.name)" } ?? group.name
    let spoken = ValueFormatting.spokenValue(metric, for: group, memoryMetric: memoryMetric)
    return "\(name), \(group.processCount) \(processWord), \(spoken)"
  }

  static func childDisplayName(for measurement: ProcessMeasurement) -> String {
    ProcessGlossary.entry(forName: measurement.snapshot.name)?.friendlyName
      ?? measurement.snapshot.name
  }

  static func childHelpText(for measurement: ProcessMeasurement) -> String {
    ProcessGlossary.entry(forName: measurement.snapshot.name)?.blurb ?? ""
  }

  static func childAccessibilityLabel(
    for measurement: ProcessMeasurement,
    metric: MetricKind,
    memoryMetric: ProcessMemoryMetric
  ) -> String {
    let entry = ProcessGlossary.entry(forName: measurement.snapshot.name)
    let name =
      entry.map { "\($0.friendlyName), \(measurement.snapshot.name)" }
      ?? measurement.snapshot.name
    let spoken = ValueFormatting.spokenValue(metric, for: measurement, memoryMetric: memoryMetric)
    return "\(name), \(spoken)"
  }
}

/// Pure display and accessibility strings shared by both Ports row skins.
enum PortRowPresentation {
  static func glossaryEntry(for group: PortGroup) -> ProcessGlossary.Entry? {
    if let appGroup = group.appGroup {
      return ProcessGlossary.entry(for: appGroup)
    }
    return ProcessGlossary.entry(forName: group.name)
  }

  static func displayName(for group: PortGroup) -> String {
    glossaryEntry(for: group)?.friendlyName ?? group.name
  }

  static func helpText(for group: PortGroup) -> String {
    glossaryEntry(for: group)?.blurb ?? ""
  }

  @MainActor
  static func icon(for group: PortGroup) -> NSImage {
    AppIconProvider.icon(for: group.appGroup)
  }

  static func accessibilityLabel(for group: PortGroup) -> String {
    // String(port.number), never interpolation of the UInt16 directly:
    // port numbers must not pick up locale grouping separators.
    let portsText = group.ports
      .map { "\(String($0.number)) \($0.transport.rawValue.uppercased())" }
      .joined(separator: ", ")
    let name = glossaryEntry(for: group).map { "\($0.friendlyName), \(group.name)" } ?? group.name
    let origin = group.isSystem ? ", system process" : ""
    return "\(name)\(origin), listening on \(portsText)"
  }
}
