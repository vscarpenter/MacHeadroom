import Foundation
#if DIRECT_SMC_TEMPERATURE
  import IOKit
#endif
import Testing
import os

@testable import SystemHeadroom

/// Values copied from the M4 Pro transcripts in
/// Evidence/temperature-spike/ (December 20, 2026).
@Suite("Temperature selection")
struct TemperatureSelectorTests {
  private static func values(_ pairs: [(String, Double)]) -> [SMCTemperatureValue] {
    pairs.map { SMCTemperatureValue(key: $0.0, celsius: $0.1) }
  }

  /// The idle dump: performance cores asleep, reading junk or a flat 40.0.
  private static let idle = values([
    ("Tp00", -4.0), ("Tp0Y", 0.0), ("Tp05", 1.5), ("Tp01", 2.3), ("Tp0m", 5.2),
    ("Tp0D", 40.0),
    ("Te04", 34.11), ("Te05", 39.91), ("Te06", 43.59),
    ("Tg04", 33.96), ("Tg05", 40.36), ("Tg0z", 40.42),
  ])

  @Test("At idle the efficiency cores carry the CPU reading")
  func idleReading() {
    let reading = TemperatureSelector.reading(from: Self.idle)

    #expect(reading.cpuCelsius == 43.59)
    #expect(reading.gpuCelsius == 40.42)
  }

  @Test("Under CPU load the hottest performance core is the CPU reading")
  func cpuLoadReading() {
    let reading = TemperatureSelector.reading(
      from: Self.values([
        ("Tp1x", 71.9), ("Tp01", 66.1), ("Te06", 62.2), ("Tg04", 46.3), ("Tg1l", 54.9),
      ]))

    #expect(reading.cpuCelsius == 71.9)
    #expect(reading.gpuCelsius == 54.9)
  }

  @Test("Under GPU load half the performance keys stay at their sleeping value")
  func gpuLoadReading() {
    let reading = TemperatureSelector.reading(
      from: Self.values([
        ("Tp1x", 73.1), ("Tp0D", 40.0), ("Te06", 72.4), ("Tg0y", 80.3), ("Tg0z", 86.7),
      ]))

    #expect(reading.cpuCelsius == 73.1)
    #expect(reading.gpuCelsius == 86.7)
  }

  @Test("The hottest key wins, which is the higher variant of each sensor")
  func higherVariantWins() {
    let reading = TemperatureSelector.reading(
      from: Self.values([("Tp0D", 40.0), ("Te04", 34.11), ("Tg04", 33.96), ("Tg05", 40.36)]))

    #expect(reading.cpuCelsius == 34.11)
    #expect(reading.gpuCelsius == 40.36)
  }

  @Test("Sleeping performance cores alone give no CPU reading")
  func sleepingCoresOnly() {
    let reading = TemperatureSelector.reading(
      from: Self.values([("Tp0D", 40.0), ("Tp01", 2.3), ("Tg05", 40.36)]))

    #expect(reading.cpuCelsius == nil)
    #expect(reading.gpuCelsius == 40.36)
  }

  @Test("A chip with no performance family shows no CPU reading")
  func noPerformanceFamily() {
    let reading = TemperatureSelector.reading(
      from: Self.values([("Te06", 43.59), ("Tg05", 40.36)]))

    #expect(reading.cpuCelsius == nil)
    #expect(reading.gpuCelsius == 40.36)
  }

  @Test("A chip with no GPU family shows no GPU reading")
  func noGraphicsFamily() {
    let reading = TemperatureSelector.reading(
      from: Self.values([("Tp1x", 71.9), ("Te06", 62.2)]))

    #expect(reading.cpuCelsius == 71.9)
    #expect(reading.gpuCelsius == nil)
  }

  @Test("Values outside 10 to 150 degrees, and values that are not numbers, are dropped")
  func implausibleValues() {
    let reading = TemperatureSelector.reading(
      from: Self.values([
        ("Tp1x", .nan), ("Tp01", 9.9), ("Te06", 200), ("Te04", .infinity),
        ("Tg04", -9201.1), ("Tg05", 150.1),
      ]))

    #expect(reading.cpuCelsius == nil)
    #expect(reading.gpuCelsius == nil)
    #expect(TemperatureSelector.isPlausible(10))
    #expect(TemperatureSelector.isPlausible(150))
    #expect(!TemperatureSelector.isPlausible(40.0))
    #expect(TemperatureSelector.isPlausible(40.1))
  }

