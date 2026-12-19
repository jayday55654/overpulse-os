#!/usr/bin/env bash
# Overpulse OS pre-flight check.
#
# Default: run it ON THE PHONE (Termux or Android shell). It needs no root, no
# USB cable and no PC. It only reads facts and prints PASS/WARN/FAIL with the
# exact next step.
#
# Optional: --adb runs the same checks from a PC over adb (for flashing).
#
# Usage:
#   bash tools/device-check.sh [--out report.txt]
#   bash tools/device-check.sh --adb [--out report.txt]
set -u

MODE=local
OUT=""
usage() {
  cat <<'EOF'
usage:
  bash tools/device-check.sh [--out report.txt]        check this phone (no root, no PC)
  bash tools/device-check.sh --adb [--out report.txt]  check a phone from a PC over adb

options:
  --phone, --local   check the phone you are using (default)
  --adb              use adb from a PC (needs USB debugging; for flashing)
  --out FILE         also save the report to FILE
  -h, --help         show this help

Phone-only setup guide: docs/PHONE-ONLY.md
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --adb) MODE=adb; shift ;;
    --phone|--local) MODE=local; shift ;;
    --out) [ "$#" -ge 2 ] || { echo "device-check: --out needs a file name" >&2; exit 2; }; OUT="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "device-check: unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

if [ -n "$OUT" ]; then
  : > "$OUT" || { echo "device-check: cannot write $OUT" >&2; exit 1; }
fi

FAILS=0
WARNS=0
report() { printf '%s\n' "$*"; if [ -n "$OUT" ]; then printf '%s\n' "$*" >> "$OUT"; fi; }
pass() { report "PASS  $*"; }
warn() { report "WARN  $*"; WARNS=$((WARNS + 1)); }
fail() { report "FAIL  $*"; FAILS=$((FAILS + 1)); }
info() { report "INFO  $*"; }
step() { report "      next: $*"; }

if [ "$MODE" = adb ]; then
  command -v adb >/dev/null 2>&1 || {
    echo "device-check: adb not found. On a PC, install Android platform-tools (adb)." >&2
    echo "On the phone with no PC, run without --adb: bash tools/device-check.sh" >&2
    exit 1
  }
  [ "$(adb get-state 2>/dev/null || true)" = "device" ] || {
    echo "device-check: no ready device over adb. Connect the USB cable, enable USB debugging, and accept the RSA prompt." >&2
    echo "On the phone with no PC, run without --adb: bash tools/device-check.sh" >&2
    exit 1
  }
  g() { adb shell getprop "$1" 2>/dev/null | tr -d '\r' | head -n 1; }
  shc() { adb shell "$1" 2>/dev/null | tr -d '\r'; }
  DF_TARGET=/data
  DF_LABEL=/data
else
  GETPROP=""
  if command -v getprop >/dev/null 2>&1; then GETPROP="$(command -v getprop)"
  elif [ -x /system/bin/getprop ]; then GETPROP=/system/bin/getprop; fi
  if [ -z "$GETPROP" ]; then
    report "Overpulse OS phone check"
    report ""
    fail "Cannot read Android properties (getprop not found). This does not look like an Android phone shell."
    step "Run this inside Termux on the phone. Install Termux from F-Droid or GitHub, open it, go to the repo folder and run: bash tools/device-check.sh"
    report ""
    report "Result: NOT READY."
    if [ -n "$OUT" ]; then report "Report saved to $OUT"; fi
    exit 1
  fi
  g() { "$GETPROP" "$1" 2>/dev/null | tr -d '\r' | head -n 1; }
  shc() { bash -c "$1" 2>/dev/null | tr -d '\r'; }
  DF_TARGET="${HOME:-/data/local/tmp}"
  DF_LABEL="$DF_TARGET"
fi

report "Overpulse OS phone check ($MODE mode) - $(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || echo now)"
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
DATA_KB="$(shc "df -k $DF_TARGET 2>/dev/null | awk 'NR==2 {print \$4}'")"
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
report "  free $DF_LABEL: ${DATA_KB:-unknown} kB"
report "  partitions:   ${BYNAME:-not readable (normal without root)}"
report ""
report "Checks"

# --- Phone-mode checks: terminal, tools, permissions ----------------------
if [ "$MODE" = local ]; then
  report ""
  report "Phone terminal (phone-only setup)"
  IN_TERMUX=0
  case "${PREFIX:-}" in *com.termux*) IN_TERMUX=1 ;; esac
  if [ -n "${TERMUX_VERSION:-}" ] || [ -d /data/data/com.termux ]; then IN_TERMUX=1; fi
  if [ "$IN_TERMUX" = 1 ]; then
    pass "Termux detected (PREFIX=${PREFIX:-unknown})"
  else
    warn "This is not a Termux session."
    step "Phone-only setup uses Termux. Install Termux from F-Droid or GitHub, open it, go to the repo folder, then run: bash tools/device-check.sh"
  fi

  if [ "$(id -u 2>/dev/null || echo 1)" = 0 ]; then
    info "Running as root. Phone-only mode does not need root."
  else
    pass "No root in use (phone-only mode does not need root)"
  fi

  if [ -n "${HOME:-}" ] && [ -w "$HOME" ]; then
    pass "Home folder is writable: $HOME"
  else
    fail "Home folder is not writable (HOME='${HOME:-}')."
    step "Open Termux (not a read-only file manager) and run this check again from the repo folder."
  fi

  for spec in \
    "bash|pkg install -y bash|bash shell" \
    "python3|pkg install -y python|Python 3 for the Hub UI" \
    "tmux|pkg install -y tmux|tmux for the background worker" \
    "curl|pkg install -y curl|curl for downloads and updates" \
    "sha256sum|pkg install -y coreutils|sha256sum for file checks" \
    "unzip|pkg install -y unzip|unzip to unpack the repo zip" \
    "git|pkg install -y git|git to update the repo"; do
    name="${spec%%|*}"
    rest="${spec#*|}"
    cmd="${rest%%|*}"
    why="${rest#*|}"
    if command -v "$name" >/dev/null 2>&1; then
      pass "$why: $name found"
    else
      warn "$why: $name is missing."
      step "In Termux run: $cmd"
    fi
  done

  info "Battery limit: Android can stop background work. Open Settings > Apps > Termux > Battery and choose Unrestricted."
  info "Storage limit (Android 11+): Termux can read Downloads only after you run: termux-setup-storage"
