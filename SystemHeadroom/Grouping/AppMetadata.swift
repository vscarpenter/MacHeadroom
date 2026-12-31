/// Plain data the grouping engine needs about a running application. The
/// live NSWorkspace/NSRunningApplication lookup happens above this layer so
/// the engine itself stays pure and fixture-testable.
struct AppMetadata: Sendable, Equatable {
  let pid: Int32
  let bundleIdentifier: String?
  let name: String
  /// Normalized path to the `.app` bundle (from `NSRunningApplication.bundleURL?.path`).
  var bundlePath: String? = nil
  /// True when `activationPolicy == .regular`. Background/prohibited helpers
  /// listed by `NSWorkspace` defer to an enclosing `.app` or regular ancestor
  /// before standing alone.
  var isRegularApp: Bool = true
}
