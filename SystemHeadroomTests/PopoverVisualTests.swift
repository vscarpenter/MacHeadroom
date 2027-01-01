import AppKit
import SwiftUI
import Testing

@testable import SystemHeadroom

@Suite("Popover visual rendering")
struct PopoverVisualTests {
  @Test("Default Porcelain Native appearance renders CPU and memory fixtures")
  @MainActor
  func porcelainNativeRendersFixtures() throws {
    let fixtures: [(name: String, tab: PopoverTab, scheme: ColorScheme)] = [
      ("cpu-light", .cpu, .light),
      ("memory-light", .memory, .light),
      ("cpu-dark", .cpu, .dark),
      ("memory-dark", .memory, .dark),
      ("network-light", .network, .light),
      ("network-dark", .network, .dark),
      ("power-light", .power, .light),
      ("power-dark", .power, .dark),
      ("gpu-light", .gpu, .light),
      ("gpu-dark", .gpu, .dark),
      ("drives-light", .drives, .light),
      ("drives-dark", .drives, .dark),
    ]

    for fixture in fixtures {
      let store = PreviewFixtures.makeStore()
      let hosting = NSHostingView(
        rootView: PopoverView(store: store, initialTab: fixture.tab)
          .environment(\.colorScheme, fixture.scheme)
      )

      let size = hosting.intrinsicContentSize
      #expect(size.width >= 460)
      #expect(size.height > 600)

      hosting.frame = CGRect(origin: .zero, size: size)
      hosting.layoutSubtreeIfNeeded()

      let scale: CGFloat = 2
      let bitmap = try #require(
        NSBitmapImageRep(
          bitmapDataPlanes: nil,
          pixelsWide: Int(size.width * scale),
          pixelsHigh: Int(size.height * scale),
          bitsPerSample: 8,
          samplesPerPixel: 4,
          hasAlpha: true,
          isPlanar: false,
          colorSpaceName: .deviceRGB,
          bytesPerRow: 0,
          bitsPerPixel: 0
        )
      )
      bitmap.size = size
      hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
      let data = try #require(
        bitmap.representation(using: NSBitmapImageRep.FileType.png, properties: [:])
      )
      #expect(data.count > 40_000)

