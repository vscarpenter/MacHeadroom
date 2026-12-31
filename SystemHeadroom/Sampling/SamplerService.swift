import Darwin
import Foundation
import os

/// Owns the sampling loop's mutable state: the previous tick's process and
/// host readings, used to compute this tick's deltas. One tick, one
/// enumeration pass, per the brief's performance budget.
actor SamplerService {
  private var previousSnapshotsByPID: [Int32: ProcessSnapshot] = [:]
  private var previousHostTicks: HostCPUTicks?
  private var previousTimestamp: UInt64?
  private var lastSocketsFailed = false
  private var lastGPUMissing = false
  private var lastDriveHealthCount: Int?
  private var hardwareBaseline: HardwareBaseline?
  private var lastGPUPercents: [Int32: Double]?
  private var lastDiskActivity: [String: DiskActivity] = [:]
  private var lastNetworkThroughput: NetworkThroughput?
  private var spaceReadTimestamp: UInt64?
  private var lastSpaceAttemptAvailable: UInt64?
  private var healthReadTimestamp: UInt64?
  private var cachedStartupSpace: (available: UInt64, important: UInt64)?
  private var lastPhysicalDisks: Set<String>?
  private var driveHealth: [DriveHealth] = []
  private var temperature: TemperatureReading?
  private var temperatureReadTimestamp: UInt64?
  private var lastTickWasFull = false
  private let timebase: mach_timebase_info_data_t
  private let logicalCoreCount: Int
  private let processMemoryMetric: ProcessMemoryMetric
  private let driveHealthReader: (@Sendable () -> [DriveHealth])?
  private let slowReadIntervalNanoseconds: UInt64
  private let minimumHardwareWindowNanoseconds: UInt64
  private let volumeFactsReader: @Sendable () -> [VolumeFacts]
  private let spaceReadingReader: @Sendable (String) -> (available: UInt64, important: UInt64)?
  private let temperatureReader: (@Sendable () -> TemperatureReading?)?
  private let temperatureReadIntervalNanoseconds: UInt64
  private let networkCountersReader: @Sendable () -> [String: NetworkInterfaceCounters]
  private let powerReader: @Sendable () -> PowerSnapshot?
  private static let availableJumpRefreshBytes: UInt64 = 256_000_000

  /// What the GPU, disk, and network deltas measure from. It is kept apart from
  /// the CPU baseline because its window has two limits the CPU delta
  /// does not enforce. A tick too soon after it must not shrink the
  /// window: one WindowServer frame fills 3 ms. A tick after a pause
  /// must not stretch it across the pause.
  private struct HardwareBaseline {
    let timestamp: UInt64
    let gpuTimeByPID: [Int32: UInt64]?
    /// Start identities when the baseline was taken, for the pid-reuse
    /// guard. Carrying them here means the guard never depends on when
    /// the previous process snapshots are replaced.
    let identitiesByPID: [Int32: String]
    let diskCounters: [String: DiskCounters]
    let networkCounters: [String: NetworkInterfaceCounters]
  }

  private static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "ports")
  private static let hardwareLog = Logger(subsystem: AppIdentity.logSubsystem, category: "hardware")

  init(
    timebase: mach_timebase_info_data_t = SamplerService.currentTimebase(),
    logicalCoreCount: Int = max(ProcessInfo.processInfo.activeProcessorCount, 1),
    processMemoryMetric: ProcessMemoryMetric = .current,
    driveHealthReader: (@Sendable () -> [DriveHealth])? = SamplerService.liveDriveHealthReader(),
    slowReadIntervalNanoseconds: UInt64 = 60 * 1_000_000_000,
    minimumHardwareWindowNanoseconds: UInt64 = 250_000_000,
    volumeFactsReader: @escaping @Sendable () -> [VolumeFacts] = { VolumeSampler.sampleFacts() },
    spaceReadingReader: @escaping @Sendable (String) -> (available: UInt64, important: UInt64)? = {
      VolumeSampler.spaceReading(forMountPath: $0)
    },
    temperatureReader: (@Sendable () -> TemperatureReading?)? =
      SamplerService.liveTemperatureReader(),
    temperatureReadIntervalNanoseconds: UInt64 = 4 * 1_000_000_000,
    networkCountersReader: @escaping @Sendable () -> [String: NetworkInterfaceCounters] = {
      NetworkSampler.sampleCounters()
    },
    powerReader: @escaping @Sendable () -> PowerSnapshot? = { PowerSampler.sample() }
  ) {
    self.timebase = timebase
    self.logicalCoreCount = logicalCoreCount
    self.processMemoryMetric = processMemoryMetric
    self.driveHealthReader = driveHealthReader
    self.slowReadIntervalNanoseconds = slowReadIntervalNanoseconds
    self.minimumHardwareWindowNanoseconds = minimumHardwareWindowNanoseconds
    self.volumeFactsReader = volumeFactsReader
    self.spaceReadingReader = spaceReadingReader
    self.temperatureReader = temperatureReader
    self.temperatureReadIntervalNanoseconds = temperatureReadIntervalNanoseconds
    self.networkCountersReader = networkCountersReader
    self.powerReader = powerReader
  }

  /// nil in the sandboxed build: the SMART read opens a user client the
  /// App Sandbox denies, so that build never attempts it.
  static func liveDriveHealthReader() -> (@Sendable () -> [DriveHealth])? {
    guard DriveHealthCapability.current == .available else { return nil }
    return { DriveHealthSampler.sample() }
  }

  /// nil in the App Store build (SMC code is compile-gated out behind
  /// `DIRECT_SMC_TEMPERATURE`) and in any sandboxed build. The sampler it
  /// captures holds the connection for as long as this service lives.
  static func liveTemperatureReader() -> (@Sendable () -> TemperatureReading?)? {
    #if DIRECT_SMC_TEMPERATURE
      guard TemperatureCapability.current == .available else { return nil }
      let sampler = SMCTemperatureSampler()
      return { sampler.sample() }
    #else
      return nil
    #endif
  }

  static func currentTimebase() -> mach_timebase_info_data_t {
    var info = mach_timebase_info_data_t()
    guard mach_timebase_info(&info) == KERN_SUCCESS, info.numer > 0, info.denom > 0 else {
      return mach_timebase_info_data_t(numer: 1, denom: 1)
    }
    return info
  }

  /// The actor owns the clock: the timestamp is taken here, next to the
  /// sweep, never passed in. A caller-captured timestamp goes stale while
  /// the call waits its turn on the actor, and dividing a full sweep's CPU
  /// accrual by that near-zero wall time inflated percentages a
  /// thousandfold when two refreshes overlapped.
  ///
  /// `resumingAfterPause` is a fact about the caller's schedule, not a
  /// time: the store sets it on the first tick after sampling restarts.
  /// The GPU and disk deltas then prime again rather than average over
  /// however long the popover was closed.
  func tick(
    convention: CPUConvention,
    resumingAfterPause: Bool = false,
    scope: SamplingScope = .full
  ) -> MonitorTick {
    if scope == .hostCPUOnly {
      let hostTicks = HostSampler.sampleCPUTicks()
      let hostPercent = hostTicks.flatMap { current in
        HostCPUDelta.percent(previous: previousHostTicks, current: current)
      }
      previousHostTicks = hostTicks
      lastTickWasFull = false
      return MonitorTick(
        processes: [],
        system: SystemSummary(
          cpuPercent: hostPercent, memoryUsedBytes: 0, memoryTotalBytes: 0,
          thermalState: HostSampler.sampleThermalState()),
        processMemoryMetric: processMemoryMetric,
        convention: convention,
        logicalCoreCount: logicalCoreCount,
        sockets: nil,
        socketFallbackNames: [:],
        gpu: nil,
        volumes: [],
        diskActivity: [:],
        driveHealth: [],
        scope: .hostCPUOnly
      )
    }

    if scope == .hostMetrics {
      let hostTicks = HostSampler.sampleCPUTicks()
      let hostMemory = HostSampler.sampleMemory()
      let memoryPressure = HostSampler.sampleMemoryPressure()
      let swap = HostSampler.sampleSwapUsage()
      let hostPercent = hostTicks.flatMap { current in
        HostCPUDelta.percent(previous: previousHostTicks, current: current)
      }
      previousHostTicks = hostTicks
      lastTickWasFull = false
      return MonitorTick(
        processes: [],
        system: SystemSummary(
          cpuPercent: hostPercent,
          memoryUsedBytes: hostMemory?.usedBytes ?? 0,
          memoryTotalBytes: hostMemory?.totalBytes ?? 0,
          memoryPressure: memoryPressure,
          swapUsedBytes: swap?.usedBytes,
          thermalState: HostSampler.sampleThermalState()
        ),
        processMemoryMetric: processMemoryMetric,
        convention: convention,
        logicalCoreCount: logicalCoreCount,
        sockets: nil,
        socketFallbackNames: [:],
        gpu: nil,
        volumes: [],
        diskActivity: [:],
        driveHealth: [],
        power: powerReader(),
        scope: .hostMetrics
      )
    }

    let now = DispatchTime.now().uptimeNanoseconds
    let table = ProcessTableSampler.sampleTable(memoryMetric: processMemoryMetric)
    let snapshots = table.snapshots
    let wallTime = previousTimestamp.flatMap { now > $0 ? now - $0 : nil } ?? 0

    let snapshotsByPID = Dictionary(
      snapshots.map { ($0.pid, $0) },
      uniquingKeysWith: { first, _ in first }
    )

    let measurements = snapshots.map { snapshot -> ProcessMeasurement in
      let previous = previousSnapshotsByPID[snapshot.pid]
      let input = CPUDeltaInput(
        previousTicks: previous?.cpuTimeTicks,
        previousStartIdentity: previous?.startIdentity,
        currentTicks: snapshot.cpuTimeTicks,
        currentStartIdentity: snapshot.startIdentity,
        wallTimeNanoseconds: wallTime
      )
      let percent = CPUDelta.percent(
        for: input,
        timebase: timebase,
        logicalCoreCount: logicalCoreCount,
        convention: convention
      )
      return ProcessMeasurement(snapshot: snapshot, cpuPercent: percent)
    }

    if scope == .processesAndHost {
      let hostTicks = HostSampler.sampleCPUTicks()
      let hostMemory = HostSampler.sampleMemory()
      let memoryPressure = HostSampler.sampleMemoryPressure()
      let swap = HostSampler.sampleSwapUsage()
      let hostPercent = hostTicks.flatMap { current in
        HostCPUDelta.percent(previous: previousHostTicks, current: current)
      }
      previousSnapshotsByPID = snapshotsByPID
      previousHostTicks = hostTicks
      previousTimestamp = now
      lastTickWasFull = false
      return MonitorTick(
        processes: measurements,
        system: SystemSummary(
          cpuPercent: hostPercent,
          memoryUsedBytes: hostMemory?.usedBytes ?? 0,
          memoryTotalBytes: hostMemory?.totalBytes ?? 0,
          memoryPressure: memoryPressure,
          swapUsedBytes: swap?.usedBytes,
          thermalState: HostSampler.sampleThermalState()),
        processMemoryMetric: processMemoryMetric,
        convention: convention,
        logicalCoreCount: logicalCoreCount,
        sockets: nil,
        socketFallbackNames: [:],
        gpu: nil,
        volumes: [],
        diskActivity: [:],
        driveHealth: [],
        power: powerReader(),
        scope: .processesAndHost
      )
    }

    let sockets = PortTableParser.listeningSockets(
      tcpTable: PortTableSampler.fetchTCPTable(),
      udpTable: PortTableSampler.fetchUDPTable())
    // Log the failure transition once, not every tick: a persistent
    // seatbelt or layout change would otherwise spam a fault per tick.
    if sockets == nil, !lastSocketsFailed {
      Self.log.fault("port table fetch or parse failed; ports pane unavailable")
    }
    lastSocketsFailed = sockets == nil

    var socketFallbackNames: [Int32: String] = [:]
    for record in sockets ?? [] where snapshotsByPID[record.pid] == nil {
      socketFallbackNames[record.pid] = table.commandNamesByPID[record.pid]
    }

    let hardwareResuming = resumingAfterPause || !lastTickWasFull
    if hardwareResuming {
      hardwareBaseline = nil
      lastGPUPercents = nil
      lastDiskActivity = [:]
      lastNetworkThroughput = nil
    }
    let hardware = sampleHardware(
      now: now,
      startIdentitiesByPID: table.startIdentitiesByPID,
      resumingAfterPause: hardwareResuming)
    refreshTemperatureIfDue(now: now, resumingAfterPause: hardwareResuming)
    let power = powerReader()

    let hostTicks = HostSampler.sampleCPUTicks()
    let hostMemory = HostSampler.sampleMemory()
    let memoryPressure = HostSampler.sampleMemoryPressure()
    let swap = HostSampler.sampleSwapUsage()
    let hostPercent = hostTicks.flatMap { current in
      HostCPUDelta.percent(previous: previousHostTicks, current: current)
    }

    previousSnapshotsByPID = snapshotsByPID
    previousHostTicks = hostTicks
    previousTimestamp = now
    lastTickWasFull = true

    return MonitorTick(
      processes: measurements,
      system: SystemSummary(
        cpuPercent: hostPercent,
        memoryUsedBytes: hostMemory?.usedBytes ?? 0,
        memoryTotalBytes: hostMemory?.totalBytes ?? 0,
        memoryPressure: memoryPressure,
        swapUsedBytes: swap?.usedBytes,
        thermalState: HostSampler.sampleThermalState()
      ),
      processMemoryMetric: processMemoryMetric,
      convention: convention,
      logicalCoreCount: logicalCoreCount,
      sockets: sockets,
      socketFallbackNames: socketFallbackNames,
      gpu: hardware.gpu,
      volumes: hardware.volumes,
      diskActivity: hardware.activity,
      driveHealth: driveHealth,
      temperature: temperature,
      networkThroughput: hardware.network,
      power: power,
      scope: .full
    )
  }

  private func sampleHardware(
    now: UInt64, startIdentitiesByPID: [Int32: String], resumingAfterPause: Bool
  ) -> (
    gpu: GPUSample?,
    volumes: [VolumeSnapshot],
    activity: [String: DiskActivity],
    network: NetworkThroughput?
  ) {
    let reading = readGPU()
    let drives = readDrives(now: now, resumingAfterPause: resumingAfterPause)
    let networkCounters = networkCountersReader()

    var percents: [Int32: Double]?
    var activity: [String: DiskActivity] = [:]
    var networkThroughput: NetworkThroughput?
    let window = hardwareBaseline.map { now > $0.timestamp ? now - $0.timestamp : 0 }
    if let window, window < minimumHardwareWindowNanoseconds {
      // Too soon to measure. Repeat the last figures and leave the
      // baseline where it is, so the window keeps growing.
      percents = lastGPUPercents
      activity = lastDiskActivity
      networkThroughput = lastNetworkThroughput
    } else {
      if let baseline = hardwareBaseline, let window {
        if let reading, reading.reportsClientUsage, let previous = baseline.gpuTimeByPID {
          percents = GPUDelta.percents(
            previous: previous,
            current: reading.gpuTimeNanosecondsByPID,
            wallTimeNanoseconds: window,
            identityChanged: { pid in
              // Covers all PIDs (including root/other-user GPU clients) and
              // treats nil <-> non-nil transitions as a changed process.
              baseline.identitiesByPID[pid] != startIdentitiesByPID[pid]
            })
        }
        for (disk, current) in drives.counters {
          activity[disk] = DiskActivityDelta.activity(
            previous: baseline.diskCounters[disk], current: current,
            wallTimeNanoseconds: window)
        }
        networkThroughput = NetworkDelta.throughput(
          previous: baseline.networkCounters,
          current: networkCounters,
          wallTimeNanoseconds: window)
      }
      lastGPUPercents = percents
      lastDiskActivity = activity
      lastNetworkThroughput = networkThroughput
      var identities: [Int32: String] = [:]
      for pid in (reading?.gpuTimeNanosecondsByPID ?? [:]).keys {
        identities[pid] = startIdentitiesByPID[pid]
      }
      hardwareBaseline = HardwareBaseline(
        timestamp: now,
        gpuTimeByPID: reading?.gpuTimeNanosecondsByPID,
        identitiesByPID: identities,
        diskCounters: drives.counters,
        networkCounters: networkCounters)
    }

    let gpu = reading.map { reading in
      GPUSample(
        model: reading.model,
        coreCount: reading.coreCount,
        utilizationPercent: reading.deviceUtilizationPercent,
        rendererPercent: reading.rendererUtilizationPercent,
        tilerPercent: reading.tilerUtilizationPercent,
        allocatedMemoryBytes: reading.allocatedMemoryBytes,
        inUseMemoryBytes: reading.inUseMemoryBytes,
        totalVRAMBytes: reading.totalVRAMBytes,
        isDedicatedVRAM: reading.isDedicatedVRAM,
        reportsProcessUsage: reading.reportsClientUsage,
        processPercents: reading.reportsClientUsage ? percents : nil,
        processNames: reading.clientNamesByPID)
    }
    return (gpu, drives.volumes, activity, networkThroughput)
  }

  private func readGPU() -> GPUReading? {
    let reading = GPUSampler.sample()
    // Logged on the transition only, like the ports failure: an Intel
    // Mac or a virtual machine would otherwise log every tick.
    if reading == nil, !lastGPUMissing {
      Self.hardwareLog.notice("no accelerator reports utilization; GPU tab unavailable")
    }
    lastGPUMissing = reading == nil
    return reading
  }

  private func readDrives(
    now: UInt64, resumingAfterPause: Bool
  ) -> (volumes: [VolumeSnapshot], counters: [String: DiskCounters]) {
    var facts = volumeFactsReader()
    let startupIndex = facts.firstIndex(where: \.isStartup)
    let currentDisks = Set(VolumeClassifier.snapshots(from: facts).compactMap(\.physicalDisk))
    let startup = startupIndex.map {
      (mountPath: facts[$0].mountPath, availableBytes: facts[$0].availableBytes)
    }
    refreshSlowReadsIfDue(
      now: now,
      resumingAfterPause: resumingAfterPause,
      startup: startup,
      currentDisks: currentDisks)

    if let startupIndex, let cached = cachedStartupSpace {
      facts[startupIndex].importantAvailableBytes =
        VolumeClassifier.estimatedImportantAvailableBytes(
          currentAvailable: facts[startupIndex].availableBytes,
          totalBytes: facts[startupIndex].totalBytes,
          baselineAvailable: cached.available,
          baselineImportant: cached.important)
    }
    return (VolumeClassifier.snapshots(from: facts), VolumeClassifier.counters(from: facts))
  }

  /// Two reads are too slow or too invasive for every tick: important-usage
  /// space costs about 11 ms, and SMART opens a user client on the drive.
  /// Both pace on `slowReadIntervalNanoseconds`, with early refresh when
  /// plain available space jumps sharply or mounted physical disks change
  /// (so unplugged drives do not linger). Transient space-read failures keep
  /// the prior baseline instead of dropping Finder's free-space figure.
  private func refreshSlowReadsIfDue(
    now: UInt64,
    resumingAfterPause: Bool,
    startup: (mountPath: String, availableBytes: UInt64)?,
    currentDisks: Set<String>
  ) {
    if let startup {
      let availableJumped: Bool
      if let baselineAvailable = lastSpaceAttemptAvailable ?? cachedStartupSpace?.available,
        startup.availableBytes > baselineAvailable
      {
        availableJumped =
          startup.availableBytes - baselineAvailable >= Self.availableJumpRefreshBytes
      } else {
        availableJumped = false
      }
      if isIntervalDue(since: spaceReadTimestamp, now: now) || availableJumped {
        spaceReadTimestamp = now
        lastSpaceAttemptAvailable = startup.availableBytes
        if let reading = spaceReadingReader(startup.mountPath) {
          cachedStartupSpace = reading
        }
      }
    }

    let disksChanged = lastPhysicalDisks != nil && lastPhysicalDisks != currentDisks
    lastPhysicalDisks = currentDisks
    if let driveHealthReader,
      isIntervalDue(since: healthReadTimestamp, now: now) || resumingAfterPause || disksChanged
    {
      healthReadTimestamp = now
      driveHealth = driveHealthReader()
      if driveHealth.count != lastDriveHealthCount {
        Self.hardwareLog.notice("drive health read \(self.driveHealth.count) NVMe device(s)")
        lastDriveHealthCount = driveHealth.count
      }
    }
  }

  /// One read covers every CPU and GPU key, 134 on the M4 Pro at about
  /// 185 microseconds each, so about 25 ms. That is too slow for a
  /// one-second tick, and a chip heats by about a degree a second under
  /// full load, so the read runs at most once per
  /// `temperatureReadIntervalNanoseconds` and again after a pause.
  private func refreshTemperatureIfDue(now: UInt64, resumingAfterPause: Bool) {
    guard let temperatureReader else { return }
    if !resumingAfterPause, let last = temperatureReadTimestamp, now >= last,
      now - last < temperatureReadIntervalNanoseconds
    {
      return
    }
    temperatureReadTimestamp = now
    temperature = temperatureReader()
  }

  private func isIntervalDue(since last: UInt64?, now: UInt64) -> Bool {
    guard let last, now >= last else { return true }
    return now - last >= slowReadIntervalNanoseconds
  }
}
