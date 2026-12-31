import Foundation

/// One raw host observation fed into `HistoryMinuteAccumulator`.
struct HistoryObservation: Sendable, Equatable {
  let timestamp: Int64
  let cpuPercent: Double
  let memoryUsedBytes: UInt64
  let memoryTotalBytes: UInt64
  let memoryPressure: MemoryPressureLevel?
  let gpuPercent: Double?
  let netInBytesPerSecond: Double?
  let netOutBytesPerSecond: Double?
  let batteryPercent: Int?
  let powerWatts: Double?
  let thermalState: ThermalStateLevel
  let cpuTempCelsius: Double?
  let gpuTempCelsius: Double?
  let spikeLabel: String?
}

/// Pure 1-minute bucket aggregator. Accepts observations at any cadence (10s
/// normal, 60s in Low Power Mode, or live popover ticks) and emits a completed
/// `HistoryRollupRow` whenever wall time crosses into a new minute.
struct HistoryMinuteAccumulator: Sendable {
  private var minuteStart: Int64?
  private var sampleCount = 0
  private var cpuSum = 0.0
  private var cpuPeak = 0.0
  private var memUsedSumMB: Double = 0
  private var memTotalMaxMB = 0
  private var pressureMax = 0
  private var gpuSum = 0.0
  private var gpuCount = 0
  private var netInSumKBps = 0.0
  private var netOutSumKBps = 0.0
  private var netCount = 0
  private var batterySum = 0
  private var batteryCount = 0
  private var powerSumW = 0.0
  private var powerCount = 0
  private var thermalMax = 0
  private var cpuTempPeak: Double?
  private var gpuTempPeak: Double?
  private var spikeLabel: String?

  init() {}

  /// Adds an observation. Returns the completed rollup for the *previous*
  /// minute when `observation.timestamp` enters a later minute.
  mutating func add(_ observation: HistoryObservation) -> HistoryRollupRow? {
    let bucket = (observation.timestamp / 60) * 60
    var flushed: HistoryRollupRow?
    if let current = minuteStart, bucket > current {
      flushed = buildRow()
      reset()
    } else if let current = minuteStart, bucket < current {
      // Ignore out-of-order clock jumps backwards.
      return nil
    }

    minuteStart = bucket
    sampleCount += 1
    let clampedCPU = observation.cpuPercent.isFinite ? max(0, min(100, observation.cpuPercent)) : 0
    cpuSum += clampedCPU
    cpuPeak = max(cpuPeak, clampedCPU)
    memUsedSumMB += Double(observation.memoryUsedBytes) / 1_048_576.0
    memTotalMaxMB = max(memTotalMaxMB, Int(observation.memoryTotalBytes / 1_048_576))
    pressureMax = max(pressureMax, Self.pressureRaw(observation.memoryPressure))
    if let gpu = observation.gpuPercent, gpu.isFinite {
      gpuSum += max(0, min(100, gpu))
      gpuCount += 1
    }
    if let netIn = observation.netInBytesPerSecond, let netOut = observation.netOutBytesPerSecond,
      netIn.isFinite, netOut.isFinite
    {
      netInSumKBps += max(0, netIn) / 1_000.0
      netOutSumKBps += max(0, netOut) / 1_000.0
      netCount += 1
    }
    if let battery = observation.batteryPercent {
      batterySum += min(max(battery, 0), 100)
      batteryCount += 1
    }
    if let watts = observation.powerWatts, watts.isFinite {
      powerSumW += max(0, watts)
      powerCount += 1
    }
    thermalMax = max(thermalMax, observation.thermalState.rawValue)
    if let c = observation.cpuTempCelsius, c.isFinite {
      cpuTempPeak = max(cpuTempPeak ?? c, c)
    }
    if let g = observation.gpuTempCelsius, g.isFinite {
      gpuTempPeak = max(gpuTempPeak ?? g, g)
    }
    if let label = observation.spikeLabel, !label.isEmpty {
      spikeLabel = label
    }
    return flushed
  }

  /// Non-destructive snapshot of the in-progress minute bucket for live chart
  /// display before the current minute finishes.
  func snapshot() -> HistoryRollupRow? {
    buildRow()
  }

  /// Flushes the in-progress minute bucket (for shutdown or explicit snapshot).
  mutating func flush() -> HistoryRollupRow? {
    let row = buildRow()
    reset()
    return row
  }

  private func buildRow() -> HistoryRollupRow? {
    guard let minuteStart, sampleCount > 0 else { return nil }
    let count = Double(sampleCount)
    return HistoryRollupRow(
      timestamp: minuteStart,
      sampleCount: sampleCount,
      cpuAvgTenths: Int((cpuSum / count * 10).rounded()),
      cpuPeakTenths: Int((cpuPeak * 10).rounded()),
      memoryUsedMB: Int((memUsedSumMB / count).rounded()),
      memoryTotalMB: memTotalMaxMB,
      memoryPressureMax: pressureMax,
      gpuAvgTenths: gpuCount > 0 ? Int((gpuSum / Double(gpuCount) * 10).rounded()) : nil,
      netInKBps: netCount > 0 ? Int((netInSumKBps / Double(netCount)).rounded()) : nil,
      netOutKBps: netCount > 0 ? Int((netOutSumKBps / Double(netCount)).rounded()) : nil,
      batteryPercent: batteryCount > 0 ? Int((Double(batterySum) / Double(batteryCount)).rounded()) : nil,
      powerTenthsW: powerCount > 0 ? Int((powerSumW / Double(powerCount) * 10).rounded()) : nil,
      thermalStateMax: thermalMax,
      cpuTempTenthsC: cpuTempPeak.map { Int(($0 * 10).rounded()) },
      gpuTempTenthsC: gpuTempPeak.map { Int(($0 * 10).rounded()) },
      spikeLabel: spikeLabel
    )
  }

