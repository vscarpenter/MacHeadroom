import AppKit
import SwiftUI

/// The About tab: identity, version, credit, and links. Rudimentary by
/// design; acknowledgements and release notes can slot in beneath the
/// links later without touching the General tab.
struct AboutView: View {
  var updater: UpdaterClient? = UpdaterProvider.shared
  var capability: TerminationCapability = .current
  @State private var copiedDiagnostics = false

  var body: some View {
    VStack(spacing: 8) {
      Image(nsImage: NSApp.applicationIconImage)
        .resizable()
        .frame(width: 64, height: 64)
        .accessibilityHidden(true)

      Text(AppIdentity.displayName)
        .font(.title3.weight(.semibold))

      Text(AppIdentity.versionDescription)
        .font(.caption)
        .foregroundStyle(.secondary)

      Text("Build: \(capability.buildFlavorName)")
        .font(.caption)
        .foregroundStyle(.secondary)

      VStack(spacing: 4) {
        HStack(spacing: 4) {
          Text("Created by")
          Link("Vinny Carpenter", destination: URL(string: "https://vinny.dev/")!)
        }
        HStack(spacing: 12) {
          Link("Website", destination: AppIdentity.websiteURL)
          Link("Privacy Policy", destination: AppIdentity.privacyPolicyURL)
        }
      }
      .padding(.top, 8)

      Button {
        let diagnostics = SnapshotFormatter.diagnosticsSummary(
          buildFlavor: capability.buildFlavorName)
        SystemUtilities.copyToPasteboard(diagnostics)
        copiedDiagnostics = true
        Task {
          try? await Task.sleep(for: .seconds(2))
          copiedDiagnostics = false
        }
      } label: {
        Label(
          copiedDiagnostics ? "Copied Diagnostics" : "Copy Diagnostics",
          systemImage: copiedDiagnostics ? "checkmark" : "doc.on.doc")
      }
      .controlSize(.small)
      .padding(.top, 6)

      if UpdaterPresentation.isVisible(capability: capability, hasUpdater: updater != nil),
        let updater
      {
        Button(updater.hasPendingUpdate ? "Update Available…" : "Check for Updates…") {
          updater.checkForUpdates()
        }
        .disabled(!updater.canCheckForUpdates)
        .padding(.top, 4)
        .accessibilityIdentifier("check-for-updates-button")
      }
    }
    .padding(24)
    .frame(width: 440)
  }
}

#if DEBUG
  #Preview {
    AboutView()
  }
#endif
