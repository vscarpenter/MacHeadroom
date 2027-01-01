# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

System Headroom is a native macOS menu bar app (AppKit `NSStatusItem` +
pinnable floating `NSPanel` hosting SwiftUI views, macOS 14+, Swift 6
strict concurrency) that shows top-10 CPU, memory, and GPU consumers,
collapsing every process and nested helper that belongs to one app into a
single row, plus drive headroom, live network throughput & listening ports,
laptop battery/power telemetry, adaptive menu bar readouts with dynamic
hover tooltips and right-click quick menus, pin-on-top & Compact HUD strip
modes, optional global toggle hotkey, inline search/filter, multi-resource
alerts, and a local SQLite Headroom History & Charts window with CSV export.
It ships in two editions from the same source: a paid, sandboxed Mac App
Store edition (`com.vinnycarpenter.MacHeadroom`; physical-footprint memory,
public macOS thermal state, Sparkle-free, no network, no quit UI, no SMART,
no SMC code) and a free, unsandboxed Direct edition
(`com.vinnycarpenter.SystemHeadroom.Direct`; physical-footprint memory,
Sparkle updates, quit/force-quit controls, NVMe SMART health, CPU and GPU
temperature). The original build brief is
`claude-code-prompt-menu-bar-monitor.md`; all sandbox measurements and
constraints (including why `task_name_for_pid` + `task_info(TASK_VM_INFO)`
succeeds for physical footprint inside the App Sandbox) are documented with
dated evidence in `SANDBOX_NOTES.md`.

## Build and test

```bash
xcodebuild -project SystemHeadroom.xcodeproj -scheme SystemHeadroom -configuration Debug build
xcodebuild test -project SystemHeadroom.xcodeproj -scheme SystemHeadroom -configuration Debug -destination 'platform=macOS,arch=arm64'
# One suite:
xcodebuild test ... -only-testing:SystemHeadroomTests/GroupingEngineTests
```

- Tests are hosted inside the app (`TEST_HOST`), so `xcodebuild test`
  needs the destination, not just a build, and test code runs inside the
  real sandboxed app process — sampler tests exercise the real syscalls.
  One caveat, measured Nov 13, 2026: the test action signs the host with
  extra temporary exceptions (read-only access to `/`, plus testmanagerd
  lookups). A plain Debug build has only the sandbox and
  `get-task-allow`. So a live test proves sysctl and IOKit behavior, but
  it cannot prove a file read is allowed in the shipping sandbox. Prove
  those with a standalone probe signed with only the app-sandbox
  entitlement (`Evidence/gpu-drives-spike/` has the recipe), and run
  manual checks on a plain build, not the test host.
- The app and test targets must be signed with the same development
  team (`DEVELOPMENT_TEAM` in the pbxproj, both targets). If the test
  bundle fails to load with "different Team IDs", the signing drifted.
- Version numbers live in `Configuration/Shared.xcconfig`
  (`MARKETING_VERSION`, `CURRENT_PROJECT_VERSION`) and are also pinned in
  `SystemHeadroomTests/AppIdentityTests.swift`. Use
  `./Scripts/direct-release bump` to advance both atomically.
- Under default Apple Development signing on macOS 27, 4 of 5
  `PortsSamplerLiveTests` cases fail because the socket sysctl returns empty
  tables (see `SANDBOX_NOTES.md`); Developer ID signing and CI ad-hoc
  signing pass them.

### Adding files

The Xcode project uses classic PBXGroup groups, NOT synchronized
folders. Every new source file needs four `project.pbxproj` edits:
PBXBuildFile entry, PBXFileReference entry, the owning group's
`children`, and the target's Sources build phase. Follow the existing
hand-rolled ID scheme (`E1…/E2…` test files, `H1…/H2…` UI files, etc.).

## Architecture

Data flows one way, with purity boundaries that make the interesting
logic fixture-testable:

