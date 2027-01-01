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

## Resuming from here (January 1, 2027)

System Headroom **2.1.0 (23)** is implemented and verified on branch
`feature/v2.1.0` (branched from `main` @ `7c3bdd7`). System Headroom
**2.0.0 (22)** is live on macheadroom.com (Direct) and uploaded to App Store
Connect (Mac App Store), with refreshed 2.0.0 screenshots on both the repo
and `macheadroom.com`.

Done for 2.1.0 (23):

- **AppKit `StatusBarController` & Pin Mode:** Replaced SwiftUI
  `MenuBarExtra` with a public AppKit `NSStatusItem` + pinnable floating
  `HeadroomPanel: NSPanel` (`Pin` toggle / `⌘P`). Pinning keeps the panel
  floating above normal and full-screen windows across Spaces (`.floating`,
  `.canJoinAllSpaces`, `.fullScreenAuxiliary`), draggable anywhere on
  screen, with live sampling active until unpinned or dismissed. Added a
  collapsible **Compact HUD Strip** (`CompactHUDView`, 400×46) while pinned.
- **Reliable Window Fronting & Direct About:** Replaced cooperative-only
  window activation with `WindowCoordinator` + upgraded
  `SettingsWindowPresenter.present(window:)` (`.moveToActiveSpace`,
  `NSApp.activate(ignoringOtherApps: true)`, `orderFrontRegardless()`,
  `makeKeyAndOrderFront`, and a next-runloop re-raise pass) so Settings,
  About, History, Force Quit confirmation, and Sparkle update dialogs never
  appear buried behind Chrome/Xcode or on another Space. Added direct
  **About System Headroom** menu items and **Copy Diagnostics** in
  `AboutView`.
- **Apple HIG Menu Bar Hover Tooltip:** Added `MenuBarPresentation.tooltip`
  and `StatusButtonHoverView` (`NSTrackingArea`) triggering an on-demand
  host-only refresh when stale (> 4s), so hovering over the menu bar icon
  surfaces live CPU, memory headroom & pressure, network, battery, and
  thermal telemetry even in `Icon only` mode (toggleable in Settings).
- **All 7 Convenience Features:**
  - Right-click / Control-click menu bar quick `NSMenu` (Pin/Unpin, Compact
    HUD, History, Menu Bar Readout submenu, Copy System Snapshot, Open
    Activity Monitor, Settings, About, Quit).
  - Sandbox-safe **Global Toggle Shortcut** (`GlobalHotkeyManager` via
    Carbon `RegisterEventHotKey`, defaults to `⌃⌥H`, zero Accessibility
    permissions, customizable or disableable in Settings).
  - **Launch at Login onboarding:** Kept opt-in in Settings for Mac App
    Store compliance with a one-time dismissible opt-in banner inside the
    popover (zero height change), while the Direct edition auto-enables
    once on first launch without overriding later manual opt-outs.
  - In-popover keyboard shortcuts (`1`–`6` tabs, `⌘P`, `⌘R`, `⌘H`, `⌘F`,
    `⌘,`, `Esc`) guarded against active search-field typing.
  - Inline **Quick Search / Filter (`⌘F`)** across CPU, Memory, GPU, and
    Network listening ports inside the fixed-height list container (zero
    popover height change).
  - **Copy System Snapshot** (Markdown summary in `⋯` and right-click menus)
    & **History CSV Export** (`HistoryCSVExporter` + `NSSavePanel` toolbar
    button in `HistoryView`).
  - **Row Quick-Copy** (`Copy App Name`, `Copy PID` in both editions) &
    **Open Activity Monitor** handoff.
  - **Compact Pinned HUD Strip** (`CompactHUDView`).

Next:

- Live-test the local Direct 2.1.0 (23) build (Pin mode across Spaces,
  Compact HUD drag/expand, About window fronting over Chrome/Xcode, hover
  tooltip in Icon-only mode, right-click quick menu, global hotkey, `⌘F`
  filter, and CSV export).
- Push `feature/v2.1.0`, open PR, merge to `main`, and cut Direct + Mac App
  Store 2.1.0 (23) releases when ready.

Blockers: none. Things to know.

- Next release after 2.1.0 (23) needs build 24 or higher.
- The untracked `input/` folder trips `direct-release`'s clean-tree
  check (`--allow-dirty` needed while it remains).
- The shell exports `AWS_PROFILE=default`; Direct publishes used
  `AWS_PROFILE=personal`.
- The Developer ID Application certificate expires February 1, 2027.
  Direct releases signed after that date need a new one.

Assumptions:

- A shell outside `Aqua` can never sign with a keychain identity.
  `launchctl managername` reports `Aqua` in the desktop session.
