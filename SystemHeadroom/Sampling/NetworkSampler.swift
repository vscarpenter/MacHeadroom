import Darwin
import Foundation

/// Cumulative 64-bit byte counters for a single BSD network interface.
struct NetworkInterfaceCounters: Sendable, Equatable {
  let name: String
  let flags: UInt32
  let bytesIn: UInt64
  let bytesOut: UInt64
}

/// Live aggregate download and upload throughput across active physical
/// interfaces over one sampling window.
struct NetworkThroughput: Sendable, Equatable {
  let downloadBytesPerSecond: Double
  let uploadBytesPerSecond: Double
  /// Active physical interface names (e.g., `["en0"]`), sorted deterministically.
  let activeInterfaces: [String]
}

/// Pure classifier selecting physical interfaces so VPN tunnels (`utun*`),
/// AirDrop/AWDL (`awdl*`, `llw*`), VM bridges (`vmenet*`, `bridge*`), and
/// loopback (`lo0`) never double-count traffic already counted on `en*`.
enum NetworkInterfaceClassifier {
  static func isPhysicalActive(_ iface: NetworkInterfaceCounters) -> Bool {
    let up = (iface.flags & UInt32(IFF_UP)) != 0
    let running = (iface.flags & UInt32(IFF_RUNNING)) != 0
    let loopback = (iface.flags & UInt32(IFF_LOOPBACK)) != 0
    guard up, running, !loopback else { return false }
    return isPhysicalEthernetName(iface.name)
  }

  /// Matches `en0`, `en1`, `en12`, etc. (`en` followed strictly by ASCII digits).
  static func isPhysicalEthernetName(_ name: String) -> Bool {
    guard name.hasPrefix("en"), name.count >= 3 else { return false }
    return name.dropFirst(2).allSatisfy { $0.isASCII && $0.isNumber }
  }

  static func physicalByName(
    from interfaces: [NetworkInterfaceCounters]
  ) -> [String: NetworkInterfaceCounters] {
    var result: [String: NetworkInterfaceCounters] = [:]
    for iface in interfaces where isPhysicalActive(iface) {
      result[iface.name] = iface
    }
    return result
  }
}

/// Pure delta computation from two consecutive 64-bit interface counter tables.
enum NetworkDelta {
  static func throughput(
    previous: [String: NetworkInterfaceCounters],
    current: [String: NetworkInterfaceCounters],
    wallTimeNanoseconds: UInt64
  ) -> NetworkThroughput? {
    guard wallTimeNanoseconds > 0 else { return nil }
    let seconds = Double(wallTimeNanoseconds) / 1_000_000_000
    guard seconds.isFinite, seconds > 0 else { return nil }

    var matched = 0
    var deltaIn: UInt64 = 0
    var deltaOut: UInt64 = 0
    var busyInterfaces: [String] = []
    var nonZeroInterfaces: [String] = []

    for name in current.keys.sorted() {
      guard let cur = current[name], let prev = previous[name] else { continue }
      matched += 1
      // Drop counter resets cleanly (e.g., interface down/up across sleep).
      let inDiff = cur.bytesIn >= prev.bytesIn ? cur.bytesIn - prev.bytesIn : 0
      let outDiff = cur.bytesOut >= prev.bytesOut ? cur.bytesOut - prev.bytesOut : 0
      deltaIn &+= inDiff
      deltaOut &+= outDiff
      if inDiff > 0 || outDiff > 0 {
        busyInterfaces.append(name)
      }
      if cur.bytesIn > 0 || cur.bytesOut > 0 {
        nonZeroInterfaces.append(name)
      }
    }

    guard matched > 0 else { return nil }
    let active = !busyInterfaces.isEmpty ? busyInterfaces : nonZeroInterfaces
    return NetworkThroughput(
      downloadBytesPerSecond: Double(deltaIn) / seconds,
      uploadBytesPerSecond: Double(deltaOut) / seconds,
      activeInterfaces: active
    )
  }
}

/// Live reader for 64-bit physical interface counters (`NET_RT_IFLIST2`).
enum NetworkSampler {
  private static let maxInterfaces = 128

  static func sampleCounters() -> [String: NetworkInterfaceCounters] {
    var buffer = [HeadroomInterfaceCounter](
      repeating: HeadroomInterfaceCounter(), count: maxInterfaces)
    let count = buffer.withUnsafeMutableBufferPointer { pointer in
      HeadroomReadNetworkInterfaceCounters(pointer.baseAddress, Int32(pointer.count))
    }
    guard count > 0 else { return [:] }
    let all = buffer.prefix(Int(count)).map { raw -> NetworkInterfaceCounters in
      let name = withUnsafeBytes(of: raw.name) { bytes in
        String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
      }
      return NetworkInterfaceCounters(
        name: name,
        flags: raw.flags,
        bytesIn: raw.bytesIn,
        bytesOut: raw.bytesOut
      )
    }
    return NetworkInterfaceClassifier.physicalByName(from: all)
  }
}
