import AppKit

/// Opening a secondary window (Settings, About, History) from an `LSUIElement`
/// menu bar app requires explicit cross-app activation and active-Space
/// collection behavior. On macOS 14+, cooperative `NSApp.activate()` can be
/// ignored when invoked during menu or non-activating panel dismissal while
/// another regular app is frontmost, leaving About or Settings buried behind
/// Chrome/Xcode or stranded on another Space.
///
/// `present(window:)` moves the window onto the active Space, deminiaturizes
/// if needed, activates with `ignoringOtherApps: true`, orders it frontmost,
/// and performs a single next-runloop re-raise pass so late menu teardown can
/// never steal focus back.
@MainActor
enum SettingsWindowPresenter {
  static func present(
    open: () -> Void,
    activate: () -> Void = { NSApp?.activate(ignoringOtherApps: true) }
  ) {
    open()
    activate()
  }

  static func present(window: NSWindow) {
    window.collectionBehavior.insert(.moveToActiveSpace)
    if window.isMiniaturized {
      window.deminiaturize(nil)
    }
    NSApp?.activate(ignoringOtherApps: true)
    window.orderFrontRegardless()
    window.makeKeyAndOrderFront(nil)

    DispatchQueue.main.async { [weak window] in
      guard let window, window.isVisible else { return }
      NSApp?.activate(ignoringOtherApps: true)
      window.orderFrontRegardless()
      window.makeKeyAndOrderFront(nil)
    }
  }
}
