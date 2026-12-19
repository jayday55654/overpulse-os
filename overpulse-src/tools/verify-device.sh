#!/usr/bin/env bash
# Verify Overpulse OS on an Android phone.
#
# Default: run it ON THE PHONE (Termux, no root, no PC). If the phone runs a
# flashed Overpulse OS system image, it checks the init rc, boot hook, boot
# log, background worker heartbeat, graphics tier properties and SELinux. If
# the phone uses phone-only user-space mode, it checks the user-space files.
#
# Optional: --adb runs the checks from a PC over adb (for flashed images).
#
# Usage:
#   bash tools/verify-device.sh [--out report.txt]
#   bash tools/verify-device.sh --adb [--out report.txt]
set -u

MODE=local
OUT=""
usage() {
  cat <<'EOF'
usage:
  bash tools/verify-device.sh [--out report.txt]        verify this phone (no root, no PC)
  bash tools/verify-device.sh --adb [--out report.txt]  verify a phone from a PC over adb

options:
  --phone, --local   verify the phone you are using (default)
  --adb              use adb from a PC (needs USB debugging)
  --out FILE         also save the report to FILE
  -h, --help         show this help

Phone-only setup guide: docs/PHONE-ONLY.md
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --adb) MODE=adb; shift ;;
    --phone|--local) MODE=local; shift ;;
    --out) [ "$#" -ge 2 ] || { echo "verify-device: --out needs a file name" >&2; exit 2; }; OUT="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "verify-device: unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

if [ -n "$OUT" ]; then
  : > "$OUT" || { echo "verify-device: cannot write $OUT" >&2; exit 1; }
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
    echo "verify-device: adb not found. On a PC, install Android platform-tools (adb)." >&2
    echo "On the phone with no PC, run without --adb: bash tools/verify-device.sh" >&2
    exit 1
  }
  [ "$(adb get-state 2>/dev/null || true)" = "device" ] || {
    echo "verify-device: no ready device over adb. Wait for the phone to boot, connect the USB cable and enable USB debugging." >&2
    echo "On the phone with no PC, run without --adb: bash tools/verify-device.sh" >&2
    exit 1
  }
  g() { adb shell getprop "$1" 2>/dev/null | tr -d '\r' | head -n 1; }
  shc() { adb shell "$1" 2>/dev/null | tr -d '\r'; }
else
  GETPROP=""
  if command -v getprop >/dev/null 2>&1; then GETPROP="$(command -v getprop)"
  elif [ -x /system/bin/getprop ]; then GETPROP=/system/bin/getprop; fi
  if [ -z "$GETPROP" ]; then
    report "Overpulse OS phone verify"
    report ""
    fail "Cannot read Android properties (getprop not found). This does not look like an Android phone shell."
    step "Run this inside Termux on the phone: bash tools/verify-device.sh"
    report ""
    report "Result: FAILED."
    if [ -n "$OUT" ]; then report "Report saved to $OUT"; fi
    exit 1
  fi
  g() { "$GETPROP" "$1" 2>/dev/null | tr -d '\r' | head -n 1; }
  shc() { bash -c "$1" 2>/dev/null | tr -d '\r'; }
fi

exists_remote() { [ "$(shc "[ -e $1 ] && echo yes")" = "yes" ]; }

report "Overpulse OS phone verify ($MODE mode) - $(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || echo now)"
MODEL="$(g ro.product.manufacturer) $(g ro.product.model)"
[ -n "${MODEL// /}" ] || MODEL="unknown"
SDK="$(g ro.build.version.sdk)"
REL="$(g ro.build.version.release)"
SLOT="$(g ro.boot.slot_suffix)"
report "  model:   $MODEL"
report "  Android: ${REL:-unknown} (API ${SDK:-unknown})  slot: ${SLOT:-none}"
report ""
report "Checks"

BOOT="$(g sys.boot_completed)"
if [ "$BOOT" = "1" ]; then
  pass "Android boot completed"
else
  fail "Android has not finished booting (sys.boot_completed='${BOOT:-empty}')."
  step "Wait up to 15 minutes for the first boot. If Android never boots, restore stock firmware (docs/FLASHING.md)."
fi

RC_FOUND=""
for p in /system/etc/init/overpulse.rc /etc/init/overpulse.rc; do
  if exists_remote "$p"; then RC_FOUND="$p"; break; fi
done
HOOK_FOUND=""
for p in /system/opt/overpulse-os/boot-hook.sh /opt/overpulse-os/boot-hook.sh; do
  if exists_remote "$p"; then HOOK_FOUND="$p"; break; fi
