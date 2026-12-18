import AppKit
import Foundation

/// Keeps a single System Headroom instance alive: each new instance broadcasts
/// a takeover notice, and any instance hearing a notice from a different
/// sender quits, so the newest launch always wins. LaunchServices already
/// blocks double-launches from Finder and `open`; this covers what it
/// doesn't, like direct executions and Xcode debug runs. Distributed
/// notifications work inside App Sandbox, unlike terminating another app.
@MainActor
final class SingleInstanceGuard {
  static let takeoverNotification = Notification.Name(
    "com.vinnycarpenter.SystemHeadroom.instance-takeover")

  private let notificationName: Notification.Name
  private let ownIdentifier: String
  private let terminate: @MainActor () -> Void
  private var observer: NSObjectProtocol?

  /// Encodes a shared monotonic launch timestamp plus a UUID so two instances
  /// launched at the same instant break ties deterministically instead of
  /// both terminating.
  nonisolated static func makeIdentifier(
    timestampNanoseconds: UInt64 = DispatchTime.now().uptimeNanoseconds,
    token: String = UUID().uuidString
  ) -> String {
    "\(timestampNanoseconds):\(token)"
  }

  /// Returns true when this instance should yield to `senderIdentifier`.
  /// Timestamped identifiers compare `(timestamp, token)` so the newer launch
  /// wins even under simultaneous delivery; unstructured identifiers fall back
  /// to yielding to any distinct sender (preserving compatibility with older
  /// PID-only builds and legacy test fixtures).
  nonisolated static func shouldYield(ownIdentifier: String, senderIdentifier: String) -> Bool {
    guard senderIdentifier != ownIdentifier else { return false }
    if let own = parseIdentifier(ownIdentifier), let sender = parseIdentifier(senderIdentifier) {
      if sender.timestamp != own.timestamp {
        return sender.timestamp > own.timestamp
      }
      return sender.token > own.token
    }
    return true
  }

  private nonisolated static func parseIdentifier(
    _ value: String
  ) -> (timestamp: UInt64, token: String)? {
    guard let colon = value.firstIndex(of: ":"),
      let timestamp = UInt64(value[..<colon])
    else { return nil }
    let token = String(value[value.index(after: colon)...])
    guard !token.isEmpty else { return nil }
    return (timestamp, token)
  }

  /// Tests inject their own notification name so fixture notices never
  /// reach the host app's real guard, which would terminate the test host.
  init(
    notificationName: Notification.Name = SingleInstanceGuard.takeoverNotification,
    ownIdentifier: String = SingleInstanceGuard.makeIdentifier(),
    terminate: @escaping @MainActor () -> Void = { NSApp.terminate(nil) }
  ) {
    self.notificationName = notificationName
    self.ownIdentifier = ownIdentifier
    self.terminate = terminate
  }

  func activate() {
    guard observer == nil else { return }
    let center = DistributedNotificationCenter.default()
    let own = ownIdentifier
    let fire = terminate
    observer = center.addObserver(
      forName: notificationName, object: nil, queue: .main
    ) { notification in
      guard let sender = notification.object as? String,
        SingleInstanceGuard.shouldYield(ownIdentifier: own, senderIdentifier: sender)
      else {
        return
      }
      Task { @MainActor in fire() }
    }
    // Sandboxed distributed notifications cannot carry userInfo; the sender
    // identity travels in the object string instead.
    center.postNotificationName(
      notificationName, object: ownIdentifier, userInfo: nil,
      deliverImmediately: true)
  }

  /// The app itself never deactivates; the guard lives as long as the
  /// process. Tests deactivate so short-lived guards stop observing.
  func deactivate() {
    if let observer {
      DistributedNotificationCenter.default().removeObserver(observer)
    }
    observer = nil
  }
}
