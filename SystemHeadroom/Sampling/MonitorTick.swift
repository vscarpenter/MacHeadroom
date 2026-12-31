struct ProcessMeasurement: Sendable, Equatable {
  let snapshot: ProcessSnapshot
  let cpuPercent: Double?
}

struct SystemSummary: Sendable, Equatable {
  let cpuPercent: Double?
  let memoryUsedBytes: UInt64
  let memoryTotalBytes: UInt64
  /// nil when the sysctl read failed this tick; the badge shows Unknown.
  var memoryPressure: MemoryPressureLevel? = nil
  /// Bytes of swap in use right now; nil when the read failed.
  var swapUsedBytes: UInt64? = nil
  /// Public macOS thermal state (both editions).
  var thermalState: ThermalStateLevel = .nominal
}

/// The GPU's state for one tick. The registry reading plus the
/// per-process percents the sampler service computed from it.
struct GPUSample: Sendable, Equatable {
  let model: String?
  let coreCount: Int?
  let utilizationPercent: Double
  let rendererPercent: Double?
  let tilerPercent: Double?
  let allocatedMemoryBytes: UInt64?
  let inUseMemoryBytes: UInt64?
  /// Total dedicated VRAM when reported by a discrete GPU (Intel/AMD Macs).
  var totalVRAMBytes: UInt64? = nil
  /// True when `allocatedMemoryBytes` comes from discrete `vramUsedBytes` rather
  /// than Apple silicon / unified `"Alloc system memory"`.
  var isDedicatedVRAM: Bool = false
  /// false when the driver publishes no per-app GPU time at all. The
  /// ranking then says so, instead of calling every app idle.
  let reportsProcessUsage: Bool
  /// Share of wall time per pid. nil until two ticks span a usable
  /// window; a pid is absent when its own delta is unknown.
  let processPercents: [Int32: Double]?
  /// Registry names for pids outside the same-user process table.
  let processNames: [Int32: String]
}

/// How much of the system a tick should collect. Keeping hidden background
/// ticks scoped to what is actually enabled avoids running port, GPU, volume,
/// and SMART reads when only the menu bar percent or CPU alerts are active.
enum SamplingScope: Int, Sendable, Equatable, Comparable {
  case hostCPUOnly = 0
  case hostMetrics = 1
  case processesAndHost = 2
  case full = 3

  static func < (lhs: SamplingScope, rhs: SamplingScope) -> Bool {
    lhs.rawValue < rhs.rawValue
  }
}

struct MonitorTick: Sendable, Equatable {
  let processes: [ProcessMeasurement]
  let system: SystemSummary
  let processMemoryMetric: ProcessMemoryMetric
  /// The convention and core count the CPU percents were computed
  /// under, so the store converts back to percent of one core with the
  /// same pair even if the preference changed during the sweep.
  let convention: CPUConvention
  let logicalCoreCount: Int
  /// nil when the port tables could not be fetched or parsed this tick;
  /// the ports pane shows its unavailable state rather than stale rows.
  let sockets: [SocketRecord]?
  /// p_comm names for socket-owning pids outside the snapshot set (root
  /// listeners). A vanished process may be absent here.
  let socketFallbackNames: [Int32: String]
  /// nil when no accelerator reported utilization this tick; the GPU
  /// tab shows its unavailable state.
  let gpu: GPUSample?
  /// Drives only, startup volume first. Empty when none could be read.
  let volumes: [VolumeSnapshot]
  /// Keyed by physical disk. A disk is absent until its second tick.
  let diskActivity: [String: DiskActivity]
  /// Always empty in the sandboxed build, which may not read SMART.
  let driveHealth: [DriveHealth]
  /// nil in the sandboxed build, which may not read the SMC, and on a
  /// Mac whose SMC holds no temperature key.
  var temperature: TemperatureReading? = nil
  /// Live network throughput across active physical interfaces; nil until two
  /// ticks span a usable window.
  var networkThroughput: NetworkThroughput? = nil
  /// Battery and power telemetry on portable Macs; nil on desktop Macs.
  var power: PowerSnapshot? = nil
  /// Which portion of the system this tick collected; the store merges
  /// narrower background ticks without wiping fields from the last full tick.
  var scope: SamplingScope = .full
}
