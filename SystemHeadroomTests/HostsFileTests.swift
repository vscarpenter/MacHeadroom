import Foundation
import Testing

@testable import SystemHeadroom

@Suite("Hosts file parsing")
struct HostsFileTests {
  @Test("Loopback names are collected, de-duplicated, sorted, and localhost is dropped")
  func parsesLoopbackNames() {
    let contents = """
      # Host Database
      127.0.0.1       localhost
      255.255.255.255 broadcasthost
      ::1             localhost
      fe80::1%lo0     localhost
      0.0.0.0 ads.example.com
      127.0.0.1 localhost.localdomain
      127.0.0.1 dev.local # trailing comment
      127.0.0.1  home.vinny.dev gsd.home.vinny.dev
      ::1 gsd.home.vinny.dev

      """
    #expect(
      HostsFile.loopbackNames(in: contents) == ["dev.local", "gsd.home.vinny.dev", "home.vinny.dev"])
  }

  @Test("A file with only the stock entries yields no names")
  func stockFileIsEmpty() {
    let contents = "127.0.0.1 localhost\n255.255.255.255 broadcasthost\n::1 localhost\n"
    #expect(HostsFile.loopbackNames(in: contents).isEmpty)
  }

  @Test("Commented-out loopback entries are ignored regardless of leading whitespace")
  func commentedLoopbackLinesIgnored() {
    let contents = """
      # 127.0.0.1 commented.local
      #127.0.0.1 tight.local
      # ::1 v6comment.local
         # 127.0.0.1 indented.local
      127.0.0.1 active.local
      """
    #expect(HostsFile.loopbackNames(in: contents) == ["active.local"])
  }

  @Test("Hostnames are case-folded when filtering stock entries and deduplicating")
  func caseFoldsNames() {
    let contents = """
      127.0.0.1 LOCALHOST Localhost.Localdomain BROADCASTHOST
      127.0.0.1 Dev.Local
      ::1 dev.local
      """
    #expect(HostsFile.loopbackNames(in: contents) == ["dev.local"])
  }

  @Test("Invalid UTF-8 lines or comments do not discard valid entries")
  func skipsInvalidUTF8Lines() {
    var data = Data("127.0.0.1 first.local # ".utf8)
    data.append(contentsOf: [0xFF, 0xFE])
    data.append(Data("\n127.0.0.1 bad".utf8))
    data.append(contentsOf: [0xFF])
    data.append(Data(".local\n127.0.0.1 second.local\n".utf8))
    #expect(HostsFile.loopbackNames(in: data) == ["first.local", "second.local"])
  }
}

/// Live read inside the sandboxed TEST_HOST. Note that `xcodebuild test` grants
/// a temporary read-only `/` exception (see `CLAUDE.md`), so this verifies the
/// helper against the live file format rather than proving shipping-sandbox
/// access to `/etc/hosts` (prove that with a standalone sandbox-only probe).
@Suite("Hosts file live")
struct HostsFileLiveTests {
  @Test("Sandboxed read of /etc/hosts returns a list")
  func sandboxedRead() throws {
    let names = try #require(HostsFile.readLoopbackNames())
    #expect(names.allSatisfy { !$0.isEmpty && !$0.contains(" ") })
  }
}

@Suite("Store hostname aliases")
@MainActor
struct StoreHostnamesTests {
  @Test("Opening the popover loads the loopback names asynchronously through the injected reader")
  func popoverLoadsNames() async throws {
    let suiteName = "com.vinnycarpenter.SystemHeadroomTests.hosts.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let store = MonitorStore(
      defaults: defaults, capability: .sandboxed,
      terminator: ProcessTerminator(
        runningApplication: { _ in nil },
        currentStartIdentity: { _ in nil },
        sendSignal: { _, _ in 0 }),
      alertDelivery: RecordingAlertDelivery(),
      hostnamesReader: { ["gsd.home.vinny.dev"] })

    #expect(store.localHostnames.isEmpty)
    store.popoverDidAppear()
    defer { store.popoverDidDisappear() }
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while store.localHostnames.isEmpty, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(store.localHostnames == ["gsd.home.vinny.dev"])
  }
}
