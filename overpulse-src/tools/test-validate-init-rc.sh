#!/usr/bin/env bash
# Self-test for tools/validate-init-rc.sh.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VALIDATOR="$HERE/validate-init-rc.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

PASSED=0
FAILED=0
pass() { PASSED=$((PASSED + 1)); printf 'ok    %s\n' "$1"; }
fail() { FAILED=$((FAILED + 1)); printf 'FAIL  %s\n' "$1" >&2; }

write_rc() {
  local name="$1" body="$2"
  printf '%s\n' "$body" > "$TMP/$name"
}

expect_pass() {
  local desc="$1"; shift
  if bash "$VALIDATOR" "$@" > "$TMP/out" 2>&1; then
    pass "$desc"
  else
    fail "$desc: $(cat "$TMP/out")"
  fi
}

expect_fail() {
  local desc="$1" needle="$2"; shift 2
  if bash "$VALIDATOR" "$@" > "$TMP/out" 2>&1; then
    fail "$desc (validator accepted invalid rc)"
  elif ! grep -qF -- "$needle" "$TMP/out"; then
    fail "$desc (missing error '$needle': $(cat "$TMP/out"))"
  else
    pass "$desc"
  fi
}

# Minimal policy fixture that mirrors Android CIL shape.
cat > "$TMP/plat_sepolicy.cil" <<'CIL'
(type shell)
(type other)
(typeattributeset domain (shell other))
(allow shell shell_exec (file (read getattr map execute open entrypoint)))
CIL

write_rc good.rc '# comment
service first /system/bin/sh /system/bin/script.sh
    class late_start
    user root
    group root
    oneshot
    disabled
    seclabel u:r:shell:s0
    setenv TEST_FLAG 1

on early-boot
    start first

service second /system/bin/sh /system/bin/other.sh
    class late_start
    user system
    group system
    oneshot
    disabled
    seclabel u:r:shell:s0
    setenv HOME /data/local/overpulse'
expect_pass "accepts services with setenv and explicit shell seclabel" "$TMP/good.rc"
expect_pass "accepts shell domain from policy file" --sepolicy "$TMP/plat_sepolicy.cil" "$TMP/good.rc"

write_rc toplevel.rc 'setenv OVERPULSE_ANDROID 1
service first /system/bin/sh /system/bin/script.sh
    seclabel u:r:shell:s0'
expect_fail "rejects top-level setenv" "setenv is only valid inside a service block (found in top-level)" "$TMP/toplevel.rc"

write_rc action.rc 'service first /system/bin/sh /system/bin/script.sh
    seclabel u:r:shell:s0

on boot
    setenv HOME /data/local/overpulse
    start first'
expect_fail "rejects setenv in an action block" "setenv is only valid inside a service block (found in on)" "$TMP/action.rc"

write_rc missing.rc 'service first /system/opt/overpulse-os/boot-hook.sh
    class late_start
    user root
    oneshot
    disabled'
expect_fail "rejects service without seclabel" "service 'first' has no explicit seclabel" "$TMP/missing.rc"

write_rc malformed.rc 'service first /system/bin/sh /system/bin/script.sh
    seclabel shell'
expect_fail "rejects malformed seclabel" "invalid seclabel 'shell'" "$TMP/malformed.rc"

write_rc wrongdomain.rc 'service first /system/bin/sh /system/bin/script.sh
    seclabel u:r:other:s0'
expect_fail "rejects wrong domain for /system/bin/sh" "must use seclabel u:r:shell:s0" "$TMP/wrongdomain.rc"

write_rc unknown.rc 'service first /system/bin/sh /system/bin/script.sh
    seclabel u:r:ghost:s0'
expect_fail "rejects domain missing from sepolicy" "domain 'ghost' is not a valid domain" --sepolicy "$TMP/plat_sepolicy.cil" "$TMP/unknown.rc"

write_rc actionlabel.rc 'on boot
    seclabel u:r:shell:s0
service first /system/bin/sh /system/bin/script.sh
    seclabel u:r:shell:s0'
expect_fail "rejects seclabel outside a service block" "seclabel is only valid inside a service block (found in on)" "$TMP/actionlabel.rc"

write_rc duplicate.rc 'service first /system/bin/sh /system/bin/script.sh
    seclabel u:r:shell:s0
    seclabel u:r:shell:s0'
expect_fail "rejects duplicate seclabel" "has more than one seclabel" "$TMP/duplicate.rc"

printf 'result: %d passed, %d failed\n' "$PASSED" "$FAILED"
[ "$FAILED" -eq 0 ]