- `Sampling/` reads the process table (`sysctl KERN_PROC_ALL`,
  `proc_pidinfo`, `proc_pidpath`, `proc_name`, and `TaskFootprintBridge.h`
  using public `task_name_for_pid` + `task_info(TASK_VM_INFO)`) and computes
  CPU percent from deltas between ticks. `SamplerService` (actor) owns all
  mutable sampling state — and owns the clock: tick timestamps are taken
  inside the actor, next to the sweep. Never pass a caller-captured
  timestamp in; a timestamp captured before an actor hop goes stale under
  contention, and dividing a sweep's CPU accrual by a near-zero wall time
  once inflated CPU percentages a thousandfold (`SamplerBurstTests` guards
  this).
- `Sampling/` also reads the GPU (`GPUSampler`), drives (`VolumeSampler`,
  `DriveHealthSampler`), 64-bit network interface counters
  (`NetworkCountersBridge.h` / `NetworkSampler`), laptop battery/power
  (`PowerSampler`), and local 7-day SQLite headroom history
  (`HistoryStore`, `HistoryRecorder`). Each has a pure half that fixtures
  test: `GPUStatsParser`, `GPUDelta`, `VolumeClassifier`,
  `DiskActivityDelta`, `NetworkInterfaceClassifier`, `NetworkDelta`,
  `PowerParser`, `HistoryMinuteAccumulator`. `SamplerService` keeps the
  previous counters and computes the deltas with the same clock as the CPU
  delta.
- `Sampling/TemperatureSampler.swift` reads CPU and GPU temperature
  from the SMC (`Tp`, `Te`, `Tg`, plus M3 `Tf` P-core/GPU keys), Direct
  build only (`DIRECT_SMC_TEMPERATURE`). `TemperatureSelector` is its pure
  half, and `SamplerService` paces the read. Both editions also read
  `ProcessInfo.processInfo.thermalState` (`ThermalStateLevel`).
- `Grouping/` is pure — no syscalls, no AppKit. `GroupingEngine`
  resolves each process to an app via parent-pid ancestry, nested `.app`
  bundle-path containment, `" Helper"` / non-regular child consolidation,
  and standalone fallback. `CPUAlertTracker` and `ResourceAlertTracker`
  handle sustained CPU and multi-resource alert state machines.
- `App/MonitorStore.swift` (`@MainActor @Observable`) bridges sampler
  to UI: runs the timer, pulls `NSWorkspace` metadata (including bundle
  path and activation policy), publishes the top-10 lists, and coordinates
  the low-power `HistoryRecorder` (10s normal / 60s Low Power Mode, on by
  default in the live app, disabled by default in unit tests unless
  requested). Live polling runs while the popover is open,
  `menuBarDisplayMode != .iconOnly`, or any alert is enabled (scoped to
  `.hostCPUOnly`, `.hostMetrics`, `.processesAndHost`, or `.full`); Swift
  property observers don't fire in `init`, so launch-time behavior that
  depends on a stored preference must be triggered explicitly there.
- `App/MenuBarPresentation.swift` formats the adaptive and fixed menu bar
  readouts (`iconOnly`, `adaptive`, `cpuPercent`, `memoryHeadroom`,
  `network`, `battery`, `temperature`) and the dynamic 2–3 line hover
  tooltip (`tooltip(...)`).
- `App/StatusBarController.swift` owns the AppKit `NSStatusItem`, pointer
  hover tracking (`NSTrackingArea` triggering on-demand host-only tooltip
  refreshes when stale > 4s), right-click quick `NSMenu`, pinnable floating
  `HeadroomPanel: NSPanel` (`.floating`, `.canJoinAllSpaces`,
  `.fullScreenAuxiliary`, draggable, plus `CompactHUDView` ticker sizing),
  in-panel keyboard shortcuts (`1`–`6`, `⌘P`, `⌘R`, `⌘H`, `⌘F`, `⌘,`,
  `Esc`), and `WindowCoordinator` (Settings/About & History `NSWindow`s).
  `SystemHeadroomApp` skips creating `StatusBarController` when
  `XCTestConfigurationFilePath` is set so hosted unit tests stay isolated.