  @Test("Other key families never reach a reading")
  func otherFamiliesIgnored() {
    let reading = TemperatureSelector.reading(
      from: Self.values([("Tp0D", 40.0), ("TCMz", 86.7), ("Ts0I", 55.1), ("TPD0", 61.0)]))

    #expect(reading.cpuCelsius == nil)
    #expect(reading.gpuCelsius == nil)
  }

  @Test("No values give an empty reading")
  func empty() {
    #expect(
      TemperatureSelector.reading(from: [])
        == TemperatureReading(cpuCelsius: nil, gpuCelsius: nil))
  }

  @Test("Only recognized M-series CPU and GPU sensor keys are read")
  func keyFilter() {
    #expect(TemperatureSelector.isTemperatureKey("Tp1x"))
    #expect(TemperatureSelector.isTemperatureKey("Te06"))
    #expect(TemperatureSelector.isTemperatureKey("Tg0z"))
    #expect(TemperatureSelector.isTemperatureKey("Tf04"))
    #expect(TemperatureSelector.isTemperatureKey("Tf14"))
    #expect(!TemperatureSelector.isTemperatureKey("TfC0"))
    #expect(!TemperatureSelector.isTemperatureKey("TCMz"))
    #expect(!TemperatureSelector.isTemperatureKey("TP0P"))
    #expect(!TemperatureSelector.isTemperatureKey("TG0P"))
    #expect(!TemperatureSelector.isTemperatureKey("#KEY"))
  }

  @Test("M3 Tf performance-core and GPU keys produce CPU and GPU readings while ignoring TfC keys")
  func m3KeysReading() {
    let reading = TemperatureSelector.reading(
      from: Self.values([
        ("Te05", 42.1), ("Tf04", 68.5), ("Tf09", 40.0),
        ("Tf14", 57.2), ("Tf2A", 61.8), ("TfC0", 95.0),
      ]))

    #expect(reading.cpuCelsius == 68.5)
    #expect(reading.gpuCelsius == 61.8)
  }

  @Test("Key codes pack four characters, first character high")
  func keyCodes() {
    #expect(SMCKeyCode.code("Tg0z") == 0x5467_307A)
    #expect(SMCKeyCode.code("flt ") == 0x666C_7420)
    #expect(SMCKeyCode.code("#KEY") == 0x234B_4559)
    #expect(SMCKeyCode.string(0x5467_307A) == "Tg0z")
    #expect(SMCKeyCode.string(SMCKeyCode.code("Te06")) == "Te06")
  }

  @Test("The capability follows the build flavor and sandbox")
  func capabilityFollowsSandbox() {
    #expect(TemperatureCapability.forSandboxedBuild(true) == .sandboxed)
    #expect(TemperatureCapability.forSandboxedBuild(false) == .available)
    #if DIRECT_SMC_TEMPERATURE
      #expect(
        TemperatureCapability.current
          == TemperatureCapability.forSandboxedBuild(AppSandboxStatus.current == .enabled))
    #else
      #expect(TemperatureCapability.current == .sandboxed)
    #endif
  }
}

@Suite("Temperature presentation")
struct TemperaturePresentationTests {
  private static let britain = Locale(identifier: "en_GB")
  private static let unitedStates = Locale(identifier: "en_US")
  private static let summary = SystemSummary(
    cpuPercent: 34.2, memoryUsedBytes: 12_800_000_000, memoryTotalBytes: 36_000_000_000)

  @Test("A reading rounds to a whole degree in the reader's unit")
  func labelByLocale() throws {
    let celsius = try #require(
      TemperaturePresentation.label(celsius: 43.59, locale: Self.britain))
    #expect(celsius.contains("44"))
    #expect(celsius.contains("C"))

