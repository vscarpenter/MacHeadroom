# CPU and GPU temperature

Status: approved by Vinny on December 20, 2026.

## Intent

System Headroom answers what is using the Mac and how much room is
left. Temperature is the same question asked of the chip: a Mac near
its thermal limit has no headroom, whatever the CPU percent says.

## Summary

The Direct edition shows the hottest CPU sensor on the CPU tab and the
hottest GPU sensor on the GPU tab. Both come from the SMC. A probe
measured every rule in this design on an M4 Pro first
(`Evidence/temperature-spike/spike-results.md`).

The Mac App Store edition shows no temperature. Reading the SMC opens a
user client, and the App Sandbox denies it: `IOServiceOpen` returned
`kIOReturnNotPermitted` in the sandboxed test host. This is the same
split as SSD health.

This replaces one non-goal of the November 13 GPU and Drives design,
which dropped GPU temperature because no HID sensor is labeled GPU. The
SMC has 22 GPU keys on the same chip.

## Goals

- CPU temperature on the CPU tab, in both appearances.
- GPU temperature on the GPU tab, in both appearances.
- The reader's own temperature unit, as Drive Temperature already uses.
- No temperature anywhere in the sandboxed build, and Help says why.

## Non-goals

- Per-core readings, fan speeds, or a temperature history.
- Temperature in the menu bar, and temperature alerts.
- The private HID sensors. None is named CPU or GPU, and a sweep of
  them costs 93 ms.
- A per-chip key table. Keys are found by family at first read.
- Intel Macs. Their keys use another type and other names.

## Anti-goals

- A guessed number. A Mac whose keys this build does not recognize
  shows no temperature, not an estimate.
- A sleeping core's placeholder shown as a temperature.

## What is read

Three key families, all four-byte floats in degrees Celsius:

| Family | Meaning | Keys on the M4 Pro |
| --- | --- | --- |
| `Tp` | performance cores | 102 |
| `Te` | efficiency cores | 10 |
| `Tg` | GPU | 22 |

`SMCTemperatureSampler` opens the SMC on its first sample and keeps the
connection. It lists the SMC's keys once (1,728 keys, 5 to 7 ms) and
keeps the float keys in the three families.

## How values become a reading

`TemperatureSelector` is pure, and fixtures from the transcripts test
it.

1. A value counts only when it is finite, from 10 through 150, and not
   exactly 40.0. Sleeping performance cores read below 10 or exactly
   40.0.
2. GPU temperature is the hottest `Tg` value that counts.
3. CPU temperature is the hottest `Tp` or `Te` value that counts.
4. CPU temperature also needs at least one `Tp` key to exist, asleep or
   not. Without that rule, a chip that names its performance cores some
   other way would show its efficiency cores as the CPU.

Taking the hottest key settles the variant question. Each sensor
appears under two or three keys a fixed offset apart, and Vinny chose
the higher variant. The SMC's own hottest-point key, `TCMz`, matched it
in all 9 readings checked.

The two readings are not independent. The CPU and GPU share one die, so
a pure GPU load raised the efficiency cores by 27 °C. Help says so.

## Cost and pacing

One read covers 134 keys at about 185 microseconds each, so about
25 ms. The rest of the hardware sweep is about 2 ms. `SamplerService`
therefore reads temperature at most once every 4 seconds, and again on
the first full tick after a pause. Only a full tick reads it, so the
menu bar percent and CPU alerts never touch the SMC.

The chip heated by about 1 °C a second under full load, so a 4-second
reading is at most a few degrees behind.

## Where it shows

- CPU tab, Porcelain: the header detail line gains a third part,
  "34.2% in use · 12.8 GB of 36 GB · 44°C".
- CPU tab, Classic: the header's CPU label becomes "34.2% CPU · 44°C".
- GPU tab, both appearances: a GPU Temperature row after GPU Memory,
  with the subtitle "Hottest GPU sensor" and no bar.

A missing reading removes its part or its row. Nothing shows a dash.
The header has a fixed height and the list region has a fixed height,
so neither change can resize the popover.

## Wiring

New files:

- `Sampling/SMCBridge.h`: the SMC struct and its calls, in C.
- `Sampling/TemperatureSampler.swift`: `TemperatureCapability`,
  `TemperatureReading`, `TemperatureSelector`, `SMCTemperatureSampler`.
- `SystemHeadroomTests/TemperatureTests.swift`.

Changed:

- `MonitorTick` carries `temperature`.
- `SamplerService` takes a `temperatureReader` and paces it.
  `liveTemperatureReader()` returns nil in a sandboxed build.
- `MonitorStore` publishes `temperature` and `canReadTemperature`.
- `StatRow.swift` gains `TemperaturePresentation`, `CPUPresentation`,
  and the GPU Temperature row.
- Both popover appearances, `HelpView`, and `PreviewFixtures`.

## Testing

- Selection fixtures: idle, CPU load, GPU load, sleeping cores only, no
  performance family, no GPU family, implausible values, other families.
- Presentation fixtures: the label by locale, the GPU row present and
  absent, both CPU header strings.
- Tick tests with a counting reader: pacing, resume, narrow scopes, no
  reader.
- Store tests: the reading is published, and the capability is exposed.
- Live, unsandboxed host only: the real SMC returns a CPU and a GPU
  reading between 10 and 130 °C, and the test prints the read time.
- Live, sandboxed host only: opening the SMC fails. The spike's
  sandboxed probe crashed before `main()`, so this test is the
  measurement the gate rests on. First run: `0xe00002e2`.
- Live, unsandboxed host, first run on the M4 Pro: CPU 78.3 °C and GPU
  50.2 °C just after a build, 28 ms for the first read and 22 ms for
  the second.

## Help

A Temperature entry under "Read the signal". The Direct text explains
the hottest-sensor rule and the shared chip. The App Store text says
the reading is Direct only.

## Manual checks

1. Direct build, CPU tab: the header shows a temperature, and it climbs
   within seconds of a CPU-heavy task.
2. Direct build, GPU tab: the GPU Temperature row appears and climbs
   under a GPU-heavy task.
3. Porcelain CPU header: the longer detail line still fits on one line.
4. App Store build: no temperature on either tab, and Help says why.

## Out of scope and known limits

Everything under Non-goals. One Mac was measured. Stats lists M3
performance cores and GPU sensors under a `Tf` family that this build
does not read, so an M3 Mac is expected to show no CPU temperature and
no GPU temperature until someone measures one. M1, M2, and M5 Macs have
`Tp` and `Tg` keys by the same list, but nobody has measured whether
their idle readings behave like the M4's.
