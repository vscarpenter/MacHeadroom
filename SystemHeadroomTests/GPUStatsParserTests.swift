import Foundation
import Testing

@testable import SystemHeadroom

/// Fixtures mirror the registry shapes measured on an M4 Pro
/// (Evidence/gpu-drives-spike/): the accelerator's own properties, and
/// one dictionary per child user client.
@Suite("GPU stats parser")
struct GPUStatsParserTests {
  private static func accelerator(
    statistics: [String: Any] = [
      "Device Utilization %": 27,
      "Renderer Utilization %": 27,
      "Tiler Utilization %": 12,
      "Alloc system memory": 5_182_881_792,
      "In use system memory": 1_850_884_096,
    ],
    model: Any = "Apple M4 Pro"
  ) -> [String: Any] {
    ["PerformanceStatistics": statistics, "model": model, "gpu-core-count": 20]
  }

  private static func client(_ creator: String, times: [UInt64]) -> [String: Any] {
    let usage: [[String: Any]] = times.map {
      ["API": "Metal", "accumulatedGPUTime": $0, "lastSubmittedTime": 1]
    }
    return ["IOUserClientCreator": creator, "AppUsage": usage]
  }

  @Test("A full reading carries utilization, memory, model, and core count")
  func fullReading() throws {
    let reading = try #require(
      GPUStatsParser.reading(accelerator: Self.accelerator(), clients: []))

