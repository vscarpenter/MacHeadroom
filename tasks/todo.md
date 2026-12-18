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

## Resuming from here (December 17, 2026)

PR #13 (`chore/update-dependencies`) holds the dependency update on top
of `main` at `a0bb17a`. It is open, and CI passed on it.

Done:

- Sparkle moved from 2.9.6 to 2.11.0 in `Scripts/fetch-sparkle.sh`,
  along with the fetch test's version literal.
- `actions/checkout` moved to v7.0.1 and `actions/upload-artifact` to
  v7.0.2. Both stay pinned by commit SHA.
- Three local builds passed on Xcode 27.3 with CI's ad hoc signing. They
  were the Debug app and test bundle, the App Store Release build, and
  `Scripts/build-direct.sh --ad-hoc`. The App Store bundle holds no
  Sparkle, and the Direct bundle embeds 2.11.0.
- CI on the PR ran 293 Swift tests in 48 suites, the 84 script tests,
  and the 34 appcast checks. All passed. Its Direct job fetched Sparkle
  2.11.0 against the new checksum and built the universal app.

Next:

- Merge PR #13 before cutting Direct 1.6.1 (19) so the Sparkle security
  release ships with it. The public manifest still offers 1.6.0 (18).
- The first release on 2.11.0 is also the first run of its
  `generate_appcast` through `Scripts/verify-direct-appcast.swift`. The
  release flow stages and verifies the appcast before it publishes, so
  read the verifier's result at the staging step.

Blockers: none for the merge. Three things to know.

- `actions/upload-artifact` v7.0.2 downloaded at job setup, but its step
  runs only when a build fails. Its first real run will be the next
  failing CI job.
- The Swift test suite did not run on this Mac. The session came in over
  SSH, where the login keychain is locked and `xcodebuild` could not
  launch the test host. CI covered it.
- Xcode 27.3 reports first-launch tasks pending
  (`xcodebuild -checkFirstLaunchStatus` exits 69). Opening Xcode once at
  the desk should install the missing components.

Assumptions:

- "All dependencies" means the three pinned ones: Sparkle and the two
  GitHub Actions. The scripts import only the Python standard library.
  `ClaimService/.sam-tools/` and `skills-lock.json` are git-ignored
  local tooling and stayed as they were.
- Sparkle's new opt-in settings (`SUAllowsPackageUpdates`,
  `SUAllowsKeyRotationBeforeExtraction`, and signed feeds) are a
  separate decision and are not part of this branch.
