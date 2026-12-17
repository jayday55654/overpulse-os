#!/usr/bin/env bash
# Verify Overpulse OS on an Android phone after it boots.
# Run on a PC with adb: bash tools/verify-device.sh [--out report.txt]
# Checks the init rc, boot hook, boot log, background worker heartbeat and
# graphics tier properties. This is for real phones, not an emulator.
set -u

OUT=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --out) [ "$#" -ge 2 ] || { echo "verify-device: --out needs a file name" >&2; exit 2; }; OUT="$2"; shift 2 ;;
    -h|--help) echo "usage: bash tools/verify-device.sh [--out report.txt]"; exit 0 ;;
    *) echo "verify-device: unknown option: $1" >&2; exit 2 ;;
  esac
done

command -v adb >/dev/null 2>&1 || { echo "verify-device: adb not found. Install Android platform-tools." >&2; exit 1; }
[ "$(adb get-state 2>/dev/null || true)" = "device" ] || {
  echo "verify-device: no ready device over adb. Wait for the phone to boot and enable USB debugging." >&2
  exit 1
}

FAILS=0
WARNS=0
if [ -n "$OUT" ]; then
  : > "$OUT" || { echo "verify-device: cannot write $OUT" >&2; exit 1; }
fi
report() { printf '%s\n' "$*"; if [ -n "$OUT" ]; then printf '%s\n' "$*" >> "$OUT"; fi; }
pass() { report "PASS  $*"; }
warn() { report "WARN  $*"; WARNS=$((WARNS + 1)); }
fail() { report "FAIL  $*"; FAILS=$((FAILS + 1)); }
info() { report "INFO  $*"; }
g() { adb shell getprop "$1" 2>/dev/null | tr -d '\r' | head -n 1; }
shc() { adb shell "$1" 2>/dev/null | tr -d '\r'; }
exists_remote() { [ "$(shc "[ -e $1 ] && echo yes")" = "yes" ]; }

report "Overpulse OS device verify - $(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || echo now)"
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
  fail "Android has not finished booting (sys.boot_completed='${BOOT:-empty}')"
fi

RC_FOUND=""
for p in /system/etc/init/overpulse.rc /etc/init/overpulse.rc; do
  if exists_remote "$p"; then RC_FOUND="$p"; break; fi
done
if [ -n "$RC_FOUND" ]; then
  pass "init rc present: $RC_FOUND"
else
  fail "init rc missing (/system/etc/init/overpulse.rc or /etc/init/overpulse.rc)"
fi

HOOK_FOUND=""
for p in /system/opt/overpulse-os/boot-hook.sh /opt/overpulse-os/boot-hook.sh; do
  if exists_remote "$p"; then HOOK_FOUND="$p"; break; fi
done
if [ -n "$HOOK_FOUND" ]; then
  pass "boot hook present: $HOOK_FOUND"
else
  fail "boot-hook.sh missing (/system/opt/overpulse-os or /opt/overpulse-os)"
fi

HUB_FOUND=""
for p in /system/opt/overpulse-os/hub-ui/index.html /opt/overpulse-os/hub-ui/index.html; do
  if exists_remote "$p"; then HUB_FOUND="$p"; break; fi
done
if [ -n "$HUB_FOUND" ]; then
  pass "hub UI files present: $HUB_FOUND"
else
  fail "hub-ui/index.html missing"
fi

SVC="$(g init.svc.overpulse)"
case "$SVC" in
  running) pass "init service overpulse is running" ;;
  stopped) info "init service overpulse: stopped (normal after a oneshot service exits)" ;;
  restarting|restarted) fail "init service overpulse is restarting ($SVC)" ;;
  '') fail "init service overpulse is not registered. The init rc may not be loaded or SELinux blocks it." ;;
  *) warn "init service overpulse state: $SVC" ;;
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
  fi
  if printf '%s\n' "$BOOTLOG" | grep -q 'ERROR'; then
    err="$(printf '%s\n' "$BOOTLOG" | grep 'ERROR' | tail -n 1)"
    warn "boot log has ERROR: $err"
  fi
else
  fail "no boot log found in /data/local/tmp or /root. On a userdebug image try 'adb root' and run this script again."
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
  fail "background worker heartbeat missing (waited 5 s in /data/local/tmp/bgworker.log)"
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

case "$(shc getenforce)" in
  Enforcing) info "SELinux is Enforcing. If a service failed, check: adb shell dmesg | grep avc" ;;
  Permissive) info "SELinux is Permissive." ;;
  *) info "SELinux state: $(shc getenforce)" ;;
esac
AVC="$(shc "dmesg 2>/dev/null | grep -i 'avc:.*denied' | grep -i overpulse | tail -n 3")"
if [ -n "$AVC" ]; then
  warn "SELinux denials mention overpulse:"
  printf '%s\n' "$AVC" | while IFS= read -r line; do report "      $line"; done
else
  info "No overpulse SELinux denial seen in dmesg (dmesg may need root on newer Android)."
fi

report ""
report "Summary: $FAILS fail, $WARNS warning(s)"
if [ "$FAILS" -gt 0 ]; then
  report "Result: FAILED. Record the report with docs/TESTING.md and fix or restore stock."
  exit 1
fi
report "Result: PASSED. Record the report with docs/TESTING.md."
if [ -n "$OUT" ]; then report "Report saved to $OUT"; fi
