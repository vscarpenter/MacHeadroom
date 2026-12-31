import AppKit
import Foundation
import SwiftUI
import Testing

@testable import SystemHeadroom

@Suite("Headroom history storage and rollups")
struct HistoryTests {
  @Test("HistoryStore inserts, queries across bucket ranges, prunes, and clears in-memory SQLite")
  func sqliteRoundTripAndBucketing() async {
    let store = HistoryStore(path: ":memory:")
    let base: Int64 = 1_800_000_000
    let now = Date(timeIntervalSince1970: TimeInterval(base + 300))

    for offset in 0..<5 {
      let row = HistoryRollupRow(
        timestamp: base + Int64(offset * 60),
        sampleCount: 6,
        cpuAvgTenths: 200 + offset * 50,
        cpuPeakTenths: 300 + offset * 100,
        memoryUsedMB: 12_000 + offset * 200,
        memoryTotalMB: 36_864,
        memoryPressureMax: offset == 4 ? 4 : 1,
        gpuAvgTenths: 150,
        netInKBps: 1_200,
        netOutKBps: 300,
        batteryPercent: 80 - offset,
        powerTenthsW: 142,
        thermalStateMax: offset == 4 ? 2 : 0,
        cpuTempTenthsC: 540,
        gpuTempTenthsC: 480,
        spikeLabel: offset == 4 ? "Xcode (92%)" : nil
      )
      await store.insert(row)
    }

    #expect(await store.rowCount() == 5)
    let oneHour = await store.query(range: .oneHour, now: now)
    #expect(oneHour.count == 5)
    #expect(oneHour.last?.memoryPressure == .critical)
    #expect(oneHour.last?.thermalState == .serious)
    #expect(oneHour.last?.spikeLabel == "Xcode (92%)")

    // 6h range uses 3-minute (180s) buckets, collapsing 5 minutes cleanly.
    let sixHour = await store.query(range: .sixHours, now: now)
    #expect(sixHour.count <= 3)
    #expect(sixHour.contains { $0.spikeLabel == "Xcode (92%)" })

    // Prune older rows.
    await store.prune(olderThan: base + 180)
    #expect(await store.rowCount() == 2)

    // Clear all.
    await store.clearAll()
    #expect(await store.rowCount() == 0)
  }

  @Test("HistoryMinuteAccumulator averages samples and flushes cleanly across minute boundaries")
  func minuteAccumulatorRollsOver() throws {
    var acc = HistoryMinuteAccumulator()
    let minute0: Int64 = 1_800_000_000

    let first = HistoryObservation(
      timestamp: minute0 + 5, cpuPercent: 20, memoryUsedBytes: 10_737_418_240,
      memoryTotalBytes: 38_654_705_664, memoryPressure: .normal, gpuPercent: 10,
      netInBytesPerSecond: 100_000, netOutBytesPerSecond: 50_000,
      batteryPercent: 80, powerWatts: 12.0, thermalState: .nominal,
      cpuTempCelsius: 48.0, gpuTempCelsius: 42.0, spikeLabel: nil)
    let second = HistoryObservation(
      timestamp: minute0 + 35, cpuPercent: 60, memoryUsedBytes: 12_884_901_888,
      memoryTotalBytes: 38_654_705_664, memoryPressure: .warning, gpuPercent: 30,
      netInBytesPerSecond: 300_000, netOutBytesPerSecond: 150_000,
      batteryPercent: 78, powerWatts: 16.0, thermalState: .fair,
      cpuTempCelsius: 62.0, gpuTempCelsius: 55.0, spikeLabel: "Xcode (88%)")
    let nextMinute = HistoryObservation(
      timestamp: minute0 + 65, cpuPercent: 10, memoryUsedBytes: 10_737_418_240,
      memoryTotalBytes: 38_654_705_664, memoryPressure: .normal, gpuPercent: nil,
      netInBytesPerSecond: nil, netOutBytesPerSecond: nil,
      batteryPercent: nil, powerWatts: nil, thermalState: .nominal,
      cpuTempCelsius: nil, gpuTempCelsius: nil, spikeLabel: nil)

    #expect(acc.add(first) == nil)
    #expect(acc.add(second) == nil)
    let rawCompleted = acc.add(nextMinute)
    let completed = try #require(rawCompleted)

    #expect(completed.timestamp == (minute0 / 60) * 60)
    #expect(completed.sampleCount == 2)
    #expect(completed.cpuAvgTenths == 400)
    #expect(completed.cpuPeakTenths == 600)
    #expect(completed.memoryPressure == .warning)
    #expect(completed.thermalState == .fair)
    #expect(completed.gpuAvgTenths == 200)
    #expect(completed.netInKBps == 200)
    #expect(completed.netOutKBps == 100)
    #expect(completed.batteryPercent == 79)
    #expect(completed.powerTenthsW == 140)
    #expect(completed.cpuTempTenthsC == 620)
    #expect(completed.spikeLabel == "Xcode (88%)")

    let rawFinal = acc.flush()
    let finalRow = try #require(rawFinal)
    #expect(finalRow.sampleCount == 1)
    #expect(finalRow.cpuAvgTenths == 100)
    #expect(acc.snapshot() == nil)
  }

