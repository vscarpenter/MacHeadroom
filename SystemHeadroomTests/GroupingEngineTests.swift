import Testing

@testable import SystemHeadroom

@Suite("Grouping engine")
struct GroupingEngineTests {
  @Test("Helper processes consolidate under their parent app via the pid chain")
  func helperConsolidation() {
    let measurements = [
      measurement(pid: 100, parentPID: 1, name: "Google Chrome", cpuPercent: 5, memoryBytes: 100),
      measurement(
        pid: 101, parentPID: 100, name: "Google Chrome Helper (Renderer)", cpuPercent: 3,
        memoryBytes: 50),
      measurement(
        pid: 102, parentPID: 100, name: "Google Chrome Helper (GPU)", cpuPercent: 2,
        memoryBytes: 30),
    ]
    let metadata: [Int32: AppMetadata] = [
      100: AppMetadata(pid: 100, bundleIdentifier: "com.google.Chrome", name: "Google Chrome")
    ]

    let groups = GroupingEngine.group(measurements: measurements, metadataByPID: metadata)

    #expect(groups.count == 1)
    let chrome = try! #require(groups.first)
    #expect(chrome.groupKey == "com.google.Chrome")
    #expect(chrome.processCount == 3)
    #expect(chrome.cpuPercent == 10)
    #expect(chrome.memoryBytes == 180)
  }

  @Test("A helper reparented away from its app still groups by name")
  func nameHeuristicFallback() {
    let measurements = [
      measurement(pid: 400, parentPID: 1, name: "Safari Helper (Renderer)", cpuPercent: 1, memoryBytes: 40),
    ]
    let metadata: [Int32: AppMetadata] = [
      401: AppMetadata(pid: 401, bundleIdentifier: "com.apple.Safari", name: "Safari")
    ]

    let groups = GroupingEngine.group(measurements: measurements, metadataByPID: metadata)

    #expect(groups.count == 1)
    let safari = try! #require(groups.first)
    #expect(safari.groupKey == "com.apple.Safari")
    #expect(safari.name == "Safari")
    #expect(safari.processCount == 1)
  }

  @Test("A helper with no ancestor and no name match stands alone")
  func orphanedHelperStandsAlone() {
    let measurements = [
      measurement(pid: 200, parentPID: 1, name: "Orphaned Helper", cpuPercent: 0, memoryBytes: 10),
    ]

    let groups = GroupingEngine.group(measurements: measurements, metadataByPID: [:])

    #expect(groups.count == 1)
    let orphan = try! #require(groups.first)
    #expect(orphan.groupKey == "name:Orphaned")
    #expect(orphan.name == "Orphaned")
    #expect(orphan.bundleIdentifier == nil)
  }

  @Test("A process with no Helper suffix and no metadata falls back to its own pid")
  func unmatchedStragglerFallsBackToPID() {
    let measurements = [
      measurement(pid: 300, parentPID: 1, name: "com.example.somedaemon", cpuPercent: 0, memoryBytes: 5),
    ]

    let groups = GroupingEngine.group(measurements: measurements, metadataByPID: [:])

    #expect(groups.count == 1)
    #expect(groups.first?.groupKey == "pid:300")
  }

  @Test("Groups with an equal metric value break ties by name")
  func tieBreakingByName() {
    let groups = [
      appGroup(key: "com.example.Zebra", name: "Zebra", cpuPercent: 5),
      appGroup(key: "com.example.Apple", name: "Apple", cpuPercent: 5),
    ]

    let top = GroupingEngine.topGroups(from: groups, by: \.cpuPercent, limit: 10)

    #expect(top.map(\.name) == ["Apple", "Zebra"])
  }

  @Test("Equal-valued groups with the same name break ties by groupKey")
  func tieBreakingByGroupKey() {
    let groups = [
      appGroup(key: "pid:300", name: "node", cpuPercent: 5),
      appGroup(key: "pid:100", name: "node", cpuPercent: 5),
      appGroup(key: "pid:200", name: "node", cpuPercent: 5),
    ]

    let top = GroupingEngine.topGroups(from: groups, by: \.cpuPercent, limit: 10)
    #expect(top.map(\.groupKey) == ["pid:100", "pid:200", "pid:300"])
  }

