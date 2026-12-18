import AppKit
import SwiftUI

struct PorcelainGroupRowView: View {
  let group: AppGroup
  let metric: MetricKind
  let maxValue: Double
  let isTopConsumer: Bool
  let palette: PorcelainPalette
  let store: MonitorStore
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var isExpanded = false
  @State private var isRowHovered = false

  private var value: Double? { metric.value(of: group) }

  private var ratio: Double {
    guard let value, maxValue > 0 else { return 0 }
    let visualScaleMaximum = maxValue * 1.6
    return min(max(value / visualScaleMaximum, 0), 1)
  }

  private var accessibilityLabel: String {
    GroupRowPresentation.accessibilityLabel(
      for: group, metric: metric, memoryMetric: store.processMemoryMetric)
  }

  var body: some View {
    VStack(spacing: 0) {
      rowControl
        .quitContextMenu(for: group, store: store)

      if isExpanded, group.processCount > 1 {
        ForEach(group.sortedChildren(by: metric), id: \.snapshot.pid) { child in
          PorcelainChildRowView(
            measurement: child,
            metric: metric,
            memoryMetric: store.processMemoryMetric,
            palette: palette
          )
        }
      }
    }
    .onChange(of: group.processCount) { _, count in
      if count <= 1 {
        isExpanded = false
      }
    }
  }

  @ViewBuilder
  private var rowControl: some View {
    if group.processCount > 1 {
      // .contain keeps the single expand button and the Direct build's quit
      // button independently reachable by VoiceOver and Full Keyboard Access.
      expandableRowContent
        .accessibilityElement(children: .contain)
    } else if store.canTerminate {
      rowContent(combineCore: true)
        .accessibilityElement(children: .contain)
    } else {
      rowContent(combineCore: false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel)
    }
  }

  /// Multi-process row: one expand button wraps the icon/title/spacer core so
  /// VoiceOver is not presented with duplicate consecutive expand buttons; the
  /// chevron is decorative, and a row-level tap gesture covers padding/chevron
  /// clicks while inner buttons win inside their own bounds.
  private var expandableRowContent: some View {
    rowChrome {
      VStack(alignment: .leading, spacing: PorcelainSpacing.sm) {
        HStack(spacing: PorcelainSpacing.md) {
          Button {
            toggleExpanded()
          } label: {
            rowCore
          }
          .buttonStyle(.plain)
          .accessibilityLabel(accessibilityLabel)
          .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
          .accessibilityHint(isExpanded ? "Collapse process details" : "Expand process details")

          valueControl

          Image(systemName: "chevron.right")
            .rotationEffect(.degrees(isExpanded ? 90 : 0))
            .font(.caption2.weight(.semibold))
            .foregroundStyle(palette.textSecondary)
            .frame(width: 10)
            .accessibilityHidden(true)
        }

        indicatorBar
      }
    }
    .onTapGesture {
      toggleExpanded()
    }
  }

  private func rowContent(combineCore: Bool) -> some View {
    rowChrome {
      VStack(alignment: .leading, spacing: PorcelainSpacing.sm) {
        HStack(spacing: PorcelainSpacing.md) {
          if combineCore {
            rowCore
              .accessibilityElement(children: .combine)
              .accessibilityLabel(accessibilityLabel)
          } else {
            rowCore
          }
          valueControl
        }

        indicatorBar
      }
    }
  }

  private func rowChrome<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    content()
      .padding(.horizontal, PorcelainSpacing.xs)
      .padding(.vertical, PorcelainSpacing.sm)
      .contentShape(Rectangle())
      .help(
        GroupRowPresentation.helpText(
          for: group, metric: metric, memoryMetric: store.processMemoryMetric))
      .quitHover(enabled: store.canTerminate, isHovered: $isRowHovered)
  }

  /// Hides only the idle value text from VoiceOver (the row label already
  /// speaks it) while leaving the focusable/armed quit button reachable.
  private var valueControl: some View {
    QuitAffordanceView(
      group: group, store: store,
      accent: palette.accent, secondary: palette.textSecondary,
      isRowHovered: isRowHovered,
      hideValueFromAccessibility: true
    ) {
      Text(
        ValueFormatting.value(
          metric, for: group, memoryMetric: store.processMemoryMetric))
        .font(.title3.weight(isTopConsumer ? .semibold : .regular))
        .monospacedDigit()
        .foregroundStyle(isTopConsumer ? palette.textPrimary : palette.textSecondary)
    }
  }

  private var rowCore: some View {
    HStack(spacing: PorcelainSpacing.md) {
      PorcelainIconWell(palette: palette) {
        Image(nsImage: AppIconProvider.icon(for: group))
          .resizable()
          .aspectRatio(contentMode: .fit)
      }

      VStack(alignment: .leading, spacing: 2) {
        Text(GroupRowPresentation.displayName(for: group))
          .font(.title3.weight(isTopConsumer ? .semibold : .medium))
          .lineLimit(1)

        Text(GroupRowPresentation.subtitle(for: group))
          .font(.body)
          .foregroundStyle(palette.textSecondary)
          .lineLimit(1)
      }

      Spacer(minLength: PorcelainSpacing.sm)
    }
  }

  private var indicatorBar: some View {
    PorcelainShareBar(
      fraction: ratio,
      fill: isTopConsumer ? palette.accent : palette.indicatorFill,
      track: palette.indicatorTrack)
  }

  private func toggleExpanded() {
    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.15)) {
      isExpanded.toggle()
    }
  }
}

