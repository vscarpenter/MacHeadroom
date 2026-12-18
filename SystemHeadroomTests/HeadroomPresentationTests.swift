import Foundation
import Testing

@testable import SystemHeadroom

@Suite("Headroom presentation")
struct HeadroomPresentationTests {
  @Test("CPU headroom is the clamped remainder of capacity")
  func cpuHeadroom() {
    #expect(ValueFormatting.headroomPercent(used: 13, capacity: 100) == 87)
    #expect(ValueFormatting.headroomPercent(used: 125, capacity: 100) == 0)
    #expect(ValueFormatting.headroomPercent(used: nil, capacity: 100) == nil)
  }

  @Test("Memory headroom handles total memory boundaries")
  func memoryHeadroom() {
    #expect(ValueFormatting.headroomPercent(used: 25.94, capacity: 48) == 46)
    #expect(ValueFormatting.headroomPercent(used: 0, capacity: 0) == nil)
    #expect(ValueFormatting.headroomPercent(used: 60, capacity: 48) == 0)
  }

  @Test("RSS rows are visibly qualified while physical footprint matches Activity Monitor")
  func memoryMetricLabels() {
    let bytes: UInt64 = 2_100_000_000
    #expect(
      ValueFormatting.memory(bytes, metric: .residentSize)
        == "\(ValueFormatting.bytes(bytes)) RSS")
    #expect(
      ValueFormatting.memory(bytes, metric: .physicalFootprint)
        == ValueFormatting.bytes(bytes))
  }

  @Test("CPU percents under 10 keep one decimal so light usage stays visible")
  func smallPercentsShowTenths() {
    #expect(ValueFormatting.percent(0.44) == "0.4%")
    #expect(ValueFormatting.percent(7.06) == "7.1%")
    #expect(ValueFormatting.percent(0) == "0.0%")
    // 9.96 rounds to 10.0 at one decimal, so it belongs to the integer branch.
    #expect(ValueFormatting.percent(9.96) == "10%")
  }

  @Test("CPU percents of 10 and above stay whole numbers")
  func largePercentsStayIntegers() {
    #expect(ValueFormatting.percent(12.4) == "12%")
    #expect(ValueFormatting.percent(99.5) == "100%")
    #expect(ValueFormatting.percent(nil) == "—")
  }

  @Test("Non-finite percents render as dashes and negative zero normalizes to 0.0%")
  func nonFiniteAndNegativeZeroPercents() {
    #expect(ValueFormatting.percent(Double.nan) == "—")
    #expect(ValueFormatting.percent(Double.infinity) == "—")
    #expect(ValueFormatting.percent(-Double.infinity) == "—")
    #expect(ValueFormatting.percent(1e30) == "—")
    #expect(ValueFormatting.percent(Double.greatestFiniteMagnitude) == "—")
    #expect(ValueFormatting.percent(-0.0) == "0.0%")
    #expect(ValueFormatting.percent(-0.01) == "0.0%")
    #expect(ValueFormatting.percent(-1e30) == "0.0%")
    #expect(ValueFormatting.percent(-Double.greatestFiniteMagnitude) == "0.0%")
  }

  @Test("updatedAgo handles nil, zero, elapsed, future, and extreme dates without trapping")
  func updatedAgoFormatting() {
    let now = Date(timeIntervalSinceReferenceDate: 1_000)
    #expect(ValueFormatting.updatedAgo(since: nil, now: now) == "Updating…")
    #expect(ValueFormatting.updatedAgo(since: now, now: now) == "Updated just now")
    #expect(ValueFormatting.updatedAgo(since: now.addingTimeInterval(5), now: now) == "Updated just now")
    #expect(ValueFormatting.updatedAgo(since: now.addingTimeInterval(-12), now: now) == "Updated 12s ago")
    #expect(ValueFormatting.updatedAgo(since: now.addingTimeInterval(-60), now: now) == "Updated 1m ago")
    #expect(ValueFormatting.updatedAgo(since: now.addingTimeInterval(-125), now: now) == "Updated 2m ago")
    #expect(ValueFormatting.updatedAgo(since: now.addingTimeInterval(-3_600), now: now) == "Updated 1h ago")
    #expect(ValueFormatting.updatedAgo(since: .distantPast, now: .distantFuture).hasPrefix("Updated "))
  }

  @Test("spokenValue avoids duplicate percent and RSS units and handles nil CPU")
  func spokenValueFormatting() {
    let measured = AppGroup(
      groupKey: "com.example.App", name: "App", bundleIdentifier: "com.example.App",
      representativePID: 1, cpuPercent: 18, memoryBytes: 2_000_000_000, children: [])
    let fractional = AppGroup(
      groupKey: "com.example.App", name: "App", bundleIdentifier: "com.example.App",
      representativePID: 1, cpuPercent: 4.2, memoryBytes: 0, children: [])
    let unmeasured = AppGroup(
      groupKey: "com.example.App", name: "App", bundleIdentifier: "com.example.App",
      representativePID: 1, cpuPercent: nil, memoryBytes: 0, children: [])

    #expect(
      ValueFormatting.spokenValue(.cpu, for: measured, memoryMetric: .residentSize)
        == "18 percent CPU")
    #expect(
      ValueFormatting.spokenValue(.cpu, for: fractional, memoryMetric: .residentSize)
        == "4.2 percent CPU")
    #expect(
      ValueFormatting.spokenValue(.cpu, for: unmeasured, memoryMetric: .residentSize)
        == "CPU usage unavailable")
    let rss = ValueFormatting.spokenValue(.memory, for: measured, memoryMetric: .residentSize)
    #expect(rss == "\(ValueFormatting.bytes(2_000_000_000)) resident memory")
    #expect(!rss.contains("RSS"))
  }
}