    let fahrenheit = try #require(
      TemperaturePresentation.label(celsius: 43.59, locale: Self.unitedStates))
    #expect(fahrenheit.contains("111"))
    #expect(fahrenheit.contains("F"))
  }

  @Test("No reading gives no label")
  func missingLabel() {
    #expect(TemperaturePresentation.label(celsius: nil, locale: Self.britain) == nil)
    #expect(TemperaturePresentation.label(celsius: .nan, locale: Self.britain) == nil)
  }

  @Test("The GPU tab gains a temperature row after memory")
  func gpuRow() throws {
    let rows = GPUPresentation.statRows(
      PreviewFixtures.gpuSample, installedMemoryBytes: 48_000_000_000,
      temperatureCelsius: 40.42, locale: Self.britain)

    #expect(rows.map(\.id) == ["gpu-utilization", "gpu-memory", "gpu-temperature"])
    let row = try #require(rows.last)
    #expect(row.title == "GPU Temperature")
    #expect(row.subtitle == "Hottest GPU sensor")
    #expect(row.value.contains("40"))
    #expect(row.value.contains("C"))
    #expect(row.usedFraction == nil)
    #expect(!row.isAccented)
  }

  @Test("Without a reading the GPU tab has no temperature row")
  func gpuRowAbsent() {
    let unread = GPUPresentation.statRows(
      PreviewFixtures.gpuSample, installedMemoryBytes: 48_000_000_000)
    let notANumber = GPUPresentation.statRows(
      PreviewFixtures.gpuSample, installedMemoryBytes: 48_000_000_000,
      temperatureCelsius: .nan, locale: Self.britain)

    #expect(unread.map(\.id) == ["gpu-utilization", "gpu-memory"])
    #expect(notANumber.map(\.id) == ["gpu-utilization", "gpu-memory"])
  }

  @Test("The CPU detail line ends with the temperature")
  func cpuDetail() throws {
    let withReading = CPUPresentation.usageDetail(
      Self.summary, temperatureCelsius: 43.59, locale: Self.britain)
    let without = CPUPresentation.usageDetail(
      Self.summary, temperatureCelsius: nil, locale: Self.britain)
    let label = try #require(
      TemperaturePresentation.label(celsius: 43.59, locale: Self.britain))

    #expect(
      without
        == "\(ValueFormatting.percent(34.2)) in use · "
        + "\(ValueFormatting.bytes(12_800_000_000)) of \(ValueFormatting.bytes(36_000_000_000))")
    #expect(withReading == "\(without) · \(label)")
  }

  @Test("The CPU detail line drops memory when it is unread")
  func cpuDetailWithoutMemory() throws {
    let summary = SystemSummary(cpuPercent: 34.2, memoryUsedBytes: 0, memoryTotalBytes: 0)
    let label = try #require(
      TemperaturePresentation.label(celsius: 43.59, locale: Self.britain))

    #expect(
      CPUPresentation.usageDetail(summary, temperatureCelsius: nil, locale: Self.britain)
        == "\(ValueFormatting.percent(34.2)) in use")
    #expect(
      CPUPresentation.usageDetail(summary, temperatureCelsius: 43.59, locale: Self.britain)
        == "\(ValueFormatting.percent(34.2)) in use · \(label)")
  }

  @Test("The Classic header label carries the temperature after CPU")
  func classicLabel() throws {
    let label = try #require(
      TemperaturePresentation.label(celsius: 43.59, locale: Self.britain))

    #expect(
      CPUPresentation.classicLabel(
        cpuPercent: 34.2, temperatureCelsius: nil, locale: Self.britain)
        == "\(ValueFormatting.percent(34.2)) CPU")
    #expect(
      CPUPresentation.classicLabel(
        cpuPercent: 34.2, temperatureCelsius: 43.59, locale: Self.britain)
        == "\(ValueFormatting.percent(34.2)) CPU · \(label)")
  }

  @Test("Elevated thermal state surfaces when SMC temperature is absent")
  func thermalStateFallbackPresentation() throws {
    let hotSummary = SystemSummary(
      cpuPercent: 34.2, memoryUsedBytes: 12_800_000_000, memoryTotalBytes: 36_000_000_000,
      thermalState: .serious)
    let detail = CPUPresentation.usageDetail(
      hotSummary, temperatureCelsius: nil, locale: Self.britain)
    #expect(detail.hasSuffix(" · Thermal: Serious"))

    let classic = CPUPresentation.classicLabel(
      cpuPercent: 34.2, temperatureCelsius: nil, thermalState: .critical, locale: Self.britain)
    #expect(classic == "\(ValueFormatting.percent(34.2)) CPU · Critical")

    let rows = GPUPresentation.statRows(
      PreviewFixtures.gpuSample, installedMemoryBytes: 48_000_000_000,
      temperatureCelsius: nil, thermalState: .serious, locale: Self.britain)
    #expect(rows.map(\.id) == ["gpu-utilization", "gpu-memory", "thermal-state"])
    let thermalRow = try #require(rows.last)
    #expect(thermalRow.value == "Serious")
    #expect(thermalRow.isAccented)
  }
}

