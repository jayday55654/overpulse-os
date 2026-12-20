#!/usr/bin/env bash
# Syntax and mock-adb tests for tools/verify-android18-boot.sh.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
VERIFY="$REPO/tools/verify-android18-boot.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); printf 'ok    %s\n' "$*"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL  %s\n' "$*" >&2; }
check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi; }
check_contains() { local d="$1" f="$2" p="$3"; if grep -qF -- "$p" "$f"; then ok "$d"; else bad "$d"; fi; }

[ -f "$VERIFY" ] || { echo "missing $VERIFY" >&2; exit 1; }
bash -n "$VERIFY" && ok "verifier parses with bash -n" || bad "verifier syntax"
if bash "$VERIFY" --help > "$TMP/help.out" 2> "$TMP/help.err" \
  && grep -qF 'Usage: tools/verify-android18-boot.sh' "$TMP/help.out" \
  && [ ! -s "$TMP/help.err" ]; then
  ok "verifier --help prints usage without errors"
else
  bad "verifier --help"
fi

# Mock adb. State lives in MOCK_DIR; MOCK_FAIL switches one broken condition.
cat > "$TMP/mock-adb" <<'MOCK'
#!/usr/bin/env bash
set -uo pipefail
state_dir="${MOCK_DIR:?}"
state_file="$state_dir/state"
[ -f "$state_file" ] || printf '0\n0\nboot-0\n' > "$state_file" 2>/dev/null || true
# args: get-state | get-serialno | wait-for-device | reboot | shell <cmd...>
cmd="${1:-}"
shift || true
case "$cmd" in
  get-state)
    echo device
    ;;
  get-serialno)
    echo mock-serial-001
    ;;
  wait-for-device)
    exit 0
    ;;
  reboot)
    [ "${MOCK_REBOOT_FAIL:-0}" = "1" ] && exit 1
    {
      read -r _booting
      read -r rb
      read -r bid
      rb=$((rb + 1))
      printf '0\n%s\nboot-%s\n' "$rb" "$rb"
    } < "$state_file" > "$state_file.new"
    mv "$state_file.new" "$state_file"
    echo "$(( $(sed -n '2p' "$state_file") ))" >> "$state_dir/reboots"
    exit 0
    ;;
  shell)
    shcmd="$*"
    case "$shcmd" in
      *getprop\ sys.boot_completed*)
        booting="$(sed -n '1p' "$state_file")"
        if [ "${MOCK_BOOT_FAIL:-0}" = "1" ]; then
          echo 0; exit 0
        fi
        if [ "${MOCK_BOOT_FAIL_AFTER_REBOOT:-0}" = "1" ] \
           && [ "$(sed -n '2p' "$state_file")" -ge 2 ]; then
          echo 0; exit 0
        fi
        if [ "$booting" = "0" ]; then
          # Simulate one poll before boot completes.
          { echo 1; sed -n '2,3p' "$state_file"; } > "$state_file.new"
          mv "$state_file.new" "$state_file"
          echo ""
        else
          echo 1
        fi
        ;;
      *getprop\ ro.build.version.release*) echo "${MOCK_RELEASE:-18}" ;;
      *getprop\ ro.build.version.sdk*) echo "${MOCK_SDK:-37}" ;;
      *getprop\ ro.product.device*) echo overpulse_arm64 ;;
      *getprop\ ro.product.model*) echo "Mock Phone" ;;
      *getprop\ ro.build.fingerprint*) echo "google/mock/overpulse:18/MOCK/1:userdebug/test-keys" ;;
      *cat\ /proc/sys/kernel/random/boot_id*) sed -n '3p' "$state_file" ;;
      *resolve-activity*HOME*)
        if [ "${MOCK_FAIL:-}" = "home_multi" ]; then
          echo "priority=0 preferredOrder=0 match=0x108000"
          echo "com.overpulse.launcher/.MainActivity"
          echo "com.android.launcher3/.Launcher"
        elif [ "${MOCK_FAIL:-}" = "home_stock" ]; then
          echo "com.android.launcher3/.Launcher"
        else
          echo "priority=0 preferredOrder=0 match=0x108000"
          echo "com.overpulse.launcher/.MainActivity"
        fi
        ;;
      *"cmd package path com.overpulse.launcher"*)
        echo "package:/system_ext/priv-app/OverPulseLauncher/OverPulseLauncher.apk"
        ;;
      *"dumpsys package com.overpulse.launcher"*)
        echo "Activity Resolver Table:"
        echo "  com.overpulse.launcher.MainActivity"
        ;;
      *overpulse-set-home*)
        echo /system_ext/bin/overpulse-set-home
        ;;
      *default_home_set*)
        if [ "${MOCK_FAIL:-}" = "lock_wrong" ]; then
          echo "com.android.launcher3/.Launcher"
        else
          echo "com.overpulse.launcher/.MainActivity"
        fi
        ;;
      *"logcat -b crash"*)
        if [ "${MOCK_FAIL:-}" = "crash" ]; then
          echo "12-20 06:00:00.000  1234  1234 E AndroidRuntime: FATAL EXCEPTION: main"
          echo "12-20 06:00:00.001  1234  1234 E AndroidRuntime: java.lang.NoSuchMethodError: overpulse"
        else
          echo "--------- beginning of crash"
        fi
        ;;
      *dumpsys\ webviewupdate*)
        if [ "${MOCK_FAIL:-}" = "webview_null" ]; then
          echo "Current WebView package (name, version): (null, null)"
          echo "Number of WebView packages: 0"
          echo "No valid WebView packages found"
        elif [ "${MOCK_FAIL:-}" = "webview_empty_valid" ]; then
          echo "Current WebView package (name, version): (com.google.android.webview, 123.0.0.0)"
          echo "Valid WebView packages:"
          echo ""
        else
          echo "Current WebView package (name, version): (com.google.android.webview, 123.0.0.0)"
          echo "Minimum WebView version code: 0"
          echo "Number of WebView packages: 1"
          echo "Valid WebView packages:"
          echo "  com.google.android.webview, versionName: 123.0.0.0, versionCode: 123000000, isFallback: false"
        fi
        ;;
      *"logcat -b all"*)
        if [ "${MOCK_FAIL:-}" = "selinux" ]; then
          echo "12-20 06:01:00.000  1  1 I auditd : avc: denied { execute } for path=\"/system_ext/bin/overpulse-first-boot\" scontext=u:r:shell:s0 tcontext=u:object_r:system_file:s0 tclass=file permissive=0"
        else
          echo "12-20 06:01:00.000  1  1 I auditd : avc: granted { read } for path=\"/system/bin/sh\""
        fi
        ;;
      *dmesg*)
        if [ "${MOCK_FAIL:-}" = "selinux_dmesg" ]; then
          echo "<6>[  1.0] audit: type=1400 audit(1.0:1): avc: denied { read } for comm=\"overpulse\" path=\"/data/local/overpulse\" scontext=u:r:untrusted_app:s0 tcontext=u:object_r:system_data_file:s0 tclass=dir permissive=0"
        else
          echo "<6>[  1.0] audit: type=1400 audit(1.0:1): avc: granted { read } for path=\"/system/bin/sh\""
        fi
        ;;
      *overpulse-fetch-models*)
        if [ "${MOCK_FAIL:-}" = "fetch_fail" ]; then
          echo "fetch-models: check failed: manifest digest mismatch"
          exit 1
        fi
        echo "fetch-models: check complete"
        echo '{"status":"ok","read_only":true,"models":0}'
        exit 0
        ;;
      *getenforce*) echo Enforcing ;;
      *)
        echo "mock-adb: unhandled shell: $shcmd" >&2
        exit 1
        ;;
    esac
    ;;
  *)
    echo "mock-adb: unhandled: $cmd $*" >&2
    exit 1
    ;;
