#!/usr/bin/env bash
# Build a flashable Android image set from an ARM64 GSI or AOSP system image.
#
# Usage:
#   tools/make-android-image.sh [options] <base-system.img[.xz]>
#
# Steps:
#   1. Unpack .xz input and convert Android sparse input to raw ext4.
#   2. Check that the image is an Android system image (not a Linux rootfs).
#   3. Inject Overpulse OS files and init services (unless --no-inject).
#   4. Check AndVM app compatibility (ARM64 Android 10-17 GSI system image).
#   5. Check the ext4 filesystem with e2fsck.
#   6. Write <name>-system.img as Android sparse ext4 (img2simg when found,
#      otherwise the bundled pure-Python tools/img2simg.py), optional
#      <name>-system.img.xz and <name>-fastboot-bundle.zip, and optionally
#      <name>-vbmeta.img (AVB verity and verification disabled).
#   7. Write <name>-SHA256SUMS and check it.
#
# Tools needed: debugfs, e2fsck, blkid, od, xz, sha256sum, python3.
# Optional: simg2img/img2simg (android-sdk-libsparse-utils or android-platform-tools),
#           avbtool (AOSP external/avb/avbtool.py or AVBTOOL=/path/to/avbtool.py).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"

NAME="overpulse-os-2.6-a18-arm64"
OUT_DIR="$REPO/dist/android"
INJECT=1
MAKE_VBMETA=1
MAKE_XZ=0
MAKE_BUNDLE=0
SKIP_ANDVM_CHECK=0
VBMETA_FLAGS=3
AVBTOOL="${AVBTOOL:-}"
BASE=""
IN_PLACE=0
XZ_ONLY=0

die() { printf 'make-android-image: %s\n' "$*" >&2; exit 1; }
note() { printf 'make-android-image: %s\n' "$*"; }

usage() {
  cat <<'EOF'
Usage: tools/make-android-image.sh [options] <base-system.img[.xz]>

Build a flashable Android image set from an ARM64 GSI or AOSP system image.

Options:
  -o, --out-dir DIR     Output folder (default: dist/android under the repo)
  -n, --name NAME       File name prefix (default: overpulse-os-2.6-a18-arm64)
      --no-inject       Do not inject files; the image already contains Overpulse
      --no-vbmeta       Do not create vbmeta.img
      --vbmeta-flags N  AVB flags for vbmeta.img (default: 3, disables verity
                        and verification; same as fastboot --disable-verity
                        --disable-verification for a stock vbmeta)
      --xz              Also write <name>-system.img.xz
      --xz-only         Write only the sparse .img.xz (stream sparse data to xz;
                        keeps no uncompressed system.img; cannot be used with --zip)
      --in-place        Use a raw ext4 input directly without copying it to a
                        temp work dir (requires --no-inject; the input is not modified)
      --zip             Also write <name>-fastboot-bundle.zip (flash or AndVM import)
      --skip-andvm-check  Skip the AndVM compatibility check (non-AndVM test images only)
      --avbtool PATH    Path to avbtool or avbtool.py (or set AVBTOOL)
  -h, --help            Show this help

The base image must be an ext4 Android system image: a GSI system.img or the
system.img from tools/build-aosp.sh. Raw ext4 and Android sparse ext4 work.
The output must pass tools/check-andvm-image.sh unless --skip-andvm-check is
given: ARM64 Android 10-17, standard GSI system layout, Overpulse init rc and
boot hook. The fastboot bundle includes system.img, ANDVM.md, and the checker
for AndVM import. AndVM does not need vbmeta.img.
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    -o|--out-dir) [ "$#" -ge 2 ] || die "--out-dir needs a value"; OUT_DIR="$2"; shift 2 ;;
    -n|--name) [ "$#" -ge 2 ] || die "--name needs a value"; NAME="$2"; shift 2 ;;
    --no-inject) INJECT=0; shift ;;
    --no-vbmeta) MAKE_VBMETA=0; shift ;;
    --vbmeta-flags) [ "$#" -ge 2 ] || die "--vbmeta-flags needs a value"; VBMETA_FLAGS="$2"; shift 2 ;;
    --xz) MAKE_XZ=1; shift ;;
    --xz-only) XZ_ONLY=1; MAKE_XZ=1; shift ;;
    --in-place) IN_PLACE=1; shift ;;
    --zip) MAKE_BUNDLE=1; shift ;;
    --skip-andvm-check) SKIP_ANDVM_CHECK=1; shift ;;
    --avbtool) [ "$#" -ge 2 ] || die "--avbtool needs a value"; AVBTOOL="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    --) shift; break ;;
    -*) die "unknown option: $1 (try --help)" ;;
    *) [ -z "$BASE" ] || die "only one base image is allowed"; BASE="$1"; shift ;;
  esac
