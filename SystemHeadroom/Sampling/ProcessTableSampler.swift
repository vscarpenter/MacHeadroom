import Darwin
import Foundation

/// Reads the process table via public sysctl/libproc calls, scoped to
/// processes App Sandbox actually allows: this app plus other processes
/// owned by the same user. See SANDBOX_NOTES.md for why system, root, and
/// other-user processes never appear here.
enum ProcessTableSampler {
  static func sampleReachableProcesses(
    memoryMetric: ProcessMemoryMetric = .current
  ) -> [ProcessSnapshot] {
    sampleTable(memoryMetric: memoryMetric).snapshots
  }

  /// One enumeration pass serving both consumers: metric snapshots for
  /// same-user processes, and p_comm names for every pid — root and
  /// other-user rows expose their name in kinfo_proc even though their
  /// task info is EPERM, and the ports view needs names for the root
  /// listeners the pcblist sysctl reveals.
  static func sampleTable(
    memoryMetric: ProcessMemoryMetric = .current
  ) -> ProcessTable {
    let ownUID = geteuid()
    let ownPID = ProcessInfo.processInfo.processIdentifier
    let isSandboxed = AppSandboxStatus.current == .enabled
    var seenPIDs: Set<Int32> = []
    let identities = enumerateProcesses().filter { seenPIDs.insert($0.pid).inserted }
    let names = Dictionary(
      identities.map { ($0.pid, $0.name) }, uniquingKeysWith: { first, _ in first })
    let startIdentities = Dictionary(
      identities.map { ($0.pid, $0.startIdentity) }, uniquingKeysWith: { first, _ in first })
    let snapshots = identities
      .filter { $0.userID == ownUID }
      .compactMap { identity -> ProcessSnapshot? in
        guard
          let task = taskMeasurement(
            for: identity.pid,
            ownPID: ownPID,
            isSandboxed: isSandboxed,
            memoryMetric: memoryMetric)
        else { return nil }
        return ProcessSnapshot(
          pid: identity.pid,
          parentPID: identity.parentPID,
          userID: identity.userID,
          name: identity.name,
          startIdentity: identity.startIdentity,
          cpuTimeTicks: task.cpuTimeTicks,
          memoryBytes: task.memoryBytes,
          executablePath: executablePath(for: identity.pid),
          fullName: processName(for: identity.pid)
        )
      }
    return ProcessTable(
      snapshots: snapshots, commandNamesByPID: names, startIdentitiesByPID: startIdentities)
  }

  /// Re-reads one pid's start-time identity immediately before a signal
  /// is sent. Rows can be a full sampling interval stale; a reused pid
  /// must never be signaled. Nil means the pid is gone or unreadable.
  static func startIdentity(of pid: Int32) -> String? {
    var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.size
    let result = mib.withUnsafeMutableBufferPointer { pointer in
      sysctl(pointer.baseAddress, UInt32(pointer.count), &info, &size, nil, 0)
    }
    guard result == 0, size == MemoryLayout<kinfo_proc>.size,
      info.kp_proc.p_pid == pid
    else { return nil }
    return ProcessIdentity(info).startIdentity
  }

  private static func enumerateProcesses() -> [ProcessIdentity] {
    let mibTemplate = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
    let stride = MemoryLayout<kinfo_proc>.stride

    for _ in 1...3 {
      var mib = mibTemplate
      var byteCount = 0
      errno = 0
      let sizeReturn = mib.withUnsafeMutableBufferPointer { pointer in
        sysctl(pointer.baseAddress, UInt32(pointer.count), nil, &byteCount, nil, 0)
      }
      guard sizeReturn == 0, byteCount > 0 else { return [] }

      let capacity = max((byteCount / stride) + 32, 1)
      var buffer = [kinfo_proc](repeating: kinfo_proc(), count: capacity)
      var resultBytes = buffer.count * stride
      errno = 0
      let dataReturn = mib.withUnsafeMutableBufferPointer { mibPointer in
        buffer.withUnsafeMutableBytes { bufferPointer in
          sysctl(mibPointer.baseAddress, UInt32(mibPointer.count), bufferPointer.baseAddress, &resultBytes, nil, 0)
        }
      }

      if dataReturn == 0 {
        let resultCount = min(resultBytes / stride, buffer.count)
        return buffer.prefix(resultCount).map(ProcessIdentity.init)
      }
      if errno != ENOMEM { return [] }
    }
    return []
  }

