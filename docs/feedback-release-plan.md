# Feedback release plan: Phase 0

December 11, 2026. Written on branch `feature/feedback-release` against
1.6.0 (18), commit `40224eb`.

Update, December 25, 2026. `main` has moved to 1.7.0 (21) since I wrote
this. It ships CPU and GPU temperature in the Direct edition, read from
the SMC, with its own spike and design dated December 20. On `main`,
read `docs/superpowers/specs/2026-12-20-cpu-gpu-temperature-design.md`
and the December 20 section of `SANDBOX_NOTES.md` in place of questions
6 through 10 here. The memory, history, and footer sections are still
open. Their line numbers and their account of the grouping code describe
`40224eb`, and I haven't re-checked them against `main`.

## Where this stands

Phase 0 is not finished. I read the code and the evidence, built the
measurement kit, and wrote this plan. I took no measurement on a Mac,
because this session ran in a Linux cloud container with no Mac
attached. You asked for measurements on questions 1, 3, 4, 6, and 11. At
least those five are still open. The status table below marks every
other answer that leans on a number I don't have.

Every number below is one of four kinds, and each says which:

- Read from the code, with a file and line.
- Measured earlier on your Mac and committed to the repo, with its date.
- Benchmarked on Linux on December 11. Only the SQLite numbers are this
  kind.
- Read from a source outside the repo, with the source named.

Anything else says "not measured" and names the kit command that
measures it. The kit is in `Evidence/feedback-release-spike/`. Two
commands on your Mac collect most of the missing numbers: `./run.sh`,
then `./run.sh baseline` with the app running. I have never built the
kit against the macOS SDK, so expect a fix or two on the first build.

The kit can't measure three things: the cost of a GPU reader that
doesn't exist yet, anything on an Intel Mac, and how the popover looks.
A few checks need your eyes on Activity Monitor and on the popover, and
the blockers section lists them. `SANDBOX_NOTES.md` is untouched,
because I have no footprint result to record yet.

### What I found that changes the plan

Footprint may be readable inside the sandbox after all. The v1.0 spike
tested one call, `proc_pid_rusage`. A second route uses two calls from
public headers: `task_name_for_pid`, then `task_info(TASK_VM_INFO)`. The
kernel source and a published copy of the App Sandbox profile both point
that way for same-user processes. The last step runs through
closed-source code I can't read, so it stays a hypothesis. Nobody I
could find has tested it in a sandboxed Mac app. It is the first thing
the kit measures. If it works, the App Store edition can show the same
number as Direct.

Grouping has a miss I can read straight from the code. The engine groups
a process that `NSWorkspace` lists under that process's own bundle
identifier before it tries the parent chain. On July 24, 2026, your Mac
listed 135 running applications. Every helper in that list splits away
from its app, in both editions. How many of the 135 are helpers is
unknown until the kit's app dump exists.

Root-owned and other-user processes are invisible in both editions. The
sandbox is not the cause. The unsandboxed run on July 24 failed on 224
of 224 root processes and 146 of 146 other-user processes in its first
snapshot.

Resident size does not always read lower. Four processes sampled on July
24 all read higher by resident size than by footprint. Chrome's main
process showed 615 MB resident against 334 MB of footprint. The
direction depends on the process and on memory pressure.

The sandbox does not block the HID temperature route. On November 13,
2026, the unsandboxed and the sandboxed probes each read 70 sensors. The
App Store question is review policy alone. That route probably has no
GPU sensor on this chip, though, and a comparison in Sleepless pull
request 17 found it reads well below the SMC under load. Separate CPU
and GPU degrees need the SMC. I expect only Direct can open it, and the
kit tests that.

History needs its own sampler. With default settings the app samples
only while the popover is open.

### Status by question

| # | Question | Status |
| --- | --- | --- |
| 1 | Five-app gap table | Not measured. `./run.sh` writes `out/gap-table.md`. |
| 2 | Oracle | Chosen: `top -l 1 -stats pid,mem`. Its match to Activity Monitor is by citation until you compare three rows by eye. |
| 3 | Gap split by cause | Method built and self-tested. Numbers not measured. |
| 4 | Footprint in the sandbox | Not re-tested. Two candidate routes found by source reading. |
| 5 | Fix and tolerance | Recommended below, conditional on question 4. Both tolerances are yours to set. |
| 6 | Sensor list by name | Partly on record from November 13. Full list not measured. |
| 7 | One CPU and one GPU number | Proposed. |
| 8 | Unknown chips | Proposed. |
| 9 | What each edition shows | Your default holds. One conflict to settle, and a placement to approve. |
| 10 | Intel | Answered from the build scripts. Not measured on Intel. |
| 11 | Sampler while closed, and cost | First half answered from code. Cost not measured. App Nap not measured. |
| 12 | Storage | Proposed, with a Linux benchmark for size and query time. |
| 13 | One-minute rollups | Agreed, with one added column. |
| 14 | Metrics | Proposed. |
| 15 | Per-app history cost | Storage benchmarked. Sampling cost not measured. |
| 16 | History view | Proposed. |
| 17 | Controls | Proposed. |
| 18 | Footer placement | Proposed. Pixel fit not verified. |
| 19 | Build date stamp | Proposed. |

## The app today, checked against the code

You asked me to verify the v1.0 facts before relying on them. Seven of
the 10 hold, and three need correcting.

| v1.0 fact | Today | Where |
| --- | --- | --- |
| A SwiftUI `MenuBarExtra` app for macOS 14 and later, in Swift 6 with strict concurrency | Confirmed. | `App/SystemHeadroomApp.swift:14`, `Configuration/Shared.xcconfig:15`, `17-18` |
| Two editions behind a single compile-time flag | Corrected. The flag gates Sparkle alone. Quit, footprint, and SSD health switch at run time. | `Configuration/Direct.xcconfig:21`, `App/AppIdentity.swift:7-18` |
| The App Store edition is sandboxed and monitor-only, with no network access | Confirmed. The sandbox is its only entitlement. A networking client ships inactive, described below. | `SystemHeadroom/SystemHeadroom.entitlements:5-6` |
| The Direct edition is Developer ID signed and unsandboxed, and adds Quit, Force Quit, footprint, and Sparkle | Confirmed, and it has grown. It also adds SSD health and drive temperature. | `Configuration/Direct.xcconfig:11`, `Scripts/release-direct.sh:65` |
| Sparkle is the only third-party dependency | Confirmed. The project has no Swift package references. Sparkle is vendored for Direct. | `Scripts/fetch-sparkle.sh`, `Configuration/Direct.xcconfig:23-24` |
| A sampler actor owns the clock. CPU and resident memory come from `proc_pidinfo`, and the process table from `sysctl` | Confirmed for sampling. Two display timestamps are taken outside the actor: the "Updated" time and the alert time. | `Sampling/SamplerService.swift:88`, `Sampling/ProcessTableSampler.swift:65-83`, `103`, `App/MonitorStore.swift:243-246` |
| The grouping engine is pure. It walks the parent chain, strips helper suffixes, and falls back to standalone | Corrected. A direct-match rule runs first. The helper rule matches " Helper" anywhere in a 16-character name. | `Grouping/GroupingEngine.swift:89-141` |
| The popover shows a headline headroom number, then CPU, Memory, and Ports views, plus a glossary | Corrected. It has five tabs: CPU, Memory, GPU, Drives, and Ports. It has two skins, and the headline number exists in the Porcelain skin alone. | `UI/PopoverView.swift:85-91`, `UI/MaxHeadroomPopoverView.swift:40-61` |
| The list region has a fixed height | Confirmed in both skins, at 360 and 468 points. | `UI/PopoverView.swift:101`, `UI/MaxHeadroomPopoverView.swift:188` |
| `SANDBOX_NOTES.md` records what the sandbox blocks | Confirmed, with dated addenda through November 13, 2026. | `SANDBOX_NOTES.md` |

The app is at 1.6.0 (18), set in `Configuration/Shared.xcconfig:10-11`.
A new tab must exist in both skins, Classic and Porcelain.

The editions split two ways. The compile-time flag `DIRECT_EDITION`
(`Configuration/Direct.xcconfig:21`) gates Sparkle and nothing else. The
app gates Quit, footprint memory, and SSD health at run time by reading
its own signed sandbox entitlement (`App/AppIdentity.swift:7-18`). The
code for those three ships in both binaries. This matters for
temperature, and question 9 covers it.

The App Store binary contains a networking client. `DirectEditionClaim`
uses `URLSession` and StoreKit. It ships inactive, because
`DIRECT_EDITION_CLAIM_URL` is blank, and the build has no network
entitlement.

CPU alerts with notifications already exist. I read your non-goal as "no
new alerts".

Neither `AGENTS.md` nor anything named Engineering Playbook exists in
the repo, so rule 2 points at a document I can't read.

