import Foundation

/// One row of the GPU or Drives pane. Both popover appearances draw the
/// same values, so every string and number is decided here, away from
/// SwiftUI, where a fixture can pin it.
struct StatRow: Sendable, Equatable, Identifiable {
  let id: String
  /// SF Symbol name for the row's icon.
  let symbol: String
  let title: String
  let subtitle: String
  let value: String
  /// The share that is used, 0 through 1. Every bar in these panes
  /// means the same thing. nil draws no bar.
  let usedFraction: Double?
  let isAccented: Bool
  var accessibilityLabelOverride: String? = nil

  var accessibilityLabel: String {
    accessibilityLabelOverride ?? "\(title), \(value), \(subtitle)"
  }
}

/// What a hardware pane draws. A missing reading means one of two
/// things: nothing has been sampled yet, or this Mac does not report it.
/// The popover opens before the first sample lands, so the two must not
/// share a message.
enum HardwarePaneState: Sendable, Equatable {
  case waiting
  case unavailable
  case ready

  static let waitingDetail = "Waiting for the first sample"
}

/// What the "Top GPU apps" ranking draws under the stat rows.
enum GPURankingState: Sendable, Equatable {
  /// The driver publishes no per-app GPU time on this Mac.
  case unreported
  /// The counters do not yet span a usable window.
  case measuring
  /// Measured, and no app is above the display floor.
  case idle
  case ranked
}

/// How a temperature reads in a row or a header line.
enum TemperaturePresentation {
  /// In the unit the reader's region uses, rounded to a whole degree.
  /// nil when there is no reading, so the caller shows nothing.
  static func label(celsius: Double?, locale: Locale) -> String? {
    guard let celsius, celsius.isFinite else { return nil }
    return ValueFormatting.temperature(celsius: Int(celsius.rounded()), locale: locale)
  }
}

/// The CPU tab has no stat rows, so its temperature (or elevated macOS
/// thermal state when SMC temperature is absent) rides the header.
enum CPUPresentation {
  /// Porcelain's detail line: "34.2% in use · 12.8 GB of 36 GB · 44°C"
  /// (or "… · Thermal: Serious" when no SMC reading is available and macOS
  /// reports elevated thermal pressure).
  static func usageDetail(
    _ summary: SystemSummary, temperatureCelsius: Double?, locale: Locale
  ) -> String {
    var parts = ["\(ValueFormatting.percent(summary.cpuPercent)) in use"]
    if summary.memoryTotalBytes > 0 {
      parts.append(
        "\(ValueFormatting.bytes(summary.memoryUsedBytes)) of "
          + ValueFormatting.bytes(summary.memoryTotalBytes))
    }
    if let temperature = TemperaturePresentation.label(
      celsius: temperatureCelsius, locale: locale)
    {
      parts.append(temperature)
    } else if summary.thermalState > .nominal {
      parts.append("Thermal: \(summary.thermalState.displayName)")
    }
    return parts.joined(separator: " · ")
  }

  /// Classic's leading header label: "34.2% CPU · 44°C" (or "34.2% CPU · Serious"
  /// when thermal state is elevated without an SMC temperature reading).
  static func classicLabel(
    cpuPercent: Double?,
    temperatureCelsius: Double?,
    thermalState: ThermalStateLevel = .nominal,
    locale: Locale
  ) -> String {
    let cpu = "\(ValueFormatting.percent(cpuPercent)) CPU"
    if let temperature = TemperaturePresentation.label(
      celsius: temperatureCelsius, locale: locale)
    {
      return "\(cpu) · \(temperature)"
    }
    if thermalState > .nominal {
      return "\(cpu) · \(thermalState.displayName)"
    }
    return cpu
  }
}

enum GPUPresentation {
  static func rankingState(gpu: GPUSample, apps: [GPUAppUsage]?) -> GPURankingState {
    guard gpu.reportsProcessUsage else { return .unreported }
    guard let apps else { return .measuring }
    return apps.isEmpty ? .idle : .ranked
  }

  static func paneState(gpu: GPUSample?, hasSampled: Bool) -> HardwarePaneState {
    if gpu != nil { return .ready }
    return hasSampled ? .unavailable : .waiting
  }

  static func headroomPercent(_ gpu: GPUSample?) -> Int? {
    ValueFormatting.headroomPercent(used: gpu?.utilizationPercent, capacity: 100)
  }

  static func usageDetail(_ gpu: GPUSample?, hasSampled: Bool = true) -> String {
    guard let gpu else {
      return hasSampled ? "GPU statistics unavailable" : HardwarePaneState.waitingDetail
    }
    let inUse = "\(ValueFormatting.percent(gpu.utilizationPercent)) in use"
    guard let allocated = gpu.allocatedMemoryBytes else { return inUse }
    return "\(inUse) · \(ValueFormatting.bytes(allocated)) GPU memory"
  }

