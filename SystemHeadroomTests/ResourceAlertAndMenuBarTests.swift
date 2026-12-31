import Foundation
import Testing

@testable import SystemHeadroom

@Suite("Menu bar presentation")
struct MenuBarPresentationTests {
  private static let britain = Locale(identifier: "en_GB")

  private static let healthySummary = SystemSummary(
    cpuPercent: 22.4, memoryUsedBytes: 12_000_000_000, memoryTotalBytes: 36_000_000_000,
    memoryPressure: .normal, swapUsedBytes: 0, thermalState: .nominal)

  @Test("Available menu bar modes gate Battery to laptops and Temperature to Direct")
  func availableModesGatedByCapabilities() {
    let desktopAppStore = MenuBarDisplayMode.availableModes(
      hasBattery: false, canReadTemperature: false)
    #expect(!desktopAppStore.contains(.battery))
    #expect(!desktopAppStore.contains(.temperature))
    #expect(desktopAppStore.contains(.adaptive))

    let laptopDirect = MenuBarDisplayMode.availableModes(
      hasBattery: true, canReadTemperature: true)
    #expect(laptopDirect.contains(.battery))
    #expect(laptopDirect.contains(.temperature))
  }

  @Test("Adaptive mode stays quiet when healthy and prioritizes tightest constraints")
  func adaptiveModePrioritizesTightestConstraint() {
    #expect(
      MenuBarPresentation.text(
        for: .adaptive, summary: Self.healthySummary, volumes: [],
        network: nil, power: nil, temperature: nil, locale: Self.britain) == nil)

    // Critical memory pressure takes top priority.
    var critical = Self.healthySummary
    critical.memoryPressure = .critical
    #expect(
      MenuBarPresentation.text(
        for: .adaptive, summary: critical, volumes: [],
        network: nil, power: nil, temperature: nil, locale: Self.britain) == "Mem!")

    // Serious thermal state surfaces temperature (Direct) or "Warm" (App Store).
    var hot = Self.healthySummary
    hot.thermalState = .serious
    #expect(
      MenuBarPresentation.text(
        for: .adaptive, summary: hot, volumes: [],
        network: nil, power: nil, temperature: nil, locale: Self.britain) == "Warm")
    #expect(
      MenuBarPresentation.text(
        for: .adaptive, summary: hot, volumes: [],
        network: nil, power: nil,
        temperature: TemperatureReading(cpuCelsius: 92, gpuCelsius: 70),
        locale: Self.britain)?.contains("92") == true)

    // High CPU >= 80%.
    let busy = SystemSummary(
      cpuPercent: 86.2, memoryUsedBytes: 12_000_000_000, memoryTotalBytes: 36_000_000_000,
      memoryPressure: .normal, thermalState: .nominal)
    #expect(
      MenuBarPresentation.text(
        for: .adaptive, summary: busy, volumes: [],
        network: nil, power: nil, temperature: nil, locale: Self.britain) == "86% CPU")

    // Low startup disk <= 10%.
    let tightDisk = [
      VolumeSnapshot(
        mountPath: "/", name: "Macintosh HD", totalBytes: 500_000_000_000,
        freeBytes: 30_000_000_000, isStartup: true, location: .internal,
        medium: .solidState, interconnect: nil, formatDescription: "APFS", physicalDisk: "disk0")
    ]
    #expect(
      MenuBarPresentation.text(
        for: .adaptive, summary: Self.healthySummary, volumes: tightDisk,
        network: nil, power: nil, temperature: nil, locale: Self.britain) == "6% Disk")

    // Low battery <= 15% on battery power.
    let lowBattery = PowerSnapshot(
      chargePercent: 12, state: .battery, powerWatts: 11, timeRemainingMinutes: 30,
      healthPercent: 95, cycleCount: 50, adapterWatts: nil, isLowPowerMode: false)
    #expect(
      MenuBarPresentation.text(
        for: .adaptive, summary: Self.healthySummary, volumes: [],
        network: nil, power: lowBattery, temperature: nil, locale: Self.britain) == "12% Bat")
  }

  @Test("Explicit menu bar modes format CPU, memory headroom, network, battery, and temperature")
  func explicitModesFormatValues() {
    let net = NetworkThroughput(
      downloadBytesPerSecond: 4_800_000, uploadBytesPerSecond: 500_000, activeInterfaces: ["en0"])
    let power = PowerSnapshot(
      chargePercent: 80, state: .battery, powerWatts: 12, timeRemainingMinutes: 200,
      healthPercent: 96, cycleCount: 50, adapterWatts: nil, isLowPowerMode: false)
    let temp = TemperatureReading(cpuCelsius: 54.4, gpuCelsius: 48.0)

    #expect(
      MenuBarPresentation.text(
        for: .cpuPercent, summary: Self.healthySummary, volumes: [],
        network: net, power: power, temperature: temp, locale: Self.britain) == "22%")
    #expect(
      MenuBarPresentation.text(
        for: .memoryHeadroom, summary: Self.healthySummary, volumes: [],
        network: net, power: power, temperature: temp, locale: Self.britain) == "67% Mem")
    #expect(
      MenuBarPresentation.text(
        for: .network, summary: Self.healthySummary, volumes: [],
        network: net, power: power, temperature: temp, locale: Self.britain) == "↓ 4.8 MB/s")
    #expect(
      MenuBarPresentation.text(
        for: .battery, summary: Self.healthySummary, volumes: [],
        network: net, power: power, temperature: temp, locale: Self.britain) == "80%")
    #expect(
      MenuBarPresentation.text(
        for: .temperature, summary: Self.healthySummary, volumes: [],
        network: net, power: power, temperature: temp, locale: Self.britain)?.contains("54") == true)
  }
}

