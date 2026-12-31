# System Headroom sandbox feasibility spike

**Decision:** STOP. On macOS 26.5.2, sandboxed `proc_pid_rusage` returned
`EPERM` for every non-self same-user process, and no approved public
alternative was established.

**Resolved:** July 24, 2026. Vinny picked option 1 below. See
[Resolution](#resolution-july-24-2026) at the end of this document. Phase 1
is unblocked.

**Test date:** July 24, 2026

**Probe source:** `44ab12713a5f4a3fc1303cc82452176e5d80e953`

**Tester:** Codex, on Vinny Carpenter's development Mac

## What passed and what did not

- `sysctl(CTL_KERN, KERN_PROC, KERN_PROC_ALL)` enumerated 1,048 processes in the
  signed sandboxed app.
- `proc_pidinfo(PROC_PIDTASKINFO)` returned full task records for all 679
  non-self same-user processes in both snapshots. All 679 records had nonzero
  resident memory.
- Two samples produced positive CPU deltas for 101 same-user processes.
- `NSWorkspace.shared.runningApplications` returned usable names, bundle IDs,
  icons, and executable URLs.
- `proc_pid_rusage(RUSAGE_INFO_V4)` failed with `EPERM` for every one of the
  679 non-self same-user processes. Only System Headroom could read its own
  `phys_footprint`.

CPU and resident set size are available for same-user processes. The required
Activity Monitor-style memory value is not.

## Test environment

- macOS: 26.5.2 (25F84)
- Hardware: Mac16,11, Apple silicon (`arm64`)
- Logical processors: 14
- Xcode: 26.6 (17F113)
- Swift: 6.3.3
- SDK: macOS 26.5
- Deployment target: macOS 14.0
- Build: Release, Swift 6 strict concurrency, warnings as errors
- Sample interval requested: 2.000 seconds
- Sample interval measured: 2.054084042 seconds
- Mach timebase: 125 / 3
- Signed product:
  `DerivedData/Build/Products/Release/System Headroom.app`
- Launch method: direct execution of the signed app bundle's executable with
  `--phase-zero-probe`

This result proves behavior on macOS 26.5.2. It does not prove that every
supported macOS 14-26 release has an identical sandbox boundary.

## Sandbox and constraint proof

The release app was signed with an Apple Development identity. The signature
contained only the sandbox entitlement:

```text
[Key] com.apple.security.app-sandbox
[Value] true
```

`codesign -dvvv` reported:

```text
Identifier=com.vinnycarpenter.SystemHeadroom
flags=0x10000(runtime)
Runtime Version=26.5.0
```

The generated `Info.plist` contained:

```text
LSMinimumSystemVersion = 14.0
LSUIElement = true
LSApplicationCategoryType = public.app-category.utilities
```

The app used no subprocesses, helper tools, elevated privileges, network calls,
analytics, or third-party dependencies. It did not invoke `ps` or `top`, and it
used only the platform paths required by the brief. The privacy manifest
declares no tracking and no collected data.

One constraint conflict was discovered: the installed SDK's `libproc.h`
describes its process-information functions as private interfaces that are
subject to change. The requested Phase 0 calls were tested because the brief
explicitly required them, but shipping `proc_pidinfo` or `proc_pid_rusage`
needs a decision about the brief's public-APIs-only rule.

## Process classification

The report used four mutually exclusive classes:

1. **Own app:** PID equals the probe's PID.
2. **Same-user:** effective UID equals the probe's UID, excluding its PID.
3. **System/root:** effective UID is 0.
4. **Other-user:** every other effective UID.

An `NSWorkspace` match means the enumerated PID directly matched an
`NSRunningApplication`. Helper processes remain valid same-user processes even
when they do not match directly.

## Test protocol

Each snapshot called the requested paths in this order:

1. `sysctl(CTL_KERN, KERN_PROC, KERN_PROC_ALL)`
2. `proc_pidinfo(pid, PROC_PIDTASKINFO, ...)` for every PID
3. `proc_pid_rusage(pid, RUSAGE_INFO_V4, ...)` for every PID
4. `NSWorkspace.shared.runningApplications`
5. a second `KERN_PROC_ALL` enumeration used only to revalidate PID, start time,
   and UID after the measurement sweep

The first CPU sample is a baseline, not a zero-percent reading. PID plus process
start time guards the delta calculation against PID reuse. A proof is rejected
unless its identity also survives the post-sweep revalidation. The report
separately accounts for entries, exits, class transitions, unavailable task
pairs, counter regressions, and reused identities. `pti_total_user` and
`pti_total_system` are Mach ticks; the report converts their delta with
`mach_timebase_info` before calculating CPU percentage.

## Global call results

| Snapshot | Call | Return | `errno` | Bytes | Result |
| --- | --- | ---: | ---: | ---: | --- |
| T0 | `sysctl` size query | 0 | 0 | 682,344 | Success |
| T0 | `sysctl` data fetch | 0 | 0 | 679,104 | 1,048 processes |
| T0 | `NSWorkspace.runningApplications` | — | — | — | 135 applications |
| T0 | identity-revalidation `sysctl` data fetch | 0 | 0 | 679,104 | 1,048 / 1,048 identities revalidated |
| T1 | `sysctl` size query | 0 | 0 | 682,344 | Success |
| T1 | `sysctl` data fetch | 0 | 0 | 679,104 | 1,048 processes |
| T1 | `NSWorkspace.runningApplications` | — | — | — | 135 applications |
| T1 | identity-revalidation `sysctl` data fetch | 0 | 0 | 679,104 | 1,048 / 1,048 identities revalidated |

## Exact per-class counts

Every attempted call is counted once. A task-info success required the exact
`MemoryLayout<proc_taskinfo>.size`; an rusage success required return value 0.
Useful footprint additionally required `ri_phys_footprint > 0`.

| Snapshot | Class | PIDs | Task success / attempts | Resident > 0 | Rusage success / attempts | Footprint > 0 | Workspace matches |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| T0 | Own app | 1 | 1 / 1 | 1 | 1 / 1 | 1 | 0 |
| T0 | Same-user | 679 | 679 / 679 | 679 | 0 / 679 | 0 | 133 |
| T0 | System/root | 222 | 0 / 222 | 0 | 0 / 222 | 0 | 2 |
| T0 | Other-user | 146 | 0 / 146 | 0 | 0 / 146 | 0 | 0 |
| T1 | Own app | 1 | 1 / 1 | 1 | 1 / 1 | 1 | 0 |
| T1 | Same-user | 679 | 679 / 679 | 679 | 0 / 679 | 0 | 133 |
| T1 | System/root | 222 | 0 / 222 | 0 | 0 / 222 | 0 | 2 |
| T1 | Other-user | 146 | 0 / 146 | 0 | 0 / 146 | 0 | 0 |

## Failure breakdown

The final sandboxed run observed no process-churn failures. Every non-self
failure was a permission denial:

| Snapshot | Class | API | Failure | Count |
| --- | --- | --- | --- | ---: |
| T0 | Same-user | `proc_pid_rusage` | `EPERM` | 679 |
| T0 | System/root | `proc_pidinfo` | `EPERM` | 222 |
| T0 | System/root | `proc_pid_rusage` | `EPERM` | 222 |
| T0 | Other-user | `proc_pidinfo` | `EPERM` | 146 |
| T0 | Other-user | `proc_pid_rusage` | `EPERM` | 146 |
| T1 | Same-user | `proc_pid_rusage` | `EPERM` | 679 |
| T1 | System/root | `proc_pidinfo` | `EPERM` | 222 |
| T1 | System/root | `proc_pid_rusage` | `EPERM` | 222 |
| T1 | Other-user | `proc_pidinfo` | `EPERM` | 146 |
| T1 | Other-user | `proc_pid_rusage` | `EPERM` | 146 |

## CPU-delta proof

Finder provided a stable, non-self, same-user application proof:

| Field | Value |
| --- | ---: |
| PID | 714 |
| Bundle identifier | `com.apple.finder` |
| Icon available | Yes |
| T0 CPU ticks | 48,574,845,362 |
| T1 CPU ticks | 48,576,235,211 |
| Delta ticks | 1,389,849 |
| Delta CPU time | 57,910,375 ns |
| Delta wall time | 2,054,084,042 ns |
| Per-core convention | 2.8193% |
| Machine-capacity convention | 0.2014% |
| Resident bytes | 248,954,880 |
| `phys_footprint` | Unavailable (`EPERM`) |

Across the same stable interval, 101 of 679 same-user processes had positive
CPU deltas; 578 were unchanged. All 679 PIDs reconciled as stable pairs, with
zero entries, exits, class transitions, task-unavailable pairs, counter
regressions, or invalid/reused identities.

## Physical-footprint proof

| Class | Process | Rusage result | `phys_footprint` |
| --- | --- | --- | ---: |
| Own app | System Headroom | Success | 7,930,432 bytes |
| Same-user app | Finder | `EPERM` | Unavailable |
| System/root | Representative root process | `EPERM` | Unavailable |
| Other-user | Representative other-user process | `EPERM` | Unavailable |

Resident memory is not an acceptable synonym here. The same Finder sample had
248,954,880 resident bytes, but the product brief explicitly defines
memory as physical footprint.

## NSWorkspace metadata proof

`NSWorkspace.shared.runningApplications` returned 135 applications. All 135 had
names, icons, and executable URLs; 111 had bundle identifiers. All 135 PIDs also
appeared in the `KERN_PROC_ALL` table. Of those direct matches, 133 were
same-user and two were system/root.

The Finder CPU proof had a localized app name, bundle identifier, icon, and
executable URL. Metadata access is viable.

## Unsandboxed comparison

To isolate the cause, a temporary copy of the same release app was re-signed
with hardened runtime and no sandbox entitlement. No source or project setting
was changed.

- T0: 677 / 677 same-user `proc_pid_rusage` calls succeeded; all 677 footprints
  were nonzero.
- T1: 685 / 685 same-user calls succeeded; all 685 footprints were nonzero.
- Two identities changed or exited during T0 revalidation and were excluded.
  Across snapshots, nine same-user PIDs entered and one exited.
- A stable same-user app had both a positive CPU delta and a 39,158,768-byte
  physical footprint. The largest directly matched application footprint proof
  was Google Chrome at 350,538,344 bytes.
- System/root and other-user metrics remained unavailable to the normal user.

This proves the App Sandbox caused the same-user footprint denial. The temporary
unsandboxed copy was moved to Trash after the test.

The machine-readable reports are preserved in
[`Evidence/phase-zero-sandbox-report.json`](Evidence/phase-zero-sandbox-report.json)
and
[`Evidence/phase-zero-unsandboxed-report.json`](Evidence/phase-zero-unsandboxed-report.json).
Build, signing, executable-hash, entitlement, command, and report-hash
provenance is preserved in
[`Evidence/phase-zero-provenance.md`](Evidence/phase-zero-provenance.md).

## Exit decision

| Required result | Outcome |
| --- | --- |
| Sandboxed PID enumeration includes non-self same-user apps | Pass |
| Non-self same-user CPU deltas are readable | Pass |
| Non-self same-user resident memory is readable | Pass |
| Non-self same-user `phys_footprint` is readable | **Fail** |
| `NSWorkspace` supplies app metadata and icons | Pass |
| Public-API-only production path established | **Fail / unresolved** |

The Phase 0 exit criteria are not met. Per the build brief, work stops before
the data layer and UI.

## Options

1. **Keep Mac App Store distribution and App Sandbox.** Change the memory metric
   to resident set size and label it honestly. This preserves distribution but
   changes the metric semantics. It also still requires explicit acceptance of,
   or Apple confirmation about, the SDK's private-interface warning for
   `proc_pidinfo`.
2. **Keep exact CPU and `phys_footprint` semantics.** Distribute outside the Mac
   App Store without App Sandbox. This path was measured successfully for
   same-user processes, but it changes two hard constraints and retains the
   `libproc` API-status concern.
3. **Keep App Sandbox and a strict public-API interpretation.** Re-scope the app
   to overall system CPU and memory plus application metadata, without per-app
   rankings. This preserves the platform constraints but removes the product's
   signature feature.
4. **Ask Apple Developer Technical Support for a sanctioned path.** Request a
   written answer covering both non-self `phys_footprint` in App Sandbox and the
   App Store status of the required `libproc` calls before investing in the
   production architecture.

Recommendation: do not silently substitute RSS for physical footprint. If Mac
App Store distribution is non-negotiable, pursue option 4 first and treat
option 1 as the fallback. If exact Activity Monitor-style metrics are the
non-negotiable product requirement, option 2 is the only path this spike
actually proved.

## Resolution (July 24, 2026)

Vinny chose option 1: keep the Sandbox and the App Store, and swap the
memory metric from physical footprint to resident size.

`proc_pidinfo(PROC_PIDTASKINFO)` already returns `pti_resident_size` for
every same-user process, so the app does not need `proc_pid_rusage` at all
going forward. Dropping that call also removes 679 guaranteed `EPERM`
attempts per tick, which helps the 0.5 percent CPU budget in the brief.

The UI labels this value plainly instead of calling it unqualified "Memory,"
so it never claims Activity Monitor parity it cannot deliver. Grouped totals
will run higher than Activity Monitor's phys_footprint numbers for apps with
many helper processes. RSS counts shared framework pages once per process,
not once per app. Chrome and Safari will show this drift the most.

Filing an Apple DTS request about non-self `phys_footprint` access under
Sandbox remains worthwhile, and it can happen independently of the app
build. It does not block Phase 1.

## Direct-edition follow-up (August 16, 2026)

The original resolution predated the unsandboxed Direct edition. Once that
edition existed, continuing to use RSS in both builds left Activity
Monitor-compatible data available but unused.

The sampler now selects its per-process memory metric from the signed app's
actual sandbox entitlement:

- App Store (sandboxed): `pti_resident_size`, visibly suffixed `RSS` and
  explained in Help and row tooltips.
- Direct (unsandboxed): `ri_phys_footprint` from
  `proc_pid_rusage(RUSAGE_INFO_V2)`, with no RSS fallback.

The distinction matters in both directions. Grouped RSS can exceed physical
footprint when shared pages are counted for multiple helpers, while GPU-backed
workloads such as local model runners can have RSS far below their physical
footprint. The large headroom value remains a host-wide measurement; this
change applies to ranked app and child-process rows.

Phase 1 starts from this commit. The `PhaseZero` probe target is retired: its
findings are permanent above, and its source is recoverable from git history
at `44ab12713a5f4a3fc1303cc82452176e5d80e953` if it is ever needed again.

## Process termination spike (July 26, 2026)

Same machine, macOS 26.5.2 (25F84). Probe source and raw results live in
[`Evidence/termination-spike/`](Evidence/termination-spike/). The design
that consumed these findings is
`docs/superpowers/specs/2026-07-26-popover-quit-design.md`.

A probe carrying only `com.apple.security.app-sandbox`, matching the
shipping app, cannot terminate any non-child process:

- `kill()` returned `EPERM` for signal 0, SIGTERM, and SIGKILL.
- `NSRunningApplication` `terminate()` and `forceTerminate()` returned
  `NO`, and the target survived.
- Apple-event quit sends failed with `procNotFound` (-600) under both
  pid and bundle-id addressing. The seatbelt logged
  `deny(1) appleevent-send com.apple.textedit` (checker `appleeventsd`)
  with and without `com.apple.security.automation.apple-events`. That
  entitlement belongs to hardened runtime and does not open the sandbox.
  The sandbox's own allowances, `scripting-targets` and per-app
  temporary exceptions, cannot cover arbitrary apps.

The identical unsandboxed binary quit TextEdit via `terminate()`, and so
did a hardened-runtime signed copy, which notarization requires.

Consequence: the popover quit feature is capability-gated. The Mac App
Store build shows no quit UI, and only the unsandboxed Developer ID
build terminates processes. Do not "fix" the sandboxed build by adding
termination UI; the OS denies the operation itself.

## Port enumeration spike (August 1, 2026)

Same machine, macOS 26.6 (25G72). Probe source and raw results live in
[`Evidence/ports-spike/`](Evidence/ports-spike/). The design that
consumed these findings is
`docs/superpowers/specs/2026-08-01-ports-view-design.md`.

A probe carrying only `com.apple.security.app-sandbox`, matching the
shipping app, measured the two candidate paths for mapping listening
ports to owning processes:

- The lsof-style walk is closed: `proc_pidinfo(PROC_PIDLISTFDS)`
  returned `EPERM` for every one of 679 non-self same-user processes
  (and for root and other-user), succeeding only on self. Same boundary
  shape as `proc_pid_rusage` in Phase 0 — task info is same-user
  readable, fd info is not.
- The netstat-style path is open: `sysctlbyname` for
  `net.inet.tcp.pcblist_n` and `net.inet.udp.pcblist_n` returned the
  full global tables, byte-for-byte comparable to the unsandboxed
  control, including owning pids (`so_last_pid`/`so_e_pid`). The table
  is not uid-filtered, so root listeners are visible — the only place
  in the app where non-same-user process facts are readable.
- `com.apple.security.network.client` changed nothing in either
  direction.

Two follow-up measurements the same day (`bindprobe.c` in the evidence
directory): the sandbox also denies `bind()` outright — TCP and UDP,
wildcard and loopback, EPERM without `com.apple.security.network.server`
— so a test cannot create its own listener inside the sandboxed test
host; and `/usr/sbin/netstat` execs fine from the sandbox (the child
inherits the profile and the sysctl is allowed), so netstat's own
parse of the same table is available as a live cross-check oracle.

Caveat carried into the design: the `pcblist_n` record layouts are not
in the public SDK (xnu source only), so the app hand-copies them —
contained by the records' self-framing (`xgn_len`/`xgn_kind`), a
defensive parser, and a live test inside the sandboxed test host that
cross-checks the parsed (port, pid) listener set against
`netstat -anv` on every run.

## Port enumeration signing-context follow-up (September 16, 2026)

On the release Mac running macOS 27.0 (26A428), `direct-release prepare`
initially failed four of the five `PortsSamplerLiveTests`. The complete run
executed 106 tests; the failing assertions required populated socket tables
or their derived rows. TCP agreement alone passed because both the app's
parser and its child `netstat` returned empty sets. The initial log is
`build/direct-runs/20260916-135543-19406/logs/03-app-tests.log`.

The syscalls succeeded, but returned only the two generation headers (48
bytes), despite nonzero socket counts in those headers. A controlled probe
then used the production sampler/parser and the production App Sandbox
entitlement. Re-signing the same `PortProbe.app` with the two installed
identities produced these observations without changing its source or SDK:

| Signing identity | TCP table | UDP table | Parsed listeners |
| --- | --- | --- | --- |
| Apple Development | 48 bytes | 48 bytes | 0 |
| Developer ID Application | 61,648 bytes | 28,200 bytes | 17 TCP, 15 UDP |

A Developer ID-signed loose executable still returned 48-byte tables; the
populated-table result above was observed in the sandboxed `.app` bundle.
These are measurements of this machine, OS build, and signing contexts. They
do not establish the underlying OS policy, a universal restriction on Apple
Development certificates, or the behavior of an App Store-distributed build.
The probe source and local bundles are under `build/ports-diagnosis/`; these
diagnostic artifacts are ignored by git.

The unchanged five live-port tests subsequently passed with the sandboxed
Debug test host and test bundle signed using the configured Developer ID
identity. The evidence is
`build/ports-diagnosis/developer-id-tests.log` and its associated xcresult.
The log records the production `com.apple.security.app-sandbox` entitlement
and a passing Swift Testing summary with five tests.
The repaired workflow subsequently passed all 106 tests in 27 suites in
`build/direct-runs/20260916-140522-f9e002/logs/03-app-tests.log`, with the
sandbox entitlement and Developer ID identity recorded in that same log.

The release wrapper now passes `CODE_SIGN_STYLE=Manual`, the configured
`CODE_SIGN_IDENTITY`, and `DEVELOPMENT_TEAM` to the app test invocation.
It retains the Debug configuration, sandbox entitlement, and full test suite.
No parser, ABI layout, product entitlement, or test assertion changes were
needed. Archive signing and notarization remain separate later steps.

## Memory pressure and swap reads (October 26, 2026)

Two more sysctls were measured inside the sandboxed test host on macOS 27
(Darwin 27.0.0) for the 1.5.0 header badge: `kern.memorystatus_vm_pressure_level`
and `vm.swapusage`. Both succeed under the production
`com.apple.security.app-sandbox` entitlement with no further entitlement.
`HostPressureLiveTests` re-proves it on every run. A failed read maps to
nil and the badge shows Unknown rather than a guessed value.

The same day, `/etc/hosts` was read from the sandboxed test host for the
port rows' hostname aliases (`HostsFileLiveTests`): allowed, no
entitlement needed. A failed read leaves the menu at localhost only.

## GPU and drive readings spike (November 13, 2026)

Same machine, macOS 27.2.1 (26B131), Apple M4 Pro. Probe source and raw
results live in [`Evidence/gpu-drives-spike/`](Evidence/gpu-drives-spike/).
The design that consumed these findings is
`docs/superpowers/specs/2026-11-13-gpu-drives-tabs-design.md`.

One probe binary ran three ways: unsandboxed, sandboxed with a Developer
ID signature, and sandboxed with an Apple Development signature. Both
sandboxed runs carried only `com.apple.security.app-sandbox`, and they
agreed on every reading.

Open under the sandbox, with no further entitlement:

- GPU utilization, GPU memory, model, and core count from the
  `IOAccelerator` property `PerformanceStatistics`.
- Per-process GPU time from each `AGXDeviceUserClient` child
  (`IOUserClientCreator` names the pid, `AppUsage` carries
  `accumulatedGPUTime` in nanoseconds). All 118 clients were readable,
  root-owned ones included.
- Volume capacity and flags from Foundation's volume resource values.
- The physical disk behind a volume, found by walking the registry from
  the volume's `IOMedia` up to its `IOBlockStorageDriver`, plus that
  driver's byte counters.

Closed under the sandbox:

- NVMe SMART. `IOCreatePlugInInterfaceForService` returned `0xe00002be`
  and the kernel logged `deny(1) iokit-open-user-client
  AppleNVMeSMARTUserClient`. The unsandboxed control read 3% used, 100%
  spare, and 311 K through the public `NVMeSMARTLibExternal.h` interface.
- IOReport (GPU energy and frequency). Private, and denied anyway:
  `deny(1) iokit-open-user-client IOReportUserClient`.
- The home folder. `deny(1) file-read-data`, so no folder sizes.

The boundary has one shape: reading a registry property is allowed, and
opening a user client is not. It matches the earlier findings that task
info is readable and fd lists are not.

Consequence: the GPU and Drives tabs ship in both editions from registry
properties and Foundation values. SSD health and drive temperature are
capability-gated to the unsandboxed Direct build, the same rule as
termination. Do not add them to the Mac App Store build; the OS denies
the read itself.

Caveats carried into the design: the property names are undocumented,
and this spike measured one Apple silicon Mac on one OS release. Every
reading maps a missing key to an unavailable state. `GPUSamplerLiveTests`
and `DriveSamplerLiveTests` re-run the open reads inside the sandboxed
test host on every run.

One limit on those tests, measured the same day: the test action signs
the host with a temporary exception for read-only access to `/`. The
registry reads do not pass through it, so the tests are sound proof for
them. The volume values are file-backed, so for those the probe above,
signed with only the app-sandbox entitlement, is the proof.

## CPU and GPU temperature spike (December 20, 2026)

Question: can the app show CPU and GPU temperature, and in which
edition? The probe, its transcripts, and the full results live in
[`Evidence/temperature-spike/`](Evidence/temperature-spike/). Measured
on macOS 27.3 (26C62), Mac16,11, Apple M4 Pro.

Readable by an unsandboxed process, with no entitlement:

- The SMC, through `IOServiceOpen` on `AppleSMCKeysEndpoint`. It holds
  1,728 keys. The `Tp`, `Te`, and `Tg` families are the performance
  cores, the efficiency cores, and the GPU.
- Under a 30-second CPU load the `Tp` keys rose 23.6 °C on average.
  Under a 45-second Metal load at 99% utilization the `Tg` keys rose
  44.1 °C and the hottest reached 86.7 °C.
- A read costs about 185 microseconds a key.

Not usable:

- The `Tp` keys while their cores sleep. They read below 10 or exactly
  40.0, so the reading drops those values.
- The private HID temperature sensors. All 70 are named `PMU tdie`,
  `PMU tdev`, `PMU tcal`, or `NAND CH0 temp`, and a sweep costs 93 ms.

Denied under the App Sandbox:

- Opening the SMC. `IOServiceOpen` returned `0xe00002e2`
  (`kIOReturnNotPermitted`) inside the sandboxed test host, signed
  Apple Development, on the same Mac and day.

The probe did not measure this. Its sandboxed bundle died with SIGTRAP
before `main()` in every run, signed ad hoc, and the cause was not
found. `TemperatureLiveTests.sandboxDeniesOpen` made the measurement
and repeats it on every run. The host's extra entitlements cover file
reads, not user clients, so its answer holds for the shipping sandbox.
It matches the November 13 rule: the SMC read opens a user client.

Consequence: CPU and GPU temperature are capability-gated to the
unsandboxed Direct build, behind `TemperatureCapability`, the same rule
as SSD health. Do not add them to the Mac App Store build.

Caveats carried into the design: the key names are undocumented, and
this spike measured one chip. A Mac whose SMC lacks these families shows
no temperature. Stats lists M3 performance cores and GPU sensors under a
`Tf` family that this build does not read.

## Version 2.0.0 Phase 0 spike (December 30, 2026)

Measured on macOS 27.3.1 (26C91), Mac16,11 (Apple M4 Pro). Two kits ran
with standalone bundles carrying only `com.apple.security.app-sandbox`
(verified by `real_home_list = denied`):

- [`Evidence/feedback-release-spike/`](Evidence/feedback-release-spike/):
  control + sandboxed Developer ID bundles.
- [`Evidence/v2-power-network-spike/`](Evidence/v2-power-network-spike/):
  control + sandboxed Developer ID + sandboxed Apple Development bundles.

### Physical footprint inside the App Sandbox (supersedes the v1.0 RSS-only finding)

The July 24, 2026 spike tested `proc_pid_rusage(RUSAGE_INFO_V2)` and
recorded `EPERM` for non-self processes. That still holds (`EPERM` on
943 of 943 non-self same-user processes). However, a second public-SDK
route succeeds under the shipping App Sandbox with no extra entitlement:

- **`task_name_for_pid` (`<mach/mach_traps.h>`) + `task_info(TASK_VM_INFO)` (`<mach/task.h>`):**
  returned `phys_footprint` for **942 of 943 non-self same-user processes**
  (948 of 949 including self) inside the sandboxed bundle, matching Direct
  and `top -l 1 -stats pid,mem` (944 of 945 agreed within 1 printed unit).
  Root and other-user processes remain invisible (0 of 377) in both editions.
- **Cost:** a full same-user sweep (951 processes) with resident size plus
  `task_name_for_pid`/`TASK_VM_INFO` took **1.68 ms** (faster than
  `proc_pid_rusage` at 2.10 ms). Every returned name port must be released
  with `mach_port_deallocate` to avoid Mach port leaks.
- **Consequence:** Version 2.0.0 switches the Mac App Store edition from
  RSS to physical footprint via `task_name_for_pid` + `TASK_VM_INFO`
  (while keeping `proc_pid_rusage` for self and Direct, and never silently
  falling back to RSS).

### Grouping signals readable inside the App Sandbox

- `proc_pidpath`: **941 of 943** same-user processes OK (`ENOENT=2`).
- `proc_name` (31-byte name, avoiding 16-byte `p_comm` truncation):
  **943 of 943** OK.
- `NSWorkspace.runningApplications` listed 182 entries (only 13 `.regular`
  apps), confirming that nested helpers and XPC/background apps listed by
  `NSWorkspace` currently short-circuit parent/bundle grouping and cause
  the largest memory gaps (e.g., Xcode Service + SWBBuildService = 467 MB,
  Claude child `node` processes = 288 MB, ChatGPT helpers = 239 MB).
- `responsibility_get_pid_responsible_for_pid` and `PROC_PIDCOALITIONINFO`
  succeeded at runtime but have **no public SDK declaration**; App Store
  2.0.0 stays on public APIs (`proc_pidpath` outermost `.app` bundle
  resolution, `proc_name`, and `.regular`-app ancestry).

### Power, Network, Thermal, and History signals inside the App Sandbox

All agreed identically across unsandboxed control, sandboxed Developer ID,
and sandboxed Apple Development:

- `ProcessInfo.thermalState` and `isLowPowerModeEnabled`: allowed.
- `IOPSCopyPowerSourcesInfo()`: allowed (**11–14 µs** avg); returns
  `count=0` on desktop Macs.
- `IOServiceMatching("AppleSmartBattery")` +
  `IORegistryEntryCreateCFProperties`: allowed (**32–35 µs** avg, 29 keys).
  **Desktop-Mac gotcha:** the service exists on desktop Macs with
  `BatteryInstalled = 0` and `ExternalConnected = 1`. Gate the laptop-only
  Power tab on `BatteryInstalled == true` (and/or an IOPS internal battery).
- `sysctl(CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0)` (`if_msghdr2` /
  `if_data64`): allowed (**171–323 µs**), providing true **64-bit** byte
  counters without the 4 GiB wraparound of `getifaddrs`'s 32-bit `if_data`.
- **Host-only History recorder cost:** **38.9 µs** per paced pass (2.3 µs
  hot) for CPU ticks, VM stats, swap, pressure, and thermal state —
  ~0.0004% of one core at a 10-second interval. SQLite 3.55.0 with scaled
  integers uses 57.1 bytes/row (~2.5 MB for 30 days of 1-minute rows),
  11 µs/insert with `wal_autocheckpoint=250`, and 1.36 ms for a 24h query.