esac
MOCK
chmod +x "$TMP/mock-adb"

run_case() {
  local name="$1" fail_mode="$2" reboots="$3" timeout_sec="$4"
  local dir="$TMP/$name"
  mkdir -p "$dir"
  : > "$dir/reboots"
  local extra_env=()
  if [ "$fail_mode" = "boot_fail" ]; then
    extra_env=(MOCK_BOOT_FAIL=1); fail_mode=""
  elif [ "$fail_mode" = "boot_fail_after_reboot" ]; then
    extra_env=(MOCK_BOOT_FAIL_AFTER_REBOOT=1); fail_mode=""
  fi
  set +e
  env MOCK_DIR="$dir" MOCK_FAIL="$fail_mode" "${extra_env[@]}" \
    bash "$VERIFY" --adb "$TMP/mock-adb" --reboots "$reboots" --boot-timeout "$timeout_sec" \
    --poll-interval 0.05 --settle 0 --reboot-delay 0 --report "$dir/report.txt" \
    > "$dir/stdout.txt" 2> "$dir/stderr.txt"
  local rc=$?
  set -e
  printf '%s\n' "$rc"
}

# Happy path: full checks + two normal reboots.
rc="$(run_case happy "" 2 2)"
check "happy path exits 0" test "$rc" -eq 0
check_contains "happy report says PASS" "$TMP/happy/report.txt" "result: PASS"
check_contains "happy report covers initial cycle" "$TMP/happy/report.txt" "cycle=0 default HOME is OverPulse launcher"
check_contains "happy report covers reboot 1" "$TMP/happy/report.txt" "cycle=1 default HOME is OverPulse launcher"
check_contains "happy report covers reboot 2" "$TMP/happy/report.txt" "cycle=2 default HOME is OverPulse launcher"
check_contains "happy report checks booted state" "$TMP/happy/report.txt" "sys.boot_completed=1"
check_contains "happy report checks webview provider" "$TMP/happy/report.txt" "webviewupdate reports valid provider (com.google.android.webview, 123.0.0.0)"
check_contains "happy report checks SELinux denials" "$TMP/happy/report.txt" "no Android 18 SELinux avc: denied lines related to overpulse"
check_contains "happy report checks fetch-models read-only" "$TMP/happy/report.txt" "overpulse-fetch-models.sh --check exits cleanly (read-only)"
check "happy path performed two reboots" test "$(wc -l < "$TMP/happy/reboots" | tr -d ' ')" -eq 2
check_contains "happy report confirms boot_id changed" "$TMP/happy/report.txt" "cycle=2 boot_id changed after reboot"
check_contains "happy report summary counts two reboots" "$TMP/happy/report.txt" "reboots_completed=2 planned_reboots=2"