done
HUB_FOUND=""
for p in /system/opt/overpulse-os/hub-ui/index.html /opt/overpulse-os/hub-ui/index.html; do
  if exists_remote "$p"; then HUB_FOUND="$p"; break; fi
done

SYSTEM_PRESENT=0
if [ -n "$RC_FOUND" ] || [ -n "$HOOK_FOUND" ] || [ -n "$HUB_FOUND" ]; then SYSTEM_PRESENT=1; fi

if [ "$SYSTEM_PRESENT" = 0 ]; then
  if [ "$MODE" = local ]; then
    info "No flashed Overpulse OS system files found. This looks like a phone-only (user-space) phone."
    step "Phone-only mode is checked below. For a flashed image, flash it first (docs/FLASHING.md)."
  else
    fail "Overpulse OS system files are missing (/system/etc/init/overpulse.rc, /system/opt/overpulse-os)."
    step "This phone does not run a flashed Overpulse OS image. For phone-only mode, see docs/PHONE-ONLY.md."
  fi
else
  if [ -n "$RC_FOUND" ]; then
    pass "init rc present: $RC_FOUND"
  else
    fail "init rc missing (/system/etc/init/overpulse.rc or /etc/init/overpulse.rc)."
    step "The flashed image is incomplete or you booted the stock system. Reboot to the slot you flashed, or flash again (docs/FLASHING.md)."
  fi
  if [ -n "$HOOK_FOUND" ]; then
    pass "boot hook present: $HOOK_FOUND"
  else
    fail "boot-hook.sh missing (/system/opt/overpulse-os or /opt/overpulse-os)."
    step "Flash the complete system image. Do not flash a partial system image."
  fi
  if [ -n "$HUB_FOUND" ]; then
    pass "hub UI files present: $HUB_FOUND"
  else
    fail "hub-ui/index.html missing."
    step "Flash the complete system image, or re-run: bash overpulse-auto-repair.sh"
  fi

  SVC="$(g init.svc.overpulse)"
  case "$SVC" in
    running) pass "init service overpulse is running" ;;
    stopped) info "init service overpulse: stopped (normal after a oneshot service exits)" ;;
    restarting|restarted)
      fail "init service overpulse is restarting ($SVC)."
      step "Restart the phone once. If it still fails, read dmesg from a PC (bash tools/verify-device.sh --adb) and check SELinux, or restore stock."
      ;;
    '')
      fail "init service overpulse is not registered. The init rc may not be loaded or SELinux blocks it."
      step "Restart the phone once. If it still fails, collect dmesg from a PC with adb and restore stock firmware if needed."
      ;;
    *) warn "init service overpulse state: $SVC."; step "Wait 30 seconds and run this check again." ;;
  esac
  TIER="$(g init.svc.overpulse-tier)"
  case "$TIER" in
    '') info "init service overpulse-tier is not registered (early-boot tier disabled or rc not loaded)" ;;
    stopped|running) info "init service overpulse-tier state: $TIER" ;;
    *) info "init service overpulse-tier state: $TIER" ;;
  esac

  BOOTLOG=""
  BOOTLOG_PATH=""
  for p in /data/local/tmp/overpulse-boot.log /root/overpulse-boot.log /tmp/overpulse-boot.log; do
    c="$(shc "cat $p 2>/dev/null")"
    if [ -n "$c" ]; then BOOTLOG="$c"; BOOTLOG_PATH="$p"; break; fi
  done
  if [ -n "$BOOTLOG_PATH" ]; then
    if printf '%s\n' "$BOOTLOG" | grep -q 'boot hook finished'; then
      pass "boot hook finished ($BOOTLOG_PATH)"
    else
      fail "boot hook did not finish in $BOOTLOG_PATH. Last log lines:"
      printf '%s\n' "$BOOTLOG" | tail -n 3 | while IFS= read -r line; do report "      $line"; done
      step "Restart the phone once. If it fails again, collect the full log from a PC with adb and restore stock firmware if needed."
    fi
    if printf '%s\n' "$BOOTLOG" | grep -q 'ERROR'; then
      err="$(printf '%s\n' "$BOOTLOG" | grep 'ERROR' | tail -n 1)"
      warn "boot log has ERROR: $err"
      step "Read the full boot log above and fix the cause before the next reboot."
    fi
  else
    fail "no boot log found in /data/local/tmp or /root."
    if [ "$MODE" = local ]; then
      step "On Android 10+ Termux may not read /data/local/tmp. Try from a PC: bash tools/verify-device.sh --adb, or restart the phone once."
    else
      step "On a userdebug image try 'adb root', then run this script again."
    fi
  fi

  WORKLOG=""
  for _ in 1 2 3 4 5; do
    w="$(shc "tail -n 40 /data/local/tmp/bgworker.log 2>/dev/null")"
    if [ -z "$w" ]; then w="$(shc "tail -n 40 /root/bgworker.log 2>/dev/null")"; fi
    if printf '%s\n' "$w" | grep -q 'Guarded background heartbeat'; then WORKLOG="$w"; break; fi
    sleep 1
  done
  if [ -n "$WORKLOG" ]; then
    pass "background worker wrote a heartbeat"
  else
    fail "background worker heartbeat missing (waited 5 s in /data/local/tmp/bgworker.log)."
    step "Wait 30 seconds and run this check again. If it still fails, restart the phone once and check the boot log."
  fi
