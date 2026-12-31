import Darwin
import Foundation
import Testing

@testable import SystemHeadroom

@Suite("Network sampling and presentation")
struct NetworkSamplerTests {
  private static let upRunning = UInt32(IFF_UP | IFF_RUNNING)
  private static let upRunningLoopback = UInt32(IFF_UP | IFF_RUNNING | IFF_LOOPBACK)

  @Test("Classifier keeps only active physical en* interfaces and excludes virtual or loopback ones")
  func classifierFiltersInterfaces() {
    let interfaces = [
      NetworkInterfaceCounters(name: "en0", flags: Self.upRunning, bytesIn: 100, bytesOut: 50),
      NetworkInterfaceCounters(name: "en1", flags: Self.upRunning, bytesIn: 200, bytesOut: 100),
      NetworkInterfaceCounters(name: "en2", flags: UInt32(IFF_UP), bytesIn: 10, bytesOut: 10),
      NetworkInterfaceCounters(name: "lo0", flags: Self.upRunningLoopback, bytesIn: 999, bytesOut: 999),
      NetworkInterfaceCounters(name: "utun0", flags: Self.upRunning, bytesIn: 500, bytesOut: 500),
      NetworkInterfaceCounters(name: "awdl0", flags: Self.upRunning, bytesIn: 300, bytesOut: 300),
      NetworkInterfaceCounters(name: "llw0", flags: Self.upRunning, bytesIn: 300, bytesOut: 300),
      NetworkInterfaceCounters(name: "vmenet0", flags: Self.upRunning, bytesIn: 300, bytesOut: 300),
      NetworkInterfaceCounters(name: "bridge100", flags: Self.upRunning, bytesIn: 300, bytesOut: 300),
      NetworkInterfaceCounters(name: "en", flags: Self.upRunning, bytesIn: 10, bytesOut: 10),
      NetworkInterfaceCounters(name: "en0a", flags: Self.upRunning, bytesIn: 10, bytesOut: 10),
    ]

    let physical = NetworkInterfaceClassifier.physicalByName(from: interfaces)
    #expect(Set(physical.keys) == ["en0", "en1"])
  }

  @Test("Delta sums matched physical interfaces in 64-bit space and ignores counter resets")
  func deltaComputesSixtyFourBitThroughput() throws {
    let fiveGiB: UInt64 = 5_000_000_000
    let prev: [String: NetworkInterfaceCounters] = [
      "en0": NetworkInterfaceCounters(
        name: "en0", flags: Self.upRunning, bytesIn: fiveGiB, bytesOut: 1_000_000),
      "en1": NetworkInterfaceCounters(
        name: "en1", flags: Self.upRunning, bytesIn: 500_000, bytesOut: 500_000),
    ]
    let cur: [String: NetworkInterfaceCounters] = [
      "en0": NetworkInterfaceCounters(
        name: "en0", flags: Self.upRunning, bytesIn: fiveGiB + 4_000_000, bytesOut: 1_500_000),
      // Counter reset below previous must clamp to zero instead of underflowing.
      "en1": NetworkInterfaceCounters(
        name: "en1", flags: Self.upRunning, bytesIn: 100, bytesOut: 100),
      // Newly appeared interface has no baseline yet and must not spike.
      "en4": NetworkInterfaceCounters(
        name: "en4", flags: Self.upRunning, bytesIn: 99_000_000, bytesOut: 99_000_000),
    ]

    let throughput = try #require(
      NetworkDelta.throughput(
        previous: prev, current: cur, wallTimeNanoseconds: 2_000_000_000))
    #expect(throughput.downloadBytesPerSecond == 2_000_000)
    #expect(throughput.uploadBytesPerSecond == 250_000)
    #expect(throughput.activeInterfaces == ["en0"])
  }

  @Test("Delta returns nil on zero window or when no interfaces match")
  func deltaRejectsInvalidWindow() {
    let counters = [
      "en0": NetworkInterfaceCounters(name: "en0", flags: Self.upRunning, bytesIn: 10, bytesOut: 10)
    ]
    #expect(NetworkDelta.throughput(previous: counters, current: counters, wallTimeNanoseconds: 0) == nil)
    #expect(NetworkDelta.throughput(previous: [:], current: counters, wallTimeNanoseconds: 1_000_000_000) == nil)
  }

  @Test("Network rate and presentation format KB/s, MB/s, GB/s, and measuring states")
  func formattingAndPresentation() {
    #expect(ValueFormatting.networkRate(0) == "0 KB/s")
    #expect(ValueFormatting.networkRate(640_000) == "640 KB/s")
    #expect(ValueFormatting.networkRate(4_800_000) == "4.8 MB/s")
    #expect(ValueFormatting.networkRate(125_000_000) == "125 MB/s")
    #expect(ValueFormatting.networkRate(1_250_000_000) == "1.3 GB/s")
    #expect(ValueFormatting.networkThroughput(nil) == "↓ — · ↑ —")

    let sample = NetworkThroughput(
      downloadBytesPerSecond: 4_800_000, uploadBytesPerSecond: 640_000, activeInterfaces: ["en0"])
    let row = NetworkPresentation.throughputRow(sample)
    #expect(row.id == "network-throughput")
    #expect(row.subtitle == "en0")
    #expect(row.value == "↓ 4.8 MB/s · ↑ 640 KB/s")
    #expect(NetworkPresentation.throughputRow(nil).subtitle == "Measuring…")
  }

  @Test("Live 64-bit interface counter read succeeds inside the sandboxed test host")
  func liveReadWorksInSandbox() {
    let counters = NetworkSampler.sampleCounters()
    #expect(!counters.isEmpty)
    for (name, iface) in counters {
      #expect(NetworkInterfaceClassifier.isPhysicalEthernetName(name))
      #expect(iface.name == name)
    }
  }
}
