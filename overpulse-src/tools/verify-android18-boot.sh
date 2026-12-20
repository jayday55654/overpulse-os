#!/usr/bin/env bash
# Post-boot verifier for OverPulse OS v2.6 on Android 18 / AndVM.
# Runs read-only checks on a connected device, performs N normal reboots
# (default 2), re-checks booted state and services after each reboot, and
# writes a pass/fail summary report.
set -uo pipefail

ADB_ARG="${ADB:-adb}"
REBOOTS="${OVERPULSE_VERIFY_REBOOTS:-2}"
BOOT_TIMEOUT="${OVERPULSE_VERIFY_BOOT_TIMEOUT:-180}"
POLL_INTERVAL="${OVERPULSE_VERIFY_POLL_INTERVAL:-2}"
SETTLE="${OVERPULSE_VERIFY_SETTLE:-5}"
REBOOT_DELAY="${OVERPULSE_VERIFY_REBOOT_DELAY:-5}"
REPORT="${OVERPULSE_VERIFY_REPORT:-$PWD/overpulse-android18-boot-report.txt}"
EXPECTED_COMPONENT="${OVERPULSE_HOME_COMPONENT:-com.overpulse.launcher/.MainActivity}"

PASS_COUNT=0
FAIL_COUNT=0
REBOOTS_DONE=0
REPORT_READY=0

usage() {
  cat <<'EOF'
Usage: tools/verify-android18-boot.sh [options]

Runs post-boot checks on a connected Android 18 / AndVM device:
  - default HOME resolves to one working OverPulse launcher (overpulse-set-home)
  - logcat -b crash has no OverPulse/AndroidRuntime/SystemUI/WebView/
    ClassNotFound/NoSuchMethod errors
  - dumpsys webviewupdate reports a valid WebView provider
  - Android 18 SELinux avc: denied lines related to overpulse
  - overpulse-fetch-models.sh --check exits cleanly (read-only)
  - boot completes across two normal reboots (default), with full re-check
  - writes a clean pass/fail summary report

Options:
  --adb PATH             adb binary (default: $ADB or adb)
  --reboots N            normal reboots to perform (default: 2)
  --boot-timeout SEC     seconds to wait for sys.boot_completed=1 (default: 180)
  --poll-interval SEC    seconds between boot polls (default: 2)
  --settle SEC           seconds to wait after boot before checks (default: 5)
  --reboot-delay SEC     seconds to wait after adb reboot (default: 5)
  --report PATH          summary report path
  --home-component PKG/ACT  expected HOME component
                         (default: com.overpulse.launcher/.MainActivity)
  -h, --help             show this help
EOF
}

die_usage() {
  printf 'verify-android18-boot: %s\n' "$*" >&2
  usage >&2
  exit 2
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --adb)
      [ "$#" -ge 2 ] || die_usage "--adb needs a value"
      ADB_ARG="$2"; shift 2 ;;
    --reboots)
      [ "$#" -ge 2 ] || die_usage "--reboots needs a value"
      REBOOTS="$2"; shift 2 ;;
    --boot-timeout)
      [ "$#" -ge 2 ] || die_usage "--boot-timeout needs a value"
      BOOT_TIMEOUT="$2"; shift 2 ;;
    --poll-interval)
      [ "$#" -ge 2 ] || die_usage "--poll-interval needs a value"
      POLL_INTERVAL="$2"; shift 2 ;;
    --settle)
      [ "$#" -ge 2 ] || die_usage "--settle needs a value"
      SETTLE="$2"; shift 2 ;;
    --reboot-delay)
      [ "$#" -ge 2 ] || die_usage "--reboot-delay needs a value"
      REBOOT_DELAY="$2"; shift 2 ;;
    --report)
      [ "$#" -ge 2 ] || die_usage "--report needs a value"
      REPORT="$2"; shift 2 ;;
    --home-component)
      [ "$#" -ge 2 ] || die_usage "--home-component needs a value"
      EXPECTED_COMPONENT="$2"; shift 2 ;;
    -h|--help)
      usage; exit 0 ;;
    *)
      die_usage "unknown option: $1" ;;
  esac