The app stores nothing but eight `UserDefaults` keys
(`App/MonitorStore.swift:13-20`) and writes no files, so the code
confirms your suspicion. Sparkle keeps its own defaults in the Direct
edition.

The About tab already shows the version, the build number, and the
edition (`UI/AboutView.swift:20-24`). The build date is the missing
part.

One note on `CLAUDE.md`. It names the App Store container
`com.vinnycarpenter.SystemHeadroom`. The bundle identifier in
`Configuration/Shared.xcconfig:6` is `com.vinnycarpenter.MacHeadroom`,
so I expect the container, and the history file, under that name. One of
the two is out of date, and `ls ~/Library/Containers` on your Mac says
which.

## Memory

### Question 2: the oracle

The oracle is `top -l 1 -stats pid,mem`, summed over the processes that
belong to the app.

Activity Monitor's Memory column is the kernel's physical footprint
figure. Apple says in WWDC22 session 10106 that Activity Monitor shows
memory footprint, without naming the column. A comment in Firefox's
source ties `phys_footprint` to the Memory column. Apple publishes no
formal definition of the column, so the match is by citation.

One check by eye closes that. While the kit runs, read the Memory column
for three processes in Activity Monitor and compare them with
`out/top-after.txt`.

`top`'s man page defines `mem` as the "physical memory footprint of the
process". Its source reads `task_vm_info.phys_footprint`, the same
kernel value our Direct build reads through `proc_pid_rusage`. `top`
installs setuid root, so it covers root-owned processes that we can't
read. It does for memory what netstat does for the Ports view.

`top` has one weakness: it prints whole units. A value under about 9.8
GB prints in whole megabytes, so it can be off by half a megabyte. A
larger value prints in whole gigabytes, so it can be off by half a
gigabyte. For an app, the worst case is half a megabyte times its
process count. A 10 MB helper can read 5% off, and one process above 9.8
GB makes `top` too coarse for that app.

`footprint -f bytes -j` gives byte-exact values for same-user processes.
The kit captures it as a cross-check, and as the oracle for an app that
`top` prints in gigabytes. I have that flag set from a secondhand
extract of the man page. Confirm it with `man footprint`.

