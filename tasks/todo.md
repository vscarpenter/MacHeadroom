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

## Resuming from here (December 18, 2026)

Branch `fix/build-direct-desktop-session-check` sits on `main` at
`2d6590e`. It is local and not pushed. PRs #13 and #14 are merged.

Done:

- Found why `Scripts/build-direct.sh` fails without `--ad-hoc`. Rex
  Server runs as a launch daemon, so a Rex pane has no desktop session.
  macOS can't show the key-access prompt there, and codesign fails with
  `errSecInternalComponent` after the build has compiled.
- The script now reads `launchctl managername` before the build. When
  `--ad-hoc` is absent and the answer is not `Aqua`, it exits 1 at once
  and names the two ways out. `--help` explains the requirement.
- Four new script tests cover the check. The script suite passes at 88
  tests, and CI's static checks pass.
- Checked from a Rex pane with real tools. The plain command stops in
  under a second, where it used to fail after 20 to 27 seconds.
  `--ad-hoc` builds and verifies 1.6.1 (19).

Next:

- Push the branch and open a PR. Both need Vinny's go-ahead.
- Cut Direct 1.6.1 (19). It was unpublished on December 17, and I did
  not recheck. Run the release from Terminal.app. A scratch-file probe
  showed Developer ID signing fails from a Rex pane too.
- The first release on Sparkle 2.11.0 is also the first run of its
  `generate_appcast` through `Scripts/verify-direct-appcast.swift`. Read
  the verifier's result at the staging step.

Blockers: none. Four things to know.

- The plain command from Terminal.app was not run. A fixture test
  covers the `Aqua` branch, and no real development-signed build was
  made today.
- The Swift suite did not run. No Swift changed, and the test host
  can't launch from a Rex pane. CI covers it.
- Xcode 27.3 still has first-launch tasks pending. CoreDevice and
  CoreSimulator plug-in errors open every `xcodebuild` log, and macOS
  builds succeed anyway. `sudo xcodebuild -runFirstLaunch` should clear
  them.
- The Developer ID Application certificate expires February 1, 2027.
  Releases signed after that date need a new one.

Assumptions:

- A shell outside `Aqua` can never sign with a keychain identity. If
  the signing keys are ever pre-authorized for codesign, revisit the
  check, because it would block a setup that works.
- The check trusts `launchctl managername`. Measured values are
  `System` in a Rex pane and `Background` over SSH.
