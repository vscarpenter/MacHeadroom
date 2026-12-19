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

Direct 1.6.2 (20) is published from `af094b1`, the bump commit on
branch `chore/release-1.6.2`. That branch is local and not pushed, so
`main` still reads 1.6.1 (19).

Done:

- Bumped to 1.6.2 (20) with `./Scripts/direct-release bump --version
  1.6.2 --build 20`. The release carries one source change since
  1.6.1 (19): the Memory tab fix from PR #17.
- Published Direct 1.6.2 (20) on December 19. The run is
  `build/direct-runs/20261219-133108-v1.6.2-20`, and its
  `workflow.json` reads "published".
- `prepare` passed 88 script tests, 34 appcast checks, and 294 Swift
  tests in 48 suites under Developer ID signing. Apple accepted both
  notarizations.
- Launched the notarized app from the mounted DMG before publishing. It
  ran 19 seconds with no faults and quit cleanly.
- Checked the public site after the publish. The manifest and the
  appcast report 1.6.2 (20). The stable and versioned DMGs return 200
  at 3,220,350 bytes. The stable download's SHA-256 matches the release
  receipt, and Gatekeeper accepts it as notarized.
- The 1.6.1 (19) DMG still answers at its versioned URL.

Next:

- Push `chore/release-1.6.2`, open the PR, and merge it, so `main`
  matches the published build. This waits on Vinny's go-ahead.
- Vinny's install checks from the runbook. An installed 1.6.1 (19)
  should offer 1.6.2 (20) through Check for Updates. The landing-page
  button should download a DMG that opens and installs normally.
- Look at the popover in 1.6.2. Switch from CPU to Memory and confirm
  every row shows a size. Nobody has checked the fix by eye. An app
  expanded on one tab now opens collapsed on the other.
- The App Store edition is a separate archive and upload. I did not
  check the state of 1.6.1 (19) there, and nobody has archived
  1.6.2 (20) for it.

Blockers: none. Five things to know.

- The next release needs build 21 or higher.
- The release came from the branch commit, before any merge. The tree
  at `af094b1` is `main` at `29e9c58` plus the two-file bump. Cutting it
  ahead of the merge was my choice.
- The run used `--allow-dirty`. The untracked `input/` folder trips the
  clean-tree check, so `release.json` records `git_dirty: true`. The
  tracked source matched `af094b1` exactly.
- The release ran from Terminal.app, an `Aqua` session, and Developer ID
  signing worked. The plain `Scripts/build-direct.sh` with development
  signing has still not run from one.
- The Developer ID Application certificate expires February 1, 2027.
  Releases signed after that date need a new one.

Assumptions:

- "Increment the version number" meant a patch bump to 1.6.2. The
  tool's default advances only the build, and that would have published
  a second release named 1.6.1.
- A shell outside `Aqua` can never sign with a keychain identity. If
  the signing keys are ever pre-authorized for codesign, revisit the
  check, because it would block a setup that works.
- The check trusts `launchctl managername`. Measured values are `Aqua`
  in Terminal.app, `System` in a Rex pane, and `Background` over SSH.