For the App Store edition's resident size, the matching oracle is `ps -o
rss`. It reads the same kernel ledger as `pti_resident_size`. `ps`
prints kilobytes, so the two agree after dividing by 1,024. The current
`ps` source marks `rss` as a field that needs an entitlement, so the
kit's report counts how many processes `ps` printed a size for.

The oracle's number for an app is the plain sum of its processes. That
is what you get by adding rows in Activity Monitor. `footprint` can also
report a total with shared memory counted once, and that total reads
lower. A measurement of Brave in the AppMemoryReport project, dated
October 21, 2026, put the difference at 4.5% of the summed figure (991.3
MB summed, 946.8 MB with sharing removed).

"The processes that belong to the app" needs a definition, because
Activity Monitor doesn't group. The kit uses three signals. The first is
the process macOS holds the app responsible for. The second is an
executable inside the app's bundle, and the third is a parent chain that
leads to the app. Another regular app is never a member. The
responsibility call is missing from the public SDK, so the kit uses it
to define truth and the app doesn't depend on it.

I plan the oracle tests for the unsandboxed test host, the way
`DriveHealthTests` runs. `top` and `ps` are both setuid root, and I
expect the sandbox to refuse to launch them. Two Apple Developer Forums
threads point that way. In thread 30522, a sandboxed app that launches
`top` gets a spawn error. In thread 689303, from September 2021, a
sandbox profile denies `ps` with `forbidden-exec-sugid`. Neither is a
measurement on your Mac, so the kit tries both tools from each bundle
and writes the result to `out/exec-*.txt`.

### Question 1: the five-app table

Not measured. Open five apps, including a browser and an Electron app,
then run:

```bash
cd Evidence/feedback-release-spike && ./run.sh
```

The analyzer picks the largest browser, the largest Electron app, and
the next three largest apps. It prints our number, the oracle's number,
and the gap for each edition. To choose the apps yourself, pass `--apps
"Safari,Slack,Xcode,Mail,Music"` to `analyze.py`.

"Our number" replays `GroupingEngine`'s rules over what each edition can
read. The Direct table uses the unsandboxed dump and footprint. The App
Store table uses the sandboxed dump and resident size.

The replay is Python, so one more check needs your eyes. With each build
running, read two app rows off its Memory tab and compare them with the
"Ours" column. That confirms the replay matches the app.

The kit records the memory pressure level, swap, and `vm_stat` output
next to the snapshot, because the direction of the gap depends on
pressure. The report also counts, across every same-user process, how
many read higher by resident size and how many read lower. One run shows
one pressure level. If the first run lands on a quiet Mac, I'd ask for a
second one during a heavy build. I won't simulate memory pressure on
your Mac.

The only processes with both figures on record are four from July 24,
2026, on macOS 26.5.2. They are single processes, before any grouping.
Throughout this plan, MB means 1,048,576 bytes, the unit the app, the
kit, and `top` print.

| Process | Resident size | Footprint |
| --- | ---: | ---: |
| Codex (Renderer), an Electron helper | 694 MB | 449 MB |
| Google Chrome, main process | 615 MB | 334 MB |
| CleanMyMac Health Monitor | 376 MB | 37 MB |
| System Headroom, the v1.0 probe build | 31 MB | 8 MB |

### Question 3: the gap, split by cause

Not measured. The analyzer splits each gap into five parts that sum to
the gap exactly:

- The metric: for processes we group correctly, the oracle's value minus
  ours.
- Grouping misses: processes that belong to the app and that we can
  read, but that we file under another row.
- Processes we can't see: members owned by root or another user.
- Wrongly grouped: processes we count toward the app that the oracle
  doesn't. This part shrinks the gap.
- Timing: helpers that started or exited between the kit's two process
  dumps, which are seconds apart. Browsers do this constantly, and it
  says nothing about the sandbox or the grouping rules.

`selftest.py` checks that arithmetic on an invented capture. The code
already predicts where the misses will be.

The first suspect is the direct-match rule. Before it walks the parent
chain, `GroupingEngine` groups any process with `NSWorkspace` metadata
under that process's own bundle identifier
(`Grouping/GroupingEngine.swift:94-96`, `134-136`). A process with no
bundle identifier goes under its own pid. `MonitorStore` passes in every
running application with no filter (`App/MonitorStore.swift:365-375`).
The July 24 report counted 135 of them, 24 with no bundle identifier. A
helper in that list splits from its app, and helpers that share a bundle
identifier merge with each other into one row. The kit's app dump shows
which helpers those are.

The second suspect is yours: XPC services under launchd. Because launchd
starts both the service and the app, the parent walk can never lead from
one to the other. Apple says so in WWDC23 session 10266. A macOS 12
crash report for a WebKit content process shows the same thing: its
parent is launchd, and its responsible process is the host app.

What the engine does with such a process depends on whether
`NSWorkspace` lists it. WebKit's source registers its content,
networking, and GPU processes with LaunchServices under names such as
"Safari Web Content". If `NSWorkspace` lists them, the direct-match rule
merges every app's web content into one row keyed
`com.apple.WebKit.WebContent`. If it doesn't, each process becomes a
standalone row named `com.apple.WebKit`. Either way, Safari's own row
leaves out its tabs. The kit's app dump shows which case holds.

The third is truncation. The sampler reads `p_comm`, which holds 16
characters (`Sampling/ProcessTableSampler.swift:145`). "Google Chrome
Helper (Renderer)" arrives as "Google Chrome He". The rule needs the
whole word " Helper" inside those 16 characters, so it fails for any app
whose name runs past nine characters. This matters only when the parent
chain also fails. Chromium's source launches its helpers as real
children of the main process, so I expect the parent chain to catch
Chrome and Electron helpers. The engine's fixtures use full-length names
that the real sampler never produces, so the tests can't catch a miss
here.

The fourth is processes neither edition reads. The sampler keeps only
your own user's processes in both editions
(`Sampling/ProcessTableSampler.swift:28`). On July 24 that left out 368
of 1,048 processes in the sandboxed run, and 370 in the unsandboxed one.

One smaller effect applies to Direct. The sampler drops a process whose
footprint reads zero from the CPU list too, because there is no fallback
(`Sampling/ProcessTableSampler.swift:129`).

The metric can push the gap either way. Resident size counts shared
framework pages once per process, so an app with many helpers reads
high. Footprint counts compressed memory and graphics memory that
resident size leaves out, so a Mac under memory pressure reads low. The
user who wrote "too low" may have seen either effect, or a grouping
miss. The table will say which.

### Question 4: footprint inside the sandbox

Not re-tested. `./run.sh` writes `out/matrix-*.txt`, one line per call,
counted over every same-user process, from an unsandboxed bundle and two
sandboxed ones. I'll add the result to `SANDBOX_NOTES.md` when it
exists.

The table lists what the kit calls and what source reading predicts. The
predictions come from the open source kernel through the macOS 26 line
and from a third-party copy of the macOS 27.2 sandbox profile. Apple has
not published the macOS 27 kernel source. Treat each prediction as a
hypothesis.

The SDK column has the same limit. I read it from Apple's open source
headers and from mirrored copies of the macOS 10.15 and 11.3 SDKs,
because the macOS 27 SDK wasn't available here. The kit searches the SDK
installed on your Mac for each name and writes `out/sdk-symbols.txt`.

| Call | In the public SDK | Prediction in the sandbox |
| --- | --- | --- |
| `proc_pid_rusage`, flavors 0 to 6 | Yes | Denied. Measured for flavor 4 on July 24. One kernel check covers every flavor. |
| `task_name_for_pid`, then `task_info(TASK_VM_INFO)` | Yes | May work for same-user processes. Untested anywhere I could find. |
| `task_read_for_pid`, `task_inspect_for_pid`, `task_for_pid` | Only `task_for_pid` | Denied. The profile has no rule that allows them. |
| `proc_pidinfo` flavor 20, then `coalition_info_resource_usage` | No | May work on macOS 15 and later. Returns one sum per resource coalition, which leaves out app extensions. |
| `ledger()` | No | Denied in the sandbox. May read root-owned processes outside it. |
| `proc_pidinfo(PROC_PIDREGIONINFO)` | Yes | Allowed, but it yields an estimate, which you ruled out. |

The second row is the one that matters. For `task_name_for_pid`, the
kernel requires a live target whose effective and real user both match
the caller's. It then asks the loaded security policies through a hook,
and the sandbox is one of them. The profile copy allows `mach-task-name`
with no target filter, but the code that maps the hook to that rule is
closed source. `task_info` accepts a name port for every flavor except
one. All of that is reading. One run of the kit replaces it with a
measurement. If the route works, the report compares its values with the
unsandboxed readings for the same processes. It also prints a third gap
table, for an App Store edition that reads footprint this way.

The profile copy settles even less for the coalition row. It has no rule
that names that system call, and its text doesn't say whether an unnamed
system call is allowed.

The real-user check is stricter than the one `proc_pidinfo` applies. So
this route could reach slightly fewer processes than resident size does
today, and the kit's report counts both.

The header files `task_name_for_pid` under a comment that reads
"Obsolete interfaces". The function carries no deprecation attribute.

### Question 5: the fix for each edition, and a tolerance

For the Direct edition, keep footprint and fix the grouping. I recommend
three changes, in this order.

1. Stop letting a helper own itself. A listed application whose bundle
   sits inside another running app's bundle belongs to that app.
   `NSRunningApplication.bundleURL` supplies both paths.
2. Add the executable path to each process snapshot, read with
   `proc_pidpath`. A process whose executable sits inside a running
   app's bundle belongs to that app. This catches bundled XPC services
   and crash handlers that start under launchd. It's also the only
   signal for a bundled launchd agent. In Apple Developer Forums thread
   805696, Apple's developer support says responsibility doesn't apply
   to launchd daemons and agents. The path's last component also gives
   the full name, which removes the truncation problem for matching. The
   glossary keeps its 16-character keys. The kernel source says
   `proc_pidpath` should work in the sandbox, with one catch: the kernel
   looks the finished path up again as the caller. That lookup could
   fail for an executable in a folder the sandbox can't reach. The test
   host's read access to `/` would hide such a failure, so the kit
   counts it from the sandboxed bundles.
3. Keep the parent-chain rule and the " Helper" rule after those two.

The engine stays pure. The new inputs are two plain fields: an
executable path on `ProcessSnapshot` and a bundle path on `AppMetadata`.
Every miss the kit finds becomes a fixture.

One class of process stays out of reach of those rules: system XPC
services such as WebKit's content processes. Their executable lives in
`/System`, outside every app bundle. Three signals could attribute them.

- The responsible pid. It needs a function the public SDK doesn't
  declare. Electron compiles a related responsibility call out of its
  Mac App Store builds. Qt disabled its own use of the responsibility
  calls outside developer builds "to avoid App Store compatibility
  issues" (qtbase commit dd40306968, task QTBUG-107167). The function Qt
  disabled uses two responsibility calls, so the commit doesn't say
  which one caused the trouble.
- The resource coalition. It needs one `proc_pidinfo` call with a flavor
  number the SDK doesn't declare, the same kind of dependency as the
  socket table layouts in `PortTableABI.h`. The kernel's own
  documentation says Activity Monitor uses resource coalitions to total
  CPU and energy per app. The same call returns a second ID, the jetsam
  coalition. That document says an app extension gets its own resource
  coalition and shares its host's jetsam coalition, so the jetsam ID may
  be the better grouping key. The kit records both.
- The display name. WebKit names its processes after the host app, as in
  "Safari Web Content". This uses public API alone, but WebKit localizes
  the suffix, so a match on it breaks in other languages. WebKit's
  source also registers a content process under the generic name "Web
  Content Process" first, so a new process may not carry the host's name
  yet.

The kit reports how many megabytes each signal would recover per app,
and I'd confirm the pick after those numbers exist. My recommendation
today differs by edition. For Direct, use the coalition ID if WebKit
content turns out to be a large part of Safari's gap. For the App Store
edition, use the display name or nothing. The coalition flavor and the
responsible pid are both undeclared API. Rule 6 keeps them out of the
App Store binary without your written approval, and I recommend against
both there.

Processes owned by root stay invisible. The kit reports their size per
app. I expect it to be small for most apps, and I recommend saying so in
Help instead of adding the undeclared `ledger()` call.

For the App Store edition, the recommendation depends on question 4.

If the name-port route works, I recommend switching the App Store
edition to footprint through it. Both calls are in public headers, so
rule 6 doesn't block it. I still want your written yes, for two reasons.
`CLAUDE.md` calls the resident-size decision settled, and the route
depends on a sandbox rule Apple could tighten. The app would test the
route once at launch and choose its metric then. If the route fails, it
falls back to resident size with today's label. Each `task_name_for_pid`
call returns a new port right, so the sampler releases it after every
read. Phase 2 would repeat the 5,000-sweep leak check that the GPU work
used.

If only the coalition route works, I recommend against shipping it in
the App Store edition. It needs an undeclared call and a struct offset
copied from kernel source.

If neither works, the plan is the one in your brief. Keep resident size,
apply the same grouping fixes, and label the metric plainly in the
Memory view and the glossary. The sentence on Activity Monitor should
say its figure can be higher or lower than ours. In all four July 24
samples, footprint was the lower figure.

The tolerance I propose for the Direct edition has two parts. Each of
the five apps lands within 5% of the oracle, or within 20 MB when 5% is
smaller than that. The allowance covers two things. `top` rounds each
process to a whole megabyte, so an app with 40 helpers carries up to 20
MB of rounding. And memory moves between our sweep and `top`'s.

The kit captures `top` before and after the probe and reports that
drift, and the gap table prints the rounding bound for each app. If a
quiet Mac drifts more than 2%, the tolerance needs widening, and I'll
say so with the numbers. An app with a process above 9.8 GB is checked
against `footprint` instead.

The live oracle test belongs in the unsandboxed host and retries once on
a miss. Fixture tests stay the main guard on grouping.

For the App Store edition on resident size, the testable claims are
different. Grouping membership must match Direct's on shared fixtures,
and summed resident size must land within 5% of `ps -o rss`. It makes no
claim against Activity Monitor. The kit's report checks that 5% for each
of the five apps.

Both tolerances are proposals. Decision 6 asks you to set them.

## Temperature

### Question 6: the sensors on this Mac

Partly on record. On November 13, 2026 (macOS 27.2.1, M4 Pro), the HID
route returned 70 temperature services, and every one returned a
reading. The unsandboxed probe and both sandboxed probes got the same
count.

That probe printed only names matching a filter, and it stopped at 40
lines. The names on record are `PMU tdie1` through `PMU tdie14`, each up
to three times, and `NAND CH0 temp`. Across the three runs the die
sensors read 43.2 to 45.9 °C. The NAND sensor read 38.0 °C. The other 30
sensors went unprinted, so I can't list them by name or vouch for their
values.

I can offer an informed guess. A dump in btop pull request 1788, from an
M4 Pro MacBook Pro on macOS 26.5, lists `PMU tdie1` to `tdie14`, `PMU
tdev1` to `tdev8`, `PMU tcal`, and `NAND CH0 temp`. Sleepless pull
request 17, from the same model, counts 42 die sensors, which is 14
exposed three times. If `tdev` and `tcal` repeat the same way, a Mac
with no battery has 70 services, which is the count on record here. That
is arithmetic on someone else's Mac, and the kit still has to print the
list.

The complete list isn't measured. `./run.sh` writes `out/sensors-*.txt`
with every HID sensor by name and value, from each bundle. It also dumps
every SMC key that starts with "T" from the unsandboxed bundle, and it
records whether the sandbox lets the SMC connection open.

The kit also searches the I/O Registry for properties that mention
temperature and writes `out/ioreg-temperature.txt`. A registry property
is the one kind of read the sandbox has allowed so far. If a node
publishes degrees as a property, the App Store edition could read it
with no undeclared call. I don't expect to find one. It would also carry
the exposure the GPU tab already has, which question 9 covers.

### Question 7: one CPU number and one GPU number

The two routes give different things on this chip.

The HID route probably has no GPU sensor here. The dumps in btop pull
request 1788 and btop issue 1653, from other M4 and M5 Macs, show none.
Its die sensors aren't per-core CPU sensors either. The same 14 names
appear on M4 Macs with 10, 12, and 14 CPU cores. Under load they respond
to both kinds of work. In btop pull request 1788, an M4 Pro's first die
sensor rose 19 °C under CPU load and 9.5 °C under GPU load. The READMEs
of mac-task-manager and carnival report M4 Macs whose dies warm about
equally under either load. I read them as temperatures of the whole
chip, which is why the fallback in question 8 says "Chip".

The November 13 notes go further and say no sensor on this chip carries
"GPU" in its name. The transcript can't prove that. The probe stopped
printing at 40 lines, so it never recorded 30 names, and its filter
never looked for "CPU". The kit's full dump settles it, and the rest of
this answer assumes the dump matches the published ones.

The HID die sensors also read lower than the SMC. Sleepless pull request
17 compared the two on an M4 Pro MacBook Pro under full load. It read 72
to 75 °C from HID and 93 to 104 °C from SMC keys. A number built from
HID won't match Stats, which reads the SMC. I expect the same against
iStat Menus and TG Pro, which are closed source. That comparison ran on
a laptop with a macOS 26.3 beta, so the size of the gap on your Mac is
unmeasured.

The SMC has per-component keys, including GPU keys. Opening it needs a
user client, which the sandbox has denied for every driver measured so
far. So separate CPU and GPU numbers are a Direct edition feature on
current hardware.

The SMC needs care too. Stats, an open source monitor, keeps a table of
keys for each chip family. In Stats issue 1703, its maintainer describes
finding those keys as guessing. Mystral issue 8 found keys on an M4 Pro
that sit at exactly 40.00 °C, keys that read below 10 °C, and keys that
copy others at a fixed offset. A maximum or a mean over every key would
be wrong on such a Mac.

I propose this reduction:

1. A pure function takes the chip family and a list of named readings.
   It returns a CPU value, a GPU value, or neither. Fixtures test it.
2. The Direct edition reads the SMC, because the GPU keys are there and
   the independent tools read it.
3. A table lists the CPU keys and the GPU keys for each chip family. I
   can verify the M4 Pro row on your Mac. Every other row would start
   from Stats' table, credited in a comment once I've checked its
   license, and unverified by us.
4. The function drops readings below 10 °C or above 120 °C as invalid.
   Stats uses the same range for its CPU sensors. `PMU tcal` is a
   calibration constant, and the function always drops it.
5. Each number is the hottest valid sensor in its group. Throttling
   follows the hottest point, and an average can hide one hot core.
6. The tooltip names the source: "Hottest of 12 CPU sensors".

The alternative to step 5 is the average. Stats' menu bar figure,
macmon, and mactop all show a mean, which reads lower than a maximum.
Whichever you pick, Phase 3 compares key by key against one independent
tool, then states the reduction. Stats is my candidate, because its
Sensors module lists SMC sensors one by one and reports both a hottest
and an average value.

That comparison has a limit. If our table starts from Stats' table,
agreeing with Stats proves we read and decode the keys correctly. It
can't prove a key measures what its label says. So the M4 Pro row gets
two more checks. The first is macmon, which classifies keys by prefix
with its own code. That makes it a second opinion on which keys count as
CPU and which as GPU. The second is a load test, which shows what a key
measures. Under a CPU-only load the CPU number should climb first, and
under a GPU-only load the GPU number should. Rows for other chips stay
marked unverified until someone runs the same checks on that chip.

### Question 8: a chip the app doesn't recognize

The app works down this list and stops at the first step that succeeds.

1. The chip family is in the table: show CPU and GPU from its keys.
2. The family is unknown, and the SMC has valid keys under both the CPU
   prefixes (`Tp`, `Te`) and the GPU prefix (`Tg`): use the prefixes.
   Both macmon and mactop classify every chip this way. The tooltip says
   the sensor names are unverified for this Mac.
3. The SMC gives nothing usable, and HID names carry labels such as
   `pACC`, `eACC`, or `GPU`: use those labels. M1 Macs report them.
4. Only unlabeled die sensors answer: show one number, labeled "Chip
   temperature", from the hottest valid die sensor. Show no CPU and GPU
   split.
5. Nothing valid answers: show "Temperature unavailable on this Mac" and
   the thermal state.

Step 2 is a judgment call. It gives a new chip numbers on its first day,
and it fails safely when Apple renames keys. Stats' table says that
happened on the M3 family, where the performance cores and the GPU moved
to a `Tf` prefix. There the GPU prefix finds nothing, and the app drops
to the next step.

The app never guesses a split from unlabeled sensors, and never shows
zero. On an unknown chip it writes the sensor names to the unified log
once, so a user can send them in a bug report.

### Question 9: what each edition shows

Your default holds: Direct shows degrees, and the App Store edition
shows the thermal state from `ProcessInfo.thermalState`.

The reason is policy. The sandbox allowed the HID route on November 13,
so nothing technical forces the split. Four of the six HID functions the
route needs are missing from the public SDK headers. The SDK does
declare another way to list the sensors, and the kit tries it. If it
works, the count drops to two. The two calls that read a value stay
undeclared either way. App Review guideline 2.5.1 limits store apps to
public APIs. Apple's developer support has said three times on the
forums that reading CPU temperature is unsupported. Rule 6 needs your
written approval before the App Store binary carries those calls.

You called the review risk unsettled, and the research agrees. I found
no Apple statement and no documented review decision that names these
HID functions, for or against. What I found falls into four groups, and
most of it comes from search extracts of store listings and vendor
pages.

- Established monitors on the store get temperatures from a helper the
  user downloads outside the store. That is how iStat Menus 7,
  iStatistica, and MenuBar Stats all work.
- Open source projects with two editions drop degrees from the store
  edition. Core-Monitor, MacFan, and eul do this, and MacFan shows the
  thermal state there, which is your default.
- A few small store apps appear to show degrees from the store build
  itself: Heatsink, TempsNow, and iCPUTemperature. I couldn't confirm
  how they read the sensors or which entitlements they carry.
- Developers who asked for a sandbox exception to read CPU temperature
  report rejections in 2018, 2019, and 2023. Those concern the exception
  entitlement, not the HID functions.

Developers report that Apple's upload check flags C symbols by name,
under the code ITMS-90338. I found two reports on the forums. Thread
711003 is a Flutter app that doesn't name its platform. Thread 129541 is
a Mac Catalyst app, where the check flagged public IOKit calls and later
cleared them with no code change. So the check goes by name and makes
mistakes. Apple doesn't document how it decides, and I can't say whether
it would flag these functions in a Mac app.

Coverage of the 2019 Electron rejections, on 9to5Mac, The Register, and
Michael Tsai's blog, quotes App Review warning that concealing such
calls can end a developer account. I saw that wording in search extracts
only. The App Review guidelines carry a clause to the same effect, on
hiding undocumented features in a binary. Confirm its number and wording
on the live page. So if you ever approve this route for the store, the
calls should be declared openly, not resolved by name at run time.

Two checks could narrow the risk before you decide, and both are yours
to run. A TestFlight upload of a build that carries the calls would show
whether the automated check flags them, with no review submission.
Xcode's Validate App step may run the same check, but I couldn't confirm
that. A clean result from either is weak evidence, and neither is App
Review's answer. And `codesign -d --entitlements -` plus `nm -u` on
Heatsink or iCPUTemperature would show how a shipping app does it.

One finding sits outside the four feedback items. Apple's developer
support said in 2016 (forum thread 51595) and again in December 2024
(thread 770333) that only registry properties with a constant in the SDK
count as API. The 2016 reply adds that using others would be grounds for
rejection. The same engineer notes that they don't speak for App Review.
Read both threads before you rely on my summary. The GPU tab reads
`PerformanceStatistics` and `AppUsage`, which have no SDK constant that
I know of. That exposure exists today, and this release doesn't change
it.

The thermal state may disappoint on a desktop. Sleepless pull request 17
saw it stay at nominal through 150 seconds of full load on an M4 Pro
MacBook Pro. I found no measurement on a Mac mini.

One detail applies wherever the app shows it. Apple's documentation says
to read `thermalState` once before registering for its change
notification. Phase 3 reads it first, then registers.

A finer signal exists. The thermal pressure level has five steps where
the thermal state has four, and it separates moderate from heavy. The
SDK declares it in `libkern/OSThermalNotification.h`, and Apple's
developer site doesn't document it. The kit reads it from the sandboxed
bundles. A reading of zero proves nothing, because a name the sandbox
hides also reads zero. The test is `./run.sh sensors` under sustained
load, where the sandboxed bundles must print the same non-zero level as
the unsandboxed one. If they do, the App Store edition could show it in
place of the thermal state. That's your call, and it is decision 9.

A third public signal is the CPU speed limit from
`IOPMCopyCPUPowerStatus`, which Chromium reads beside the thermal state.
I expect it to report nothing on Apple silicon. The kit prints what it
returns, and it may matter more on Intel.

One line in the brief conflicts with another. Phase 3 says to gate
temperature the way Quit is gated, and it says unapproved code must be
absent from the App Store binary. Quit is gated at run time, and its
code ships in both binaries. Only Sparkle is absent, because only
Sparkle sits behind the compile-time flag. I recommend both gates:

- Compile time decides presence. The Swift sensor reader sits behind a
  compilation condition, the way `SparkleUpdaterClient` sits behind
  `DIRECT_EDITION`. I'd keep its declarations in Swift, inside the same
  `#if`, because both flavors share the bridging header and a Swift
  condition can't reach into C.
