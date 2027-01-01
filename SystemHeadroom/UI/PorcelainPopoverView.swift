import AppKit
import SwiftUI

struct PorcelainPopoverView: View {
  let store: MonitorStore
  @Binding var selectedTab: PopoverTab
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var colorSchemeContrast
  @Environment(\.locale) private var locale
  @Environment(\.openSettings) private var openSettings
  @Environment(\.openWindow) private var openWindow
  @FocusState private var isFilterFocused: Bool
  @ScaledMetric(relativeTo: .largeTitle) private var headlineFontSize: CGFloat = 54
  @ScaledMetric(relativeTo: .title) private var headlineUnitFontSize: CGFloat = 30
  @ScaledMetric(relativeTo: .body) private var headerHeight: CGFloat = 222

  private var hasSampled: Bool { store.lastUpdated != nil }

  private var palette: PorcelainPalette {
    PorcelainPalette(colorScheme: colorScheme, contrast: colorSchemeContrast)
  }

  private var headerTitle: String {
    switch selectedTab {
    case .cpu, .memory, .gpu: "\(selectedTab.rawValue) headroom"
    case .drives: "Drive headroom"
    case .network: "Network"
    case .power: "Power headroom"
    }
  }

  /// The header's big number: headroom percent for CPU/Memory/GPU/Drives/Power,
  /// total listening-port count for the Network tab, nil when unknown.
  private var headlineNumber: Int? {
    switch selectedTab {
    case .cpu:
      ValueFormatting.headroomPercent(
        used: store.systemSummary.cpuPercent,
        capacity: 100
      )
    case .memory:
      ValueFormatting.headroomPercent(
        used: Double(store.systemSummary.memoryUsedBytes),
        capacity: Double(store.systemSummary.memoryTotalBytes)
      )
    case .gpu:
      GPUPresentation.headroomPercent(store.gpu)
    case .drives:
      DrivesPresentation.headroomPercent(store.volumes)
    case .network:
      hasSampled ? store.portGroups.map { $0.reduce(0) { $0 + $1.ports.count } } : nil
    case .power:
      PowerPresentation.headroomPercent(store.power)
    }
  }

  private var headlineText: String {
    headlineNumber.map(String.init) ?? "—"
  }

  private var headlineAccessibilityLabel: String {
    switch selectedTab {
    case .cpu, .memory, .gpu:
      if let value = headlineNumber {
        return "\(value) percent \(selectedTab.rawValue) headroom"
      }
      if !hasSampled {
        return "\(selectedTab.rawValue) headroom, \(HardwarePaneState.waitingDetail)"
      }
      if selectedTab == .cpu {
        return "CPU headroom, measuring"
      }
      return "\(selectedTab.rawValue) headroom unavailable"
    case .drives:
      if let value = headlineNumber {
        return "\(value) percent drive headroom"
      }
      return hasSampled
        ? "Drive headroom unavailable"
        : "Drive headroom, \(HardwarePaneState.waitingDetail)"
    case .network:
      if let value = headlineNumber {
        let word = value == 1 ? "port" : "ports"
        return "\(value) listening \(word)"
      }
      return hasSampled
        ? "Ports unavailable"
        : "Network, \(HardwarePaneState.waitingDetail)"
    case .power:
      if let value = headlineNumber {
        return "\(value) percent battery"
      }
      return hasSampled
        ? "No battery detected"
        : "Power headroom, \(HardwarePaneState.waitingDetail)"
    }
  }

  private var usageDetail: String {
    switch selectedTab {
    case .cpu:
      guard hasSampled else { return HardwarePaneState.waitingDetail }
      return CPUPresentation.usageDetail(
        store.systemSummary, temperatureCelsius: store.temperature?.cpuCelsius, locale: locale)
    case .memory:
      guard hasSampled else { return HardwarePaneState.waitingDetail }
      guard store.systemSummary.memoryTotalBytes > 0 else {
        return "Memory statistics unavailable"
      }
      return "\(ValueFormatting.bytes(store.systemSummary.memoryUsedBytes)) in use · "
        + "\(ValueFormatting.bytes(store.systemSummary.memoryTotalBytes)) total"
    case .gpu:
      return GPUPresentation.usageDetail(store.gpu, hasSampled: hasSampled)
    case .drives:
      return DrivesPresentation.usageDetail(store.volumes, hasSampled: hasSampled)
    case .network:
      return NetworkPresentation.usageDetail(
        throughput: store.networkThroughput, portGroups: store.portGroups, hasSampled: hasSampled)
    case .power:
      return PowerPresentation.usageDetail(store.power, hasSampled: hasSampled)
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      porcelainDivider
      list
      porcelainDivider
      footer
    }
    .background(palette.canvas)
    .foregroundStyle(palette.textPrimary)
  }

