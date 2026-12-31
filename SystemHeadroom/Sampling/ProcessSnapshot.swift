import Foundation

/// Per-process memory accounting. Both editions now use physical footprint,
/// matching Activity Monitor's Memory column: Direct reads it via
/// `proc_pid_rusage(RUSAGE_INFO_V2)`, and the sandboxed Mac App Store edition
/// reads it via public `task_name_for_pid` + `task_info(TASK_VM_INFO)`
/// (measured December 30, 2026; SANDBOX_NOTES.md). `.residentSize` remains
/// available for formatting/presentation tests and explicit overrides.
enum ProcessMemoryMetric: Sendable, Equatable {
  case physicalFootprint
  case residentSize

  static var current: ProcessMemoryMetric {
    forSandboxedBuild(AppSandboxStatus.current == .enabled)
  }

  static func forSandboxedBuild(_ isSandboxed: Bool) -> ProcessMemoryMetric {
    _ = isSandboxed
    return .physicalFootprint
  }

  func value(
    residentBytes: UInt64,
    physicalFootprintBytes: UInt64?
  ) -> UInt64? {
    switch self {
    case .physicalFootprint:
      physicalFootprintBytes
    case .residentSize:
      residentBytes
    }
  }

  var accessibilityName: String {
    switch self {
    case .physicalFootprint: "physical footprint memory"
    case .residentSize: "resident memory"
    }
  }

  var helpText: String {
    switch self {
    case .physicalFootprint:
      "App values use physical footprint, the same memory accounting shown by Activity Monitor."
    case .residentSize:
      "App values use resident size (RSS) because the App Store sandbox blocks physical-footprint access. RSS can differ substantially from Activity Monitor, especially for GPU-backed apps."
    }
  }
}

struct ProcessTable: Sendable {
  let snapshots: [ProcessSnapshot]
  let commandNamesByPID: [Int32: String]
  let startIdentitiesByPID: [Int32: String]
}

struct ProcessSnapshot: Sendable, Equatable {
  let pid: Int32
  let parentPID: Int32
  let userID: UInt32
  let name: String
  let startIdentity: String
  let cpuTimeTicks: UInt64
  /// Bytes in the ProcessMemoryMetric selected for this build.
  let memoryBytes: UInt64
  /// Full executable path from `proc_pidpath`, used to group nested app
  /// helpers and XPC services back into their enclosing `.app` bundle.
  var executablePath: String? = nil
  /// Up to 31-byte name from `proc_name`, avoiding 16-byte `p_comm`
  /// truncation during helper-suffix matching while keeping `name` as
  /// `p_comm` for `ProcessGlossary` compatibility.
  var fullName: String? = nil
}
