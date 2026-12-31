import Foundation
import SQLite3

/// One 1-minute (or bucketed) host headroom summary stored in SQLite using
/// compact scaled integers (57 bytes/row measured in Phase 0).
struct HistoryRollupRow: Sendable, Equatable, Identifiable {
  /// Unix epoch seconds (aligned to the bucket start).
  let timestamp: Int64
  let sampleCount: Int
  /// Average CPU percent * 10 (e.g. 342 = 34.2%).
  let cpuAvgTenths: Int
  /// Peak CPU percent * 10 within the bucket.
  let cpuPeakTenths: Int
  let memoryUsedMB: Int
  let memoryTotalMB: Int
  /// Highest `MemoryPressureLevel` raw value seen (1 normal, 2 warning, 4 critical, 0 unknown).
  let memoryPressureMax: Int
  let gpuAvgTenths: Int?
  let netInKBps: Int?
  let netOutKBps: Int?
  let batteryPercent: Int?
  let powerTenthsW: Int?
  /// Highest `ThermalStateLevel.rawValue` seen (0 nominal .. 3 critical).
  let thermalStateMax: Int
  /// Direct edition only; nil in Mac App Store builds.
  let cpuTempTenthsC: Int?
  let gpuTempTenthsC: Int?
  /// Top culprit app label captured when a spike crossed threshold, e.g. "Xcode (92%)".
  let spikeLabel: String?

  var id: Int64 { timestamp }
  var date: Date { Date(timeIntervalSince1970: TimeInterval(timestamp)) }
  var cpuAvgPercent: Double { Double(cpuAvgTenths) / 10.0 }
  var cpuPeakPercent: Double { Double(cpuPeakTenths) / 10.0 }
  var cpuHeadroomPercent: Double { max(0, min(100, 100.0 - cpuAvgPercent)) }
  var memoryUsedGB: Double { Double(memoryUsedMB) / 1024.0 }
  var memoryTotalGB: Double { Double(memoryTotalMB) / 1024.0 }
  var gpuAvgPercent: Double? { gpuAvgTenths.map { Double($0) / 10.0 } }
  var powerWatts: Double? { powerTenthsW.map { Double($0) / 10.0 } }
  var cpuTempCelsius: Double? { cpuTempTenthsC.map { Double($0) / 10.0 } }
  var gpuTempCelsius: Double? { gpuTempTenthsC.map { Double($0) / 10.0 } }
  var thermalState: ThermalStateLevel { ThermalStateLevel(rawValue: thermalStateMax) ?? .nominal }
  var memoryPressure: MemoryPressureLevel? { MemoryPressureLevel(rawPressure: Int32(memoryPressureMax)) }
}

enum HistoryRange: String, CaseIterable, Identifiable, Sendable {
  case oneHour = "1h"
  case sixHours = "6h"
  case twentyFourHours = "24h"
  case sevenDays = "7d"

  var id: String { rawValue }

  var windowSeconds: Int64 {
    switch self {
    case .oneHour: 3_600
    case .sixHours: 21_600
    case .twentyFourHours: 86_400
    case .sevenDays: 604_800
    }
  }

  /// Bucket size for chart queries so every range returns a crisp ~60–180 points.
  var bucketSeconds: Int64 {
    switch self {
    case .oneHour: 60
    case .sixHours: 180
    case .twentyFourHours: 600
    case .sevenDays: 3_600
    }
  }
}

/// Owns a single SQLite connection handle so the owning `HistoryStore` actor
/// stays free of `nonisolated deinit` pointer-isolation issues under Swift 6.
private final class SQLiteConnection {
  let pointer: OpaquePointer

  init?(path: String) {
    var handle: OpaquePointer?
    let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
    if sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK, let handle {
      self.pointer = handle
    } else {
      if let handle { sqlite3_close(handle) }
      return nil
    }
  }

  deinit {
    sqlite3_close(pointer)
  }
}