  @Test("AppGroup.sortedChildren orders by the requested metric with a PID tiebreaker")
  func sortedChildrenByMetric() {
    let children = [
      measurement(pid: 20, parentPID: 1, name: "high-mem", cpuPercent: 1, memoryBytes: 500),
      measurement(pid: 10, parentPID: 1, name: "high-cpu", cpuPercent: 9, memoryBytes: 100),
      measurement(pid: 30, parentPID: 1, name: "tied", cpuPercent: 1, memoryBytes: 500),
    ]
    let group = AppGroup(
      groupKey: "com.example.App", name: "App", bundleIdentifier: "com.example.App",
      representativePID: 10, cpuPercent: 11, memoryBytes: 1100, children: children)

    #expect(group.sortedChildren(by: .cpu).map(\.snapshot.pid) == [10, 20, 30])
    #expect(group.sortedChildren(by: .memory).map(\.snapshot.pid) == [20, 30, 10])
  }

  @Test("Top-N selection respects the limit even with more groups available")
  func topGroupsRespectsLimit() {
    let groups = (0..<20).map { index in
      appGroup(key: "pid:\(index)", name: "App\(index)", cpuPercent: Double(index))
    }

    let top = GroupingEngine.topGroups(from: groups, by: \.cpuPercent, limit: 10)

    #expect(top.count == 10)
    #expect(top.first?.name == "App19")
  }

  @Test("Groups without a metric reading are excluded from the top list")
  func topGroupsExcludesNilMetrics() {
    let groups = [
      appGroup(key: "com.example.Idle", name: "Idle", cpuPercent: 0),
      appGroup(key: "com.example.Unknown", name: "Unknown", cpuPercent: nil),
      appGroup(key: "com.example.Busy", name: "Busy", cpuPercent: 12),
    ]

    let top = GroupingEngine.topGroups(from: groups, by: \.cpuPercent, limit: 10)

    #expect(top.map(\.name) == ["Busy", "Idle"])
  }

  @Test("A priming tick with no CPU readings yields an empty top list, not an alphabetical one")
  func primingTickYieldsEmptyTopList() {
    let groups = (0..<12).map { index in
      appGroup(key: "pid:\(index)", name: "App\(index)", cpuPercent: nil)
    }

    let top = GroupingEngine.topGroups(from: groups, by: \.cpuPercent, limit: 10)

    #expect(top.isEmpty)
  }

  @Test("Duplicate pids are deduplicated without crashing or double-counting")
  func duplicatePIDsDeduplicated() throws {
    let measurements = [
      measurement(pid: 100, parentPID: 1, name: "node", cpuPercent: 12, memoryBytes: 500),
      measurement(pid: 100, parentPID: 1, name: "node", cpuPercent: 12, memoryBytes: 500),
    ]
    let groups = GroupingEngine.group(measurements: measurements, metadataByPID: [:])
    let node = try #require(groups.first)
    #expect(groups.count == 1)
    #expect(node.processCount == 1)
    #expect(node.cpuPercent == 12)
    #expect(node.memoryBytes == 500)
  }

