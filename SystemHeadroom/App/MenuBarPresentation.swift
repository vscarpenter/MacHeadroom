import Foundation

/// What sits next to the System Headroom glyph in the macOS menu bar.
/// `iconOnly` is the default and pauses sampling while the popover is closed.
/// `adaptive` stays quiet when the Mac has plenty of room and surfaces
/// whichever resource constraint is tightest right now.
enum MenuBarDisplayMode: String, CaseIterable, Identifiable, Sendable, Equatable {
  case iconOnly
  case adaptive
  case cpuPercent
  case memoryHeadroom
  case network
  case battery
  case temperature

  var id: String { rawValue }

  var title: String {
    switch self {
    case .iconOnly: "Icon only"
    case .adaptive: "Adaptive (tightest resource)"
    case .cpuPercent: "CPU %"
    case .memoryHeadroom: "Memory headroom %"
    case .network: "Network rate"
    case .battery: "Battery %"
    case .temperature: "CPU temperature"
    }
  }

  static func availableModes(
    hasBattery: Bool,
    canReadTemperature: Bool
  ) -> [MenuBarDisplayMode] {
    var modes: [MenuBarDisplayMode] = [
      .iconOnly, .adaptive, .cpuPercent, .memoryHeadroom, .network,
    ]
    if hasBattery {
      modes.append(.battery)
    }
    if canReadTemperature {
      modes.append(.temperature)
    }
    return modes
  }
}

/// Pure formatting behind `SystemHeadroomApp.menuBarLabel`.
enum MenuBarPresentation {
  static func text(
    for mode: MenuBarDisplayMode,
    summary: SystemSummary,
    volumes: [VolumeSnapshot],
    network: NetworkThroughput?,
    power: PowerSnapshot?,
    temperature: TemperatureReading?,
    locale: Locale = .current
  ) -> String? {
    switch mode {
    case .iconOnly:
      return nil
    case .cpuPercent:
      guard let cpu = summary.cpuPercent, cpu.isFinite else { return nil }
      return "\(Int(max(0, cpu).rounded()))%"
    case .memoryHeadroom:
      if summary.memoryPressure == .critical {
        return "Mem!"
      }
      guard
        let headroom = ValueFormatting.headroomPercent(
          used: Double(summary.memoryUsedBytes),
          capacity: Double(summary.memoryTotalBytes))
      else { return nil }
      return "\(headroom)% Mem"
    case .network:
      guard let network else { return nil }
      if network.downloadBytesPerSecond >= network.uploadBytesPerSecond {
        return "↓ \(ValueFormatting.networkRate(network.downloadBytesPerSecond))"
      }
      return "↑ \(ValueFormatting.networkRate(network.uploadBytesPerSecond))"
    case .battery:
      guard let power else { return nil }
      return "\(power.chargePercent)%"
    case .temperature:
      return TemperaturePresentation.label(celsius: temperature?.cpuCelsius, locale: locale)
    case .adaptive:
      return adaptiveText(
        summary: summary, volumes: volumes, power: power,
        temperature: temperature, locale: locale)
    }
  }

  /// Surfaces only an active constraint, prioritized by severity:
  /// critical memory pressure -> serious/critical thermals -> sustained high
  /// CPU -> warning memory pressure -> low startup disk -> low battery.
  /// Returns nil (icon only) when everything has comfortable headroom.
  private static func adaptiveText(
    summary: SystemSummary,
    volumes: [VolumeSnapshot],
    power: PowerSnapshot?,
    temperature: TemperatureReading?,
    locale: Locale
  ) -> String? {
    if summary.memoryPressure == .critical {
      return "Mem!"
    }
    if summary.thermalState >= .serious {
      if let temp = TemperaturePresentation.label(celsius: temperature?.cpuCelsius, locale: locale) {
        return temp
      }
      return summary.thermalState == .critical ? "Hot!" : "Warm"
    }
    if let cpu = summary.cpuPercent, cpu.isFinite, cpu >= 80 {
      return "\(Int(cpu.rounded()))% CPU"
    }
    if summary.memoryPressure == .warning {
      return "Mem"
    }
    if let startupFree = DrivesPresentation.headroomPercent(volumes), startupFree <= 10 {
      return "\(startupFree)% Disk"
    }
    if let power, power.state == .battery, power.chargePercent <= 15 {
      return "\(power.chargePercent)% Bat"
    }
    return nil
  }

  static func accessibilityLabel(
    displayName: String,
    mode: MenuBarDisplayMode,
    text: String?
  ) -> String {
    guard let text else { return displayName }
    switch mode {
    case .cpuPercent:
      return "\(displayName), \(text.replacingOccurrences(of: "%", with: " percent")) CPU"
    case .battery:
      return "\(displayName), \(text) battery"
    default:
      return "\(displayName), \(text)"
    }
  }
}
