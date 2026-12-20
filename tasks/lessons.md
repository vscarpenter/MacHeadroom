# Lessons from the Direct 1.7.0 release (December 20, 2026)

- Count a new smoke-run error across every process before blaming the
  build. 1.7.0 logged three refused preference writes that the 1.6.2
  run did not, which looked like a regression. `log show --last 3h
  --predicate 'subsystem == "com.apple.defaults" AND messageType ==
  error'` showed dozens of unrelated processes with the same error.
- `defaults read -g AppleLocale` is a one-line health check for the
  preferences daemon. If it answers "Domain not found", `cfprefsd` is
  failing for every app, and a smoke run will log "Path not accessible".
- `sandbox_check(pid, NULL, 0)`, called through Python's `ctypes`, says
  whether a running process is sandboxed. One call ruled out an
  inherited sandbox for the smoke app.
- The smoke run cannot prove a feature that needs the popover. `tick`
  returns before the hardware sweep for both background scopes, so the
  app reads the SMC only while the popover is open. Plan an eyes-on
  check for a release whose feature lives there.
- The landing page links only the stable DMG alias and names no
  version, so a release needs no site edit.
- No Keychain prompt appeared, because Sparkle is still 2.11.0.

# Lessons from the Direct 1.6.2 release (December 19, 2026)

- `direct-release bump` with no flags advances only the build. A
  release that users should see as new needs `--version` too.
- Commit the bump before `prepare`. `release.json` records `HEAD`, so
  an uncommitted bump stamps the release with the old version's commit.
- The hosted suite never runs the Direct Release binary. Before
  publishing, mount the DMG and launch the app from it: `hdiutil attach
  -nobrowse -readonly`, then `open -g`. Check `log show` for faults and
  `~/Library/Logs/DiagnosticReports` for a crash report.
- Launched from the mounted DMG, Sparkle logs one error. It says the
  app "can't be updated because it was opened from a read-only or a
  temporary location". The mount causes that, and an installed copy
  won't log it.
- No Keychain prompt appeared this time, because Sparkle had not
  changed since 1.6.1. `doctor --online --publishing` passed on the
  first run.

# Lessons from the Direct 1.6.1 release (December 18, 2026)

- A Sparkle upgrade resets the Keychain approvals for its tools. The
  signing key's access list pins each tool by code hash, and 2.11.0
  shipped new binaries. `sign_update` needed two approvals and
  `generate_appcast` needed one.
- Click Always Allow on every prompt. A plain Allow covers one process,
  so the next run prompts again.
- The readiness check gives `sign_update` 60 seconds. One approval
  arrived at 63 seconds, and the first `prepare` failed before it built
  anything. That late approval did not persist, and the next run
  prompted again.
- After a Sparkle bump, run `./Scripts/direct-release doctor --online`
  until it passes with no prompt. Then start `prepare`. Staging has no
  timeout, so the `generate_appcast` prompt can wait for a click.
- The unified log shows every prompt and answer. Filter `log show` on
  `securityd` for "displaying keychain prompt" and "user approved".
  Read the whole window. A `tail` hid the first prompt and gave me the
  wrong sequence.
- An exported `AWS_PROFILE` outranks the value in
  `DirectRelease.local.json`. To publish with another profile, set it
  on the command line: `AWS_PROFILE=<name> ./Scripts/direct-release
  publish <run>`.
- An untracked folder fails the clean-tree check. `prepare` and
  `publish` both need `--allow-dirty` while one exists.

# Lessons from the build-direct signing failure (December 18, 2026)

- Signing with a keychain identity needs the desktop session.
  `launchctl managername` prints `Aqua` there. It prints `System` in
  every Rex pane, because Rex Server runs as a launch daemon, and
  `Background` over SSH.
- Outside `Aqua`, macOS can't show the key-access prompt. securityd
  denies the key, and codesign reports `errSecInternalComponent` after
  the whole build has run. Developer ID fails the same way as Apple
  Development.
- Run a control before trusting the first plausible cause. The line
  "unable to build chain to self-signed root" pointed at a missing
  intermediate certificate. Signing a scratch file with Developer ID,
  whose chain was fine, failed too, and that ruled it out.
- The unified log names what codesign's error hides. `log show` for
  `codesign` and `securityd` showed the prompt attempt and then
  `CSSMERR_CSP_NO_USER_INTERACTION`.
- A shared fixture can let a test pass an assertion by accident. Two
  sessions in one `subTest` loop shared a build folder, and the second
  got its exit code from a shim crash. Each case now builds its own
  fixture.

# Lessons from the GPU and Drives tabs (November 13, 2026)

- Under the App Sandbox, reading an IORegistry property works and
  opening a user client does not. That one rule sorted every reading:
  GPU counters and disk byte counters are properties, SMART and IOReport
  are user clients. Check which kind a reading is before designing on it.
- Measure a sweep's cost before putting it on the tick. One innocent
  resource key, `volumeAvailableCapacityForImportantUsage`, took 11 ms a
  call while the other six took under 1 ms together. Time each read
  alone to find the slow one.
