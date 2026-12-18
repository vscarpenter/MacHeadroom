import AppKit
import SwiftUI

struct GroupRowView: View {
  let group: AppGroup
  let metric: MetricKind
  let maxValue: Double
  let store: MonitorStore
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var isExpanded = false
  @State private var isRowHovered = false

  private var value: Double? { metric.value(of: group) }
  private var ratio: Double {
    guard let value, maxValue > 0 else { return 0 }
    return min(max(value / maxValue, 0), 1)
  }
  private var glossaryEntry: ProcessGlossary.Entry? { GroupRowPresentation.glossaryEntry(for: group) }
  private var accessibilityLabel: String {
    GroupRowPresentation.accessibilityLabel(
      for: group, metric: metric, memoryMetric: store.processMemoryMetric)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      rowHeader
        .contentShape(Rectangle())
        .help(
          GroupRowPresentation.helpText(
            for: group, metric: metric, memoryMetric: store.processMemoryMetric))
        .quitContextMenu(for: group, store: store)
        .quitHover(enabled: store.canTerminate, isHovered: $isRowHovered)

      if isExpanded, group.processCount > 1 {
        ForEach(group.sortedChildren(by: metric), id: \.snapshot.pid) { child in
          ChildRowView(
            measurement: child,
            metric: metric,
            memoryMetric: store.processMemoryMetric)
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
  private var rowHeader: some View {
    if group.processCount > 1 {
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 8) {
          Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
              isExpanded.toggle()
            }
          } label: {
            rowInfo(expandable: true)
          }
          .buttonStyle(.plain)
          .accessibilityLabel(accessibilityLabel)
          .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
          .accessibilityHint(isExpanded ? "Collapse process details" : "Expand process details")

          valueControl
        }

        bar
      }
      .accessibilityElement(children: .contain)
    } else if store.canTerminate {
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 8) {
          rowInfo(expandable: false)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(accessibilityLabel)

          valueControl
        }

        bar
      }
      .accessibilityElement(children: .contain)
    } else {
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 8) {
          rowInfo(expandable: false)
          valueControl
        }

        bar
      }
      .accessibilityElement(children: .combine)
      .accessibilityLabel(accessibilityLabel)
    }
  }

  private func rowInfo(expandable: Bool) -> some View {
    HStack(spacing: 8) {
      if expandable {
        Image(systemName: "chevron.right")
          .rotationEffect(.degrees(isExpanded ? 90 : 0))
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
      } else {
        Color.clear.frame(width: 10)
      }

      Image(nsImage: AppIconProvider.icon(for: group))
        .resizable()
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)

      if let entry = glossaryEntry {
        VStack(alignment: .leading, spacing: 1) {
          Text(entry.friendlyName)
            .lineLimit(1)
          Text(group.name)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      } else {
        Text(group.name)
          .lineLimit(1)
      }

      if group.processCount > 1 {
        Text("×\(group.processCount)")
          .font(.caption)
          .foregroundStyle(.secondary)
          .padding(.horizontal, 5)
          .padding(.vertical, 1)
          .background(.quaternary, in: Capsule())
      }

      Spacer(minLength: 8)
    }
    .contentShape(Rectangle())
  }

  private var valueControl: some View {
    QuitAffordanceView(
      group: group, store: store,
      accent: .accentColor, secondary: .secondary,
      isRowHovered: isRowHovered,
      hideValueFromAccessibility: true
    ) {
      Text(
        ValueFormatting.value(
          metric, for: group, memoryMetric: store.processMemoryMetric))
        .font(.system(.body, design: .monospaced))
        .foregroundStyle(.secondary)
    }
  }

  private var bar: some View {
    Capsule()
      .fill(.tertiary)
      .frame(height: 3)
      .overlay(alignment: .leading) {
        GeometryReader { proxy in
          Capsule()
            .fill(Color.accentColor)
            .frame(width: proxy.size.width * ratio)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: ratio)
        }
      }
      .padding(.leading, group.processCount > 1 ? 18 : 0)
      .accessibilityHidden(true)
  }
}

private struct ChildRowView: View {
  let measurement: ProcessMeasurement
  let metric: MetricKind
  let memoryMetric: ProcessMemoryMetric

  private var valueText: String {
    switch metric {
    case .cpu: ValueFormatting.percent(measurement.cpuPercent)
    case .memory:
      ValueFormatting.memory(measurement.snapshot.memoryBytes, metric: memoryMetric)
    }
  }

  var body: some View {
    HStack(spacing: 8) {
      Color.clear.frame(width: 28)
      Text(GroupRowPresentation.childDisplayName(for: measurement))
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
      Spacer()
      Text(valueText)
        .font(.system(.caption, design: .monospaced))
        .foregroundStyle(.secondary)
    }
    .help(GroupRowPresentation.childHelpText(for: measurement))
    .accessibilityElement(children: .combine)
    .accessibilityLabel(
      GroupRowPresentation.childAccessibilityLabel(
        for: measurement, metric: metric, memoryMetric: memoryMetric))
  }
}
