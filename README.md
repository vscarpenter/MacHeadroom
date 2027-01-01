# System Headroom

System Headroom is a native macOS menu bar app that shows your top CPU and
memory consumers at a glance. Its signature trick: it collapses every
process and nested helper that belongs to one app into a single row.
Fourteen Chrome processes show up as one "Chrome" row, with a process count
and a tap to expand.

A GPU tab ranks apps by GPU time the same way, next to GPU utilization,
GPU memory, and macOS thermal state. A Drives tab shows each drive's free
space and live read/write throughput. The Direct build adds SSD wear and
drive temperature there, plus exact CPU and GPU sensor temperatures.

A Network tab shows live aggregate download and upload throughput across
active physical interfaces above every local listening port grouped by app
— one row per app with its ports as badges — so a runaway `node` or
`python` dev server squatting on port 3000 is one glance (and, in the
Direct build, one click) from gone. On portable Macs, a dedicated Power tab
surfaces battery charge, live wattage, estimated time remaining, health,
and cycle count.

Headroom History records lightweight 1-minute host rollups locally in
SQLite (7-day retention, slowing automatically in Low Power Mode) and opens
from the popover footer into a dedicated Swift Charts window (`1h`, `6h`,
`24h`, `7d`) with hover scrubbing, spike markers, and one-click CSV export.
Customize the menu bar with an Adaptive readout (automatically surfacing
whichever resource is tightest), a live hover tooltip (even in Icon-only
mode), a right-click quick menu, optional global toggle shortcut, Pin-on-top
mode with a collapsible Compact HUD strip, inline `⌘F` search/filter across
apps and listening ports, Markdown system snapshots, and optional
notifications for sustained CPU spikes, critical memory pressure, low
startup drive space, thermal throttling, and (Direct) SSD health warnings.

## Requirements

- macOS 14.0 or later to run
- Xcode 26.6 and Swift 6 to build
- No account required; process monitoring stays on your Mac
- The Direct edition uses Sparkle and makes network requests for update checks

## Building and testing

Open `SystemHeadroom.xcodeproj` in Xcode and run the SystemHeadroom scheme, or
build from the command line:

```bash
xcodebuild -project SystemHeadroom.xcodeproj -scheme SystemHeadroom -configuration Debug build
xcodebuild test -project SystemHeadroom.xcodeproj -scheme SystemHeadroom -configuration Debug -destination 'platform=macOS,arch=arm64'
```

The unit tests run hosted inside the app (`SystemHeadroomTests`, wired to
`TEST_HOST`), so they need a destination, not just a build.

## Build flavors

