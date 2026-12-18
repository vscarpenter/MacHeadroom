/// Pure machine-wide CPU percent math. Host ticks are already ratios of one
/// another, so unlike per-process CPU this never needs a mach timebase
/// conversion against wall time.
enum HostCPUDelta {
  static func percent(previous: HostCPUTicks?, current: HostCPUTicks) -> Double? {
    guard let previous else { return nil }

    // Subtract each independent 32-bit counter with wrapping arithmetic before
    // widening to UInt64: `idle` wraps every ~15–35 days on 14–32-core Macs.
    let deltaUser = UInt64(current.user &- previous.user)
    let deltaSystem = UInt64(current.system &- previous.system)
    let deltaIdle = UInt64(current.idle &- previous.idle)
    let deltaNice = UInt64(current.nice &- previous.nice)

    let deltaBusy = deltaUser + deltaSystem + deltaNice
    let deltaTotal = deltaBusy + deltaIdle
    guard deltaTotal > 0 else { return nil }

    return (Double(deltaBusy) / Double(deltaTotal)) * 100
  }
}
