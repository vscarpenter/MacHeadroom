import SwiftUI

struct PopoverView: View {
  let store: MonitorStore
  @State private var selectedTab: PopoverTab
  @FocusState private var isFilterFocused: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.openSettings) private var openSettings
  @Environment(\.openWindow) private var openWindow
  @Environment(\.locale) private var locale

  init(store: MonitorStore, initialTab: PopoverTab = .cpu) {
    self.store = store
    _selectedTab = State(initialValue: initialTab)
  }

  var body: some View {
    Group {
      if store.isPinned && store.isCompactHUD {
        CompactHUDView(store: store)
      } else if store.usesPorcelainAppearance {
        PorcelainPopoverView(store: store, selectedTab: $selectedTab)
          .frame(width: 460)
      } else {
        standardPopover
          .frame(width: 340)
      }
    }
    .onAppear {
      if !store.managesLifecycleExternally {
        store.popoverDidAppear()
      }
    }
    .onDisappear {
      if !store.managesLifecycleExternally {
        store.popoverDidDisappear()
      }
    }
    .onChange(of: store.requestedTabSelection) { _, tab in
      guard let tab, store.visibleTabs.contains(tab) else { return }
      selectedTab = tab
      store.requestedTabSelection = nil
    }
  }

  private var standardPopover: some View {
    VStack(spacing: 0) {
      header
      Divider()
      list
      Divider()
      footer
    }
    .background(.regularMaterial)
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 8) {
      Picker("Metric", selection: $selectedTab) {
        ForEach(store.visibleTabs) { tab in
          Text(tab.rawValue).tag(tab)
        }
      }
      .pickerStyle(.segmented)
      .controlSize(.small)
      .labelsHidden()

      HStack {
        if store.lastUpdated == nil {
          Text(HardwarePaneState.waitingDetail)
          Spacer()
        } else {
          Text(
            CPUPresentation.classicLabel(
              cpuPercent: store.systemSummary.cpuPercent,
              temperatureCelsius: store.temperature?.cpuCelsius,
              thermalState: store.systemSummary.thermalState,
              locale: locale))
          Spacer()
          if store.systemSummary.memoryTotalBytes > 0 {
            Text(
              "\(ValueFormatting.bytes(store.systemSummary.memoryUsedBytes)) of "
                + ValueFormatting.bytes(store.systemSummary.memoryTotalBytes)
            )
          } else {
            Text("Memory unavailable")
          }
        }
      }
      .font(.caption)
      .monospacedDigit()
      .foregroundStyle(.secondary)

      MemoryPressureBadge(
        level: store.systemSummary.memoryPressure,
        swapUsedBytes: store.systemSummary.swapUsedBytes
      )
      .font(.caption)
      .monospacedDigit()
      .foregroundStyle(.secondary)
    }
    .padding(12)
  }

  private var list: some View {
    VStack(spacing: 0) {
      if store.shouldShowLaunchAtLoginPrompt {
        classicLaunchAtLoginBanner
        Divider()
      }

      if store.isFilterPresented {
        classicFilterBar
        Divider()
      }

      ScrollViewReader { proxy in
        ScrollView {
          VStack(spacing: 0) {
            Color.clear
              .frame(height: 0)
              .accessibilityHidden(true)
              .id("scroll-top")

            LazyVStack(spacing: 10) {
              switch selectedTab {
              case .cpu:
                rankingRows(.cpu)
              case .memory:
                rankingRows(.memory)
              case .gpu:
                GPUPaneView(store: store, filterQuery: store.filterQuery)
                  .animation(reduceMotion ? nil : .default, value: store.topGPUApps)
              case .drives:
                DrivesPaneView(store: store)
              case .network:
                PortsPaneView(store: store, filterQuery: store.filterQuery)
                  .animation(reduceMotion ? nil : .default, value: store.portGroups)
              case .power:
                PowerPaneView(store: store)
              }
            }
            .padding(12)
          }
        }
        .onChange(of: selectedTab) { _, _ in
          proxy.scrollTo("scroll-top", anchor: .top)
        }
      }
    }
    // A fixed height, not maxHeight: the popover window sizes itself once at
    // open, and toggling the inline filter bar must never shift popover height.
    .frame(height: 360)
    .onChange(of: store.isFilterPresented) { _, presented in
      isFilterFocused = presented
    }
  }

  private var classicLaunchAtLoginBanner: some View {
    HStack(spacing: 8) {
      Image(systemName: "menubar.rectangle")
        .font(.caption)
        .foregroundStyle(Color.accentColor)
        .accessibilityHidden(true)

      Text("Launch at login?")
        .font(.caption.weight(.medium))
        .lineLimit(1)

      Spacer(minLength: 4)

      Button("Not now") {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.15)) {
          store.dismissLaunchAtLoginPrompt()
        }
      }
      .buttonStyle(.plain)
      .font(.caption)
      .foregroundStyle(.secondary)

      Button("Enable") {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.15)) {
          store.enableLaunchAtLoginFromPrompt()
        }
      }
      .buttonStyle(.borderedProminent)
      .controlSize(.small)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 7)
  }

  private var classicFilterBar: some View {
    HStack(spacing: 6) {
      Image(systemName: "magnifyingglass")
        .font(.caption)
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)

      TextField(
        "Filter apps, PIDs, or ports…",
        text: Binding(
          get: { store.filterQuery },
          set: { store.filterQuery = $0 }
        )
      )
      .textFieldStyle(.plain)
      .font(.caption)
      .focused($isFilterFocused)
      .onAppear {
        isFilterFocused = true
      }

      if !store.filterQuery.isEmpty {
        Button {
          store.filterQuery = ""
        } label: {
          Image(systemName: "xmark.circle.fill")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Clear filter text")
      }

      Button("Done") {
        store.clearFilter()
      }
      .buttonStyle(.plain)
      .font(.caption)
      .foregroundStyle(Color.accentColor)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 6)
  }

  @ViewBuilder
  private func rankingRows(_ metric: MetricKind) -> some View {
    let rawGroups = metric == .cpu ? store.topCPUGroups : store.topMemoryGroups
    let groups = PopoverFilter.filterGroups(rawGroups, query: store.filterQuery)
    let maxValue = rawGroups.first.flatMap { metric.value(of: $0) } ?? 0
    Group {
      if rawGroups.isEmpty {
        Text("No data yet")
          .foregroundStyle(.secondary)
          .padding(.vertical, 20)
      } else if groups.isEmpty {
        VStack(spacing: 6) {
          Text("No matches for “\(PopoverFilter.normalizedQuery(store.filterQuery))”")
            .foregroundStyle(.secondary)
          Button("Clear Filter") { store.clearFilter() }
            .buttonStyle(.link)
            .font(.caption)
        }
        .padding(.vertical, 20)
      } else {
        ForEach(metric.rankingRows(for: groups)) { row in
          GroupRowView(group: row.group, metric: metric, maxValue: maxValue, store: store)
        }
      }
    }
    .animation(reduceMotion ? nil : .default, value: groups)
  }

  private var footer: some View {
    HStack(spacing: 10) {
      TimelineView(.periodic(from: .distantPast, by: 1)) { context in
        Text(ValueFormatting.updatedAgo(since: store.lastUpdated, now: context.date))
          .font(.caption)
          .monospacedDigit()
          .foregroundStyle(.secondary)
      }

      Spacer()

      Button {
        store.toggleFilter()
      } label: {
        Image(systemName: "magnifyingglass")
      }
      .buttonStyle(.plain)
      .foregroundStyle(
        (store.isFilterPresented || !store.filterQuery.isEmpty) ? Color.accentColor : .primary
      )
      .help("Filter apps and ports (⌘F)")
      .accessibilityLabel("Filter apps and ports")

      Button {
        store.togglePin()
      } label: {
        Image(systemName: store.isPinned ? "pin.fill" : "pin")
      }
      .buttonStyle(.plain)
      .foregroundStyle(store.isPinned ? Color.accentColor : .primary)
      .help(store.isPinned ? "Unpin window (⌘P)" : "Pin window on top (⌘P)")
      .accessibilityLabel(store.isPinned ? "Unpin window" : "Pin window on top")

      if store.isPinned {
        Button {
          store.isCompactHUD = true
        } label: {
          Image(systemName: "rectangle.compress.vertical")
        }
        .buttonStyle(.plain)
        .help("Collapse to Compact HUD strip")
        .accessibilityLabel("Collapse to Compact HUD strip")
      }

      Button {
        store.openHistory(fallback: { openWindow(id: HistoryWindowID.main) })
      } label: {
        Image(systemName: "chart.xyaxis.line")
      }
      .buttonStyle(.plain)
      .help("Headroom History (⌘H)")
      .accessibilityLabel("Headroom History")

      Button {
        Task { await store.refreshNow() }
      } label: {
        Image(systemName: "arrow.clockwise")
      }
      .buttonStyle(.plain)
      .disabled(store.isRefreshing)
      .opacity(store.isRefreshing ? 0.5 : 1)
      .help("Refresh (⌘R)")
      .accessibilityLabel("Refresh")

      Menu {
        Button {
          store.copySystemSnapshot(locale: locale)
        } label: {
          Label("Copy System Snapshot", systemImage: "doc.on.doc")
        }

        Button {
          SystemUtilities.openActivityMonitor()
        } label: {
          Label("Open Activity Monitor", systemImage: "waveform.path.ecg")
        }

        Divider()

        Button {
          store.openSettings(tab: .general, fallback: { openSettings() })
        } label: {
          Label("Settings…", systemImage: "gearshape")
        }

        Button {
          store.openSettings(tab: .about, fallback: { openSettings() })
        } label: {
          Label("About \(AppIdentity.displayName)", systemImage: "info.circle")
        }

        Divider()

        Button {
          NSApp.terminate(nil)
        } label: {
          Label("Quit System Headroom", systemImage: "power")
        }
      } label: {
        Image(systemName: "ellipsis.circle")
      }
      .menuStyle(.borderlessButton)
      .menuIndicator(.hidden)
      .fixedSize()
      .help("More")
      .accessibilityLabel("More options")
    }
    .padding(12)
  }
}

#if DEBUG
  #Preview("Popover - Light") {
    PopoverView(store: PreviewFixtures.makeStore())
      .preferredColorScheme(.light)
  }

  #Preview("Popover - Dark") {
    PopoverView(store: PreviewFixtures.makeStore())
      .preferredColorScheme(.dark)
  }

  #Preview("Porcelain Native - Light") {
    PopoverView(store: PreviewFixtures.makeStore())
      .preferredColorScheme(.light)
  }

  #Preview("Porcelain Native - Dark") {
    PopoverView(store: PreviewFixtures.makeStore())
      .preferredColorScheme(.dark)
  }

  #Preview("Classic Compact") {
    PopoverView(store: PreviewFixtures.makeStore(usesPorcelainAppearance: false))
      .preferredColorScheme(.light)
  }
#endif