  private static func taskMeasurement(
    for pid: Int32,
    ownPID: Int32,
    isSandboxed: Bool,
    memoryMetric: ProcessMemoryMetric
  ) -> (cpuTimeTicks: UInt64, memoryBytes: UInt64)? {
    if memoryMetric == .physicalFootprint, !isSandboxed || pid == ownPID {
      // Unsandboxed builds (and self inside sandbox) get both Mach CPU ticks
      // and physical footprint in a single `proc_pid_rusage` call.
      if let usage = resourceUsage(for: pid),
        let memoryBytes = memoryMetric.value(
          residentBytes: 0,
          physicalFootprintBytes: usage.ri_phys_footprint)
      {
        return (usage.ri_user_time + usage.ri_system_time, memoryBytes)
      }
    }

    var taskInfo = proc_taskinfo()
    let expectedBytes = Int32(MemoryLayout<proc_taskinfo>.size)
    let returnedBytes = withUnsafeMutablePointer(to: &taskInfo) { pointer in
      proc_pidinfo(pid, PROC_PIDTASKINFO, 0, UnsafeMutableRawPointer(pointer), expectedBytes)
    }
    guard returnedBytes == expectedBytes else { return nil }

    let footprint: UInt64? =
      memoryMetric == .physicalFootprint ? taskNamePhysicalFootprintBytes(for: pid) : nil
    guard
      let memoryBytes = memoryMetric.value(
        residentBytes: taskInfo.pti_resident_size,
        physicalFootprintBytes: footprint)
    else { return nil }
    return (taskInfo.pti_total_user + taskInfo.pti_total_system, memoryBytes)
  }

  /// Reads physical footprint for a same-user process. Uses `proc_pid_rusage`
  /// when permitted (unsandboxed builds and self), and falls back to public
  /// `task_name_for_pid` + `task_info(TASK_VM_INFO)` inside the App Sandbox
  /// (measured December 30, 2026: 948/949 same-user processes readable).
  static func physicalFootprintBytes(for pid: Int32) -> UInt64? {
    if let rusage = resourceUsage(for: pid) {
      return rusage.ri_phys_footprint
    }
    return taskNamePhysicalFootprintBytes(for: pid)
  }

  private static func taskNamePhysicalFootprintBytes(for pid: Int32) -> UInt64? {
    var footprint: UInt64 = 0
    guard HeadroomReadTaskPhysicalFootprint(pid, &footprint) else { return nil }
    return footprint
  }

  private static func executablePath(for pid: Int32) -> String? {
    var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
    let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
    guard length > 0 else { return nil }
    let bytes = buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }
    return String(decoding: bytes, as: UTF8.self)
  }

  private static func processName(for pid: Int32) -> String? {
    var buffer = [CChar](repeating: 0, count: Int(MAXCOMLEN) * 2 + 1)
    let length = proc_name(pid, &buffer, UInt32(buffer.count))
    guard length > 0 else { return nil }
    let bytes = buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }
    let value = String(decoding: bytes, as: UTF8.self)
    return value.isEmpty ? nil : value
  }

  private static func resourceUsage(for pid: Int32) -> rusage_info_v2? {
    var usage = rusage_info_v2()
    let result = withUnsafeMutablePointer(to: &usage) { pointer in
      pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
        proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
      }
    }
    guard result == 0 else { return nil }
    return usage
  }
}

private struct ProcessIdentity: Sendable {
  let pid: Int32
  let parentPID: Int32
  let userID: UInt32
  let name: String
  let startIdentity: String

  init(_ process: kinfo_proc) {
    pid = process.kp_proc.p_pid
    parentPID = process.kp_eproc.e_ppid
    userID = process.kp_eproc.e_ucred.cr_uid
    name = Self.commandName(process.kp_proc.p_comm)
    startIdentity =
      "\(process.kp_proc.p_starttime.tv_sec):\(process.kp_proc.p_starttime.tv_usec)"
  }

  private static func commandName<T>(_ command: T) -> String {
    withUnsafeBytes(of: command) { bytes in
      String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }
  }
}
