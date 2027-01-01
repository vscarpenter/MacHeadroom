import Foundation

#if DIRECT_EDITION
  import AppKit
  import Observation
  import Sparkle
  import os
#endif

/// Sparkle exists only in the Direct binary. Termination could stay
/// runtime-gated because the sandbox enforces the difference; an updater
/// cannot — Sparkle symbols inside a Mac App Store submission are an App
/// Review flag — so this is the project's one deliberate compile-time fork,
/// contained to the DIRECT_EDITION condition set by Direct.xcconfig.
@MainActor
protocol UpdaterClient {
  var canCheckForUpdates: Bool { get }
  var hasPendingUpdate: Bool { get }
  func checkForUpdates()
}

extension UpdaterClient {
  var hasPendingUpdate: Bool { false }
}

/// A pure, test-pinned gate that keeps update UI out of the sandboxed App Store build.
enum UpdaterPresentation {
  static func isVisible(capability: TerminationCapability, hasUpdater: Bool) -> Bool {
    capability == .available && hasUpdater
  }
}

#if DIRECT_EDITION
  /// Supports Sparkle 2's gentle scheduled update reminders so a dockless
  /// menu bar app does not steal focus unexpectedly when an update lands in
  /// the background. Retained strongly by `SparkleUpdaterClient`.
  private final class SparkleUserDriverDelegate: NSObject, SPUStandardUserDriverDelegate,
    @unchecked Sendable
  {
    private let onPendingUpdateChange = OSAllocatedUnfairLock<(@Sendable (Bool) -> Void)?>(
      initialState: nil)

    func setPendingUpdateHandler(_ handler: (@Sendable (Bool) -> Void)?) {
      onPendingUpdateChange.withLock { $0 = handler }
    }

    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(
      _ update: SUAppcastItem,
      andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
      immediateFocus
    }

    func standardUserDriverWillHandleShowingUpdate(
      _ handleShowingUpdate: Bool,
      forUpdate update: SUAppcastItem,
      state: SPUUserUpdateState
    ) {
      notify(!handleShowingUpdate)
    }

    func standardUserDriverWillFinishUpdateSession() {
      notify(false)
    }

    private func notify(_ isPending: Bool) {
      let handler = onPendingUpdateChange.withLock { $0 }
      handler?(isPending)
    }
  }

  @MainActor
  @Observable
  final class SparkleUpdaterClient: UpdaterClient {
    @ObservationIgnored private let userDriverDelegate: SparkleUserDriverDelegate
    @ObservationIgnored private let controller: SPUStandardUpdaterController
    @ObservationIgnored private var canCheckObservation: NSKeyValueObservation?
    private(set) var canCheckForUpdates = false
    private(set) var hasPendingUpdate = false

    init() {
      let delegate = SparkleUserDriverDelegate()
      self.userDriverDelegate = delegate
      self.controller = SPUStandardUpdaterController(
        startingUpdater: true,
        updaterDelegate: nil,
        userDriverDelegate: delegate
      )
      self.canCheckForUpdates = controller.updater.canCheckForUpdates
      delegate.setPendingUpdateHandler { [weak self] isPending in
        Task { @MainActor [weak self] in
          self?.hasPendingUpdate = isPending
        }
      }
      self.canCheckObservation = controller.updater.observe(
        \.canCheckForUpdates, options: [.new]
      ) { [weak self] _, change in
        guard let canCheck = change.newValue else { return }
        Task { @MainActor [weak self] in
          self?.canCheckForUpdates = canCheck
        }
      }
    }

    func checkForUpdates() {
      NSApp?.activate(ignoringOtherApps: true)
      controller.checkForUpdates(nil)
    }
  }

  @MainActor
  func makeUpdaterClient() -> UpdaterClient? {
    SparkleUpdaterClient()
  }
#else
  @MainActor
  func makeUpdaterClient() -> UpdaterClient? {
    nil
  }
#endif

/// One updater for the app's lifetime; Sparkle's controller schedules
/// background checks from init, so it must not be recreated per view.
@MainActor
enum UpdaterProvider {
  static let shared: UpdaterClient? = makeUpdaterClient()

  /// `shared` is a lazy static, and its only reader is the About tab, so
  /// Sparkle's controller — which schedules its background checks from init
  /// — was never constructed until the user opened Settings → About. A
  /// Direct build measured 105 seconds with zero requests to its feed, while
  /// Help promises the edition "keeps itself up to date with built-in update
  /// checks". Launch calls this to start them. The App Store flavor has no
  /// updater to construct, so it stays a no-op there.
  @discardableResult
  static func startBackgroundChecks() -> Bool {
    shared != nil
  }
}
