import SwiftUI

struct PopoverView: View {
  let store: MonitorStore
  @State private var selectedTab: PopoverTab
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
      if store.usesPorcelainAppearance {
        PorcelainPopoverView(store: store, selectedTab: $selectedTab)
      } else {
        standardPopover
      }
    }
    .frame(width: store.usesPorcelainAppearance ? 460 : 340)
    .onAppear {
      store.popoverDidAppear()
    }
    .onDisappear {
      store.popoverDidDisappear()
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
              GPUPaneView(store: store)
                .animation(reduceMotion ? nil : .default, value: store.topGPUApps)
            case .drives:
              DrivesPaneView(store: store)
            case .network:
              PortsPaneView(store: store)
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
    // A fixed height, not maxHeight: the MenuBarExtra window sizes itself
    // once, at open, before the first sample lands. The ideal height must
    // not depend on list content or the rows arrive into zero space.
    .frame(height: 360)
  }

  @ViewBuilder
  private func rankingRows(_ metric: MetricKind) -> some View {
    let groups = metric == .cpu ? store.topCPUGroups : store.topMemoryGroups
    let maxValue = groups.first.flatMap { metric.value(of: $0) } ?? 0
    Group {
      if groups.isEmpty {
        Text("No data yet")
          .foregroundStyle(.secondary)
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
    HStack {
      TimelineView(.periodic(from: .distantPast, by: 1)) { context in
        Text(ValueFormatting.updatedAgo(since: store.lastUpdated, now: context.date))
          .font(.caption)
          .monospacedDigit()
          .foregroundStyle(.secondary)
      }

      Spacer()

      Button {
        SettingsWindowPresenter.present(open: { openWindow(id: HistoryWindowID.main) })
      } label: {
        Image(systemName: "chart.xyaxis.line")
      }
      .buttonStyle(.plain)
      .help("Headroom History")
      .accessibilityLabel("Headroom History")

      Button {
        Task { await store.refreshNow() }
      } label: {
        Image(systemName: "arrow.clockwise")
      }
      .buttonStyle(.plain)
      .disabled(store.isRefreshing)
      .opacity(store.isRefreshing ? 0.5 : 1)
      .accessibilityLabel("Refresh")

      Button {
        SettingsWindowPresenter.present(open: { openSettings() })
      } label: {
        Image(systemName: "gearshape")
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Settings")

      Button {
        NSApp.terminate(nil)
      } label: {
        Image(systemName: "power")
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Quit System Headroom")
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
