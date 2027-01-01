import AppKit
import Foundation
import ServiceManagement
import SwiftUI
import Testing

@testable import SystemHeadroom

@Suite("v2.1 menu bar tooltip, filter, export, and pin controls")
struct V21ConvenienceTests {
  // MARK: - Menu Bar Hover Tooltip

  @Test("Tooltip shows fallback prompt before the first sample arrives")
  func tooltipBeforeFirstSample() {
    let summary = SystemSummary(cpuPercent: nil, memoryUsedBytes: 0, memoryTotalBytes: 0)
    let tip = MenuBarPresentation.tooltip(
      summary: summary,
      network: nil,
      power: nil,
      temperature: nil
    )
    #expect(tip == "\(AppIdentity.displayName)\nClick to inspect system headroom")
  }

  @Test("Tooltip formats concise multi-line summary with live telemetry")
  func tooltipWithFullTelemetry() {
    let summary = SystemSummary(
      cpuPercent: 24.6,
      memoryUsedBytes: 12_000_000_000,
      memoryTotalBytes: 36_000_000_000,
      memoryPressure: .normal,
      thermalState: .nominal)
    let network = NetworkThroughput(
      downloadBytesPerSecond: 2_500_000,
      uploadBytesPerSecond: 500_000,
      activeInterfaces: ["en0"])
    let power = PowerSnapshot(
      chargePercent: 84,
      state: .charging,
      powerWatts: 18.4,
      timeRemainingMinutes: 42,
      healthPercent: 98,
      cycleCount: 35,
      adapterWatts: 70,
      isLowPowerMode: false)
    let temp = TemperatureReading(cpuCelsius: 58.2, gpuCelsius: 51.0)

    let tip = MenuBarPresentation.tooltip(
      summary: summary,
      network: network,
      power: power,
      temperature: temp,
      locale: Locale(identifier: "en_US")
    )
    let lines = tip.split(separator: "\n")
    #expect(lines.count == 3)
    #expect(lines[0] == Substring(AppIdentity.displayName))
    #expect(lines[1].contains("CPU 25%"))
    #expect(lines[1].contains("Mem 67% free (Normal)"))
    #expect(lines[2].contains("Net ↓"))
    #expect(lines[2].contains("Bat 84% ⚡"))
    #expect(lines[2].contains("CPU "))
  }

  @Test("Tooltip surfaces serious thermal state in its title line")
  func tooltipHighlightsElevatedThermals() {
    let summary = SystemSummary(
      cpuPercent: 88,
      memoryUsedBytes: 30_000_000_000,
      memoryTotalBytes: 36_000_000_000,
      memoryPressure: .warning,
      thermalState: .serious)
    let tip = MenuBarPresentation.tooltip(
      summary: summary,
      network: nil,
      power: nil,
      temperature: nil
    )
    #expect(tip.contains("Serious Thermal"))
    #expect(tip.contains("CPU 88%"))
    #expect(tip.contains("Warning"))
  }

  // MARK: - Quick Filter