- Two counters with similar names can mean different things. `Alloc
  system memory` tracks what the GPU holds; `In use system memory` only
  rises while GPU work runs. A five-minute experiment (allocate, touch,
  blit, release) settled which one to show.
- The test host is not the shipping sandbox for file reads. The test
  action adds a temporary exception for read-only access to `/`. The
  October `/etc/hosts` live test passed under that exception. A probe
  signed with only the app-sandbox entitlement confirmed the read is
  allowed anyway (38 lines), so 1.5.0 is fine, but only the probe proved
  it.
- This shell cannot read the sandboxed test host's container, so the
  rendered PNGs there are out of reach. An unsandboxed test host writes
  them to the normal temp folder. CLAUDE.md has the command.
- `SingleInstanceGuard` uses one notice name for both editions and the
  test host. Every test run quits a copy of the app that was running.
- A new `PopoverTab` case breaks exhaustive switches in both skins, so
  Classic and Porcelain have to change in one commit.
- Swift 6 rejects a static stored `[String: Any]` fixture. Use a static
  function that builds it.
- `Mutex` needs macOS 15. On the macOS 14 target, a counting test
  closure uses `OSAllocatedUnfairLock`.
- A scratch script that inserts after the last same-prefix line made the
  four `project.pbxproj` edits safe to repeat. Next free IDs: Sampling
  `D…15`, Grouping `F…08`, UI `H…14`, tests `E…22`. Headers take a file
  reference and a group entry only.
- A delta needs a window with a floor and a ceiling. The first sample
  after the popover reopened divided by the whole closed period, and a
  refresh 3 ms after a tick gave one process 18.6% of an idle GPU. Both
  came from reusing the CPU's timestamp. The hardware deltas now keep
  their own baseline. CPU on `main` still averages across a pause.
- "Empty" and "not reported" are different states. A driver that
  publishes no per-app GPU time produced an empty ranking, and the pane
  called the GPU idle. Ask of every empty list what else could empty it.
- Mojibake in terminal output can be real. `HelpView.swift` held
  double-encoded bytes for three characters since `fa86c1a`, and Help
  showed "Ã" for "×". Check the bytes before blaming the terminal.
- An independent reviewer that builds its own harness finds what a
  self-review explains away. I had noted the pause averaging and called
  it inherited behavior.
- Mockups can carry another platform's vocabulary. The GPU mockup's
  rows came from NVIDIA telemetry, and five of seven had no source on a
  Mac. Check each drawn value for a source before estimating the build.

# Lessons from the 1.5.0 release work (October 26, 2026)

- `View` is `@MainActor` in the macOS 14+ SDK, so a `static func` on a
  SwiftUI view inherits main-actor isolation. A Swift Testing test that
  calls one from the cooperative pool trips `dispatch_assert_queue` and
  kills the whole test host, which shows up as every in-flight suite
  failing at once. Mark pure helpers on a view `nonisolated`.
- Adding fields to a struct that is built with the memberwise init: a
  `let` with a default drops out of the initializer, a `var` with a
  default becomes an optional parameter. `SystemSummary` used the second
  form so no call site changed.
- Measured inside the sandboxed test host on macOS 27: the App Sandbox
  allows `kern.memorystatus_vm_pressure_level` and `vm.swapusage`.
  `HostPressureLiveTests` re-proves it on every run.
- A store test that flips a preference which starts background sampling
  must stay synchronous on the main actor. Any `await` in the test lets
  the timer task take a real sample, and with a zero sustain that can
  deliver a real alert. Pass fixture inputs (groups, core count, clock)
  straight into the evaluation instead of waiting for a tick.
- Four `project.pbxproj` edits per new file still hold. Next free IDs
  after this release: UI `H…12`, Sampling `D…0C`, Grouping `F…07`,
  App `G…05`, tests `E…18`.
- A Direct smoke build from `Scripts/build-direct.sh` is Apple Development
  signed, and on this Mac that signing context gets header-only socket
  tables (SANDBOX_NOTES.md, Sept 16), so the Ports pane reads "No
  listening ports". It is not a regression. To test ports locally, copy
  the app and re-sign it with the Developer ID identity, then relaunch.
- The alert cooldown reused the list's group key, which is the pid for
  a bundle-less process. Fixture tests keyed by literal strings passed
  while a restarted `yes` alerted twice in 2 minutes 40 seconds. When a
  key is reused for a new purpose, test it through the real key builder
  with the real inputs (no bundle id, two pids, one name), not literals.
- A live check with the real tool is cheap and finds what fixtures skip.
  Notification Center's unified log counts deliveries without anyone
  watching for banners: `log show --predicate 'process == "usernoted"'`
  and grep `scheduled for delivery`; the request id carries our key
  (`cpu-alert-<key>`).
- `date` in this shell is GNU coreutils (`gdate`), so BSD flags such as
  `-v-4M` fail. Use `/bin/date` or `log show --last 5m`.
- A Developer ID re-signed copy of the sandboxed Debug app keeps its
  sandbox only with `--preserve-metadata=entitlements`. The termination
  gate reads the sandbox status at runtime, so a copy signed without it
  would offer Quit and prove nothing.