    #expect(reading.deviceUtilizationPercent == 27)
    #expect(reading.rendererUtilizationPercent == 27)
    #expect(reading.tilerUtilizationPercent == 12)
    #expect(reading.allocatedMemoryBytes == 5_182_881_792)
    #expect(reading.inUseMemoryBytes == 1_850_884_096)
    #expect(reading.model == "Apple M4 Pro")
    #expect(reading.coreCount == 20)
    #expect(reading.gpuTimeNanosecondsByPID.isEmpty)
  }

  @Test("No device utilization means no reading")
  func missingUtilization() {
    let noKey = Self.accelerator(statistics: ["Tiler Utilization %": 12])
    #expect(GPUStatsParser.reading(accelerator: noKey, clients: []) == nil)
    #expect(GPUStatsParser.reading(accelerator: [:], clients: []) == nil)

    let wrongType = Self.accelerator(statistics: ["Device Utilization %": "busy"])
    #expect(GPUStatsParser.reading(accelerator: wrongType, clients: []) == nil)

    let booleanUtil = Self.accelerator(statistics: ["Device Utilization %": true])
    #expect(GPUStatsParser.reading(accelerator: booleanUtil, clients: []) == nil)

    let infiniteUtil = Self.accelerator(statistics: ["Device Utilization %": Double.infinity])
    #expect(GPUStatsParser.reading(accelerator: infiniteUtil, clients: []) == nil)

    let nanUtil = Self.accelerator(statistics: ["Device Utilization %": Double.nan])
    #expect(GPUStatsParser.reading(accelerator: nanUtil, clients: []) == nil)
  }

  @Test("Boolean and non-finite optional GPU counters are ignored")
  func ignoresBooleanAndNonFiniteOptionalCounters() throws {
    let props: [String: Any] = [
      "PerformanceStatistics": [
        "Device Utilization %": 10,
        "Renderer Utilization %": Double.infinity,
        "Tiler Utilization %": true,
        "Alloc system memory": Double.nan,
        "In use system memory": false,
      ] as [String: Any],
      "gpu-core-count": true,
    ]
    let reading = try #require(GPUStatsParser.reading(accelerator: props, clients: []))
    #expect(reading.deviceUtilizationPercent == 10)
    #expect(reading.rendererUtilizationPercent == nil)
    #expect(reading.tilerUtilizationPercent == nil)
    #expect(reading.allocatedMemoryBytes == nil)
    #expect(reading.inUseMemoryBytes == nil)
    #expect(reading.coreCount == nil)

    let overflowProps: [String: Any] = [
      "PerformanceStatistics": [
        "Device Utilization %": 5,
        "Alloc system memory": 1e30,
      ] as [String: Any],
      "gpu-core-count": Double.nan,
    ]
    let overflowReading = try #require(
      GPUStatsParser.reading(accelerator: overflowProps, clients: []))
    #expect(overflowReading.allocatedMemoryBytes == nil)
    #expect(overflowReading.coreCount == nil)
  }

  @Test("Optional counters that are missing stay nil")
  func missingOptionalCounters() throws {
    let sparse = Self.accelerator(statistics: ["Device Utilization %": 3])
    let reading = try #require(GPUStatsParser.reading(accelerator: sparse, clients: []))

    #expect(reading.deviceUtilizationPercent == 3)
    #expect(reading.rendererUtilizationPercent == nil)
    #expect(reading.allocatedMemoryBytes == nil)
    #expect(reading.inUseMemoryBytes == nil)
  }

  @Test("A model stored as NUL-terminated data decodes to text")
  func modelAsData() throws {
    let data = Data("AMD Radeon Pro 5500M".utf8) + Data([0])
    let reading = try #require(
      GPUStatsParser.reading(accelerator: Self.accelerator(model: data), clients: []))

    #expect(reading.model == "AMD Radeon Pro 5500M")
  }

  @Test("Discrete Intel/AMD GPUs fall back to GPU Activity(%) and vramUsedBytes/vramFreeBytes")
  func discreteVRAMAndActivityFallback() throws {
    let discrete = Self.accelerator(
      statistics: [
        "GPU Activity(%)": 42,
        "vramUsedBytes": 2_000_000_000,
        "vramFreeBytes": 6_000_000_000,
      ],
      model: "AMD Radeon Pro 5500M")
    let reading = try #require(GPUStatsParser.reading(accelerator: discrete, clients: []))
    #expect(reading.deviceUtilizationPercent == 42)
    #expect(reading.allocatedMemoryBytes == 2_000_000_000)
    #expect(reading.inUseMemoryBytes == nil)
    #expect(reading.totalVRAMBytes == 8_000_000_000)
    #expect(reading.isDedicatedVRAM)

    let partial = Self.accelerator(
      statistics: [
        "GPU Activity(%)": 15,
        "vramUsedBytes": 1_000_000_000,
        "In use system memory": 500_000_000,
      ],
      model: "AMD Radeon Pro 5500M")
    let partialReading = try #require(GPUStatsParser.reading(accelerator: partial, clients: []))
    #expect(partialReading.allocatedMemoryBytes == 1_000_000_000)
    #expect(partialReading.inUseMemoryBytes == nil)
    #expect(partialReading.totalVRAMBytes == nil)
    #expect(partialReading.isDedicatedVRAM)
  }

  @Test("GPU time sums across usage entries and across one pid's clients")
  func sumsPerPID() throws {
    let clients = [
      Self.client("pid 653, WindowServer", times: [6_879_279_887_083, 122_007_416, 0]),
      Self.client("pid 653, WindowServer", times: [142_360_541]),
      Self.client("pid 9001, Final Cut Pro", times: [5_000]),
    ]
    let reading = try #require(
      GPUStatsParser.reading(accelerator: Self.accelerator(), clients: clients))

    #expect(
      reading.gpuTimeNanosecondsByPID[653] == 6_879_279_887_083 + 122_007_416 + 142_360_541)
    #expect(reading.gpuTimeNanosecondsByPID[9001] == 5_000)
    #expect(reading.clientNamesByPID[653] == "WindowServer")
    #expect(reading.clientNamesByPID[9001] == "Final Cut Pro")
  }

  @Test("A client with an empty usage list counts as zero; one with none is skipped")
  func emptyAndMissingUsage() throws {
    let clients: [[String: Any]] = [
      Self.client("pid 783, storagekitd", times: []),
      ["IOUserClientCreator": "pid 800, legacy"],
      ["AppUsage": [["accumulatedGPUTime": 9]]],
      Self.client("no pid here", times: [9]),
    ]
    let reading = try #require(
      GPUStatsParser.reading(accelerator: Self.accelerator(), clients: clients))

    #expect(reading.gpuTimeNanosecondsByPID == [783: 0])
    #expect(reading.clientNamesByPID == [783: "storagekitd"])
  }

  @Test("A driver whose clients carry no usage list is marked as not reporting per-app time")
  func reportsClientUsage() throws {
    let silent = try #require(
      GPUStatsParser.reading(
        accelerator: Self.accelerator(),
        clients: [["IOUserClientCreator": "pid 800, legacy"]]))
    #expect(!silent.reportsClientUsage)

    let noClients = try #require(
      GPUStatsParser.reading(accelerator: Self.accelerator(), clients: []))
    #expect(!noClients.reportsClientUsage)

    // An empty usage list still shows the driver publishes the property.
    let idle = try #require(
      GPUStatsParser.reading(
        accelerator: Self.accelerator(),
        clients: [Self.client("pid 783, storagekitd", times: [])]))
    #expect(idle.reportsClientUsage)
  }

  @Test("With two GPUs the busier one supplies the headline and the clients merge")
  func busiestAccelerator() throws {
    let integrated = Self.accelerator(
      statistics: ["Device Utilization %": 2, "Alloc system memory": 100],
      model: "Integrated")
    let discrete = Self.accelerator(
      statistics: ["Device Utilization %": 64, "Alloc system memory": 900],
      model: "Discrete")

    let reading = try #require(
      GPUStatsParser.reading(accelerators: [
        (properties: integrated, clients: [Self.client("pid 10, alpha", times: [5])]),
        (
          properties: discrete,
          clients: [
            Self.client("pid 10, alpha", times: [7]), Self.client("pid 11, beta", times: [1]),
          ]
        ),
      ]))

    #expect(reading.deviceUtilizationPercent == 64)
    #expect(reading.model == "Discrete")
    #expect(reading.allocatedMemoryBytes == 900)
    #expect(reading.gpuTimeNanosecondsByPID == [10: 12, 11: 1])
    #expect(reading.clientNamesByPID == [10: "alpha", 11: "beta"])
    #expect(reading.reportsClientUsage)
  }

  @Test("An accelerator with no utilization is skipped; none reporting means no reading")
  func skipsSilentAccelerators() throws {
    let reporting = Self.accelerator(statistics: ["Device Utilization %": 9])
    let reading = try #require(
      GPUStatsParser.reading(accelerators: [
        (properties: [:], clients: [Self.client("pid 10, alpha", times: [5])]),
        (properties: reporting, clients: []),
      ]))
    #expect(reading.deviceUtilizationPercent == 9)
    #expect(reading.gpuTimeNanosecondsByPID == [10: 5])

    #expect(GPUStatsParser.reading(accelerators: [(properties: [:], clients: [])]) == nil)
    #expect(GPUStatsParser.reading(accelerators: []) == nil)
  }

  @Test("Creator strings parse to a pid and a name")
  func parseCreator() throws {
    let windowServer = try #require(GPUStatsParser.parseCreator("pid 653, WindowServer"))
    #expect(windowServer.pid == 653)
    #expect(windowServer.name == "WindowServer")

    let comma = try #require(GPUStatsParser.parseCreator("pid 5, Render, Inc"))
    #expect(comma.name == "Render, Inc")
  }

  @Test(
    "Malformed creator strings are rejected, not trapped",
    arguments: ["pid x, y", "653", "pid 99999999999, z", "pid 0, kernel", "pid -4, odd", ""])
  func rejectsMalformedCreator(creator: String) {
    #expect(GPUStatsParser.parseCreator(creator) == nil)
  }
}