@Suite("Multi-resource alerts")
struct ResourceAlertTrackerTests {
  @Test("Memory pressure alert requires sustain duration and honors cooldown")
  func memoryPressureSustainAndCooldown() {
    var tracker = ResourceAlertTracker()
    var policy = SystemAlertPolicy()
    policy.memoryPressureEnabled = true
    policy.memorySustainSeconds = 30
    policy.memoryCooldownSeconds = 600

    let t0 = SuspendingClock.now
    let critical = SystemSummary(
      cpuPercent: 20, memoryUsedBytes: 30_000_000_000, memoryTotalBytes: 36_000_000_000,
      memoryPressure: .critical, swapUsedBytes: 4_000_000_000)

    #expect(tracker.observe(summary: critical, volumes: [], driveHealth: [], at: t0, policy: policy).isEmpty)
    #expect(
      tracker.observe(
        summary: critical, volumes: [], driveHealth: [], at: t0.advanced(by: .seconds(29)), policy: policy
      ).isEmpty)

    let fired = tracker.observe(
      summary: critical, volumes: [], driveHealth: [], at: t0.advanced(by: .seconds(30)), policy: policy)
    #expect(fired.count == 1)
    #expect(fired.first?.kind == .memoryPressure)

    // Still in same episode -> no duplicate.
    #expect(
      tracker.observe(
        summary: critical, volumes: [], driveHealth: [], at: t0.advanced(by: .seconds(60)), policy: policy
      ).isEmpty)

    // Recovers then spikes again inside cooldown -> suppressed.
    var normal = critical
    normal.memoryPressure = .normal
    _ = tracker.observe(
      summary: normal, volumes: [], driveHealth: [], at: t0.advanced(by: .seconds(70)), policy: policy)
    _ = tracker.observe(
      summary: critical, volumes: [], driveHealth: [], at: t0.advanced(by: .seconds(80)), policy: policy)
    #expect(
      tracker.observe(
        summary: critical, volumes: [], driveHealth: [], at: t0.advanced(by: .seconds(120)), policy: policy
      ).isEmpty)
  }

  @Test("Low disk space, thermal throttling, and NVMe SMART warnings fire once per episode")
  func diskThermalAndSmartAlerts() {
    var tracker = ResourceAlertTracker()
    var policy = SystemAlertPolicy()
    policy.lowDiskSpaceEnabled = true
    policy.lowDiskThresholdGB = 20
    policy.thermalAlertsEnabled = true
    policy.thermalSustainSeconds = 60
    policy.driveHealthAlertsEnabled = true

    let t0 = SuspendingClock.now
    let summary = SystemSummary(
      cpuPercent: 40, memoryUsedBytes: 10_000_000_000, memoryTotalBytes: 36_000_000_000,
      memoryPressure: .normal, thermalState: .serious)
    let lowVolume = [
      VolumeSnapshot(
        mountPath: "/", name: "Macintosh HD", totalBytes: 500_000_000_000,
        freeBytes: 12_000_000_000, isStartup: true, location: .internal,
        medium: .solidState, interconnect: nil, formatDescription: "APFS", physicalDisk: "disk0")
    ]
    let badDrive = [
      DriveHealth(
        criticalWarning: 1, temperatureKelvin: 325, availableSpare: 5,
        availableSpareThreshold: 10, percentageUsed: 98, physicalDisk: "disk0")
    ]

    let first = tracker.observe(
      summary: summary, volumes: lowVolume, driveHealth: badDrive, at: t0, policy: policy)
    #expect(Set(first.map(\.kind)) == [.lowDiskSpace, .driveHealth])

    let afterSustain = tracker.observe(
      summary: summary, volumes: lowVolume, driveHealth: badDrive,
      at: t0.advanced(by: .seconds(60)), policy: policy)
    #expect(afterSustain.map(\.kind) == [.thermalThrottling])
  }

  @Test("Per-app CPU alert mute suppresses notifications for muted apps")
  @MainActor
  func perAppMuteSuppressesCPUAlert() throws {
    let delivery = RecordingAlertDelivery()
    let store = StoreAlertTests.makeStore(delivery: delivery)
    store.cpuAlertsEnabled = true
    store.cpuAlertThresholdPercent = 50
    store.cpuAlertSustainSeconds = 0

    let group = StoreAlertTests.group("Xcode", cpu: 95)
    store.toggleMuteCPUAlert(for: group)
    #expect(store.isCPUAlertMuted(for: group))

    store.evaluateAlerts(
      groups: [group], convention: .perCore, logicalCoreCount: 14, now: SuspendingClock.now)
    #expect(delivery.delivered.isEmpty)

    store.clearMutedCPUAlerts()
    #expect(!store.isCPUAlertMuted(for: group))
    store.evaluateAlerts(
      groups: [group], convention: .perCore, logicalCoreCount: 14, now: SuspendingClock.now)
    #expect(delivery.delivered.count == 1)
  }

  @Test("Legacy showsMenuBarText preference migrates into menuBarDisplayMode")
  @MainActor
  func legacyMenuBarPreferenceMigrates() throws {
    let suiteName = "com.vinnycarpenter.SystemHeadroomTests.menubar.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defaults.removePersistentDomain(forName: suiteName)
    defer { defaults.removePersistentDomain(forName: suiteName) }
    defaults.set(true, forKey: "showsMenuBarText")

    let store = MonitorStore(
      defaults: defaults, capability: .sandboxed,
      terminator: ProcessTerminator(
        runningApplication: { _ in nil },
        currentStartIdentity: { _ in nil },
        sendSignal: { _, _ in 0 }),
      alertDelivery: NoOpAlertDelivery(),
      hasBatteryHardware: false)
    #expect(store.menuBarDisplayMode == .cpuPercent)
    #expect(store.showsMenuBarText)
    #expect(store.samplingScope == .hostCPUOnly)

    store.menuBarDisplayMode = .adaptive
    #expect(store.samplingScope == .hostMetrics)
  }
}
