/// Consolidates a flat process list into per-application groups. Pure and
/// fixture-testable: no NSWorkspace or syscalls here, only the plain data
/// SamplerService and the live app-metadata lookup already produced.
///
/// Resolution order per process:
/// 1. Direct app metadata for this pid.
/// 2. Walk the parent chain to the nearest ancestor with app metadata.
/// 3. Strip a " Helper" suffix and match a currently running app by name.
/// 4. Stand alone as a single-process group.
enum GroupingEngine {
  private static let maxCommandBytes = 16

  static func group(
    measurements: [ProcessMeasurement],
    metadataByPID: [Int32: AppMetadata]
  ) -> [AppGroup] {
    var seenPIDs: Set<Int32> = []
    let uniqueMeasurements = measurements.filter { seenPIDs.insert($0.snapshot.pid).inserted }
    let snapshotsByPID = Dictionary(
      uniqueMeasurements.map { ($0.snapshot.pid, $0.snapshot) },
      uniquingKeysWith: { first, _ in first }
    )
    let sortedMetadata = metadataByPID.values.sorted { $0.pid < $1.pid }

    var childrenByGroupKey: [String: [ProcessMeasurement]] = [:]
    var identityByGroupKey: [String: (name: String, bundleIdentifier: String?, pid: Int32)] = [:]
    var groupOrder: [String] = []

    for measurement in uniqueMeasurements {
      let identity = resolveIdentity(
        for: measurement.snapshot,
        snapshotsByPID: snapshotsByPID,
        metadataByPID: metadataByPID,
        sortedMetadata: sortedMetadata
      )
      if childrenByGroupKey[identity.key] == nil {
        groupOrder.append(identity.key)
        identityByGroupKey[identity.key] = (identity.name, identity.bundleIdentifier, identity.pid)
      }
      childrenByGroupKey[identity.key, default: []].append(measurement)
    }

    return groupOrder.compactMap { key -> AppGroup? in
      guard
        let identity = identityByGroupKey[key],
        let children = childrenByGroupKey[key],
        !children.isEmpty
      else {
        return nil
      }
      let sortedChildren = children.sorted { lhs, rhs in
        let lhsCPU = lhs.cpuPercent ?? -1
        let rhsCPU = rhs.cpuPercent ?? -1
        if lhsCPU != rhsCPU { return lhsCPU > rhsCPU }
        return lhs.snapshot.pid < rhs.snapshot.pid
      }
      let childPIDs = Set(sortedChildren.map(\.snapshot.pid))
      let matchingAppPIDs: [Int32]
      if let bundleID = identity.bundleIdentifier {
        matchingAppPIDs = sortedChildren
          .map(\.snapshot.pid)
          .filter { metadataByPID[$0]?.bundleIdentifier == bundleID }
          .sorted()
      } else {
        matchingAppPIDs = []
      }
      // Keep representativePID inside `children` so ProcessTerminator always
      // has a captured startIdentity to revalidate before terminating.
      let representativePID: Int32
      if let firstAppPID = matchingAppPIDs.first {
        representativePID = firstAppPID
      } else if childPIDs.contains(identity.pid) {
        representativePID = identity.pid
      } else {
        representativePID = sortedChildren[0].snapshot.pid
      }
      let terminationTargetPIDs: [Int32]
      if matchingAppPIDs.count > 1 {
        terminationTargetPIDs = matchingAppPIDs
      } else if identity.bundleIdentifier == nil, key.hasPrefix("name:"), sortedChildren.count > 1 {
        terminationTargetPIDs = sortedChildren.map(\.snapshot.pid).sorted()
      } else {
        terminationTargetPIDs = []
      }
      let cpuPercent = summedCPUPercent(of: sortedChildren)
      let memoryBytes = sortedChildren.reduce(UInt64(0)) { $0 + $1.snapshot.memoryBytes }

      return AppGroup(
        groupKey: key,
        name: identity.name,
        bundleIdentifier: identity.bundleIdentifier,
        representativePID: representativePID,
        cpuPercent: cpuPercent,
        memoryBytes: memoryBytes,
        children: sortedChildren,
        terminationTargetPIDs: terminationTargetPIDs
      )
    }
  }

