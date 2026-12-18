#!/bin/zsh
# Vendor the pinned Sparkle release (framework + signing/appcast tools).
# Sparkle ships only in the Direct flavor; the App Store binary must stay
# free of it, so the framework is fetched on demand and git-ignored.
set -euo pipefail
cd "$(dirname "$0")/.."

version="2.11.0"
sha256_expected="34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e"
url="https://github.com/sparkle-project/Sparkle/releases/download/${version}/Sparkle-${version}.tar.xz"
dest="Vendor/Sparkle"

if [[ -f "$dest/.version" && "$(cat "$dest/.version")" == "$version" \
  && -d "$dest/Sparkle.framework" && -x "$dest/bin/generate_appcast" && -x "$dest/bin/sign_update" ]]; then
  echo "OK: Sparkle $version already vendored at $dest"
  exit 0
fi

mkdir -p "$(dirname "$dest")"
tmp="$(mktemp -d)"
staged="$(mktemp -d "${dest}.tmp.XXXXXX")"
trap 'rm -rf "$tmp" "$staged"' EXIT

curl -fsSL --proto '=https' --proto-redir '=https' \
  --connect-timeout 15 --max-time 300 --retry 3 --retry-delay 2 --retry-connrefused \
  -o "$tmp/sparkle.tar.xz" "$url"
shasum_bin="${SHASUM_BIN:-/usr/bin/shasum}"
sha256_actual="$("$shasum_bin" -a 256 "$tmp/sparkle.tar.xz" | awk '{print $1}')"
if [[ "$sha256_actual" != "$sha256_expected" ]]; then
  echo "FAIL: Sparkle checksum mismatch (expected $sha256_expected, got $sha256_actual)" >&2
  exit 1
fi

tar -xJf "$tmp/sparkle.tar.xz" -C "$tmp"
ditto "$tmp/Sparkle.framework" "$staged/Sparkle.framework"
ditto "$tmp/bin" "$staged/bin"
[[ -d "$staged/Sparkle.framework" && -x "$staged/bin/generate_appcast" && -x "$staged/bin/sign_update" ]] || {
  echo "FAIL: extracted Sparkle archive is incomplete" >&2
  exit 1
}
echo "$version" > "$staged/.version"
rm -rf "$dest"
mv "$staged" "$dest"

echo "OK: vendored Sparkle $version at $dest"
