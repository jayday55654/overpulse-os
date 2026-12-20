#!/usr/bin/env bash
# Self-test for overpulse-master-all.sh: help, gate audit, apply smoke, isolation.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
SCRIPT="$REPO/overpulse-master-all.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

PASSED=0
FAILED=0
pass() { PASSED=$((PASSED + 1)); printf 'ok    %s\n' "$1"; }
fail() { FAILED=$((FAILED + 1)); printf 'FAIL  %s\n' "$1" >&2; }
check() {
  local desc="$1"; shift
  if "$@" >/dev/null 2>&1; then pass "$desc"; else fail "$desc"; fi
}
check_contains() {
  local desc="$1" file="$2" pat="$3"
  if grep -qF -- "$pat" "$file"; then pass "$desc"; else fail "$desc"; fi
}
run_capture() {
  local desc="$1" expected="$2"; shift 2
  set +e
  "$@" >"$TMP/cmd.out" 2>&1
  local rc=$?
  set -e
  if [ "$rc" -eq "$expected" ]; then pass "$desc"; else
    fail "$desc (exit $rc, expected $expected)"
    sed -n '1,25p' "$TMP/cmd.out" >&2
  fi
}

[ -x "$SCRIPT" ] || fail "overpulse-master-all.sh is not executable"
bash -n "$SCRIPT" && pass "overpulse-master-all.sh parses" || fail "overpulse-master-all.sh syntax"

# Help and bad arguments
run_capture "--help exits 0" 0 env -u AOSP_ROOT HOME="$TMP/help-home" bash "$SCRIPT" --help
check_contains "--help prints usage" "$TMP/cmd.out" "Usage: overpulse-master-all.sh"
check "--help writes nothing" test ! -e "$TMP/help-home"
run_capture "unknown option exits 2" 2 env -u AOSP_ROOT HOME="$TMP/help-home" bash "$SCRIPT" --bogus
check "unknown option writes nothing" test ! -e "$TMP/help-home"

# Synthetic repo with clean Hub UI and generator so apply never edits the real repo
REPO_TMP="$TMP/repo"
mkdir -p "$REPO_TMP/hub-ui"
cat > "$REPO_TMP/hub-ui/index.html" <<'HTML'
<!doctype html>
<html lang="en">
<head><style>.op-desktop-dock { position: fixed; }</style></head>
<body data-mode="desktop"><div class="op-desktop-dock"></div></body>
</html>
HTML
cp "$REPO/overpulse-agent-master.sh" "$REPO_TMP/overpulse-agent-master.sh"
cp "$REPO/overpulse-desktop-master.sh" "$REPO_TMP/overpulse-desktop-master.sh"
chmod +x "$REPO_TMP/overpulse-agent-master.sh" "$REPO_TMP/overpulse-desktop-master.sh"
# Agent master copies canonical payloads from the repo tree, not embedded copies.
mkdir -p "$REPO_TMP/config/overpulse" "$REPO_TMP/tools"
cp -a "$REPO/bin" "$REPO_TMP/bin"
cp "$REPO/config/overpulse/models-manifest.json" "$REPO_TMP/config/overpulse/models-manifest.json"
cp "$REPO/tools/merge-unified-mk.py" "$REPO_TMP/tools/merge-unified-mk.py"
python3 - "$REPO_TMP/hub-ui/index.html" "$REPO_TMP/overpulse-all-in.sh" <<'PY'
import sys
from pathlib import Path
html = Path(sys.argv[1]).read_text("utf-8")
body = html[:-1] if html.endswith("\n") else html
Path(sys.argv[2]).write_text(
    "#!/usr/bin/env bash\ncat <<'HTMLEOF' > \"$HUB_DIR/index.html\"\n" + body + "\nHTMLEOF\n",
    "utf-8",
)
PY

# check-only on an empty tree is read-only and fails the gate
EMPTY_HOME="$TMP/empty-home"
run_capture "check-only on empty tree fails gate" 1 env -u AOSP_ROOT HOME="$EMPTY_HOME" OVERPULSE_REPO_ROOT="$REPO_TMP" bash "$SCRIPT" --check-only
if python3 - "$TMP/cmd.out" <<'PY'
import json, re, sys
text = open(sys.argv[1], encoding="utf-8").read()
i = text.index("{\n  \"missing_files\"")
report, _ = json.JSONDecoder().raw_decode(text[i:])
assert report["missing_files"], report
assert report["missing_bins"], report
assert report["secrets_ok"] is True, report
assert report["slots_ok"] is False, report
PY
then pass "empty-tree gate report lists missing pieces"; else fail "empty-tree gate report lists missing pieces"; fi
check "empty-tree check-only writes nothing" test ! -e "$EMPTY_HOME"
check "empty-tree check-only omits GATE_PASS" bash -c "! grep -qF GATE_PASS '$TMP/cmd.out'"