- `App/GlobalHotkeyManager.swift` registers the global toggle shortcut
  (`GlobalHotkeyPreset`, defaults to `⌃⌥H` and can be customized or turned
  off in Settings) via public Carbon `RegisterEventHotKey` (zero
  Accessibility permissions, App Sandbox–safe).
- `App/SnapshotFormatter.swift` holds pure `PopoverFilter` row filtering,
  Markdown system snapshot & About diagnostics formatting, and
  `SystemUtilities` (pasteboard copy + Activity Monitor handoff).
- `Sampling/HistoryCSVExporter.swift` serializes `HistoryRollupRow`
  timelines to RFC-4180 CSV for the History window's Export button.
- `App/SingleInstanceGuard.swift`: every launch broadcasts a takeover
  notice over `DistributedNotificationCenter`; older instances quit, so
  the newest launch always wins. Practical effect: to redeploy a new
  build, just build and `open` it — no pkill or scripted quit needed.
- `UI/` is the popover, the dedicated resizable `HistoryView` window
  (`Headroom History`, opened from the popover footer via
  `SettingsWindowPresenter`), settings (tabbed: General, Help, About), the
  process glossary, and the menu bar glyph. The popover has two skins
  (Classic in `PopoverView`, Porcelain in `PorcelainPopoverView` plus its
  supporting `Porcelain*` files), showing 5 tabs on desktop Macs (CPU,
  Memory, GPU, Drives, Network) and 6 on laptops (adding Power); any new
  tab must exist in both skins. `UI/StatRow.swift` builds the GPU, Drives,
  Network, and Power rows as plain values so both skins draw the same
  strings.

## Hard-won constraints (violating these reintroduces fixed bugs)

- **Popover ideal height must not depend on list content.**
  `MenuBarExtra(.window)` sizes its panel once, at open, before the
  first sample lands, and never grows it. The list region has a fixed
  height for this reason; `PopoverLayoutTests` asserts the invariant
  (equal intrinsic height, empty vs populated store).
- **Process names are truncated to 16 characters** (`kinfo_proc.p_comm`,
  `MAXCOMLEN`). `ProcessGlossary` stores and looks up keys in truncated
  form; any name-matching logic must account for this.
- **Sandbox boundaries** (measured, see `SANDBOX_NOTES.md`): same-user
  processes expose CPU ticks (`proc_pidinfo`), executable paths
  (`proc_pidpath`), 31-byte names (`proc_name`), and physical footprint
  (`task_name_for_pid` + `task_info(TASK_VM_INFO)` — 948/949 same-user
  processes inside the shipping App Sandbox, always calling
  `mach_port_deallocate`). `proc_pid_rusage` remains EPERM for non-self in
  the sandbox, and root/other-user processes stay invisible. 64-bit network
  counters (`NET_RT_IFLIST2`) and `IOPowerSources`/`AppleSmartBattery`
  properties are sandbox-safe (desktop Macs still expose an
  `AppleSmartBattery` node with `BatteryInstalled = 0`, so gate Power UI on
  an installed battery).
- **Branding**: The product name is **System Headroom** (**System Headroom
  Direct** for the Direct build). Porcelain Native is the default warm-surface
  skin (tokens in `.ui-craft/tokens.md` / `UI/PorcelainPalette.swift`), with a
  Classic compact alternative in Settings; keep both skins free of character
  imagery or distorted telemetry. The menu
  bar glyph and app icon are generated by committed scripts in `Design/`
  (do not hand-edit the PDFs/PNGs; edit the script and re-run).
- **Termination is capability-gated.** The App Sandbox denies every way
  to quit or kill another process (measured July 26, 2026; see the
  SANDBOX_NOTES.md addendum). Quit UI must stay behind
  `MonitorStore.canTerminate` and only the unsandboxed Direct build
  (`Scripts/build-direct.sh`) has it. Do not add termination UI to the
  Mac App Store build.