fi

if [ "$MODE" = local ]; then
  report ""
  report "Phone-only (user-space) install"
  if [ -f "$HOME/aicore-android.sh" ]; then
    pass "user-space engine found: $HOME/aicore-android.sh"
  else
    info "user-space engine not found at $HOME/aicore-android.sh"
    step "For phone-only setup, run in the repo folder: bash install.sh"
  fi
  if [ -x "$HOME/bin/overpulse" ]; then
    pass "command found: $HOME/bin/overpulse"
  else
    info "overpulse command not found in $HOME/bin"
    step "Run: bash install.sh, then open a new Termux session or run: export PATH=\"\$HOME/bin:\$PATH\""
  fi
  if [ -f "$HOME/overpulse-worker/bgworker.sh" ]; then
    pass "background worker files found: $HOME/overpulse-worker/bgworker.sh"
  else
    info "background worker not installed (optional)."
    step "Install it with: bash start.sh (or the full bundle: bash overpulse-all-in.sh)"
  fi
  if [ -f "$HOME/overpulse-worker/hub-ui/server.py" ]; then
    pass "Hub UI files found: $HOME/overpulse-worker/hub-ui/server.py"
  else
    info "Hub UI not installed (optional)."
    step "Install it with: bash overpulse-all-in.sh"
  fi
  if [ -f "$HOME/bgworker.log" ] && grep -q 'Guarded background heartbeat' "$HOME/bgworker.log" 2>/dev/null; then
    pass "user-space background worker wrote a heartbeat"
  else
    info "no user-space worker heartbeat seen in $HOME/bgworker.log (normal if the worker is off)."
    step "Start the guarded worker with: bash start.sh"
  fi
fi

RENDERER="$(g debug.hwui.renderer)"
LATCH="$(g debug.sf.latch_unsignaled)"
BACKPRESSURE="$(g debug.sf.disable_backpressure)"
if [ -n "$RENDERER" ]; then
  pass "graphics tier property debug.hwui.renderer=$RENDERER"
  info "graphics tier: debug.sf.latch_unsignaled='${LATCH:-}' debug.sf.disable_backpressure='${BACKPRESSURE:-}'"
else
  info "debug.hwui.renderer is empty. The early tier script may not have run; this is not fatal for boot."
fi

SEL="$(shc getenforce)"
case "$SEL" in
  Enforcing) info "SELinux is Enforcing (normal). If a service failed, check denials from a PC: adb shell dmesg | grep avc" ;;
  Permissive) info "SELinux is Permissive." ;;
  *) info "SELinux state: ${SEL:-unknown}" ;;
esac
AVC="$(shc "dmesg 2>/dev/null | grep -i 'avc:.*denied' | grep -i overpulse | tail -n 3")"
if [ -n "$AVC" ]; then
  warn "SELinux denials mention overpulse:"
  printf '%s\n' "$AVC" | while IFS= read -r line; do report "      $line"; done
  step "Report these lines in an issue. Do not turn off SELinux on a daily phone."
else
  if [ "$MODE" = local ]; then
    info "No overpulse SELinux denial seen (dmesg may be blocked on newer Android without root or a PC)."
  else
    info "No overpulse SELinux denial seen in dmesg."
  fi
fi

report ""
report "Summary: $FAILS fail, $WARNS warning(s)"
if [ "$FAILS" -gt 0 ]; then
  report "Result: FAILED. Follow the 'next:' lines above."
  if [ "$MODE" = local ] && [ "$SYSTEM_PRESENT" = 0 ]; then
    report "For phone-only mode, no system files are changed. See docs/PHONE-ONLY.md to stop or remove it."
  else
    report "If a flashed image still fails after one restart, restore stock firmware (docs/FLASHING.md)."
  fi
  if [ -n "$OUT" ]; then report "Report saved to $OUT"; fi
  exit 1
fi
report "Result: PASSED."
if [ "$MODE" = local ]; then
  report "Next step: run 'overpulse hal-detect' and open the Hub UI with 'overpulse hub-ui show'."
fi
if [ -n "$OUT" ]; then report "Report saved to $OUT"; fi
