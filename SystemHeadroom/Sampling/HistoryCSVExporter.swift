import Foundation

/// RFC-4180 CSV exporter for `HistoryRollupRow` collections shown in the
/// Headroom History window. Pure and dependency-free so unit tests verify
/// every column and escaping rule directly.
enum HistoryCSVExporter {
  static let header =
    "timestamp_iso,timestamp_epoch,sample_count,cpu_avg_pct,cpu_peak_pct,"
    + "memory_used_mb,memory_total_mb,memory_pressure,gpu_avg_pct,"
    + "net_in_kbps,net_out_kbps,battery_pct,power_watts,thermal_state,"
    + "cpu_temp_c,gpu_temp_c,spike_label"

  static func csv(from rows: [HistoryRollupRow]) -> String {
    let iso = ISO8601DateFormatter()
    iso.formatOptions = [.withInternetDateTime]

    var lines: [String] = []
    lines.reserveCapacity(rows.count + 1)
    lines.append(header)

    for row in rows {
      let fields: [String] = [
        iso.string(from: row.date),
        String(row.timestamp),
        String(row.sampleCount),
        formatOneDecimal(row.cpuAvgPercent),
        formatOneDecimal(row.cpuPeakPercent),
        String(row.memoryUsedMB),
        String(row.memoryTotalMB),
        row.memoryPressure?.displayName ?? "",
        row.gpuAvgPercent.map(formatOneDecimal) ?? "",
        row.netInKBps.map(String.init) ?? "",
        row.netOutKBps.map(String.init) ?? "",
        row.batteryPercent.map(String.init) ?? "",
        row.powerWatts.map(formatOneDecimal) ?? "",
        row.thermalState.displayName,
        row.cpuTempCelsius.map(formatOneDecimal) ?? "",
        row.gpuTempCelsius.map(formatOneDecimal) ?? "",
        escapeField(row.spikeLabel ?? ""),
      ]
      lines.append(fields.joined(separator: ","))
    }
    return lines.joined(separator: "\n") + "\n"
  }

  static func suggestedFilename(range: HistoryRange, now: Date = Date()) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    return "SystemHeadroom-History-\(range.rawValue)-\(formatter.string(from: now)).csv"
  }

  private static func formatOneDecimal(_ value: Double) -> String {
    String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), value)
  }

  private static func escapeField(_ value: String) -> String {
    guard value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r")
    else { return value }
    let doubled = value.replacingOccurrences(of: "\"", with: "\"\"")
    return "\"\(doubled)\""
  }
}
