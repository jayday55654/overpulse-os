#!/usr/bin/env bash
# Self-test for tools/check-andvm-image.sh using tiny raw ext4 images.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK="$HERE/check-andvm-image.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

for t in mkfs.ext4 debugfs blkid truncate od; do
  command -v "$t" >/dev/null 2>&1 || { echo "FAIL: missing tool: $t" >&2; exit 1; }
done

PASSED=0
FAILED=0
pass() { PASSED=$((PASSED + 1)); printf 'ok    %s\n' "$1"; }
fail() { FAILED=$((FAILED + 1)); printf 'FAIL  %s\n' "$1" >&2; }

new_img() { truncate -s 16M "$1"; mkfs.ext4 -q -F "$1"; }
img_has() { debugfs -R "stat $2" "$1" 2>/dev/null | grep -q '^Inode:'; }
img_mkdirs() {
  local img="$1" path="$2" cur="" part
  local IFS=/
  for part in ${path#/}; do
    cur="$cur/$part"
    if ! img_has "$img" "$cur"; then
      debugfs -w -R "mkdir $cur" "$img" >/dev/null 2>&1 || return 1
    fi
  done
}
img_write() {
  local img="$1" dest="$2" text="$3" src="$TMP/write-src"
  printf '%s\n' "$text" > "$src"
  debugfs -w -R "write $src $dest" "$img" >/dev/null 2>&1
}
SELINUX_VALUE="$TMP/selinux_system_file"
printf 'u:object_r:system_file:s0\0' > "$SELINUX_VALUE"
SELINUX_SHELL_EXEC="$TMP/selinux_shell_exec"
printf 'u:object_r:shell_exec:s0\0' > "$SELINUX_SHELL_EXEC"
label_file() {
  debugfs -w -R "ea_set -f $SELINUX_VALUE $2 security.selinux" "$1" >/dev/null 2>&1
}
label_file_shell_exec() {
  debugfs -w -R "ea_set -f $SELINUX_SHELL_EXEC $2 security.selinux" "$1" >/dev/null 2>&1
}

fixture() {
  local img="$1" sdk="$2" abi="$3" rc="${4:-yes}"
  new_img "$img"
  img_mkdirs "$img" /system/etc/init
  img_mkdirs "$img" /system/opt/overpulse-os
  img_mkdirs "$img" /system/bin
  img_write "$img" /system/build.prop \
    "$(printf 'ro.build.id=TESTGSI\nro.build.version.sdk=%s\nro.product.cpu.abi=%s\nro.product.cpu.abilist=%s,armeabi-v7a,armeabi\n' "$sdk" "$abi" "$abi")"
  label_file "$img" /system/build.prop
  img_write "$img" /system/bin/sh "#!/system/bin/sh"
  label_file_shell_exec "$img" /system/bin/sh
  case "$rc" in
    yes)
      img_write "$img" /system/etc/init/overpulse.rc "service overpulse /system/bin/sh /system/opt/overpulse-os/boot-hook.sh
    class late_start
    user root
    group root
    oneshot
    disabled
    seclabel u:r:shell:s0
    setenv OVERPULSE_ANDROID 1

on property:sys.boot_completed=1
    start overpulse"
      ;;
    badsetenv)
      img_write "$img" /system/etc/init/overpulse.rc "setenv OVERPULSE_ANDROID 1
service overpulse /system/bin/sh /system/opt/overpulse-os/boot-hook.sh
    class late_start
    disabled
    seclabel u:r:shell:s0

on property:sys.boot_completed=1
    start overpulse"
      ;;
    noselabel)
      img_write "$img" /system/etc/init/overpulse.rc "service overpulse /system/bin/sh /system/opt/overpulse-os/boot-hook.sh
    class late_start
    disabled

on property:sys.boot_completed=1
    start overpulse"
      ;;
    no) ;;
    *) echo "bad fixture rc mode: $rc" >&2; exit 2 ;;
  esac
  if [ "$rc" != no ]; then
    img_write "$img" /system/opt/overpulse-os/boot-hook.sh "#!/system/bin/sh"
    label_file "$img" /system/etc/init/overpulse.rc
    label_file "$img" /system/opt/overpulse-os/boot-hook.sh
  fi
}

