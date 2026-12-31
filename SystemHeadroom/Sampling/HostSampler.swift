import Darwin
import Foundation

struct HostCPUTicks: Sendable, Equatable {
  let user: UInt32
  let system: UInt32
  let idle: UInt32
  let nice: UInt32

  var totalTicks: UInt64 {
    UInt64(user) + UInt64(system) + UInt64(idle) + UInt64(nice)
  }

  var busyTicks: UInt64 {
    UInt64(user) + UInt64(system) + UInt64(nice)
  }
}

struct HostMemorySnapshot: Sendable, Equatable {
  let totalBytes: UInt64
  let usedBytes: UInt64
}

/// kern.memorystatus_vm_pressure_level as macOS reports it: 1 normal,
/// 2 warning, 4 critical. Any other value (a future level, a failed read)
/// maps to nil and the badge shows Unknown rather than guessing.
enum MemoryPressureLevel: Sendable, Equatable {
  case normal
  case warning
  case critical

  init?(rawPressure: Int32) {
    switch rawPressure {
    case 1: self = .normal
    case 2: self = .warning
    case 4: self = .critical
    default: return nil
    }
  }

  var displayName: String {
    switch self {
    case .normal: "Normal"
    case .warning: "Warning"
    case .critical: "Critical"
    }
  }
}

struct HostSwapSnapshot: Sendable, Equatable {
  let usedBytes: UInt64
  let totalBytes: UInt64
}

/// Public macOS thermal state (`ProcessInfo.processInfo.thermalState`),
/// available identically in both the Mac App Store and Direct editions.
enum ThermalStateLevel: Int, Sendable, Equatable, Comparable {
  case nominal = 0
  case fair = 1
  case serious = 2
  case critical = 3

  init(_ state: ProcessInfo.ThermalState) {
    switch state {
    case .nominal: self = .nominal
    case .fair: self = .fair
    case .serious: self = .serious
    case .critical: self = .critical
    @unknown default: self = .nominal
    }
  }

  var displayName: String {
    switch self {
    case .nominal: "Nominal"
    case .fair: "Fair"
    case .serious: "Serious"
    case .critical: "Critical"
    }
  }

  var detail: String {
    switch self {
    case .nominal: "System thermals within normal limits"
    case .fair: "Warm; fans may spin up"
    case .serious: "Hot; macOS may throttle performance"
    case .critical: "Thermal limit reached; performance throttled"
    }
  }

  static func < (lhs: Self, rhs: Self) -> Bool {
    lhs.rawValue < rhs.rawValue
  }
}

enum HostSampler {
  /// Unlike `mach_task_self_`, `mach_host_self()` creates a send-right user
  /// reference on every call. Cache a single send right for the lifetime of the
  /// process (the host name port is boot-constant) so long-running sessions
  /// never leak urefs and never touch the non-concurrency-safe `mach_task_self_`
  /// global under Swift 6.
  private static let hostPort: mach_port_t = mach_host_self()

  /// Boot-constant values read once rather than every tick.
  private static let pageSize: vm_size_t? = {
    var value: vm_size_t = 0
    guard host_page_size(hostPort, &value) == KERN_SUCCESS, value > 0 else { return nil }
    return value
  }()

  private static let totalMemoryBytes: UInt64? = {
    var value: UInt64 = 0
    var size = MemoryLayout<UInt64>.size
    guard sysctlbyname("hw.memsize", &value, &size, nil, 0) == 0,
      size == MemoryLayout<UInt64>.size,
      value > 0
    else { return nil }
    return value
  }()

  static func sampleCPUTicks() -> HostCPUTicks? {
    var cpuLoad = host_cpu_load_info_data_t()
    var count = mach_msg_type_number_t(
      MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size
    )
    let result = withUnsafeMutablePointer(to: &cpuLoad) { pointer -> kern_return_t in
      pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPointer in
        host_statistics(hostPort, HOST_CPU_LOAD_INFO, intPointer, &count)
      }
    }
    guard result == KERN_SUCCESS else { return nil }
    return HostCPUTicks(
      user: cpuLoad.cpu_ticks.0,
      system: cpuLoad.cpu_ticks.1,
      idle: cpuLoad.cpu_ticks.2,
      nice: cpuLoad.cpu_ticks.3
    )
  }

  static func sampleMemory() -> HostMemorySnapshot? {
    var stats = vm_statistics64_data_t()
    var count = mach_msg_type_number_t(
      MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size
    )
    let statsResult = withUnsafeMutablePointer(to: &stats) { pointer -> kern_return_t in
      pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPointer in
        host_statistics64(hostPort, HOST_VM_INFO64, intPointer, &count)
      }
    }
    guard statsResult == KERN_SUCCESS,
      let pageSize,
      let totalBytes = totalMemoryBytes
    else {
      return nil
    }

    let usedPages =
      UInt64(stats.active_count) + UInt64(stats.wire_count)
      + UInt64(stats.compressor_page_count)
    return HostMemorySnapshot(totalBytes: totalBytes, usedBytes: usedPages * UInt64(pageSize))
  }

  static func sampleMemoryPressure() -> MemoryPressureLevel? {
    var level: Int32 = 0
    var size = MemoryLayout<Int32>.size
    guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0,
      size == MemoryLayout<Int32>.size
    else { return nil }
    return MemoryPressureLevel(rawPressure: level)
  }

  static func sampleSwapUsage() -> HostSwapSnapshot? {
    var usage = xsw_usage()
    var size = MemoryLayout<xsw_usage>.size
    guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return nil }
    return HostSwapSnapshot(usedBytes: usage.xsu_used, totalBytes: usage.xsu_total)
  }

  static func sampleThermalState() -> ThermalStateLevel {
    ThermalStateLevel(ProcessInfo.processInfo.thermalState)
  }
}
