import Darwin
import Foundation
import IOKit
import os

enum DriveLocation: Sendable, Equatable {
  case `internal`
  case external
  case unknown
}

enum DriveMedium: Sendable, Equatable {
  case solidState
  case rotational
}

/// Everything the sampler read about one mounted volume, before any
/// filtering. Registry-derived fields are nil when the volume has no
/// IOMedia chain (a network mount) or a key was missing.
struct VolumeFacts: Sendable, Equatable {
  var mountPath: String
  var name: String
  var totalBytes: UInt64
  var availableBytes: UInt64
  /// The figure Finder shows: available plus purgeable space. Zero
  /// means unknown, which is every volume but the startup one.
  var importantAvailableBytes: UInt64
  var isLocal: Bool
  var isStartup: Bool
  var formatDescription: String?
  /// BSD name of the whole disk behind the volume, such as "disk0".
  var physicalDisk: String?
  var interconnect: String?
  var interconnectLocation: String?
  var mediumType: String?
  var counters: DiskCounters?
}

/// One drive row's worth of facts.
struct VolumeSnapshot: Sendable, Equatable, Identifiable {
  let mountPath: String
  let name: String
  let totalBytes: UInt64
  let freeBytes: UInt64
  let isStartup: Bool
  let location: DriveLocation
  let medium: DriveMedium?
  let interconnect: String?
  let formatDescription: String?
  let physicalDisk: String?

  var id: String { "volume:\(mountPath)" }

  /// Clamped: a read that races a large delete can report more free
  /// space than capacity.
  var usedBytes: UInt64 { totalBytes - min(freeBytes, totalBytes) }

  var usedFraction: Double {
    guard totalBytes > 0 else { return 0 }
    return Double(usedBytes) / Double(totalBytes)
  }
}

/// Decides which mounted volumes are drives and shapes them for
/// display. Pure and fixture-testable: VolumeSampler does the reads.
enum VolumeClassifier {
  /// Startup volume first, then names in Finder order. A network mount
  /// has no physical disk and a disk image sits on a virtual
  /// interconnect; neither is a drive. The startup volume always stays.
  static func snapshots(from facts: [VolumeFacts]) -> [VolumeSnapshot] {
    facts.filter(isDrive).map(snapshot).sorted { lhs, rhs in
      if lhs.isStartup != rhs.isStartup { return lhs.isStartup }
      let names = lhs.name.localizedStandardCompare(rhs.name)
      if names != .orderedSame { return names == .orderedAscending }
      return lhs.mountPath < rhs.mountPath
    }
  }

  /// Byte counters keyed by physical disk, for the kept volumes only.
  static func counters(from facts: [VolumeFacts]) -> [String: DiskCounters] {
    var counters: [String: DiskCounters] = [:]
    for volume in facts where isDrive(volume) {
      guard let disk = volume.physicalDisk, let reading = volume.counters,
        counters[disk] == nil
      else { continue }
      counters[disk] = reading
    }
    return counters
  }

  /// Estimates Finder's important-available capacity between paced slow reads
  /// without double-counting space macOS just purged from cache.
  static func estimatedImportantAvailableBytes(
    currentAvailable: UInt64,
    totalBytes: UInt64,
    baselineAvailable: UInt64,
    baselineImportant: UInt64
  ) -> UInt64 {
    let purgeable =
      baselineImportant > baselineAvailable ? baselineImportant - baselineAvailable : 0
    let estimate: UInt64
    if currentAvailable >= baselineAvailable {
      estimate = max(currentAvailable, baselineImportant)
    } else {
      let (sum, overflowed) = currentAvailable.addingReportingOverflow(purgeable)
      estimate = overflowed ? .max : sum
    }
    return min(estimate, totalBytes)
  }

  private static func isDrive(_ facts: VolumeFacts) -> Bool {
    guard facts.totalBytes > 0 else { return false }
    if facts.isStartup { return true }
    return facts.isLocal && facts.physicalDisk != nil
      && facts.interconnect != "Virtual Interface"
  }

  private static func snapshot(_ facts: VolumeFacts) -> VolumeSnapshot {
    VolumeSnapshot(
      mountPath: facts.mountPath,
      name: facts.name,
      totalBytes: facts.totalBytes,
      freeBytes: facts.importantAvailableBytes > 0
        ? facts.importantAvailableBytes : facts.availableBytes,
      isStartup: facts.isStartup,
      location: location(facts.interconnectLocation),
      medium: medium(facts.mediumType),
      interconnect: facts.interconnect,
      formatDescription: facts.formatDescription,
      physicalDisk: facts.physicalDisk)
  }

  private static func location(_ value: String?) -> DriveLocation {
    switch value {
    case "Internal": .internal
    case "External": .external
    default: .unknown
    }
  }

  private static func medium(_ value: String?) -> DriveMedium? {
    switch value {
    case "Solid State": .solidState
    case "Rotational": .rotational
    default: nil
    }
  }
}

