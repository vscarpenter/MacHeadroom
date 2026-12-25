#!/bin/bash
# Phase 0 measurement kit for the feedback release.
#
# Builds probe.m, wraps it in three app bundles (the November 13, 2026
# recipe), runs every probe unsandboxed and sandboxed, and captures the
# oracle next to it. Results land in out/. Nothing here touches the app
# targets, the app's signing, or the network.
#
#   ./run.sh             build, then run everything but the baseline
#   ./run.sh baseline    the app's own CPU and memory, popover closed then open
#   ./run.sh sensors     only the sensor dump, from every bundle
#   ./run.sh cost        only the cost timings, from every bundle
#   ./run.sh storage     the SQLite size and query benchmark (no build needed)
#   ./run.sh clean       delete build/, out/, and __pycache__/
#
# Optional environment:
#   DEVID_IDENTITY       "Developer ID Application: ..." (found automatically)
#   APPLEDEV_IDENTITY    "Apple Development: ..." (found automatically)
#   WITH_SUDO=1          also capture root-owned processes for the oracle
#   APPS="Safari,Slack"  the apps in the gap table, instead of the automatic five
#
# NOT YET RUN: written December 10, 2026 in a Linux session with no Mac
# attached. The footprint flags come from a secondhand man page extract. If
# a call fails, check `man footprint` and fix the line. The script keeps
# going either way.
set -uo pipefail

cd "$(dirname "$0")" || exit 1
HERE=$(pwd)
# clean deletes folders under HERE, so be sure HERE is the kit.
[ -f "$HERE/probe.m" ] || { echo "run.sh must sit next to probe.m."; exit 1; }
BUILD="$HERE/build"
OUT="$HERE/out"
ENTITLEMENTS="$HERE/../gpu-drives-spike/sandbox.entitlements"

say() { printf '\n== %s\n' "$*"; }

find_identity() {
  security find-identity -v -p codesigning 2>/dev/null \
    | awk -F'"' -v kind="$1" 'index($2, kind) == 1 { print $2; exit }'
}

make_bundle() {
  local name=$1 identity=$2 sandboxed=$3
  local app="$BUILD/$name.app"
  rm -rf "$app"
  mkdir -p "$app/Contents/MacOS"
  cp "$BUILD/fbprobe" "$app/Contents/MacOS/fbprobe"
  cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>dev.vinny.spike.fbprobe.$name</string>
  <key>CFBundleExecutable</key><string>fbprobe</string>
  <key>CFBundleName</key><string>fbprobe-$name</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSUIElement</key><true/>
</dict></plist>
PLIST
  # --timestamp=none keeps codesign off Apple's timestamp server. These
  # bundles are never notarized, so they need no secure timestamp.
  local failed=0
  if [ "$sandboxed" = yes ]; then
    codesign --force --options runtime --timestamp=none --sign "$identity" \
      --entitlements "$ENTITLEMENTS" "$app" || failed=1
  else
    codesign --force --options runtime --timestamp=none --sign "$identity" "$app" || failed=1
  fi
  codesign -d --entitlements - "$app" > "$OUT/signing-$name.txt" 2>&1
  echo "identity asked for: $identity" >> "$OUT/signing-$name.txt"
  # A bundle whose signing failed keeps the linker's signature and runs
  # unsandboxed. Never let that one pose as a sandboxed run.
  if [ "$sandboxed" = yes ] && ! grep -q 'com.apple.security.app-sandbox' "$OUT/signing-$name.txt"; then
    failed=1
  fi
  if [ "$failed" = 1 ]; then
    echo "SIGNING FAILED" >> "$OUT/signing-$name.txt"
    echo "Signing $name failed. See out/signing-$name.txt."
    rm -rf "$app"
    return 1
  fi
}

probe() {  # probe <bundle> <subcommand...>
  local name=$1
  shift
  "$BUILD/$name.app/Contents/MacOS/fbprobe" "$@"
}

