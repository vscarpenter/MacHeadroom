# Feedback release measurement kit

This folder holds the Phase 0 spike for the feedback release. It
collects the measurements that `docs/feedback-release-plan.md` marks
"Not measured". It belongs to no app target and adds nothing to either
edition.

## Status

I wrote this kit on December 10 and 11, 2026, in a Linux cloud session
with no Mac attached. I haven't built or run `probe.m` or `run.sh` on a
Mac. `probe.m` passes a syntax check on Linux against hand-written
stand-ins for Apple's headers. That catches typos and proves nothing
about the real SDK, so expect a fix or two on the first build.

Two parts did run on Linux. `analyze.py` passes `selftest.py`, which
checks the grouping replay and the gap arithmetic on an invented
capture. It hasn't read a real capture yet. `storage-bench.py` produced
the SQLite numbers in the plan. I also ran `run.sh` once against
stand-ins for the macOS tools. That exercises the script's own logic,
including the stop on a failed signature, and says nothing about the
real tools.

## Run it

Open the apps you want in the gap table first. The plan asks for five,
including a browser and an Electron app.

```bash
cd Evidence/feedback-release-spike
./run.sh                 # everything but the baseline
./run.sh baseline        # the app's own CPU and memory, two 60-second windows
WITH_SUDO=1 ./run.sh     # optional: also reads root-owned processes
./run.sh sensors         # only the sensor dump
./run.sh cost            # only the cost timings
./run.sh storage         # only the SQLite benchmark, no build needed
python3 -B selftest.py   # optional: re-check the analyzer's arithmetic
```

I can't tell you how long `./run.sh` takes, because it has never run. My
guess is two to three minutes. The cost step alone waits about nine
seconds in each bundle.

`run.sh` signs three throwaway bundles the way the November 13, 2026
spike did: an unsandboxed control, a sandboxed Developer ID bundle, and
a sandboxed Apple Development bundle. The sandboxed bundles carry only
`com.apple.security.app-sandbox`. Each sandboxed run prints its
container path and tries to list the real home folder, so the transcript
proves the sandbox was on. The analyzer reads that line from each dump
and warns at the top of its report if a dump came from the wrong kind of
bundle.

If signing fails, `run.sh` says so. It stops for the first two bundles
and skips the third. A bundle that kept the linker's signature would run
unsandboxed under a sandbox name, so a failed one is deleted. `run.sh`
signs without Apple's timestamp server, so the kit makes no network
request.

To pick the apps yourself, name them:

```bash
APPS="Safari,Slack,Xcode,Mail,Music" ./run.sh
```

The report warns about any name that isn't running. It also reads your
user ID from `out/environment.txt`, so it comes out the same when I run
the analyzer on the folder you send back.

## Three checks the kit can't do

These need your eyes, and the plan asks for them.

1. While the kit runs, read Activity Monitor's Memory column for three
   processes. Compare them with `out/top-after.txt`.
2. With each build of the app running, read two app rows off its Memory
   tab. Compare them with the "Ours" column in `out/gap-table.md`.
3. If the first run lands on a quiet Mac, run it again during a heavy
   build. `out/memory-state.txt` records the pressure level each time.
   The same heavy run settles the thermal pressure level. `./run.sh
   sensors` has to print the same non-zero level from every bundle,
   because a hidden name also reads zero.

## What comes back

| File in `out/` | Plan question it answers |
| --- | --- |
| `gap-table.md` | 1, 3, and 5: the five-app table per edition, the split by cause, both tolerances, and what each grouping signal would recover |
| `matrix-*.txt` | 4: which calls return another process's footprint, unsandboxed and sandboxed |
| `top-*.txt`, `ps-rss.txt`, `footprint-*.json` | 2: the oracle, and how well `top` agrees with the byte-exact values |
| `exec-*.txt` | 2: whether each bundle can launch `top` and `ps` at all |
| `memory-state.txt` | 1 and 3: memory pressure, swap, and `vm_stat` at the snapshot |
| `sdk-symbols.txt` | 4 and 9: which call names the installed SDK's headers declare |
| `sensors-*.txt` | 6, 7, and 8: every HID sensor by name, every SMC temperature key, the thermal state, the thermal pressure level, the CPU speed limit, and whether the SDK's own sensor listing works |
| `ioreg-temperature.txt` | 6 and 9: registry properties that mention temperature |
| `cost-*.txt` | 11 and 15: what a host-only sample, a full process sweep, and a sensor read cost |
| `storage-bench.txt`, `sqlite-compile-options.txt` | 12, 15, and 16: file size, log size, and query time, plus how Apple built its SQLite |
| `baseline-*.txt` | Rule 9 and question 11: the app's own CPU, memory, and wakeups, popover closed and open, and how much of each window App Nap had it suppressed |
| `sandbox-denials.txt` | 4 and 6: the kernel's own record of what the sandbox refused |
| `environment.txt`, `signing-*.txt` | The macOS build, the Mac model, and how each bundle was signed |

Question 10 needs `./run.sh sensors` on an Intel Mac. The kit can't
answer it from an Apple silicon Mac.

Send back the whole `out/` folder. The transcripts carry process names,
bundle paths, and your user ID, so read them before sharing them
anywhere else. The kit's `.gitignore` keeps `out/` and `build/` out of
commits.

## What the probe calls

Most calls are public. Four groups of calls are missing from the public
SDK headers I could read, and the probe makes them only to learn what
the sandbox allows:

- Four of the six `IOHIDEventSystemClient` and `IOHIDServiceClient`
  calls for temperature. The November 13 spike used the same six.
- `proc_pidinfo` flavor 20 and `coalition_info_resource_usage`, for
  resource and jetsam coalitions.
- `responsibility_get_pid_responsible_for_pid`.
- `ledger()`.

The probe also opens the `AppleSMC` user client. And it reads one
undocumented bit from a public field: the kernel's App Nap flag in
`pbi_flags`. None of this is in the app. Whether any of it goes in is a
decision in the plan.

## Cleaning up

```bash
./run.sh clean           # removes build/, out/, and __pycache__/
```

The two sandboxed bundles each leave a small container behind:
`~/Library/Containers/dev.vinny.spike.fbprobe.sandbox-devid` and
`.sandbox-appledev`. I expect that from how macOS treats any sandboxed
app, and I haven't seen it happen. Delete them in Finder if you want
them gone. `run.sh` leaves them alone, because macOS guards other apps'
containers and may prompt.

The brief says to delete spikes when Phase 0 finishes. The earlier
spikes stayed in `Evidence/` as the record behind `SANDBOX_NOTES.md`, so
I left this one in place until the measurements exist. Keeping or
deleting it is your call at the checkpoint.