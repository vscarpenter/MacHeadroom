import AppKit
import Observation
import SwiftUI

/// Non-activating borderless floating panel that acts as a standard menu bar
/// popover while unpinned and upgrades smoothly into an always-on-top,
/// draggable floating utility window when pinned.
private final class HeadroomPanel: NSPanel {
  var onCancel: (() -> Void)?

  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }

  override func cancelOperation(_ sender: Any?) {
    onCancel?()
  }
}

/// Transparent overlay on `NSStatusBarButton` that observes pointer entry
/// without intercepting clicks so hovering the menu bar glyph can refresh the
/// dynamic tooltip on demand.
private final class StatusButtonHoverView: NSView {
  var onHoverEnter: (() -> Void)?
  private var trackingArea: NSTrackingArea?

  override func hitTest(_ point: NSPoint) -> NSView? {
    nil
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let trackingArea {
      removeTrackingArea(trackingArea)
    }
    let area = NSTrackingArea(
      rect: .zero,
      options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
      owner: self,
      userInfo: nil)
    addTrackingArea(area)
    trackingArea = area
  }

  override func mouseEntered(with event: NSEvent) {
    onHoverEnter?()
  }
}

/// Clips the hosted SwiftUI popover content cleanly to macOS panel geometry
/// while keeping `PopoverView` itself unmodified for layout/visual tests.
private struct PopoverHostView: View {
  let store: MonitorStore

  var body: some View {
    PopoverView(store: store)
      .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
      .overlay {
        if !(store.isPinned && store.isCompactHUD) {
          RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
            .allowsHitTesting(false)
        }
      }
  }
}

/// Owns the Settings/About and Headroom History AppKit windows so they can be
/// brought reliably to the front across apps and Spaces via
/// `SettingsWindowPresenter.present(window:)`.
@MainActor
final class WindowCoordinator {
  private let store: MonitorStore
  private var settingsWindow: NSWindow?
  private var historyWindow: NSWindow?

  init(store: MonitorStore) {
    self.store = store
  }

  func openSettings(tab: SettingsTab = .general) {
    store.requestedSettingsTab = tab
    let window = makeOrReuseSettingsWindow()
    SettingsWindowPresenter.present(window: window)
  }

  func openHistory() {
    let window = makeOrReuseHistoryWindow()
    SettingsWindowPresenter.present(window: window)
  }

  private func makeOrReuseSettingsWindow() -> NSWindow {
    if let settingsWindow {
      return settingsWindow
    }
    let controller = NSHostingController(rootView: SettingsView(store: store))
    let window = NSWindow(contentViewController: controller)
    window.title = "System Headroom Settings"
    window.styleMask = [.titled, .closable, .miniaturizable]
    window.isReleasedWhenClosed = false
    window.center()
    window.setFrameAutosaveName("SystemHeadroomSettingsWindow")
    settingsWindow = window
    return window
  }

  private func makeOrReuseHistoryWindow() -> NSWindow {
    if let historyWindow {
      return historyWindow
    }
    let controller = NSHostingController(rootView: HistoryView(store: store))
    let window = NSWindow(contentViewController: controller)
    window.title = "Headroom History"
    window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
    window.setContentSize(NSSize(width: 760, height: 540))
    window.contentMinSize = NSSize(width: 640, height: 460)
    window.isReleasedWhenClosed = false
    window.center()
    window.setFrameAutosaveName("SystemHeadroomHistoryWindow")
    historyWindow = window
    return window
  }
}

/// Unified AppKit status bar controller replacing SwiftUI `MenuBarExtra`.
/// Owns the `NSStatusItem`, dynamic hover tooltip, right-click quick menu,
/// pinnable `HeadroomPanel`, Compact HUD sizing, keyboard shortcuts, global
/// Carbon hotkey, and Settings/History window fronting.
@MainActor
final class StatusBarController: NSObject {
  private let store: MonitorStore
  private let statusItem: NSStatusItem
  private let windowCoordinator: WindowCoordinator
  private var hotkeyManager: GlobalHotkeyManager?
  private var panel: HeadroomPanel?
  private var hostingController: NSHostingController<PopoverHostView>?

  private var globalMouseMonitor: Any?
  private var localMouseMonitor: Any?
  private var localKeyMonitor: Any?
  private var appActivationObserver: NSObjectProtocol?
  private var isTornDown = false

  private var lastWasCompactHUD = false
  private var lastUsedPorcelain = true