  /// Deterministic top-N ordering: primary metric descending, then name
  /// ascending so equal-valued groups never reorder from run to run.
  /// Groups with no reading yet are excluded, not ranked: a nil metric is
  /// unknown, not zero, and ranking unknowns once filled the CPU list with
  /// an alphabetical placeholder top-10 on the priming tick.
  static func topGroups(
    from groups: [AppGroup],
    by metric: (AppGroup) -> Double?,
    limit: Int
  ) -> [AppGroup] {
    groups
      .compactMap { group in metric(group).map { (group: group, value: $0) } }
      .sorted { lhs, rhs in
        if lhs.value != rhs.value {
          return lhs.value > rhs.value
        }
        let comparison = lhs.group.name.localizedStandardCompare(rhs.group.name)
        if comparison != .orderedSame {
          return comparison == .orderedAscending
        }
        return lhs.group.groupKey < rhs.group.groupKey
      }
      .prefix(limit)
      .map(\.group)
  }

  private static func summedCPUPercent(of measurements: [ProcessMeasurement]) -> Double? {
    let values = measurements.compactMap(\.cpuPercent)
    guard !values.isEmpty else { return nil }
    return values.reduce(0, +)
  }

  private static func resolveIdentity(
    for snapshot: ProcessSnapshot,
    snapshotsByPID: [Int32: ProcessSnapshot],
    metadataByPID: [Int32: AppMetadata],
    sortedMetadata: [AppMetadata]
  ) -> (key: String, name: String, bundleIdentifier: String?, pid: Int32) {
    if let metadata = metadataByPID[snapshot.pid] {
      return (groupKey(for: metadata), metadata.name, metadata.bundleIdentifier, metadata.pid)
    }

    if let ancestorMetadata = resolveViaAncestry(from: snapshot, snapshotsByPID: snapshotsByPID, metadataByPID: metadataByPID) {
      return (
        groupKey(for: ancestorMetadata), ancestorMetadata.name, ancestorMetadata.bundleIdentifier,
        ancestorMetadata.pid
      )
    }

    if let strippedName = strippingHelperSuffix(snapshot.name) {
      if let match = sortedMetadata.first(where: { $0.name == strippedName }) {
        return (groupKey(for: match), match.name, match.bundleIdentifier, match.pid)
      }
      return ("name:\(strippedName)", strippedName, nil, snapshot.pid)
    }

    if let match = sortedMetadata.first(where: {
      matchesTruncatedHelper(commandName: snapshot.name, appName: $0.name)
    }) {
      return (groupKey(for: match), match.name, match.bundleIdentifier, match.pid)
    }

    return ("pid:\(snapshot.pid)", snapshot.name, nil, snapshot.pid)
  }

  private static func resolveViaAncestry(
    from snapshot: ProcessSnapshot,
    snapshotsByPID: [Int32: ProcessSnapshot],
    metadataByPID: [Int32: AppMetadata]
  ) -> AppMetadata? {
    var currentPID = snapshot.pid
    var visited: Set<Int32> = []

    while let current = snapshotsByPID[currentPID], !visited.contains(currentPID) {
      visited.insert(currentPID)
      let parentPID = current.parentPID
      if let parentMetadata = metadataByPID[parentPID] {
        return parentMetadata
      }
      currentPID = parentPID
    }
    return nil
  }

  private static func groupKey(for metadata: AppMetadata) -> String {
    metadata.bundleIdentifier ?? "pid:\(metadata.pid)"
  }

  private static func strippingHelperSuffix(_ name: String) -> String? {
    guard let range = name.range(of: " Helper") else { return nil }
    // Require end-of-string or a non-alphanumeric boundary (such as " (" in
    // "Safari Helper (Renderer)") so names like "My HelperApp" are not split.
    if range.upperBound < name.endIndex {
      let next = name[range.upperBound]
      guard !next.isLetter, !next.isNumber else { return nil }
    }
    let prefix = name[..<range.lowerBound]
    guard !prefix.isEmpty else { return nil }
    return String(prefix)
  }

  /// Matches an orphaned helper whose `" Helper"` suffix was clipped by
  /// `kinfo_proc.p_comm`'s 16-byte limit (for example, `"Google Chrome He"`
  /// or `"Visual Studio Co"`).
  private static func matchesTruncatedHelper(commandName: String, appName: String) -> Bool {
    guard commandName.utf8.count >= maxCommandBytes, !appName.isEmpty else { return false }
    let helper = "\(appName) Helper"
    guard helper.utf8.count > maxCommandBytes else { return false }
    let truncated = String(decoding: helper.utf8.prefix(maxCommandBytes), as: UTF8.self)
    return commandName == truncated
  }
}