done

case "$REBOOTS" in
  ''|*[!0-9]*) die_usage "--reboots must be a non-negative integer" ;;
esac
case "$BOOT_TIMEOUT" in
  ''|*[!0-9]*) die_usage "--boot-timeout must be a positive integer" ;;
esac
[ "$BOOT_TIMEOUT" -ge 1 ] || die_usage "--boot-timeout must be >= 1"

read -r -a ADB_CMD <<< "$ADB_ARG"
[ "${#ADB_CMD[@]}" -gt 0 ] || die_usage "empty adb command"

if ! mkdir -p "$(dirname "$REPORT")" 2>/dev/null || ! : > "$REPORT" 2>/dev/null; then
  printf 'verify-android18-boot: cannot write report: %s\n' "$REPORT" >&2
  exit 1
fi
REPORT_READY=1

report() {
  printf '%s\n' "$*"
  if [ "$REPORT_READY" = 1 ]; then
    printf '%s\n' "$*" >> "$REPORT"
  fi
}

info() { report "INFO  $*"; }
pass_check() {
  PASS_COUNT=$((PASS_COUNT + 1))
  report "PASS  $*"
}
fail_check() {
  local label="$1"
  shift || true
  FAIL_COUNT=$((FAIL_COUNT + 1))
  if [ "$#" -gt 0 ]; then
    report "FAIL  $label: $*"
  else
    report "FAIL  $label"
  fi
}

adb_run() {
  "${ADB_CMD[@]}" "$@"
}

normalize_component() {
  local component="$1" pkg act
  pkg="${component%%/*}"
  act="${component#*/}"
  case "$act" in
    .*) act="${pkg}${act}" ;;
  esac
  printf '%s/%s\n' "$pkg" "$act"
}

EXPECTED_PKG="${EXPECTED_COMPONENT%%/*}"
EXPECTED_ACT="${EXPECTED_COMPONENT#*/}"
case "$EXPECTED_ACT" in
  .*) EXPECTED_ACT="${EXPECTED_PKG}${EXPECTED_ACT}" ;;
esac

report "OverPulse OS Android 18 / AndVM boot verification"
report "generated_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
report "report_file=$REPORT"
report "adb=$ADB_ARG"
report "expected_home_component=$EXPECTED_COMPONENT"
report "planned_reboots=$REBOOTS"

if ! command -v "${ADB_CMD[0]}" >/dev/null 2>&1; then
  fail_check "adb available" "command not found: ${ADB_CMD[0]}"
  report "result: FAIL"
  exit 1
fi

get_boot_id() {
  adb_run shell cat /proc/sys/kernel/random/boot_id 2>/dev/null | tr -d '\r\n ' || true
}

wait_for_boot() {
  local cycle="$1" start now state value waited
  start=$SECONDS
  state=""
  value=""
  if command -v timeout >/dev/null 2>&1; then
    timeout "$BOOT_TIMEOUT" "${ADB_CMD[@]}" wait-for-device >/dev/null 2>&1 || true
  else
    adb_run wait-for-device >/dev/null 2>&1 &
    local wait_pid=$!
    while kill -0 "$wait_pid" 2>/dev/null; do
      if [ $((SECONDS - start)) -ge "$BOOT_TIMEOUT" ]; then
        kill "$wait_pid" 2>/dev/null || true
        break
      fi
      sleep 0.2
    done
    wait "$wait_pid" 2>/dev/null || true
  fi
  while :; do
    state="$(adb_run get-state 2>/dev/null | tr -d '\r\n ' || true)"
    if [ "$state" = "device" ]; then
      value="$(adb_run shell getprop sys.boot_completed 2>/dev/null | tr -d '\r\n ' || true)"
      if [ "$value" = "1" ]; then
        pass_check "cycle=$cycle booted (sys.boot_completed=1)"
        return 0
      fi
    fi
    now=$SECONDS
    waited=$((now - start))
    if [ "$waited" -ge "$BOOT_TIMEOUT" ]; then
      break
    fi
    sleep "$POLL_INTERVAL"
  done
  fail_check "cycle=$cycle booted (sys.boot_completed=1)" \
    "state=${state:-unknown} sys.boot_completed=${value:-empty} after ${BOOT_TIMEOUT}s"
  return 1
}