  /// Utilization, then GPU memory when the driver reports it, then
  /// temperature when this build may read it (or macOS's public thermal state
  /// when passed for builds without SMC temperature).
  /// `installedMemoryBytes` is the Mac's memory: on Apple silicon the
  /// GPU allocates out of it, so that is the honest scale for the bar.
  static func statRows(
    _ gpu: GPUSample, installedMemoryBytes: UInt64, temperatureCelsius: Double? = nil,
    thermalState: ThermalStateLevel? = nil,
    locale: Locale = .current
  ) -> [StatRow] {
    var rows = [
      StatRow(
        id: "gpu-utilization",
        symbol: "cpu",
        title: "GPU Utilization",
        subtitle: utilizationSubtitle(gpu),
        value: ValueFormatting.percent(gpu.utilizationPercent),
        usedFraction: min(max(gpu.utilizationPercent / 100, 0), 1),
        isAccented: true)
    ]
    if let allocated = gpu.allocatedMemoryBytes {
      let isDiscrete = gpu.isDedicatedVRAM || gpu.totalVRAMBytes != nil
      let capacity = isDiscrete ? (gpu.totalVRAMBytes ?? 0) : installedMemoryBytes
      let subtitle: String
      if let inUse = gpu.inUseMemoryBytes {
        subtitle = "\(ValueFormatting.bytes(inUse)) in active use"
      } else if isDiscrete {
        subtitle = "Discrete video memory"
      } else {
        subtitle = "Shared with system memory"
      }
      rows.append(
        StatRow(
          id: "gpu-memory",
          symbol: "memorychip",
          title: "GPU Memory",
          subtitle: subtitle,
          value: ValueFormatting.bytes(allocated),
          usedFraction: capacity > 0
            ? min(Double(allocated) / Double(capacity), 1) : nil,
          isAccented: false))
    }
    if let temperature = TemperaturePresentation.label(
      celsius: temperatureCelsius, locale: locale)
    {
      rows.append(
        StatRow(
          id: "gpu-temperature",
          symbol: "thermometer.medium",
          title: "GPU Temperature",
          subtitle: "Hottest GPU sensor",
          value: temperature,
          usedFraction: nil,
          isAccented: false))
    } else if let thermalState {
      rows.append(
        StatRow(
          id: "thermal-state",
          symbol: "thermometer.medium",
          title: "Thermal State",
          subtitle: thermalState.detail,
          value: thermalState.displayName,
          usedFraction: nil,
          isAccented: thermalState >= .serious))
    }
    return rows
  }

  private static func utilizationSubtitle(_ gpu: GPUSample) -> String {
    let breakdown = [
      gpu.rendererPercent.map { "Renderer \(ValueFormatting.percent($0))" },
      gpu.tilerPercent.map { "Tiler \(ValueFormatting.percent($0))" },
    ].compactMap { $0 }
    if !breakdown.isEmpty { return breakdown.joined(separator: " · ") }

    let chip = [
      gpu.model,
      gpu.coreCount.map { $0 == 1 ? "1 core" : "\($0) cores" },
    ].compactMap { $0 }
    return chip.isEmpty ? "Graphics processor" : chip.joined(separator: " · ")
  }
}

enum DrivesPresentation {
  static func paneState(volumes: [VolumeSnapshot], hasSampled: Bool) -> HardwarePaneState {
    if !volumes.isEmpty { return .ready }
    return hasSampled ? .unavailable : .waiting
  }

  static func headroomPercent(_ volumes: [VolumeSnapshot]) -> Int? {
    guard let startup = volumes.first(where: \.isStartup) else { return nil }
    return ValueFormatting.headroomPercent(
      used: Double(startup.usedBytes), capacity: Double(startup.totalBytes))
  }

  static func usageDetail(_ volumes: [VolumeSnapshot], hasSampled: Bool = true) -> String {
    guard let startup = volumes.first(where: \.isStartup) else {
      guard hasSampled else { return HardwarePaneState.waitingDetail }
      // The headline is the startup drive's. Other drives may still be
      // listed below, so only an empty list is "Drives unavailable".
      return volumes.isEmpty ? "Drives unavailable" : "Startup drive unavailable"
    }
    let place =
      switch startup.location {
      case .internal: "internal"
      case .external: "external"
      case .unknown: "total"
      }
    return "\(ValueFormatting.diskBytes(startup.usedBytes)) in use · "
      + "\(ValueFormatting.diskBytes(startup.totalBytes)) \(place)"
  }