  @Test("representativePID always belongs to children even when the matched app pid is absent")
  func representativePIDStaysInChildren() throws {
    let measurements = [
      measurement(pid: 400, parentPID: 1, name: "Safari Helper (Renderer)", cpuPercent: 1, memoryBytes: 40),
    ]
    let metadata: [Int32: AppMetadata] = [
      401: AppMetadata(pid: 401, bundleIdentifier: "com.apple.Safari", name: "Safari")
    ]
    let safari = try #require(
      GroupingEngine.group(measurements: measurements, metadataByPID: metadata).first)
    #expect(safari.children.contains { $0.snapshot.pid == safari.representativePID })
    #expect(safari.representativePID == 400)
  }

  @Test("Duplicate localized app names resolve deterministically to the lowest pid")
  func helperNameMatchIsDeterministic() throws {
    let measurements = [
      measurement(pid: 500, parentPID: 1, name: "Notes Helper", cpuPercent: 1, memoryBytes: 10),
    ]
    let metadata: [Int32: AppMetadata] = [
      200: AppMetadata(pid: 200, bundleIdentifier: "com.example.second", name: "Notes"),
      100: AppMetadata(pid: 100, bundleIdentifier: "com.example.first", name: "Notes"),
      300: AppMetadata(pid: 300, bundleIdentifier: "com.example.third", name: "Notes"),
    ]
    for _ in 0..<10 {
      let group = try #require(
        GroupingEngine.group(measurements: measurements, metadataByPID: metadata).first)
      #expect(group.groupKey == "com.example.first")
    }
  }

  @Test("Multi-instance bundled apps and orphaned helper groups expose all top-level termination targets")
  func terminationTargetsCoverMultipleInstancesAndOrphans() throws {
    let measurements = [
      measurement(pid: 200, parentPID: 1, name: "MyApp", cpuPercent: 1, memoryBytes: 10),
      measurement(pid: 100, parentPID: 1, name: "MyApp", cpuPercent: 1, memoryBytes: 10),
      measurement(pid: 101, parentPID: 100, name: "MyApp Helper", cpuPercent: 2, memoryBytes: 10),
      measurement(pid: 600, parentPID: 1, name: "Ghost Helper", cpuPercent: 1, memoryBytes: 10),
      measurement(pid: 601, parentPID: 1, name: "Ghost Helper", cpuPercent: 1, memoryBytes: 10),
    ]
    let metadata: [Int32: AppMetadata] = [
      100: AppMetadata(pid: 100, bundleIdentifier: "com.example.MyApp", name: "MyApp"),
      200: AppMetadata(pid: 200, bundleIdentifier: "com.example.MyApp", name: "MyApp"),
      101: AppMetadata(pid: 101, bundleIdentifier: "com.example.MyApp.helper", name: "MyApp Helper"),
    ]
    let groups = GroupingEngine.group(measurements: measurements, metadataByPID: metadata)
    let app = try #require(groups.first { $0.groupKey == "com.example.MyApp" })
    #expect(app.representativePID == 100)
    #expect(app.terminationTargetPIDs == [100, 200])

    let orphan = try #require(groups.first { $0.groupKey == "name:Ghost" })
    #expect(orphan.terminationTargetPIDs == [600, 601])
  }

  @Test("Truncated 16-byte helper names still match their running apps")
  func truncatedHelperNamesMatch() {
    let measurements = [
      measurement(pid: 700, parentPID: 1, name: "Google Chrome He", cpuPercent: 1, memoryBytes: 10),
      measurement(pid: 701, parentPID: 1, name: "Visual Studio Co", cpuPercent: 1, memoryBytes: 10),
    ]
    let metadata: [Int32: AppMetadata] = [
      10: AppMetadata(pid: 10, bundleIdentifier: "com.google.Chrome", name: "Google Chrome"),
      20: AppMetadata(pid: 20, bundleIdentifier: "com.microsoft.VSCode", name: "Visual Studio Code"),
    ]
    let groups = GroupingEngine.group(measurements: measurements, metadataByPID: metadata)
    #expect(groups.first { $0.children.contains { $0.snapshot.pid == 700 } }?.groupKey == "com.google.Chrome")
    #expect(groups.first { $0.children.contains { $0.snapshot.pid == 701 } }?.groupKey == "com.microsoft.VSCode")
  }

  @Test("Bare ' Helper' and mid-word ' HelperApp' are not stripped")
  func helperSuffixBoundaryChecked() {
    let measurements = [
      measurement(pid: 800, parentPID: 1, name: " Helper", cpuPercent: 1, memoryBytes: 10),
      measurement(pid: 801, parentPID: 1, name: "My HelperApp", cpuPercent: 1, memoryBytes: 10),
    ]
    let groups = GroupingEngine.group(measurements: measurements, metadataByPID: [:])
    #expect(groups.map(\.groupKey) == ["pid:800", "pid:801"])
    #expect(groups.map(\.name) == [" Helper", "My HelperApp"])
  }
}

private func measurement(
  pid: Int32,
  parentPID: Int32,
  name: String,
  cpuPercent: Double?,
  memoryBytes: UInt64
) -> ProcessMeasurement {
  ProcessMeasurement(
    snapshot: ProcessSnapshot(
      pid: pid,
      parentPID: parentPID,
      userID: 501,
      name: name,
      startIdentity: "\(pid):0",
      cpuTimeTicks: 0,
      memoryBytes: memoryBytes
    ),
    cpuPercent: cpuPercent
  )
}

private func appGroup(key: String, name: String, cpuPercent: Double?) -> AppGroup {
  AppGroup(
    groupKey: key,
    name: name,
    bundleIdentifier: key,
    representativePID: 1,
    cpuPercent: cpuPercent,
    memoryBytes: 0,
    children: []
  )
}