record_device_props() {
  local cycle="$1"
  local release sdk product model serial fingerprint
  release="$(adb_run shell getprop ro.build.version.release 2>/dev/null | tr -d '\r\n' || true)"
  sdk="$(adb_run shell getprop ro.build.version.sdk 2>/dev/null | tr -d '\r\n' || true)"
  product="$(adb_run shell getprop ro.product.device 2>/dev/null | tr -d '\r\n' || true)"
  model="$(adb_run shell getprop ro.product.model 2>/dev/null | tr -d '\r\n' || true)"
  serial="$(adb_run get-serialno 2>/dev/null | tr -d '\r\n' || true)"
  fingerprint="$(adb_run shell getprop ro.build.fingerprint 2>/dev/null | tr -d '\r\n' || true)"
  info "cycle=$cycle device serial=${serial:-unknown} release=${release:-unknown} sdk=${sdk:-unknown} model=${model:-unknown} product=${product:-unknown}"
  info "cycle=$cycle fingerprint=${fingerprint:-unknown}"
  if [ -n "$sdk" ] && [ "$sdk" -ge 36 ] 2>/dev/null; then
    pass_check "cycle=$cycle Android 18+ API level (sdk=$sdk)"
  elif [ -n "$sdk" ]; then
    fail_check "cycle=$cycle Android 18+ API level" "sdk=$sdk release=${release:-unknown}"
  else
    fail_check "cycle=$cycle Android 18+ API level" "ro.build.version.sdk missing"
  fi
}

