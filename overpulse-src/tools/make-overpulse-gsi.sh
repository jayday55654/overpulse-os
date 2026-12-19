#!/usr/bin/env bash
# Build a flashable Overpulse OS Android GSI image set with the Overpulse
# Launcher APK injected as the privileged HOME app.
#
# Usage:
#   tools/make-overpulse-gsi.sh --launcher-apk APK [options] <base-system.img[.xz]>
#
# Unpacks .xz and Android sparse input to a raw ext4 image, injects the
# Overpulse OS files with tools/inject-image.sh, injects the launcher APK and
# removes stock Launcher3 with tools/inject-launcher-apk.sh, applies safe
# OVERPULSE identity props with tools/brand-overpulse-image.sh, then calls
# tools/make-android-image.sh --no-inject with the remaining options.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
die() { printf 'make-overpulse-gsi: %s\n' "$*" >&2; exit 1; }

LAUNCHER_APK=""
BASE=""
MAKE_ARGS=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --launcher-apk) [ "$#" -ge 2 ] || die "--launcher-apk needs a value"; LAUNCHER_APK="$2"; shift 2 ;;
    -o|--out-dir|-n|--name|--vbmeta-flags|--avbtool)
      [ "$#" -ge 2 ] || die "$1 needs a value"
      MAKE_ARGS+=("$1" "$2")
      shift 2
      ;;
    --xz|--zip|--no-vbmeta|--skip-andvm-check) MAKE_ARGS+=("$1"); shift ;;
    -h|--help)
      echo "Usage: tools/make-overpulse-gsi.sh --launcher-apk APK [make-android-image options] <base-system.img[.xz]>"
      exit 0
      ;;
    --) shift; break ;;
    -*) die "unknown option: $1 (try --help)" ;;
    *) [ -z "$BASE" ] || die "only one base image is allowed"; BASE="$1"; shift ;;
  esac
done
[ -n "$BASE" ] || BASE="${1:-}"
[ -n "$BASE" ] || { echo "usage: $0 --launcher-apk APK [options] <base-system.img[.xz]>" >&2; exit 2; }
[ -f "$BASE" ] || die "base image not found: $BASE"
[ -n "$LAUNCHER_APK" ] || die "--launcher-apk is required"
[ -f "$LAUNCHER_APK" ] || die "launcher APK not found: $LAUNCHER_APK"
for t in od blkid debugfs e2fsck python3 bash; do
  command -v "$t" >/dev/null 2>&1 || die "missing tool: $t"
done

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

MAGIC="$(od -An -tx1 -N6 "$BASE" | tr -d ' \n')"
case "$MAGIC" in
  fd377a585a00*)
    command -v xz >/dev/null 2>&1 || die "missing tool: xz"
    xz -dc "$BASE" > "$WORK/base.img" || die "xz could not unpack $BASE"
    ;;
  *) cp "$BASE" "$WORK/base.img" ;;
esac

SMAGIC="$(od -An -tx1 -N4 "$WORK/base.img" | tr -d ' \n')"
if [ "$SMAGIC" = "3aff26ed" ]; then
  command -v simg2img >/dev/null 2>&1 || die "missing tool: simg2img"
  simg2img "$WORK/base.img" "$WORK/base.raw" || die "simg2img failed"
  rm -f "$WORK/base.img"
else
  mv "$WORK/base.img" "$WORK/base.raw"
fi

FSTYPE="$(blkid -o value -s TYPE "$WORK/base.raw" 2>/dev/null || true)"
[ "$FSTYPE" = "ext4" ] || die "base filesystem is '${FSTYPE:-unknown}', not ext4"

bash "$HERE/inject-image.sh" "$WORK/base.raw" || die "inject-image.sh failed"
bash "$HERE/inject-launcher-apk.sh" "$WORK/base.raw" "$LAUNCHER_APK" || die "inject-launcher-apk.sh failed"
bash "$HERE/brand-overpulse-image.sh" "$WORK/base.raw" || die "brand-overpulse-image.sh failed"
bash "$HERE/make-android-image.sh" --no-inject "${MAKE_ARGS[@]}" "$WORK/base.raw"