# Apply on a seeded home with quoted key and a pre-existing real lock
HOME1="$TMP/home"
CFG1="$HOME1/.config/overpulse"
mkdir -p "$CFG1" "$HOME1/.local/state/aicore" "$HOME1/.local/share/aicore"
printf 'GROQ_API_KEY="already-quoted"\n' > "$CFG1/cloud-keys.env"
chmod 0644 "$CFG1/cloud-keys.env"
printf 'gaming\n' > "$HOME1/.local/state/aicore/active_workload"
cat > "$HOME1/.local/share/aicore/slots.json" <<'JSON'
{"active_slot": "groq_fast", "failover_chain": ["local", "groq"], "slots": {"groq": {"endpoint": "https://example.com/x", "custom": "keep"}}}
JSON

APPLY_OUT="$TMP/apply.out"
env -u AOSP_ROOT HOME="$HOME1" OVERPULSE_REPO_ROOT="$REPO_TMP" OVERPULSE_VERSION="3.0-gate" bash "$SCRIPT" > "$APPLY_OUT" 2>&1
check_contains "apply prints MASTER_OK" "$APPLY_OUT" "MASTER_OK"
check "packed archive exists" bash -c "find '$HOME1/overpulse-releases' -maxdepth 1 -type f \\( -name 'overpulse-os-3.0-gate-*.tar.gz' -o -name 'overpulse-os-3.0-gate-*.tar.zst' \\) | grep -q ."
check "real user workload lock preserved" test -f "$HOME1/.local/state/aicore/active_workload"
check "smoke did not change real desktop state" test ! -e "$HOME1/.local/state/overpulse/desktop-mode.state"
check "smoke did not write real external state" test ! -e "$HOME1/.local/state/overpulse/external-display.state"
if python3 - "$HOME1/.local/share/aicore/slots.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["active_slot"] == "groq", d
assert d["failover_chain"] == ["local", "groq"], d
assert d["slots"]["groq"]["custom"] == "keep", d
assert d["slots"]["groq"]["endpoint"] == "https://api.groq.com/openai/v1", d
PY
then pass "apply repaired slots with custom field kept"; else fail "apply repaired slots with custom field kept"; fi
if python3 - "$APPLY_OUT" <<'PY'
import json, sys
text = open(sys.argv[1], encoding="utf-8").read()
i = text.rindex("{\n  \"missing_files\"")
report, _ = json.JSONDecoder().raw_decode(text[i:])
assert report["missing_files"] == [], report
assert report["missing_bins"] == [], report
assert report["secrets_ok"] is True, report
assert report["slots_ok"] is True, report
assert report["failover_chain"] == ["local", "groq"], report
assert report["workload_lock_active"] is True, report
PY
then pass "apply final gate report is healthy"; else fail "apply final gate report is healthy"; fi

# check-only on the applied tree passes and reports good secrets/slots
rm -f "$HOME1/.local/state/aicore/active_workload"
CHECK_OUT="$TMP/check.out"
env -u AOSP_ROOT HOME="$HOME1" OVERPULSE_REPO_ROOT="$REPO_TMP" bash "$SCRIPT" --check-only > "$CHECK_OUT" 2>&1
check_contains "check-only prints GATE_PASS" "$CHECK_OUT" "GATE_PASS"
if python3 - "$CHECK_OUT" <<'PY'
import json, sys
text = open(sys.argv[1], encoding="utf-8").read()
report, _ = json.JSONDecoder().raw_decode(text)
assert report["missing_files"] == [] and report["missing_bins"] == [], report
assert report["secrets_ok"] is True and report["secret_notes"] == [], report
assert report["quoted_env_warnings"] == [{"line": 1, "key": "GROQ_API_KEY"}], report
assert report["slots_ok"] is True and report["failover_chain"] == ["local", "groq"], report
assert report["workload_lock_active"] is False, report
PY
then pass "check-only gate report is healthy"; else fail "check-only gate report is healthy"; fi

# Gate fails on loosened secret mode and on a missing required file
chmod 0644 "$CFG1/cloud-keys.env"
run_capture "check-only fails on loose secret mode" 1 env -u AOSP_ROOT HOME="$HOME1" OVERPULSE_REPO_ROOT="$REPO_TMP" bash "$SCRIPT" --check-only
check_contains "gate reports secret mode note" "$TMP/cmd.out" "cloud-keys.env:mode=0o644"
chmod 0600 "$CFG1/cloud-keys.env"
rm -f "$HOME1/overpulse-os-stage/system/etc/overpulse/desktop/zorin-layout.json"
run_capture "check-only fails on missing staged file" 1 env -u AOSP_ROOT HOME="$HOME1" OVERPULSE_REPO_ROOT="$REPO_TMP" bash "$SCRIPT" --check-only
check_contains "gate lists missing zorin layout" "$TMP/cmd.out" "zorin-layout.json"

printf 'result: %d passed, %d failed\n' "$PASSED" "$FAILED"
[ "$FAILED" -eq 0 ]