check_default_home() {
  local cycle="$1"
  local out rc components count resolved expected_norm path_out path_rc set_home_path dump_out
  out="$(adb_run shell cmd package resolve-activity --brief --user 0 \
    -a android.intent.action.MAIN -c android.intent.category.HOME 2>&1)"
  rc=$?
  components="$(printf '%s\n' "$out" | tr -d '\r' \
    | grep -Eo '[A-Za-z0-9_.]+/[A-Za-z0-9_.$]+' | sort -u || true)"
  count="$(printf '%s\n' "$components" | sed '/^$/d' | wc -l | tr -d ' ')"
  resolved="$(printf '%s\n' "$components" | sed '/^$/d' | head -n 1)"
  if [ "$rc" -ne 0 ]; then
    fail_check "cycle=$cycle default HOME activity resolves" \
      "resolve-activity exit=$rc output=$(printf '%s' "$out" | tr '\n' ' ' | head -c 240)"
    return
  fi
  if [ "$count" -ne 1 ]; then
    fail_check "cycle=$cycle default HOME resolves to a single launcher" \
      "component_count=$count components=$(printf '%s' "$components" | tr '\n' ' ') output=$(printf '%s' "$out" | tr '\n' ' ' | head -c 240)"
    return
  fi
  pass_check "cycle=$cycle default HOME resolves to a single launcher ($resolved)"
  expected_norm="$(normalize_component "$EXPECTED_COMPONENT")"
  resolved="$(normalize_component "$resolved")"
  if [ "$resolved" != "$expected_norm" ]; then
    fail_check "cycle=$cycle default HOME is OverPulse launcher" \
      "resolved=$resolved expected=$expected_norm"
  else
    pass_check "cycle=$cycle default HOME is OverPulse launcher ($resolved)"
  fi

  path_out="$(adb_run shell cmd package path "$EXPECTED_PKG" 2>&1)"
  path_rc=$?
  if [ "$path_rc" -eq 0 ] && printf '%s\n' "$path_out" | grep -q '^package:'; then
    pass_check "cycle=$cycle OverPulse launcher package is installed"
  else
    fail_check "cycle=$cycle OverPulse launcher package is installed" \
      "cmd package path $EXPECTED_PKG exit=$path_rc output=$(printf '%s' "$path_out" | tr '\n' ' ' | head -c 200)"
  fi

  dump_out="$(adb_run shell dumpsys package "$EXPECTED_PKG" 2>&1)"
  if printf '%s\n' "$dump_out" | tr -d '\r' | grep -qF "$EXPECTED_ACT"; then
    pass_check "cycle=$cycle OverPulse launcher activity is declared"
  else
    fail_check "cycle=$cycle OverPulse launcher activity is declared" \
      "activity $EXPECTED_ACT missing from dumpsys package $EXPECTED_PKG"
  fi

  set_home_path="$(adb_run shell 'if [ -x /system_ext/bin/overpulse-set-home ]; then echo /system_ext/bin/overpulse-set-home; elif [ -x /system/bin/overpulse-set-home ]; then echo /system/bin/overpulse-set-home; else echo MISSING; fi' 2>&1 | tr -d '\r\n ')"
  case "$set_home_path" in
    /system_ext/bin/overpulse-set-home|/system/bin/overpulse-set-home)
      pass_check "cycle=$cycle overpulse-set-home is present and executable" ;;
    *)
      fail_check "cycle=$cycle overpulse-set-home is present and executable" \
        "result=${set_home_path:-empty}" ;;
  esac

  local lock_val
  lock_val="$(adb_run shell 'cat /data/local/overpulse/state/default_home_set 2>/dev/null || true' 2>/dev/null | tr -d '\r\n' || true)"
  if [ -n "$lock_val" ]; then
    if [ "$lock_val" = "$EXPECTED_COMPONENT" ] || [ "$(normalize_component "$lock_val")" = "$expected_norm" ]; then
      pass_check "cycle=$cycle overpulse-set-home lock matches expected launcher"
    else
      fail_check "cycle=$cycle overpulse-set-home lock matches expected launcher" \
        "lock=$lock_val expected=$EXPECTED_COMPONENT"
    fi
  else
    info "cycle=$cycle overpulse-set-home lock absent; relying on resolved HOME activity"
  fi
}

check_crash_buffer() {
  local cycle="$1"
  local out rc matches first
  out="$(adb_run shell logcat -b crash -d -v threadtime 2>&1)"
  rc=$?
  if [ "$rc" -ne 0 ]; then
    fail_check "cycle=$cycle logcat -b crash readable" \
      "exit=$rc output=$(printf '%s' "$out" | tr '\n' ' ' | head -c 240)"
    return
  fi
  matches="$(printf '%s\n' "$out" | tr -d '\r' \
    | grep -Ei 'overpulse|androidruntime|systemui|webview|classnotfound|nosuchmethod' || true)"
  if [ -n "$matches" ]; then
    first="$(printf '%s\n' "$matches" | head -n 3 | tr '\n' ' | ' | head -c 360)"
    fail_check "cycle=$cycle logcat -b crash has no OverPulse/AndroidRuntime/SystemUI/WebView/ClassNotFound/NoSuchMethod errors" \
      "matches=$first"
  else
    pass_check "cycle=$cycle logcat -b crash has no OverPulse/AndroidRuntime/SystemUI/WebView/ClassNotFound/NoSuchMethod errors"
  fi
}