  /// "Internal SSD · 994.66 GB · APFS". An internal drive ends with its
  /// format; an external one ends with its bus when the registry names
  /// it, since the bus is what the reader can act on.
  static func kindLine(_ volume: VolumeSnapshot) -> String {
    let kind: String
    switch (volume.location, volume.medium) {
    case (.internal, .solidState): kind = "Internal SSD"
    case (.internal, .rotational): kind = "Internal HDD"
    case (.internal, nil): kind = "Internal"
    case (.external, .solidState): kind = "External SSD"
    case (.external, .rotational): kind = "External HDD"
    case (.external, nil): kind = "External"
    case (.unknown, _): kind = "Drive"
    }
    let tail =
      volume.location == .external
      ? volume.interconnect ?? volume.formatDescription : volume.formatDescription
    return [kind, ValueFormatting.diskBytes(volume.totalBytes), tail]
      .compactMap { $0 }
      .joined(separator: " · ")
  }

  /// Volumes, then one activity row per physical disk, then the health
  /// rows. `health` is empty in the sandboxed build, so that build
  /// simply has no health rows.
  static func rows(
    volumes: [VolumeSnapshot],
    activity: [String: DiskActivity],
    health: [DriveHealth],
    locale: Locale
  ) -> [StatRow] {
    var rows = volumes.map { volume in
      StatRow(
        id: volume.id,
        symbol: volume.location == .external ? "externaldrive" : "internaldrive",
        title: volume.name,
        subtitle: kindLine(volume),
        value: "\(ValueFormatting.diskBytes(volume.freeBytes)) free",
        usedFraction: volume.usedFraction,
        isAccented: volume.isStartup)
    }

    var disksInOrder: [String] = []
    var namesByDisk: [String: [String]] = [:]
    for volume in volumes {
      guard let disk = volume.physicalDisk else { continue }
      if namesByDisk[disk] == nil { disksInOrder.append(disk) }
      namesByDisk[disk, default: []].append(volume.name)
    }

    for disk in disksInOrder {
      let subtitle = (namesByDisk[disk] ?? []).joined(separator: ", ")
      let diskActivity = activity[disk]
      let spoken =
        subtitle.isEmpty
        ? "Disk Activity, \(ValueFormatting.spokenThroughput(diskActivity))"
        : "Disk Activity, \(subtitle), \(ValueFormatting.spokenThroughput(diskActivity))"
      rows.append(
        StatRow(
          id: "activity:\(disk)",
          symbol: "waveform.path.ecg",
          title: "Disk Activity",
          subtitle: subtitle,
          value: ValueFormatting.throughput(diskActivity),
          usedFraction: nil,
          isAccented: false,
          accessibilityLabelOverride: spoken))
    }

    for (index, drive) in health.enumerated() {
      let driveName =
        drive.physicalDisk.flatMap { namesByDisk[$0] }?.joined(separator: ", ") ?? "NVMe drive"
      let healthID = drive.physicalDisk.map { "health:\($0)" } ?? "health:\(index)"
      rows.append(
        StatRow(
          id: healthID,
          symbol: "heart",
          title: "SSD Health",
          subtitle: "\(driveName) · \(drive.hasWarning ? "Warning reported" : "No warnings") · "
            + "\(drive.percentageUsed)% wear",
          value: drive.hasWarning ? "Check drive" : "Healthy",
          usedFraction: min(max(Double(drive.percentageUsed) / 100, 0), 1),
          isAccented: drive.hasWarning))
      if let celsius = drive.temperatureCelsius {
        let temperatureID =
          drive.physicalDisk.map { "temperature:\($0)" } ?? "temperature:\(index)"
        rows.append(
          StatRow(
            id: temperatureID,
            symbol: "thermometer.medium",
            title: "Drive Temperature",
            subtitle: driveName,
            value: ValueFormatting.temperature(celsius: celsius, locale: locale),
            usedFraction: nil,
            isAccented: false))
      }
    }
    return rows
  }
}

enum NetworkPresentation {
  static func usageDetail(
    throughput: NetworkThroughput?,
    portGroups: [PortGroup]?,
    hasSampled: Bool
  ) -> String {
    guard hasSampled else { return HardwarePaneState.waitingDetail }
    var parts: [String] = []
    if let throughput {
      parts.append(ValueFormatting.networkThroughput(throughput))
    }
    if let rows = portGroups {
      let processWord = rows.count == 1 ? "process" : "processes"
      parts.append("\(rows.count) \(processWord) listening")
    } else if parts.isEmpty {
      return "Network statistics unavailable"
    }
    return parts.joined(separator: " · ")
  }