  init(store: MonitorStore) {
    self.store = store
    self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    self.windowCoordinator = WindowCoordinator(store: store)
    super.init()

    store.managesLifecycleExternally = true
    store.onOpenSettings = { [weak self] tab in
      self?.openSettings(tab: tab)
    }
    store.onOpenHistory = { [weak self] in
      self?.openHistory()
    }
    store.onDismissPanel = { [weak self] in
      self?.hidePanel()
    }

    configureStatusButton()
    hotkeyManager = GlobalHotkeyManager { [weak self] in
      self?.togglePanel()
    }

    lastWasCompactHUD = store.isCompactHUD
    lastUsedPorcelain = store.usesPorcelainAppearance
    startObservingStore()
  }

  func tearDown() {
    isTornDown = true
    removeOutsideDismissMonitors()
    removeKeyMonitor()
    hotkeyManager?.unregister()
    hotkeyManager = nil
    panel?.orderOut(nil)
    NSStatusBar.system.removeStatusItem(statusItem)
  }

  // MARK: - Status Button

  private func configureStatusButton() {
    guard let button = statusItem.button else { return }
    button.image = NSImage(named: "MenuBarGlyph")
    button.image?.isTemplate = true
    button.imagePosition = .imageLeading
    button.target = self
    button.action = #selector(statusBarButtonClicked(_:))
    button.sendAction(on: [.leftMouseUp, .rightMouseUp])

    let hoverView = StatusButtonHoverView(frame: button.bounds)
    hoverView.autoresizingMask = [.width, .height]
    hoverView.onHoverEnter = { [weak self] in
      self?.store.refreshTooltipSampleIfStale()
    }
    button.addSubview(hoverView)
  }

