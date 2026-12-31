# System Headroom — Current Tasks

Release state and operational details live in `Documentation/DirectEditionRunbook.md`
and local ignored `build/` artifacts (`build/direct-runs/*/workflow.json`,
`Configuration/DirectRelease.local.json`). Do not record live AWS resource IDs,
bucket names, or CloudFront distribution IDs here.

## Open follow-ups (macOS required)

- **Refresh `App-Store-Screenshots/`** — recapture marketing screenshots
  against the 2.0.0 UI (CPU, Memory, GPU, Drives, Network, laptop Power,
  and the Headroom History window), showing physical-footprint memory, the
  memory pressure badge, adaptive menu bar readout, real app icons, and an
  uncropped expanded multi-process row.
- **Verify Tracks 2–5 on macOS / CI** — run `xcodebuild test`, the App Store
  `Release` build, and `Scripts/fetch-sparkle.sh && Scripts/build-direct.sh --ad-hoc`,
  plus spot-check `rusage_info_v2` CPU readings in a live Direct build and
  `PopoverVisualTests` renders in light/dark/Increase Contrast.
- **Optional AWS stack cleanup** — when ready, inspect a CloudFormation change
  set for the slimmed `ClaimService/template.yaml` (see `ClaimService/README.md`
  for the retained `ClaimsTable` orphan, deleted secret/Lambdas/API, and
  out-of-band CloudFront OAC bucket policy).

## Resuming from here (December 30, 2026)

System Headroom **2.0.0 (22)** is implemented and verified on branch
`feature/v2.0.0` (built on top of PR #23 `chore/appstore-1.7.0-smc-gate`).
Direct 1.7.0 (21) is live on macheadroom.com and Mac App Store 1.7.0 (21)
was uploaded to App Store Connect.

Done for 2.0.0 (22):

- **Phase 0 (Sandbox & Hardware Verification):** Validated
  `task_name_for_pid` + `task_info(TASK_VM_INFO)` physical footprint
  (948/949 same-user processes), `proc_pidpath` + 31-byte `proc_name`,
  64-bit `NET_RT_IFLIST2` network counters, `IOPowerSources` /
  `AppleSmartBattery` (including the desktop `BatteryInstalled = 0` guard),
  and ~39 µs/sample local SQLite WAL history overhead inside the shipping
  App Sandbox (`SANDBOX_NOTES.md`, `Evidence/v2-power-network-spike/`).
- **Phase 1 (Accuracy & Thermal Parity):** Both App Store and Direct now
  report physical footprint (`TaskFootprintBridge.h`); nested `.app` / XPC
  helpers consolidate under their parent app in `GroupingEngine`; public
  macOS `ProcessInfo.thermalState` surfaces on GPU and CPU views across
  both editions; M3 `Tf` P-core/GPU keys added to `TemperatureSampler`.
- **Phase 2 (Network & Laptop Power):** Upgraded Ports → **Network** with
  live 64-bit Up/Down throughput above Listening Ports (`NetworkSampler`,
  `NetworkCountersBridge.h`), and added a laptop-only **Power** tab
  (`PowerSampler`) hidden on desktop Macs across both Porcelain and Classic
  skins.
- **Phase 3 (Adaptive Menu Bar & Multi-Resource Alerts):** Added
  `MenuBarPresentation` (`Icon only`, `Adaptive`, `CPU %`, `Memory headroom`,
  `Network`, `Battery`, `Temperature`) and `ResourceAlertTracker` (Critical
  memory pressure, Low startup drive space < 20 GB, Thermal throttling,
  Direct NVMe SMART warnings), plus per-app Mute CPU Alerts via row context
  menu and Settings reset.
- **Phase 4 (Headroom History & Spike Replay):** Added local zero-dependency
  SQLite WAL `HistoryStore`, low-power `HistoryRecorder` (10s normal / 60s
  Low Power Mode, on by default, 7-day retention), and a dedicated
  resizable Swift Charts `HistoryView` window (`1h`/`6h`/`24h`/`7d`, hover
  scrubbing, spike culprit markers) opened from the popover footer.
- **Phase 5 (2.0.0 Polish & Dual-Edition Verification):** Added
  `NSPrivacyAccessedAPICategorySystemBootTime` (`35F9.1`) to
  `PrivacyInfo.xcprivacy`, updated `CLAUDE.md` and `README.md`, bumped to
  `2.0.0 (22)`, and verified the full sandboxed test suite, unsandboxed
  live tests, universal App Store Release build (zero Sparkle / AppleSMC
  symbols), universal Direct `--ad-hoc` build, and Python/Swift script
  tests.

Next:

- Push `feature/v2.0.0` and open a PR (or merge after review).
- Cut Direct **2.0.0 (22)** (`./Scripts/direct-release prepare` / `publish`)
  and archive/upload Mac App Store **2.0.0 (22)** to App Store Connect when
  ready (after 1.7.0 finishes review or superseding build 21).
- Spot-check the live UI on a MacBook (verify the 6-tab laptop Power tab
  and History charts window) and refresh `App-Store-Screenshots/` for 2.0.0.

Blockers: none. Things to know.

- Next release after 2.0.0 (22) needs build 23 or higher.
- The untracked `input/` folder trips `direct-release`'s clean-tree
  check (`--allow-dirty` needed while it remains).
- The shell exports `AWS_PROFILE=default`; Direct publishes used
  `AWS_PROFILE=personal`.
- The Developer ID Application certificate expires February 1, 2027.
  Direct releases signed after that date need a new one.

Assumptions:

- A shell outside `Aqua` can never sign with a keychain identity.
  `launchctl managername` reports `Aqua` in the desktop session.