  private mutating func reset() {
    minuteStart = nil
    sampleCount = 0
    cpuSum = 0
    cpuPeak = 0
    memUsedSumMB = 0
    memTotalMaxMB = 0
    pressureMax = 0
    gpuSum = 0
    gpuCount = 0
    netInSumKBps = 0
    netOutSumKBps = 0
    netCount = 0
    batterySum = 0
    batteryCount = 0
    powerSumW = 0
    powerCount = 0
    thermalMax = 0
    cpuTempPeak = nil
    gpuTempPeak = nil
    spikeLabel = nil
  }

  private static func pressureRaw(_ level: MemoryPressureLevel?) -> Int {
    switch level {
    case .normal: 1
    case .warning: 2
    case .critical: 4
    case nil: 0
    }
  }
}

/// Low-power host-only background history recorder. Samples every 10 seconds
/// (60 seconds in Low Power Mode) using a `SuspendingClock` timer with 1s
/// tolerance so macOS coalesces wakeups and sleep gaps stay clean (~39 µs per
/// sample measured in Phase 0). Flushes 1-minute rollups to `HistoryStore` and
/// prunes rows older than 7 days.
actor HistoryRecorder {
  let store: HistoryStore
  private var accumulator = HistoryMinuteAccumulator()
  private var previousHostTicks: HostCPUTicks?
  private var previousNetCounters: [String: NetworkInterfaceCounters]?
  private var previousNetTimestamp: UInt64?
  private var lastPruneTimestamp: Int64 = 0
  private var loopTask: Task<Void, Never>?
  private var latestGPU: Double?
  private var latestTemp: TemperatureReading?
  private var latestSpikeLabel: String?

  private static let retentionSeconds: Int64 = 7 * 86_400
  private static let pruneIntervalSeconds: Int64 = 3_600

  init(store: HistoryStore) {
    self.store = store
  }

  func start() {
    guard loopTask == nil else { return }
    loopTask = Task { [weak self] in
      while !Task.isCancelled {
        await self?.captureHostSample()
        let interval: Int = ProcessInfo.processInfo.isLowPowerModeEnabled ? 60 : 10
        do {
          try await Task.sleep(
            for: .seconds(interval),
            tolerance: .seconds(1),
            clock: .suspending)
        } catch {
          break
        }
      }
    }
  }

  func stop() {
    loopTask?.cancel()
    loopTask = nil
    Task { [weak self] in
      await self?.flushCurrentBucket()
    }
  }

  /// Enriches the current minute bucket with live GPU, temperature, and
  /// top-culprit spike context observed during full popover ticks.
  func enrichFromLiveTick(
    gpuPercent: Double?,
    temperature: TemperatureReading?,
    spikeLabel: String?
  ) {
    if let gpuPercent, gpuPercent.isFinite {
      latestGPU = gpuPercent
    }
    if let temperature {
      latestTemp = temperature
    }
    if let spikeLabel, !spikeLabel.isEmpty {
      latestSpikeLabel = spikeLabel
    }
  }

  func currentBucketSnapshot() -> HistoryRollupRow? {
    accumulator.snapshot()
  }

  func resetAccumulator() {
    _ = accumulator.flush()
    latestGPU = nil
    latestTemp = nil
    latestSpikeLabel = nil
  }

  func flushCurrentBucket() async {
    if let row = accumulator.flush() {
      await store.insert(row)
    }
  }

  private func captureHostSample() async {
    let nowUptime = DispatchTime.now().uptimeNanoseconds
    let hostTicks = HostSampler.sampleCPUTicks()
    let cpuPercent = hostTicks.flatMap { current in
      HostCPUDelta.percent(previous: previousHostTicks, current: current)
    }
    previousHostTicks = hostTicks

    let netCounters = NetworkSampler.sampleCounters()
    var netThroughput: NetworkThroughput?
    if let prevNet = previousNetCounters, let prevTime = previousNetTimestamp, nowUptime > prevTime {
      netThroughput = NetworkDelta.throughput(
        previous: prevNet, current: netCounters, wallTimeNanoseconds: nowUptime - prevTime)
    }
    previousNetCounters = netCounters
    previousNetTimestamp = nowUptime

    guard let cpuPercent, let memory = HostSampler.sampleMemory() else { return }
    let nowEpoch = Int64(Date().timeIntervalSince1970)
    let power = PowerSampler.sample()
    let observation = HistoryObservation(
      timestamp: nowEpoch,
      cpuPercent: cpuPercent,
      memoryUsedBytes: memory.usedBytes,
      memoryTotalBytes: memory.totalBytes,
      memoryPressure: HostSampler.sampleMemoryPressure(),
      gpuPercent: latestGPU,
      netInBytesPerSecond: netThroughput?.downloadBytesPerSecond,
      netOutBytesPerSecond: netThroughput?.uploadBytesPerSecond,
      batteryPercent: power?.chargePercent,
      powerWatts: power?.powerWatts,
      thermalState: HostSampler.sampleThermalState(),
      cpuTempCelsius: latestTemp?.cpuCelsius,
      gpuTempCelsius: latestTemp?.gpuCelsius,
      spikeLabel: latestSpikeLabel
    )
    latestGPU = nil
    latestTemp = nil
    latestSpikeLabel = nil

    if let completed = accumulator.add(observation) {
      await store.insert(completed)
      if nowEpoch - lastPruneTimestamp >= Self.pruneIntervalSeconds {
        lastPruneTimestamp = nowEpoch
        await store.prune(olderThan: nowEpoch - Self.retentionSeconds)
      }
    }
  }
}