build() {
  say "Build"
  mkdir -p "$BUILD" "$OUT"
  clang -fobjc-arc -Wall -Wextra -O1 \
    -framework Foundation -framework AppKit -framework IOKit \
    -o "$BUILD/fbprobe" "$HERE/probe.m" || { echo "Build failed. Fix probe.m and re-run."; exit 1; }

  DEVID=${DEVID_IDENTITY:-$(find_identity "Developer ID Application")}
  APPLEDEV=${APPLEDEV_IDENTITY:-$(find_identity "Apple Development")}
  if [ -z "$DEVID" ]; then
    echo "No Developer ID identity found. Falling back to ad hoc signing for those two bundles."
    DEVID="-"
  fi
  # A bundle from an earlier build must not outlive a failed signing.
  rm -rf "$BUILD"/*.app
  make_bundle control "$DEVID" no || exit 1
  make_bundle sandbox-devid "$DEVID" yes || exit 1
  if [ -n "$APPLEDEV" ]; then
    make_bundle sandbox-appledev "$APPLEDEV" yes || echo "Skipping the third bundle."
  else
    echo "No Apple Development identity found. Skipping the third bundle."
  fi
}

# Rebuild when there is no binary, or when probe.m is newer than it.
needs_build() {
  [ ! -x "$BUILD/control.app/Contents/MacOS/fbprobe" ] || [ "$HERE/probe.m" -nt "$BUILD/fbprobe" ]
}

bundles() {
  echo control
  echo sandbox-devid
  [ -d "$BUILD/sandbox-appledev.app" ] && echo sandbox-appledev
}

record_environment() {
  {
    date "+captured %Y-%m-%d %H:%M:%S %Z"
    sw_vers
    sysctl -n hw.model machdep.cpu.brand_string hw.memsize hw.ncpu
    echo "performance cores: $(sysctl -n hw.perflevel0.physicalcpu 2>&1)"
    echo "efficiency cores: $(sysctl -n hw.perflevel1.physicalcpu 2>&1)"
    uname -m
    echo "uid $(id -u)"
    clang --version | head -1
  } > "$OUT/environment.txt" 2>&1
}

# The plan says which calls the public SDK declares. I read that from
# open source headers and an old SDK mirror. This checks the SDK that is
# installed here. "missing" means no header declares the name.
check_sdk_symbols() {
  say "SDK headers: which names are declared"
  local sdk name hits pattern
  sdk=$(xcrun --show-sdk-path 2>/dev/null)
  {
    echo "sdk: ${sdk:-NOT FOUND}"
    xcrun --show-sdk-version 2>/dev/null | sed 's/^/sdk version: /'
    [ -n "$sdk" ] && for name in proc_pid_rusage proc_pidinfo proc_pidpath proc_name \
        task_name_for_pid task_read_for_pid task_inspect_for_pid task_for_pid task_info \
        PROC_PIDCOALITIONINFO coalition_info_resource_usage ledger \
        responsibility_get_pid_responsible_for_pid \
        IOHIDEventSystemClientCreate IOHIDEventSystemClientSetMatching \
        IOHIDEventSystemClientCreateSimpleClient IOHIDServiceClientConformsTo \
        IOPMCopyCPUPowerStatus \
        IOHIDEventSystemClientCopyServices IOHIDServiceClientCopyProperty \
        IOHIDServiceClientCopyEvent IOHIDEventGetFloatValue \
        kOSThermalNotificationPressureLevelName; do
      pattern="(^|[^_[:alnum:]])${name}([^_[:alnum:]]|\$)"
      # "ledger" is also an ordinary word in comments, so ask for a call.
      [ "$name" = ledger ] && pattern="(^|[^_[:alnum:]])ledger[[:space:]]*\\("
      hits=$(grep -rlE "$pattern" "$sdk/usr/include" \
        "$sdk/System/Library/Frameworks/IOKit.framework/Headers" 2>/dev/null \
        | sed "s|^$sdk/||" | head -3 | tr '\n' ' ')
      printf '%s\t%s\n' "$name" "${hits:-missing}"
    done
  } > "$OUT/sdk-symbols.txt" 2>&1
  if [ -z "$sdk" ]; then
    echo "  no SDK found, so nothing was checked"
  else
    grep -c 'missing$' "$OUT/sdk-symbols.txt" | sed 's/^/  names no header declares: /'
  fi
}

# Resident size and footprint diverge with memory pressure, so the gap
# table is only readable next to the pressure it was taken under.
record_memory_state() {
  {
    date "+captured %Y-%m-%d %H:%M:%S %Z"
    echo "pressure level (1 normal, 2 warning, 4 critical): $(sysctl -n kern.memorystatus_vm_pressure_level)"
    sysctl vm.swapusage
    vm_stat
  } > "$OUT/memory-state.txt" 2>&1
}

run_one() {  # run_one <subcommand>: one probe subcommand from every bundle
  local name
  for name in $(bundles); do
    say "$1: $name"
    probe "$name" "$1" 2>&1 | tee "$OUT/$1-$name.txt"
  done
}

storage() {
  mkdir -p "$OUT"
  say "History storage benchmark"
  python3 -B "$HERE/storage-bench.py" 2>&1 | tee "$OUT/storage-bench.txt"
  # Apple's SQLite build differs from stock. Record what it was built with.
  sqlite3 :memory: "SELECT sqlite_version(); PRAGMA compile_options;" \
    > "$OUT/sqlite-compile-options.txt" 2>&1
}

run_matrix_sensors_cost() {
  local name
  for name in $(bundles); do
    say "matrix, sensors, cost: $name"
    probe "$name" matrix > "$OUT/matrix-$name.txt" 2>&1
    probe "$name" sensors > "$OUT/sensors-$name.txt" 2>&1
    probe "$name" cost > "$OUT/cost-$name.txt" 2>&1
    probe "$name" exec > "$OUT/exec-$name.txt" 2>&1
    awk -F'\t' '$1 == "hid.sensor" { n++ } END { print "  HID sensors listed: " n + 0 }' \
      "$OUT/sensors-$name.txt"
    grep '^smc.open' "$OUT/sensors-$name.txt" | sed 's/^/  /'
    grep '^hid.simple' "$OUT/sensors-$name.txt" | sed 's/^/  /'
    grep '^exec' "$OUT/exec-$name.txt" | sed 's/^/  /'
  done
}

# A registry property is the one kind of read the sandbox has allowed so
# far. If any node publishes a temperature as a property, the App Store
# edition could read it with no undeclared call. This lists candidates.
capture_registry_temperatures() {
  say "Registry properties that mention temperature"
  ioreg -l -w0 2>/dev/null | grep -i 'temperature' > "$OUT/ioreg-temperature.txt"
  wc -l < "$OUT/ioreg-temperature.txt" | sed 's/^ */  matching lines: /'
}