# Failure scenarios: each must exit non-zero and name the failed check.
assert_failure() {
  local name="$1" mode="$2" timeout_sec="$3" needle="$4" reboots="${5:-0}"
  local rc
  rc="$(run_case "$name" "$mode" "$reboots" "$timeout_sec")"
  if [ "$rc" -ne 0 ] && grep -qF "FAIL" "$TMP/$name/report.txt" \
     && grep -qF "$needle" "$TMP/$name/report.txt" \
     && grep -qF "result: FAIL" "$TMP/$name/report.txt"; then
    ok "$name fails with expected report"
  else
    bad "$name (exit=$rc, expected $needle)"
    sed -n '1,80p' "$TMP/$name/report.txt" >&2
  fi
}
assert_failure "stock home" "home_stock" 2 "default HOME is OverPulse launcher" 0
assert_failure "multiple homes" "home_multi" 2 "resolves to a single launcher" 0
assert_failure "wrong lock" "lock_wrong" 2 "overpulse-set-home lock matches expected launcher" 0
assert_failure "crash buffer" "crash" 2 "logcat -b crash has no OverPulse" 0
assert_failure "webview null" "webview_null" 2 "webviewupdate" 0
assert_failure "webview empty valid" "webview_empty_valid" 2 "Valid WebView packages section is empty" 0
assert_failure "selinux logcat" "selinux" 2 "no Android 18 SELinux avc: denied lines related to overpulse" 0
assert_failure "selinux dmesg" "selinux_dmesg" 2 "no Android 18 SELinux avc: denied lines related to overpulse" 0
assert_failure "fetch models" "fetch_fail" 2 "overpulse-fetch-models.sh --check" 0
assert_failure "boot never completes" "boot_fail" 1 "booted (sys.boot_completed=1)" 0
assert_failure "reboot 2 stays failed" "boot_fail_after_reboot" 1 "cycle=2 booted (sys.boot_completed=1)" 2
check "boot failure never claims PASS" bash -c "! grep -qF 'result: PASS' '$TMP/boot never completes/report.txt'"
check "second reboot failure reports FAIL and incomplete reboot count" bash -c "grep -qF 'result: FAIL' '$TMP/reboot 2 stays failed/report.txt' && grep -qF 'reboots_completed=1 planned_reboots=2' '$TMP/reboot 2 stays failed/report.txt'"

printf 'result: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