struct PorcelainChildRowView: View {
  let measurement: ProcessMeasurement
  let metric: MetricKind
  let memoryMetric: ProcessMemoryMetric
  let palette: PorcelainPalette

  private var valueText: String {
    switch metric {
    case .cpu:
      ValueFormatting.percent(measurement.cpuPercent)
    case .memory:
      ValueFormatting.memory(measurement.snapshot.memoryBytes, metric: memoryMetric)
    }
  }

  var body: some View {
    HStack(spacing: PorcelainSpacing.sm) {
      Color.clear.frame(width: 42)
      Text(GroupRowPresentation.childDisplayName(for: measurement))
        .font(.caption)
        .foregroundStyle(palette.textSecondary)
        .lineLimit(1)
      Spacer()
      Text(valueText)
        .font(.caption)
        .monospacedDigit()
        .foregroundStyle(palette.textSecondary)
    }
    .padding(.horizontal, PorcelainSpacing.xs)
    .padding(.vertical, PorcelainSpacing.xs)
    .help(GroupRowPresentation.childHelpText(for: measurement))
    .accessibilityElement(children: .combine)
    .accessibilityLabel(
      GroupRowPresentation.childAccessibilityLabel(
        for: measurement, metric: metric, memoryMetric: memoryMetric))
  }
}

/// A GPU or Drives stat row: the app rows' anatomy with a symbol in the
/// icon well and a bar that is a share of a known whole.
struct PorcelainStatRowView: View {
  let row: StatRow
  let palette: PorcelainPalette

  private var isHealthWarning: Bool {
    row.isAccented && row.id.hasPrefix("health:")
  }

  var body: some View {
    VStack(alignment: .leading, spacing: PorcelainSpacing.sm) {
      HStack(spacing: PorcelainSpacing.md) {
        PorcelainIconWell(palette: palette) {
          Image(systemName: row.symbol)
            .font(.title3.weight(.medium))
            .foregroundStyle(isHealthWarning ? palette.accent : palette.textPrimary)
        }

        VStack(alignment: .leading, spacing: 2) {
          Text(row.title)
            .font(.title3.weight(row.isAccented ? .semibold : .medium))
            .lineLimit(1)

          Text(row.subtitle)
            .font(.body)
            .foregroundStyle(palette.textSecondary)
            .lineLimit(1)
        }

        Spacer(minLength: PorcelainSpacing.sm)

        Text(row.value)
          .font(.title3.weight(row.isAccented ? .semibold : .regular))
          .monospacedDigit()
          .foregroundStyle(
            isHealthWarning
              ? palette.accent
              : (row.isAccented ? palette.textPrimary : palette.textSecondary)
          )
          .lineLimit(1)
          .fixedSize()
      }

      if let usedFraction = row.usedFraction {
        PorcelainShareBar(
          fraction: usedFraction,
          fill: row.isAccented ? palette.accent : palette.indicatorFill,
          track: palette.indicatorTrack)
      }
    }
    .padding(.horizontal, PorcelainSpacing.xs)
    .padding(.vertical, PorcelainSpacing.sm)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(row.accessibilityLabel)
  }
}

/// One row of the GPU ranking, scaled on the same 0–100% axis as the GPU
/// Utilization row directly above it.
struct PorcelainGPUAppRowView: View {
  let usage: GPUAppUsage
  let isTopConsumer: Bool
  let palette: PorcelainPalette
  let store: MonitorStore
  @State private var isRowHovered = false

  private var ratio: Double {
    GPUAppRowPresentation.barFraction(for: usage)
  }

  private var subtitle: String {
    if GPUAppRowPresentation.glossaryEntry(for: usage) != nil {
      return usage.isSystem ? "\(usage.name) · System" : usage.name
    }
    if usage.isSystem { return "System process" }
    return usage.processCount == 1 ? "1 process" : "\(usage.processCount) processes"
  }

