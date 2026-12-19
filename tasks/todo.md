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

## Resuming from here (December 19, 2026)

Direct 1.6.1 (19) is published from `223135b`. The last source change
on `main` is merge `c8908d0` (PR #17), one fix ahead of that release.

Done:

- Published Direct 1.6.1 (19) from `223135b` on December 18. The run is
  `build/direct-runs/20261218-182843-v1.6.1-19`, and its `workflow.json`
  reads "published".
- `prepare` passed 88 script tests, 34 appcast checks, and 293 Swift
  tests in 48 suites under Developer ID signing. Apple accepted both
  notarizations.
- This was the first release on Sparkle 2.11.0. The appcast verifier
  accepted its `generate_appcast` output at the staging and publish
  steps.
- Checked the public site after the publish. The manifest and the
  appcast report 1.6.1 (19). The stable and versioned DMGs return 200
  at 3,219,641 bytes. The stable download's SHA-256 matches the release
  receipt, and Gatekeeper accepts it as notarized.
- The 1.6.0 (18) DMG still answers at its versioned URL.
- Merged PR #17 on December 19. CPU and Memory rows now have separate
  ids, so a cached CPU row can no longer draw on the Memory tab. CI
  passed on the PR and on `main` at `c8908d0`.

Next:

- Look at the popover on a build of `main`. Switch from CPU to Memory
  and confirm every row shows a size. Nobody has checked the fix by eye.
  An app expanded on one tab now opens collapsed on the other.
- Ship the fix. Direct 1.6.1 (19) predates it, so no published build
  has it. The next release needs build 20 or higher.
- Vinny's install checks from the runbook. An installed 1.6.0 (18)
  should offer 1.6.1 (19) through Check for Updates. The landing-page
  button should download a DMG that opens and installs normally.
- The App Store edition of 1.6.1 (19) is a separate archive and upload.
  I did not check its state.

Blockers: none. Four things to know.

- The run used `--allow-dirty`. The untracked `input/` folder trips the
  clean-tree check, so `release.json` records `git_dirty: true`. The
  tracked source matched `223135b` exactly.
- The release ran from Terminal.app, an `Aqua` session, and Developer ID
  signing worked. The plain `Scripts/build-direct.sh` with development
  signing has still not run from one.
- This run's test and archive logs mention CoreSimulator once, in a
  version-change notice, and CoreDevice never. I did not recheck
  `xcodebuild -checkFirstLaunchStatus`.
- The Developer ID Application certificate expires February 1, 2027.
  Releases signed after that date need a new one.

Assumptions:

- A shell outside `Aqua` can never sign with a keychain identity. If
  the signing keys are ever pre-authorized for codesign, revisit the
  check, because it would block a setup that works.
- The check trusts `launchctl managername`. Measured values are `Aqua`
  in Terminal.app, `System` in a Rex pane, and `Background` over SSH.
