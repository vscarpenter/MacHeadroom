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

## Resuming from here (December 20, 2026)

Direct 1.7.0 (21) is published from `65d85f5`, which is `main`. PR #20
merged the temperature feature and the bump before the release, so the
repo already matches the published build.

Done:

- Published Direct 1.7.0 (21) on December 20. The run is
  `build/direct-runs/20261220-140809-v1.7.0-21`, and its
  `workflow.json` reads "published".
- `prepare` passed 88 script tests, 34 appcast checks, and 324 Swift
  tests in 53 suites under Developer ID signing. Apple accepted both
  notarizations.
- Launched the notarized app from the mounted DMG before publishing. It
  ran 4 minutes 31 seconds with no faults, held 68 MB, and quit cleanly.
- Checked the public site after the publish. The manifest and the
  appcast report 1.7.0 (21). The stable and versioned DMGs return 200
  at 3,240,150 bytes. The stable download matches the notarized DMG
  byte for byte, and Gatekeeper accepts it as notarized. The public
  appcast verifies against the pinned EdDSA key.
- The 1.6.2 (20) DMG still answers at its versioned URL.

Next:

- Open the popover in an installed 1.7.0 and confirm the CPU and GPU
  temperatures appear. Nothing has read the SMC from the notarized
  binary yet. The sandboxed test host skips that test, and the app
  reads temperature only while the popover is open. The unified log
  should then hold one `hardware` line that starts "SMC lists".
- Vinny's install checks from the runbook. An installed 1.6.2 (20)
  should offer 1.7.0 (21) through Check for Updates. The landing-page
  button should download a DMG that opens and installs normally.
- Restart the preferences daemon on the release Mac before those
  checks. The first item under "things to know" explains why.
- The App Store edition is a separate archive and upload. Nobody has
  archived 1.7.0 (21) for it, and I did not check what the store
  carries. The commits since 1.6.2 (20) add only the temperature
  feature, which the App Store build never shows.

Blockers: none. Five things to know.

- The preferences daemon on the release Mac was failing on December 20,
  for every app. The smoke run logged three refused preference writes
  ("Path not accessible"). The unified log held 42,516 such errors in
  three hours from dozens of processes, Apple's own among them.
  `defaults read -g` failed from the shell too. `~/Library/Preferences`
  held 70,599 files, most of them test suites that other projects left
  behind. I did not prove those files cause the errors, and I changed
  nothing. Until `cfprefsd` restarts, apps on that Mac may not save
  settings.
- The next release needs build 22 or higher.
- The run used `--allow-dirty`. The untracked `input/` folder trips the
  clean-tree check, so `release.json` records `git_dirty: true`. The
  tracked source matched `65d85f5` exactly.
- The shell still exports `AWS_PROFILE=default`. Both commands ran with
  an `AWS_PROFILE=personal` prefix.
- The Developer ID Application certificate expires February 1, 2027.
  Releases signed after that date need a new one.

Assumptions:

- "Deploy the direct version" meant `prepare` and `publish` in one
  pass, as on December 18 and 19. I did not stop between them.
- A shell outside `Aqua` can never sign with a keychain identity. If
  the signing keys are ever pre-authorized for codesign, revisit the
  check, because it would block a setup that works.
- The check trusts `launchctl managername`. Measured values are `Aqua`
  in Terminal.app, `System` in a Rex pane, and `Background` over SSH.
