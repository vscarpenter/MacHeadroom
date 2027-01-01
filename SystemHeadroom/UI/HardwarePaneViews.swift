import AppKit
import SwiftUI

// The classic skin's GPU and Drives panes. Each has three states:
// waiting for the first sample, unavailable on this Mac, and rows.
// They sit inside the list's fixed-height scroll region, so the
// popover's ideal height never depends on what they hold.

/// One stat row: icon, title over detail, value, and a used-share bar
/// when the row has one.
struct StatRowView: View {
  let row: StatRow

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 8) {
        Image(systemName: row.symbol)
          .foregroundStyle(.secondary)
          .frame(width: 18, height: 18)
          .accessibilityHidden(true)

        VStack(alignment: .leading, spacing: 1) {
          Text(row.title)
            .lineLimit(1)
          Text(row.subtitle)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }

        Spacer(minLength: 8)

        // Proportional with tabular digits, not the ranking rows'
        // monospace: these values carry words ("free", "MB/s"), and at
        // 340 points the monospaced width truncated the detail line.
        Text(row.value)
          .monospacedDigit()
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .fixedSize()
      }

      if let usedFraction = row.usedFraction {
        UsedShareBar(fraction: usedFraction)
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel(row.accessibilityLabel)
  }
}

/// The classic bar every ranking row already draws, here as a share of
/// a known whole.
private struct UsedShareBar: View {
  let fraction: Double
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var clamped: Double {
    guard fraction.isFinite else { return 0 }
    return min(max(fraction, 0), 1)
  }

  var body: some View {
    Capsule()
      .fill(.tertiary)
      .frame(height: 3)
      .overlay(alignment: .leading) {
        GeometryReader { proxy in
          Capsule()
            .fill(Color.accentColor)
            .frame(width: proxy.size.width * clamped)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: clamped)
        }
      }
      .accessibilityHidden(true)
  }
}

struct GPUPaneView: View {
  let store: MonitorStore
  var filterQuery: String = ""
  @Environment(\.locale) private var locale

  var body: some View {
    switch GPUPresentation.paneState(gpu: store.gpu, hasSampled: store.lastUpdated != nil) {
    case .waiting:
      PaneMessage("No data yet")
    case .unavailable:
      PaneMessage("GPU statistics unavailable")
    case .ready:
      if let gpu = store.gpu {
        ForEach(
          GPUPresentation.statRows(
            gpu, installedMemoryBytes: store.systemSummary.memoryTotalBytes,
            temperatureCelsius: store.temperature?.gpuCelsius,
            thermalState: store.systemSummary.thermalState,
            locale: locale)
        ) { row in
          StatRowView(row: row)
        }

        Text("Top GPU apps")
          .font(.caption)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.top, 4)
          .accessibilityAddTraits(.isHeader)

        ranking(for: gpu)
      }
    }
  }

  @ViewBuilder
  private func ranking(for gpu: GPUSample) -> some View {
    let apps = store.topGPUApps ?? []
    switch GPUPresentation.rankingState(gpu: gpu, apps: store.topGPUApps) {
    case .unreported:
      PaneMessage("App figures unavailable")
    case .measuring:
      PaneMessage("Measuring…")
    case .idle:
      PaneMessage("No GPU activity")
    case .ranked:
      let filtered = PopoverFilter.filterGPUApps(apps, query: filterQuery)
      if filtered.isEmpty {
        PaneMessage("No matches for “\(PopoverFilter.normalizedQuery(filterQuery))”")
      } else {
        ForEach(filtered) { usage in
          GPUAppRowView(usage: usage, store: store)
        }
      }
    }
  }
}

struct DrivesPaneView: View {
  let store: MonitorStore
  @Environment(\.locale) private var locale

  var body: some View {
    switch DrivesPresentation.paneState(
      volumes: store.volumes, hasSampled: store.lastUpdated != nil)
    {
    case .waiting:
      PaneMessage("No data yet")
    case .unavailable:
      PaneMessage("Drives unavailable")
    case .ready:
      ForEach(
        DrivesPresentation.rows(
          volumes: store.volumes, activity: store.diskActivity, health: store.driveHealth,
          locale: locale)
      ) { row in
        StatRowView(row: row)
      }
    }
  }
}

struct PowerPaneView: View {
  let store: MonitorStore

  var body: some View {
    switch PowerPresentation.paneState(power: store.power, hasSampled: store.lastUpdated != nil) {
    case .waiting:
      PaneMessage("No data yet")
    case .unavailable:
      PaneMessage("No battery detected")
    case .ready:
      if let power = store.power {
        ForEach(PowerPresentation.rows(power)) { row in
          StatRowView(row: row)
        }
      }
    }
  }
}

private struct PaneMessage: View {
  let text: String