  @objc private func statusBarButtonClicked(_ sender: NSStatusBarButton) {
    guard let event = NSApp.currentEvent else {
      togglePanel()
      return
    }
    if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
      showContextMenu(from: sender)
    } else {
      togglePanel()
    }
  }

  private func showContextMenu(from button: NSStatusBarButton) {
    let menu = buildContextMenu()
    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 4), in: button)
  }

  private func buildContextMenu() -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false

    let pinItem = NSMenuItem(
      title: store.isPinned ? "Unpin Window" : "Pin Window",
      action: #selector(togglePinFromMenu),
      keyEquivalent: "p")
    pinItem.target = self
    menu.addItem(pinItem)

    if store.isPinned {
      let hudItem = NSMenuItem(
        title: store.isCompactHUD ? "Expand Pinned Window" : "Compact HUD Strip",
        action: #selector(toggleCompactHUDFromMenu),
        keyEquivalent: "")
      hudItem.target = self
      menu.addItem(hudItem)
    }

    menu.addItem(.separator())

    let historyItem = NSMenuItem(
      title: "Headroom History…",
      action: #selector(openHistoryFromMenu),
      keyEquivalent: "h")
    historyItem.target = self
    menu.addItem(historyItem)

    let readoutMenu = NSMenu(title: "Menu Bar Readout")
    let modes = MenuBarDisplayMode.availableModes(
      hasBattery: store.hasBatteryHardware || store.power != nil,
      canReadTemperature: store.canReadTemperature)
    for mode in modes {
      let item = NSMenuItem(
        title: mode.title,
        action: #selector(selectMenuBarModeFromMenu(_:)),
        keyEquivalent: "")
      item.target = self
      item.representedObject = mode.rawValue
      item.state = store.menuBarDisplayMode == mode ? .on : .off
      readoutMenu.addItem(item)
    }
    let readoutParent = NSMenuItem(title: "Menu Bar Readout", action: nil, keyEquivalent: "")
    readoutParent.submenu = readoutMenu
    menu.addItem(readoutParent)

    menu.addItem(.separator())

    let snapshotItem = NSMenuItem(
      title: "Copy System Snapshot",
      action: #selector(copySnapshotFromMenu),
      keyEquivalent: "")
    snapshotItem.target = self
    menu.addItem(snapshotItem)

    let activityMonitorItem = NSMenuItem(
      title: "Open Activity Monitor",
      action: #selector(openActivityMonitorFromMenu),
      keyEquivalent: "")
    activityMonitorItem.target = self
    menu.addItem(activityMonitorItem)

    menu.addItem(.separator())

    let settingsItem = NSMenuItem(
      title: "Settings…",
      action: #selector(openSettingsFromMenu),
      keyEquivalent: ",")
    settingsItem.target = self
    menu.addItem(settingsItem)

    let aboutItem = NSMenuItem(
      title: "About \(AppIdentity.displayName)",
      action: #selector(openAboutFromMenu),
      keyEquivalent: "")
    aboutItem.target = self
    menu.addItem(aboutItem)

    if let updater = UpdaterProvider.shared,
      UpdaterPresentation.isVisible(
        capability: store.terminationCapability, hasUpdater: true),
      updater.hasPendingUpdate
    {
      let updateItem = NSMenuItem(
        title: "Update Available…",
        action: #selector(checkForUpdatesFromMenu),
        keyEquivalent: "")
      updateItem.target = self
      updateItem.isEnabled = updater.canCheckForUpdates
      menu.addItem(updateItem)
    }

    menu.addItem(.separator())

    let quitItem = NSMenuItem(
      title: "Quit \(AppIdentity.displayName)",
      action: #selector(quitAppFromMenu),
      keyEquivalent: "q")
    quitItem.target = self
    menu.addItem(quitItem)

    return menu
  }

  // MARK: - Menu Actions

  @objc private func togglePinFromMenu() {
    if store.isPinned {
      store.isPinned = false
    } else {
      store.isPinned = true
      if panel?.isVisible != true {
        showPanel()
      }
    }
  }

  @objc private func toggleCompactHUDFromMenu() {
    store.isCompactHUD.toggle()
  }

  @objc private func openHistoryFromMenu() {
    openHistory()
  }

  @objc private func selectMenuBarModeFromMenu(_ sender: NSMenuItem) {
    guard let raw = sender.representedObject as? String,
      let mode = MenuBarDisplayMode(rawValue: raw)
    else { return }
    store.menuBarDisplayMode = mode
  }

  @objc private func copySnapshotFromMenu() {
    store.copySystemSnapshot()
  }

  @objc private func openActivityMonitorFromMenu() {
    SystemUtilities.openActivityMonitor()
  }

  @objc private func openSettingsFromMenu() {
    openSettings(tab: .general)
  }

  @objc private func openAboutFromMenu() {
    openSettings(tab: .about)
  }

  @objc private func checkForUpdatesFromMenu() {
    UpdaterProvider.shared?.checkForUpdates()
  }

  @objc private func quitAppFromMenu() {
    NSApp.terminate(nil)
  }

  // MARK: - Secondary Windows

  func openSettings(tab: SettingsTab) {
    if !store.isPinned, panel?.isVisible == true {
      hidePanel()
    }
    windowCoordinator.openSettings(tab: tab)
  }

  func openHistory() {
    if !store.isPinned, panel?.isVisible == true {
      hidePanel()
    }
    windowCoordinator.openHistory()
  }

  // MARK: - Panel Lifecycle

  func togglePanel() {
    if panel?.isVisible == true {
      hidePanel()
    } else {
      showPanel()
    }
  }

  func showPanel() {
    let panel = makeOrReusePanel()
    applyPanelBehavior(to: panel)

    let targetSize = desiredPanelSize()
    let origin = anchoredOrigin(for: targetSize)
    panel.setFrame(NSRect(origin: origin, size: targetSize), display: true)

    panel.orderFrontRegardless()
    panel.makeKey()
    store.popoverDidAppear()

    installKeyMonitor()
    if store.isPinned {
      removeOutsideDismissMonitors()
    } else {
      installOutsideDismissMonitors()
    }
  }

  func hidePanel() {
    removeOutsideDismissMonitors()
    removeKeyMonitor()
    store.clearFilter()
    if store.isPinned {
      store.isPinned = false
    }
    panel?.orderOut(nil)
    store.popoverDidDisappear()
  }

  private func makeOrReusePanel() -> HeadroomPanel {
    if let panel {
      return panel
    }
    let controller = NSHostingController(rootView: PopoverHostView(store: store))
    controller.view.wantsLayer = true
    controller.view.layer?.backgroundColor = NSColor.clear.cgColor

    let panel = HeadroomPanel(
      contentRect: NSRect(x: 0, y: 0, width: 460, height: 735),
      styleMask: [.nonactivatingPanel, .borderless],
      backing: .buffered,
      defer: false)
    panel.contentViewController = controller
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.isReleasedWhenClosed = false
    panel.hidesOnDeactivate = false
    panel.onCancel = { [weak self] in
      self?.handleEscapeKey()
    }

    self.hostingController = controller
    self.panel = panel
    return panel
  }

  private func applyPanelBehavior(to panel: HeadroomPanel) {
    if store.isPinned {
      panel.level = .floating
      panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
      panel.isMovableByWindowBackground = true
    } else {
      panel.level = .popUpMenu
      panel.collectionBehavior = [.moveToActiveSpace, .transient, .ignoresCycle]
      panel.isMovableByWindowBackground = false
    }
  }

  private func desiredPanelSize() -> NSSize {
    if store.isPinned && store.isCompactHUD {
      return NSSize(width: 400, height: 46)
    }
    if let view = hostingController?.view {
      view.layoutSubtreeIfNeeded()
      let fitting = view.fittingSize
      if fitting.width >= 300, fitting.height >= 250 {
        return fitting
      }
    }
    return store.usesPorcelainAppearance
      ? NSSize(width: 460, height: 735)
      : NSSize(width: 340, height: 492)
  }

  private func anchoredOrigin(for size: NSSize) -> NSPoint {
    guard let button = statusItem.button, let buttonWindow = button.window else {
      let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
      return NSPoint(
        x: visible.maxX - size.width - 12,
        y: visible.maxY - size.height - 6)
    }
    let buttonRectInWindow = button.convert(button.bounds, to: nil)
    let buttonRectOnScreen = buttonWindow.convertToScreen(buttonRectInWindow)
    let screen = buttonWindow.screen ?? NSScreen.main
    let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

    let idealX = buttonRectOnScreen.midX - size.width / 2
    let clampedX = min(max(idealX, visible.minX + 8), visible.maxX - size.width - 8)
    let idealY = buttonRectOnScreen.minY - size.height - 6
    let clampedY = max(idealY, visible.minY + 8)
    return NSPoint(x: round(clampedX), y: round(clampedY))
  }

  private func resizeVisiblePanelPreservingTopRight() {
    guard let panel, panel.isVisible else { return }
    let targetSize = desiredPanelSize()
    guard abs(panel.frame.width - targetSize.width) > 1
      || abs(panel.frame.height - targetSize.height) > 1
    else { return }

    let current = panel.frame
    let visible = (panel.screen ?? NSScreen.main)?.visibleFrame
      ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    let newX = min(max(current.maxX - targetSize.width, visible.minX + 8), visible.maxX - targetSize.width - 8)
    let newY = min(max(current.maxY - targetSize.height, visible.minY + 8), visible.maxY - targetSize.height)
    panel.setFrame(
      NSRect(x: round(newX), y: round(newY), width: targetSize.width, height: targetSize.height),
      display: true,
      animate: false)
  }

  // MARK: - Event Monitors & Shortcuts

  private func installOutsideDismissMonitors() {
    removeOutsideDismissMonitors()

    globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
      matching: [.leftMouseDown, .rightMouseDown]
    ) { [weak self] _ in
      Task { @MainActor [weak self] in
        guard let self, !self.store.isPinned, self.panel?.isVisible == true else { return }
        self.hidePanel()
      }
    }

    localMouseMonitor = NSEvent.addLocalMonitorForEvents(
      matching: [.leftMouseDown, .rightMouseDown]
    ) { [weak self] event in
      guard let self, !self.store.isPinned, let panel = self.panel, panel.isVisible else {
        return event
      }
      if event.window === panel || event.window === self.statusItem.button?.window {
        return event
      }
      self.hidePanel()
      return event
    }

    appActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification,
      object: nil,
      queue: .main
    ) { [weak self] notification in
      let activatedApp = notification.userInfo?[NSWorkspace.applicationUserInfoKey]
        as? NSRunningApplication
      let isCurrentApp = activatedApp?.processIdentifier == ProcessInfo.processInfo.processIdentifier
      Task { @MainActor [weak self] in
        guard let self, !isCurrentApp, !self.store.isPinned, self.panel?.isVisible == true else {
          return
        }
        self.hidePanel()
      }
    }
  }

  private func removeOutsideDismissMonitors() {
    if let globalMouseMonitor {
      NSEvent.removeMonitor(globalMouseMonitor)
      self.globalMouseMonitor = nil
    }
    if let localMouseMonitor {
      NSEvent.removeMonitor(localMouseMonitor)
      self.localMouseMonitor = nil
    }
    if let appActivationObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(appActivationObserver)
      self.appActivationObserver = nil
    }
  }

  private func installKeyMonitor() {
    removeKeyMonitor()
    localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self else { return event }
      return self.handleLocalKeyDown(event) ? nil : event
    }
  }

  private func removeKeyMonitor() {
    if let localKeyMonitor {
      NSEvent.removeMonitor(localKeyMonitor)
      self.localKeyMonitor = nil
    }
  }

  private func handleLocalKeyDown(_ event: NSEvent) -> Bool {
    guard let panel, panel.isVisible, event.window === panel else { return false }
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

    if event.keyCode == 53, flags.isEmpty {
      return handleEscapeKey()
    }

    if flags == .command, let key = event.charactersIgnoringModifiers?.lowercased() {
      switch key {
      case "p":
        store.togglePin()
        return true
      case "r":
        Task { await store.refreshNow() }
        return true
      case "h":
        openHistory()
        return true
      case ",":
        openSettings(tab: .general)
        return true
      case "f":
        if !(store.isPinned && store.isCompactHUD) {
          store.toggleFilter()
        }
        return true
      default:
        return false
      }
    }

    // Bare number keys 1–6 switch popover tabs only when the user is not
    // typing in the filter field or viewing Compact HUD.
    if flags.isEmpty,
      !(store.isPinned && store.isCompactHUD),
      !(panel.firstResponder is NSText),
      let chars = event.charactersIgnoringModifiers,
      chars.count == 1,
      let digit = Int(chars),
      digit >= 1
    {
      let tabs = store.visibleTabs
      if digit <= tabs.count {
        store.requestedTabSelection = tabs[digit - 1]
        return true
      }
    }

    return false
  }

  @discardableResult
  private func handleEscapeKey() -> Bool {
    if store.isFilterPresented || !store.filterQuery.isEmpty {
      store.clearFilter()
      panel?.makeFirstResponder(nil)
      return true
    }
    if !store.isPinned {
      hidePanel()
      return true
    }
    return false
  }

  // MARK: - Reactive Store Sync

  private func startObservingStore() {
    withObservationTracking {
      syncStatusItem()
      syncPanelState()
      hotkeyManager?.apply(store.globalHotkeyPreset)
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self, !self.isTornDown else { return }
        self.startObservingStore()
      }
    }
  }

  private func syncStatusItem() {
    guard let button = statusItem.button else { return }

    // Always read all observed telemetry unconditionally so
    // `withObservationTracking` stays subscribed across mode/toggle changes.
    let mode = store.menuBarDisplayMode
    let summary = store.systemSummary
    let volumes = store.volumes
    let network = store.networkThroughput
    let power = store.power
    let temperature = store.temperature
    let showsTooltip = store.showsMenuBarTooltip

    let text = MenuBarPresentation.text(
      for: mode,
      summary: summary,
      volumes: volumes,
      network: network,
      power: power,
      temperature: temperature)

    if let text {
      let font = NSFont.monospacedDigitSystemFont(
        ofSize: NSFont.systemFontSize(for: .regular), weight: .regular)
      button.attributedTitle = NSAttributedString(
        string: " \(text)",
        attributes: [.font: font])
      button.imagePosition = .imageLeading
    } else {
      button.attributedTitle = NSAttributedString(string: "")
      button.imagePosition = .imageOnly
    }

    button.toolTip =
      showsTooltip
      ? MenuBarPresentation.tooltip(
        displayName: AppIdentity.displayName,
        summary: summary,
        network: network,
        power: power,
        temperature: temperature)
      : nil

    button.setAccessibilityLabel(
      MenuBarPresentation.accessibilityLabel(
        displayName: AppIdentity.displayName,
        mode: mode,
        text: text))
  }

  private func syncPanelState() {
    let pinned = store.isPinned
    let compactHUD = store.isCompactHUD
    let porcelain = store.usesPorcelainAppearance

    if let panel {
      applyPanelBehavior(to: panel)
      if panel.isVisible {
        if pinned {
          removeOutsideDismissMonitors()
        } else {
          installOutsideDismissMonitors()
        }
      }
    }

    let layoutChanged = (compactHUD != lastWasCompactHUD) || (porcelain != lastUsedPorcelain)
    lastWasCompactHUD = compactHUD
    lastUsedPorcelain = porcelain

    if layoutChanged, panel?.isVisible == true {
      DispatchQueue.main.async { [weak self] in
        self?.resizeVisiblePanelPreservingTopRight()
      }
    }
  }
}