/// Embedded SQLite store for Headroom History. Zero third-party dependencies:
/// links macOS's system `libsqlite3` directly with WAL mode and a bounded
/// 1 MiB journal cap (Phase 0 measured 11 µs/insert and 1.36 ms for 24h reads).
actor HistoryStore {
  private let connection: SQLiteConnection?
  let path: String

  private var db: OpaquePointer? { connection?.pointer }

  static func defaultDatabasePath() -> String {
    let fm = FileManager.default
    let appSupport =
      fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? fm.temporaryDirectory
    let dir = appSupport
      .appendingPathComponent(AppIdentity.logSubsystem, isDirectory: true)
      .appendingPathComponent("History", isDirectory: true)
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("History.sqlite").path
  }

  init(path: String = HistoryStore.defaultDatabasePath()) {
    self.path = path
    if let conn = SQLiteConnection(path: path) {
      Self.configureSchema(on: conn.pointer, isMemory: path == ":memory:")
      self.connection = conn
    } else {
      self.connection = nil
    }
  }

  private static func configureSchema(on db: OpaquePointer, isMemory: Bool) {
    if !isMemory {
      _ = exec(
        db,
        """
        PRAGMA journal_mode=WAL;
        PRAGMA synchronous=NORMAL;
        PRAGMA wal_autocheckpoint=250;
        PRAGMA journal_size_limit=1048576;
        """)
    }
    _ = exec(
      db,
      """
      CREATE TABLE IF NOT EXISTS history_minutes (
        timestamp INTEGER PRIMARY KEY,
        sample_count INTEGER NOT NULL,
        cpu_avg_tenths INTEGER NOT NULL,
        cpu_peak_tenths INTEGER NOT NULL,
        memory_used_mb INTEGER NOT NULL,
        memory_total_mb INTEGER NOT NULL,
        memory_pressure_max INTEGER NOT NULL,
        gpu_avg_tenths INTEGER,
        net_in_kbps INTEGER,
        net_out_kbps INTEGER,
        battery_percent INTEGER,
        power_tenths_w INTEGER,
        thermal_state_max INTEGER NOT NULL,
        cpu_temp_tenths_c INTEGER,
        gpu_temp_tenths_c INTEGER,
        spike_label TEXT
      );
      """)
  }

  func insert(_ row: HistoryRollupRow) {
    guard let db else { return }
    let sql = """
      INSERT OR REPLACE INTO history_minutes (
        timestamp, sample_count, cpu_avg_tenths, cpu_peak_tenths,
        memory_used_mb, memory_total_mb, memory_pressure_max,
        gpu_avg_tenths, net_in_kbps, net_out_kbps,
        battery_percent, power_tenths_w, thermal_state_max,
        cpu_temp_tenths_c, gpu_temp_tenths_c, spike_label
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
      """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
    defer { sqlite3_finalize(stmt) }

    sqlite3_bind_int64(stmt, 1, row.timestamp)
    sqlite3_bind_int(stmt, 2, Int32(row.sampleCount))
    sqlite3_bind_int(stmt, 3, Int32(row.cpuAvgTenths))
    sqlite3_bind_int(stmt, 4, Int32(row.cpuPeakTenths))
    sqlite3_bind_int(stmt, 5, Int32(row.memoryUsedMB))
    sqlite3_bind_int(stmt, 6, Int32(row.memoryTotalMB))
    sqlite3_bind_int(stmt, 7, Int32(row.memoryPressureMax))
    Self.bindOptionalInt(stmt, index: 8, value: row.gpuAvgTenths)
    Self.bindOptionalInt(stmt, index: 9, value: row.netInKBps)
    Self.bindOptionalInt(stmt, index: 10, value: row.netOutKBps)
    Self.bindOptionalInt(stmt, index: 11, value: row.batteryPercent)
    Self.bindOptionalInt(stmt, index: 12, value: row.powerTenthsW)
    sqlite3_bind_int(stmt, 13, Int32(row.thermalStateMax))
    Self.bindOptionalInt(stmt, index: 14, value: row.cpuTempTenthsC)
    Self.bindOptionalInt(stmt, index: 15, value: row.gpuTempTenthsC)
    if let spike = row.spikeLabel {
      sqlite3_bind_text(stmt, 16, spike, -1, Self.sqliteTransient)
    } else {
      sqlite3_bind_null(stmt, 16)
    }

    _ = sqlite3_step(stmt)
  }

  func query(range: HistoryRange, now: Date = Date()) -> [HistoryRollupRow] {
    guard let db else { return [] }
    let nowSec = Int64(now.timeIntervalSince1970)
    let since = nowSec - range.windowSeconds
    let bucket = range.bucketSeconds

    let sql = """
      SELECT
        (timestamp / ?) * ? AS bucket_ts,
        SUM(sample_count),
        CAST(ROUND(AVG(cpu_avg_tenths)) AS INTEGER),
        MAX(cpu_peak_tenths),
        CAST(ROUND(AVG(memory_used_mb)) AS INTEGER),
        MAX(memory_total_mb),
        MAX(memory_pressure_max),
        CAST(ROUND(AVG(gpu_avg_tenths)) AS INTEGER),
        CAST(ROUND(AVG(net_in_kbps)) AS INTEGER),
        CAST(ROUND(AVG(net_out_kbps)) AS INTEGER),
        CAST(ROUND(AVG(battery_percent)) AS INTEGER),
        CAST(ROUND(AVG(power_tenths_w)) AS INTEGER),
        MAX(thermal_state_max),
        MAX(cpu_temp_tenths_c),
        MAX(gpu_temp_tenths_c),
        MAX(spike_label)
      FROM history_minutes
      WHERE timestamp >= ?
      GROUP BY bucket_ts
      ORDER BY bucket_ts ASC;
      """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
    defer { sqlite3_finalize(stmt) }

    sqlite3_bind_int64(stmt, 1, bucket)
    sqlite3_bind_int64(stmt, 2, bucket)
    sqlite3_bind_int64(stmt, 3, since)

    var rows: [HistoryRollupRow] = []
    while sqlite3_step(stmt) == SQLITE_ROW {
      rows.append(
        HistoryRollupRow(
          timestamp: sqlite3_column_int64(stmt, 0),
          sampleCount: Int(sqlite3_column_int(stmt, 1)),
          cpuAvgTenths: Int(sqlite3_column_int(stmt, 2)),
          cpuPeakTenths: Int(sqlite3_column_int(stmt, 3)),
          memoryUsedMB: Int(sqlite3_column_int(stmt, 4)),
          memoryTotalMB: Int(sqlite3_column_int(stmt, 5)),
          memoryPressureMax: Int(sqlite3_column_int(stmt, 6)),
          gpuAvgTenths: Self.optionalInt(stmt, column: 7),
          netInKBps: Self.optionalInt(stmt, column: 8),
          netOutKBps: Self.optionalInt(stmt, column: 9),
          batteryPercent: Self.optionalInt(stmt, column: 10),
          powerTenthsW: Self.optionalInt(stmt, column: 11),
          thermalStateMax: Int(sqlite3_column_int(stmt, 12)),
          cpuTempTenthsC: Self.optionalInt(stmt, column: 13),
          gpuTempTenthsC: Self.optionalInt(stmt, column: 14),
          spikeLabel: Self.optionalString(stmt, column: 15)
        ))
    }
    return rows
  }

  func prune(olderThan cutoffTimestamp: Int64) {
    guard let db else { return }
    let sql = "DELETE FROM history_minutes WHERE timestamp < ?;"
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
    defer { sqlite3_finalize(stmt) }
    sqlite3_bind_int64(stmt, 1, cutoffTimestamp)
    _ = sqlite3_step(stmt)
  }

  func clearAll() {
    guard let db else { return }
    _ = Self.exec(db, "DELETE FROM history_minutes;")
    if path != ":memory:" {
      _ = Self.exec(db, "PRAGMA wal_checkpoint(TRUNCATE);")
    }
  }

  func rowCount() -> Int {
    guard let db else { return 0 }
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM history_minutes;", -1, &stmt, nil) == SQLITE_OK,
      let stmt
    else { return 0 }
    defer { sqlite3_finalize(stmt) }
    guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
    return Int(sqlite3_column_int(stmt, 0))
  }

  private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

  private static func exec(_ db: OpaquePointer, _ sql: String) -> Bool {
    sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
  }

  private static func bindOptionalInt(_ stmt: OpaquePointer, index: Int32, value: Int?) {
    if let value {
      sqlite3_bind_int(stmt, index, Int32(value))
    } else {
      sqlite3_bind_null(stmt, index)
    }
  }

  private static func optionalInt(_ stmt: OpaquePointer, column: Int32) -> Int? {
    sqlite3_column_type(stmt, column) == SQLITE_NULL ? nil : Int(sqlite3_column_int(stmt, column))
  }

  private static func optionalString(_ stmt: OpaquePointer, column: Int32) -> String? {
    guard sqlite3_column_type(stmt, column) != SQLITE_NULL,
      let cString = sqlite3_column_text(stmt, column)
    else { return nil }
    return String(cString: cString)
  }
}
