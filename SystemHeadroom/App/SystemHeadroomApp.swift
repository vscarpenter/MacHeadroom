import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  let store: MonitorStore
  private var statusBarController: StatusBarController?
  private let instanceGuard = SingleInstanceGuard()

  private var isRunningUnitTests: Bool {
    ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
  }

  override init() {
    let runningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    self.store = MonitorStore(startsHistoryRecorder: !runningTests)
    super.init()
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    guard !isRunningUnitTests else { return }
    instanceGuard.activate()
    UpdaterProvider.startBackgroundChecks()
    store.configureLaunchAtLoginOnStartup()
    statusBarController = StatusBarController(store: store)
  }

  func applicationWillTerminate(_ notification: Notification) {
    statusBarController?.tearDown()
    statusBarController = nil
  }
}

@main
struct SystemHeadroomApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

  var body: some Scene {
    Settings {
      SettingsView(store: appDelegate.store)
    }
  }
}
