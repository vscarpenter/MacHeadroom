enum MetricKind: String, CaseIterable, Identifiable {
  case cpu = "CPU"
  case memory = "Memory"

  var id: String { rawValue }

  func value(of group: AppGroup) -> Double? {
    switch self {
    case .cpu: group.cpuPercent
    case .memory: Double(group.memoryBytes)
    }
  }
}

extension AppGroup {
  /// Sorts child processes by the metric currently on screen, breaking ties
  /// deterministically by PID so expanded rows do not shuffle between ticks.
  func sortedChildren(by metric: MetricKind) -> [ProcessMeasurement] {
    children.sorted { lhs, rhs in
      switch metric {
      case .cpu:
        let lhsCPU = lhs.cpuPercent ?? -1
        let rhsCPU = rhs.cpuPercent ?? -1
        if lhsCPU != rhsCPU { return lhsCPU > rhsCPU }
      case .memory:
        if lhs.snapshot.memoryBytes != rhs.snapshot.memoryBytes {
          return lhs.snapshot.memoryBytes > rhs.snapshot.memoryBytes
        }
      }
      return lhs.snapshot.pid < rhs.snapshot.pid
    }
  }
}
