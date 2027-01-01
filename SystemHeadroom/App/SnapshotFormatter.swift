import AppKit
import Foundation

/// Case-insensitive quick filter for popover rows (CPU, Memory, GPU, Network ports).
enum PopoverFilter {
  static func normalizedQuery(_ raw: String) -> String {
    raw.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  static func filterGroups(_ groups: [AppGroup], query: String) -> [AppGroup] {
    let needle = normalizedQuery(query)
    guard !needle.isEmpty else { return groups }
    return groups.filter { matches(group: $0, needle: needle) }
  }

  static func filterGPUApps(_ apps: [GPUAppUsage], query: String) -> [GPUAppUsage] {
    let needle = normalizedQuery(query)
    guard !needle.isEmpty else { return apps }
    return apps.filter { usage in
      if usage.name.localizedCaseInsensitiveContains(needle) { return true }
      if let bundle = usage.bundleIdentifier, bundle.localizedCaseInsensitiveContains(needle) {
        return true
      }
      if let group = usage.appGroup {
        return matches(group: group, needle: needle)
      }
      return String(usage.representativePID).contains(needle)
    }
  }

  static func filterPortGroups(_ groups: [PortGroup], query: String) -> [PortGroup] {
    let needle = normalizedQuery(query)
    guard !needle.isEmpty else { return groups }
    let portNeedle = needle.hasPrefix(":") ? String(needle.dropFirst()) : needle
    return groups.filter { group in
      if group.name.localizedCaseInsensitiveContains(needle) { return true }
      if let entry = PortRowPresentation.glossaryEntry(for: group),
        entry.friendlyName.localizedCaseInsensitiveContains(needle)
      {
        return true
      }
      if let bundle = group.bundleIdentifier, bundle.localizedCaseInsensitiveContains(needle) {
        return true
      }
      if String(group.representativePID).contains(needle) { return true }
      return group.ports.contains { port in
        String(port.number).contains(portNeedle)
          || port.transport.rawValue.localizedCaseInsensitiveContains(needle)
      }
    }
  }

  private static func matches(group: AppGroup, needle: String) -> Bool {
    if group.name.localizedCaseInsensitiveContains(needle) { return true }
    if let entry = GroupRowPresentation.glossaryEntry(for: group),
      entry.friendlyName.localizedCaseInsensitiveContains(needle)
    {
      return true
    }
    if let bundle = group.bundleIdentifier, bundle.localizedCaseInsensitiveContains(needle) {
      return true
    }
    if String(group.representativePID).contains(needle) { return true }
    return group.children.contains { child in
      child.snapshot.name.localizedCaseInsensitiveContains(needle)
        || String(child.snapshot.pid).contains(needle)
    }
  }
}

/// Formats a clean, copyable system snapshot and About diagnostics string.
enum SnapshotFormatter {
  static func markdownSummary(
    displayName: String = AppIdentity.displayName,
    versionDescription: String = AppIdentity.versionDescription,
    summary: SystemSummary,
    topCPU: [AppGroup],
    topMemory: [AppGroup],
    volumes: [VolumeSnapshot],
    network: NetworkThroughput?,
    power: PowerSnapshot?,
    temperature: TemperatureReading?,
    memoryMetric: ProcessMemoryMetric,
    now: Date = Date(),
    locale: Locale = .current
  ) -> String {
    var lines: [String] = []
    let stamp = now.formatted(date: .abbreviated, time: .shortened)
    lines.append("## \(displayName) Snapshot (\(stamp))")
    lines.append("Build: \(versionDescription)")

    let cpuHeadroom = ValueFormatting.headroomPercent(used: summary.cpuPercent, capacity: 100)
    let cpuLine: String
    if let headroom = cpuHeadroom {
      cpuLine =
        "- **CPU:** \(ValueFormatting.percent(summary.cpuPercent)) used (\(headroom)% headroom)"
    } else {
      cpuLine = "- **CPU:** measuring"
    }
    lines.append(cpuLine)

    if summary.memoryTotalBytes > 0 {
      let memHeadroom = ValueFormatting.headroomPercent(
        used: Double(summary.memoryUsedBytes), capacity: Double(summary.memoryTotalBytes))
      var memParts = [
        "\(ValueFormatting.bytes(summary.memoryUsedBytes)) / \(ValueFormatting.bytes(summary.memoryTotalBytes))"
      ]
      if let memHeadroom { memParts.append("\(memHeadroom)% headroom") }
      if let pressure = summary.memoryPressure { memParts.append("Pressure: \(pressure.displayName)") }
      if let swap = summary.swapUsedBytes, swap > 0 {
        memParts.append("Swap: \(ValueFormatting.bytes(swap))")
      }
      lines.append("- **Memory:** \(memParts.joined(separator: " · "))")
    }

    if let startup = volumes.first(where: \.isStartup) ?? volumes.first {
      lines.append(
        "- **Drive (\(startup.name)):** \(ValueFormatting.diskBytes(startup.freeBytes)) free of \(ValueFormatting.diskBytes(startup.totalBytes))"
      )
    }

    if let network {
      lines.append("- **Network:** \(ValueFormatting.networkThroughput(network))")
    }

    if let power {
      var powerParts = ["\(power.chargePercent)%", power.state.displayName]
      if let watts = power.powerWatts { powerParts.append(ValueFormatting.watts(watts)) }
      if let mins = power.timeRemainingMinutes {
        powerParts.append("\(ValueFormatting.durationMinutes(mins)) remaining")
      }
      lines.append("- **Power:** \(powerParts.joined(separator: " · "))")
    }

    if let cpuTemp = TemperaturePresentation.label(celsius: temperature?.cpuCelsius, locale: locale) {
      var thermalParts = ["CPU \(cpuTemp)"]
      if let gpuTemp = TemperaturePresentation.label(celsius: temperature?.gpuCelsius, locale: locale) {
        thermalParts.append("GPU \(gpuTemp)")
      }
      thermalParts.append("State: \(summary.thermalState.displayName)")
      lines.append("- **Thermal:** \(thermalParts.joined(separator: " · "))")
    } else {
      lines.append("- **Thermal State:** \(summary.thermalState.displayName)")
    }

    let topCPUList = topCPU.prefix(5)
    if !topCPUList.isEmpty {
      lines.append("")
      lines.append("### Top CPU")
      for group in topCPUList {
        let name = GroupRowPresentation.displayName(for: group)
        lines.append("- \(name): \(ValueFormatting.percent(group.cpuPercent)) (\(group.processCount) proc)")
      }
    }

    let topMemList = topMemory.prefix(5)
    if !topMemList.isEmpty {
      lines.append("")
      lines.append("### Top Memory")
      for group in topMemList {
        let name = GroupRowPresentation.displayName(for: group)
        let mem = ValueFormatting.memory(group.memoryBytes, metric: memoryMetric)
        lines.append("- \(name): \(mem) (\(group.processCount) proc)")
      }
    }

    return lines.joined(separator: "\n")
  }

