#!/bin/bash
# Builds the temperature probe, wraps it in a control bundle and a
# sandboxed bundle, runs each by direct execution, and records one
# transcript per bundle in this directory.
#
#   ./run.sh                              idle reading
#   LABEL=cpu ./run.sh --delta 30 --burn  what rises with every core busy
#   LABEL=gpu ./run.sh --delta 45         start a GPU load when the probe says so
#
# A delta run prints "start the load now" on the terminal at the moment it
# takes its first reading. The load must start then, not before, or both
# readings are warm.
#
# IDENTITY picks the signing identity. The default is ad-hoc ("-"); pass
# "Developer ID Application: ..." or "Apple Development: ..." to match a
# shipping signature.
set -euo pipefail
cd "$(dirname "$0")"

IDENTITY="${IDENTITY:--}"
LABEL="${LABEL:-idle}"
BUILD="$(mktemp -d)"
trap 'rm -rf "$BUILD"' EXIT

clang -fobjc-arc -framework Foundation -framework IOKit probe.m -o "$BUILD/probe"

# A sandboxed executable needs a bundle identifier, so each copy gets a
# minimal bundle around it.
make_bundle() {
  local name="$1" entitlements="$2"
  local app="$BUILD/$name.app"
  mkdir -p "$app/Contents/MacOS"
  cp "$BUILD/probe" "$app/Contents/MacOS/probe"
  cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>com.vinnycarpenter.SystemHeadroom.$name</string>
  <key>CFBundleExecutable</key><string>probe</string>
  <key>CFBundleName</key><string>$name</string>
  <key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
  if [ -n "$entitlements" ]; then
    codesign --force --options runtime --sign "$IDENTITY" --entitlements "$entitlements" "$app"
  else
    codesign --force --options runtime --sign "$IDENTITY" "$app"
  fi
}

run_bundle() {
  local name="$1" transcript="$2"
  shift 2
  echo "== $name -> $transcript"
  local status=0
  "$BUILD/$name.app/Contents/MacOS/probe" "$@" > "$transcript" || status=$?
  if [ "$status" -ne 0 ]; then
    echo "probe exited with status $status" | tee -a "$transcript"
    # A crash before main() leaves its reason only in the crash report.
    sleep 3
    local report
    report="$(ls -t "$HOME"/Library/Logs/DiagnosticReports/probe-*.ips 2>/dev/null | head -1 || true)"
    if [ -n "$report" ]; then
      echo "crash report: $report" | tee -a "$transcript"
      grep -E '"(asi|exception|termination)" *:' "$report" | tee -a "$transcript" || true
    fi
  fi
  grep -E '^(# |smc\.open|smc\.keyCount|smc\.stats M|smc\.sweep|hid temperatureServices|hid sensorsWithValue|hid\.sweep|hid client)' "$transcript" || true
}

make_bundle TemperatureProbeControl ""
make_bundle TemperatureProbeSandboxed sandbox.entitlements

run_bundle TemperatureProbeControl "out-control-$LABEL.txt" "$@"
run_bundle TemperatureProbeSandboxed "out-sandbox-$LABEL.txt" "$@"