  var body: some View {
    if let appGroup = usage.appGroup {
      content(combineCore: store.canTerminate) {
        QuitAffordanceView(
          group: appGroup, store: store,
          accent: palette.accent, secondary: palette.textSecondary,
          isRowHovered: isRowHovered,
          hideValueFromAccessibility: true
        ) {
          valueText
        }
      }
      .quitContextMenu(for: appGroup, store: store)
      .quitHover(enabled: store.canTerminate, isHovered: $isRowHovered)
    } else {
      content(combineCore: false) { valueText }
    }
  }

  private var valueText: some View {
    Text(ValueFormatting.percent(usage.gpuPercent))
      .font(.title3.weight(isTopConsumer ? .semibold : .regular))
      .monospacedDigit()
      .foregroundStyle(isTopConsumer ? palette.textPrimary : palette.textSecondary)
  }

  @ViewBuilder
  private func content<Value: View>(
    combineCore: Bool, @ViewBuilder value: () -> Value
  ) -> some View {
    let base = VStack(alignment: .leading, spacing: PorcelainSpacing.sm) {
      HStack(spacing: PorcelainSpacing.md) {
        if combineCore {
          rowCore
            .accessibilityElement(children: .combine)
            .accessibilityLabel(GPUAppRowPresentation.accessibilityLabel(for: usage))
        } else {
          rowCore
        }
        value()
      }

      PorcelainShareBar(
        fraction: ratio,
        fill: isTopConsumer ? palette.accent : palette.indicatorFill,
        track: palette.indicatorTrack)
    }
    .padding(.horizontal, PorcelainSpacing.xs)
    .padding(.vertical, PorcelainSpacing.sm)
    .contentShape(Rectangle())
    .help(GPUAppRowPresentation.helpText(for: usage))

    if combineCore {
      base.accessibilityElement(children: .contain)
    } else {
      base
        .accessibilityElement(children: .combine)
        .accessibilityLabel(GPUAppRowPresentation.accessibilityLabel(for: usage))
    }
  }

  private var rowCore: some View {
    HStack(spacing: PorcelainSpacing.md) {
      PorcelainIconWell(palette: palette) {
        Image(nsImage: GPUAppRowPresentation.icon(for: usage))
          .resizable()
          .aspectRatio(contentMode: .fit)
      }

      VStack(alignment: .leading, spacing: 2) {
        Text(GPUAppRowPresentation.displayName(for: usage))
          .font(.title3.weight(isTopConsumer ? .semibold : .medium))
          .lineLimit(1)

        Text(subtitle)
          .font(.body)
          .foregroundStyle(palette.textSecondary)
          .lineLimit(1)
      }

      Spacer(minLength: PorcelainSpacing.sm)
    }
  }
}

struct PorcelainPortRowView: View {
  let group: PortGroup
  let palette: PorcelainPalette
  let store: MonitorStore
  var handler: PortActionHandler = .live

  private var glossaryEntry: ProcessGlossary.Entry? {
    PortRowPresentation.glossaryEntry(for: group)
  }

  var body: some View {
    HStack(spacing: PorcelainSpacing.sm) {
      HStack(spacing: PorcelainSpacing.sm) {
        Image(nsImage: PortRowPresentation.icon(for: group))
          .resizable()
          .frame(width: 18, height: 18)
          .accessibilityHidden(true)

        if let entry = glossaryEntry {
          VStack(alignment: .leading, spacing: 1) {
            Text(entry.friendlyName)
              .font(.body.weight(.medium))
              .foregroundStyle(palette.textPrimary)
              .lineLimit(1)
            Text(group.isSystem ? "\(group.name) · system" : group.name)
              .font(.caption)
              .foregroundStyle(palette.textSecondary)
              .lineLimit(1)
          }
        } else {
          Text(group.name)
            .font(.body.weight(.medium))
            .foregroundStyle(palette.textPrimary)
            .lineLimit(1)

          if group.isSystem {
            Text("system")
              .font(.caption)
              .foregroundStyle(palette.textSecondary)
          }
        }

        Spacer(minLength: PorcelainSpacing.sm)

        PortBadgesView(ports: group.ports, overflowColor: palette.textSecondary)
      }
      .accessibilityElement(children: .combine)
      .accessibilityLabel(PortRowPresentation.accessibilityLabel(for: group))

      PortRowMenuButton(
        group: group,
        store: store,
        handler: handler,
        tint: palette.textSecondary,
        accessibilityName: PortRowPresentation.displayName(for: group))
    }
    .padding(.vertical, PorcelainSpacing.xs)
    .frame(minHeight: 44)
    .contentShape(Rectangle())
    .help(PortRowPresentation.helpText(for: group))
    .accessibilityElement(children: .contain)
    .portRowMenu(for: group, store: store, handler: handler)
  }
}