/// Reads mounted volumes and the physical disk behind each. Capacity
/// comes from Foundation's volume values. The disk comes from walking
/// the registry from the volume's IOMedia up to its
/// IOBlockStorageDriver, which also holds the byte counters. Both are
/// open under the App Sandbox (Evidence/gpu-drives-spike/).
enum VolumeSampler {
  private static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "drives")

  /// Query locality first so `mountedVolumeURLs` does not prefetch capacity
  /// attributes on stale network mounts that `VolumeClassifier` discards anyway.
  private static let localityKeys: Set<URLResourceKey> = [
    .volumeIsLocalKey, .volumeIsRootFileSystemKey,
  ]

  private static let detailKeys: Set<URLResourceKey> = [
    .volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
    .volumeLocalizedFormatDescriptionKey,
  ]

  /// The per-tick read, under 1 ms. Hidden volumes are skipped: that
  /// drops Time Machine snapshot mounts and the system's own helper
  /// volumes. `importantAvailableBytes` is left at zero here; the
  /// caller fills it from the paced `spaceReading` baseline.
  static func sampleFacts() -> [VolumeFacts] {
    let urls =
      FileManager.default.mountedVolumeURLs(
        includingResourceValuesForKeys: Array(localityKeys), options: [.skipHiddenVolumes]) ?? []
    return urls.compactMap(facts(for:))
  }

  /// Reads plain available capacity alongside Finder's important-usage figure
  /// in one call. The important-usage read measured about 11 ms per call, so
  /// SamplerService paces this read. nil when unavailable or non-positive.
  static func spaceReading(forMountPath path: String) -> (available: UInt64, important: UInt64)? {
    do {
      let values = try URL(fileURLWithPath: path).resourceValues(forKeys: [
        .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
      ])
      guard let important = values.volumeAvailableCapacityForImportantUsage, important > 0,
        let available = values.volumeAvailableCapacity, available >= 0
      else { return nil }
      return (UInt64(available), UInt64(important))
    } catch {
      log.debug("purgeable space unreadable: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  /// Space the system can reclaim on demand: Finder's free-space figure
  /// minus plain available capacity. nil when the volume reports no
  /// important-usage figure (every volume but the startup one, as measured).
  static func purgeableBytes(forMountPath path: String) -> UInt64? {
    guard let reading = spaceReading(forMountPath: path) else { return nil }
    return reading.important > reading.available ? reading.important - reading.available : 0
  }

  private static func facts(for url: URL) -> VolumeFacts? {
    let locality: URLResourceValues
    let values: URLResourceValues
    do {
      locality = try url.resourceValues(forKeys: localityKeys)
      guard (locality.volumeIsLocal ?? false) || (locality.volumeIsRootFileSystem ?? false) else {
        return nil
      }
      values = try url.resourceValues(forKeys: detailKeys)
    } catch {
      // A volume can unmount between the listing and this read. The
      // row is simply absent this tick.
      log.debug("volume values unreadable: \(error.localizedDescription, privacy: .public)")
      return nil
    }

    var facts = VolumeFacts(
      mountPath: url.path,
      name: values.volumeName ?? url.lastPathComponent,
      totalBytes: UInt64(clamping: values.volumeTotalCapacity ?? 0),
      availableBytes: UInt64(clamping: values.volumeAvailableCapacity ?? 0),
      importantAvailableBytes: 0,
      isLocal: locality.volumeIsLocal ?? false,
      isStartup: locality.volumeIsRootFileSystem ?? false,
      formatDescription: values.volumeLocalizedFormatDescription)
    if let bsdName = bsdName(forMountPath: url.path) {
      attachDisk(bsdName: bsdName, to: &facts)
    }
    return facts
  }

  /// "/dev/disk3s1s1" becomes "disk3s1s1". A network mount's source is
  /// not a device node, so it has no BSD name.
  private static func bsdName(forMountPath path: String) -> String? {
    var info = statfs()
    guard statfs(path, &info) == 0 else { return nil }
    let source = withUnsafeBytes(of: &info.f_mntfromname) { raw in
      String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
    }
    let devicePrefix = "/dev/"
    guard source.hasPrefix(devicePrefix) else { return nil }
    return String(source.dropFirst(devicePrefix.count))
  }

  /// The key strings are the values of IOKit's storage constants
  /// (kIOPropertyProtocolCharacteristicsKey and friends), spelled out
  /// because Swift does not import those macros.
  private static func attachDisk(bsdName: String, to facts: inout VolumeFacts) {
    guard let matching = IOBSDNameMatching(kIOMainPortDefault, 0, bsdName) else { return }
    let media = IOServiceGetMatchingService(kIOMainPortDefault, matching)
    guard media != 0 else { return }
    defer { IOObjectRelease(media) }

    if let transport = IORegistry.searchParents("Protocol Characteristics", from: media)
      as? [String: Any]
    {
      facts.interconnect = transport["Physical Interconnect"] as? String
      facts.interconnectLocation = transport["Physical Interconnect Location"] as? String
    }
    if let device = IORegistry.searchParents("Device Characteristics", from: media)
      as? [String: Any]
    {
      facts.mediumType = device["Medium Type"] as? String
    }

    let disk = IORegistry.withFirstAncestor(of: media, conformingTo: "IOBlockStorageDriver") {
      driver -> (name: String?, counters: DiskCounters?) in
      let statistics = IORegistry.property("Statistics", of: driver) as? [String: Any]
      let read = unsignedBytes(statistics?["Bytes (Read)"])
      let written = unsignedBytes(statistics?["Bytes (Write)"])
      var counters: DiskCounters?
      if let read, let written {
        counters = DiskCounters(readBytes: read, writeBytes: written)
      }
      return (IORegistry.wholeDiskBSDName(from: driver), counters)
    }
    facts.physicalDisk = disk?.name
    facts.counters = disk?.counters
  }

  private static func unsignedBytes(_ value: Any?) -> UInt64? {
    guard let number = value as? NSNumber,
      CFGetTypeID(number) != CFBooleanGetTypeID()
    else { return nil }
    let raw = number.doubleValue
    guard raw.isFinite, raw >= 0 else { return nil }
    let typeChar = number.objCType.pointee
    if typeChar == CChar(UInt8(ascii: "f")) || typeChar == CChar(UInt8(ascii: "d")) {
      guard raw < 0x1p64 else { return nil }
    }
    return number.uint64Value
  }
}