  @Test("PopoverFilter matches app names, glossary friendly names, bundle IDs, children, and PIDs")
  func filterAppGroups() {
    let xcode = AppGroup(
      groupKey: "bundle:com.apple.dt.Xcode",
      name: "Xcode",
      bundleIdentifier: "com.apple.dt.Xcode",
      representativePID: 412,
      cpuPercent: 48.0,
      memoryBytes: 4_000_000_000,
      children: [
        ProcessMeasurement(
          snapshot: ProcessSnapshot(
            pid: 412, parentPID: 1, userID: 501, name: "Xcode",
            startIdentity: "412:1", cpuTimeTicks: 0, memoryBytes: 3_000_000_000),
          cpuPercent: 40.0),
        ProcessMeasurement(
          snapshot: ProcessSnapshot(
            pid: 987, parentPID: 412, userID: 501, name: "swift-frontend",
            startIdentity: "987:1", cpuTimeTicks: 0, memoryBytes: 1_000_000_000),
          cpuPercent: 8.0),
      ])
    let spotlight = AppGroup(
      groupKey: "pid:222",
      name: "mds_stores",
      bundleIdentifier: nil,
      representativePID: 222,
      cpuPercent: 12.0,
      memoryBytes: 500_000_000,
      children: [
        ProcessMeasurement(
          snapshot: ProcessSnapshot(
            pid: 222, parentPID: 1, userID: 501, name: "mds_stores",
            startIdentity: "222:1", cpuTimeTicks: 0, memoryBytes: 500_000_000),
          cpuPercent: 12.0)
      ])
    let groups = [xcode, spotlight]

    #expect(PopoverFilter.filterGroups(groups, query: "   ").count == 2)
    #expect(PopoverFilter.filterGroups(groups, query: "xcode").map(\.name) == ["Xcode"])
    #expect(PopoverFilter.filterGroups(groups, query: "swift-front").map(\.name) == ["Xcode"])
    #expect(PopoverFilter.filterGroups(groups, query: "987").map(\.name) == ["Xcode"])
    #expect(PopoverFilter.filterGroups(groups, query: "com.apple.dt").map(\.name) == ["Xcode"])
    #expect(PopoverFilter.filterGroups(groups, query: "Spotlight").map(\.name) == ["mds_stores"])
    #expect(PopoverFilter.filterGroups(groups, query: "nonexistent").isEmpty)
  }

  @Test("PopoverFilter matches listening ports by number, colon prefix, transport, and process")
  func filterPortGroups() {
    let node = PortGroup(
      groupKey: "pid:501",
      name: "node",
      bundleIdentifier: nil,
      representativePID: 501,
      ports: [ListeningPort(number: 3000, transport: .tcp)],
      appGroup: nil)
    let dns = PortGroup(
      groupKey: "pid:88",
      name: "mDNSResponder",
      bundleIdentifier: nil,
      representativePID: 88,
      ports: [ListeningPort(number: 5353, transport: .udp)],
      appGroup: nil)
    let groups = [node, dns]

    #expect(PopoverFilter.filterPortGroups(groups, query: "3000").map(\.name) == ["node"])
    #expect(PopoverFilter.filterPortGroups(groups, query: ":3000").map(\.name) == ["node"])
    #expect(PopoverFilter.filterPortGroups(groups, query: "udp").map(\.name) == ["mDNSResponder"])
    #expect(PopoverFilter.filterPortGroups(groups, query: "501").map(\.name) == ["node"])
  }

  // MARK: - Snapshot Formatter & CSV Export

  @Test("SnapshotFormatter creates a complete Markdown summary and diagnostics block")
  @MainActor
  func snapshotAndDiagnosticsFormatting() {
    let store = PreviewFixtures.makeStore(includesDriveHealth: true)
    let snapshot = SnapshotFormatter.markdownSummary(
      summary: store.systemSummary,
      topCPU: store.topCPUGroups,
      topMemory: store.topMemoryGroups,
      volumes: store.volumes,
      network: store.networkThroughput,
      power: store.power,
      temperature: store.temperature,
      memoryMetric: store.processMemoryMetric,
      locale: Locale(identifier: "en_US")
    )

    #expect(snapshot.contains("## \(AppIdentity.displayName) Snapshot"))
    #expect(snapshot.contains("- **CPU:**"))
    #expect(snapshot.contains("- **Memory:**"))
    #expect(snapshot.contains("- **Drive"))
    #expect(snapshot.contains("- **Network:**"))
    #expect(snapshot.contains("- **Power:**"))
    #expect(snapshot.contains("### Top CPU"))
    #expect(snapshot.contains("### Top Memory"))

    let diagnostics = SnapshotFormatter.diagnosticsSummary(
      buildFlavor: "Direct",
      osVersion: "Version 27.3",
      physicalMemoryBytes: 36 * 1_073_741_824,
      coreCount: 14
    )
    #expect(diagnostics.contains("Edition: Direct"))
    #expect(diagnostics.contains("macOS: Version 27.3"))
    #expect(diagnostics.contains("14 cores"))
  }