System Headroom has two editions from the same source: a paid, sandboxed
Mac App Store edition and a free, unsandboxed Direct download from
[macheadroom.com](https://macheadroom.com). The Direct download requires no
purchase, receipt, account, or claim token. These are distribution options;
a local build does not establish that either release is publicly available.

| | Mac App Store | Direct download |
| --- | --- | --- |
| Bundle identifier | `com.vinnycarpenter.MacHeadroom` | `com.vinnycarpenter.SystemHeadroom.Direct` |
| Sandbox | Enabled | Disabled; Hardened Runtime retained |
| Updates | Mac App Store | Sparkle automatic checks and About → Check for Updates |
| Local build | `xcodebuild -project SystemHeadroom.xcodeproj -scheme SystemHeadroom -configuration Debug build` | `./Scripts/build-direct.sh --ad-hoc` |
| Release | Archive the SystemHeadroom scheme without a Direct overlay; distribute through Xcode Organizer/App Store Connect | `./Scripts/direct-release prepare`, then `./Scripts/direct-release publish <run-directory>` |

Both editions can be installed together, but the single-instance guard keeps
only the most recently launched copy running. The popover's process controls
work in the Direct build; the About tab identifies the running edition.

For a local Direct build with no signing certificate:

```bash
# Use this override if xcode-select currently points at Command Line Tools.
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
./Scripts/fetch-sparkle.sh
./Scripts/build-direct.sh --ad-hoc
```

Omit `--ad-hoc` to use the project's development signing configuration.

For customer downloads, install a Developer ID Application certificate and its
private key through Xcode → Settings → Accounts → Manage Certificates, then
configure the automated release workflow once:

```bash
./Scripts/direct-release setup
./Scripts/fetch-sparkle.sh
./Scripts/direct-release credentials
./Scripts/direct-release doctor --online
```

`setup` saves non-secret settings in the ignored
`Configuration/DirectRelease.local.json`; exported environment values take
precedence. `credentials` opens Apple's secure terminal prompts and stores
notarization credentials in Keychain. Certificate creation remains manual.
For the sibling landing-page checkout, optionally run
`./Scripts/direct-release setup --site-config ../macheadroom.com/.env.local`
to import the existing site bucket and CloudFront distribution. Set the release
bucket separately with `setup --set DIRECT_RELEASE_BUCKET=...`.

For each release:

```bash
./Scripts/direct-release bump
./Scripts/direct-release prepare
```

`bump` increments the shared build and updates its test expectations; add
`--version 1.2` to change the marketing version. `prepare` requires the complete
test suite to pass, builds a universal Apple silicon/Intel app, notarizes and
staples the app and DMG, and stages the Sparkle appcast with signed downloads.
It prints a unique run directory under `build/direct-runs/` with logs and
`workflow.json`, and uploads nothing to the website.

After inspecting the DMG and configuring hosting, publish that exact run:

```bash
RUN='build/direct-runs/<directory-printed-by-prepare>'
./Scripts/direct-release doctor --online --publishing
./Scripts/direct-release publish "$RUN"
./Scripts/direct-release status "$RUN"
```

Publication verifies the retained DMG and uses it without rebuilding. Retry a
failed publication with the same run; use `stage <run-directory>` to retry
staging a completed notarized DMG. The runbook covers deployment settings,
hosting routes, test failures, and recovery.

Sparkle is checksum-pinned by `Scripts/fetch-sparkle.sh` and compiled and
embedded only with `Configuration/Direct.xcconfig`. Direct initializes its
updater at launch and enables automatic update checks; this does not promise
unattended installation. The App Store binary stays Sparkle-free. Signing,
release verification, hosting requirements, and the stable website download
link are in the
[Direct edition runbook](Documentation/DirectEditionRunbook.md).

The legacy App Store-purchase transfer flow has been retired; the free website
download requires no claim token or receipt verification. `ClaimService/`
retains only the minimal CloudFormation `ReleaseBucket` definition so the live
Direct download bucket stays managed without replacement. Historical design
notes remain in [DirectEditionClaimAPI.md](Documentation/DirectEditionClaimAPI.md)
and [DirectEditionSettingsOptionA.md](Documentation/DirectEditionSettingsOptionA.md).

## How it's built

- `Sampling/` reads the process table through `sysctl`, `proc_pidinfo`,
  `proc_pidpath`, and `task_name_for_pid` + `task_info(TASK_VM_INFO)`
  (physical footprint in both editions), then computes CPU percent from the
  delta between two samples. `SamplerService` is the actor that owns that
  state and its clock (while `MonitorStore` drives the timer loop and
  scopes hidden background ticks).
- `Sampling/` also reads the GPU (`GPUSampler`), drives (`VolumeSampler`),
  64-bit network counters (`NetworkSampler`), laptop battery/power
  (`PowerSampler`), and local 7-day SQLite rollups (`HistoryStore`,
  `HistoryRecorder`) using only public, sandbox-safe APIs.
  `DriveHealthSampler` reads NVMe SMART data and `SMCTemperatureSampler`
  reads CPU and GPU sensor temperatures — both need user clients the
  sandbox denies, so only the Direct build runs them (and SMC code is
  compile-gated out of App Store binaries via `DIRECT_SMC_TEMPERATURE`).
- `Grouping/` is pure. `GroupingEngine` consolidates a flat process
  list into `AppGroup` rows via parent-pid ancestry, nested `.app` bundle
  containment, `" Helper"` / non-regular child matching, and standalone
  fallback. `CPUAlertTracker` and `ResourceAlertTracker` implement the
  sustained-CPU and multi-resource alert state machines with zero syscalls.
- `App/MonitorStore.swift` is the `@Observable` bridge between the
  sampler, `HistoryRecorder`, and the UI: it ticks, pulls live app metadata
  from `NSWorkspace`, evaluates alerts, and republishes the top-10 lists.
- `App/MenuBarPresentation.swift` formats adaptive and fixed menu bar
  readouts and dynamic 2–3 line hover tooltips.
- `App/StatusBarController.swift` drives the AppKit `NSStatusItem`,
  pointer hover tracking, right-click quick menu, pinnable floating
  `NSPanel` & `CompactHUDView` strip, in-popover keyboard shortcuts, and
  cross-app/cross-Space window fronting for Settings, About, and History.
- `App/GlobalHotkeyManager.swift` handles the global toggle shortcut
  (defaults to `⌃⌥H`; configurable or removable in Settings) via
  sandbox-safe Carbon `RegisterEventHotKey` (zero Accessibility permissions
  required).
- `App/SnapshotFormatter.swift` & `Sampling/HistoryCSVExporter.swift`
  power inline row filtering (`⌘F`), Markdown system snapshots, About
  diagnostics copy, Activity Monitor handoff, and RFC-4180 CSV export.
- `App/SingleInstanceGuard.swift` keeps one copy running. A new launch
  broadcasts a takeover notice and any older instance quits, so the
  newest build always wins.
- `UI/` is the SwiftUI popover (5 tabs on desktop Macs: CPU, Memory, GPU,
  Drives, Network; 6 on laptops with Power), the dedicated resizable
  `HistoryView` charts window, and the tabbed Settings window (General,
  Help, About). A built-in glossary gives system daemons like
  `corespotlightd` a friendly name, the technical name as a subtitle,
  and a one-line explanation on hover. Porcelain Native is the default
  appearance, emphasizing headroom, app identity, and warm amber signal
  details without changing measurements. A compact classic appearance
  remains available in Settings.
- `Design/` holds the scripts that generate the app icon and the menu
  bar glyph. Edit the script and re-run it instead of touching the
  images.

## Memory accounting across editions

Both the Mac App Store and Direct editions now report **physical footprint**
matching Activity Monitor's Memory column. The Direct edition reads
`proc_pid_rusage` (`ri_phys_footprint`), while the sandboxed Mac App Store
edition reads `task_info(TASK_VM_INFO)` (`phys_footprint`) via public
`task_name_for_pid` (validated across 948/949 same-user processes inside
the shipping App Sandbox in [SANDBOX_NOTES.md](SANDBOX_NOTES.md)). If a
system or restricted process denies footprint inspection, resident size is
used only as a narrow fallback.

## Status

System Headroom is live on the Mac App Store and as a free Direct download at
[macheadroom.com](https://www.macheadroom.com). Its test suite covers the
sampler, the grouping engine, the popover, the process glossary, the
single-instance guard, the tabbed Settings window (General, Help, About), and
the brand glyph in the menu bar. The icon ships as a traditional flat iconset
for now; see [Design/AppIcon](Design/AppIcon/README.md) for the source layers
and how to upgrade it to Icon Composer.

## If you don't see the menu bar icon

On a crowded menu bar, macOS can tuck a newly launched item into Control
Center's hidden overflow section instead of the visible strip. Hold Cmd
and drag menu bar icons to check, or look for System Headroom in System
Settings > Control Center before assuming the app didn't launch.