  static func diagnosticsSummary(
    displayName: String = AppIdentity.displayName,
    versionDescription: String = AppIdentity.versionDescription,
    buildFlavor: String,
    osVersion: String = ProcessInfo.processInfo.operatingSystemVersionString,
    physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory,
    coreCount: Int = ProcessInfo.processInfo.processorCount
  ) -> String {
    [
      "\(displayName) \(versionDescription)",
      "Edition: \(buildFlavor)",
      "macOS: \(osVersion)",
      "Hardware: \(coreCount) cores · \(ValueFormatting.bytes(physicalMemoryBytes)) RAM",
    ].joined(separator: "\n")
  }
}

/// Shared AppKit utilities for clipboard copy and launching Activity Monitor.
@MainActor
enum SystemUtilities {
  static let activityMonitorBundleID = "com.apple.ActivityMonitor"
  static let activityMonitorFallbackURL = URL(
    fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")

  static func copyToPasteboard(_ text: String) {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
  }

  static func openActivityMonitor() {
    let url =
      NSWorkspace.shared.urlForApplication(withBundleIdentifier: activityMonitorBundleID)
      ?? activityMonitorFallbackURL
    let config = NSWorkspace.OpenConfiguration()
    config.activates = true
    NSWorkspace.shared.openApplication(at: url, configuration: config)
  }
}
