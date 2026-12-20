#!/usr/bin/env bash
# Test tools/inject-launcher-apk.sh on tiny ext4 Android images.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
ok() { printf 'ok    %s\n' "$*"; }
for t in mkfs.ext4 debugfs e2fsck truncate; do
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

printf 'PK\003\004fake-overpulse-launcher-apk' > "$TMP/fake-launcher.apk"
FAKE_APK="$TMP/fake-launcher.apk"
expect_has() { img_has "$1" "$2" || fail "$2 missing in $(basename "$1")"; }

# --- Test 1: legacy system.img layout --------------------------------
IMG1="$TMP/legacy.img"
new_img "$IMG1"
img_mkdirs "$IMG1" /etc/init
img_mkdirs "$IMG1" /system_ext/priv-app/Launcher3QuickStep/oat/arm64
img_write "$IMG1" /build.prop "ro.build.id=TEST"
img_write "$IMG1" /system_ext/priv-app/Launcher3QuickStep/Launcher3QuickStep.apk "stock"
img_write "$IMG1" /system_ext/priv-app/Launcher3QuickStep/oat/arm64/Launcher3QuickStep.odex "stock"
bash "$HERE/inject-launcher-apk.sh" "$IMG1" "$FAKE_APK" > "$TMP/legacy.out" 2>&1 \
  || fail "legacy launcher injection failed: $(cat "$TMP/legacy.out")"
expect_has "$IMG1" /priv-app/OverpulseLauncher/OverpulseLauncher.apk
debugfs -R "stat /priv-app/OverpulseLauncher/OverpulseLauncher.apk" "$IMG1" 2>/dev/null \
  | grep -q 'Mode: *0644' || fail "legacy launcher APK mode is not 0644"
debugfs -R "ea_list /priv-app/OverpulseLauncher" "$IMG1" 2>/dev/null \
  | grep -q 'security.selinux.*system_file' || fail "legacy launcher directory is unlabeled"
debugfs -R "ea_list /priv-app/OverpulseLauncher/OverpulseLauncher.apk" "$IMG1" 2>/dev/null \
  | grep -q 'security.selinux.*system_file' || fail "legacy launcher APK is unlabeled"
debugfs -R "cat /priv-app/OverpulseLauncher/OverpulseLauncher.apk" "$IMG1" 2>/dev/null \
  | cmp -s - "$FAKE_APK" || fail "legacy launcher APK content changed"
img_has "$IMG1" /system_ext/priv-app/Launcher3QuickStep && fail "legacy stock launcher still present"
e2fsck -fn "$IMG1" >/dev/null 2>&1 || fail "legacy image fsck failed"
ok "legacy layout: launcher injected, stock Launcher3 removed, fsck clean"

# --- Test 2: system-as-root GSI layout -------------------------------
IMG2="$TMP/sar.img"
new_img "$IMG2"
img_mkdirs "$IMG2" /system/etc/init
img_mkdirs "$IMG2" /system/system_ext/priv-app/Launcher3QuickStep/oat/arm64
img_write "$IMG2" /system/build.prop "ro.build.id=TESTGSI"
img_write "$IMG2" /system/system_ext/priv-app/Launcher3QuickStep/Launcher3QuickStep.apk "stock"
img_write "$IMG2" /system/system_ext/priv-app/Launcher3QuickStep/oat/arm64/Launcher3QuickStep.odex "stock"
bash "$HERE/inject-launcher-apk.sh" "$IMG2" "$FAKE_APK" > "$TMP/sar.out" 2>&1 \
  || fail "system-as-root launcher injection failed: $(cat "$TMP/sar.out")"
expect_has "$IMG2" /system/priv-app/OverpulseLauncher/OverpulseLauncher.apk
debugfs -R "stat /system/priv-app/OverpulseLauncher/OverpulseLauncher.apk" "$IMG2" 2>/dev/null \
  | grep -q 'Mode: *0644' || fail "system-as-root launcher APK mode is not 0644"
debugfs -R "ea_list /system/priv-app/OverpulseLauncher" "$IMG2" 2>/dev/null \
  | grep -q 'security.selinux.*system_file' || fail "system-as-root launcher directory is unlabeled"
debugfs -R "ea_list /system/priv-app/OverpulseLauncher/OverpulseLauncher.apk" "$IMG2" 2>/dev/null \
  | grep -q 'security.selinux.*system_file' || fail "system-as-root launcher APK is unlabeled"
debugfs -R "cat /system/priv-app/OverpulseLauncher/OverpulseLauncher.apk" "$IMG2" 2>/dev/null \
  | cmp -s - "$FAKE_APK" || fail "system-as-root launcher APK content changed"
img_has "$IMG2" /system/system_ext/priv-app/Launcher3QuickStep \
  && fail "system-as-root stock launcher still present"
img_has "$IMG2" /system/system_ext/priv-app/Launcher3QuickStep/oat/arm64/Launcher3QuickStep.odex \
  && fail "system-as-root stock launcher odex still present"
e2fsck -fn "$IMG2" >/dev/null 2>&1 || fail "system-as-root image fsck failed"
ok "system-as-root GSI: launcher injected, stock Launcher3 removed, fsck clean"

# --- Test 3: bad APK and non-Android image are rejected --------------
BAD="$TMP/not-an-apk"
printf 'not a zip\n' > "$BAD"
if bash "$HERE/inject-launcher-apk.sh" "$IMG2" "$BAD" > "$TMP/bad-apk.out" 2>&1; then
  fail "non-APK launcher file was accepted"
fi
grep -q 'not a zip/APK' "$TMP/bad-apk.out" || fail "unclear bad APK error"
LIN="$TMP/linux.img"
new_img "$LIN"
img_mkdirs "$LIN" /etc
img_write "$LIN" /etc/os-release "NAME=TinyLinux"
if bash "$HERE/inject-launcher-apk.sh" "$LIN" "$FAKE_APK" > "$TMP/linux.out" 2>&1; then
  fail "non-Android image was accepted"
fi
grep -q 'not an Android system image' "$TMP/linux.out" || fail "unclear non-Android error"
ok "non-APK and non-Android inputs are rejected"

echo "result: 3 passed, 0 failed"