@Suite("GPU delta")
struct GPUDeltaTests {
  @Test("Percent is the counter delta over wall time")
  func measuredDelta() throws {
    // WindowServer between the two probe runs: 187,564,500 ns of GPU
    // time across 13,649,697,292 ns of wall time.
    let percents = GPUDelta.percents(
      previous: [653: 6_879_279_887_083],
      current: [653: 6_879_467_451_583],
      wallTimeNanoseconds: 13_649_697_292,
      identityChanged: { _ in false })

    let percent = try #require(percents[653])
    #expect(abs(percent - 1.374) < 0.001)
  }

  @Test("A pid with no previous counter has no percent yet")
  func primingTick() {
    let percents = GPUDelta.percents(
      previous: [:], current: [653: 10], wallTimeNanoseconds: 1_000_000_000,
      identityChanged: { _ in false })

    #expect(percents.isEmpty)
  }

  @Test("A counter that moved backward yields no percent")
  func backwardCounter() {
    let percents = GPUDelta.percents(
      previous: [653: 500, 700: 100], current: [653: 400, 700: 100],
      wallTimeNanoseconds: 1_000_000_000,
      identityChanged: { _ in false })

    #expect(percents == [700: 0])
  }

  @Test("Zero wall time yields nothing rather than a division by zero")
  func zeroWallTime() {
    let percents = GPUDelta.percents(
      previous: [653: 1], current: [653: 2], wallTimeNanoseconds: 0,
      identityChanged: { _ in false })

    #expect(percents.isEmpty)
  }

  @Test("A reused pid is not compared against the old process's counter")
  func identityChange() {
    let percents = GPUDelta.percents(
      previous: [653: 1, 700: 1], current: [653: 500_000_001, 700: 500_000_001],
      wallTimeNanoseconds: 1_000_000_000,
      identityChanged: { $0 == 653 })

    #expect(percents == [700: 50])
  }
}
