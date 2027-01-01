import AppKit
import SwiftUI

/// Hover- and focus-revealed quit control shared by both skins. Renders the
/// row's value text; hover or keyboard focus crossfades it to an ✕; a first
/// activation arms an inline "Quit?" confirm on the same button (so keyboard
/// focus and VoiceOver stay pinned to it); a second activation quits. Leaving
/// both hover and focus, disappearing, or waiting four seconds disarms.
///
/// Hover is detected by the enclosing row (the spec's hover region is the
/// whole padded row, not just this value strip) and handed in as
/// `isRowHovered`; this view only reacts to it.
struct QuitAffordanceView<Value: View>: View {
  let group: AppGroup
  let store: MonitorStore
  let accent: Color
  let secondary: Color
  let isRowHovered: Bool
  var hideValueFromAccessibility: Bool = false
  @ViewBuilder let value: () -> Value

  @State private var isConfirming = false
  @State private var disarmTask: Task<Void, Never>?
  @FocusState private var isControlFocused: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var showsControls: Bool {
    store.canTerminate && (isRowHovered || isConfirming || isControlFocused)
  }

  var body: some View {
    ZStack(alignment: .trailing) {
      value()
        .opacity(showsControls ? 0 : 1)
        .accessibilityHidden(hideValueFromAccessibility)
      if store.canTerminate {
        controls
      }
    }
    .onChange(of: isRowHovered) { _, hovering in
      guard !hovering, !isControlFocused else { return }
      withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.12)) {
        disarm()
      }
    }
    .onChange(of: isControlFocused) { _, focused in
      guard !focused, !isRowHovered else { return }
      withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.12)) {
        disarm()
      }
    }
    .onDisappear {
      disarm()
    }
  }

  /// Keep a single mounted `Button` while `store.canTerminate` is true so Full
  /// Keyboard Access can tab to it and arming "Quit?" never drops focus.
  private var controls: some View {
    Button {
      if isConfirming {
        disarm()
        store.quit(group)
      } else {
        arm()
      }
    } label: {
      if isConfirming {
        Text("Quit?")
          .font(.callout.weight(.semibold))
          .foregroundStyle(accent)
          .fixedSize()
      } else {
        Image(systemName: "xmark.circle")
          .foregroundStyle(secondary)
      }
    }
    .buttonStyle(.plain)
    .focused($isControlFocused)
    .accessibilityLabel(isConfirming ? "Confirm quit \(group.name)" : "Quit \(group.name)")
    .opacity(showsControls ? 1 : 0)
    .allowsHitTesting(showsControls)
  }

  private func arm() {
    disarmTask?.cancel()
    isConfirming = true
    disarmTask = Task {
      try? await Task.sleep(for: .seconds(4))
      if !Task.isCancelled {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.12)) {
          isConfirming = false
        }
      }
    }
  }

  private func disarm() {
    disarmTask?.cancel()
    disarmTask = nil
    isConfirming = false
  }
}

/// Prompts before UI-initiated `Force Quit` (`SIGKILL`) so an accidental click
/// or VoiceOver action cannot discard unsaved work. Programmatic callers of
/// `MonitorStore.forceQuit(_:)` (including tests) stay unprompted.
@MainActor
enum ForceQuitConfirmation {
  static func confirm(groupName: String) -> Bool {
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = "Force quit \(groupName)?"
    alert.informativeText = "Any unsaved changes in \(groupName) will be lost immediately."
    let forceButton = alert.addButton(withTitle: "Force Quit")
    forceButton.hasDestructiveAction = true
    forceButton.keyEquivalent = ""
    let cancelButton = alert.addButton(withTitle: "Cancel")
    cancelButton.keyEquivalent = "\u{1b}"
    NSApp?.activate(ignoringOtherApps: true)
    return alert.runModal() == .alertFirstButtonReturn
  }
}

private struct QuitHoverModifier: ViewModifier {
  let enabled: Bool
  @Binding var isHovered: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func body(content: Content) -> some View {
    content
      .onHover { hovering in
        guard enabled else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.12)) {
          isHovered = hovering
        }
      }
      .onChange(of: enabled) { _, isEnabled in
        if !isEnabled {
          isHovered = false
        }
      }
      .onDisappear {
        isHovered = false
      }
  }
}

/// The two quit buttons shared by the metric rows' context menu and the
/// port rows' menu. Callers gate on `store.canTerminate`; this view does
/// not, so it never has to know which menu it sits in.
struct QuitMenuItems: View {
  let group: AppGroup
  let store: MonitorStore

  var body: some View {
    Button("Quit \(group.name)") { store.quit(group) }
    Button("Force Quit \(group.name)", role: .destructive) {
      if ForceQuitConfirmation.confirm(groupName: group.name) {
        store.forceQuit(group)
      }
    }
  }
}

extension View {
  func quitHover(enabled: Bool, isHovered: Binding<Bool>) -> some View {
    modifier(QuitHoverModifier(enabled: enabled, isHovered: isHovered))
  }

  /// Row-level context menu and VoiceOver actions. Offers Copy App Name /
  /// Copy PID and Mute/Unmute CPU alerts in every edition, plus Quit / Force
  /// Quit when the store can terminate processes (Direct edition).
  @ViewBuilder
  func quitContextMenu(for group: AppGroup, store: MonitorStore) -> some View {
    let isMuted = store.isCPUAlertMuted(for: group)
    let muteTitle =
      isMuted ? "Unmute CPU Alerts for \(group.name)" : "Mute CPU Alerts for \(group.name)"
    let pidText = String(group.representativePID)
    if store.canTerminate {
      self
        .contextMenu {
          Button("Copy App Name") { SystemUtilities.copyToPasteboard(group.name) }
          Button("Copy PID (\(pidText))") { SystemUtilities.copyToPasteboard(pidText) }
          Divider()
          Button(muteTitle) { store.toggleMuteCPUAlert(for: group) }
          Divider()
          QuitMenuItems(group: group, store: store)
        }
        .accessibilityAction(named: "Copy App Name") {
          SystemUtilities.copyToPasteboard(group.name)
        }
        .accessibilityAction(named: "Copy PID") {
          SystemUtilities.copyToPasteboard(pidText)
        }
        .accessibilityAction(named: isMuted ? "Unmute CPU Alerts" : "Mute CPU Alerts") {
          store.toggleMuteCPUAlert(for: group)
        }
        .accessibilityAction(named: "Quit") { store.quit(group) }
        .accessibilityAction(named: "Force Quit") {
          if ForceQuitConfirmation.confirm(groupName: group.name) {
            store.forceQuit(group)
          }
        }
    } else {
      self
        .contextMenu {
          Button("Copy App Name") { SystemUtilities.copyToPasteboard(group.name) }
          Button("Copy PID (\(pidText))") { SystemUtilities.copyToPasteboard(pidText) }
          Divider()
          Button(muteTitle) { store.toggleMuteCPUAlert(for: group) }
        }
        .accessibilityAction(named: "Copy App Name") {
          SystemUtilities.copyToPasteboard(group.name)
        }
        .accessibilityAction(named: "Copy PID") {
          SystemUtilities.copyToPasteboard(pidText)
        }
        .accessibilityAction(named: isMuted ? "Unmute CPU Alerts" : "Mute CPU Alerts") {
          store.toggleMuteCPUAlert(for: group)
        }
    }
  }
}