  /// The tab bar spans the full width on its own row: five labels do
  /// not fit beside the headline. The height is independent of tab and
  /// readings (scaling only with Dynamic Type) so live updates never resize
  /// the popover.
  private var header: some View {
    VStack(alignment: .leading, spacing: PorcelainSpacing.md) {
      Capsule()
        .fill(palette.accent)
        .frame(width: 38, height: 3)
        .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: PorcelainSpacing.sm) {
        HStack(alignment: .firstTextBaseline, spacing: PorcelainSpacing.md) {
          Text(headerTitle)
            .font(.title2)
            .lineLimit(1)

          Spacer(minLength: 0)

          MemoryPressureBadge(
            level: store.systemSummary.memoryPressure,
            swapUsedBytes: store.systemSummary.swapUsedBytes,
            secondaryColor: palette.textSecondary
          )
          .font(.subheadline)
          .foregroundStyle(palette.textSecondary)
        }

        HStack(alignment: .firstTextBaseline, spacing: 2) {
          Text(headlineText)
            .font(.system(size: headlineFontSize, weight: .regular, design: .rounded))
            .monospacedDigit()
            .contentTransition(reduceMotion ? .identity : .numericText())

          if headlineNumber != nil, selectedTab != .network {
            Text("%")
              .font(.system(size: headlineUnitFontSize, weight: .regular, design: .rounded))
          }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(headlineAccessibilityLabel)

        Text(usageDetail)
          .font(.body)
          .monospacedDigit()
          .foregroundStyle(palette.textSecondary)
          .lineLimit(1)
          .minimumScaleFactor(0.82)
      }

      PorcelainMetricPicker(selection: $selectedTab, tabs: store.visibleTabs, palette: palette)
    }
    .padding(.horizontal, PorcelainSpacing.lg)
    .padding(.top, PorcelainSpacing.lg)
    .padding(.bottom, PorcelainSpacing.md)
    .frame(height: headerHeight, alignment: .topLeading)
  }

  private var list: some View {
    VStack(spacing: 0) {
      if store.shouldShowLaunchAtLoginPrompt {
        launchAtLoginBanner
        porcelainDivider
      }

      if store.isFilterPresented {
        filterBar
        porcelainDivider
      }

      ScrollViewReader { proxy in
        ScrollView {
          VStack(spacing: 0) {
            Color.clear
              .frame(height: 0)
              .accessibilityHidden(true)
              .id("scroll-top")

            LazyVStack(spacing: 0) {
              switch selectedTab {
              case .cpu: rankingRows(.cpu)
              case .memory: rankingRows(.memory)
              case .gpu: gpuRows
              case .drives: driveRows
              case .network: networkRows
              case .power: powerRows
              }
            }
            .padding(.horizontal, PorcelainSpacing.lg)
            .padding(.vertical, PorcelainSpacing.xs)
          }
        }
        .onChange(of: selectedTab) { _, _ in
          proxy.scrollTo("scroll-top", anchor: .top)
        }
      }
    }
    // Keep the outer list container fixed so the panel height never shifts when
    // toggling the inline filter bar or waiting for the first sample.
    .frame(height: 468)
    .onChange(of: store.isFilterPresented) { _, presented in
      isFilterFocused = presented
    }
  }

