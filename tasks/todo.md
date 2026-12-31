# System Headroom — Current Tasks

Release state and operational details live in `Documentation/DirectEditionRunbook.md`
and local ignored `build/` artifacts (`build/direct-runs/*/workflow.json`,
`Configuration/DirectRelease.local.json`). Do not record live AWS resource IDs,
bucket names, or CloudFront distribution IDs here.

## Open follow-ups (macOS required)

- **Refresh `App-Store-Screenshots/`** — recapture all 4 marketing screenshots
  against the current 5-tab UI (CPU, Memory, GPU, Drives, Ports), showing the
  memory pressure badge, `RSS` qualification on App Store memory values, real
  app icons, and an uncropped expanded multi-process row.
- **Verify Tracks 2–5 on macOS / CI** — run `xcodebuild test`, the App Store
  `Release` build, and `Scripts/fetch-sparkle.sh && Scripts/build-direct.sh --ad-hoc`,
  plus spot-check `rusage_info_v2` CPU readings in a live Direct build and
  `PopoverVisualTests` renders in light/dark/Increase Contrast.
- **Optional AWS stack cleanup** — when ready, inspect a CloudFormation change
  set for the slimmed `ClaimService/template.yaml` (see `ClaimService/README.md`
  for the retained `ClaimsTable` orphan, deleted secret/Lambdas/API, and
  out-of-band CloudFront OAC bucket policy).

## Resuming from here (December 30, 2026)

Direct 1.7.0 (21) is published from `65d85f5`. Mac App Store 1.7.0 (21)
has been archived and uploaded to App Store Connect with the SMC
temperature code compile-gated out of App Store binaries.

Done:

- Compile-gated `SMCBridge.h` and `SMCTemperatureSampler` behind
  `DIRECT_SMC_TEMPERATURE` (set in `Configuration/Direct.xcconfig`,
  separate from `DIRECT_EDITION` so unsandboxed tests can opt in without
  Sparkle).
- Verified the universal (`arm64` + `x86_64`) App Store archive and
  Release binary carry zero `Sparkle`, `AppleSMC`,
  `SMCTemperatureSampler`, `HeadroomSMCOpen`, `IOServiceOpen`, or
  `IOConnectCallStructMethod` strings or undefined symbols; verified the
  Direct `--ad-hoc` build still includes them and all 88 script tests
  pass.
- Pinned the App Store binary-absence check in
  `TemperatureLiveTests.appStoreBuildHasNoSMCCode` and
  `.github/workflows/xcode-build-and-test.yml`.
- Archived and uploaded Mac App Store **1.7.0 (21)**
  (`com.vinnycarpenter.MacHeadroom`) to App Store Connect; SPI analysis
  and upload succeeded (`build/appstore/1.7.0-21/` holds `archive.log`,
  `exportOptions.plist`, `upload.log`, `whats-new.txt`, and
  `System Headroom.xcarchive`).
- Drafted Mac App Store 1.7.0 release notes in
  `build/appstore/1.7.0-21/whats-new.txt` covering all App Store changes
  since 1.6.0 (18).

Next:

- In App Store Connect, attach build `21` to version `1.7.0` once
  processing finishes, paste `build/appstore/1.7.0-21/whats-new.txt`,
  and submit for App Review.
- Push the local commits on `main` (or open a PR if preferred).
- Open the popover in an installed Direct 1.7.0 and confirm CPU and GPU
  temperatures appear (unified log should show a `hardware` line
  starting `"SMC lists"`), plus Vinny's Direct install/update checks
  from the runbook if not yet completed.

Blockers: none. Things to know.

- The next release (Direct or App Store) needs build 22 or higher.
- The local ad-hoc `xcodebuild test` run passed 321 of 323 tests
  (including all 5 Temperature suites); the 2 `PortsSamplerLiveTests`
  netstat-oracle cases returned empty from `/usr/sbin/netstat` under
  local ad-hoc signing while the parser read 45 listeners.
- The untracked `input/` folder trips `direct-release`'s clean-tree
  check (`--allow-dirty` needed while it remains).
- The shell exports `AWS_PROFILE=default`; Direct publishes used
  `AWS_PROFILE=personal`.
- The Developer ID Application certificate expires February 1, 2027.
  Direct releases signed after that date need a new one.

Assumptions:

- Keeping Mac App Store at `1.7.0 (21)` aligns both editions on the same
  version/build since App Store Connect had not previously received
  build `21` (last local archive was `1.6.0 (18)`).
- A shell outside `Aqua` can never sign with a keychain identity.
  `launchctl managername` reports `Aqua` in the desktop session.
