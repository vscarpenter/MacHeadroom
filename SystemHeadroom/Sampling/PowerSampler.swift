import Foundation
import IOKit
import IOKit.ps

/// High-level battery power state on a portable Mac.
enum PowerSourceState: Sendable, Equatable {
  case battery
  case charging
  case pluggedNotCharging
  case charged

  var displayName: String {
    switch self {
    case .battery: "On battery"
    case .charging: "Charging"
    case .pluggedNotCharging: "Plugged in"
    case .charged: "Charged"
    }
  }
}

/// Battery and power telemetry for portable Macs. Always `nil` on desktop Macs
/// without an installed battery (`BatteryInstalled == false`), so the Power
/// tab stays hidden there.
struct PowerSnapshot: Sendable, Equatable {
  let chargePercent: Int
  let state: PowerSourceState
  /// Magnitude of real-time battery power flow in watts (discharge on battery,
  /// charge intake while charging), or nil when unavailable or near zero.
  let powerWatts: Double?
  /// Estimated minutes remaining to empty (on battery) or to full (charging).
  let timeRemainingMinutes: Int?
  /// Maximum capacity as a percentage of original design capacity (0...100).
  let healthPercent: Int?
  let cycleCount: Int?
  /// Connected AC power adapter rating in watts when externally powered.
  let adapterWatts: Int?
  let isLowPowerMode: Bool
}

/// Pure parser turning `AppleSmartBattery` IORegistry properties and
/// `IOPowerSources` descriptions into a `PowerSnapshot`.
enum PowerParser {
  private static let maxPlausibleMinutes = 6_000