done
[ -n "$BASE" ] || BASE="${1:-}"
[ -n "$BASE" ] || { usage >&2; exit 2; }
[ -f "$BASE" ] || die "base image not found: $BASE"
case "$NAME" in ''|.|..|*/*) die "invalid --name: '$NAME'" ;; esac
case "$VBMETA_FLAGS" in ''|*[!0-9]*) die "--vbmeta-flags must be a number" ;; esac
if [ "$IN_PLACE" = 1 ] && [ "$INJECT" = 1 ]; then
  die "--in-place requires --no-inject"
fi
if [ "$XZ_ONLY" = 1 ] && [ "$MAKE_BUNDLE" = 1 ]; then
  die "--zip cannot be used with --xz-only (the bundle needs the unpacked sparse system.img; drop --zip or --xz-only)"
fi

for t in debugfs e2fsck blkid od xz sha256sum python3; do
  command -v "$t" >/dev/null 2>&1 || die "missing tool: $t"
done
if [ "$INJECT" = 1 ]; then
  [ -f "$HERE/inject-image.sh" ] || die "missing $HERE/inject-image.sh"
fi
[ -f "$HERE/img2simg.py" ] || die "missing $HERE/img2simg.py"
if [ "$MAKE_VBMETA" = 1 ]; then
  if [ -z "$AVBTOOL" ]; then
    AVBTOOL="$(command -v avbtool 2>/dev/null || true)"
  fi
  if [ -z "$AVBTOOL" ] || [ ! -f "$AVBTOOL" ]; then
    die "avbtool not found. Install android-platform-tools or set AVBTOOL=/path/to/avbtool.py (AOSP external/avb/avbtool.py). Use --no-vbmeta to skip."
  fi
fi
avb() {
  if [ -x "$AVBTOOL" ]; then "$AVBTOOL" "$@"; else python3 "$AVBTOOL" "$@"; fi
}

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# 1. Unpack xz input (by magic bytes, not by file name).
if [ "$IN_PLACE" = 1 ]; then
  MAGIC="$(od -An -tx1 -N6 "$BASE" | tr -d ' \n')"
  SMAGIC="$(od -An -tx1 -N4 "$BASE" | tr -d ' \n')"
  case "$MAGIC" in fd377a585a00*) die "--in-place needs a raw ext4 image, not xz" ;; esac
  case "$SMAGIC" in 3aff26ed) die "--in-place needs a raw ext4 image, not sparse" ;; esac
  ln -s "$(cd "$(dirname "$BASE")" && pwd)/$(basename "$BASE")" "$WORK/base.raw"
else
  MAGIC="$(od -An -tx1 -N6 "$BASE" | tr -d ' \n')"
  case "$MAGIC" in
    fd377a585a00*)
      note "unpacking xz image"
      xz -dc "$BASE" > "$WORK/base.img" || die "xz could not unpack $BASE"
      ;;
    *)
      cp "$BASE" "$WORK/base.img"
      ;;
  esac

  # Convert an Android sparse ext4 image to raw ext4.
  SMAGIC="$(od -An -tx1 -N4 "$WORK/base.img" | tr -d ' \n')"
  if [ "$SMAGIC" = "3aff26ed" ]; then
    command -v simg2img >/dev/null 2>&1 || die "base image is Android sparse; install simg2img (package android-sdk-libsparse-utils or android-platform-tools)"
    note "converting Android sparse image to raw"
    simg2img "$WORK/base.img" "$WORK/base.raw" || die "simg2img failed"
    rm -f "$WORK/base.img"
  else
    mv "$WORK/base.img" "$WORK/base.raw"
  fi
fi

# 2. The base must be an ext4 Android system image.
FSTYPE="$(blkid -o value -s TYPE "$WORK/base.raw" 2>/dev/null || true)"
[ "$FSTYPE" = "ext4" ] || die "base filesystem is '${FSTYPE:-unknown}', not ext4. Use an ext4 Android GSI or AOSP system image."

img_has() { debugfs -R "stat $1" "$WORK/base.raw" 2>/dev/null | grep -q '^Inode:'; }
if img_has /system/build.prop; then
  IMAGE_LAYOUT="system-as-root (files under /system inside the image)"
  EXPECT_RC="/system/etc/init/overpulse.rc"
elif img_has /build.prop || img_has /init.rc; then
  IMAGE_LAYOUT="legacy system image (image root becomes /system on the device)"
  EXPECT_RC="/etc/init/overpulse.rc"
else
  die "base image is not an Android system image (no /system/build.prop, /build.prop or /init.rc). This tool makes phone system images, not Linux rootfs images."
fi
note "Android system image: $IMAGE_LAYOUT"

# 3. Inject Overpulse OS files and the init rc service.
if [ "$INJECT" = 1 ]; then
  bash "$HERE/inject-image.sh" "$WORK/base.raw" || die "inject-image.sh failed"
fi
img_has "$EXPECT_RC" || die "init rc missing from image: $EXPECT_RC"
img_has /opt/overpulse-os/boot-hook.sh || img_has /system/opt/overpulse-os/boot-hook.sh \
  || die "boot-hook.sh missing from image"
img_has /opt/overpulse-os/hub-ui/index.html || img_has /system/opt/overpulse-os/hub-ui/index.html \
  || die "hub-ui/index.html missing from image"
if ! debugfs -R "cat $EXPECT_RC" "$WORK/base.raw" 2>/dev/null | grep -q 'start overpulse'; then
  die "init rc does not start the overpulse service: $EXPECT_RC"
fi

# 4. Check AndVM app compatibility (ARM64 Android 10-17 GSI system image).
if [ "$SKIP_ANDVM_CHECK" = 0 ]; then
  [ -f "$HERE/check-andvm-image.sh" ] || die "missing $HERE/check-andvm-image.sh"
  if ! bash "$HERE/check-andvm-image.sh" "$WORK/base.raw" > "$WORK/andvm.log" 2>&1; then
    # Android 18 Beta GSIs report SDK 37 (Android 17) in build.prop; that is
    # accepted by check-andvm-image.sh. Only skip for non-Android test images.
    cat "$WORK/andvm.log" >&2
    die "AndVM compatibility check failed (use --skip-andvm-check only for non-Android 10-17 test images)"
  fi
  note "AndVM compatibility: PASS (ARM64 Android GSI; see docs/ANDVM.md)"
fi

# 5. Check the modified ext4 filesystem.
if ! e2fsck -fn "$WORK/base.raw" > "$WORK/e2fsck.log" 2>&1; then
  cat "$WORK/e2fsck.log" >&2
  die "e2fsck found errors in the modified image"
fi

# 6. Write the system image as Android sparse ext4.
mkdir -p "$OUT_DIR"
SYS_OUT="$OUT_DIR/$NAME-system.img"
SYS_XZ="$SYS_OUT.xz"
OUTPUTS=()
if [ "$XZ_ONLY" = 1 ]; then
  note "streaming Android sparse image to xz: $SYS_XZ"
  ( set -o pipefail; python3 "$HERE/img2simg.py" "$WORK/base.raw" - | xz -T0 -6 -c > "$SYS_XZ" ) \
    || die "sparse xz encoding failed"
  xz -t "$SYS_XZ" || die "xz check failed"
  python3 "$HERE/img2simg.py" --check-xz "$SYS_XZ" "$WORK/base.raw" || die "sparse xz check failed"
  SYS_FORMAT="Android sparse ext4 (xz-only stream)"
  OUTPUTS+=("$NAME-system.img.xz")
else
  if command -v img2simg >/dev/null 2>&1; then
    note "writing Android sparse image: $SYS_OUT"
    img2simg "$WORK/base.raw" "$SYS_OUT" || die "img2simg failed"
  else
    note "img2simg not found; writing Android sparse image with tools/img2simg.py"
    python3 "$HERE/img2simg.py" "$WORK/base.raw" "$SYS_OUT" || die "img2simg.py failed"
  fi
  if command -v simg2img >/dev/null 2>&1; then
    simg2img "$SYS_OUT" /dev/null || die "sparse image check failed"
  fi
  python3 "$HERE/img2simg.py" --check "$SYS_OUT" "$WORK/base.raw" || die "sparse image check failed"
  SYS_FORMAT="Android sparse ext4"
  OUTPUTS+=("$NAME-system.img")

  if [ "$MAKE_XZ" = 1 ]; then
    note "compressing system image: $SYS_XZ"
    xz -T0 -6 -c "$SYS_OUT" > "$SYS_XZ" || die "xz failed"
    xz -t "$SYS_XZ" || die "xz check failed"
    python3 "$HERE/img2simg.py" --check-xz "$SYS_XZ" "$WORK/base.raw" || die "sparse xz check failed"
    OUTPUTS+=("$NAME-system.img.xz")
  fi
fi

# 7. Write vbmeta with verity and verification disabled.
VBMETA_OUT=""
if [ "$MAKE_VBMETA" = 1 ]; then
  VBMETA_OUT="$OUT_DIR/$NAME-vbmeta.img"
  note "writing vbmeta image (flags $VBMETA_FLAGS): $VBMETA_OUT"
  avb make_vbmeta_image --flags "$VBMETA_FLAGS" --padding_size 4096 --output "$VBMETA_OUT" >/dev/null \
    || die "avbtool could not make vbmeta.img"
  avb verify_image --image "$VBMETA_OUT" >/dev/null || die "avbtool could not verify vbmeta.img"
  avb info_image --image "$VBMETA_OUT" | grep -Eq "Flags: +$VBMETA_FLAGS\$" \
    || die "vbmeta.img flags are not $VBMETA_FLAGS"
  OUTPUTS+=("$NAME-vbmeta.img")
fi

# 8. Optional fastboot bundle: images, checksums, flashing docs and device tools.
if [ "$MAKE_BUNDLE" = 1 ]; then
  BUNDLE="$OUT_DIR/$NAME-fastboot-bundle.zip"
  B="$WORK/bundle"
  mkdir -p "$B/tools"
  cp "$SYS_OUT" "$B/system.img"
  if [ -n "$VBMETA_OUT" ]; then cp "$VBMETA_OUT" "$B/vbmeta.img"; fi
  for f in device-check.sh verify-device.sh; do
    [ -f "$HERE/$f" ] && cp "$HERE/$f" "$B/tools/$f"
  done
  [ -f "$REPO/docs/FLASHING.md" ] && cp "$REPO/docs/FLASHING.md" "$B/FLASHING.md"
  [ -f "$REPO/docs/ANDVM.md" ] && cp "$REPO/docs/ANDVM.md" "$B/ANDVM.md"
  [ -f "$REPO/docs/TESTING.md" ] && cp "$REPO/docs/TESTING.md" "$B/TESTING.md"
  [ -f "$REPO/docs/PHONE-ONLY.md" ] && cp "$REPO/docs/PHONE-ONLY.md" "$B/PHONE-ONLY.md"
  [ -f "$HERE/check-andvm-image.sh" ] && cp "$HERE/check-andvm-image.sh" "$B/tools/check-andvm-image.sh"
  [ -f "$HERE/validate-init-rc.sh" ] && cp "$HERE/validate-init-rc.sh" "$B/tools/validate-init-rc.sh"
  (
    cd "$B"
    find . -type f ! -name SHA256SUMS -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum > SHA256SUMS
    sha256sum -c SHA256SUMS >/dev/null
  ) || die "bundle checksum check failed"
  python3 - "$B" "$BUNDLE" <<'PY' || die "could not write zip bundle"
import os
import sys
import zipfile

src, dst = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(dst, "w", zipfile.ZIP_DEFLATED) as zf:
    for root, dirs, files in os.walk(src):
        dirs.sort()
        for name in sorted(files):
            full = os.path.join(root, name)
            zf.write(full, os.path.relpath(full, src))
PY
  python3 -c 'import sys, zipfile; assert zipfile.ZipFile(sys.argv[1]).testzip() is None' "$BUNDLE" \
    || die "fastboot bundle zip is damaged"
  note "wrote fastboot bundle: $BUNDLE"
  OUTPUTS+=("$NAME-fastboot-bundle.zip")
fi

# 9. Checksums for all files written by this run.
SUMS="$OUT_DIR/$NAME-SHA256SUMS"
(
  cd "$OUT_DIR"
  sha256sum "${OUTPUTS[@]}" > "$NAME-SHA256SUMS"
  sha256sum -c "$NAME-SHA256SUMS" >/dev/null
) || die "checksum check failed"

note "system format: $SYS_FORMAT"
for f in "${OUTPUTS[@]}"; do
  ls -lh "$OUT_DIR/$f" | awk '{print "make-android-image: output: " $9 " (" $5 ")"}'
done
note "checksums: $SUMS"
note "flash with fastboot, or import system.img into AndVM; read FLASHING.md / ANDVM.md first."