  @Test("HistoryCSVExporter produces RFC-4180 CSV with proper escaping and filename")
  func csvExportAndEscaping() {
    let emptyCSV = HistoryCSVExporter.csv(from: [])
    #expect(emptyCSV == HistoryCSVExporter.header + "\n")

    let row = HistoryRollupRow(
      timestamp: 1_700_000_000,
      sampleCount: 6,
      cpuAvgTenths: 324,
      cpuPeakTenths: 918,
      memoryUsedMB: 18_432,
      memoryTotalMB: 36_864,
      memoryPressureMax: 2,
      gpuAvgTenths: 145,
      netInKBps: 1200,
      netOutKBps: 340,
      batteryPercent: 76,
      powerTenthsW: 152,
      thermalStateMax: ThermalStateLevel.fair.rawValue,
      cpuTempTenthsC: 645,
      gpuTempTenthsC: 590,
      spikeLabel: "Xcode, \"Build\" (91.8%)"
    )

    let csv = HistoryCSVExporter.csv(from: [row])
    let lines = csv.split(separator: "\n", omittingEmptySubsequences: true)
    #expect(lines.count == 2)
    #expect(lines[0] == Substring(HistoryCSVExporter.header))
    #expect(lines[1].contains("1700000000,6,32.4,91.8,18432,36864,Warning,14.5,1200,340,76,15.2,Fair,64.5,59.0"))
    #expect(lines[1].contains("\"Xcode, \"\"Build\"\" (91.8%)\""))

    let filename = HistoryCSVExporter.suggestedFilename(
      range: .twentyFourHours, now: Date(timeIntervalSince1970: 1_700_000_000))
    #expect(filename.hasPrefix("SystemHeadroom-History-24h-"))
    #expect(filename.hasSuffix(".csv"))
  }

  // MARK: - Global Hotkey Presets

  @Test("GlobalHotkeyPreset maps every enabled shortcut to a key code and modifiers")
  func globalHotkeyPresets() {
    #expect(GlobalHotkeyPreset.off.keyCode == nil)
    #expect(GlobalHotkeyPreset.off.carbonModifiers == 0)

    for preset in GlobalHotkeyPreset.allCases where preset != .off {
      #expect(preset.keyCode != nil)
      #expect(preset.carbonModifiers != 0)
      #expect(!preset.title.isEmpty)
    }
  }

  // MARK: - Store v2.1 Preferences, Pin Mode & Layout Invariants

  @Test("Tooltip and global hotkey preferences default cleanly and persist")
  @MainActor
  func tooltipAndHotkeyPreferencesPersist() throws {
    let suiteName = "com.vinnycarpenter.SystemHeadroomTests.v21prefs.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defaults.removePersistentDomain(forName: suiteName)
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let first = MonitorStore(
      defaults: defaults,
      capability: .sandboxed,
      alertDelivery: NoOpAlertDelivery()
    )
    #expect(first.showsMenuBarTooltip == true)
    #expect(first.globalHotkeyPreset == .controlOptionH)

    first.showsMenuBarTooltip = false
    first.globalHotkeyPreset = .optionCommandH

    let second = MonitorStore(
      defaults: defaults,
      capability: .sandboxed,
      alertDelivery: NoOpAlertDelivery()
    )
    #expect(second.showsMenuBarTooltip == false)
    #expect(second.globalHotkeyPreset == .optionCommandH)

    second.globalHotkeyPreset = .off
    let third = MonitorStore(
      defaults: defaults,
      capability: .sandboxed,
      alertDelivery: NoOpAlertDelivery()
    )
    #expect(third.globalHotkeyPreset == .off)
  }