- Run time decides the interface. A `TemperatureCapability` value drives
  the views, so they read like the Quit gating and tests can inject it.

Two consequences follow from how the tests run today.

No test run compiles `DIRECT_EDITION` code. The test host is the App
Store flavor, and turning the flag on would pull in Sparkle. So I
propose a separate condition for the sensor reader, set in
`Direct.xcconfig` beside `DIRECT_EDITION`. The unsandboxed test host can
switch it on by itself, the way it runs `DriveHealthTests` today. The
table, the reduction, and the formatting stay outside the `#if`, so
fixture tests cover them in every build. `Direct.xcconfig` gains one
setting, and that's a build-setting change for you to approve.

A hosted test can pin the absence only in the Debug test host, as
`UpdaterGatingTests` does for Sparkle. The binary that ships is the
Release build. So I'd add a script that scans the built App Store
executable for the HID function names and "AppleSMC", and fails if it
finds any. You'd run it before you archive.

If you later approve the HID route for the App Store, it becomes a
second flag. On this Mac it would add one chip temperature there, with
no GPU number, and it would read lower than Direct's. The same approval
would make a drive temperature readable in the App Store edition, from
the `NAND CH0 temp` sensor.

### Placement: where the reading appears

You didn't ask a placement question, and Phase 3 needs an answer, so
this is a proposal for you to approve.

