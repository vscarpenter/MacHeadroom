#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
HERE=$(pwd)
BUILD="$HERE/build"
OUT="$HERE/out"
ENTITLEMENTS="$HERE/../gpu-drives-spike/sandbox.entitlements"

mkdir -p "$BUILD" "$OUT"
clang -fobjc-arc -Wall -Wextra -O2 \
  -framework Foundation -framework IOKit \
  -o "$BUILD/v2probe" "$HERE/probe.m"

find_identity() {
  security find-identity -v -p codesigning 2>/dev/null \
    | awk -v kind="$1" 'index($0, "\"" kind) > 0 { print $2; exit }'
}

DEVID=$(find_identity "Developer ID Application")
APPLEDEV=$(find_identity "Apple Development")

make_and_run() {
  local name=$1 identity=$2 sandboxed=$3
  local app="$BUILD/$name.app"
  rm -rf "$app"
  mkdir -p "$app/Contents/MacOS"
  cp "$BUILD/v2probe" "$app/Contents/MacOS/v2probe"
  cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>dev.vinny.spike.v2probe.$name</string>
  <key>CFBundleExecutable</key><string>v2probe</string>
  <key>CFBundleName</key><string>v2probe-$name</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSUIElement</key><true/>
</dict></plist>
PLIST
  if [ "$sandboxed" = yes ]; then
    codesign --force --options runtime --timestamp=none --sign "$identity" \
      --entitlements "$ENTITLEMENTS" "$app"
  else
    codesign --force --options runtime --timestamp=none --sign "$identity" "$app"
  fi
  codesign -d --entitlements - "$app" > "$OUT/signing-$name.txt" 2>&1
  if [ "$sandboxed" = yes ] && ! grep -q 'com.apple.security.app-sandbox' "$OUT/signing-$name.txt"; then
    echo "FAIL: $name missing app-sandbox entitlement" >&2
    exit 1
  fi
  echo "=== $name ==="
  "$app/Contents/MacOS/v2probe" | tee "$OUT/out-$name.txt"
}

make_and_run control "$DEVID" no
make_and_run sandbox-devid "$DEVID" yes
if [ -n "$APPLEDEV" ]; then
  make_and_run sandbox-appledev "$APPLEDEV" yes
fi
