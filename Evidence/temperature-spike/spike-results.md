# CPU and GPU temperature spike: raw results

Date: December 20, 2026. macOS 27.3 (26C62), Mac16,11, Apple M4 Pro
(10 performance cores, 4 efficiency cores).
Probe: `probe.m` in this directory. `run.sh` compiles it, wraps it in a
control bundle and a sandboxed bundle, signs both ad hoc with the
hardened runtime, and runs each by direct execution.

Three control runs produced the transcripts here:

- Idle: `out-control-idle.txt`.
- CPU load, every core busy for 30 seconds: `out-control-cpu.txt`.
- GPU load, a Metal compute kernel for 45 seconds:
  `out-control-gpu.txt`. The run reported 2,505 passes, none failed,
  and 99% peak device utilization.

The sandboxed bundle produced no data. See "Not measured".

## Matrix

| Reading | Source | Control result |
| --- | --- | --- |
| Open the SMC | `IOServiceOpen` on `AppleSMCKeysEndpoint` | opens, 0.03 ms |
| List temperature keys | 1,728 keys, 273 start with `T` | 5 to 7 ms for the whole list |
| Key types | 270 `flt ` (4-byte float), 3 `ioft` | all decode |
| Performance cores | 102 `Tp` keys | valid only while a core cluster is awake |
| Efficiency cores | 10 `Te` keys | valid in every reading |
| GPU | 22 `Tg` keys | valid in every reading |
| Cost of an SMC read | 141 keys, 200 sweeps | 185 microseconds a key |
| HID temperature sensors | private `IOHIDEventSystemClient` calls | 70 sensors, none named CPU or GPU |
| Cost of a HID sweep | 70 sensors, 20 sweeps | 93 ms a sweep |

## Which keys follow which load

Mean rise per key family, start of the load to its end:

| Family | Keys | CPU load, 30 s | GPU load, 45 s |
| --- | --- | --- | --- |
| `Tp` | 102 | +23.6 °C | +12.9 °C |
| `Te` | 10 | +17.1 °C | +27.3 °C |
| `Tg` | 22 | +13.0 °C | +44.1 °C |

The `Tg` keys follow GPU load. They rose 37.2 to 45.8 °C under the Metal
load and 11.7 to 14.3 °C under the CPU load. The hottest reached 86.7 °C.

The `Tp` keys follow CPU load. All 102 rose under the CPU load, to
between 51.2 and 71.9 °C.

The families heat each other. They share one die, so the efficiency
cores gained 27 °C from a load that ran on the GPU.

## What the readings mean

A `Tp` key is not a temperature while its cores sleep. In the idle
dump, 93 of the 102 keys read -4.0, 0.0, 1.5, 2.3, or 5.2, and 9 read
exactly 40.0. In other idle readings all 102 read exactly 40.0. Under
the GPU load, 51 read 58.0 to 73.1 °C and 51 stayed at 40.0. Ten seconds
after that load ended, all 102 read 40.0 again. The even split suggests
one set of 51 per performance cluster, but the probe did not test that.

The `Te` and `Tg` keys never read junk. Across every reading in the
three runs, none was below 10 and none sat at a flat 40.0.

Each sensor appears under several keys. `Tg04` and `Tg05` differ by a
constant 6.4 °C at idle and under load, and 7 `Tg` pairs behave that
way. Four more pairs are plain duplicates (`Tg0K` and `Tg0L`). The `Te`
keys come in threes: `Te05` is `Te04` plus 5.8 °C, and `Te06` is `Te04`
plus 8.9 to 10.1 °C. The probe cannot say which variant is the
calibrated one.

`TCMz` matched the hottest `Tp`, `Te`, or `Tg` key in all 9 readings
checked: 43.6 at idle (a `Te` key), 71.9 under CPU load (a `Tp`
key), and 86.7 under GPU load (a `Tg` key). It reads as the hottest
point on the chip, taken over the higher variants. It is one key for
CPU and GPU together, so it cannot split them.

The key lists in the Stats app (exelban/stats, `values.swift`) partly
fit this Mac. Of its 12 M4 CPU keys, 9 exist here, and 7 of those are
`Tp` keys with the idle problem above. Of its 10 M4 GPU keys, 8 exist.
The 2 missing are the base M4 pair. Its list mixes both variants of one
sensor (`Tg0j` and `Tg0k`).

The HID sensors are 42 `PMU tdie`, 24 `PMU tdev`, 3 `PMU tcal`, and
1 `NAND CH0 temp`. They rose at most 18.5 °C under either load, and
one `PMU tdev2` reads -9,201 °C. The November 13 spike printed 40 of
these names; this is the full list, and it holds no CPU or GPU name.

## Not measured

The App Sandbox. The sandboxed bundle died with SIGTRAP (exit status
133) before `main()` in all four runs, built under `$TMPDIR` and built
next to the script. No crash report appeared and the unified log query
returned nothing. The cause is unknown. The November 13 bundles ran
sandboxed with Developer ID and Apple Development signatures; these
were signed ad hoc, and that difference is untested.

So this spike does not show the SMC read failing under the sandbox. The
November 13 rule predicts it: the read opens a user client.

Also not measured: any other chip, Intel Macs, a laptop, and a load
longer than 45 seconds.

## Conclusion

On this Mac, an unsandboxed process can read CPU and GPU temperature
from the SMC, with no entitlement and at about 185 microseconds a key.
GPU temperature comes from the `Tg` keys. CPU temperature comes from
the `Te` keys at all times and from the `Tp` keys once a reading passes
a plausibility check.

The HID sensors cannot supply either reading on this chip, and a sweep
of them costs 93 ms.

The key names are undocumented and differ by chip generation. A reading
built on them must degrade to an unavailable state on a chip whose keys
it does not find.