/// The sampler service paces the SMC read. These drive the real service
/// with a counting stand-in for the read the sandbox denies.
@Suite("Temperature tick")
struct TemperatureTickTests {
  private static let reading = TemperatureReading(cpuCelsius: 43.59, gpuCelsius: 40.42)

  private static func service(
    calls: OSAllocatedUnfairLock<Int>, intervalNanoseconds: UInt64
  ) -> SamplerService {
    SamplerService(
      driveHealthReader: nil,
      volumeFactsReader: { [] },
      spaceReadingReader: { _ in nil },
      temperatureReader: {
        calls.withLock { $0 += 1 }
        return reading
      },
      temperatureReadIntervalNanoseconds: intervalNanoseconds)
  }

  @Test("Temperature is read once per interval, not once per tick")
  func paced() async {
    let calls = OSAllocatedUnfairLock(initialState: 0)
    let service = Self.service(calls: calls, intervalNanoseconds: 60_000_000_000)

    let first = await service.tick(convention: .machineCapacity)
    let second = await service.tick(convention: .machineCapacity)

    #expect(calls.withLock { $0 } == 1)
    #expect(first.temperature == Self.reading)
    #expect(second.temperature == Self.reading)
  }

  @Test("A zero interval reads temperature on every tick")
  func unpaced() async {
    let calls = OSAllocatedUnfairLock(initialState: 0)
    let service = Self.service(calls: calls, intervalNanoseconds: 0)

    _ = await service.tick(convention: .machineCapacity)
    _ = await service.tick(convention: .machineCapacity)

    #expect(calls.withLock { $0 } == 2)
  }

  @Test("A tick after a pause reads again inside the interval")
  func resumeReadsAgain() async {
    let calls = OSAllocatedUnfairLock(initialState: 0)
    let service = Self.service(calls: calls, intervalNanoseconds: 60_000_000_000)

    _ = await service.tick(convention: .machineCapacity)
    _ = await service.tick(convention: .machineCapacity, resumingAfterPause: true)

    #expect(calls.withLock { $0 } == 2)
  }

  @Test("Narrow background scopes skip the read and carry no temperature")
  func narrowScopesSkip() async {
    let calls = OSAllocatedUnfairLock(initialState: 0)
    let service = Self.service(calls: calls, intervalNanoseconds: 60_000_000_000)

    _ = await service.tick(convention: .machineCapacity, scope: .full)
    let hostOnly = await service.tick(convention: .machineCapacity, scope: .hostCPUOnly)
    let processes = await service.tick(convention: .machineCapacity, scope: .processesAndHost)

    #expect(hostOnly.temperature == nil)
    #expect(processes.temperature == nil)
    #expect(calls.withLock { $0 } == 1)

    // Returning to a full tick counts as a resume, so it reads at once.
    let upgraded = await service.tick(convention: .machineCapacity, scope: .full)
    #expect(upgraded.temperature == Self.reading)
    #expect(calls.withLock { $0 } == 2)
  }

  @Test("With no reader, as in the sandboxed build, a tick carries no temperature")
  func noReader() async {
    let service = SamplerService(driveHealthReader: nil, temperatureReader: nil)

    let tick = await service.tick(convention: .machineCapacity)

    #expect(tick.temperature == nil)
  }

  @Test("Only an unsandboxed Direct build installs a temperature reader")
  func defaultReaderFollowsSandbox() {
    #if DIRECT_SMC_TEMPERATURE
      let expectsReader = AppSandboxStatus.current == .disabled
    #else
      let expectsReader = false
    #endif
    #expect((SamplerService.liveTemperatureReader() != nil) == expectsReader)
  }
}

