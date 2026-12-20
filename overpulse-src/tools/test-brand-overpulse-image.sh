#!/usr/bin/env bash
# Test tools/brand-overpulse-image.sh on tiny ext4 Android images.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
ok() { printf 'ok    %s\n' "$*"; }
for t in mkfs.ext4 debugfs e2fsck truncate blkid; do
  command -v "$t" >/dev/null 2>&1 || fail "missing tool: $t"
done

new_img() { truncate -s 16M "$1"; mkfs.ext4 -q -F "$1"; }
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
check_props() {
  local img="$1" path="$2" props="$TMP/props"
  debugfs -R "cat $path" "$img" 2>/dev/null > "$props" || fail "read $path"
  grep -qxF 'ro.product.brand=OVERPULSE' "$props" || fail "brand missing"
  grep -qxF 'ro.product.system.brand=OVERPULSE' "$props" || fail "system brand missing"
  grep -qxF 'ro.product.model=OVERPULSE Gaming OS v2.6' "$props" || fail "model missing"
  grep -qxF 'ro.product.system.model=OVERPULSE Gaming OS v2.6' "$props" || fail "system model missing"
  grep -qxF 'ro.build.display.id=OVERPULSE_OS_2.6_A18_ARM64' "$props" || fail "display id missing"
  grep -qxF 'ro.build.description=OVERPULSE Gaming OS v2.6 Android 18 Beta ARM64' "$props" || fail "description missing"
  grep -qxF 'ro.overpulse.version=2.6' "$props" || fail "version missing"
  grep -qxF 'ro.overpulse.base=Android 18 Beta ARM64 GSI' "$props" || fail "base missing"
  grep -qxF 'ro.overpulse.edition=GAMING OS' "$props" || fail "edition missing"
  grep -qxF 'ro.overpulse.device=overpulse_arm64' "$props" || fail "device missing"
  grep -qxF 'ro.build.fingerprint=google/treble_arm64_bvS/tdgsi_arm64_ab:16/BP2A/250617:userdebug/test-keys' "$props" \
    || fail "fingerprint changed"
  grep -qxF 'ro.build.product=tdgsi_arm64_ab' "$props" || fail "build product changed"
  [ "$(grep -c '^ro.product.brand=' "$props")" = 1 ] || fail "duplicate brand key"
}

# Legacy layout: /build.prop at image root.
IMG1="$TMP/legacy.img"
new_img "$IMG1"
img_mkdirs "$IMG1" /etc/init
img_write "$IMG1" /build.prop "ro.product.system.brand=google
ro.product.system.model=mainline
ro.build.display.id=treble_arm64_bvS-userdebug 16
ro.build.description=treble_arm64_bvS-userdebug 16
ro.build.fingerprint=google/treble_arm64_bvS/tdgsi_arm64_ab:16/BP2A/250617:userdebug/test-keys
ro.build.product=tdgsi_arm64_ab"
bash "$HERE/brand-overpulse-image.sh" "$IMG1" >/dev/null || fail "legacy branding failed"
check_props "$IMG1" /build.prop
debugfs -R "stat /build.prop" "$IMG1" 2>/dev/null | grep -q 'Mode: *0600' \
  || fail "legacy build.prop mode is not 0600"
debugfs -R "ea_list /build.prop" "$IMG1" 2>/dev/null | grep -q 'security.selinux.*system_file' \
  || fail "legacy build.prop lost its SELinux system_file label"
e2fsck -fn "$IMG1" >/dev/null 2>&1 || fail "legacy image fsck failed"
ok "legacy layout: OVERPULSE identity applied, GSI props kept, fsck clean"

# System-as-root GSI layout: /system/build.prop.
IMG2="$TMP/sar.img"
new_img "$IMG2"
img_mkdirs "$IMG2" /system/etc/init
img_write "$IMG2" /system/build.prop "ro.product.system.brand=google
ro.product.system.device=generic
ro.product.system.manufacturer=Android
ro.product.system.model=mainline
ro.product.system.name=mainline
ro.build.display.id=treble_arm64_bvS-userdebug 16 BP2A.250605.031.A3 250617 test-keys
ro.build.description=treble_arm64_bvS-userdebug 16 BP2A.250605.031.A3 250617 test-keys
ro.build.fingerprint=google/treble_arm64_bvS/tdgsi_arm64_ab:16/BP2A/250617:userdebug/test-keys
ro.build.product=tdgsi_arm64_ab"
bash "$HERE/brand-overpulse-image.sh" "$IMG2" >/dev/null || fail "system-as-root branding failed"
check_props "$IMG2" /system/build.prop
grep -qxF 'ro.product.system.device=generic' "$TMP/props" || fail "system device changed"
debugfs -R "stat /system/build.prop" "$IMG2" 2>/dev/null | grep -q 'Mode: *0600' \
  || fail "system-as-root build.prop mode is not 0600"
debugfs -R "ea_list /system/build.prop" "$IMG2" 2>/dev/null | grep -q 'security.selinux.*system_file' \
  || fail "system-as-root build.prop lost its SELinux system_file label"
e2fsck -fn "$IMG2" >/dev/null 2>&1 || fail "system-as-root image fsck failed"
ok "system-as-root layout: OVERPULSE identity applied, GSI device kept, fsck clean"

# Non-Android ext4 image is skipped safely.
IMG3="$TMP/linux.img"
new_img "$IMG3"
img_mkdirs "$IMG3" /etc
bash "$HERE/brand-overpulse-image.sh" "$IMG3" > "$TMP/linux.out" 2>&1 \
  || fail "non-Android image should be skipped"
grep -q 'skipping' "$TMP/linux.out" || fail "non-Android skip message missing"
ok "non-Android image skipped safely"

echo "result: 3 passed, 0 failed"