# top's mem column is the oracle (see docs/feedback-release-plan.md,
# question 2). Two top captures bracket the probe so the analyzer can
# report how far memory drifted while the snapshot was taken.
capture_snapshot() {
  say "Process snapshot for the gap table"
  # Files from an earlier run must not feed this one.
  rm -f "$OUT/table-root.tsv" "$OUT"/footprint-*.json "$OUT"/footprint-*.txt "$OUT/electron-apps.txt"
  record_memory_state
  top -l 1 -stats pid,mem,command > "$OUT/top-before.txt" 2>&1
  probe control apps > "$OUT/apps-control.tsv" 2>&1
  probe control table > "$OUT/table-control.tsv" 2>&1
  probe sandbox-devid apps > "$OUT/apps-sandbox.tsv" 2>&1
  probe sandbox-devid table > "$OUT/table-sandbox.tsv" 2>&1
  top -l 1 -stats pid,mem,command > "$OUT/top-after.txt" 2>&1
  # ps reads resident size from the same ledger as pti_resident_size.
  ps -axo pid=,rss=,comm= > "$OUT/ps-rss.txt" 2>&1

  if [ "${WITH_SUDO:-0}" = 1 ]; then
    echo "sudo: reading root-owned processes for the oracle"
    sudo "$BUILD/control.app/Contents/MacOS/fbprobe" table > "$OUT/table-root.tsv" 2>&1
  fi

  # The analyzer picks one Electron app by looking inside each bundle. Do
  # the looking here, so the pick is the same wherever the analyzer runs.
  awk -F'\t' '$1 == "app" && $6 != "" { print $6 }' "$OUT/apps-control.tsv" | sort -u \
    | while IFS= read -r bundle; do
        [ -d "$bundle/Contents/Frameworks/Electron Framework.framework" ] && printf '%s\n' "$bundle"
      done > "$OUT/electron-apps.txt"
}

