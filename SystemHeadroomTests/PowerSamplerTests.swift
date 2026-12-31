import Foundation
import IOKit.ps
import Testing

@testable import SystemHeadroom

@Suite("Power sampling and presentation")
struct PowerSamplerTests {
  @Test("Desktop Macs reporting BatteryInstalled = 0 produce nil so the Power tab stays hidden")
  func desktopMacReturnsNil() {
    // Matches the Mac16,11 (Mac mini M4 Pro) dump measured in Phase 0.
    let desktopRegistry: [String: Any] = [
      "BatteryInstalled": false,
      "ExternalConnected": true,
      "IsCharging": false,
      "CurrentCapacity": 0,
      "MaxCapacity": 0,
      "CycleCount": 0,
      "Voltage": 0,
      "Amperage": 0,
    ]
    #expect(
      PowerParser.parse(
        registryProperties: desktopRegistry, iopsDescription: nil, isLowPowerMode: false) == nil)
    #expect(PopoverTab.visibleTabs(hasBattery: false) == [.cpu, .memory, .gpu, .drives, .network])
    #expect(
      PopoverTab.visibleTabs(hasBattery: true)
        == [.cpu, .memory, .gpu, .drives, .network, .power])
  }

  @Test("Portable Mac on battery parses charge, discharge wattage, remaining time, health, and cycles")
  func laptopOnBattery() throws {
    let registry: [String: Any] = [
      "BatteryInstalled": true,
      "ExternalConnected": false,
      "IsCharging": false,
      "FullyCharged": false,
      "CurrentCapacity": 74,
      "MaxCapacity": 100,
      "AppleRawMaxCapacity": 5800,
      "DesignCapacity": 6000,
      "CycleCount": 84,
      "Voltage": 12_100,
      "InstantAmperage": -1_180,
      "AvgTimeToEmpty": 255,
    ]
    let iops: [String: Any] = [
      kIOPSTypeKey: kIOPSInternalBatteryType,
      kIOPSPowerSourceStateKey: kIOPSBatteryPowerValue,
      kIOPSCurrentCapacityKey: 74,
      kIOPSMaxCapacityKey: 100,
      kIOPSIsChargingKey: false,
      kIOPSIsChargedKey: false,
      kIOPSTimeToEmptyKey: 255,
    ]

    let snapshot = try #require(
      PowerParser.parse(
        registryProperties: registry, iopsDescription: iops, isLowPowerMode: true))
    #expect(snapshot.chargePercent == 74)
    #expect(snapshot.state == .battery)
    #expect(snapshot.timeRemainingMinutes == 255)
    #expect(snapshot.healthPercent == 97)
    #expect(snapshot.cycleCount == 84)
    #expect(snapshot.adapterWatts == nil)
    #expect(snapshot.isLowPowerMode)
    let watts = try #require(snapshot.powerWatts)
    #expect(abs(watts - 14.278) < 0.01)

    let rows = PowerPresentation.rows(snapshot)
    #expect(rows.map(\.id) == ["power-battery", "power-watts", "power-health"])
    #expect(rows[0].value == "74%")
    #expect(rows[0].subtitle.contains("4h 15m remaining"))
    #expect(rows[0].subtitle.contains("Low Power Mode"))
    #expect(rows[1].title == "Power Draw")
    #expect(rows[1].value == "14.3 W")
    #expect(rows[2].value == "97%")
    #expect(rows[2].subtitle == "84 cycles")
  }

  @Test("Charging Mac reports charge rate, adapter rating, and time to full")
  func laptopCharging() throws {
    let registry: [String: Any] = [
      "BatteryInstalled": true,
      "ExternalConnected": true,
      "IsCharging": true,
      "FullyCharged": false,
      "CurrentCapacity": 45,
      "MaxCapacity": 100,
      "Voltage": 12_500,
      "InstantAmperage": 3_200,
      "AvgTimeToFull": 48,
      "AdapterDetails": ["Watts": 96],
    ]
    let snapshot = try #require(
      PowerParser.parse(
        registryProperties: registry, iopsDescription: nil, isLowPowerMode: false))
    #expect(snapshot.state == .charging)
    #expect(snapshot.timeRemainingMinutes == 48)
    #expect(snapshot.adapterWatts == 96)
    #expect(PowerPresentation.usageDetail(snapshot) == "Charging · 40.0 W · 48m to full")
    let rows = PowerPresentation.rows(snapshot)
    #expect(rows[1].title == "Charge Rate")
    #expect(rows[1].subtitle == "Charging · 96 W adapter")
  }

  @Test("Low battery on battery power accents the battery row")
  func lowBatteryAccented() {
    let low = PowerSnapshot(
      chargePercent: 15, state: .battery, powerWatts: 10, timeRemainingMinutes: 35,
      healthPercent: 92, cycleCount: 120, adapterWatts: nil, isLowPowerMode: false)
    let rows = PowerPresentation.rows(low)
    #expect(rows.first?.isAccented == true)
    #expect(rows.first?.symbol == "battery.0")
  }

  @Test("Live PowerSampler call completes cleanly under App Sandbox")
  func liveReadDoesNotCrashInSandbox() {
    let snapshot = PowerSampler.sample()
    if let snapshot {
      #expect((0...100).contains(snapshot.chargePercent))
    }
  }
}