  init(_ text: String) {
    self.text = text
  }

  var body: some View {
    Text(text)
      .foregroundStyle(.secondary)
      .padding(.vertical, 20)
  }
}

/// One row of the GPU ranking, scaled against 0–100% to match the GPU
/// Utilization row directly above it. App rows carry the same hover/focus quit
/// affordance and context menu as CPU and Memory rows; system rows, which the
/// same-user process table cannot see, carry neither.
struct GPUAppRowView: View {
  let usage: GPUAppUsage
  let store: MonitorStore
  @State private var isRowHovered = false

  private var ratio: Double {
    GPUAppRowPresentation.barFraction(for: usage)
  }

  private var glossaryEntry: ProcessGlossary.Entry? {
    GPUAppRowPresentation.glossaryEntry(for: usage)
  }

  /// Matches StatRowView's value above it in the same pane.
  private var valueText: some View {
    Text(ValueFormatting.percent(usage.gpuPercent))
      .monospacedDigit()
      .foregroundStyle(.secondary)
  }

  var body: some View {
    if let appGroup = usage.appGroup {
      row(combineInfo: store.canTerminate) {
        QuitAffordanceView(
          group: appGroup, store: store,
          accent: .accentColor, secondary: .secondary,
          isRowHovered: isRowHovered,
          hideValueFromAccessibility: true
        ) {
          valueText
        }
      }
      .quitContextMenu(for: appGroup, store: store)
      .quitHover(enabled: store.canTerminate, isHovered: $isRowHovered)
    } else {
      row(combineInfo: false) { valueText }
    }
  }

  @ViewBuilder
  private func row<Value: View>(
    combineInfo: Bool, @ViewBuilder value: () -> Value
  ) -> some View {
    let base = VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 8) {
        if combineInfo {
          rowInfo
            .accessibilityElement(children: .combine)
            .accessibilityLabel(GPUAppRowPresentation.accessibilityLabel(for: usage))
        } else {
          rowInfo
        }

        value()
      }

      UsedShareBar(fraction: ratio)
    }
    .contentShape(Rectangle())
    .help(GPUAppRowPresentation.helpText(for: usage))

    if combineInfo {
      base.accessibilityElement(children: .contain)
    } else {
      base
        .accessibilityElement(children: .combine)
        .accessibilityLabel(GPUAppRowPresentation.accessibilityLabel(for: usage))
    }
  }

  private var rowInfo: some View {
    HStack(spacing: 8) {
      Image(nsImage: GPUAppRowPresentation.icon(for: usage))
        .resizable()
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)

      if let entry = glossaryEntry {
        VStack(alignment: .leading, spacing: 1) {
          Text(entry.friendlyName)
            .lineLimit(1)
          Text(usage.name)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      } else {
        Text(usage.name)
          .lineLimit(1)
      }

      if usage.isSystem {
        Text("system")
          .font(.caption)
          .foregroundStyle(.secondary)
          .padding(.horizontal, 5)
          .padding(.vertical, 1)
          .background(.quaternary, in: Capsule())
      }

      Spacer(minLength: 8)
    }
  }
}

/// Icon, bar scale, glossary lookup, and spoken label for a GPU ranking row,
/// shared by both skins.
enum GPUAppRowPresentation {
  static func barFraction(for usage: GPUAppUsage) -> Double {
    guard usage.gpuPercent.isFinite else { return 0 }
    return min(max(usage.gpuPercent / 100, 0), 1)
  }

  static func glossaryEntry(for usage: GPUAppUsage) -> ProcessGlossary.Entry? {
    if let appGroup = usage.appGroup {
      return ProcessGlossary.entry(for: appGroup)
    }
    return ProcessGlossary.entry(forName: usage.name)
  }

  static func displayName(for usage: GPUAppUsage) -> String {
    glossaryEntry(for: usage)?.friendlyName ?? usage.name
  }

  static func helpText(for usage: GPUAppUsage) -> String {
    glossaryEntry(for: usage)?.blurb ?? ""
  }

  @MainActor
  static func icon(for usage: GPUAppUsage) -> NSImage {
    AppIconProvider.icon(for: usage.appGroup)
  }

  static func accessibilityLabel(for usage: GPUAppUsage) -> String {
    let name = glossaryEntry(for: usage).map { "\($0.friendlyName), \(usage.name)" } ?? usage.name
    let origin = usage.isSystem ? ", system process" : ""
    let formatted = ValueFormatting.percent(usage.gpuPercent)
    guard formatted != "—" else { return "\(name)\(origin), GPU time unavailable" }
    let number = formatted.hasSuffix("%") ? String(formatted.dropLast()) : formatted
    return "\(name)\(origin), \(number) percent of GPU time"
  }
}