# The gap table, for the automatic five apps or for the ones in APPS.
analyze() {
  if [ -n "${APPS:-}" ]; then
    python3 -B "$HERE/analyze.py" "$OUT" --apps "$APPS" "$@"
  else
    python3 -B "$HERE/analyze.py" "$OUT" "$@"
  fi
}

capture_footprint_tool() {
  say "footprint(1) per app, for the shared-memory check"
  analyze --list-pids > "$OUT/app-pids.txt" 2> "$OUT/analyze-list-errors.txt"
  local label pids pid
  while IFS=$'\t' read -r label pids; do
    [ -z "$pids" ] && continue
    # Flags per the man page extract in the plan: bytes, JSON copy, one -p per pid.
    local flags=""
    for pid in $pids; do flags="$flags -p $pid"; done
    # shellcheck disable=SC2086
    footprint -f bytes -j "$OUT/footprint-$label.json" $flags > "$OUT/footprint-$label.txt" 2>&1 \
      || echo "footprint failed for $label; see out/footprint-$label.txt"
  done < "$OUT/app-pids.txt"
}

capture_denials() {
  say "Sandbox denials from the unified log"
  # The probe's exec test launches top and ps, and a denial for a tool
  # that did start is logged under the tool's name, so match those too.
  /usr/bin/log show --last 15m --style compact \
    --predicate 'eventMessage CONTAINS "deny(" AND (eventMessage CONTAINS "fbprobe" OR eventMessage CONTAINS " top(" OR eventMessage CONTAINS " ps(")' \
    > "$OUT/sandbox-denials.txt" 2>&1
  # log show echoes the predicate on its first line, so count real lines.
  grep -v '^Filtering' "$OUT/sandbox-denials.txt" | grep -c 'deny(' | sed 's/^/  denial lines: /'
}

# One 60-second window: the probe's own reading, with top over the same
# seconds as a cross-check. top needs two samples, because its first one
# has no CPU or power figure.
watch_window() {  # watch_window <pid> <file>
  local pid=$1 file=$2 top_job
  top -l 2 -s 60 -pid "$pid" -stats pid,mem,cpu,idlew,power > "$file.top" 2>&1 &
  top_job=$!
  probe control watch "$pid" 60 >> "$file" 2>&1
  wait "$top_job"
  echo "-- top over the same window (read its second sample)" >> "$file"
  cat "$file.top" >> "$file"
  rm -f "$file.top"
}

baseline() {
  mkdir -p "$OUT"
  needs_build && build
  local pid
  pid=$(pgrep -f 'System Headroom.*\.app/Contents/MacOS/' | head -1)
  if [ -z "$pid" ]; then
    echo "System Headroom is not running. Launch the build you want measured, then re-run."
    exit 1
  fi
  local stamp
  stamp=$(date +%Y%m%d-%H%M%S)
  local file="$OUT/baseline-$stamp.txt"
  {
    echo "app: $(ps -o comm= -p "$pid")"
    echo "pid: $pid"
  } > "$file"
  printf 'Sampling interval, and are menu bar text or CPU alerts on? '
  read -r note
  echo "settings: $note" >> "$file"

  printf 'Close the popover, then press Return. '
  read -r _
  echo "-- popover closed, 60 seconds" >> "$file"
  watch_window "$pid" "$file"

  printf 'Open the popover on the CPU tab and leave it open, then press Return. '
  read -r _
  echo "-- popover open, 60 seconds" >> "$file"
  watch_window "$pid" "$file"
  say "Baseline written to $file"
  cat "$file"
}

case "${1:-all}" in
  clean)
    rm -rf "$BUILD" "$OUT" "$HERE/__pycache__"
    ;;
  baseline)
    baseline
    ;;
  sensors|cost)
    mkdir -p "$OUT"
    needs_build && build
    run_one "$1"
    ;;
  storage)
    storage
    ;;
  all)
    build
    record_environment
    check_sdk_symbols
    run_matrix_sensors_cost
    capture_registry_temperatures
    capture_snapshot
    capture_footprint_tool
    capture_denials
    say "Gap table"
    analyze | tee "$OUT/gap-table.md"
    storage
    say "Done. Send back the out/ folder, or paste out/gap-table.md and the matrix, sensors, and cost files."
    ;;
  *)
    echo "usage: [APPS=\"Safari,Slack\"] ./run.sh [all|baseline|sensors|cost|storage|clean]"
    exit 64
    ;;
esac
