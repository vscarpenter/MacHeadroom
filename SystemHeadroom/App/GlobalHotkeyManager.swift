import Carbon.HIToolbox
import Foundation

/// Configurable global keyboard shortcuts to toggle the System Headroom panel
/// from any app. Uses Carbon `RegisterEventHotKey`, which requires zero
/// Accessibility permissions and works inside the Mac App Store App Sandbox.
enum GlobalHotkeyPreset: String, CaseIterable, Identifiable, Sendable, Equatable {
  case off
  case optionCommandH
  case controlOptionH
  case shiftCommandH
  case optionCommandM

  var id: String { rawValue }

  var title: String {
    switch self {
    case .off: "Off"
    case .optionCommandH: "⌥⌘H"
    case .controlOptionH: "⌃⌥H"
    case .shiftCommandH: "⇧⌘H"
    case .optionCommandM: "⌥⌘M"
    }
  }

  var keyCode: UInt32? {
    switch self {
    case .off: nil
    case .optionCommandH, .controlOptionH, .shiftCommandH: UInt32(kVK_ANSI_H)
    case .optionCommandM: UInt32(kVK_ANSI_M)
    }
  }

  var carbonModifiers: UInt32 {
    switch self {
    case .off: 0
    case .optionCommandH: UInt32(optionKey | cmdKey)
    case .controlOptionH: UInt32(controlKey | optionKey)
    case .shiftCommandH: UInt32(shiftKey | cmdKey)
    case .optionCommandM: UInt32(optionKey | cmdKey)
    }
  }
}

/// Manages one application-scoped Carbon global hotkey registration.
/// Isolated to `@MainActor`; the C event callback dispatches straight back to
/// the main actor via `MainActor.assumeIsolated` (Carbon delivers hotkey
/// events on the main thread's application event target).
@MainActor
final class GlobalHotkeyManager {
  private static let signature: OSType = 0x5348_524D  // 'SHRM'
  private static let hotKeyIDValue: UInt32 = 1

  private var hotKeyRef: EventHotKeyRef?
  private var eventHandlerRef: EventHandlerRef?
  private var onTrigger: (@MainActor () -> Void)?
  private(set) var activePreset: GlobalHotkeyPreset = .off

  /// Shared trampoline target for the C callback.
  private static weak var currentManager: GlobalHotkeyManager?

  init(onTrigger: @escaping @MainActor () -> Void) {
    self.onTrigger = onTrigger
    Self.currentManager = self
  }

  func apply(_ preset: GlobalHotkeyPreset) {
    guard preset != activePreset else { return }
    unregister()
    activePreset = preset
    guard let keyCode = preset.keyCode else { return }

    if eventHandlerRef == nil {
      var eventSpec = EventTypeSpec(
        eventClass: OSType(kEventClassKeyboard),
        eventKind: UInt32(kEventHotKeyPressed))
      var handler: EventHandlerRef?
      let installStatus = InstallEventHandler(
        GetApplicationEventTarget(),
        Self.hotKeyCallback,
        1,
        &eventSpec,
        nil,
        &handler)
      guard installStatus == noErr else { return }
      eventHandlerRef = handler
    }

    var ref: EventHotKeyRef?
    let hotKeyID = EventHotKeyID(signature: Self.signature, id: Self.hotKeyIDValue)
    let status = RegisterEventHotKey(
      keyCode,
      preset.carbonModifiers,
      hotKeyID,
      GetApplicationEventTarget(),
      0,
      &ref)
    if status == noErr {
      hotKeyRef = ref
    }
  }

  func unregister() {
    if let hotKeyRef {
      UnregisterEventHotKey(hotKeyRef)
      self.hotKeyRef = nil
    }
    if let eventHandlerRef {
      RemoveEventHandler(eventHandlerRef)
      self.eventHandlerRef = nil
    }
    activePreset = .off
  }

  private static let hotKeyCallback: EventHandlerUPP = { _, eventRef, _ in
    guard let eventRef else { return OSStatus(eventNotHandledErr) }
    var incomingID = EventHotKeyID()
    let status = GetEventParameter(
      eventRef,
      EventParamName(kEventParamDirectObject),
      EventParamType(typeEventHotKeyID),
      nil,
      MemoryLayout<EventHotKeyID>.size,
      nil,
      &incomingID)
    guard status == noErr,
      incomingID.signature == GlobalHotkeyManager.signature,
      incomingID.id == GlobalHotkeyManager.hotKeyIDValue
    else {
      return OSStatus(eventNotHandledErr)
    }
    DispatchQueue.main.async {
      MainActor.assumeIsolated {
        GlobalHotkeyManager.currentManager?.onTrigger?()
      }
    }
    return noErr
  }
}
