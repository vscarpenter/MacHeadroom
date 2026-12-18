import Foundation

/// Pure parser for net.inet.{tcp,udp}.pcblist_n buffers. No syscalls, no
/// logging: nil means "this buffer cannot be trusted" and the caller
/// decides what to do about it. Records are self-framing (xgn_len /
/// xgn_kind) and 8-byte aligned; unknown kinds are skipped so appended
/// record types in a future macOS do not break the walk. A recognized
/// record SHORTER than our copied struct is layout drift — the whole
/// table is rejected rather than risk misread pids.
enum PortTableParser {
  static func listeningSockets(tcpTable: Data?, udpTable: Data?) -> [SocketRecord]? {
    guard
      let tcpTable, let udpTable,
      let tcp = parse(table: tcpTable, transport: .tcp),
      let udp = parse(table: udpTable, transport: .udp)
    else { return nil }
    var seen = Set<SocketRecord>()
    return (tcp + udp).filter { seen.insert($0).inserted }
  }

  /// One socket's records as they stream past. The kernel emits each
  /// entry as INPCB, SOCKET, rcv/snd bufs, stats, then TCPCB for TCP
  /// (xnu get_pcblist_n), so INPCB is the entry boundary and the pids
  /// arrive after the ports.
  private struct PendingEntry {
    var localPort: UInt16
    var foreignPort: UInt16
    var pid: Int32?
    var effectivePid: Int32?
    var tcpState: Int32?
  }

  private static func parse(table: Data, transport: PortTransport) -> [SocketRecord]? {
    let genSize = MemoryLayout<mh_xinpgen>.size
    guard table.count >= genSize, let gen = load(mh_xinpgen.self, from: table, at: 0)
    else { return nil }
    let genLength = Int(gen.xig_len)
    var offset = roundUp8(genLength)
    guard genLength >= genSize, offset <= table.count else { return nil }

    var records: [SocketRecord] = []
    var pending: PendingEntry?
    var sawRecord = false
    var trailingGen: mh_xinpgen?

    while offset + MemoryLayout<mh_xgen_n>.size <= table.count {
      guard let header = load(mh_xgen_n.self, from: table, at: offset) else { return nil }
      let length = Int(header.xgn_len)
      guard length >= MemoryLayout<mh_xgen_n>.size,
        offset + length <= table.count
      else { return nil }

      let paddedEnd = offset + roundUp8(length)
      // The trailing xinpgen matches the opening header's length and sits at
      // the end of the buffer. Checking both prevents a shrunken record
      // mid-table from stopping the walk early and handles a future xinpgen
      // larger than 24 bytes.
      if length == genLength, offset + length == table.count || paddedEnd == table.count {
        guard let trailer = load(mh_xinpgen.self, from: table, at: offset) else { return nil }
        trailingGen = trailer
        break
      }

      sawRecord = true
      switch header.xgn_kind {
      case UInt32(MH_XSO_INPCB):
        guard length >= MemoryLayout<mh_xinpcb_n_prefix>.size,
          let inp = load(mh_xinpcb_n_prefix.self, from: table, at: offset)
        else { return nil }
        if let done = pending { append(done, transport: transport, to: &records) }
        pending = PendingEntry(
          localPort: UInt16(bigEndian: inp.inp_lport),
          foreignPort: UInt16(bigEndian: inp.inp_fport),
          pid: nil, effectivePid: nil, tcpState: nil)
      case UInt32(MH_XSO_SOCKET):
        guard length >= MemoryLayout<mh_xsocket_n>.size,
          let sock = load(mh_xsocket_n.self, from: table, at: offset)
        else { return nil }
        pending?.pid = sock.so_last_pid
        pending?.effectivePid = sock.so_e_pid
      case UInt32(MH_XSO_TCPCB):
        guard length >= MemoryLayout<mh_xtcpcb_n_prefix>.size,
          let tcp = load(mh_xtcpcb_n_prefix.self, from: table, at: offset)
        else { return nil }
        pending?.tcpState = tcp.t_state
      default:
        break
      }
      offset = paddedEnd
    }

    // A table without its trailing xinpgen was truncated at a record boundary
    // or left fewer than 8 bytes of the trailer.
    guard let trailingGen else { return nil }
    // Under redacted signing contexts (SANDBOX_NOTES.md, Sept 16, 2026) the
    // kernel returns only the opening and trailing headers while reporting
    // nonzero xig_count in both. Report unavailable rather than empty.
    // Note: xig_gen can legitimately advance across active traffic while xnu
    // emits a table (netstat does not abort on mismatch), so it is not checked.
    if !sawRecord && gen.xig_count > 0 && trailingGen.xig_count > 0 {
      return nil
    }

    if let done = pending { append(done, transport: transport, to: &records) }
    return records
  }

  private static func append(
    _ entry: PendingEntry, transport: PortTransport, to records: inout [SocketRecord]
  ) {
    // An entry without its SOCKET record (or pid <= 0, such as kernel_task)
    // has no user owner; never fabricate a pid. An lport of 0 is unbound.
    guard let pid = entry.pid, pid > 0, entry.localPort != 0 else { return }
    switch transport {
    case .tcp:
      guard entry.tcpState == MH_TCPS_LISTEN else { return }
    case .udp:
      guard entry.foreignPort == 0 else { return }
    }
    records.append(
      SocketRecord(
        transport: transport, portNumber: entry.localPort, pid: pid,
        effectivePid: entry.effectivePid ?? 0, tcpState: entry.tcpState))
  }

  private static func load<T>(_ type: T.Type, from data: Data, at offset: Int) -> T? {
    let size = MemoryLayout<T>.size
    guard offset >= 0, offset + size <= data.count else { return nil }
    return data.withUnsafeBytes { raw in
      raw.loadUnaligned(fromByteOffset: offset, as: T.self)
    }
  }

  private static func roundUp8(_ value: Int) -> Int {
    (value + 7) & ~7
  }
}
