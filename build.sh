#!/bin/sh
# Package a flashable Magisk / KernelSU / APatch zip into dist/.
# Usage: ./build.sh
#
# The zip is reproducible: files are staged with fixed permissions and a fixed
# timestamp (the last git commit time, or SOURCE_DATE_EPOCH-style override via
# BUILD_TIME=YYYYMMDDhhmm), added in a fixed order, and stored without extra
# attributes. The same commit gives the same bytes on macOS and Linux.
set -eu

cd "$(dirname "$0")"

version=$(sed -n 's/^version=//p' module.prop)
version_code=$(sed -n 's/^versionCode=//p' module.prop)
out="dist/galaxy_display_tuner-$version.zip"

# Module files only. Dev-only files (build.sh, .github/, update.json,
# CHANGELOG.md, dist/) stay out of the zip.
files="META-INF/com/google/android/update-binary
META-INF/com/google/android/updater-script
module.prop
customize.sh
common.sh
post-fs-data.sh
service.sh
apply_profile.sh
status.sh
action.sh
uninstall.sh
config.conf
webroot/index.html
webroot/style.css
webroot/app.js
README.md
NOTICE
LICENSE"

for f in $files; do
  [ -f "$f" ] || { echo "missing: $f" >&2; exit 1; }
  if grep -q "$(printf '\r')" "$f"; then echo "CRLF line endings: $f" >&2; exit 1; fi
done

# update.json must point at this version, or root managers offer the wrong update.
if [ -f update.json ]; then
  if ! grep -q "\"version\": \"$version\"" update.json ||
     ! grep -q "\"versionCode\": ${version_code}[,[:space:]]" update.json ||
     ! grep -q "/download/$version/galaxy_display_tuner-$version.zip\"" update.json; then
    echo "update.json does not match module.prop ($version / $version_code)" >&2
    exit 1
  fi
fi

if [ -z "${BUILD_TIME:-}" ]; then
  BUILD_TIME=$(TZ=UTC0 git log -1 --format=%cd --date=format-local:%Y%m%d%H%M 2>/dev/null || true)
  [ -n "$BUILD_TIME" ] || BUILD_TIME=202001010000
fi

stage=$(mktemp -d "${TMPDIR:-/tmp}/gdt-build.XXXXXX")
trap 'rm -rf "$stage"' EXIT INT TERM

for f in $files; do
  mkdir -p "$stage/$(dirname "$f")"
  cp "$f" "$stage/$f"
  case "$f" in
    *.sh|*/update-binary) chmod 0755 "$stage/$f" ;;
    *) chmod 0644 "$stage/$f" ;;
  esac
  TZ=UTC0 touch -t "$BUILD_TIME" "$stage/$f"
done

mkdir -p dist
rm -f "$out"
abs_out="$(pwd)/$out"
# -X: no extra attributes (uid/gid, extended timestamps). -D: no directory entries.
# shellcheck disable=SC2086  # word splitting of $files is intended
(cd "$stage" && TZ=UTC0 zip -X -D -q "$abs_out" $files)
echo "$out"