  @Test("Pinning keeps sampling alive and unpinning resets Compact HUD")
  @MainActor
  func pinModeLifecycleAndCompactHUD() throws {
    let suiteName = "com.vinnycarpenter.SystemHeadroomTests.v21pin.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defaults.removePersistentDomain(forName: suiteName)
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let store = MonitorStore(
      defaults: defaults,
      capability: .sandboxed,
      alertDelivery: NoOpAlertDelivery()
    )
    #expect(!store.isSampling)
    #expect(!store.isPinned)
    #expect(!store.isCompactHUD)

    store.isCompactHUD = true
    #expect(store.isPinned)
    #expect(store.isSampling)
    #expect(store.samplingScope == .full)

    store.popoverDidDisappear()
    #expect(store.isSampling)

    store.isPinned = false
    #expect(!store.isCompactHUD)
    #expect(!store.isSampling)
  }

  @Test("openSettings routes directly to requested tab and invokes coordinator hook")
  @MainActor
  func openSettingsTabRouting() {
    let store = PreviewFixtures.makeStore()
    var routedTab: SettingsTab?
    store.onOpenSettings = { tab in
      routedTab = tab
    }

    store.openSettings(tab: .about)
    #expect(store.requestedSettingsTab == .about)
    #expect(routedTab == .about)
  }

  @Test("Inline filter bar preserves fixed popover height in both skins", arguments: [true, false])
  @MainActor
  func filterBarPreservesPopoverHeight(usesPorcelain: Bool) {
    let store = PreviewFixtures.makeStore(usesPorcelainAppearance: usesPorcelain)
    let closedSize = NSHostingView(rootView: PopoverView(store: store)).intrinsicContentSize

    store.isFilterPresented = true
    store.filterQuery = "Xcode"
    let openSize = NSHostingView(rootView: PopoverView(store: store)).intrinsicContentSize

    #expect(closedSize == openSize)
  }

  @Test("CompactHUDView renders at fixed 400x46 strip geometry")
  @MainActor
  func compactHUDGeometry() {
    let store = PreviewFixtures.makeStore()
    store.isPinned = true
    store.isCompactHUD = true

    let size = NSHostingView(rootView: PopoverView(store: store)).intrinsicContentSize
    #expect(size == CGSize(width: 400, height: 46))
  }

  @Test("SettingsWindowPresenter adds moveToActiveSpace behavior when presenting a window")
  @MainActor
  func presenterAddsMoveToActiveSpace() {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
      styleMask: [.titled, .closable],
      backing: .buffered,
      defer: true)
    defer { window.orderOut(nil) }