  @Test("MonitorStore loads, clears, and builds spike labels against an in-memory HistoryStore")
  @MainActor
  func storeHistoryIntegrationAndSpikeLabel() async throws {
    let suiteName = "com.vinnycarpenter.SystemHeadroomTests.historystore.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defaults.removePersistentDomain(forName: suiteName)
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let historyStore = HistoryStore(path: ":memory:")
    let nowSec = Int64(Date().timeIntervalSince1970)
    let row = HistoryRollupRow(
      timestamp: (nowSec / 60) * 60,
      sampleCount: 4,
      cpuAvgTenths: 450,
      cpuPeakTenths: 880,
      memoryUsedMB: 14_000,
      memoryTotalMB: 36_864,
      memoryPressureMax: 2,
      gpuAvgTenths: 220,
      netInKBps: 500,
      netOutKBps: 120,
      batteryPercent: 72,
      powerTenthsW: 155,
      thermalStateMax: 1,
      cpuTempTenthsC: 610,
      gpuTempTenthsC: 540,
      spikeLabel: "Xcode (88.0%)"
    )
    await historyStore.insert(row)

    let store = MonitorStore(
      defaults: defaults, capability: .sandboxed,
      terminator: ProcessTerminator(
        runningApplication: { _ in nil },
        currentStartIdentity: { _ in nil },
        sendSignal: { _, _ in 0 }),
      alertDelivery: NoOpAlertDelivery(),
      hasBatteryHardware: false,
      historyStore: historyStore,
      startsHistoryRecorder: false)

    let loaded = await store.loadHistory(range: .oneHour)
    #expect(loaded.count == 1)
    #expect(loaded.first?.spikeLabel == "Xcode (88.0%)")

    await store.clearHistory()
    let afterClear = await store.loadHistory(range: .oneHour)
    #expect(afterClear.isEmpty)

    let xcode = AppGroup(
      groupKey: "com.apple.dt.Xcode",
      name: "Xcode",
      bundleIdentifier: "com.apple.dt.Xcode",
      representativePID: 101,
      cpuPercent: 78.0,
      memoryBytes: 8_000_000_000,
      children: [])
    let highCPUTick = MonitorTick(
      processes: [],
      system: SystemSummary(
        cpuPercent: 82.0, memoryUsedBytes: 20_000_000_000, memoryTotalBytes: 36_000_000_000),
      processMemoryMetric: .physicalFootprint,
      convention: .machineCapacity,
      logicalCoreCount: 12,
      sockets: nil,
      socketFallbackNames: [:],
      gpu: nil,
      volumes: [],
      diskActivity: [:],
      driveHealth: [])
    #expect(MonitorStore.spikeLabel(from: highCPUTick, topCPU: xcode, topMemory: xcode) == "Xcode (78%)")

    let calmApp = AppGroup(
      groupKey: "com.apple.Safari",
      name: "Safari",
      bundleIdentifier: "com.apple.Safari",
      representativePID: 202,
      cpuPercent: 2.0,
      memoryBytes: 12_000_000_000,
      children: [])
    let critMemTick = MonitorTick(
      processes: [],
      system: SystemSummary(
        cpuPercent: 12.0, memoryUsedBytes: 33_000_000_000, memoryTotalBytes: 36_000_000_000,
        memoryPressure: .critical),
      processMemoryMetric: .physicalFootprint,
      convention: .machineCapacity,
      logicalCoreCount: 12,
      sockets: nil,
      socketFallbackNames: [:],
      gpu: nil,
      volumes: [],
      diskActivity: [:],
      driveHealth: [])
    let rawMemLabel = MonitorStore.spikeLabel(from: critMemTick, topCPU: calmApp, topMemory: calmApp)
    let memLabel = try #require(rawMemLabel)
    #expect(memLabel.hasPrefix("Safari ("))

    let calmTick = MonitorTick(
      processes: [],
      system: SystemSummary(
        cpuPercent: 12.0, memoryUsedBytes: 10_000_000_000, memoryTotalBytes: 36_000_000_000,
        memoryPressure: .normal),
      processMemoryMetric: .physicalFootprint,
      convention: .machineCapacity,
      logicalCoreCount: 12,
      sockets: nil,
      socketFallbackNames: [:],
      gpu: nil,
      volumes: [],
      diskActivity: [:],
      driveHealth: [])
    #expect(MonitorStore.spikeLabel(from: calmTick, topCPU: calmApp, topMemory: calmApp) == nil)
  }

  @Test("History recording defaults to enabled and persists preference changes")
  @MainActor
  func historyPreferenceDefaultsOnAndPersists() throws {
    let suiteName = "com.vinnycarpenter.SystemHeadroomTests.history.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defaults.removePersistentDomain(forName: suiteName)
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let store = MonitorStore(
      defaults: defaults, capability: .sandboxed,
      terminator: ProcessTerminator(
        runningApplication: { _ in nil },
        currentStartIdentity: { _ in nil },
        sendSignal: { _, _ in 0 }),
      alertDelivery: NoOpAlertDelivery(),
      hasBatteryHardware: false)
    #expect(store.historyRecordingEnabled == true)

    store.historyRecordingEnabled = false
    let reloaded = MonitorStore(
      defaults: defaults, capability: .sandboxed,
      terminator: ProcessTerminator(
        runningApplication: { _ in nil },
        currentStartIdentity: { _ in nil },
        sendSignal: { _, _ in 0 }),
      alertDelivery: NoOpAlertDelivery(),
      hasBatteryHardware: false)
    #expect(reloaded.historyRecordingEnabled == false)
  }

  @Test("HistoryView renders cleanly inside an NSHostingView")
  @MainActor
  func historyViewRendersCleanly() {
    let store = PreviewFixtures.makeStore()
    let hosting = NSHostingView(rootView: HistoryView(store: store))
    let size = hosting.fittingSize
    #expect(size.width >= 640)
    #expect(size.height >= 460)
  }
}