run_check() {
  local desc="$1" expect="$2" image="$3"
  set +e
  bash "$CHECK" "$image" > "$TMP/out" 2>&1
  local rc=$?
  set -e
  if [ "$expect" = ok ] && [ "$rc" -eq 0 ]; then
    pass "$desc"
  elif [ "$expect" = fail ] && [ "$rc" -ne 0 ]; then
    pass "$desc"
  else
    fail "$desc (exit $rc, expected $expect)"
    sed -n '1,12p' "$TMP/out" >&2
  fi
}

GOOD="$TMP/arm64-sdk34.img"
fixture "$GOOD" 34 arm64-v8a yes
run_check "accepts ARM64 Android 14 Overpulse image" ok "$GOOD"
grep -qF 'PASS: AndVM-compatible Overpulse OS image' "$TMP/out" \
  && grep -qF 'ABI: ro.product.cpu.abi=arm64-v8a' "$TMP/out" \
  && grep -qF 'Android SDK: 34' "$TMP/out" \
  && pass "PASS report lists ABI and Android SDK" \
  || fail "PASS report is missing ABI or SDK"

WRONG_ABI="$TMP/arm32-sdk34.img"
fixture "$WRONG_ABI" 34 armeabi-v7a yes
run_check "rejects a 32-bit Android image" fail "$WRONG_ABI"
grep -qF 'not arm64-v8a' "$TMP/out" && pass "32-bit error names arm64-v8a" \
  || fail "32-bit error is unclear"

OLD_SDK="$TMP/arm64-sdk28.img"
fixture "$OLD_SDK" 28 arm64-v8a yes
run_check "rejects Android 9 image outside AndVM range" fail "$OLD_SDK"
grep -qF 'needs Android 10-17' "$TMP/out" && pass "SDK range error names Android 10-17" \
  || fail "SDK range error is unclear"

NO_RC="$TMP/no-rc.img"
fixture "$NO_RC" 34 arm64-v8a no
run_check "rejects image without Overpulse init rc" fail "$NO_RC"
grep -qF 'missing OverPulse init rc' "$TMP/out" && pass "missing init rc error is clear" \
  || fail "missing init rc error is unclear"

BAD_ENV="$TMP/bad-setenv.img"
fixture "$BAD_ENV" 34 arm64-v8a badsetenv
run_check "rejects image with top-level setenv in init rc" fail "$BAD_ENV"
grep -qF 'failed init rc validation' "$TMP/out" && pass "top-level setenv error is clear" \
  || fail "top-level setenv error is unclear"

NO_SECLABEL="$TMP/no-seclabel.img"
fixture "$NO_SECLABEL" 34 arm64-v8a noselabel
run_check "rejects image with service missing seclabel" fail "$NO_SECLABEL"
grep -qF 'failed init rc validation' "$TMP/out" && pass "missing seclabel error is clear" \
  || fail "missing seclabel error is unclear"

UNLABELED="$TMP/unlabeled.img"
cp "$GOOD" "$UNLABELED"
debugfs -w -R "ea_rm /system/build.prop security.selinux" "$UNLABELED" >/dev/null 2>&1 \
  || { echo "FAIL: could not remove test xattr" >&2; exit 1; }
run_check "rejects image with unlabeled system files" fail "$UNLABELED"
grep -qF 'missing SELinux system_file label' "$TMP/out" && pass "unlabeled system file error is clear" \
  || fail "unlabeled system file error is unclear"

LINUX="$TMP/linux.img"
new_img "$LINUX"
img_mkdirs "$LINUX" /etc
img_write "$LINUX" /etc/os-release "NAME=TinyLinux"
run_check "rejects a Linux rootfs image" fail "$LINUX"
grep -qF 'not a standard Android system image' "$TMP/out" \
  && pass "Linux rootfs error is clear" \
  || fail "Linux rootfs error is unclear"

printf 'result: %d passed, %d failed\n' "$PASSED" "$FAILED"
[ "$FAILED" -eq 0 ]
