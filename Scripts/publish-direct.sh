#!/bin/zsh
# Stage a free Direct download and Sparkle appcast. Upload only with --publish.
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/.." && pwd)"

usage() {
  cat <<'EOF'
Usage: Scripts/publish-direct.sh [--stage-only | --publish] [--output-dir PATH] [--allow-dirty] path/to/release.dmg

Default: validate the notarized DMG and stage the free download, manifest,
and appcast with a signed download locally. This uses the Sparkle key in Keychain.
--publish also uploads to S3, invalidates CloudFront, and checks public delivery.
--output-dir chooses a new staging directory; it must not already exist.
--allow-dirty permits publishing when the git working tree has uncommitted changes.
By default, staging uses a fresh directory under build/direct-publish/.
A successful publication writes publish.json only after public verification.

Publishing requires DIRECT_RELEASE_BUCKET, DIRECT_SITE_BUCKET, and
DIRECT_CLOUDFRONT_DISTRIBUTION_ID. CloudFront must map /direct/updates/*
to the release bucket's updates/* and /direct/appcast.xml to the site bucket.
See Documentation/DirectEditionRunbook.md. No purchase or claim token is needed.
EOF
}
fail() { echo "FAIL: $*" >&2; exit 1; }

publish=no
allow_dirty=no
output_dir=""
mode=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --publish|--stage-only|--dry-run)
      [[ -z "$mode" ]] || fail "choose only one of --stage-only or --publish"
      mode="$1"
      [[ "$1" != --publish ]] || publish=yes
      shift ;;
    --allow-dirty) allow_dirty=yes; shift ;;
    --output-dir)
      [[ $# -ge 2 && -n "$2" && "$2" != --* ]] || fail "--output-dir requires a path"
      [[ -z "$output_dir" ]] || fail "--output-dir may only be specified once"
      output_dir="${2:A}"
      shift 2 ;;
    --) shift; break ;;
    -*) fail "unknown option: $1" ;;
    *) break ;;
  esac
done
[[ $# == 1 ]] || { usage >&2; exit 1; }
dmg="${1:A}"
cd "$repo_root"
[[ -f "$dmg" ]] || fail "no DMG at $dmg"
[[ -z "$output_dir" || ( ! -e "$output_dir" && ! -L "$output_dir" ) ]] ||
  fail "output directory already exists: $output_dir"
if git rev-parse --is-inside-work-tree >/dev/null 2>&1 && [[ -n "$(git status --porcelain)" ]]; then
  if [[ "$publish" == yes && "$allow_dirty" != yes ]]; then
    fail "working tree has uncommitted changes; commit them or pass --allow-dirty"
  fi
  echo "WARN: working tree has uncommitted changes" >&2
fi
[[ -x Vendor/Sparkle/bin/generate_appcast ]] || fail "run Scripts/fetch-sparkle.sh first"
if [[ "$publish" == yes ]]; then
  : "${DIRECT_RELEASE_BUCKET:?Set this to the S3 release bucket name.}"
  : "${DIRECT_SITE_BUCKET:?Set this to the S3 bucket serving www.macheadroom.com.}"
  : "${DIRECT_CLOUDFRONT_DISTRIBUTION_ID:?Set this to the site CloudFront distribution ID.}"
fi

scratch="$(mktemp -d)"
mounted=no
detach_mount() {
  if ! hdiutil detach "$scratch/mount" >/dev/null 2>&1; then
    hdiutil detach -force "$scratch/mount" >/dev/null 2>&1 || true
  fi
}
cleanup() {
  if [[ "$mounted" == yes ]]; then detach_mount; fi
  rm -rf "$scratch"
}
trap cleanup EXIT
mkdir "$scratch/mount"

# Refuse development builds, sandboxed builds, and unstapled images.
codesign --verify --strict "$dmg"
xcrun stapler validate "$dmg"
spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"
hdiutil attach -nobrowse -readonly -mountpoint "$scratch/mount" "$dmg" >/dev/null
mounted=yes
app="$scratch/mount/System Headroom Direct.app"
[[ -d "$app" ]] || fail "DMG does not contain System Headroom Direct.app"
[[ -L "$scratch/mount/Applications" && "$(readlink "$scratch/mount/Applications")" == /Applications ]] ||
  fail "DMG is missing its /Applications shortcut"
codesign --verify --deep --strict "$app"
xcrun stapler validate "$app"
spctl --assess --type execute --verbose=2 "$app"
signing="$(codesign -dv --verbose=4 "$app" 2>&1)"
grep -Eq '^Authority=Developer ID Application: ' <<<"$signing" || fail "app requires Developer ID signing"
if [[ -n "${DIRECT_DEVELOPER_TEAM_ID:-}" ]]; then
  grep -Fqx "TeamIdentifier=$DIRECT_DEVELOPER_TEAM_ID" <<<"$signing" || fail "app is signed by an unexpected team"
else
  grep -Eq '^TeamIdentifier=[^ ]+$' <<<"$signing" && ! grep -Fqx 'TeamIdentifier=not set' <<<"$signing" ||
    fail "app requires a valid TeamIdentifier"
fi
grep -Eq '^CodeDirectory .*flags=0x[0-9a-fA-F]+\(([^)]*,)?runtime(,[^)]*)?\)' <<<"$signing" ||
  fail "app requires Hardened Runtime"
grep -Eq '^Timestamp=' <<<"$signing" || fail "app signature requires a secure timestamp"
entitlements="$(codesign -d --entitlements - --xml "$app" 2>/dev/null)"
[[ "$entitlements" != *"app-sandbox"* && "$entitlements" != *"get-task-allow"* ]] ||
  fail "app carries sandbox or debug entitlements"
cp "$app/Contents/Info.plist" "$scratch/Info.plist"
binary="$(plutil -extract CFBundleExecutable raw "$scratch/Info.plist")"
for arch in arm64 x86_64; do
  lipo "$app/Contents/MacOS/$binary" -verify_arch "$arch"
done
[[ -d "$app/Contents/Frameworks/Sparkle.framework" ]] || fail "Sparkle is missing"
if ! hdiutil detach "$scratch/mount" >/dev/null 2>&1; then
  hdiutil detach -force "$scratch/mount" >/dev/null
fi
mounted=no

version="$(plutil -extract CFBundleShortVersionString raw "$scratch/Info.plist")"
build="$(plutil -extract CFBundleVersion raw "$scratch/Info.plist")"
[[ "$version" =~ '^[0-9]+(\.[0-9]+){0,2}$' && "$build" =~ '^[0-9]+$' ]] ||
  fail "expected a numeric marketing version and integer build number"
artifact="System-Headroom-Direct-${version}-${build}.dmg"
alias_name="System-Headroom-Direct.dmg"
# Fresh staging prevents reuse of an appcast signed with a retired key or receipt.
if [[ -n "$output_dir" ]]; then
  mkdir -p "${output_dir:h}"
  mkdir "$output_dir"
  staging="$output_dir"
else
  mkdir -p build/direct-publish
  staging="$(mktemp -d "$PWD/build/direct-publish/${version}-${build}.XXXXXX")"
fi
mkdir "$staging/updates"
cp "$dmg" "$staging/updates/$artifact"
cp "$scratch/Info.plist" "$staging/Info.plist"

Vendor/Sparkle/bin/generate_appcast \
  --download-url-prefix "https://www.macheadroom.com/direct/updates/" \
  -o "$staging/appcast.xml" "$staging/updates"
# Validate against the public key embedded in THIS app, not only the Keychain key.
xcrun swift Scripts/verify-direct-appcast.swift \
  "$staging/appcast.xml" "$staging/updates/$artifact" "$staging/Info.plist"
python3 Scripts/direct-release-metadata.py create \
  "$staging/Info.plist" "$staging/updates/$artifact" "$staging/updates/latest.json"
cp "$staging/updates/$artifact" "$staging/updates/$alias_name"

echo "Staged free Direct release: $staging"
echo "Landing-page link: https://www.macheadroom.com/direct/updates/$alias_name"
if [[ "$publish" != yes ]]; then
  echo "No files uploaded. Re-run with --publish to publish this DMG."
  exit 0
fi

s3_key_exists() {
  local bucket="$1" key="$2" err="$scratch/s3-head.err"
  if aws s3api head-object --bucket "$bucket" --key "$key" >/dev/null 2>"$err"; then
    return 0
  fi
  if grep -Eq '\(404\)|Not Found|NoSuchKey' "$err"; then
    return 1
  fi
  cat "$err" >&2
  fail "could not check s3://$bucket/$key (refusing to assume it is absent)"
}

curl_https() {
  curl --fail --silent --show-error --proto '=https' --proto-redir '=https' \
    --connect-timeout 15 --max-time 300 --retry 3 --retry-delay 2 --retry-connrefused "$@"
}

# Never treat an unreadable manifest as permission to roll users backwards.
# Use exact-key head-object so sibling keys (e.g. .bak, .sha256) never collide.
if s3_key_exists "$DIRECT_RELEASE_BUCKET" "updates/latest.json"; then
  aws s3 cp "s3://$DIRECT_RELEASE_BUCKET/updates/latest.json" "$scratch/previous.json" --only-show-errors
  python3 Scripts/direct-release-metadata.py compare \
    "$scratch/previous.json" "$staging/updates/latest.json"
fi
if s3_key_exists "$DIRECT_RELEASE_BUCKET" "updates/$artifact"; then
  # Retries may reuse identical bytes, but a public versioned URL is immutable.
  aws s3 cp "s3://$DIRECT_RELEASE_BUCKET/updates/$artifact" "$scratch/existing.dmg" --only-show-errors
  cmp -s "$scratch/existing.dmg" "$staging/updates/$artifact" ||
    fail "versioned DMG already exists with different bytes; increment the build number"
fi

aws s3 cp "$staging/updates/$artifact" "s3://$DIRECT_RELEASE_BUCKET/updates/$artifact" \
  --content-type application/x-apple-diskimage --cache-control 'public,max-age=31536000,immutable' --only-show-errors
# Prove public routing before advertising the release to installed apps.
curl_https "https://www.macheadroom.com/direct/updates/$artifact" -o "$scratch/public.dmg"
cmp -s "$scratch/public.dmg" "$staging/updates/$artifact" || fail "public DMG differs from the staged release"

# Snapshot the three mutable pointers so a partial upload failure can roll back.
[[ "$staging" != *'|'* && "$staging" != *$'\n'* ]] || fail "staging path cannot contain '|' or newlines"
backup_dir="$scratch/backup"
mkdir "$backup_dir"
typeset -a mutable_targets=(
  "alias|$DIRECT_RELEASE_BUCKET|updates/$alias_name|$staging/updates/$alias_name|application/x-apple-diskimage|/direct/updates/$alias_name"
  "latest|$DIRECT_RELEASE_BUCKET|updates/latest.json|$staging/updates/latest.json|application/json|/direct/updates/latest.json"
  "appcast|$DIRECT_SITE_BUCKET|direct/appcast.xml|$staging/appcast.xml|application/xml|/direct/appcast.xml"
)
typeset -A had_backup
for spec in "${mutable_targets[@]}"; do
  IFS='|' read -r tag bucket key _src _ctype _cfpath <<<"$spec"
  if s3_key_exists "$bucket" "$key"; then
    aws s3 cp "s3://$bucket/$key" "$backup_dir/$tag" --only-show-errors
    had_backup[$tag]=yes
  else
    had_backup[$tag]=no
  fi
done

typeset -a uploaded_tags=()
typeset -a rollback_paths=()
rollback_mutable() {
  echo "WARN: mutable release upload failed; rolling back already-updated objects" >&2
  local spec tag bucket key _src ctype cfpath
  for spec in "${mutable_targets[@]}"; do
    IFS='|' read -r tag bucket key _src ctype cfpath <<<"$spec"
    if (( ${uploaded_tags[(Ie)$tag]} )); then
      if [[ "${had_backup[$tag]}" == yes ]]; then
        aws s3 cp "$backup_dir/$tag" "s3://$bucket/$key" \
          --content-type "$ctype" --cache-control 'no-cache,max-age=0,must-revalidate' --only-show-errors || true
      else
        aws s3 rm "s3://$bucket/$key" --only-show-errors || true
      fi
      rollback_paths+=("$cfpath")
    fi
  done
  if (( ${#rollback_paths[@]} > 0 )); then
    aws cloudfront create-invalidation \
      --distribution-id "$DIRECT_CLOUDFRONT_DISTRIBUTION_ID" \
      --paths "${rollback_paths[@]}" >/dev/null || true
  fi
}

for spec in "${mutable_targets[@]}"; do
  IFS='|' read -r tag bucket key src ctype _cfpath <<<"$spec"
  if ! aws s3 cp "$src" "s3://$bucket/$key" \
    --content-type "$ctype" --cache-control 'no-cache,max-age=0,must-revalidate' --only-show-errors; then
    rollback_mutable
    fail "upload failed for s3://$bucket/$key"
  fi
  uploaded_tags+=("$tag")
done

invalidation="$(aws cloudfront create-invalidation \
  --distribution-id "$DIRECT_CLOUDFRONT_DISTRIBUTION_ID" \
  --paths /direct/appcast.xml "/direct/updates/$alias_name" /direct/updates/latest.json \
  --query 'Invalidation.Id' --output text)"
aws cloudfront wait invalidation-completed \
  --distribution-id "$DIRECT_CLOUDFRONT_DISTRIBUTION_ID" --id "$invalidation"
for remote in appcast.xml updates/latest.json "updates/$alias_name"; do
  curl_https "https://www.macheadroom.com/direct/$remote" -o "$scratch/public-file"
  cmp -s "$scratch/public-file" "$staging/$remote" || fail "public $remote differs from the staged release"
done
python3 - "$staging/updates/latest.json" "$staging/publish.json" "$invalidation" <<'PY'
import json
import sys
from datetime import datetime, timezone
from pathlib import Path

manifest = json.loads(Path(sys.argv[1]).read_text())
receipt = {
    "version": manifest["version"],
    "build": manifest["build"],
    "downloadURL": "https://www.macheadroom.com/direct/updates/System-Headroom-Direct.dmg",
    "artifactURL": manifest["downloadURL"],
    "sha256": manifest["sha256"],
    "publishedAt": datetime.now(timezone.utc).isoformat(),
    "cloudfrontInvalidationID": sys.argv[3],
}
with Path(sys.argv[2]).open("x") as stream:
    json.dump(receipt, stream, indent=2)
    stream.write("\n")
PY
echo "OK: published and verified free System Headroom Direct $version ($build)"