The reading goes in the header of both skins, on every tab. Each header
already has a fixed height, and neither gains a row, so the popover's
size can't change.

- In the Classic skin it sits at the trailing end of the memory pressure
  row (`UI/PopoverView.swift:72-77`). That row holds the pressure badge
  and the swap figure, and its right half is empty.
- In the Porcelain skin it sits at the trailing end of the usage detail
  line under the headline number
  (`UI/MaxHeadroomPopoverView.swift:154-158`). The header keeps its 222
  points.

The slot always shows one of three things:

- Degrees, where you approved them and the sensors answer: "CPU 54°C ·
  GPU 48°C". The fallback in question 8 shows "Chip 54°C".
- The thermal state everywhere else: "Thermal state: Nominal".
- "Temperature unavailable", when the edition should have degrees and
  the latest sample has no valid reading. The tooltip and the
  accessibility label then add the thermal state.

A reading belongs to one sample. If the sample that just landed has no
valid value, the slot says unavailable. It never repeats the last good
number.

The GPU tab also gains a "GPU temperature" row in Direct. It is built in
`UI/StatRow.swift` beside the drive temperature row, so both skins draw
the same string. The list scrolls inside a fixed height, so the extra
row changes no sizes.

The locale rule is already solved. `ValueFormatting.temperature` formats
the drive temperature in the unit the user's region uses
(`UI/ValueFormatting.swift:67`), and the new readings go through it.

I'd leave temperature out of the menu bar text in this release. It is a
second place to keep current while the popover is closed, and nobody
asked for it.

I couldn't check the fit. The Classic row has about 316 points for the
badge, the swap figure, and the reading. `PopoverVisualTests` renders
both skins, and the final look is yours to confirm. The glossary and
Help each gain a short entry on what the number is and why the editions
differ.

### Question 10: Intel

The app builds for Intel. `Scripts/build-direct.sh:46` and
`Scripts/release-direct.sh:139` set `ARCHS=arm64 x86_64`. The App Store
configuration sets no architecture, so it takes Xcode's standard pair
unless your archive step narrows it.

I recommend that Intel Macs show the thermal state in both editions,
with "Temperature unavailable on this Mac". Intel has well-known SMC
keys: `TC0D`, `TC0E`, `TC0F`, and `TC0P` for the CPU, and `TG0D`,
`TG0P`, and `TCGC` for the GPU. I have no Intel Mac to check them on,
and an unverified number breaks your rule about readings shown as
current. If you have an Intel Mac, `./run.sh sensors` on it settles the
question, and Direct could then show degrees there too. I found no
temperature route on Intel that works in the sandbox.

## History

### Question 11: sampling while the popover is closed

No, with default settings. `MonitorStore.stopIfIdle()` stops the timer
when the popover closes (`App/MonitorStore.swift:360-362`). Sampling
continues only when menu bar text or CPU alerts are on
(`App/MonitorStore.swift:152-154`). Both default to off.

History therefore needs a sampler that runs all day. It shouldn't be the
existing tick. That tick sweeps every process, reads the socket tables,
and runs the hardware sweep. History at the system level needs none of
that.

I propose a host-only sample: two `host_statistics` calls, two sysctls,
the thermal state, and the sensors where the edition has them. It reads
no process table.

Its cost isn't measured. `./run.sh` writes `out/cost-*.txt` with the
time per host-only sample, per process sweep, and per sensor read. At
one sample every 10 seconds, a sample that costs 1 ms uses 0.01% of one
core and wakes the app six times a minute. One write per minute adds one
small transaction.

For energy, the measurable stand-ins are CPU time and wakeups. `./run.sh
baseline` records both for the running app over 60 seconds, with the
popover closed and then open. That is also the before number rule 9 asks
for, which I don't have yet.

Apple publishes no energy cost per wakeup, so I use two reference
points. The source of Apple's `top` scores power as CPU time plus 500
microseconds for each idle wakeup, over elapsed time. By that formula,
one wake every 10 seconds that uses 1 ms of CPU scores 0.015, where 100
is one core kept busy. And Apple's energy guide says to investigate an
idle app that wakes more than once a second. This sampler wakes once
every 10 seconds.

App Review guideline 2.4.2 is the rule this design has to meet. It says
apps shouldn't rapidly drain the battery or perform excessive write
cycles to the solid state drive. This design wakes once every 10 seconds
and writes about 6 MB a day (question 12). I think both sit well inside
the rule. The baseline will show whether the wakeup figure holds in the
running app.

Five design points keep the cost down and the numbers right.

- The timer fires at fixed deadlines on a clock it names. Each deadline
  comes from the one before, and the timer skips a deadline that has
  already passed. The display loop today sleeps for the interval after
  each refresh (`App/MonitorStore.swift:348`), so it drifts by the work
  time. Its default clock keeps running during sleep, so a pending sleep
  fires as soon as the Mac wakes. I expect a recorder built that way to
  sample in every brief maintenance wake. The recorder's timer uses the
  clock that stops during sleep.
- The timer carries a tolerance of at least one second, so macOS can
  batch the wakeup with other work. Apple's energy guide recommends 10%
  of the interval.
- The recorder accepts late samples. CPU comes from cumulative tick
  counters, so a late sample still yields an exact average for the time
  it covers.
- Intervals are measured on an uptime clock, the kind `SamplerService`
  already uses (`Sampling/SamplerService.swift:88`). That clock stops
  while the Mac sleeps, and so do the CPU counters. Rows are stamped
  with wall time.
- In Low Power Mode the recorder samples once a minute.
  `ProcessInfo.isLowPowerModeEnabled` is public from macOS 12. The
  `samples` column shows the thinner coverage. This one is my addition,
  so it's in the decisions list.

App Nap is the open risk. macOS can slow the timers of an app with no
visible window. Apple's only published rule is in the Foundation release
notes for OS X 10.9. It says a menu bar app like this one isn't eligible
unless it opts in. That note is from 2013 and says the rule may change.
The opt-in key it names is missing from Apple's current reference. So I
treat eligibility on macOS 14 through 27 as unknown.

The open source kernel reads as capping timer deferral for a napped app
at 1 ms on Apple silicon. If that holds, the timer's own tolerance
decides how late a sample runs there. On Intel the same tables allow up
to 10 seconds, so history needs its own check on an Intel Mac.