  private var launchAtLoginBanner: some View {
    HStack(spacing: 10) {
      Image(systemName: "menubar.rectangle")
        .font(.callout)
        .foregroundStyle(palette.accent)
        .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: 1) {
        Text("Launch at login?")
          .font(.callout.weight(.medium))
          .lineLimit(1)
        Text("Start automatically when you sign in.")
          .font(.caption)
          .foregroundStyle(palette.textSecondary)
          .lineLimit(1)
      }

      Spacer(minLength: 4)

      Button("Not now") {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.15)) {
          store.dismissLaunchAtLoginPrompt()
        }
      }
      .buttonStyle(.plain)
      .font(.caption)
      .foregroundStyle(palette.textSecondary)

      Button("Enable") {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.15)) {
          store.enableLaunchAtLoginFromPrompt()
        }
      }
      .buttonStyle(.borderedProminent)
      .tint(palette.accent)
      .controlSize(.small)
    }
    .padding(.horizontal, PorcelainSpacing.lg)
    .padding(.vertical, 10)
    .background(palette.raisedSurface.opacity(0.75))
  }

  private var filterBar: some View {
    HStack(spacing: 8) {
      Image(systemName: "magnifyingglass")
        .font(.caption)
        .foregroundStyle(palette.textSecondary)
        .accessibilityHidden(true)

      TextField(
        "Filter apps, PIDs, or ports…",
        text: Binding(
          get: { store.filterQuery },
          set: { store.filterQuery = $0 }
        )
      )
      .textFieldStyle(.plain)
      .font(.callout)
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
            .foregroundStyle(palette.textSecondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Clear filter text")
      }

      Button("Done") {
        store.clearFilter()
      }
      .buttonStyle(.plain)
      .font(.caption.weight(.medium))
      .foregroundStyle(palette.accent)
    }
    .padding(.horizontal, PorcelainSpacing.lg)
    .padding(.vertical, 8)
    .background(palette.raisedSurface.opacity(0.6))
  }

  @ViewBuilder
  private func rankingRows(_ metric: MetricKind) -> some View {
    let rawGroups = metric == .cpu ? store.topCPUGroups : store.topMemoryGroups
    let groups = PopoverFilter.filterGroups(rawGroups, query: store.filterQuery)
    let maxValue = rawGroups.first.flatMap { metric.value(of: $0) } ?? 0
    Group {
      if rawGroups.isEmpty {
        waitingState
      } else if groups.isEmpty {
        noFilterMatchesState
      } else {
        ForEach(metric.rankingRows(for: groups)) { row in
          PorcelainGroupRowView(
            group: row.group,
            metric: metric,
            maxValue: maxValue,
            isTopConsumer: row.rank == 0,
            palette: palette,
            store: store
          )

          if row.group.id != groups.last?.id {
            porcelainRowDivider
          }
        }
      }
    }
    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: groups)
  }

  @ViewBuilder
  private var networkRows: some View {
    Group {
      if !hasSampled {
        waitingState
      } else {
        statRows([NetworkPresentation.throughputRow(store.networkThroughput)])
        sectionLabel("Listening ports")
        if let rawRows = store.portGroups {
          if rawRows.isEmpty {
            inlineMessage(
              "No listening ports",
              detail: "Nothing is serving on this Mac right now.")
          } else {
            let rows = PopoverFilter.filterPortGroups(rawRows, query: store.filterQuery)
            if rows.isEmpty {
              noFilterMatchesState
            } else {
              ForEach(rows) { row in
                PorcelainPortRowView(group: row, palette: palette, store: store)

                if row.id != rows.last?.id {
                  porcelainRowDivider
                }
              }
            }
          }
        } else {
          inlineMessage(
            "Ports unavailable",
            detail: "The port tables could not be read this sample.")
        }
      }
    }
    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: store.portGroups)
  }

  @ViewBuilder
  private var powerRows: some View {
    switch PowerPresentation.paneState(power: store.power, hasSampled: hasSampled) {
    case .waiting:
      waitingState
    case .unavailable:
      emptyState(
        icon: "powerplug", title: "No battery detected",
        detail: "Battery telemetry appears on portable Macs.")
    case .ready:
      if let power = store.power {
        statRows(PowerPresentation.rows(power))
      }
    }
  }

  @ViewBuilder
  private var gpuRows: some View {
    switch GPUPresentation.paneState(gpu: store.gpu, hasSampled: hasSampled) {
    case .waiting:
      waitingState
    case .unavailable:
      emptyState(
        icon: "exclamationmark.triangle", title: "GPU statistics unavailable",
        detail: "This Mac's graphics driver reports no utilization.")
    case .ready:
      if let gpu = store.gpu {
        statRows(
          GPUPresentation.statRows(
            gpu, installedMemoryBytes: store.systemSummary.memoryTotalBytes,
            temperatureCelsius: store.temperature?.gpuCelsius,
            thermalState: store.systemSummary.thermalState,
            locale: locale))
        sectionLabel("Top GPU apps")
        gpuRanking(for: gpu)
      }
    }
  }

  @ViewBuilder
  private func gpuRanking(for gpu: GPUSample) -> some View {
    let apps = store.topGPUApps ?? []
    Group {
      switch GPUPresentation.rankingState(gpu: gpu, apps: store.topGPUApps) {
      case .unreported:
        inlineMessage(
          "App figures unavailable",
          detail: "This Mac's graphics driver does not report GPU time per app.")
      case .measuring:
        inlineMessage("Measuring…", detail: "App figures need two samples.")
      case .idle:
        inlineMessage("No GPU activity", detail: "No app is drawing on the GPU right now.")
      case .ranked:
        let filteredApps = PopoverFilter.filterGPUApps(apps, query: store.filterQuery)
        if filteredApps.isEmpty {
          noFilterMatchesState
        } else {
          ForEach(Array(filteredApps.enumerated()), id: \.element.id) { index, usage in
            PorcelainGPUAppRowView(
              usage: usage,
              isTopConsumer: index == 0,
              palette: palette,
              store: store
            )

            if usage.id != filteredApps.last?.id {
              porcelainRowDivider
            }
          }
        }
      }
    }
    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: store.topGPUApps)
  }

  @ViewBuilder
  private var driveRows: some View {
    switch DrivesPresentation.paneState(volumes: store.volumes, hasSampled: hasSampled) {
    case .waiting:
      waitingState
    case .unavailable:
      emptyState(
        icon: "exclamationmark.triangle", title: "Drives unavailable",
        detail: "No volume could be read this sample.")
    case .ready:
      statRows(
        DrivesPresentation.rows(
          volumes: store.volumes, activity: store.diskActivity, health: store.driveHealth,
          locale: locale))
    }
  }

  @ViewBuilder
  private func statRows(_ rows: [StatRow]) -> some View {
    ForEach(rows) { row in
      PorcelainStatRowView(row: row, palette: palette)

      if row.id != rows.last?.id {
        porcelainRowDivider
      }
    }
  }

  private var waitingState: some View {
    emptyState(
      icon: "waveform.path", title: "Waiting for a signal…",
      detail: "The first sample will appear in a moment.")
  }

  private var noFilterMatchesState: some View {
    VStack(spacing: PorcelainSpacing.sm) {
      Image(systemName: "magnifyingglass")
        .font(.title3)
        .foregroundStyle(palette.textSecondary)
        .accessibilityHidden(true)
      Text("No matches for “\(PopoverFilter.normalizedQuery(store.filterQuery))”")
        .font(.body.weight(.medium))
      Button("Clear Filter") {
        store.clearFilter()
      }
      .buttonStyle(.link)
      .font(.caption)
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, 40)
  }

  private func sectionLabel(_ text: String) -> some View {
    Text(text)
      .font(.subheadline.weight(.medium))
      .foregroundStyle(palette.textSecondary)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, PorcelainSpacing.xs)
      .padding(.top, PorcelainSpacing.md)
      .padding(.bottom, PorcelainSpacing.xs)
      .accessibilityAddTraits(.isHeader)
  }

  /// A short message inside a pane that already shows rows above it.
  private func inlineMessage(_ title: String, detail: String) -> some View {
    VStack(spacing: PorcelainSpacing.xs) {
      Text(title)
        .font(.body.weight(.medium))
      Text(detail)
        .font(.caption)
        .foregroundStyle(palette.textSecondary)
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, PorcelainSpacing.lg)
    .accessibilityElement(children: .combine)
  }

  private var porcelainRowDivider: some View {
    Rectangle()
      .fill(palette.borderSubtle)
      .frame(height: 1)
      .padding(.leading, 48)
  }

  private func emptyState(icon: String, title: String, detail: String) -> some View {
    VStack(spacing: PorcelainSpacing.sm) {
      Image(systemName: icon)
        .font(.title3)
        .accessibilityHidden(true)
      Text(title)
        .font(.body.weight(.medium))
      Text(detail)
        .font(.caption)
        .foregroundStyle(palette.textSecondary)
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, 52)
    .accessibilityElement(children: .combine)
  }

  private var footer: some View {
    HStack(spacing: PorcelainSpacing.sm) {
      TimelineView(.periodic(from: .distantPast, by: 1)) { context in
        Text(ValueFormatting.updatedAgo(since: store.lastUpdated, now: context.date))
          .font(.caption)
          .monospacedDigit()
          .foregroundStyle(palette.textSecondary)
      }

      Spacer()

      Button {
        store.toggleFilter()
      } label: {
        Image(systemName: "magnifyingglass")
          .frame(width: 28, height: 28)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .foregroundStyle(
        (store.isFilterPresented || !store.filterQuery.isEmpty)
          ? palette.accent : palette.textPrimary
      )
      .help("Filter apps and ports (⌘F)")
      .accessibilityLabel("Filter apps and ports")

      Button {
        store.togglePin()
      } label: {
        Image(systemName: store.isPinned ? "pin.fill" : "pin")
          .frame(width: 28, height: 28)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .foregroundStyle(store.isPinned ? palette.accent : palette.textPrimary)
      .help(store.isPinned ? "Unpin window (⌘P)" : "Pin window on top (⌘P)")
      .accessibilityLabel(store.isPinned ? "Unpin window" : "Pin window on top")

      if store.isPinned {
        Button {
          store.isCompactHUD = true
        } label: {
          Image(systemName: "rectangle.compress.vertical")
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.textPrimary)
        .help("Collapse to Compact HUD strip")
        .accessibilityLabel("Collapse to Compact HUD strip")
      }

      Button {
        store.openHistory(fallback: { openWindow(id: HistoryWindowID.main) })
      } label: {
        Image(systemName: "chart.xyaxis.line")
          .frame(width: 28, height: 28)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .foregroundStyle(palette.textPrimary)
      .help("Headroom History (⌘H)")
      .accessibilityLabel("Headroom History")

      Button {
        Task { await store.refreshNow() }
      } label: {
        Image(systemName: "arrow.clockwise")
          .frame(width: 28, height: 28)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .foregroundStyle(palette.textPrimary)
      .disabled(store.isRefreshing)
      .opacity(store.isRefreshing ? 0.5 : 1)
      .help("Refresh (⌘R)")
      .accessibilityLabel("Refresh")

      Menu {
        if let updater = UpdaterProvider.shared,
          UpdaterPresentation.isVisible(
            capability: store.terminationCapability, hasUpdater: true),
          updater.hasPendingUpdate
        {
          Button {
            updater.checkForUpdates()
          } label: {
            Label("Update Available…", systemImage: "arrow.down.circle")
          }
          .disabled(!updater.canCheckForUpdates)

          Divider()
        }

        Button {
          store.togglePin()
        } label: {
          Label(
            store.isPinned ? "Unpin Window" : "Pin Window on Top",
            systemImage: store.isPinned ? "pin.slash" : "pin")
        }

        if store.isPinned {
          Button {
            store.isCompactHUD = true
          } label: {
            Label("Compact HUD Strip", systemImage: "rectangle.compress.vertical")
          }
        }

        Divider()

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
          .frame(width: 28, height: 28)
          .contentShape(Rectangle())
      }
      .menuStyle(.borderlessButton)
      .menuIndicator(.hidden)
      .fixedSize()
      .foregroundStyle(palette.textPrimary)
      .help("More")
      .accessibilityLabel("More options")
    }
    .padding(.horizontal, PorcelainSpacing.lg)
    .padding(.vertical, PorcelainSpacing.sm)
  }

  private var porcelainDivider: some View {
    Rectangle()
      .fill(palette.borderSubtle)
      .frame(height: 1)
  }
}