check_webview() {
  local cycle="$1"
  local out rc line pkg ver valid count
  out="$(adb_run shell dumpsys webviewupdate 2>&1)"
  rc=$?
  if [ "$rc" -ne 0 ]; then
    fail_check "cycle=$cycle dumpsys webviewupdate readable" \
      "exit=$rc output=$(printf '%s' "$out" | tr '\n' ' ' | head -c 240)"
    return
  fi
  line="$(printf '%s\n' "$out" | tr -d '\r' | grep -i 'Current WebView package' | head -n 1 || true)"
  if [ -z "$line" ]; then
    fail_check "cycle=$cycle webviewupdate reports valid provider" "missing Current WebView package line"
    return
  fi
  pkg="$(printf '%s\n' "$line" | sed -nE 's/.*\(([^,()]+)[[:space:]]*,.*/\1/p' | tr -d '[:space:]')"
  ver="$(printf '%s\n' "$line" | sed -nE 's/.*,[[:space:]]*([^)]*)\).*/\1/p' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
  if [ -z "$pkg" ] || [ "$pkg" = "null" ] || [[ "$pkg" != *.* ]]; then
    fail_check "cycle=$cycle webviewupdate current WebView package valid" "line=$line"
    return
  fi
  if [ -z "$ver" ] || [ "$ver" = "null" ]; then
    fail_check "cycle=$cycle webviewupdate current WebView version valid" "line=$line"
    return
  fi
  if printf '%s\n' "$out" | tr -d '\r' | grep -qi 'No valid WebView'; then
    fail_check "cycle=$cycle webviewupdate reports valid provider" "output says No valid WebView"
    return
  fi
  if printf '%s\n' "$out" | tr -d '\r' | grep -Eq 'Number of WebView packages:[[:space:]]*0[[:space:]]*$'; then
    fail_check "cycle=$cycle webviewupdate reports valid provider" "Number of WebView packages is 0"
    return
  fi
  valid="$(printf '%s\n' "$out" | tr -d '\r' | awk '
    tolower($0) ~ /valid webview packages:/ { flag=1; next }
    flag && /^[[:space:]]*$/ { exit }
    flag { print }
  ')"
  if printf '%s\n' "$out" | tr -d '\r' | grep -qi 'Valid WebView packages:'; then
    count="$(printf '%s\n' "$valid" | sed '/^[[:space:]]*$/d' | wc -l | tr -d ' ')"
    if [ "$count" -lt 1 ]; then
      fail_check "cycle=$cycle webviewupdate lists a valid provider" "Valid WebView packages section is empty"
      return
    fi
    if ! printf '%s\n' "$valid" | grep -qF "$pkg"; then
      fail_check "cycle=$cycle webviewupdate lists current provider as valid" \
        "current=$pkg valid=$(printf '%s' "$valid" | tr '\n' ' ' | head -c 240)"
      return
    fi
  fi
  pass_check "cycle=$cycle webviewupdate reports valid provider ($pkg, $ver)"
}

check_selinux_denials() {
  local cycle="$1"
  local out_dmesg rc_dmesg out_logcat rc_logcat denials first
  out_logcat="$(adb_run shell logcat -b all -d -v brief 2>&1)"
  rc_logcat=$?
  out_dmesg="$(adb_run shell dmesg 2>&1)"
  rc_dmesg=$?
  if [ "$rc_logcat" -ne 0 ] && [ "$rc_dmesg" -ne 0 ]; then
    fail_check "cycle=$cycle Android 18 SELinux denial check" \
      "both dmesg (exit=$rc_dmesg) and logcat -b all (exit=$rc_logcat) failed"
    return
  fi
  denials="$(printf '%s\n%s\n' "$out_dmesg" "$out_logcat" | tr -d '\r' \
    | grep -Ei 'avc:.*denied' | grep -i 'overpulse' || true)"
  if [ -n "$denials" ]; then
    first="$(printf '%s\n' "$denials" | head -n 3 | tr '\n' ' | ' | head -c 420)"
    fail_check "cycle=$cycle no Android 18 SELinux avc: denied lines related to overpulse" \
      "denials=$first"
  else
    pass_check "cycle=$cycle no Android 18 SELinux avc: denied lines related to overpulse"
  fi
}