fi

# --- Hardware and Android limits ------------------------------------------
case "$ABI" in
  arm64-v8a) pass "64-bit ARM CPU (arm64-v8a)" ;;
  *)
    fail "CPU ABI is '${ABI:-unknown}', not arm64-v8a. Overpulse OS needs a 64-bit ARM phone."
    step "Use a 64-bit ARM Android phone. This phone cannot run Overpulse OS."
    ;;
esac

case "$SDK" in
  ''|*[!0-9]*)
    fail "Cannot read the Android API level (ro.build.version.sdk='${SDK:-}')."
    step "Run the check on the phone in Termux: bash tools/device-check.sh"
    ;;
  *)
    if [ "$SDK" -ge 28 ]; then
      pass "Android API $SDK (Android 9 or newer)"
    elif [ "$SDK" -ge 26 ]; then
      warn "Android API $SDK (Android 8.x) is older than Android 9."
      step "User-space mode may work. If a command fails, update Android if an update exists, or use a newer phone."
    else
      fail "Android API $SDK is too old. Overpulse OS needs Android 8.0 (API 26) or newer."
      step "This phone cannot run Overpulse OS. Use a phone with Android 8.0 or newer."
    fi
    ;;
esac

if [ "$TREBLE" = true ]; then
  info "Project Treble is enabled (needed only to flash a system image; phone-only mode does not need it)."
else
  info "Project Treble is not enabled. Phone-only mode still works. Flashing a system image is not supported on this phone."
fi

case "$LOCKED" in
  0) info "Bootloader is unlocked. Flashing a system image still needs a PC with fastboot (not a phone-only step)." ;;
  1) info "Bootloader is locked. This is normal for phone-only mode; it does not need an unlocked bootloader." ;;
  *)
    if [ "$VSTATE" = unlocked ]; then
      info "Bootloader is unlocked. Flashing a system image still needs a PC with fastboot (not a phone-only step)."
    else
      info "Bootloader lock state is not readable ('${LOCKED:-}'/'${VSTATE:-}'). Phone-only mode does not need this state."
    fi
    ;;
esac

case "$AB" in
  true) info "A/B device (slot ${SLOT:-unknown}). This matters only when flashing a system image." ;;
  false) info "Not an A/B device (single slot)." ;;
  *) info "A/B flag is '${AB:-unknown}'." ;;
esac

case "$DYN:$BYNAME" in
  true:*|*:super*) info "Dynamic partitions present (super). This matters only when flashing a system image." ;;
  *) info "Dynamic partitions not detected (or not readable without root). This matters only when flashing." ;;
esac

if [ -n "$MEM_KB" ] && [ "$MEM_KB" -lt 1800000 ] 2>/dev/null; then
  warn "Less than 2 GB RAM detected (${MEM_KB} kB)."
  step "Close other apps. Use a phone with at least 2 GB RAM; 4 GB or more is better."
elif [ -n "$MEM_KB" ] && [ "$MEM_KB" -ge 1800000 ] 2>/dev/null; then
  pass "RAM: ${MEM_KB} kB (at least 2 GB)"
fi

if [ -n "$DATA_KB" ] && [ "$DATA_KB" -lt 1048576 ] 2>/dev/null; then
  warn "Less than 1 GB free in $DF_LABEL (${DATA_KB} kB)."
  step "Free at least 1 GB of phone storage. Move photos and videos to an SD card or the cloud, then run this check again."
elif [ -n "$DATA_KB" ] && [ "$DATA_KB" -ge 1048576 ] 2>/dev/null; then
  pass "Free storage in $DF_LABEL: ${DATA_KB} kB (at least 1 GB)"
fi

if [ "$MODE" = local ] && [ -n "${SELINUX:-}" ]; then
  info "SELinux is $SELINUX (normal). Phone-only mode does not change SELinux and does not need root."
fi

report ""
report "Summary: $FAILS fail, $WARNS warning(s)"
if [ "$FAILS" -gt 0 ]; then
  report "Result: NOT READY. Fix each FAIL line above, then run this check again."
  if [ -n "$OUT" ]; then report "Report saved to $OUT"; fi
  exit 1
fi
if [ "$WARNS" -gt 0 ]; then
  report "Result: READY, WITH WARNINGS. Follow the 'next:' lines above before you install."
else
  report "Result: READY."
fi
if [ "$MODE" = adb ]; then
  report "Flash guide: docs/FLASHING.md. For a phone with no PC, see docs/PHONE-ONLY.md."
else
  report "Next step: in Termux, in the repo folder, run: bash install.sh"
  report "Full bundle (Hub UI and launcher): bash overpulse-all-in.sh"
  report "Guide: docs/PHONE-ONLY.md (backup, safe exit, recovery)"
fi
if [ -n "$OUT" ]; then report "Report saved to $OUT"; fi
