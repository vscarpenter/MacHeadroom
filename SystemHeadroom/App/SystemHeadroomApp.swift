import SwiftUI

@main
struct SystemHeadroomApp: App {
  @State private var store = MonitorStore(startsHistoryRecorder: true)
  private static let instanceGuard = SingleInstanceGuard()

  init() {
    Self.instanceGuard.activate()
    UpdaterProvider.startBackgroundChecks()
  }

  var body: some Scene {
    MenuBarExtra {
      PopoverView(store: store)
    } label: {
      menuBarLabel
    }
    .menuBarExtraStyle(.window)

    Window("Headroom History", id: HistoryWindowID.main) {
      HistoryView(store: store)
    }
    .defaultSize(width: 760, height: 540)

    Settings {
      SettingsView(store: store)
    }
  }

  @ViewBuilder
  private var menuBarLabel: some View {
    let text = MenuBarPresentation.text(
      for: store.menuBarDisplayMode,
      summary: store.systemSummary,
      volumes: store.volumes,
      network: store.networkThroughput,
      power: store.power,
      temperature: store.temperature
    )
    if let text {
      Label {
        Text(text)
          .monospacedDigit()
      } icon: {
        Image("MenuBarGlyph")
      }
      .accessibilityLabel(
        MenuBarPresentation.accessibilityLabel(
          displayName: AppIdentity.displayName,
          mode: store.menuBarDisplayMode,
          text: text))
      .help(AppIdentity.displayName)
    } else {
      Image("MenuBarGlyph")
        .accessibilityLabel(AppIdentity.displayName)
        .help(AppIdentity.displayName)
    }
  }
}