- **Launch at login obeys Mac App Store consent rules.** In the Mac App
  Store build (`!DIRECT_EDITION`), `SMAppService.mainApp.register()` is
  never called automatically at launch: **Launch at login** remains opt-in
  in Settings → General, and a one-time dismissible opt-in banner appears
  inside the popover's fixed-height list region until enabled or dismissed.
  In the Direct build (`DIRECT_EDITION`), `MonitorStore.configureLaunchAtLoginOnStartup()`
  auto-registers once on first launch (persisting `didAttemptDirectAutoLaunchAtLogin`
  so manual opt-outs are never overridden) and suppresses the popover banner
  when already enabled.
- **Opening secondary windows (Settings, About, History, Force Quit, Sparkle) must force cross-app activation and active-Space placement.**
  The app is `LSUIElement` and `HeadroomPanel` is a non-activating panel, so
  cooperative `NSApp.activate()` can be silently ignored during menu or
  panel dismissal while another regular app is frontmost, leaving About or
  Settings buried behind Chrome/Xcode or stranded on another Space.
  `WindowCoordinator` owns AppKit `NSWindow`s for Settings/About and History
  and raises them via `SettingsWindowPresenter.present(window:)` (adds
  `.moveToActiveSpace`, deminiaturizes, activates with
  `ignoringOtherApps: true`, `orderFrontRegardless()`, `makeKeyAndOrderFront`,
  plus a next-runloop re-raise pass). `SettingsWindowPresenterTests` pins
  the open-then-activate contract.
- **Launch must start the updater.** `UpdaterProvider.shared` is a lazy
  static, so nothing constructs Sparkle's controller — which schedules
  background checks from its own init — until something reads it. When
  the About tab was its only reader, a Direct build ran 105 seconds with
  zero requests to its feed despite `SUEnableAutomaticChecks`, while Help
  promises the edition "keeps itself up to date". `SystemHeadroomApp.init`
  calls `UpdaterProvider.startBackgroundChecks()`; verified against a
  localhost appcast (feed fetched within 5s of launch).
- **Sparkle exists only in the Direct flavor** — compile-gated via
  `DIRECT_EDITION` in `Direct.xcconfig` (vendored by
  `Scripts/fetch-sparkle.sh`). The App Store binary/bundle must stay
  Sparkle-free (test-pinned in `UpdaterGatingTests`). Custom Info.plist
  keys must ride the merged `SystemHeadroom/Info.plist` /
  `InfoDirect.plist` files — `INFOPLIST_KEY_` passthrough silently drops
  keys Xcode doesn't know, and a script phase must never mutate the
  generated Info.plist (Xcode regenerates it on its own schedule).
- **Port enumeration is sysctl-only.** Under the App Sandbox,
  `proc_pidinfo(PROC_PIDLISTFDS)` is EPERM for every non-self process
  and `bind()` is EPERM outright, so ports come from
  `net.inet.{tcp,udp}.pcblist_n` — hand-copied xnu layouts in
  `PortTableABI.h`, which MUST stay inside `#pragma pack(4)` and whose
  entries emit INPCB-first — and the live test's oracle is netstat, not
  a self-bound listener. Measured Aug 1, 2026; see the SANDBOX_NOTES.md
  ports addendum before "fixing" any of this.
- **GPU and drive readings are registry properties only.** Under the
  App Sandbox, reading an IORegistry property is allowed and opening a
  user client is not (measured Nov 13, 2026; see the SANDBOX_NOTES.md
  addendum). GPU utilization, GPU memory, per-process GPU time, and disk
  byte counters are properties. NVMe SMART and IOReport need a user
  client. Drive health stays behind `DriveHealthCapability`, and only
  the unsandboxed Direct build reads it. Do not add SSD health or drive
  temperature to the Mac App Store build.
