import Foundation
#if DIRECT_SMC_TEMPERATURE
  import IOKit
  import os
#endif

/// Whether this build may read CPU and GPU temperature. The read opens
/// the AppleSMC user client, and the App Sandbox denies that with
/// kIOReturnNotPermitted (SANDBOX_NOTES.md, December 20, 2026). The SMC
/// reader itself is compile-gated behind DIRECT_SMC_TEMPERATURE so Mac App
/// Store binaries carry no AppleSMC code; Direct builds still confirm the
/// sandbox is off at run time.
enum TemperatureCapability: Sendable, Equatable {
  case available
  case sandboxed

  #if DIRECT_SMC_TEMPERATURE
    static let current: TemperatureCapability =
      forSandboxedBuild(AppSandboxStatus.current == .enabled)
  #else
    static let current: TemperatureCapability = .sandboxed
  #endif

  static func forSandboxedBuild(_ isSandboxed: Bool) -> TemperatureCapability {
    isSandboxed ? .sandboxed : .available
  }
}

/// The hottest CPU sensor and the hottest GPU sensor, in degrees Celsius.
/// Either is nil when this Mac reports no usable key for it.
struct TemperatureReading: Sendable, Equatable {
  let cpuCelsius: Double?
  let gpuCelsius: Double?
}

/// One SMC key and the value it returned.
struct SMCTemperatureValue: Sendable, Equatable {
  let key: String
  let celsius: Double
}

/// SMC keys are four characters packed into 32 bits, first character in
/// the high byte.
enum SMCKeyCode {
  static func code(_ text: String) -> UInt32 {
    text.utf8.prefix(4).reduce(0) { ($0 << 8) | UInt32($1) }
  }

  static func string(_ code: UInt32) -> String {
    let shifts: [UInt32] = [24, 16, 8, 0]
    return String(decoding: shifts.map { UInt8(truncatingIfNeeded: code >> $0) }, as: UTF8.self)
  }
}

/// The pure half: which keys to read, and how their values become one
/// reading. Every rule here was measured on an M4 Pro
/// (Evidence/temperature-spike/spike-results.md).
enum TemperatureSelector {
  /// Performance cores, efficiency cores, and the GPU on M1/M2/M4/M5 chips.
  private static let performancePrefix = "Tp"
  private static let efficiencyPrefix = "Te"
  private static let graphicsPrefix = "Tg"

  /// Apple M3 chips place performance-core and GPU sensors under specific
  /// `Tf` keys rather than `Tp`/`Tg` (credited to exelban/stats's M3 sensor
  /// map; verified absent on M4 Pro where `TfC0`–`TfC4` exist instead).
  static let m3PerformanceKeys: Set<String> = [
    "Tf04", "Tf09", "Tf0A", "Tf0B", "Tf0D", "Tf0E",
    "Tf44", "Tf49", "Tf4A", "Tf4B", "Tf4D", "Tf4E",
  ]
  static let m3GraphicsKeys: Set<String> = [
    "Tf14", "Tf18", "Tf19", "Tf1A", "Tf24", "Tf28", "Tf29", "Tf2A",
  ]

  static let plausibleCelsius: ClosedRange<Double> = 10...150
  /// What a performance-core key reads while its cores sleep.
  static let sleepingCoreCelsius = 40.0

  static func isTemperatureKey(_ key: String) -> Bool {
    key.hasPrefix(performancePrefix) || key.hasPrefix(efficiencyPrefix)
      || key.hasPrefix(graphicsPrefix)
      || m3PerformanceKeys.contains(key) || m3GraphicsKeys.contains(key)
  }

  /// A sleeping performance core reads below 10 or exactly 40.0, so
  /// neither counts. An exact 40.0 from a live sensor is lost with it,
  /// and its neighbors are within a degree.
  static func isPlausible(_ celsius: Double) -> Bool {
    celsius.isFinite && plausibleCelsius.contains(celsius) && celsius != sleepingCoreCelsius
  }

