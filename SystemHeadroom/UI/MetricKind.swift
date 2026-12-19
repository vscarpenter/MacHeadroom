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

/// One row of the CPU or Memory ranking, with an identity that names
/// its metric. Both rankings list the same app groups inside one
/// LazyVStack per popover skin, and the lazy container caches row views
/// by explicit identity across tab switches. Keyed by the bare
/// `AppGroup.id`, a CPU row survived into the Memory list and kept
/// drawing its percent, its CPU bar scale, and its top-consumer accent.
/// Namespaced like PortGroup's and GPUAppUsage's ids for the same reason.
struct RankingRow: Identifiable, Equatable {
  let metric: MetricKind
  /// Position in the ranking; 0 is the top consumer.
  let rank: Int
  let group: AppGroup

  var id: String {
    switch metric {
    case .cpu: "cpu:\(group.id)"
    case .memory: "memory:\(group.id)"
    }
  }
}

extension MetricKind {
  func rankingRows(for groups: [AppGroup]) -> [RankingRow] {
    groups.enumerated().map { RankingRow(metric: self, rank: $0.offset, group: $0.element) }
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
