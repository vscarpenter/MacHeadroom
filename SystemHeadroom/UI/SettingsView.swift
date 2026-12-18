import SwiftUI

struct SettingsView: View {
  @Bindable var store: MonitorStore
  let updater: UpdaterClient?

  private let intervalOptions: [TimeInterval] = [2, 5, 10, 30]
  private let thresholdOptions = [50, 75, 90]
  private let sustainOptions = [30, 60, 120, 300]
  @State private var selectedTab: SettingsTab = .general

  init(
    store: MonitorStore,
    updater: UpdaterClient? = UpdaterProvider.shared
  ) {
    self.store = store
    self.updater = updater
  }

  var body: some View {
    TabView(selection: $selectedTab) {
      general
        .tabItem { Label("General", systemImage: "gearshape") }
        .tag(SettingsTab.general)
      HelpView(store: store)
        .tabItem { Label("Help", systemImage: "questionmark.circle") }
        .tag(SettingsTab.help)
      AboutView(updater: updater, capability: store.terminationCapability)
        .tabItem { Label("About", systemImage: "info.circle") }
        .tag(SettingsTab.about)
    }
    .frame(width: 440)
  }

  private var general: some View {
    Form {
      Section("Monitoring") {
        Picker("Sampling interval", selection: $store.samplingInterval) {
          ForEach(intervalOptions, id: \.self) { interval in
            Text("\(Int(interval))s").tag(interval)
          }
        }

        Toggle("Launch at login", isOn: $store.launchAtLogin)

        if let message = store.launchAtLoginMessage {
          Text(message)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }

        Toggle("Show CPU percent in the menu bar", isOn: $store.showsMenuBarText)

        Toggle(
          "Use Activity Monitor's per-core convention",
          isOn: Binding(
            get: { store.cpuConvention == .perCore },
            set: { store.cpuConvention = $0 ? .perCore : .machineCapacity }
          )
        )
      }

      Section("Alerts") {
        Toggle("Notify me about sustained CPU use", isOn: $store.cpuAlertsEnabled)

        if store.cpuAlertsEnabled, store.notificationsDenied {
          Label(
            "Notifications are off for System Headroom. Enable them in System Settings → Notifications to receive alerts.",
            systemImage: "exclamationmark.triangle"
          )
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        }

        Picker("Above", selection: $store.cpuAlertThresholdPercent) {
          ForEach(thresholdOptions, id: \.self) { percent in
            Text("\(percent)%").tag(percent)
          }
        }
        .disabled(!store.cpuAlertsEnabled)

        Picker("For at least", selection: $store.cpuAlertSustainSeconds) {
          ForEach(sustainOptions, id: \.self) { seconds in
            Text(CPUAlertPolicy.describe(sustainSeconds: seconds)).tag(seconds)
          }
        }
        .disabled(!store.cpuAlertsEnabled)

        Text(
          "Percent of one core, the way Activity Monitor counts. Alerts keep sampling running while the popover is closed, like the menu bar percent does."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      }

      Section("Appearance") {
        Picker("Popover appearance", selection: $store.usesPorcelainAppearance) {
          Text("Porcelain Native").tag(true)
          Text("Classic compact").tag(false)
        }
        .help("Choose the visual style used by the menu bar popover.")

        Text("Porcelain Native is the default, with warmer surfaces and a clearer headroom view.")
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(20)
    .onAppear {
      store.refreshLaunchAtLoginStatus()
    }
    .task {
      await store.refreshNotificationStatus()
    }
  }
}

private enum SettingsTab: Hashable {
  case general
  case help
  case about
}

#if DEBUG
  #Preview {
    SettingsView(store: PreviewFixtures.makeStore())
  }
#endif
