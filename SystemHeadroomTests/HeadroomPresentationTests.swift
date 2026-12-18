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
    #expect(ValueFormatting.updatedAgo(since: .distantPast, now: .distantFuture).hasPrefix("Updated "))
  }
}