check_fetch_models() {
  local cycle="$1"
  local out rc fetch_cmd
  fetch_cmd='for p in /system_ext/bin/overpulse-fetch-models.sh /system/bin/overpulse-fetch-models.sh /system_ext/bin/overpulse-fetch-models /system/bin/overpulse-fetch-models; do if [ -x "$p" ]; then HOME=/data/local/overpulse "$p" --check; exit $?; fi; done; echo "overpulse-fetch-models binary not found" >&2; exit 127'
  out="$(adb_run shell "$fetch_cmd" 2>&1)"
  rc=$?
  if [ "$rc" -ne 0 ]; then
    fail_check "cycle=$cycle overpulse-fetch-models.sh --check exits cleanly" \
      "exit=$rc output=$(printf '%s' "$out" | tr '\n' ' ' | head -c 300)"
    return
  fi
  if grep -Eiq '"(status)"[[:space:]]*:[[:space:]]*"(error|fail|failed)"|check failed|^error:|ERROR:' <<< "$out"; then
    fail_check "cycle=$cycle overpulse-fetch-models.sh --check reports success" \
      "output=$(printf '%s' "$out" | tr '\n' ' ' | head -c 300)"
    return
  fi
  if ! grep -Eq 'check complete|"status"[[:space:]]*:[[:space:]]*"ok"' <<< "$out"; then
    fail_check "cycle=$cycle overpulse-fetch-models.sh --check reports success" \
      "output=$(printf '%s' "$out" | tr '\n' ' ' | head -c 300)"
    return
  fi
  pass_check "cycle=$cycle overpulse-fetch-models.sh --check exits cleanly (read-only)"
}

run_device_checks() {
  local cycle="$1"
  check_default_home "$cycle"
  check_crash_buffer "$cycle"
  check_webview "$cycle"
  check_selinux_denials "$cycle"
  check_fetch_models "$cycle"
}

if ! wait_for_boot 0; then
  report "summary: checks_passed=$PASS_COUNT checks_failed=$FAIL_COUNT reboots_completed=0"
  report "result: FAIL"
  exit 1
fi
record_device_props 0
sleep "$SETTLE"
run_device_checks 0
PREV_BOOT_ID="$(get_boot_id)"

for reboot_index in $(seq 1 "$REBOOTS"); do
  info "cycle=$reboot_index issuing normal reboot ($reboot_index/$REBOOTS)"
  if ! adb_run reboot >/dev/null 2>&1; then
    fail_check "cycle=$reboot_index adb reboot" "adb reboot failed"
    break
  fi
  sleep "$REBOOT_DELAY"
  if ! wait_for_boot "$reboot_index"; then
    break
  fi
  record_device_props "$reboot_index"
  sleep "$SETTLE"
  NEW_BOOT_ID="$(get_boot_id)"
  if [ -n "$PREV_BOOT_ID" ] && [ -n "$NEW_BOOT_ID" ]; then
    if [ "$NEW_BOOT_ID" = "$PREV_BOOT_ID" ]; then
      fail_check "cycle=$reboot_index boot_id changed after reboot" "boot_id=$NEW_BOOT_ID unchanged"
    else
      pass_check "cycle=$reboot_index boot_id changed after reboot"
    fi
  else
    info "cycle=$reboot_index boot_id unavailable; relying on adb reboot + sys.boot_completed"
  fi
  PREV_BOOT_ID="$NEW_BOOT_ID"
  run_device_checks "$reboot_index"
  REBOOTS_DONE=$((REBOOTS_DONE + 1))
done

report "summary: checks_passed=$PASS_COUNT checks_failed=$FAIL_COUNT reboots_completed=$REBOOTS_DONE planned_reboots=$REBOOTS"
if [ "$FAIL_COUNT" -eq 0 ] && [ "$REBOOTS_DONE" -eq "$REBOOTS" ]; then
  report "result: PASS"
  exit 0
fi
report "result: FAIL"
exit 1