  static func parse(
    registryProperties: [String: Any]?,
    iopsDescription: [String: Any]?,
    isLowPowerMode: Bool
  ) -> PowerSnapshot? {
    // Phase 0 gotcha (Dec 30, 2026): desktop Macs still expose an
    // AppleSmartBattery registry node with BatteryInstalled = 0 and
    // ExternalConnected = 1. Require an installed battery or IOPS internal
    // battery source before returning a snapshot.
    let installedFromRegistry = boolValue(registryProperties?["BatteryInstalled"])
    let hasInternalIOPS =
      (iopsDescription?[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType
    guard installedFromRegistry == true || hasInternalIOPS else {
      return nil
    }

    let chargePercent = resolvedChargePercent(
      registry: registryProperties, iops: iopsDescription)
    guard let chargePercent else { return nil }

    let isCharging =
      boolValue(iopsDescription?[kIOPSIsChargingKey])
      ?? boolValue(registryProperties?["IsCharging"])
      ?? false
    let isCharged =
      boolValue(iopsDescription?[kIOPSIsChargedKey])
      ?? boolValue(registryProperties?["FullyCharged"])
      ?? false
    let externalConnected =
      ((iopsDescription?[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue)
      || (boolValue(registryProperties?["ExternalConnected"]) ?? false)

    let state: PowerSourceState
    if isCharging {
      state = .charging
    } else if externalConnected {
      state = (isCharged || chargePercent >= 100) ? .charged : .pluggedNotCharging
    } else {
      state = .battery
    }

    let timeRemainingMinutes = resolvedTimeMinutes(
      state: state, registry: registryProperties, iops: iopsDescription)

    let powerWatts = resolvedWatts(registry: registryProperties)
    let healthPercent = resolvedHealthPercent(registry: registryProperties)
    let cycleCount = intValue(registryProperties?["CycleCount"]).flatMap { $0 >= 0 ? $0 : nil }
    let adapterWatts = resolvedAdapterWatts(
      externalConnected: externalConnected, registry: registryProperties)

    return PowerSnapshot(
      chargePercent: chargePercent,
      state: state,
      powerWatts: powerWatts,
      timeRemainingMinutes: timeRemainingMinutes,
      healthPercent: healthPercent,
      cycleCount: cycleCount,
      adapterWatts: adapterWatts,
      isLowPowerMode: isLowPowerMode
    )
  }

  private static func resolvedChargePercent(
    registry: [String: Any]?, iops: [String: Any]?
  ) -> Int? {
    if let cur = intValue(iops?[kIOPSCurrentCapacityKey]),
      let maxCap = intValue(iops?[kIOPSMaxCapacityKey]),
      maxCap > 0
    {
      let pct = Int((Double(cur) / Double(maxCap) * 100).rounded())
      return min(max(pct, 0), 100)
    }
    if let cur = intValue(registry?["CurrentCapacity"]),
      let maxCap = intValue(registry?["MaxCapacity"]),
      maxCap > 0
    {
      let pct = Int((Double(cur) / Double(maxCap) * 100).rounded())
      return min(max(pct, 0), 100)
    }
    if let cur = intValue(registry?["AppleRawCurrentCapacity"]),
      let maxCap = intValue(registry?["AppleRawMaxCapacity"]),
      maxCap > 0
    {
      let pct = Int((Double(cur) / Double(maxCap) * 100).rounded())
      return min(max(pct, 0), 100)
    }
    return nil
  }

  private static func resolvedTimeMinutes(
    state: PowerSourceState,
    registry: [String: Any]?,
    iops: [String: Any]?
  ) -> Int? {
    let raw: Int?
    switch state {
    case .battery:
      raw =
        validMinutes(intValue(iops?[kIOPSTimeToEmptyKey]))
        ?? validMinutes(intValue(registry?["AvgTimeToEmpty"]))
        ?? validMinutes(intValue(registry?["TimeRemaining"]))
    case .charging:
      raw =
        validMinutes(intValue(iops?[kIOPSTimeToFullChargeKey]))
        ?? validMinutes(intValue(registry?["AvgTimeToFull"]))
    case .pluggedNotCharging, .charged:
      raw = nil
    }
    return raw
  }

  private static func validMinutes(_ value: Int?) -> Int? {
    guard let value, value > 0, value < maxPlausibleMinutes else { return nil }
    return value
  }

  private static func resolvedWatts(registry: [String: Any]?) -> Double? {
    guard let voltageMV = signedInt64Value(registry?["Voltage"]), voltageMV > 0,
      let amperageMA =
        signedInt64Value(registry?["InstantAmperage"])
        ?? signedInt64Value(registry?["Amperage"])
    else { return nil }
    let watts = abs(Double(voltageMV) * Double(amperageMA)) / 1_000_000.0
    guard watts.isFinite, watts >= 0.05, watts <= 300 else { return nil }
    return watts
  }

  private static func resolvedHealthPercent(registry: [String: Any]?) -> Int? {
    guard let rawMax = intValue(registry?["AppleRawMaxCapacity"]), rawMax > 0,
      let design = intValue(registry?["DesignCapacity"]), design > 0
    else { return nil }
    let pct = Int((Double(rawMax) / Double(design) * 100).rounded())
    return min(max(pct, 0), 100)
  }

  private static func resolvedAdapterWatts(
    externalConnected: Bool, registry: [String: Any]?
  ) -> Int? {
    guard externalConnected,
      let adapter = registry?["AdapterDetails"] as? [String: Any],
      let watts = intValue(adapter["Watts"]), watts > 0
    else { return nil }
    return watts
  }

  private static func boolValue(_ raw: Any?) -> Bool? {
    if let b = raw as? Bool { return b }
    if let n = raw as? NSNumber { return n.boolValue }
    return nil
  }

  private static func intValue(_ raw: Any?) -> Int? {
    guard let n = raw as? NSNumber else { return nil }
    // Distinguish CFBoolean from integer numbers.
    if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
    return n.intValue
  }

  private static func signedInt64Value(_ raw: Any?) -> Int64? {
    guard let n = raw as? NSNumber else { return nil }
    if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
    return n.int64Value
  }
}

/// Live reader for battery and power telemetry. Uses only public `IOPowerSources`
/// and `AppleSmartBattery` IORegistry properties (verified sandbox-safe on
/// December 30, 2026; SANDBOX_NOTES.md).
enum PowerSampler {
  static func hasBattery() -> Bool {
    sample() != nil
  }

  static func sample() -> PowerSnapshot? {
    let iops = readInternalBatteryDescription()
    let registry = readSmartBatteryProperties()
    return PowerParser.parse(
      registryProperties: registry,
      iopsDescription: iops,
      isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
    )
  }

  private static func readInternalBatteryDescription() -> [String: Any]? {
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
      let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
    else { return nil }
    for source in list {
      guard
        let desc = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue()
          as? [String: Any]
      else { continue }
      if (desc[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType {
        return desc
      }
    }
    return nil
  }

  private static func readSmartBatteryProperties() -> [String: Any]? {
    let service = IOServiceGetMatchingService(
      kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
    guard service != IO_OBJECT_NULL else { return nil }
    defer { IOObjectRelease(service) }
    var propsRef: Unmanaged<CFMutableDictionary>?
    let kr = IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0)
    guard kr == KERN_SUCCESS, let props = propsRef?.takeRetainedValue() as? [String: Any] else {
      return nil
    }
    return props
  }
}