@Suite("Store temperature state")
@MainActor
struct StoreTemperatureTests {
  private static func makeStore(
    sampler: SamplerService, capability: TemperatureCapability
  ) throws -> MonitorStore {
    let suiteName = "com.vinnycarpenter.SystemHeadroomTests.temperature.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defaults.removePersistentDomain(forName: suiteName)
    return MonitorStore(
      sampler: sampler, defaults: defaults, capability: .sandboxed,
      terminator: ProcessTerminator(
        runningApplication: { _ in nil },
        currentStartIdentity: { _ in nil },
        sendSignal: { _, _ in 0 }),
      alertDelivery: NoOpAlertDelivery(),
      temperatureCapability: capability)
  }

  @Test("The store publishes the tick's temperature")
  func publishes() async throws {
    let reading = TemperatureReading(cpuCelsius: 71.9, gpuCelsius: 54.9)
    let store = try Self.makeStore(
      sampler: SamplerService(driveHealthReader: nil, temperatureReader: { reading }),
      capability: .available)

    #expect(store.temperature == nil)
    await store.refreshNow()

    #expect(store.temperature == reading)
    #expect(store.canReadTemperature)
  }

  @Test("A sandboxed store has no reader and says it cannot read temperature")
  func sandboxed() async throws {
    let store = try Self.makeStore(
      sampler: SamplerService(driveHealthReader: nil, temperatureReader: nil),
      capability: .sandboxed)

    await store.refreshNow()

    #expect(store.temperature == nil)
    #expect(!store.canReadTemperature)
  }
}

@Suite("Temperature live")
struct TemperatureLiveTests {
  #if DIRECT_SMC_TEMPERATURE
    /// The sandbox denies user clients, so this runs only in an
    /// unsandboxed test host with DIRECT_SMC_TEMPERATURE enabled
    /// (see CLAUDE.md, "Verifying UI changes").
    @Test(
      "Unsandboxed SMC read returns a CPU and a GPU temperature",
      .enabled(
        if: AppSandboxStatus.current == .disabled && !TestHardware.isVirtualMachine,
        "needs an unsandboxed host on a physical Mac"))
    func liveRead() throws {
      let sampler = SMCTemperatureSampler()
      let start = ContinuousClock.now
      let first = try #require(sampler.sample())
      let firstDuration = ContinuousClock.now - start
      let again = ContinuousClock.now
      let second = try #require(sampler.sample())
      let secondDuration = ContinuousClock.now - again

      let cpu = try #require(second.cpuCelsius)
      let gpu = try #require(second.gpuCelsius)
      #expect((10...130).contains(cpu))
      #expect((10...130).contains(gpu))
      print("TEMPERATURE first=\(first) in \(firstDuration), second=\(second) in \(secondDuration)")
    }

    /// The Direct-only gate rests on this denial. The spike's sandboxed
    /// probe crashed before it could measure it, so the test host does:
    /// its extra entitlements cover file reads, not user clients.
    /// Measured December 20, 2026: 0xe00002e2, kIOReturnNotPermitted.
    @Test(
      "The App Sandbox denies the SMC user client",
      .enabled(
        if: AppSandboxStatus.current == .enabled && !TestHardware.isVirtualMachine,
        "needs the sandboxed host on a physical Mac"))
    func sandboxDeniesOpen() {
      var connection: io_connect_t = 0
      let result = HeadroomSMCOpen(&connection)
      HeadroomSMCClose(connection)

      print("SMC_SANDBOX_OPEN result=0x\(String(UInt32(bitPattern: result), radix: 16))")
      #expect(
        result != KERN_SUCCESS,
        "The sandbox let the SMC open. Temperature is gated to Direct on the opposite result.")
    }
  #else
    /// App Store builds compile without DIRECT_SMC_TEMPERATURE so no
    /// AppleSMC strings or user-client calls ship in the App Store binary.
    @Test("App Store binary compiles out AppleSMC and SMCTemperatureSampler")
    func appStoreBuildHasNoSMCCode() throws {
      #expect(TemperatureCapability.current == .sandboxed)
      #expect(SamplerService.liveTemperatureReader() == nil)

      let executableURL = try #require(Bundle.main.executableURL)
      let binary = try Data(contentsOf: executableURL)
      #expect(binary.range(of: Data("AppleSMC".utf8)) == nil)
      #expect(binary.range(of: Data("HeadroomSMCOpen".utf8)) == nil)
      #expect(binary.range(of: Data("SMCTemperatureSampler".utf8)) == nil)
    }
  #endif
}
