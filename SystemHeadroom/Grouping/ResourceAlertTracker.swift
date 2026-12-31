import Foundation

/// Host-level resource alerts complementing per-app sustained CPU alerts.
enum SystemAlertKind: String, Sendable, Equatable, Hashable {
  case memoryPressure
  case lowDiskSpace
  case thermalThrottling
  case driveHealth
}

struct SystemAlert: Sendable, Equatable {
  let id: String
  let kind: SystemAlertKind
  let title: String
  let body: String
}

struct SystemAlertPolicy: Sendable, Equatable {
  var memoryPressureEnabled: Bool = false
  var memorySustainSeconds: Int = 30
  var memoryCooldownSeconds: Int = 600

  var lowDiskSpaceEnabled: Bool = false
  /// Startup drive alert triggers below this many decimal gigabytes free (or <= 10% free).
  var lowDiskThresholdGB: Int = 20
  var lowDiskCooldownSeconds: Int = 3600

  var thermalAlertsEnabled: Bool = false
  var thermalSustainSeconds: Int = 60
  var thermalCooldownSeconds: Int = 600

  var driveHealthAlertsEnabled: Bool = false
  var driveHealthCooldownSeconds: Int = 86_400

  var anyEnabled: Bool {
    memoryPressureEnabled || lowDiskSpaceEnabled || thermalAlertsEnabled || driveHealthAlertsEnabled
  }
}

/// Pure, monotonic tracker for host-level resource alerts using
/// `SuspendingClock.Instant` so sleep/wake gaps never trigger false alerts.
struct ResourceAlertTracker: Sendable {
  private var episodeStarts: [String: SuspendingClock.Instant] = [:]
  private var notifiedEpisodes: Set<String> = []
  private var lastNotified: [String: SuspendingClock.Instant] = [:]

  init() {}

  mutating func observe(
    summary: SystemSummary,
    volumes: [VolumeSnapshot],
    driveHealth: [DriveHealth],
    at now: SuspendingClock.Instant,
    policy: SystemAlertPolicy
  ) -> [SystemAlert] {
    var alerts: [SystemAlert] = []

    // 1. Critical memory pressure
    let memKey = SystemAlertKind.memoryPressure.rawValue
    if policy.memoryPressureEnabled, summary.memoryPressure == .critical {
      if shouldFire(
        key: memKey, now: now, sustainSeconds: policy.memorySustainSeconds,
        cooldownSeconds: policy.memoryCooldownSeconds)
      {
        let swapPart = summary.swapUsedBytes.map { " Swap in use: \(ValueFormatting.bytes($0))." } ?? ""
        alerts.append(
          SystemAlert(
            id: memKey,
            kind: .memoryPressure,
            title: "Memory pressure is critical",
            body: "macOS is short on memory and apps may stall.\(swapPart)"))
      }
    } else {
      endEpisode(memKey)
    }

    // 2. Thermal throttling (Serious or Critical)
    let thermalKey = SystemAlertKind.thermalThrottling.rawValue
    if policy.thermalAlertsEnabled, summary.thermalState >= .serious {
      if shouldFire(
        key: thermalKey, now: now, sustainSeconds: policy.thermalSustainSeconds,
        cooldownSeconds: policy.thermalCooldownSeconds)
      {
        alerts.append(
          SystemAlert(
            id: thermalKey,
            kind: .thermalThrottling,
            title: "Thermal state is \(summary.thermalState.displayName.lowercased())",
            body: summary.thermalState.detail + "."))
      }
    } else {
      endEpisode(thermalKey)
    }

    // 3. Low startup drive space
    let diskKey = SystemAlertKind.lowDiskSpace.rawValue
    if policy.lowDiskSpaceEnabled, let startup = volumes.first(where: \.isStartup) {
      let thresholdBytes = UInt64(max(policy.lowDiskThresholdGB, 1)) * 1_000_000_000
      let freePct = DrivesPresentation.headroomPercent(volumes) ?? 100
      if startup.freeBytes < thresholdBytes || freePct <= 10 {
        if shouldFire(
          key: diskKey, now: now, sustainSeconds: 0,
          cooldownSeconds: policy.lowDiskCooldownSeconds)
        {
          alerts.append(
            SystemAlert(
              id: diskKey,
              kind: .lowDiskSpace,
              title: "\(startup.name) is low on space",
              body: "\(ValueFormatting.diskBytes(startup.freeBytes)) free (\(freePct)% remaining)."))
        }
      } else {
        endEpisode(diskKey)
      }
    } else if !policy.lowDiskSpaceEnabled {
      endEpisode(diskKey)
    }

    // 4. NVMe SMART warning (Direct only; driveHealth is empty in sandboxed builds)
    let warningDisks = driveHealth.filter(\.hasWarning)
    let activeWarningKeys = Set(
      warningDisks.enumerated().map { index, drive in
        "smart:\(drive.physicalDisk ?? String(index))"
      })
    for key in episodeStarts.keys where key.hasPrefix("smart:") && !activeWarningKeys.contains(key) {
      endEpisode(key)
    }
    if policy.driveHealthAlertsEnabled {
      for (index, drive) in warningDisks.enumerated() {
        let key = "smart:\(drive.physicalDisk ?? String(index))"
        if shouldFire(
          key: key, now: now, sustainSeconds: 0,
          cooldownSeconds: policy.driveHealthCooldownSeconds)
        {
          let diskLabel = drive.physicalDisk ?? "NVMe drive"
          alerts.append(
            SystemAlert(
              id: key,
              kind: .driveHealth,
              title: "SSD health warning on \(diskLabel)",
              body: "Drive reports \(drive.percentageUsed)% wear and \(drive.availableSparePercent)% spare capacity."))
        }
      }
    } else {
      for key in episodeStarts.keys where key.hasPrefix("smart:") {
        endEpisode(key)
      }
    }

    return alerts
  }

  private mutating func shouldFire(
    key: String,
    now: SuspendingClock.Instant,
    sustainSeconds: Int,
    cooldownSeconds: Int
  ) -> Bool {
    let start = episodeStarts[key] ?? now
    episodeStarts[key] = start
    guard start.duration(to: now) >= Duration.seconds(sustainSeconds) else { return false }
    guard !notifiedEpisodes.contains(key) else { return false }
    if let last = lastNotified[key], last.duration(to: now) < Duration.seconds(cooldownSeconds) {
      return false
    }
    notifiedEpisodes.insert(key)
    lastNotified[key] = now
    return true
  }

  private mutating func endEpisode(_ key: String) {
    episodeStarts[key] = nil
    notifiedEpisodes.remove(key)
  }
}