  static func throughputRow(_ throughput: NetworkThroughput?) -> StatRow {
    let subtitle: String
    if let interfaces = throughput?.activeInterfaces, !interfaces.isEmpty {
      subtitle = interfaces.joined(separator: ", ")
    } else if throughput != nil {
      subtitle = "Active interfaces"
    } else {
      subtitle = "Measuring…"
    }
    return StatRow(
      id: "network-throughput",
      symbol: "arrow.up.arrow.down",
      title: "Network Activity",
      subtitle: subtitle,
      value: ValueFormatting.networkThroughput(throughput),
      usedFraction: nil,
      isAccented: false,
      accessibilityLabelOverride:
        "Network Activity, \(subtitle), \(ValueFormatting.spokenNetworkThroughput(throughput))")
  }
}

enum PowerPresentation {
  static func paneState(power: PowerSnapshot?, hasSampled: Bool) -> HardwarePaneState {
    if power != nil { return .ready }
    return hasSampled ? .unavailable : .waiting
  }

  static func headroomPercent(_ power: PowerSnapshot?) -> Int? {
    power?.chargePercent
  }

  static func usageDetail(_ power: PowerSnapshot?, hasSampled: Bool = true) -> String {
    guard let power else {
      return hasSampled ? "No battery detected" : HardwarePaneState.waitingDetail
    }
    var parts = [power.state.displayName]
    if let watts = power.powerWatts {
      parts.append(ValueFormatting.watts(watts))
    }
    if let minutes = power.timeRemainingMinutes {
      let suffix = power.state == .charging ? "to full" : "left"
      parts.append("\(ValueFormatting.durationMinutes(minutes)) \(suffix)")
    }
    return parts.joined(separator: " · ")
  }

  static func rows(_ power: PowerSnapshot) -> [StatRow] {
    let batterySymbol: String
    switch power.state {
    case .charging:
      batterySymbol = "battery.100.bolt"
    case .charged, .pluggedNotCharging:
      batterySymbol = "powerplug"
    case .battery:
      switch power.chargePercent {
      case 0...15: batterySymbol = "battery.0"
      case 16...35: batterySymbol = "battery.25"
      case 36...65: batterySymbol = "battery.50"
      case 66...89: batterySymbol = "battery.75"
      default: batterySymbol = "battery.100"
      }
    }

    var chargeSubtitleParts = [power.state.displayName]
    if let minutes = power.timeRemainingMinutes {
      let suffix = power.state == .charging ? "to full" : "remaining"
      chargeSubtitleParts.append("\(ValueFormatting.durationMinutes(minutes)) \(suffix)")
    }
    if power.isLowPowerMode {
      chargeSubtitleParts.append("Low Power Mode")
    }

    var rows: [StatRow] = [
      StatRow(
        id: "power-battery",
        symbol: batterySymbol,
        title: "Battery",
        subtitle: chargeSubtitleParts.joined(separator: " · "),
        value: "\(power.chargePercent)%",
        usedFraction: min(max(Double(power.chargePercent) / 100, 0), 1),
        isAccented: power.state == .battery && power.chargePercent <= 20)
    ]

    if let watts = power.powerWatts {
      let powerSubtitle: String
      switch power.state {
      case .battery:
        powerSubtitle = "Drawing from battery"
      case .charging:
        if let adapter = power.adapterWatts {
          powerSubtitle = "Charging · \(adapter) W adapter"
        } else {
          powerSubtitle = "Charging battery"
        }
      case .pluggedNotCharging, .charged:
        if let adapter = power.adapterWatts {
          powerSubtitle = "\(adapter) W power adapter"
        } else {
          powerSubtitle = "External power"
        }
      }
      rows.append(
        StatRow(
          id: "power-watts",
          symbol: "bolt.fill",
          title: power.state == .charging ? "Charge Rate" : "Power Draw",
          subtitle: powerSubtitle,
          value: ValueFormatting.watts(watts),
          usedFraction: nil,
          isAccented: false))
    } else if let adapter = power.adapterWatts {
      rows.append(
        StatRow(
          id: "power-adapter",
          symbol: "powerplug",
          title: "Power Adapter",
          subtitle: power.state.displayName,
          value: "\(adapter) W",
          usedFraction: nil,
          isAccented: false))
    }

    if let health = power.healthPercent {
      let cycleText = power.cycleCount.map { $0 == 1 ? "1 cycle" : "\($0) cycles" }
      rows.append(
        StatRow(
          id: "power-health",
          symbol: "heart",
          title: "Battery Health",
          subtitle: cycleText ?? "Maximum capacity",
          value: "\(health)%",
          usedFraction: min(max(Double(health) / 100, 0), 1),
          isAccented: health < 80))
    } else if let cycles = power.cycleCount {
      rows.append(
        StatRow(
          id: "power-cycles",
          symbol: "arrow.triangle.2.circlepath",
          title: "Cycle Count",
          subtitle: "Battery charge cycles",
          value: "\(cycles)",
          usedFraction: nil,
          isAccented: false))
    }

    return rows
  }
}
