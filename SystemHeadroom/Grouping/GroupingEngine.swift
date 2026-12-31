/// Consolidates a flat process list into per-application groups. Pure and
/// fixture-testable: no NSWorkspace or syscalls here, only the plain data
/// SamplerService and the live app-metadata lookup already produced.
///
/// Resolution order per process:
/// 1. Enclosing outer `.app` bundle matching a running app (collapses nested
///    helpers and XPC services like `Xcode Service.app` or `Chrome Helper.app`).
/// 2. Direct app metadata for a `.regular` app; non-regular helpers listed by
///    `NSWorkspace` walk ancestors first so child helpers (e.g. Electron `node`)
///    stay inside their launching app.
/// 3. Walk the parent chain to the nearest ancestor with app metadata or an
///    enclosing `.app` bundle.
/// 4. Strip a " Helper" suffix (preferring 31-char `fullName` over 16-char
///    `p_comm`) and match a running app by name, with 16-byte truncation fallback.
/// 5. Stand alone as a single-process group.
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
    let appByBundlePath = buildBundlePathIndex(from: sortedMetadata)

    var childrenByGroupKey: [String: [ProcessMeasurement]] = [:]
    var identityByGroupKey: [String: (name: String, bundleIdentifier: String?, pid: Int32)] = [:]
    var groupOrder: [String] = []

    for measurement in uniqueMeasurements {
      let identity = resolveIdentity(
        for: measurement.snapshot,
        snapshotsByPID: snapshotsByPID,
        metadataByPID: metadataByPID,
        sortedMetadata: sortedMetadata,
        appByBundlePath: appByBundlePath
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

  /// Returns the outermost `.app` bundle path enclosing `path`, or nil when
  /// `path` does not sit inside an `.app` bundle. For example,
  /// `/Applications/Xcode.app/Contents/.../Xcode Service.app/Contents/MacOS/Xcode Service`
  /// returns `/Applications/Xcode.app`.
  static func outermostAppBundlePath(for path: String) -> String? {
    let trimmed = normalizedPath(path)
    guard !trimmed.isEmpty else { return nil }
    var prefix = trimmed.hasPrefix("/") ? "" : nil
    for component in trimmed.split(separator: "/", omittingEmptySubsequences: true) {
      prefix = (prefix ?? "") + "/" + component
      if component.hasSuffix(".app"), component.count > 4 {
        return prefix
      }
    }
    return nil
  }

  private static func normalizedPath(_ path: String) -> String {
    var value = path
    while value.count > 1, value.hasSuffix("/") {
      value.removeLast()
    }
    return value
  }

  /// Indexes running apps by normalized `.app` bundle path. Prefers `.regular`
  /// apps over background helpers at the same path, then lowest PID.
  private static func buildBundlePathIndex(
    from sortedMetadata: [AppMetadata]
  ) -> [String: AppMetadata] {
    var index: [String: AppMetadata] = [:]
    for app in sortedMetadata {
      guard let rawPath = app.bundlePath else { continue }
      let path = normalizedPath(rawPath)
      guard !path.isEmpty else { continue }
      if let existing = index[path] {
        if !existing.isRegularApp, app.isRegularApp {
          index[path] = app
        }
      } else {
        index[path] = app
      }
    }
    return index
  }

  private static func enclosingApp(
    for snapshot: ProcessSnapshot,
    directMetadata: AppMetadata?,
    appByBundlePath: [String: AppMetadata]
  ) -> AppMetadata? {
    let candidatePaths = [snapshot.executablePath, directMetadata?.bundlePath].compactMap { $0 }
    for path in candidatePaths {
      guard let outer = outermostAppBundlePath(for: path),
        let owner = appByBundlePath[outer]
      else { continue }
      if let direct = directMetadata,
        let directPath = direct.bundlePath.map(normalizedPath),
        directPath == outer,
        direct.pid == owner.pid
      {
        return owner
      }
      if directMetadata == nil || directMetadata?.pid != owner.pid {
        return owner
      }
    }
    return nil
  }

  private static func resolveIdentity(
    for snapshot: ProcessSnapshot,
    snapshotsByPID: [Int32: ProcessSnapshot],
    metadataByPID: [Int32: AppMetadata],
    sortedMetadata: [AppMetadata],
    appByBundlePath: [String: AppMetadata]
  ) -> (key: String, name: String, bundleIdentifier: String?, pid: Int32) {
    let directMetadata = metadataByPID[snapshot.pid]

    if let owner = enclosingApp(
      for: snapshot, directMetadata: directMetadata, appByBundlePath: appByBundlePath)
    {
      return (groupKey(for: owner), owner.name, owner.bundleIdentifier, owner.pid)
    }

    if let metadata = directMetadata, metadata.isRegularApp {
      return (groupKey(for: metadata), metadata.name, metadata.bundleIdentifier, metadata.pid)
    }

    if let ancestorMetadata = resolveViaAncestry(
      from: snapshot,
      snapshotsByPID: snapshotsByPID,
      metadataByPID: metadataByPID,
      appByBundlePath: appByBundlePath)
    {
      return (
        groupKey(for: ancestorMetadata), ancestorMetadata.name, ancestorMetadata.bundleIdentifier,
        ancestorMetadata.pid
      )
    }

    if let metadata = directMetadata {
      return (groupKey(for: metadata), metadata.name, metadata.bundleIdentifier, metadata.pid)
    }

    let helperLookupName = snapshot.fullName ?? snapshot.name
    if let strippedName = strippingHelperSuffix(helperLookupName) {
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
    metadataByPID: [Int32: AppMetadata],
    appByBundlePath: [String: AppMetadata]
  ) -> AppMetadata? {
    var currentPID = snapshot.pid
    var visited: Set<Int32> = []
    var firstNonRegular: AppMetadata?

    while let current = snapshotsByPID[currentPID], !visited.contains(currentPID) {
      visited.insert(currentPID)
      let parentPID = current.parentPID
      let parentMetadata = metadataByPID[parentPID]
      if let parentSnapshot = snapshotsByPID[parentPID],
        let owner = enclosingApp(
          for: parentSnapshot, directMetadata: parentMetadata, appByBundlePath: appByBundlePath)
      {
        return owner
      }
      if let parentMetadata {
        if parentMetadata.isRegularApp {
          return parentMetadata
        }
        if firstNonRegular == nil {
          firstNonRegular = parentMetadata
        }
      }
      currentPID = parentPID
    }
    return firstNonRegular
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
