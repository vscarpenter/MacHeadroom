import SwiftUI

/// A brief, task-oriented guide for the menu-bar app. The process-control
/// section deliberately follows the running build's capability so the App
/// Store edition never promises a control it cannot offer.
struct HelpView: View {
  let store: MonitorStore

  init(store: MonitorStore) {
    self.store = store
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        VStack(alignment: .leading, spacing: 6) {
          Text("Using System Headroom")
            .font(.title2.weight(.semibold))
            .accessibilityAddTraits(.isHeader)

          Text("A quick way to see what is using your Mac right now.")
            .foregroundStyle(.secondary)
        }

        HelpSection("Start here", systemImage: "menubar.rectangle") {
          HelpStep(
            number: 1,
            title: "Open the menu-bar popover",
            detail: "Select the System Headroom icon in the menu bar. The app takes a fresh sample each time you open it."
          )
          HelpStep(
            number: 2,
            title: "Choose a tab",
            detail: "Use the picker at the top to switch between CPU, Memory, GPU, Drives, Network, and (on portable Macs) Power."
          )
          HelpStep(
            number: 3,
            title: "Start with the first row",
            detail: "The list is ordered by impact, so the first app is the best place to look when your Mac feels busy."
          )
        }

        HelpSection("Read the signal", systemImage: "gauge.with.dots.needle.67percent") {
          HelpFact(
            title: "Headroom",
            detail: "The large percentage is what remains available. More headroom means more room for your Mac to respond."
          )
          HelpFact(
            title: "CPU and Memory",
            detail: memoryDetail
          )
          HelpFact(
            title: "GPU",
            detail: "The large number is how much of the graphics processor is idle. Top GPU apps ranks apps by the share of GPU time they used. On Apple silicon, GPU memory comes out of the Mac's own memory."
          )
          HelpFact(
            title: "Temperature",
            detail: temperatureDetail
          )
          HelpFact(
            title: "Drives",
            detail: drivesDetail
          )
          HelpFact(
            title: "Network",
            detail: "Shows live download and upload throughput across active network interfaces above the local processes listening for connections."
          )
          HelpFact(
            title: "Power",
            detail: "On portable Macs, shows battery charge, live wattage, estimated time remaining, battery health, and cycle count."
          )
          HelpFact(
            title: "Open or copy a port",
            detail: "Select the … at the end of a Network port row, or Control-click the row, to open localhost and that port in your browser or to copy the address. Rows listening on 80 or 443 also offer the loopback names from your hosts file, so a reverse proxy opens under the name it routes by."
          )
          HelpFact(
            title: "Memory pressure and swap",
            detail: "The light stays green while macOS has room. Orange means it is compressing memory to keep up. Red means it is short on memory and apps may stall. Swap shows how much memory is parked on disk right now."
          )
        }

        HelpSection("Keep it current", systemImage: "arrow.clockwise") {
          HelpFact(
            title: "Headroom History",
            detail: "Select the chart button in the popover footer to open the History window (1h, 6h, 24h, and 7d timelines with hover scrubbing and spike markers). History records 1-minute host rollups locally in SQLite every 10 seconds (60 seconds in Low Power Mode) and can be paused or cleared in General."
          )
          HelpFact(
            title: "Refresh now",
            detail: "Use the refresh button at the bottom of the popover when you want a new sample immediately."
          )
          HelpFact(
            title: "Adjust the cadence",
            detail: "In General, choose a sampling interval, customize the menu bar readout, configure a global toggle shortcut, or launch System Headroom when you sign in."
          )
        }

        HelpSection("Pin, hover, and shortcuts", systemImage: "pin") {
          HelpFact(
            title: "Pin on top & Compact HUD",
            detail: "Select the pin button or press ⌘P to keep System Headroom floating above other windows and across Spaces. Drag anywhere on the pinned panel to reposition it, or select the collapse button to shrink it to a slim Compact HUD ticker."
          )
          HelpFact(
            title: "Menu bar hover tooltip & quick menu",
            detail: "Rest the pointer over the menu bar icon for a live summary of CPU, memory headroom, network, battery, and thermals—even in Icon only mode. Right-click or Control-click the icon for quick actions."
          )
          HelpFact(
            title: "Keyboard shortcuts & quick filter",
            detail: "Press ⌃⌥H from any app to toggle System Headroom (customizable or removable in General). Inside the popover, press 1–6 to switch tabs, ⌘F to filter apps, PIDs, or listening ports, ⌘P to pin, ⌘R to refresh, ⌘H for History, ⌘, for Settings, and Esc to clear the filter or close."
          )
          HelpFact(
            title: "Copy snapshots & export CSV",
            detail: "Use the … or right-click menu to copy a Markdown system snapshot or open Activity Monitor, Control-click any row to copy its app name or PID, and use the export button in Headroom History to save a CSV file."
          )
        }

        HelpSection("Alerts", systemImage: "bell") {
          HelpFact(
            title: "Sustained CPU and system alerts",
            detail: "Turn on alerts in General for sustained CPU use, critical memory pressure, low startup drive space (< 20 GB), or thermal throttling (Serious or Critical). macOS asks once for notification permission. If nothing arrives, check System Settings → Notifications → System Headroom."
          )
          HelpFact(
            title: "What counts",
            detail: "CPU alerts measure against one core, the way Activity Monitor does. A row shown as 7% of the whole Mac can still be a full core. You get one notification per episode, and the same app waits five minutes before it can alert again. Control-click any CPU row to mute alerts for that app."
          )
        }

        processControls
      }
      .padding(24)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(width: 440, height: 510)
    .accessibilityIdentifier("system-headroom-help")
  }

  private var memoryDetail: String {
    switch store.processMemoryMetric {
    case .physicalFootprint:
      "Each row groups an app with its related helper processes. Memory uses physical footprint, matching Activity Monitor's Memory column."
    case .residentSize:
      "Each row groups an app with its related helper processes. Memory values marked RSS use resident size because the App Store sandbox blocks Activity Monitor's physical-footprint metric; GPU-heavy apps can differ substantially."
    }
  }

  /// Follows the running build, like the memory text above: only the
  /// unsandboxed edition can read a drive's health report.
  private var drivesDetail: String {
    let shared =
      "The large number is the free share of your startup drive, counted the way Finder counts it. Disk Activity shows how fast each drive is reading and writing."
    if store.canReadDriveHealth {
      return shared
        + " SSD Health reports the drive's own wear estimate and any warning it raises."
    } else {
      return shared
        + " SSD health and drive temperature appear only in the Direct edition, because the App Store sandbox blocks a drive's health report."
    }
  }

  /// Follows the running build: only the unsandboxed edition can read
  /// the chip's temperature sensors; the App Store edition shows macOS's
  /// public thermal state instead.
  private var temperatureDetail: String {
    if store.canReadTemperature {
      return
        "The CPU tab and the GPU tab each show the hottest sensor in that part of the chip. The two share one chip, so heavy work on either warms both. On Macs without readable sensors, System Headroom falls back to macOS Thermal State."
    } else {
      return
        "The App Store edition shows macOS Thermal State (Nominal, Fair, Serious, or Critical) on the GPU tab and in the CPU header when the Mac warms up. Exact CPU and GPU sensor degrees appear only in the Direct edition, because the App Store sandbox blocks the chip's temperature sensors."
    }
  }

  @ViewBuilder
  private var processControls: some View {
    if store.canTerminate {
      HelpSection("Process controls", systemImage: "xmark.circle") {
        HelpFact(
          title: "Quit an app group",
          detail: "Move the pointer over (or focus) a CPU, Memory, or GPU row, select ×, then select Quit? within four seconds to confirm. On Ports rows, choose Quit from the … menu or by Control-clicking the row."
        )
        HelpFact(
          title: "Force Quit only when needed",
          detail: "Control-click a row to choose Quit or Force Quit. These actions apply to the whole app group, not an individual helper process."
        )
      }
    } else {
      HelpSection("Process controls", systemImage: "lock") {
        HelpFact(
          title: "This edition monitors only",
          detail: "The App Store edition can show resource use, drives, and listening ports, but macOS sandboxing prevents it from quitting or force quitting other processes."
        )
        Text("Build: \(store.terminationCapability.buildFlavorName)")
          .font(.caption)
          .foregroundStyle(.secondary)
          .padding(.top, 2)
      }
    }
  }
}

private struct HelpSection<Content: View>: View {
  let title: String
  let systemImage: String
  @ViewBuilder let content: Content

  init(
    _ title: String,
    systemImage: String,
    @ViewBuilder content: () -> Content
  ) {
    self.title = title
    self.systemImage = systemImage
    self.content = content()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Label(title, systemImage: systemImage)
        .font(.headline)
        .accessibilityAddTraits(.isHeader)

      VStack(alignment: .leading, spacing: 12) {
        content
      }
      .padding(.leading, 24)
    }
  }
}

private struct HelpStep: View {
  let number: Int
  let title: String
  let detail: String

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Text(number.formatted())
        .font(.caption.weight(.semibold))
        .monospacedDigit()
        .frame(width: 18, height: 18)
        .background(.quaternary, in: Circle())
        .accessibilityHidden(true)

      HelpFact(title: title, detail: detail)
    }
  }
}

private struct HelpFact: View {
  let title: String
  let detail: String

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(title)
        .font(.subheadline.weight(.medium))
      Text(detail)
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

#if DEBUG
  #Preview("Help: App Store") {
    HelpView(store: PreviewFixtures.makeStore())
  }
#endif