- **CPU and GPU temperature come from SMC key families (`Tp`, `Te`, `Tg`,
  plus M3 `Tf` P-core/GPU keys).** Measured on an M4 Pro on Dec 20, 2026
  (`Evidence/temperature-spike/`). A `Tp` key reads below 10 or exactly
  40.0 while its cores sleep, so `TemperatureSelector` drops those values;
  do not "fix" the 40.0 rule. The reading is the hottest key, which is the
  higher of each sensor's variants. The private HID sensors hold no CPU or
  GPU name and cost 93 ms a sweep. The SMC read opens a user client, and
  the sandbox refuses it with `kIOReturnNotPermitted`, so both `SMCBridge.h`
  and `SMCTemperatureSampler` are compile-gated behind
  `DIRECT_SMC_TEMPERATURE` (set in `Direct.xcconfig`) as well as
  runtime-gated behind `TemperatureCapability`, keeping `AppleSMC` out of
  the App Store binary (pinned by
  `TemperatureLiveTests.appStoreBuildHasNoSMCCode`). One read is about
  25 ms, so `SamplerService` runs it at most once per 4 seconds, on full
  ticks only. Both editions also read macOS's public
  `ProcessInfo.thermalState`.
- **Two drive reads are paced, not per-tick.** Finder's free-space
  figure (`volumeAvailableCapacityForImportantUsage`) measured about
  11 ms a call, and SMART opens a user client on the drive.
  `SamplerService` runs both on the first tick and then once per 60
  seconds. The rest of the hardware sweep is about 2 ms once warm,
  and 5,000 sweeps in a scratch harness leaked no memory or Mach ports.
- **The bridging header is `Sampling/BridgingHeader.h`,** set in
  `Shared.xcconfig` and in both test configurations. It includes
  `PortTableABI.h` (layouts untouched), `NVMeSMARTBridge.h`,
  `SMCBridge.h`, `TaskFootprintBridge.h`, and `NetworkCountersBridge.h`.

## Verifying UI changes on this machine

This dev environment has no Screen Recording or Accessibility
permission: no screenshots, no synthetic clicks. What works:

- `lsappinfo info -only pid "System Headroom"` and `ps` for liveness;
  `/usr/bin/log show --info --debug --predicate 'process == "System Headroom"'`
  for the unified log (plain `log` is shadowed by a zsh builtin).
- To exercise the sampling loop headless, direct-exec the binary from
  the shell (sandbox still applies; env vars inherit). `print()` output
  is block-buffered when redirected — quit the app gracefully via
  AppleScript so stdio flushes; `kill` drops it.
- `defaults write com.vinnycarpenter.MacHeadroom …` from the shell hits
  `~/Library/Preferences`, which the sandboxed App Store app never reads; its
  real prefs are in `~/Library/Containers/com.vinnycarpenter.MacHeadroom/`.
  (The unsandboxed Direct edition uses `com.vinnycarpenter.SystemHeadroom.Direct`
  in `~/Library/Preferences`.)
- `PopoverVisualTests` renders every tab to PNG, but the sandboxed test
  host writes inside its container, which this shell cannot read. Run
  that suite in an unsandboxed host and read the `UI_RENDER` paths from
  the log: add `-derivedDataPath build/unsandboxed-tests
  ENABLE_APP_SANDBOX=NO
  CODE_SIGN_ENTITLEMENTS=SystemHeadroom/SystemHeadroomDirect.entitlements
  -only-testing:SystemHeadroomTests/PopoverVisualTests`. The same host
  runs the one live test the sandbox denies (`DriveHealthTests`). Do not
  run the whole suite this way: several tests assert the sandbox is on.
- Final visual confirmation is Vinny's — ask rather than guess. A newly
  launched menu bar icon can land in Control Center's hidden overflow
  area on a crowded menu bar (README documents this gotcha).

## Design docs

Approved feature designs go in `docs/superpowers/specs/` as
`YYYY-MM-DD-<topic>-design.md` and are committed. The app icon and menu
bar glyph each have a README under `Design/` explaining regeneration.

## External

- Landing page: https://www.macheadroom.com
- Author: Vinny Carpenter — https://vinny.dev/