  /// The hottest plausible key of each kind. Each sensor appears under
  /// two or three keys a fixed offset apart, and the hottest is the
  /// variant the SMC's own hottest-point key reports.
  ///
  /// CPU needs a recognized performance-core family (`Tp` or M3 `Tf` P-core
  /// keys) to exist, asleep or not. A chip that names its performance cores
  /// some other way would otherwise show its efficiency cores as the CPU's
  /// temperature, and those run cooler under load.
  static func reading(from values: [SMCTemperatureValue]) -> TemperatureReading {
    var hottestCPU: Double?
    var hottestGPU: Double?
    var hasPerformanceKeys = false
    for value in values {
      let isPerformance =
        value.key.hasPrefix(performancePrefix) || m3PerformanceKeys.contains(value.key)
      let isGraphics =
        value.key.hasPrefix(graphicsPrefix) || m3GraphicsKeys.contains(value.key)
      hasPerformanceKeys = hasPerformanceKeys || isPerformance
      guard isPlausible(value.celsius) else { continue }
      if isPerformance || value.key.hasPrefix(efficiencyPrefix) {
        hottestCPU = max(hottestCPU ?? value.celsius, value.celsius)
      } else if isGraphics {
        hottestGPU = max(hottestGPU ?? value.celsius, value.celsius)
      }
    }
    return TemperatureReading(
      cpuCelsius: hasPerformanceKeys ? hottestCPU : nil, gpuCelsius: hottestGPU)
  }
}

#if DIRECT_SMC_TEMPERATURE
  /// Reads the temperature keys from the SMC. It opens the connection on
  /// the first sample and keeps it, and it lists the keys once: the M4 Pro
  /// holds 1,728 keys and listing them took 5 to 7 ms.
  /// Create one only when TemperatureCapability is available.
  final class SMCTemperatureSampler: Sendable {
    private struct Key: Sendable {
      let code: UInt32
      let name: String
    }

    private struct State: Sendable {
      var connection: io_connect_t = 0
      var keys: [Key] = []
      /// Set when the SMC would not open or holds no temperature key, so
      /// a Mac without one is asked once and not on every read.
      var isUnavailable = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "hardware")
    /// No SMC measured holds more than a few thousand keys. The cap keeps
    /// a garbage count from starting a very long loop.
    private static let maximumKeyCount: UInt32 = 20_000

    deinit {
      HeadroomSMCClose(state.withLock { $0.connection })
    }

    /// nil when this Mac has no readable SMC or no temperature key.
    func sample() -> TemperatureReading? {
      state.withLock { current in
        guard !current.isUnavailable else { return nil }
        if current.connection == 0 {
          var connection: io_connect_t = 0
          let result = HeadroomSMCOpen(&connection)
          guard result == KERN_SUCCESS else {
            current.isUnavailable = true
            Self.log.notice("SMC open failed (\(result)); temperature unavailable")
            return nil
          }
          let keys = Self.temperatureKeys(connection)
          Self.log.notice("SMC lists \(keys.count) CPU and GPU temperature key(s)")
          guard !keys.isEmpty else {
            HeadroomSMCClose(connection)
            current.isUnavailable = true
            return nil
          }
          current.connection = connection
          current.keys = keys
        }
        return TemperatureSelector.reading(
          from: Self.values(current.connection, keys: current.keys))
      }
    }

    /// Every float key in the three families. One pass over the SMC's
    /// whole key list.
    private static func temperatureKeys(_ connection: io_connect_t) -> [Key] {
      var count: UInt32 = 0
      guard HeadroomSMCKeyCount(connection, &count) else { return [] }
      let floatType = SMCKeyCode.code("flt ")
      var keys: [Key] = []
      for index in 0..<min(count, maximumKeyCount) {
        var code: UInt32 = 0
        guard HeadroomSMCKeyAtIndex(connection, index, &code) else { continue }
        let name = SMCKeyCode.string(code)
        guard TemperatureSelector.isTemperatureKey(name) else { continue }
        var type: UInt32 = 0
        var size: UInt32 = 0
        guard HeadroomSMCKeyInfo(connection, code, &type, &size), type == floatType, size == 4
        else { continue }
        keys.append(Key(code: code, name: name))
      }
      return keys
    }

    private static func values(_ connection: io_connect_t, keys: [Key]) -> [SMCTemperatureValue] {
      keys.compactMap { key in
        var value: Float = 0
        guard HeadroomSMCReadFloat(connection, key.code, &value) else { return nil }
        return SMCTemperatureValue(key: key.name, celsius: Double(value))
      }
    }
  }
#endif