    #expect(!window.collectionBehavior.contains(.moveToActiveSpace))
    SettingsWindowPresenter.present(window: window)
    #expect(window.collectionBehavior.contains(.moveToActiveSpace))
  }

  // MARK: - Launch at Login Opt-In Banner & Direct Auto-Enable

  @Test("App Store startup keeps Launch at Login opt-in and shows one-time dismissible prompt")
  @MainActor
  func appStoreStartupShowsOptInPrompt() throws {
    let suiteName = "com.vinnycarpenter.SystemHeadroomTests.login.mas.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defaults.removePersistentDomain(forName: suiteName)
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let store = MonitorStore(defaults: defaults, alertDelivery: NoOpAlertDelivery())
    var registerCalls = 0

    store.configureLaunchAtLoginOnStartup(
      autoEnableOnFirstLaunch: false,
      statusProvider: { .notRegistered },
      registerHandler: { registerCalls += 1 }
    )

    #expect(registerCalls == 0)
    #expect(!store.launchAtLogin)
    #expect(store.shouldShowLaunchAtLoginPrompt)

    store.dismissLaunchAtLoginPrompt()
    #expect(!store.shouldShowLaunchAtLoginPrompt)

    // Dismissal persists across launches.
    let relaunched = MonitorStore(defaults: defaults, alertDelivery: NoOpAlertDelivery())
    relaunched.configureLaunchAtLoginOnStartup(
      autoEnableOnFirstLaunch: false,
      statusProvider: { .notRegistered },
      registerHandler: { registerCalls += 1 }
    )
    #expect(!relaunched.shouldShowLaunchAtLoginPrompt)
    #expect(registerCalls == 0)
  }

  @Test("Direct startup auto-enables Launch at Login once on first launch and respects later opt-out")
  @MainActor
  func directStartupAutoEnablesOnce() throws {
    let suiteName = "com.vinnycarpenter.SystemHeadroomTests.login.direct.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defaults.removePersistentDomain(forName: suiteName)
    defer { defaults.removePersistentDomain(forName: suiteName) }

    var simulatedStatus: SMAppService.Status = .notRegistered
    var registerCalls = 0

    let firstLaunch = MonitorStore(defaults: defaults, alertDelivery: NoOpAlertDelivery())
    firstLaunch.configureLaunchAtLoginOnStartup(
      autoEnableOnFirstLaunch: true,
      statusProvider: { simulatedStatus },
      registerHandler: {
        registerCalls += 1
        simulatedStatus = .enabled
      }
    )

    #expect(registerCalls == 1)
    #expect(firstLaunch.launchAtLogin)
    #expect(!firstLaunch.shouldShowLaunchAtLoginPrompt)

    // Simulate the user later turning Launch at Login off manually in Settings.
    simulatedStatus = .notRegistered
    let secondLaunch = MonitorStore(defaults: defaults, alertDelivery: NoOpAlertDelivery())
    secondLaunch.configureLaunchAtLoginOnStartup(
      autoEnableOnFirstLaunch: true,
      statusProvider: { simulatedStatus },
      registerHandler: {
        registerCalls += 1
        simulatedStatus = .enabled
      }
    )

    // Must not re-enable behind the user's back on subsequent launches.
    #expect(registerCalls == 1)
    #expect(!secondLaunch.launchAtLogin)
    #expect(!secondLaunch.shouldShowLaunchAtLoginPrompt)
  }

  @Test("Existing enabled login item suppresses opt-in prompt without re-registering")
  @MainActor
  func existingLoginItemSuppressesPrompt() throws {
    let suiteName = "com.vinnycarpenter.SystemHeadroomTests.login.existing.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defaults.removePersistentDomain(forName: suiteName)
    defer { defaults.removePersistentDomain(forName: suiteName) }

    var registerCalls = 0
    let store = MonitorStore(defaults: defaults, alertDelivery: NoOpAlertDelivery())
    store.configureLaunchAtLoginOnStartup(
      autoEnableOnFirstLaunch: true,
      statusProvider: { .enabled },
      registerHandler: { registerCalls += 1 }
    )

    #expect(registerCalls == 0)
    #expect(store.launchAtLogin)
    #expect(!store.shouldShowLaunchAtLoginPrompt)
  }

  @Test("Launch at Login banner preserves fixed popover height in both skins", arguments: [true, false])
  @MainActor
  func launchAtLoginBannerPreservesHeight(usesPorcelain: Bool) {
    let base = PreviewFixtures.makeStore(usesPorcelainAppearance: usesPorcelain)
    let withoutBanner = NSHostingView(rootView: PopoverView(store: base)).intrinsicContentSize

    let prompted = MonitorStore.preview(
      cpuGroups: base.topCPUGroups,
      memoryGroups: base.topMemoryGroups,
      summary: base.systemSummary,
      usesPorcelainAppearance: usesPorcelain,
      showsLaunchAtLoginPrompt: true)
    let withBanner = NSHostingView(rootView: PopoverView(store: prompted)).intrinsicContentSize

    #expect(prompted.shouldShowLaunchAtLoginPrompt)
    #expect(withoutBanner == withBanner)
  }
}
