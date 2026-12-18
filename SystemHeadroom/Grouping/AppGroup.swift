struct AppGroup: Sendable, Equatable, Identifiable {
  let groupKey: String
  let name: String
  let bundleIdentifier: String?
  let representativePID: Int32
  let cpuPercent: Double?
  let memoryBytes: UInt64
  let children: [ProcessMeasurement]
  /// Top-level PIDs to terminate when quitting this group (for example,
  /// multiple instances sharing a bundle identifier or orphaned helpers with
  /// no parent app). Empty falls back to `[representativePID]`.
  var terminationTargetPIDs: [Int32] = []

  var id: String { groupKey }
  var processCount: Int { children.count }
}
