# Phase 0 Power & Network Spike Results (December 30, 2026)

Measured on macOS 27.3.1 (26C91), Mac16,11 (Apple M4 Pro, desktop Mac mini).
Three bundles built from `probe.m`: unsandboxed control (Developer ID),
sandboxed Developer ID (`com.apple.security.app-sandbox` only), and
sandboxed Apple Development (`com.apple.security.app-sandbox` only).
Both sandboxed bundles confirmed `real_home_list = denied` (error 257).

## Results (identical across all three bundles)

| Signal | API | Sandboxed | Avg Cost | Notes |
| --- | --- | --- | ---: | --- |
| Thermal state & Low Power Mode | `ProcessInfo.thermalState`, `isLowPowerModeEnabled` | Allowed | < 1 µs | Public Foundation API. |
| Power sources | `IOPSCopyPowerSourcesInfo()` | Allowed | 11–14 µs | Returns `count=0` on desktop Mac. |
| Battery telemetry | `IOServiceMatching("AppleSmartBattery")` + `IORegistryEntryCreateCFProperties` | Allowed | 32–35 µs | 29 keys readable. **Gotcha:** service exists on desktop Macs with `BatteryInstalled = 0`, `ExternalConnected = 1`. Must gate laptop Power UI on `BatteryInstalled == true` (or IOPS internal battery). |
| Network counters (32-bit) | `getifaddrs()` (`AF_LINK` `struct if_data`) | Allowed | 37–98 µs | 32 interfaces readable; `ifi_ibytes`/`ifi_obytes` are 32-bit (`UInt32`) and wrap at 4 GiB. |
| Network counters (64-bit) | `sysctl(CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0)` (`if_msghdr2` / `if_data64`) | Allowed | 171–323 µs | True 64-bit `ifi_ibytes`/`ifi_obytes`, zero extra entitlements. Physical interfaces are `en*` (`IFF_UP | IFF_RUNNING`); filter out `lo*`, `awdl*`, `llw*`, `utun*`, `vmenet*`, `bridge*` to avoid virtual/tunnel double-counting. |
