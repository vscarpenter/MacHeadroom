import SwiftUI

struct SettingsView: View {
  @Bindable var store: MonitorStore
  let updater: UpdaterClient?

  private let intervalOptions: [TimeInterval] = [2, 5, 10, 30]
  private let thresholdOptions = [50, 75, 90]
  private let sustainOptions = [30, 60, 120, 300]
  @State private var selectedTab: SettingsTab = .general
  @State private var showingClearHistoryConfirmation = false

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

        Picker("Menu bar readout", selection: $store.menuBarDisplayMode) {
          ForEach(
            MenuBarDisplayMode.availableModes(
              hasBattery: store.hasBatteryHardware,
              canReadTemperature: store.canReadTemperature)
          ) { mode in
            Text(mode.title).tag(mode)
          }
        }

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

        if store.anyAlertEnabled, store.notificationsDenied {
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

        Toggle("Critical memory pressure", isOn: $store.memoryPressureAlertsEnabled)
        Toggle("Low startup drive space (< 20 GB)", isOn: $store.lowDiskAlertsEnabled)
        Toggle("Thermal throttling (Serious or Critical)", isOn: $store.thermalAlertsEnabled)
        if store.canReadDriveHealth {
          Toggle("SSD health warnings", isOn: $store.driveHealthAlertsEnabled)
        }

        if !store.mutedCPUAlertKeys.isEmpty {
          HStack {
            Text("Muted CPU alert apps: \(store.mutedCPUAlertKeys.count)")
              .font(.caption)
              .foregroundStyle(.secondary)
            Spacer()
            Button("Reset") {
              store.clearMutedCPUAlerts()
            }
            .controlSize(.small)
          }
        }

        Text(
          "CPU thresholds measure one core, the way Activity Monitor counts. Enabled alerts keep lightweight monitoring running while the popover is closed."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      }

      Section("History") {
        Toggle("Record headroom history locally", isOn: $store.historyRecordingEnabled)

        HStack {
          Text(
            "Samples host telemetry every 10s (60s in Low Power Mode) and stores 1-minute rollups locally for 7 days."
          )
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 8)
          Button("Clear History…") {
            showingClearHistoryConfirmation = true
          }
          .controlSize(.small)
        }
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
    .confirmationDialog(
      "Clear all recorded history?",
      isPresented: $showingClearHistoryConfirmation,
      titleVisibility: .visible
    ) {
      Button("Clear History", role: .destructive) {
        Task { await store.clearHistory() }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Removes all saved headroom rollups from this Mac.")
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