Neither reading is a measurement, and App Nap can be measured. The
kernel sets a flag on a napped process, and `proc_pidinfo` returns it.
The flag's name is in a private header. I'd use it in the probe and a
debug log, and keep it out of the shipped app. `./run.sh baseline` now
counts how much of each 60-second window the app spent napped. Phase 4
then logs the real gap between samples for an hour with the popover
closed. That log has to wait, because it needs the recorder to exist.

If the gaps stretch, the fix is a choice among three.
`ProcessInfo.beginActivity` is the documented way to opt out. Apple's
header describes activities as finite, though, so holding one for the
app's whole life is outside its stated use. An activity around each
sample is in bounds, and it may not stop the timer from slipping.
Chromium sets the `NSAppSleepDisabled` default from inside its own
process, and Apple calls that key a debugging aid. I'd measure all three
and bring you the result. The third is undocumented, so the App Store
edition would need your approval under rule 6.

Two smaller points come from the same research. A sleeping Mac wakes
briefly for maintenance, and Apple's developer support says apps run
during those wakes and can't detect them. So a sample or two can land
inside what looks like a sleep gap. I'd let those rows stand, since the
Mac was awake. And the kernel serves `host_statistics` from a one-second
cache once third-party processes have called it a few times in that
second. Every third-party process shares that count. Another monitor can
use it up, and the recorder then gets a copy up to a second old. CPU
percent is a ratio of tick counts from one snapshot, so a stale copy
shifts the window and leaves the value right. A test that samples in a
tight loop can read stale values, so the recorder's tests inject their
readings.

### Question 12: storage

The file is `History.sqlite`, in a `History` folder inside the app's
Application Support folder. For the App Store edition that resolves
inside its container. For Direct it resolves under
`~/Library/Application Support`. The two editions have different bundle
identifiers, so each keeps its own history.

I recommend marking the `History` folder as excluded from backups, since
the file changes every minute and is disposable. I expect a flag on the
folder to cover the database and its two side files and to survive Clear
History. `tmutil isexcluded` confirms that on your Mac.

The format is SQLite through the system library, owned by one actor and
kept off the main actor. It uses write-ahead logging. A crash in the
middle of a write loses at most the transaction in flight and leaves the
file consistent.

The `synchronous` setting is a choice. With `NORMAL`, SQLite doesn't
sync on an ordinary commit. It syncs at each checkpoint, and once more
when the log starts over. So a power cut can lose the rows committed
since the last checkpoint. At one row a minute and a checkpoint every
250 pages, that could be a few hours of history. With `FULL`, SQLite
syncs after every commit, which narrows the loss to about the last
minute. That costs one sync a minute. Your Mac has no battery, so I
recommend `FULL`.

One macOS caveat applies to both settings. A plain sync on macOS can
leave data in the drive's own cache. A full flush is a separate request,
and SQLite makes it only when `fullfsync` or `checkpoint_fullfsync` is
on. Apple's guidance on disk writes says even a full flush can lose data
in a sudden power loss. So `FULL` shrinks the window without
guaranteeing it. A 2022 write-up also reports that Apple's build asks
for a lighter barrier where stock SQLite asks for the full flush. I
couldn't confirm that. I'd also turn on `checkpoint_fullfsync`, so the
few checkpoints a day ask for the full flush.

The recorder sets every pragma explicitly, because Apple's build of
SQLite differs from stock. The kit records its compile options. Two of
them could move numbers here. A default size limit on the log would
shrink it between checkpoints, and a default full flush at checkpoints
would already be on. I haven't confirmed either.

One strict-concurrency detail shapes the code. The connection handle is
not `Sendable`, so under Swift 6 the actor can't close it from its own
`deinit`. A small final class owns the handle and closes it. Swift's
isolated `deinit` would also work, but it needs macOS 15.4, and the app
supports macOS 14.

I recommend SQLite over SwiftData for three reasons. The schema is one
table of integers, and the file size is predictable. An actor around one
connection also fits strict concurrency without a main-actor model
context.

The schema is one row per minute, integers only.

| Column | Meaning |
| --- | --- |
| `ts` | Start of the minute, Unix seconds, UTC. Primary key. |
| `samples` | Samples folded into the row. |
| `cpu_avg`, `cpu_peak` | Hundredths of a percent of machine capacity. |
| `mem_avg`, `mem_peak` | KiB in use. |
| `swap_avg`, `swap_peak` | KiB. |
| `gpu_avg`, `gpu_peak` | Hundredths of a percent. Optional, see question 14. |
| `cpu_temp_avg`, `cpu_temp_peak` | Tenths of a degree Celsius. Null when unread. |
| `gpu_temp_avg`, `gpu_temp_peak` | The same. |
| `temp_source` | Where the temperatures came from: none, the key table, the prefix rule, HID labels, or one chip value. |
| `thermal_peak` | Worst thermal state in the minute, 0 to 3. |
| `pressure_peak` | Worst memory pressure level in the minute. |

A second small table holds the schema version and the Mac's total
memory.

For write cadence, the recorder samples every 10 seconds, holds the
minute in memory, and writes one row when the minute closes. On quit it
writes the partial minute with its sample count.

Pruning runs at launch and once a day, and deletes rows older than 30
days. The file doesn't shrink, and SQLite reuses the freed pages.

For size, I benchmarked this schema on Linux with SQLite 3.53.1 and
43,200 rows. File size follows from SQLite's format, so I expect the
same on macOS. Timings moved between runs and will differ on your Mac,
so I give them as bounds. The benchmark is `storage-bench.py` in the
kit, and `./run.sh storage` repeats it on your Mac.

| Measure | Result |
| --- | ---: |
| File size, scaled integers | 2,465,792 bytes (57.1 bytes a row) |
| File size, percent and temperature columns as floating point | 4,550,656 bytes |
| One insert in its own transaction, from Python, `NORMAL` | under 30 microseconds |
| The same with `FULL`, in this container | 60 to 80 microseconds |
| Write-ahead log, peak at SQLite's default checkpoint interval | 4,124,152 bytes |
| Write-ahead log, peak with a checkpoint every 250 pages | 1,038,272 bytes |
| Written to the log by one day of one-row commits | 6,097,632 bytes (4,234 bytes a commit) |
| Prune one day | under 3 ms |

So 30 days costs about 2.4 MB, plus a write-ahead log. Setting
`wal_autocheckpoint` to 250 pages holds the log near 1 MB. A size limit
alone doesn't: with `journal_size_limit` set to 1 MB the log still
peaked at 3.9 MB. The cost of a sync depends on the drive, so the `FULL`
figure is the one to re-measure on your Mac.

A day of recording writes about 6 MB to the log, which is about 2 GB a
year. Each one-row commit writes a whole 4 KB page, so the 82 KB of rows
is a small part of it. Checkpoints add little, because they copy each
changed page once.

### Question 13: one-minute rollups

I agree with the default: one row a minute, an average and a peak,
43,200 rows for 30 days. Three details make the numbers honest.

The CPU average comes from the tick counters at the two ends of the
minute, so it is exact however many samples landed. The peak is the
highest 10-second window, which reads lower than an instantaneous spike
would. The `samples` column records how much of the minute was covered,
so a partial minute never passes as a full one.

### Question 14: the metrics

Your list holds, with one change and two additions.

The headline headroom number needs no column. It exists in the Porcelain
skin alone, and the code derives it from the other values
(`UI/MaxHeadroomPopoverView.swift:42-61`,
`UI/ValueFormatting.swift:77-81`). The CPU tab shows 100 minus CPU
percent, and the Memory tab shows 100 minus memory used over total. The
History view can derive both the same way.

I recommend adding the memory pressure level. The sampler already reads
it, and it explains a slowdown better than bytes in use does.

GPU utilization is optional. The app has a GPU tab, so a user would
expect the series. It would need a new reader that takes one registry
property per sample. The existing `GPUSampler.sample()` also walks every
GPU client, 118 of them on November 13, so history shouldn't reuse it. I
have no cost number for the new reader yet.

Temperature columns stay null in the App Store edition and wherever no
valid reading arrives. The thermal state fills in everywhere. On a chip
that yields only the single chip temperature from question 8, that value
goes in the CPU columns and `temp_source` says so. The History view
labels the series from that column and breaks the line where the source
changes.

Put together, this is every metric, what is stored, and what the History
view draws.

| Metric | Stored | In the History view |
| --- | --- | --- |
| System CPU | Average and peak | A line, with a band up to the peak |
| Memory used | Average and peak | A line, with a band up to the peak |
| Swap | Average and peak | A second line on the memory chart |
| Memory pressure | Worst level in the minute | A colored strip under the memory chart |
| Headroom | Not stored. Derived from CPU and memory | The lowest headroom in the range, as a figure above each chart |
| GPU utilization | Average and peak, if you approve it | Its own chart |
| CPU and GPU temperature | Average and peak, in Direct | The temperature chart |
| Single chip temperature | In the CPU columns, marked by `temp_source` | The temperature chart, labeled "Chip" |
| Thermal state | Worst state in the minute, in both editions | A colored strip. It sits under the temperature chart in Direct and stands alone in the App Store edition |