      let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("SystemHeadroom-Porcelain-\(fixture.name)@2x.png")
      try data.write(to: url)
      print("UI_RENDER \(fixture.name) \(url.path)")
    }
  }

  @Test("Classic compact appearance remains available")
  @MainActor
  func classicCompactAppearanceRenders() throws {
    for tab in PopoverTab.allCases {
      let store = PreviewFixtures.makeStore(
        usesPorcelainAppearance: false, includesDriveHealth: true)
      let hosting = NSHostingView(
        rootView: PopoverView(store: store, initialTab: tab)
          .environment(\.colorScheme, .light)
      )

      let size = hosting.intrinsicContentSize
      #expect(size.width >= 340)
      #expect(size.height > 350)

      hosting.frame = CGRect(origin: .zero, size: size)
      hosting.layoutSubtreeIfNeeded()

      let bitmap = try #require(
        hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)
      )
      hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
      let data = try #require(bitmap.representation(using: .png, properties: [:]))
      #expect(data.count > 10_000)

      let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("SystemHeadroom-Classic-\(tab.rawValue).png")
      try data.write(to: url)
      print("UI_RENDER classic-\(tab.rawValue) \(url.path)")
    }
  }

  /// The Direct edition's Drives pane adds the SSD health and
  /// temperature rows. The sandboxed build never has them. The two
  /// renders must differ, or the rows are not being drawn.
  @Test("Porcelain Drives pane draws the Direct edition's health rows")
  @MainActor
  func porcelainDrivesRendersHealthRows() throws {
    func render(includesDriveHealth: Bool) throws -> Data {
      let store = PreviewFixtures.makeStore(includesDriveHealth: includesDriveHealth)
      let hosting = NSHostingView(
        rootView: PopoverView(store: store, initialTab: .drives)
          .environment(\.colorScheme, .light)
      )
      hosting.frame = CGRect(origin: .zero, size: hosting.intrinsicContentSize)
      hosting.layoutSubtreeIfNeeded()
      let bitmap = try #require(
        hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)
      )
      hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
      return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    let withHealth = try render(includesDriveHealth: true)
    let withoutHealth = try render(includesDriveHealth: false)
    #expect(withHealth != withoutHealth)

    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("SystemHeadroom-Porcelain-drives-direct-light.png")
    try withHealth.write(to: url)
    print("UI_RENDER drives-direct-light \(url.path)")
  }

  @Test("Settings renders the appearance preference")
  @MainActor
  func settingsRendersAppearancePreference() throws {
    let store = PreviewFixtures.makeStore()
    let hosting = NSHostingView(
      rootView: ZStack {
        Color(nsColor: .windowBackgroundColor)
        SettingsView(store: store)
      }
      .environment(\.colorScheme, .light)
    )

    let size = hosting.fittingSize
    #expect(size.width >= 440)
    #expect(size.height > 200)

    hosting.frame = CGRect(origin: .zero, size: size)
    hosting.layoutSubtreeIfNeeded()

    let bitmap = try #require(
      hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)
    )
    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
    let data = try #require(bitmap.representation(using: .png, properties: [:]))
    #expect(data.count > 10_000)

    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("SystemHeadroom-Settings.png")
    try data.write(to: url)
    print("UI_RENDER settings \(url.path)")
  }

  @Test("About renders release identity and support links")
  @MainActor
  func aboutRendersReleaseIdentity() throws {
    let hosting = NSHostingView(
      rootView: ZStack {
        Color(nsColor: .windowBackgroundColor)
        AboutView()
      }
      .environment(\.colorScheme, .light)
    )

    let size = hosting.fittingSize
    #expect(size.width >= 440)
    #expect(size.height > 160)

    hosting.frame = CGRect(origin: .zero, size: size)
    hosting.layoutSubtreeIfNeeded()

    let bitmap = try #require(
      hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)
    )
    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
    let data = try #require(bitmap.representation(using: .png, properties: [:]))
    #expect(data.count > 10_000)

    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("SystemHeadroom-About.png")
    try data.write(to: url)
    print("UI_RENDER about \(url.path)")
  }

  @Test("Help renders the menu-bar workflow and sandbox guidance")
  @MainActor
  func helpRendersWorkflowAndSandboxGuidance() throws {
    let store = PreviewFixtures.makeStore()
    let hosting = NSHostingView(
      rootView: ZStack {
        Color(nsColor: .windowBackgroundColor)
        HelpView(store: store)
      }
      .environment(\.colorScheme, .light)
    )

    let size = hosting.fittingSize
    #expect(size.width >= 440)
    #expect(size.height >= 500)

    hosting.frame = CGRect(origin: .zero, size: size)
    hosting.layoutSubtreeIfNeeded()

    let bitmap = try #require(
      hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)
    )
    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
    let data = try #require(bitmap.representation(using: .png, properties: [:]))
    #expect(data.count > 10_000)

    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("SystemHeadroom-Help.png")
    try data.write(to: url)
    print("UI_RENDER help \(url.path)")
  }

  @Test("About hides Check for Updates outside a Direct build with an updater")
  @MainActor
  func aboutHidesUpdateButtonWhenGated() throws {
    struct FakeUpdater: UpdaterClient {
      var canCheckForUpdates: Bool { true }
      func checkForUpdates() {}
    }

    // The gate needs both conditions; each alone must render identically to
    // the plain App Store About tab.
    let baseline = NSHostingView(rootView: AboutView()).fittingSize
    let updaterOnly = NSHostingView(
      rootView: AboutView(updater: FakeUpdater(), capability: .sandboxed)
    ).fittingSize
    let capabilityOnly = NSHostingView(
      rootView: AboutView(updater: nil, capability: .available)
    ).fittingSize
    #expect(updaterOnly == baseline)
    #expect(capabilityOnly == baseline)

    let direct = NSHostingView(
      rootView: AboutView(updater: FakeUpdater(), capability: .available)
    ).fittingSize
    #expect(direct.height > baseline.height)
  }

  @Test("Compact HUD strip and inline filter bar render cleanly")
  @MainActor
  func compactHUDAndFilterBarRender() throws {
    for scheme in [ColorScheme.light, ColorScheme.dark] {
      let hudStore = PreviewFixtures.makeStore()
      hudStore.isPinned = true
      hudStore.isCompactHUD = true
      let hosting = NSHostingView(
        rootView: PopoverView(store: hudStore)
          .environment(\.colorScheme, scheme)
      )
      let size = hosting.intrinsicContentSize
      #expect(size == CGSize(width: 400, height: 46))
      hosting.frame = CGRect(origin: .zero, size: size)
      hosting.layoutSubtreeIfNeeded()
      let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
      hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
      let data = try #require(bitmap.representation(using: .png, properties: [:]))
      #expect(data.count > 2_000)
      let suffix = scheme == .dark ? "dark" : "light"
      let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("SystemHeadroom-CompactHUD-\(suffix).png")
      try data.write(to: url)
      print("UI_RENDER compact-hud-\(suffix) \(url.path)")
    }

    let filterStore = PreviewFixtures.makeStore()
    filterStore.isPinned = true
    filterStore.isFilterPresented = true
    filterStore.filterQuery = "Xcode"
    let filterHosting = NSHostingView(
      rootView: PopoverView(store: filterStore, initialTab: .cpu)
        .environment(\.colorScheme, .light)
    )
    let filterSize = filterHosting.intrinsicContentSize
    #expect(filterSize.width == 460)
    filterHosting.frame = CGRect(origin: .zero, size: filterSize)
    filterHosting.layoutSubtreeIfNeeded()
    let filterBitmap = try #require(
      filterHosting.bitmapImageRepForCachingDisplay(in: filterHosting.bounds))
    filterHosting.cacheDisplay(in: filterHosting.bounds, to: filterBitmap)
    let filterData = try #require(filterBitmap.representation(using: .png, properties: [:]))
    #expect(filterData.count > 20_000)
    let filterURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("SystemHeadroom-Porcelain-pinned-filter-light.png")
    try filterData.write(to: filterURL)
    print("UI_RENDER pinned-filter-light \(filterURL.path)")

    for usesPorcelain in [true, false] {
      let base = PreviewFixtures.makeStore(usesPorcelainAppearance: usesPorcelain)
      let promptStore = MonitorStore.preview(
        cpuGroups: base.topCPUGroups,
        memoryGroups: base.topMemoryGroups,
        summary: base.systemSummary,
        usesPorcelainAppearance: usesPorcelain,
        showsLaunchAtLoginPrompt: true)
      let hosting = NSHostingView(
        rootView: PopoverView(store: promptStore, initialTab: .cpu)
          .environment(\.colorScheme, .light)
      )
      let size = hosting.intrinsicContentSize
      hosting.frame = CGRect(origin: .zero, size: size)
      hosting.layoutSubtreeIfNeeded()
      let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
      hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
      let data = try #require(bitmap.representation(using: .png, properties: [:]))
      #expect(data.count > 10_000)
      let skin = usesPorcelain ? "Porcelain" : "Classic"
      let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("SystemHeadroom-\(skin)-login-banner.png")
      try data.write(to: url)
      print("UI_RENDER login-banner-\(skin.lowercased()) \(url.path)")
    }
  }
}
