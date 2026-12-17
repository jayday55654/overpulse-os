#!/usr/bin/env bash
# Check an Android phone over adb before flashing Overpulse OS.
# Usage: bash tools/device-check.sh [--out report.txt]
# Needs Android platform-tools (adb) on the PC and USB debugging on the phone.
set -u

OUT=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --out) [ "$#" -ge 2 ] || { echo "device-check: --out needs a file name" >&2; exit 2; }; OUT="$2"; shift 2 ;;
    -h|--help) echo "usage: bash tools/device-check.sh [--out report.txt]"; exit 0 ;;
    *) echo "device-check: unknown option: $1" >&2; exit 2 ;;
  esac
done

command -v adb >/dev/null 2>&1 || { echo "device-check: adb not found. Install Android platform-tools." >&2; exit 1; }
[ "$(adb get-state 2>/dev/null || true)" = "device" ] || {
  echo "device-check: no ready device over adb. Enable USB debugging and accept the RSA prompt." >&2
  exit 1
}

FAILS=0
WARNS=0
if [ -n "$OUT" ]; then
  : > "$OUT" || { echo "device-check: cannot write $OUT" >&2; exit 1; }
fi
report() { printf '%s\n' "$*"; if [ -n "$OUT" ]; then printf '%s\n' "$*" >> "$OUT"; fi; }
pass() { report "PASS  $*"; }
warn() { report "WARN  $*"; WARNS=$((WARNS + 1)); }
fail() { report "FAIL  $*"; FAILS=$((FAILS + 1)); }
info() { report "INFO  $*"; }
g() { adb shell getprop "$1" 2>/dev/null | tr -d '\r' | head -n 1; }
shc() { adb shell "$1" 2>/dev/null | tr -d '\r'; }

report "Overpulse OS device check - $(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || echo now)"
MODEL="$(g ro.product.manufacturer) $(g ro.product.model)"
SDK="$(g ro.build.version.sdk)"
REL="$(g ro.build.version.release)"
BUILD_ID="$(g ro.build.id)"
ABI="$(g ro.product.cpu.abi)"
ABILIST="$(g ro.product.cpu.abilist)"
TREBLE="$(g ro.treble.enabled)"
LOCKED="$(g ro.boot.flash.locked)"
VSTATE="$(g ro.boot.vbmeta.device_state)"
AB="$(g ro.build.ab_update)"
SLOT="$(g ro.boot.slot_suffix)"
DYN="$(g ro.boot.dynamic_partitions)"
BYNAME="$(shc 'ls /dev/block/by-name 2>/dev/null | tr "\n" " "')"
if [ -z "$BYNAME" ]; then
  BYNAME="$(shc 'ls /dev/block/bootdevice/by-name 2>/dev/null | tr "\n" " "')"
fi
MEM_KB="$(shc "awk '/MemTotal:/ {print \$2; exit}' /proc/meminfo")"
DATA_KB="$(shc 'df -k /data 2>/dev/null | awk "NR==2 {print \$4}"')"
SELINUX="$(shc getenforce)"

report ""
report "Device"
[ -n "${MODEL// /}" ] || MODEL="unknown"
report "  model:        $MODEL"
report "  build id:     ${BUILD_ID:-unknown}"
report "  Android:      ${REL:-unknown} (API ${SDK:-unknown})"
report "  ABI:          ${ABI:-unknown} [${ABILIST:-unknown}]"
report "  Treble:       ${TREBLE:-unknown}"
report "  A/B update:   ${AB:-unknown}  slot: ${SLOT:-none}"
report "  dynamic:      ${DYN:-unknown}"
report "  bootloader:   locked=${LOCKED:-unknown} vbmeta=${VSTATE:-unknown}"
report "  SELinux:      ${SELINUX:-unknown}"
report "  RAM:          ${MEM_KB:-unknown} kB"
report "  free /data:   ${DATA_KB:-unknown} kB"
report "  partitions:   ${BYNAME:-unknown}"
report ""
report "Checks"

case "$ABI" in
  arm64-v8a) pass "64-bit ARM CPU (arm64-v8a)" ;;
  *) fail "CPU ABI is '${ABI:-unknown}', not arm64-v8a. Overpulse OS images need arm64-v8a." ;;
esac

case "$SDK" in
  ''|*[!0-9]*) fail "cannot read the Android API level (ro.build.version.sdk='${SDK:-}')" ;;
  *)
    if [ "$SDK" -ge 28 ]; then
      pass "Android API $SDK (Android 9 or newer)"
    elif [ "$SDK" -ge 26 ]; then
      warn "Android API $SDK (Android 8.x) is older than Android 9. A custom system image may not boot; user-space Termux mode is safer."
    else
      fail "Android API $SDK is too old. Overpulse OS needs Android 8.0 (API 26) or newer."
    fi
    ;;
esac

if [ "$TREBLE" = "true" ]; then
  pass "Project Treble is enabled"
else
  warn "Treble is not reported as enabled. A GSI/system image may not boot; use user-space Termux mode on this phone."
fi

case "$LOCKED" in
  0) pass "Bootloader reports unlocked (ro.boot.flash.locked=0)" ;;
  1) warn "Bootloader is locked. Unlock it before flashing, or use user-space Termux mode." ;;
  *)
    if [ "$VSTATE" = "unlocked" ]; then
      pass "Bootloader reports unlocked (vbmeta.device_state=unlocked)"
    else
      warn "Bootloader lock state is unknown ('${LOCKED:-}'/'${VSTATE:-}'). Check it before flashing."
    fi
    ;;
esac

case "$AB" in
  true) pass "A/B device (slot ${SLOT:-unknown}). Follow your device guide for the active slot." ;;
  false) info "Not an A/B device (single slot)." ;;
  *) info "A/B flag is '${AB:-unknown}'." ;;
esac

case "$DYN:$BYNAME" in
  true:*|*:super*)
    pass "Dynamic partitions present (super). Flash system from fastbootd: fastboot reboot fastboot"
    ;;
  *) info "Dynamic partitions not detected. Old devices flash system from the bootloader." ;;
esac

case "$BYNAME" in
  *vbmeta*) info "vbmeta partition present. Use the vbmeta.img in the bundle if the bootloader rejects verification." ;;
  *) info "No vbmeta partition name seen; some devices use other names or have no AVB." ;;
esac

if [ -n "$MEM_KB" ] && [ "$MEM_KB" -lt 2097152 ] 2>/dev/null; then
  warn "Less than 2 GB RAM detected (${MEM_KB} kB)."
fi
if [ -n "$DATA_KB" ] && [ "$DATA_KB" -lt 2097152 ] 2>/dev/null; then
  warn "Less than 2 GB free in /data (${DATA_KB} kB). Free space before you flash."
fi

report ""
report "Summary: $FAILS fail, $WARNS warning(s)"
if [ "$FAILS" -gt 0 ]; then
  report "Result: NOT READY for a system image flash. Fix the FAIL lines above."
  exit 1
fi
if [ "$WARNS" -gt 0 ]; then
  report "Result: READY TO TRY, but read the WARN lines first."
else
  report "Result: checks passed. Read docs/FLASHING.md before you flash."
fi
if [ -n "$OUT" ]; then report "Report saved to $OUT"; fi