### Question 15: what per-app history would cost

It costs more than the rest of history combined, in three ways.

Sampling is the large one. Per-app history needs the full process sweep
all day, which is the work the app skips today when the popover closes.
The sweep read 680 processes on your Mac on July 24. Its cost isn't
measured. `./run.sh cost` reports it.

Storage is the second. Benchmarked on Linux at 14 apps a minute, 30 days
is 604,800 rows and 17,248,256 bytes, or 16.4 MB. An hourly per-app
query over 30 days took 0.25 to 0.4 seconds.

The third is what the file says about you. A 30-day record of which apps
ran, and when, is more personal than system totals. It never leaves the
Mac, and I'd still want you to choose it on purpose.

I recommend leaving per-app history out of this release.

### Question 16: the History view

I recommend a separate History window. Charts need more width than the
popover's 340 or 460 points. A sixth tab would have to exist in both
skins and fit the fixed-height list. The window opens from the footer in
both skins and from Settings. It must go through a presenter that
activates the app, for the reason `SettingsWindowPresenter` exists.

The cheaper alternative is a History tab inside the Settings window. It
reuses a window that already works. It also puts content in a place
people visit to change options, which is why I rank it second.

The ranges are the three you named, each with a bucket size that keeps
the chart under about 1,500 points. Query times are from the same Linux
benchmark.

| Range | Bucket | Points | Query |
| --- | --- | ---: | ---: |
| 24 hours | 1 minute | 1,440 | under 4 ms |
| 7 days | 15 minutes | 672 | under 10 ms |
| 30 days | 1 hour | 720 | about 22 ms |

A bucket's average weights each minute by its sample count. A bucket's
peak is the highest peak inside it.

The charts use Swift Charts, stacked on a shared time axis: CPU, memory
with swap, and temperature, plus GPU if you approve that column. The
table in question 14 lists what each one draws. The App Store edition
draws the thermal state as a strip where Direct draws degrees. Each
chart draws the average as a line and shades a band up to the peak.

Two Swift Charts facts shape the code. The macOS 14 floor rules out the
newer vectorized plots, so the charts use one mark per bucket. That is
why each range stays under about 1,500 points. And forum thread 848280
reports that on macOS 27.0.1 a chart whose points share an identifier
across series draws one line or none. I read that thread through a
summary. The design below needs unique identifiers anyway, and Phase 4
checks the charts on macOS 14 and on 27.2.

Gaps render as gaps. A bucket with no rows draws nothing. Each unbroken
run of buckets is its own series, so no line crosses a gap. Apple
documents how a series splits a line and says nothing about gaps. So
this is my technique, and Phase 4 has to see it draw correctly. The
recorder detects sleep at sample time by comparing a clock that runs
during sleep with one that stops. It closes the minute at that point and
never computes a CPU average across the sleep. The wake notification is
a hint at best. Apple's developer support says an app can miss it.

### Question 17: the controls

A History section in Settings, on the General tab:

- A toggle, "Keep 30 days of history".
- A status line: "Recording since November 10. 2.4 MB on this Mac."
- A "Clear History…" button with a confirmation. It deletes the file and
  starts a new one.
- One caption: "History stays on this Mac."

Turning the toggle off stops recording at once. Existing rows stay until
they age out or you clear them.

I recommend the toggle starts off. Recording all day and writing to disk
are both new behavior, and an update shouldn't start them silently. The
History window's empty state offers to turn it on. The case for starting
on is that 30 days of data exists when someone first looks.

I recommend no export in this release. A save panel in the App Store
edition needs the user-selected file entitlement, which is a new
entitlement under rule 6.

History doesn't change the App Store privacy answers. Apple counts data
as collected only when it leaves the device, and this never does. That
is my reading of Apple's definition, and the store metadata stays yours.

## Version footer

### Question 18: where the line goes

One new row at the bottom of the popover, in both skins, below the
existing footer row. It holds the single line in your shape:

> Version 1.6.0 (18), built Dec 10, 2026, Direct edition.

The row is always present and always one line tall, so the popover grows
by a constant. `PopoverLayoutTests` asserts that heights are equal
across states and tabs, and it sets floors of 600 and 250 points. A
constant row keeps every one of those assertions true.

It can't share the existing footer row. The Classic skin is 340 points
wide (`UI/PopoverView.swift:31`), and the line runs 55 to 58 characters.
Beside the "Updated" text and three buttons it wouldn't fit.

The line uses the small caption style, one line, with a scale-down
before it truncates. Its tooltip and accessibility label carry the full
text, for locales with long dates.

I couldn't verify the pixel fit or the new height on a small display.
`PopoverVisualTests` renders it, and the final look is yours to confirm.

The About tab should use the same formatter, so the two places can't
disagree.

If you would prefer no growth at all, the line can live in About alone.
That adds the date to a tab that already shows the rest.

### Question 19: stamping the build date

A Run Script build phase writes the build time into a resource file
inside the app bundle. The app reads that file at run time.

- The phase writes `BuildStamp.txt` into the bundle's Resources folder.
  The file holds Unix seconds.
- The phase declares that file as its output. The App Store flavor
  sandboxes build scripts (`Configuration/Shared.xcconfig:25`), and a
  sandboxed script can write only what it declares.
- The phase runs on every build, the way the Sparkle phase already does.
- It honors `SOURCE_DATE_EPOCH` when set, so a reproducible build can
  pin the date.
- It runs before code signing, so the stamp is inside the signature.

A pure formatter turns the version, build, date, and edition into the
line. It takes the locale and time zone as inputs, so unit tests cover
it without a bundle. A hosted test checks that the stamp exists and
parses. If the stamp is missing, the line leaves out the date clause.

The edition name comes from `TerminationCapability.buildFlavorName`
(`App/ProcessTerminator.swift:17`), which the About tab already uses.

I ruled out three other ways. A script must not edit the generated
Info.plist, per `CLAUDE.md`. A C file with `__DATE__` updates only when
that file recompiles, so incremental builds would show a stale date. And
your brief rules out file modification dates.

Phase 1 touches `project.pbxproj` for the new files and the new phase.
It touches no signing setting and no version number.

## What blocks the next step

The measurements come first. I need a Mac for questions 1, 3, 4, 6, and
11, and for the app's own CPU and memory baseline. Either run the kit
and send back its `out/` folder, or attach your Mac to this session. The
kit's README has the commands.

Three checks need your eyes, because this session can't see your screen:

- Activity Monitor's Memory column for three processes, against
  `out/top-after.txt`. This confirms the oracle.
- Two app rows from each build's Memory tab, against the "Ours" column
  of the gap table. This confirms the replay.
- The popover in both skins, once Phases 1 and 3 add the footer row and
  the temperature reading.

Some numbers have to wait for a later phase. The cost of a GPU reader
waits for the reader. App Nap's effect on the timer waits for the
recorder. Intel waits for an Intel Mac.

The build is the second blocker. This container has no Xcode and no
Swift toolchain. Phases 1 through 4 need a Mac to build, test, and prove
zero warnings. I can't meet rules 2 and 7 from here.

The kit itself is unproven. I have never built or run `probe.m` or
`run.sh` on a Mac. `probe.m` passes a syntax check on Linux against
hand-written stand-ins for Apple's headers, which catches typos and
proves nothing about the real SDK. `analyze.py` passes its self-test on
invented data only. `run.sh` has run only against stand-ins for the
macOS tools, which checks its logic and nothing about the tools.

## Decisions I need from you

1. How do I get the measurements: you run the kit, or you attach the
   Mac?
2. Where are the Engineering Playbook and `AGENTS.md`?
3. If the name-port route returns footprint in the sandbox, do you
   approve switching the App Store edition to it?
4. Do you approve the two-part grouping fix (nested bundles, then
   executable paths) for both editions?
5. For system XPC services such as Safari's tabs, I recommend the
   coalition ID in Direct and the display name or nothing in the App
   Store edition. Agreed, pending the gap table?
6. Tolerances: Direct within 5% or 20 MB of `top`, and the App Store
   edition within 5% of `ps -o rss`. Do those two hold, or do you want
   different numbers?
7. Temperature: Direct shows degrees and the App Store shows thermal
   state. Do you approve the compile-time gate that keeps sensor code
   out of the App Store binary? It adds one setting to `Direct.xcconfig`
   and one script that scans the built App Store executable.
8. Hottest sensor or average, for the one CPU number and the one GPU
   number?
9. If the sandbox allows the five-step thermal pressure level, should
   the App Store edition show it in place of the four-step thermal
   state?
