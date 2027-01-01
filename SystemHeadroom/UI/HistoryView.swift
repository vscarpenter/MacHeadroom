import AppKit
import Charts
import SwiftUI
import UniformTypeIdentifiers

enum HistoryWindowID {
  static let main = "headroom-history"
}

/// Dedicated resizable History & Spike Replay window opened from the popover
/// footer. Renders synchronized 1h / 6h / 24h / 7d charts using Swift Charts
/// with hover scrubbing and spike culprit markers.
struct HistoryView: View {
  let store: MonitorStore
  @State private var selectedRange: HistoryRange = .oneHour
  @State private var rows: [HistoryRollupRow] = []
  @State private var hoveredTimestamp: Date?
  @State private var isLoading = false
  @State private var showingClearConfirmation = false
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var colorSchemeContrast
  @Environment(\.locale) private var locale

  private var palette: PorcelainPalette {
    PorcelainPalette(colorScheme: colorScheme, contrast: colorSchemeContrast)
  }

  private var hoveredRow: HistoryRollupRow? {
    guard let hoveredTimestamp, !rows.isEmpty else { return nil }
    return rows.min {
      abs($0.date.timeIntervalSince(hoveredTimestamp)) < abs($1.date.timeIntervalSince(hoveredTimestamp))
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      toolbar
      Divider()
      if rows.isEmpty, !isLoading {
        emptyState
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: 18) {
            if let hovered = hoveredRow {
              scrubSummaryBanner(hovered)
            }
            cpuChartCard
            memoryChartCard
            networkChartCard
            thermalAndPowerCard
          }
          .padding(20)
        }
      }
    }
    .frame(minWidth: 640, minHeight: 460)
    .background(palette.canvas)
    .task(id: selectedRange) {
      await reload()
    }
    .confirmationDialog(
      "Clear all recorded history?",
      isPresented: $showingClearConfirmation,
      titleVisibility: .visible
    ) {
      Button("Clear History", role: .destructive) {
        Task {
          await store.clearHistory()
          await reload()
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Removes all saved headroom rollups from this Mac.")
    }
  }

  private var toolbar: some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        Text("Headroom History")
          .font(.headline)
        Text(
          store.historyRecordingEnabled
            ? "Recording 1-minute rollups locally (7-day retention)"
            : "Recording is paused in Settings"
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }

      Spacer()

      Picker("Range", selection: $selectedRange) {
        ForEach(HistoryRange.allCases) { range in
          Text(range.rawValue).tag(range)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .frame(width: 196)

      Button {
        exportCSV()
      } label: {
        Image(systemName: "square.and.arrow.up")
      }
      .disabled(rows.isEmpty)
      .help("Export history as CSV")
      .accessibilityLabel("Export history as CSV")

      Button {
        Task { await reload() }
      } label: {
        Image(systemName: "arrow.clockwise")
      }
      .help("Refresh history")
      .accessibilityLabel("Refresh history")

      Button(role: .destructive) {
        showingClearConfirmation = true
      } label: {
        Image(systemName: "trash")
      }
      .disabled(rows.isEmpty)
      .help("Clear history")
      .accessibilityLabel("Clear history")
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 12)
  }

  private var emptyState: some View {
    VStack(spacing: 10) {
      Image(systemName: "chart.xyaxis.line")
        .font(.largeTitle)
        .foregroundStyle(.secondary)
      Text("Collecting headroom history…")
        .font(.title3.weight(.medium))
      Text(
        store.historyRecordingEnabled
          ? "The first 1-minute rollup appears after a minute of monitoring. History stays on this Mac in SQLite."
          : "Turn on History recording in Settings to capture CPU, memory pressure, network, and thermal timelines."
      )
      .font(.subheadline)
      .foregroundStyle(.secondary)
      .multilineTextAlignment(.center)
      .frame(maxWidth: 420)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(32)
  }

  private func scrubSummaryBanner(_ row: HistoryRollupRow) -> some View {
    HStack(spacing: 14) {
      Text(row.date.formatted(date: .abbreviated, time: .shortened))
        .font(.caption.weight(.semibold))
        .monospacedDigit()
      Text("CPU \(ValueFormatting.percent(row.cpuAvgPercent)) (peak \(ValueFormatting.percent(row.cpuPeakPercent)))")
        .font(.caption)
        .monospacedDigit()
      Text("Mem \(String(format: "%.1f GB", row.memoryUsedGB))")
        .font(.caption)
        .monospacedDigit()
      if let down = row.netInKBps, let up = row.netOutKBps {
        Text(
          "Net ↓\(ValueFormatting.networkRate(Double(down) * 1_000)) ↑\(ValueFormatting.networkRate(Double(up) * 1_000))"
        )
        .font(.caption)
        .monospacedDigit()
      }
      if let pct = row.batteryPercent {
        Text("Bat \(pct)%")
          .font(.caption)
          .monospacedDigit()
      }
      if let temp = TemperaturePresentation.label(celsius: row.cpuTempCelsius, locale: locale) {
        Text(temp)
          .font(.caption)
          .monospacedDigit()
      } else if row.thermalState > .nominal {
        Text("Thermal: \(row.thermalState.displayName)")
          .font(.caption)
      }
      if let spike = row.spikeLabel {
        Text("Spike: \(spike)")
          .font(.caption.weight(.medium))
          .foregroundStyle(palette.accent)
      }
      Spacer()
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
  }

  private var cpuChartCard: some View {
    chartCard(
      title: "CPU Load & Spikes",
      subtitle: "Average and peak machine CPU %"
    ) {
      Chart(rows) { row in
        AreaMark(
          x: .value("Time", row.date),
          y: .value("CPU Avg", row.cpuAvgPercent)
        )
        .foregroundStyle(palette.accent.opacity(0.18))

        LineMark(
          x: .value("Time", row.date),
          y: .value("CPU Avg", row.cpuAvgPercent)
        )
        .foregroundStyle(palette.accent)
        .lineStyle(StrokeStyle(lineWidth: 2))

        if row.cpuPeakPercent > row.cpuAvgPercent + 5 {
          PointMark(
            x: .value("Time", row.date),
            y: .value("CPU Peak", row.cpuPeakPercent)
          )
          .symbolSize(row.spikeLabel != nil ? 42 : 18)
          .foregroundStyle(row.spikeLabel != nil ? Color.orange : palette.accent.opacity(0.6))
        }

        if let hoveredTimestamp {
          RuleMark(x: .value("Selected", hoveredTimestamp))
            .foregroundStyle(.secondary.opacity(0.4))
        }
      }
      .chartYScale(domain: 0...100)
      .chartXSelection(value: $hoveredTimestamp)
      .frame(height: 140)
    }
  }

  private var memoryChartCard: some View {
    let maxGB = max(rows.map(\.memoryTotalGB).max() ?? 16, 1)
    return chartCard(
      title: "Memory & Pressure",
      subtitle: "System memory used (GB), tinted by pressure level"
    ) {
      Chart(rows) { row in
        AreaMark(
          x: .value("Time", row.date),
          y: .value("Used GB", row.memoryUsedGB)
        )
        .foregroundStyle(Color.blue.opacity(0.14))

        LineMark(
          x: .value("Time", row.date),
          y: .value("Used GB", row.memoryUsedGB)
        )
        .foregroundStyle(Color.blue)
        .lineStyle(StrokeStyle(lineWidth: 2))

        if row.memoryPressure == .warning || row.memoryPressure == .critical {
          PointMark(
            x: .value("Time", row.date),
            y: .value("Used GB", row.memoryUsedGB)
          )
          .foregroundStyle(row.memoryPressure == .critical ? Color.red : Color.orange)
          .symbolSize(36)
        }
      }
      .chartYScale(domain: 0...maxGB)
      .chartXSelection(value: $hoveredTimestamp)
      .frame(height: 120)
    }
  }

  private var networkChartCard: some View {
    let hasNetwork = rows.contains { $0.netInKBps != nil || $0.netOutKBps != nil }
    return Group {
      if hasNetwork {
        chartCard(
          title: "Network Throughput",
          subtitle: "Download (blue) and upload (green) in KB/s"
        ) {
          Chart(rows) { row in
            if let down = row.netInKBps {
              LineMark(
                x: .value("Time", row.date),
                y: .value("Download", down),
                series: .value("Direction", "Download")
              )
              .foregroundStyle(Color.blue)
            }
            if let up = row.netOutKBps {
              LineMark(
                x: .value("Time", row.date),
                y: .value("Upload", up),
                series: .value("Direction", "Upload")
              )
              .foregroundStyle(Color.green)
            }
          }
          .chartXSelection(value: $hoveredTimestamp)
          .frame(height: 110)
        }
      }
    }
  }

  private var thermalAndPowerCard: some View {
    let hasTemp = rows.contains { $0.cpuTempCelsius != nil }
    let hasBattery = rows.contains { $0.batteryPercent != nil }
    return Group {
      if hasTemp {
        chartCard(
          title: "CPU Temperature",
          subtitle: "Peak hottest CPU sensor (°C)"
        ) {
          Chart(rows) { row in
            if let temp = row.cpuTempCelsius {
              LineMark(
                x: .value("Time", row.date),
                y: .value("°C", temp)
              )
              .foregroundStyle(Color.orange)
            }
          }
          .chartYScale(domain: 20...110)
          .chartXSelection(value: $hoveredTimestamp)
          .frame(height: 110)
        }
      }
      if hasBattery {
        chartCard(
          title: "Battery Charge",
          subtitle: "Charge percentage over time"
        ) {
          Chart(rows) { row in
            if let pct = row.batteryPercent {
              AreaMark(
                x: .value("Time", row.date),
                y: .value("Battery %", pct)
              )
              .foregroundStyle(Color.green.opacity(0.18))
              LineMark(
                x: .value("Time", row.date),
                y: .value("Battery %", pct)
              )
              .foregroundStyle(Color.green)
            }
          }
          .chartYScale(domain: 0...100)
          .chartXSelection(value: $hoveredTimestamp)
          .frame(height: 110)
        }
      }
    }
  }

  private func chartCard<Content: View>(
    title: String,
    subtitle: String,
    @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .firstTextBaseline) {
        Text(title)
          .font(.subheadline.weight(.semibold))
        Spacer()
        Text(subtitle)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      content()
    }
    .padding(14)
    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
  }

  private func reload() async {
    isLoading = true
    rows = await store.loadHistory(range: selectedRange)
    isLoading = false
  }

  private func exportCSV() {
    guard !rows.isEmpty else { return }
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.commaSeparatedText]
    panel.nameFieldStringValue = HistoryCSVExporter.suggestedFilename(range: selectedRange)
    panel.canCreateDirectories = true
    NSApp?.activate(ignoringOtherApps: true)
    guard panel.runModal() == .OK, let url = panel.url else { return }
    let csv = HistoryCSVExporter.csv(from: rows)
    try? csv.write(to: url, atomically: true, encoding: .utf8)
  }
}
