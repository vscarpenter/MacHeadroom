enum PopoverTab: String, CaseIterable, Identifiable {
  case cpu = "CPU"
  case memory = "Memory"
  case gpu = "GPU"
  case drives = "Drives"
  case network = "Network"
  case power = "Power"

  var id: String { rawValue }

  /// Desktop Macs without a battery hide the Power tab so the bar stays at
  /// five tabs; laptops show all six.
  static func visibleTabs(hasBattery: Bool) -> [PopoverTab] {
    hasBattery ? allCases : [.cpu, .memory, .gpu, .drives, .network]
  }

  /// nil for the tabs that are not a CPU or memory ranking. Each of
  /// those draws its own pane.
  var metricKind: MetricKind? {
    switch self {
    case .cpu: .cpu
    case .memory: .memory
    case .gpu, .drives, .network, .power: nil
    }
  }
}