10. May the sensor table start from Stats' open source key lists, with
    credit, for chips I can't verify on your Mac?
11. On a chip the table doesn't know, may the app classify SMC keys by
    prefix, with a tooltip that says the names are unverified?
12. Intel shows thermal state alone. Agreed?
13. Placement: the reading goes in the header of both skins, plus a GPU
    temperature row on the GPU tab, and stays out of the menu bar text.
    Agreed?
14. History: does the toggle start off? A window, or a Settings tab?
    Should the recorder slow to one sample a minute in Low Power Mode?
15. History columns: add memory pressure? Add GPU utilization? Drop the
    stored headroom number in favor of deriving it? `FULL` or `NORMAL`
    for the sync setting?
16. Per-app history stays out of this release. Agreed?
17. Export stays out of this release. Agreed?
18. Footer: a new row that makes the popover slightly taller, or the
    About tab alone?
19. The kit: keep it in `Evidence/` as the record, or delete it after
    the measurements land? Your brief says delete. The earlier spikes
    stayed.
20. Branch name at push time. You asked for `feature/feedback-release`.
    This session is set up to push to `claude/laughing-dirac-4mtxyi`. I
    have pushed nothing, and I need your pick before I push anything.

### Where I read your brief differently

Your brief said you may change the defaults. These are the places where
I changed one, added one, or read a line my own way. Each is yours to
overrule.

- Alerts. CPU alerts already ship, so I read the non-goal as "no new
  alerts".
- Activity Monitor wording. Your brief expects resident size to read
  lower under pressure. All four samples on record read higher, so I'd
  have the sentence say "higher or lower".
- Temperature source. The November 13 spike proved the HID route. I
  propose that Direct reads the SMC, because the GPU keys are there.
- Unknown chips. I added a single "Chip temperature" fallback, which
  your brief doesn't mention.
- Gating. Your brief says to gate temperature the way Quit is gated. I
  propose a compile-time gate as well, because Quit's code ships in both
  binaries.
- History sampler. I propose a separate host-only sampler every 10
  seconds, not the existing tick. I added a slower rate in Low Power
  Mode.
- History metrics. Headroom is derived, not stored. I added memory
  pressure and the temperature source.
- History file. It is excluded from backups, and the toggle starts off.
- Footer. It gets its own row instead of sharing the existing one.
- The kit. Your brief says to delete spikes when Phase 0 finishes. I
  kept this one, because Phase 0 isn't finished until the kit runs.

## Sources outside the repo

I read these on December 10 and 11, 2026, unless a line says otherwise.
Each is a reading, and none replaces a measurement on your Mac.

- Apple, WWDC22 session 10106, on footprint and Activity Monitor:
  `developer.apple.com/videos/play/wwdc2022/10106/`
- Apple's `top` source and man page, for the `mem` column:
  `github.com/apple-oss-distributions/top`
- Apple's xnu source through tag `xnu-12377.121.6`, for the footprint
  ledger, `proc_pid_rusage`, `task_name_for_pid`, `task_info`, and
  coalitions: `github.com/apple-oss-distributions/xnu`
- Firefox source, `toolkit/components/processtools/ProcInfo.mm`, for the
  comment tying `phys_footprint` to Activity Monitor's column.
- A third-party copy of the macOS 27.2 App Sandbox profile, which its
  own repo labels unverified: `github.com/hideouts-io/sanbox-research`
- A third-party Brave measurement dated October 21, 2026:
  `github.com/krausest/AppMemoryReport`
- The `footprint` man page, read only through search extracts. The
  mirrors were blocked from this session.
- Apple, WWDC23 session 10266, on launchd as the parent of XPC services:
  `developer.apple.com/videos/play/wwdc2023/10266/`
- WebKit source, for how its helper processes are launched and named:
  `github.com/WebKit/WebKit`
- Chromium source, `base/process/launch_mac.cc`, for helpers launched as
  children of the main process: `github.com/chromium/chromium`
- xnu's `doc/observability/coalitions.md`, for what a resource coalition
  is and who uses it.
- A macOS 12 crash report for a WebKit content process, attached to an
  Apple Developer Forums thread.
- Qt's qtbase commit dd40306968 (task QTBUG-107167), for why Qt disables
  its responsibility calls outside developer builds. The bug report
  itself was blocked from this session.
- Apple Developer Forums threads 30522 and 689303, for setuid tools
  failing to launch under a sandbox, and thread 805696, for
  responsibility and launchd agents.
- Apple's IOKitUser and IOHIDFamily sources, for which HID functions the
  public headers declare: `github.com/apple-oss-distributions/IOKitUser`
- Apple Developer Forums threads 689556, 743133, and 747191, where
  Apple's developer support says CPU temperature has no supported API.
- App Review guideline 2.5.1:
  `developer.apple.com/app-store/review/guidelines/`
- Stats, for its SMC key table and its reductions:
  `github.com/exelban/stats`
- macmon and mactop, for prefix classification and averaging:
  `github.com/vladkens/macmon`, `github.com/metaspartan/mactop`
- btop pull request 1788 and issue 1653, for sensor dumps from M4 Pro
  and M5 Macs: `github.com/aristocratos/btop/pull/1788`
- Stats issue 1703, for how its key table was built:
  `github.com/exelban/stats/issues/1703`
- Coverage of the 2019 Electron rejections on 9to5Mac, The Register, and
  Michael Tsai's blog, read only through search extracts.
- The READMEs of mac-task-manager and carnival, for how the die sensors
  respond to CPU and GPU load: `github.com/zr750104/mac-task-manager`,
  `github.com/ChasoniCK/carnival`
- Chromium source, `base/power_monitor/thermal_state_observer_mac.mm`,
  for the CPU speed limit signal.
- Sleepless pull request 17 and Mystral issue 8, for the HID and SMC
  comparison on an M4 Pro and the SMC oddities. Both are single reports:
  `github.com/Aboudjem/Sleepless/pull/17`,
  `github.com/fexxdev/Mystral/issues/8`
- A macOS 11.3 SDK mirror, for `libkern/OSThermalNotification.h`. The
  macOS 27 SDK wasn't available to read.
- Apple Developer Forums replies from Apple's developer support in 2016
  and 2024 on which registry properties count as API.
- Electron's patch "mas: avoid private macOS API usage", for the calls
  it removes from Mac App Store builds: `github.com/electron/electron`
- Store listings and vendor pages for iStat Menus 7, iStatistica,
  MenuBar Stats, Heatsink, TempsNow, and iCPUTemperature, read only
  through search extracts. `apps.apple.com` was blocked from this
  session.
- The READMEs of Core-Monitor, MacFan, and eul, for what their store
  editions leave out.
- Developer reports of ITMS-90338 in Apple Developer Forums threads
  711003 and 129541, and reports of rejected sandbox exceptions on the
  same forums.
- Apple Developer Forums threads 51595 (2016) and 770333 (2024), for
  which registry properties count as API.
- Apple's libutil source, `humanize_number.c`, for how `top` rounds its
  memory column: `github.com/apple-oss-distributions/libutil`
- Apple's adv_cmds source for `ps`, for where its `rss` column comes
  from: `github.com/apple-oss-distributions/adv_cmds`
- Apple's Foundation release notes for OS X 10.9 and the Energy
  Efficiency Guide for Mac Apps, for App Nap, timer tolerance, and the
  wakeup guideline.
- xnu's `osfmk/kern/task_policy.c` and `bsd/kern/proc_info.c`, for the
  flag the kernel sets on a napped process.
- The `NSProcessInfo.h` header, for activities described as finite, and
  Chromium's browser startup code, for `NSAppSleepDisabled`.
- Swift's `RuntimeVersions.def`, for which macOS carries which Swift
  runtime: `github.com/swiftlang/swift`
- App Review guideline 2.4.2, on battery drain and write cycles.
- Apple's documentation for `isLowPowerModeEnabled` and for
  `thermalStateDidChangeNotification`.
- Apple's article "Reducing disk writes" and the `fsync` man page, for
  what a sync does and doesn't promise on macOS.
- xnu's timer coalescing tables in `osfmk/arm/arm_timer.c` and
  `osfmk/i386/i386_timer.c`, and the `host_statistics` rate limit in
  `osfmk/kern/host.c`.
- Apple's `top` source, `power.c`, for the power score formula.
- Apple Developer Forums threads 770517 and 796109, for wakes during
  sleep and missed wake notifications.
- SQLite's source, `pager.c` and `wal.c`, for when each `synchronous`
  setting syncs: `github.com/sqlite/sqlite`. `sqlite.org` was blocked
  from this session.
- Swift Evolution proposals SE-0327 and SE-0331, for why an actor can't
  close a SQLite handle in its `deinit`.
- Apple's Swift Charts documentation, and Apple Developer Forums thread
  848280, read through a summary.
- Apple's App Privacy Details page, for the definition of "collect".