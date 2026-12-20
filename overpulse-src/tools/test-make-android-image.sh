#!/usr/bin/env bash
# Test tools/make-android-image.sh on tiny ext4 Android images.
# Needs e2fsprogs, util-linux, xz, python3, simg2img, img2simg and avbtool
# (set AVBTOOL=/path/to/avbtool.py when avbtool is not in PATH).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
MAKE="$HERE/make-android-image.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
ok() { printf 'ok    %s\n' "$*"; }

for t in mkfs.ext4 debugfs e2fsck blkid od xz sha256sum python3 simg2img img2simg; do
  command -v "$t" >/dev/null 2>&1 || fail "missing tool: $t (install e2fsprogs, util-linux, xz-utils, android-sdk-libsparse-utils)"
done
AVBTOOL="${AVBTOOL:-$(command -v avbtool 2>/dev/null || true)}"
[ -n "$AVBTOOL" ] && [ -f "$AVBTOOL" ] || fail "missing avbtool (set AVBTOOL=/path/to/avbtool.py)"
export AVBTOOL
if [ -x "$AVBTOOL" ]; then AVB=("$AVBTOOL"); else AVB=(python3 "$AVBTOOL"); fi

new_img() { truncate -s 24M "$1"; mkfs.ext4 -q -F "$1"; }
validate_img_rc() {
  local img="$1" rc_path="$2" out="$TMP/rc-validate.rc"
  debugfs -R "cat $rc_path" "$img" 2>/dev/null > "$out" || fail "could not read $rc_path for validation"
  bash "$HERE/validate-init-rc.sh" "$out" >/dev/null || fail "$rc_path failed init rc validation"
}
img_has() { debugfs -R "stat $2" "$1" 2>/dev/null | grep -q '^Inode:'; }
img_mkdirs() {
  local img="$1" path="$2" cur="" part
  local IFS=/
  for part in ${path#/}; do
    cur="$cur/$part"
    if ! img_has "$img" "$cur"; then
      debugfs -w -R "mkdir $cur" "$img" >/dev/null 2>&1 || fail "mkdir $cur"
    fi
  done
}
img_write() {
  local img="$1" dest="$2" text="$3" src="$TMP/write-src"
  printf '%s\n' "$text" > "$src"
  debugfs -w -R "write $src $dest" "$img" >/dev/null 2>&1 || fail "write $dest"
}
SELINUX_VALUE="$TMP/selinux_system_file"
printf 'u:object_r:system_file:s0\0' > "$SELINUX_VALUE"
label_file() {
  debugfs -w -R "ea_set -f $SELINUX_VALUE $2 security.selinux" "$1" >/dev/null 2>&1 \
    || fail "label $2 with system_file"
}

make_android_raw() {
  local out="$1"
  new_img "$out"
  img_mkdirs "$out" /system/etc/init
  img_mkdirs "$out" /system/bin
  img_write "$out" /system/build.prop "$(printf 'ro.build.id=TESTGSI\nro.build.version.sdk=34\nro.product.cpu.abi=arm64-v8a\nro.product.cpu.abilist=arm64-v8a,armeabi-v7a,armeabi')"
  label_file "$out" /system/build.prop
}

# --- Test 1: raw ext4 Android GSI image -> full image set ----
RAW="$TMP/android.raw.img"
make_android_raw "$RAW"
OUT1="$TMP/out1"
if ! bash "$MAKE" --out-dir "$OUT1" --name test-os --zip "$RAW" > "$TMP/out1.log" 2>&1; then
  cat "$TMP/out1.log" >&2
  fail "make-android-image failed on a raw Android image"
fi
for f in test-os-system.img test-os-vbmeta.img test-os-SHA256SUMS test-os-fastboot-bundle.zip; do
  [ -f "$OUT1/$f" ] || fail "missing $f"
done
[ "$(od -An -tx1 -N4 "$OUT1/test-os-system.img" | tr -d ' \n')" = "3aff26ed" ] \
  || fail "system.img is not an Android sparse image"
simg2img "$OUT1/test-os-system.img" "$TMP/from-sparse.raw"
e2fsck -fn "$TMP/from-sparse.raw" >/dev/null 2>&1 || fail "output image fsck failed"
img_has "$TMP/from-sparse.raw" /system/etc/init/overpulse.rc || fail "init rc missing in output image"
img_has "$TMP/from-sparse.raw" /opt/overpulse-os/boot-hook.sh || fail "boot-hook.sh missing in output image"
img_has "$TMP/from-sparse.raw" /opt/overpulse-os/hub-ui/index.html || fail "hub UI missing in output image"
img_has "$TMP/from-sparse.raw" /opt/overpulse-os/overpulse-tier-early.sh || fail "early tier missing in output image"
debugfs -R "cat /opt/overpulse-os/boot-hook.sh" "$TMP/from-sparse.raw" 2>/dev/null \
  | cmp -s - "$REPO/boot-hook.sh" || fail "boot-hook.sh in output differs from repo"
debugfs -R "cat /system/etc/init/overpulse.rc" "$TMP/from-sparse.raw" 2>/dev/null \
  | grep -q 'start overpulse-tier' || fail "early tier service missing from init rc"
validate_img_rc "$TMP/from-sparse.raw" /system/etc/init/overpulse.rc
"${AVB[@]}" info_image --image "$OUT1/test-os-vbmeta.img" > "$TMP/vbmeta.info"
grep -Eq 'Flags: +3$' "$TMP/vbmeta.info" || fail "vbmeta.img flags are not 3"
"${AVB[@]}" verify_image --image "$OUT1/test-os-vbmeta.img" >/dev/null || fail "vbmeta.img verify failed"
( cd "$OUT1" && sha256sum -c test-os-SHA256SUMS >/dev/null ) || fail "SHA256SUMS check failed"
python3 - "$OUT1/test-os-fastboot-bundle.zip" "$TMP/zip.list" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as zf:
    with open(sys.argv[2], "w", encoding="utf-8") as out:
        for name in zf.namelist():
            out.write(name + "\n")
PY
for f in system.img vbmeta.img SHA256SUMS FLASHING.md ANDVM.md TESTING.md PHONE-ONLY.md tools/device-check.sh tools/verify-device.sh tools/check-andvm-image.sh tools/validate-init-rc.sh; do
  grep -qx "$f" "$TMP/zip.list" || fail "fastboot bundle missing $f"
done
mkdir -p "$TMP/bundle"
python3 - "$OUT1/test-os-fastboot-bundle.zip" "$TMP/bundle" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as zf:
    zf.extractall(sys.argv[2])
PY
( cd "$TMP/bundle" && sha256sum -c SHA256SUMS >/dev/null ) || fail "bundle SHA256SUMS check failed"
ok "raw GSI image: sparse system.img, vbmeta flags 3, checksums, fastboot bundle"

# --- Test 2: Android sparse input + --no-vbmeta -----------------------
RAW2="$TMP/android2.raw.img"
make_android_raw "$RAW2"
SP="$TMP/android2.sparse.img"
img2simg "$RAW2" "$SP"
if ! bash "$MAKE" --no-vbmeta --out-dir "$TMP/out2" --name sparse-os "$SP" > "$TMP/out2.log" 2>&1; then
  cat "$TMP/out2.log" >&2
  fail "make-android-image failed on a sparse input image"
fi
[ -f "$TMP/out2/sparse-os-system.img" ] || fail "sparse output missing"
[ ! -f "$TMP/out2/sparse-os-vbmeta.img" ] || fail "--no-vbmeta still wrote vbmeta.img"
simg2img "$TMP/out2/sparse-os-system.img" "$TMP/from-sparse2.raw"
img_has "$TMP/from-sparse2.raw" /system/etc/init/overpulse.rc || fail "sparse input was not injected"
validate_img_rc "$TMP/from-sparse2.raw" /system/etc/init/overpulse.rc
ok "sparse input image and --no-vbmeta"

# --- Test 3: .img.xz input --------------------------------------------
RAW3="$TMP/android3.raw.img"
make_android_raw "$RAW3"
XZ="$TMP/android3.img.xz"
xz -c "$RAW3" > "$XZ"
if ! bash "$MAKE" --out-dir "$TMP/out3" --name xz-os "$XZ" > "$TMP/out3.log" 2>&1; then
  cat "$TMP/out3.log" >&2
  fail "make-android-image failed on an .img.xz input image"
fi
simg2img "$TMP/out3/xz-os-system.img" "$TMP/from-sparse3.raw"
img_has "$TMP/from-sparse3.raw" /opt/overpulse-os/boot-hook.sh || fail "xz input was not injected"
validate_img_rc "$TMP/from-sparse3.raw" /system/etc/init/overpulse.rc
[ -f "$TMP/out3/xz-os-vbmeta.img" ] || fail "vbmeta missing for xz input"
ok "xz input image"

# --- Test 4: non-Android image is rejected before writing ------------
LIN="$TMP/linux.img"
new_img "$LIN"
img_mkdirs "$LIN" /etc
img_write "$LIN" /etc/os-release "NAME=TinyLinux"
if bash "$MAKE" --no-vbmeta --out-dir "$TMP/out4" --name bad-os "$LIN" > "$TMP/out4.log" 2>&1; then
  fail "non-Android image was accepted"
fi
grep -q 'not an Android system image' "$TMP/out4.log" || fail "unclear non-Android error: $(cat "$TMP/out4.log")"
[ ! -e "$TMP/out4/bad-os-system.img" ] || fail "output was written for a non-Android image"
ok "non-Android Linux image is rejected"

# --- Test 5: --no-inject keeps an AOSP-built image layout ------------
AI="$TMP/aosp.raw.img"
new_img "$AI"
img_mkdirs "$AI" /system/etc/init
img_mkdirs "$AI" /system/opt/overpulse-os/hub-ui
img_write "$AI" /system/build.prop "$(printf 'ro.build.id=AOSPTEST\nro.build.version.sdk=34\nro.product.cpu.abi=arm64-v8a\nro.product.cpu.abilist=arm64-v8a,armeabi-v7a,armeabi')"
debugfs -w -R "write $REPO/device/overpulse/arm64/overpulse.rc /system/etc/init/overpulse.rc" "$AI" >/dev/null 2>&1 \
  || fail "could not stage AOSP init rc"
debugfs -w -R "write $REPO/boot-hook.sh /system/opt/overpulse-os/boot-hook.sh" "$AI" >/dev/null 2>&1 \
  || fail "could not stage AOSP boot hook"
debugfs -w -R "write $REPO/hub-ui/index.html /system/opt/overpulse-os/hub-ui/index.html" "$AI" >/dev/null 2>&1 \
  || fail "could not stage AOSP hub UI"
label_file "$AI" /system/build.prop
label_file "$AI" /system/etc/init/overpulse.rc
label_file "$AI" /system/opt/overpulse-os/boot-hook.sh
if ! bash "$MAKE" --no-inject --no-vbmeta --out-dir "$TMP/out5" --name aosp-os "$AI" > "$TMP/out5.log" 2>&1; then
  cat "$TMP/out5.log" >&2
  fail "make-android-image failed with --no-inject"
fi
simg2img "$TMP/out5/aosp-os-system.img" "$TMP/from-sparse5.raw"
img_has "$TMP/from-sparse5.raw" /system/opt/overpulse-os/boot-hook.sh || fail "AOSP boot hook missing"
validate_img_rc "$TMP/from-sparse5.raw" /system/etc/init/overpulse.rc
img_has "$TMP/from-sparse5.raw" /opt/overpulse-os/boot-hook.sh && fail "--no-inject still injected files"
ok "--no-inject keeps the AOSP-built system image layout"

# --- Test 6: non-ARM64 image is rejected by the AndVM check -----------
BADABI="$TMP/arm32.raw.img"
new_img "$BADABI"
img_mkdirs "$BADABI" /system/etc/init
img_mkdirs "$BADABI" /system/bin
img_write "$BADABI" /system/build.prop "$(printf 'ro.build.id=TESTARM32\nro.build.version.sdk=34\nro.product.cpu.abi=armeabi-v7a\nro.product.cpu.abilist=armeabi-v7a,armeabi')"
if bash "$MAKE" --no-vbmeta --out-dir "$TMP/out6" --name bad-abi "$BADABI" > "$TMP/out6.log" 2>&1; then
  fail "non-ARM64 image was accepted"
fi
grep -q 'not arm64-v8a' "$TMP/out6.log" || fail "unclear non-ARM64 error: $(cat "$TMP/out6.log")"
[ ! -e "$TMP/out6/bad-abi-system.img" ] || fail "output was written for a non-ARM64 image"
ok "non-ARM64 image is rejected by the AndVM check"

echo "result: 6 passed, 0 failed"
