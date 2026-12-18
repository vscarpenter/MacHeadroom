#!/bin/sh
# Xcode build phase: embed and sign Sparkle, but only for the Direct flavor
# (Direct.xcconfig sets DIRECT_EDITION_BUILD=YES). Every other configuration
# must produce a bundle with no trace of Sparkle; a test pins that.
#
# Xcode signs only frameworks it embeds itself, so this script signs what it
# copies: Sparkle's nested XPC services and helpers first, then the
# framework. --timestamp keeps Developer ID archives notarizable.
set -eu

if [ "${DIRECT_EDITION_BUILD:-NO}" != "YES" ]; then
  exit 0
fi

src="${SRCROOT}/Vendor/Sparkle/Sparkle.framework"
if [ ! -d "$src" ]; then
  echo "error: Sparkle is not vendored. Run Scripts/fetch-sparkle.sh first." >&2
  exit 1
fi

dest="${BUILT_PRODUCTS_DIR}/${FRAMEWORKS_FOLDER_PATH}"
mkdir -p "$dest"
rm -rf "$dest/Sparkle.framework"
ditto "$src" "$dest/Sparkle.framework"
# Sparkle's Info.plist keys come from SystemHeadroom/InfoDirect.plist via
# Direct.xcconfig's INFOPLIST_FILE override — never from this script: a
# script cannot safely mutate a file the build system regenerates on its
# own schedule.

identity="${EXPANDED_CODE_SIGN_IDENTITY:-}"
codesign_bin="${CODESIGN_BIN:-/usr/bin/codesign}"
security_bin="${SECURITY_BIN:-/usr/bin/security}"
# Only request an online Apple timestamp for Developer ID builds so Apple
# Development builds continue to work offline.
use_timestamp="no"
case "${EXPANDED_CODE_SIGN_IDENTITY_NAME:-$identity}" in
  "Developer ID Application:"*) use_timestamp="yes" ;;
  *)
    if [ -n "$identity" ] && [ "$identity" != "-" ] && [ -z "${EXPANDED_CODE_SIGN_IDENTITY_NAME:-}" ]; then
      if "$security_bin" find-identity -v -p codesigning 2>/dev/null | grep -F "$identity" | grep -q "Developer ID Application:"; then
        use_timestamp="yes"
      fi
    fi
    ;;
esac

# /usr/bin/codesign by default, not a PATH lookup: Xcode's script environment
# can otherwise pick up a different signer. A timestamp request to Apple
# sometimes fails on the second nested bundle ("A timestamp was expected
# but was not found") and succeeds on an immediate retry.
sign_target() {
  target="$1"
  attempt=1
  while [ "$attempt" -le 3 ]; do
    if [ "$use_timestamp" = "yes" ]; then
      if "$codesign_bin" --force --options runtime --timestamp --sign "$identity" "$target"; then
        return 0
      fi
    else
      if "$codesign_bin" --force --options runtime --sign "$identity" "$target"; then
        return 0
      fi
    fi
    echo "warning: codesign failed for $target (attempt $attempt)" >&2
    attempt=$((attempt + 1))
    sleep "${CODESIGN_RETRY_DELAY:-1}"
  done
  echo "error: codesign failed for $target" >&2
  return 1
}

if [ -n "$identity" ] && [ "$identity" != "-" ]; then
  framework="$dest/Sparkle.framework"
  version_dir="$framework/Versions/Current"
  if [ ! -d "$version_dir" ]; then
    echo "error: Sparkle.framework is missing Versions/Current" >&2
    exit 1
  fi
  tmp_list="$(mktemp)"
  trap 'rm -f "$tmp_list"' EXIT
  # Discover nested bundles (.xpc, .app) deepest-first so renamed or newly
  # added Sparkle helpers are never silently skipped.
  find -H "$version_dir" -depth \( -name '*.xpc' -o -name '*.app' \) > "$tmp_list"
  if [ ! -s "$tmp_list" ]; then
    echo "error: no nested bundles found in $version_dir" >&2
    exit 1
  fi
  while IFS= read -r nested; do
    if [ -d "$nested/Contents/MacOS" ]; then
      for executable in "$nested/Contents/MacOS"/*; do
        if [ -f "$executable" ] && [ ! -L "$executable" ]; then
          sign_target "$executable"
        fi
      done
    fi
    sign_target "$nested"
  done < "$tmp_list"
  # Sign standalone helper executables (e.g. Autoupdate), skipping the
  # framework's primary Sparkle binary (signed with the framework below).
  for helper in "$version_dir"/*; do
    base="$(basename "$helper")"
    if [ "$base" != "Sparkle" ] && [ -f "$helper" ] && [ ! -L "$helper" ] && [ -x "$helper" ]; then
      sign_target "$helper"
    fi
  done
  sign_target "$framework"
fi
