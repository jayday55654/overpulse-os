#!/usr/bin/env bash
# Self-test for overpulse-agent-master.sh (apply, check-only, CLI, Hub sync, AOSP).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
SCRIPT="$REPO/overpulse-agent-master.sh"
TMP="$(mktemp -d)"
MOCK_PID=""
cleanup() {
  if [ -n "${MOCK_PID:-}" ]; then
    kill "$MOCK_PID" 2>/dev/null || true
    wait "$MOCK_PID" 2>/dev/null || true
  fi
  rm -rf "$TMP"
}
trap cleanup EXIT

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
    sed -n '1,20p' "$TMP/cmd.out" >&2
  fi
}

[ -x "$SCRIPT" ] || fail "overpulse-agent-master.sh is not executable"
bash -n "$SCRIPT" && pass "overpulse-agent-master.sh parses" || fail "overpulse-agent-master.sh syntax"

# Help and bad arguments
HELP_HOME="$TMP/help-home"
run_capture "--help exits 0" 0 env -u AOSP_ROOT HOME="$HELP_HOME" OVERPULSE_REPO_ROOT="$TMP/no-repo" bash "$SCRIPT" --help
check_contains "--help prints usage" "$TMP/cmd.out" "Usage: overpulse-agent-master.sh"
check_contains "--help lists PlayHub overrides" "$TMP/cmd.out" "OVERPULSE_PLAYHUB_DIR"
check "--help writes nothing" test ! -e "$HELP_HOME"
run_capture "unknown mode exits 2" 2 env -u AOSP_ROOT HOME="$HELP_HOME" OVERPULSE_REPO_ROOT="$TMP/no-repo" bash "$SCRIPT" --bogus
check "unknown mode writes nothing" test ! -e "$HELP_HOME"

# Synthetic repo with canonical Hub UI + matching embedded block and desktop generator
REPO_TMP="$TMP/repo"
mkdir -p "$REPO_TMP/hub-ui"
cat > "$REPO_TMP/hub-ui/index.html" <<'HTML'
<!doctype html>
<html lang="en">
<head><style>.op-desktop-dock { position: fixed; }
body[data-ui-mode="phone-hud"] .op-desktop-shell { display: none !important; }
body[data-ui-mode="desktop-hub"] .op-desktop-shell { display: block; }
</style></head>
<body data-mode="desktop" data-ui-mode="desktop-hub"><div class="op-desktop-dock"></div></body>
</html>
HTML
cp "$REPO/overpulse-desktop-master.sh" "$REPO_TMP/overpulse-desktop-master.sh"
chmod +x "$REPO_TMP/overpulse-desktop-master.sh"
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

# Check-only mode is read-only
CO_HOME="$TMP/co-home"
CO_JSON="$TMP/check-only.json"
env -u AOSP_ROOT HOME="$CO_HOME" OVERPULSE_REPO_ROOT="$REPO_TMP" bash "$SCRIPT" --check-only > "$CO_JSON"
if python3 - "$CO_JSON" "$CO_HOME" <<'PY'
import json, sys
from pathlib import Path
r = json.load(open(sys.argv[1], encoding="utf-8"))
assert r["stage_exists"] is False, r
assert r["workload_lock_active"] is False, r
assert r["secret_modes"] == {}, r
assert r["ultron_8081"] == "unreachable", r
assert set(r["script_syntax"]) >= {"overpulse-ai-route", "overpulse-convert", "overpulse-pack-release"}, r
assert not Path(sys.argv[2]).exists(), "check-only created files"
PY
then pass "check-only audit is valid JSON and read-only"; else fail "check-only audit is valid JSON and read-only"; fi

# Seed a home: user slots with aliases/custom fields, a stage default that must not win,
# quoted env key with loose mode, and stage secrets that must be removed.
HOME1="$TMP/home"
STAGE1="$HOME1/overpulse-os-stage"
CFG1="$HOME1/.config/overpulse"
mkdir -p "$HOME1/.local/share/aicore" "$CFG1/aicore" "$STAGE1/system/etc/overpulse/aicore"
cat > "$HOME1/.local/share/aicore/slots.json" <<'JSON'
{
  "endpoint": "http://127.0.0.1:9999/v1",
  "user_pref": {"layout": "keep-top"},
  "active_slot": "groq_fast",
  "failover_chain": ["command", "groq_fast", "gemini_flash", "openrouter_free"],
  "slots": {
    "groq": {"endpoint": "https://example.com/bad", "model": "user-model", "custom_note": "keep-me"},
    "command": {"endpoint": "http://127.0.0.1:9999/v1", "model": "my-local"}
  }
}
JSON
cat > "$STAGE1/system/etc/overpulse/ai-slots.json" <<'JSON'
{
  "active_slot": "local",
  "failover_chain": ["local"],
  "slots": {
    "groq": {"provider": "groq", "endpoint": "https://api.groq.com/openai/v1", "model": "stage-model", "env_key": "GROQ_API_KEY"}
  }
}
JSON
printf 'GROQ_API_KEY="quoted-key"\n' > "$CFG1/cloud-keys.env"
chmod 0644 "$CFG1/cloud-keys.env"
printf 'GROQ_API_KEY=stage-secret\n' > "$STAGE1/system/etc/overpulse/cloud-keys.env"
printf '{"verified":true}\n' > "$STAGE1/system/etc/overpulse/play-certification.json"

# Seed an AOSP tree for optional wiring.
AOSP="$TMP/aosp"
mkdir -p "$AOSP/packages/apps" "$AOSP/device/overpulse/arm64"
printf 'PRODUCT_NAME := overpulse_arm64\n' > "$AOSP/device/overpulse/arm64/overpulse_arm64.mk"

ENV_APPLY=(env HOME="$HOME1" OVERPULSE_REPO_ROOT="$REPO_TMP" AOSP_ROOT="$AOSP" OVERPULSE_VERSION="2.5-agent")
"${ENV_APPLY[@]}" bash "$SCRIPT" > "$TMP/apply.log" 2>&1 && pass "apply mode completes" || { fail "apply mode completes"; sed -n '1,40p' "$TMP/apply.log" >&2; }

check "cloud-keys.env exists" test -f "$CFG1/cloud-keys.env"
check "play-certification.json exists" test -f "$CFG1/play-certification.json"
check "cloud-keys.env mode is 600" test "$(stat -c %a "$CFG1/cloud-keys.env")" = 600
check "play-certification.json mode is 600" test "$(stat -c %a "$CFG1/play-certification.json")" = 600
check_contains "existing key value kept" "$CFG1/cloud-keys.env" 'GROQ_API_KEY="quoted-key"'
check "stage cloud-keys removed" test ! -e "$STAGE1/system/etc/overpulse/cloud-keys.env"
check "stage play-certification removed" test ! -e "$STAGE1/system/etc/overpulse/play-certification.json"
check "backups were created" bash -c "find '$HOME1/.local/state/overpulse/agent-backups' -type f | grep -q ."

# Slots merge: user wins over stage, aliases map, bad endpoint repaired, custom fields kept.
if python3 - "$HOME1/.local/share/aicore/slots.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["schema"] == "overpulse-ai-slots-v1", d
assert d["endpoint"] == "http://127.0.0.1:9999/v1", d
assert d["user_pref"] == {"layout": "keep-top"}, d
assert d["active_slot"] == "groq", d
assert d["failover_chain"] == ["local", "groq", "gemini", "openrouter"], d
s = d["slots"]
assert s["groq"]["model"] == "user-model", s["groq"]
assert s["groq"]["endpoint"] == "https://api.groq.com/openai/v1", s["groq"]
assert s["groq"]["label"] == "Groq Cloud" and s["groq"]["provider"] == "groq", s["groq"]
assert s["groq"]["env_key"] == "GROQ_API_KEY", s["groq"]
assert s["groq"]["custom_note"] == "keep-me", s["groq"]
assert s["local"]["endpoint"] == "http://127.0.0.1:9999/v1", s["local"]
assert s["local"]["model"] == "my-local", s["local"]
assert s["local"]["provider"] == "local" and s["local"]["label"] == "Local Ultron", s["local"]
assert s["gemini"]["provider"] == "gemini" and s["gemini"]["endpoint"] == "https://generativelanguage.googleapis.com/v1beta/openai", s["gemini"]
assert s["openrouter"]["provider"] == "openrouter" and s["openrouter"]["endpoint"] == "https://openrouter.ai/api/v1", s["openrouter"]
assert s["openrouter"]["env_key"] == "OPENROUTER_API_KEY", s["openrouter"]
PY
then pass "slots canonicalized with user precedence and custom fields"; else fail "slots canonicalized with user precedence and custom fields"; fi
for sf in "$HOME1/.local/share/aicore/slots.json" "$CFG1/aicore/slots.json" "$STAGE1/system/etc/overpulse/aicore/slots.json" "$STAGE1/system/etc/overpulse/ai-slots.json"; do
  check "slots mode is 644: ${sf#$HOME1/}" test "$(stat -c %a "$sf")" = 644
  if [ "$sf" = "$HOME1/.local/share/aicore/slots.json" ]; then continue; fi
  check "slots synced: ${sf#$HOME1/}" cmp -s "$HOME1/.local/share/aicore/slots.json" "$sf"
done

# Staged config files and user copies.
check_exists_json() {
  local desc="$1" file="$2"
  if [ -f "$file" ] && python3 -m json.tool "$file" >/dev/null 2>&1; then pass "$desc"; else fail "$desc"; fi
}
for f in dex-parity.json desktop-theme.json zorin-layout.json; do
  check_exists_json "staged desktop/$f is valid JSON" "$STAGE1/system/etc/overpulse/desktop/$f"
  check_exists_json "user config $f is valid JSON" "$CFG1/$f"
done
for f in hub-manifest.json dex-parity.json control-center.json audio-eq.json; do
  check_exists_json "staged etc/$f is valid JSON" "$STAGE1/system/etc/overpulse/$f"
done
for f in hub-manifest.json control-center.json audio-eq.json; do
  check_exists_json "user config $f is valid JSON" "$CFG1/$f"
done
check_exists_json "staged Filee manifest is valid JSON" "$STAGE1/system/etc/overpulse/linux/addons/filee/manifest.json"
check "linux rootfs slot marker exists" test -f "$STAGE1/system/etc/overpulse/linux/README.slot"
if python3 - "$STAGE1/system/etc/overpulse" <<'PY'
import json, sys
from pathlib import Path
etc = Path(sys.argv[1])
dex = json.loads((etc / "desktop/dex-parity.json").read_text("utf-8"))
assert dex["secondary_home_package"] == "com.overpulse.desktop"
assert dex["secondary_home_activity"].endswith("/.ui.OverPulseDesktopActivity")
assert dex["respect_samsung_dex"] is True and dex["auto_enter_on_external_display"] is False
root_dex = json.loads((etc / "dex-parity.json").read_text("utf-8"))
assert root_dex == dex
hub = json.loads((etc / "hub-manifest.json").read_text("utf-8"))
assert hub["separate_hud_state"] is True and hub["ui_modes"] == ["phone-hud", "desktop-hub"]
assert hub["playhub_package"] == "com.overpulse.playhub", hub
assert hub["playhub_activity"] == "com.overpulse.playhub/.MainActivity", hub
ctrl = json.loads((etc / "control-center.json").read_text("utf-8"))
assert {"relaxed", "music", "gaming", "performance"} <= set(ctrl["profiles"])
audio = json.loads((etc / "audio-eq.json").read_text("utf-8"))
assert bool(audio["presets"])
theme = json.loads((etc / "desktop/desktop-theme.json").read_text("utf-8"))
assert theme["preset"] == "pxs-holo-clay" and theme["dock"]["centered"] is True
zorin = json.loads((etc / "desktop/zorin-layout.json").read_text("utf-8"))
assert zorin["preset_id"] == "zorin-hybrid" and zorin["workload_guard"]["defer_optimizer_during_gaming"] is True
filee = json.loads((etc / "linux/addons/filee/manifest.json").read_text("utf-8"))
assert filee["id"] == "filee" and filee["wrapper"] == "overpulse-convert" and filee["defer_on_workload_lock"] is True
launcher = json.loads((etc / "launcher-config.json").read_text("utf-8"))
assert launcher["home_package"] == "com.overpulse.launcher", launcher
assert launcher["home_activity"] == "com.overpulse.launcher/.MainActivity", launcher
assert launcher["playhub_package"] == "com.overpulse.playhub" and launcher["playhub_activity"] == "com.overpulse.playhub/.MainActivity", launcher
pc_compat = json.loads((etc / "pc_compat.json").read_text("utf-8"))
assert pc_compat["compat"] == "unified" and pc_compat["status"] == "ready", pc_compat
PY
then pass "staged configs have expected fields"; else fail "staged configs have expected fields"; fi
for f in "$STAGE1/system/etc/overpulse/launcher-config.json" \
  "$STAGE1/system/etc/overpulse/pc_compat.json" \
  "$STAGE1/system/etc/overpulse/overpulse-system.prop" \
  "$STAGE1/system/etc/init/init.overpulse.rc" \
  "$STAGE1/system/etc/permissions/android.software.freeform_window_management.xml" \
  "$STAGE1/system_ext/etc/permissions/privapp-permissions-overpulse.xml" \
  "$STAGE1/system/etc/overpulse/desktop/surface-gating.css"; do
  check "staged file exists: ${f#$STAGE1/}" test -s "$f"
done
check "staged init.overpulse.rc passes init rc validation" \
  bash "$HERE/validate-init-rc.sh" "$STAGE1/system/etc/init/init.overpulse.rc"
check_contains "staged init.overpulse.rc keeps setenv in service block" \
  "$STAGE1/system/etc/init/init.overpulse.rc" '    setenv HOME /data/local/overpulse'
check_contains "staged init.overpulse.rc sets shell seclabel" \
  "$STAGE1/system/etc/init/init.overpulse.rc" '    seclabel u:r:shell:s0'

# Tool mirror and syntax
TOOLS="overpulse-desktop-mode overpulse-ai-route overpulse-ai-slot overpulse-pc-compat overpulse-convert overpulse-ultron-audit overpulse-optimize overpulse-first-boot overpulse-pack-release overpulse-fetch-models overpulse-fetch-models.sh overpulse-set-home"
for tool in $TOOLS; do
  check "$tool staged and executable" test -x "$STAGE1/system/bin/$tool"
  check "$tool mirrored and executable" test -x "$HOME1/bin/$tool"
  check "$tool passes bash -n" bash -n "$STAGE1/system/bin/$tool"
done
# Byte-for-byte drift checks against canonical repo sources.
check "drift: first-boot staged copy" cmp -s "$REPO/bin/overpulse-first-boot" "$STAGE1/system/bin/overpulse-first-boot"
check "drift: first-boot user copy" cmp -s "$REPO/bin/overpulse-first-boot" "$HOME1/bin/overpulse-first-boot"
check "drift: set-home staged copy" cmp -s "$REPO/bin/overpulse-set-home" "$STAGE1/system/bin/overpulse-set-home"
check "drift: set-home user copy" cmp -s "$REPO/bin/overpulse-set-home" "$HOME1/bin/overpulse-set-home"
check "drift: fetch-models staged copy" cmp -s "$REPO/bin/overpulse-fetch-models.sh" "$STAGE1/system/bin/overpulse-fetch-models"
check "drift: fetch-models.sh staged copy" cmp -s "$REPO/bin/overpulse-fetch-models.sh" "$STAGE1/system/bin/overpulse-fetch-models.sh"
check "drift: fetch-models user copy" cmp -s "$REPO/bin/overpulse-fetch-models.sh" "$HOME1/bin/overpulse-fetch-models.sh"
for canonical in overpulse-ai-slot overpulse-ultron-audit overpulse-optimize overpulse-pack-release; do
  check "drift: $canonical staged copy" cmp -s "$REPO/bin/$canonical" "$STAGE1/system/bin/$canonical"
  check "drift: $canonical user copy" cmp -s "$REPO/bin/$canonical" "$HOME1/bin/$canonical"
done
check_contains "ai-route sets NO_PROXY for loopback" "$STAGE1/system/bin/overpulse-ai-route" 'NO_PROXY'
check_contains "ultron audit checks 8080 first" "$STAGE1/system/bin/overpulse-ultron-audit" 'for port in (8080, 8081)'

TOOL_ENV=(env HOME="$HOME1" OVERPULSE_STAGE_ROOT="$STAGE1")
LOCK1="$HOME1/.local/state/aicore/active_workload"

# Desktop mode: dock connect/disconnect, workload deferral
run_capture "desktop status starts in phone mode" 0 "${TOOL_ENV[@]}" "$HOME1/bin/overpulse-desktop-mode" status
if python3 - "$TMP/cmd.out" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["mode"] == "phone" and d["external_display"] == "disconnected" and d["workload_lock"] is False, d
assert d["phone_hud"] == "active" and d["ui_mode"] == "phone-hud", d
PY
then pass "desktop status JSON is correct"; else fail "desktop status JSON is correct"; fi
run_capture "dock-connect ok" 0 "${TOOL_ENV[@]}" "$HOME1/bin/overpulse-desktop-mode" dock-connect
check_contains "dock-connect reports desktop" "$TMP/cmd.out" '"mode":"desktop"'
check_contains "dock-connect sets desktop state" "$HOME1/.local/state/overpulse/desktop-mode.state" "desktop"
check_contains "dock-connect suspends phone hud state" "$HOME1/.local/state/overpulse/phone-hud.state" "suspended"
run_capture "dock-disconnect ok" 0 "${TOOL_ENV[@]}" "$HOME1/bin/overpulse-desktop-mode" dock-disconnect
check_contains "dock-disconnect reports phone" "$TMP/cmd.out" '"mode":"phone"'
check_contains "dock-disconnect sets phone state" "$HOME1/.local/state/overpulse/desktop-mode.state" "phone"
check_contains "dock-disconnect restores phone hud state" "$HOME1/.local/state/overpulse/phone-hud.state" "active"
run_capture "desktop mode switch ok" 0 "${TOOL_ENV[@]}" "$HOME1/bin/overpulse-desktop-mode" desktop
check_contains "mode state is desktop" "$HOME1/.local/state/overpulse/desktop-mode.state" "desktop"
check_contains "mode switch suspends phone hud state" "$HOME1/.local/state/overpulse/phone-hud.state" "suspended"

mkdir -p "$(dirname "$LOCK1")"
printf 'gaming\n' > "$LOCK1"
run_capture "dock-connect defers during workload lock" 0 "${TOOL_ENV[@]}" "$HOME1/bin/overpulse-desktop-mode" dock-connect
check_contains "dock-connect deferral JSON" "$TMP/cmd.out" '"status":"deferred"'
run_capture "linux mode defers during workload lock" 0 "${TOOL_ENV[@]}" "$HOME1/bin/overpulse-desktop-mode" linux
check_contains "linux mode deferral JSON" "$TMP/cmd.out" '"status":"deferred"'
run_capture "status reports active workload lock" 0 "${TOOL_ENV[@]}" "$HOME1/bin/overpulse-desktop-mode" status
check_contains "status workload_lock true" "$TMP/cmd.out" '"workload_lock":true'

# AI slot/route
run_capture "ai-slot list works" 0 "${TOOL_ENV[@]}" "$HOME1/bin/overpulse-ai-slot" list
check_contains "ai-slot marks active groq" "$TMP/cmd.out" "* groq"
run_capture "ai-slot use local works" 0 "${TOOL_ENV[@]}" "$HOME1/bin/overpulse-ai-slot" use local
check_contains "ai-slot reports active local" "$TMP/cmd.out" "active_slot=local"
run_capture "ai-route chain works" 0 "${TOOL_ENV[@]}" "$HOME1/bin/overpulse-ai-route" chain
[ "$(cat "$TMP/cmd.out")" = "local -> groq -> gemini -> openrouter" ] && pass "ai-route chain text" || fail "ai-route chain text"
run_capture "ai-route ask defers during workload lock" 0 "${TOOL_ENV[@]}" "$HOME1/bin/overpulse-ai-route" ask hello
check_contains "ai-route ask deferral JSON" "$TMP/cmd.out" '"status":"deferred"'

# PC compat, converter, optimizer, audit
run_capture "pc-compat launch defers during workload lock" 0 "${TOOL_ENV[@]}" "$HOME1/bin/overpulse-pc-compat" launch
check_contains "pc-compat deferral JSON" "$TMP/cmd.out" '"status":"deferred"'
run_capture "convert defers during workload lock" 0 "${TOOL_ENV[@]}" "$HOME1/bin/overpulse-convert" input.png pdf
check_contains "convert deferral JSON" "$TMP/cmd.out" '"status":"deferred"'
run_capture "optimize defers during workload lock" 0 "${TOOL_ENV[@]}" "$HOME1/bin/overpulse-optimize"
check_contains "optimize deferral JSON" "$TMP/cmd.out" '"status":"deferred"'
run_capture "ultron audit runs with lock active" 0 "${TOOL_ENV[@]}" "$HOME1/bin/overpulse-ultron-audit"
if python3 - "$TMP/cmd.out" <<'PY'
import json, sys
r = json.load(open(sys.argv[1]))
assert r["workload_lock_active"] is True, r
assert r["dex_parity_staged"] is True and r["dual_slots_staged"] is True and r["filee_addon_staged"] is True, r
assert isinstance(r["ultron_reachable"], bool), r
for name, st in r["tools"].items():
    assert st["in_bin"] and st["in_stage"] and st["executable"], (name, st)
PY
then pass "ultron audit JSON reports staged pieces"; else fail "ultron audit JSON reports staged pieces"; fi

rm -f "$LOCK1"

# Separate Phone HUD and desktop state files, Samsung DeX deferral, and --force.
run_capture "phone mode restores phone hud" 0 "${TOOL_ENV[@]}" "$HOME1/bin/overpulse-desktop-mode" phone
check_contains "phone mode state is phone" "$HOME1/.local/state/overpulse/desktop-mode.state" "phone"
check_contains "phone mode hud is active" "$HOME1/.local/state/overpulse/phone-hud.state" "active"
run_capture "status shows phone-hud surface" 0 "${TOOL_ENV[@]}" "$HOME1/bin/overpulse-desktop-mode" status
check_contains "status ui_mode phone-hud" "$TMP/cmd.out" '"ui_mode":"phone-hud"'
run_capture "samsung dex defers dock-connect" 0 env HOME="$HOME1" OVERPULSE_STAGE_ROOT="$STAGE1" OVERPULSE_DEX_TARGET=1 "$HOME1/bin/overpulse-desktop-mode" dock-connect
check_contains "dex deferral JSON reason" "$TMP/cmd.out" '"reason":"samsung_dex_target"'
check_contains "dex deferral keeps phone mode" "$HOME1/.local/state/overpulse/desktop-mode.state" "phone"
check_contains "dex deferral keeps phone hud" "$HOME1/.local/state/overpulse/phone-hud.state" "active"
run_capture "samsung dex desktop command defers" 0 env HOME="$HOME1" OVERPULSE_STAGE_ROOT="$STAGE1" OVERPULSE_DEX_TARGET=1 "$HOME1/bin/overpulse-desktop-mode" desktop
check_contains "desktop dex deferral JSON reason" "$TMP/cmd.out" '"reason":"samsung_dex_target"'
check_contains "desktop dex deferral keeps phone mode" "$HOME1/.local/state/overpulse/desktop-mode.state" "phone"
run_capture "samsung dex --force enters desktop" 0 env HOME="$HOME1" OVERPULSE_STAGE_ROOT="$STAGE1" OVERPULSE_DEX_TARGET=1 "$HOME1/bin/overpulse-desktop-mode" dock-connect --force
check_contains "dex force returns desktop ok" "$TMP/cmd.out" '"status":"ok","mode":"desktop"'
check_contains "dex force sets desktop state" "$HOME1/.local/state/overpulse/desktop-mode.state" "desktop"
check_contains "dex force suspends phone hud state" "$HOME1/.local/state/overpulse/phone-hud.state" "suspended"
run_capture "status shows desktop-hub surface" 0 "${TOOL_ENV[@]}" "$HOME1/bin/overpulse-desktop-mode" status
check_contains "status ui_mode desktop-hub" "$TMP/cmd.out" '"ui_mode":"desktop-hub"'
run_capture "phone mode after dex force" 0 "${TOOL_ENV[@]}" "$HOME1/bin/overpulse-desktop-mode" phone
run_capture "playhub command runs" 0 "${TOOL_ENV[@]}" "$HOME1/bin/overpulse-desktop-mode" playhub
check_contains "playhub command reports package" "$TMP/cmd.out" '"launched":"com.overpulse.playhub"'

# Local Ultron traffic bypasses system proxies and never receives cloud keys.
PROXY_PORT="$(python3 - <<'PY'
import socket
s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()
PY
)"
MOCK_LOG="$TMP/mock-requests.log"
python3 - "$PROXY_PORT" "$MOCK_LOG" <<'PY' >"$TMP/mock-server.log" 2>&1 &
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer

port, log_path = int(sys.argv[1]), sys.argv[2]

class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        self.rfile.read(length)
        with open(log_path, "a", encoding="utf-8") as fh:
            fh.write(json.dumps({"path": self.path, "auth": self.headers.get("Authorization", "")}) + "\n")
        body = json.dumps({"choices": [{"message": {"content": "pong-local"}}]}).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass

HTTPServer(("127.0.0.1", port), Handler).serve_forever()
PY
MOCK_PID=$!
for _ in $(seq 1 50); do
  if python3 - "$PROXY_PORT" <<'PY'
import socket, sys
try:
    s = socket.create_connection(("127.0.0.1", int(sys.argv[1])), timeout=0.2); s.close()
except OSError:
    sys.exit(1)
PY
  then break; fi
  sleep 0.1
done
for host in 127.0.0.1 localhost; do
  cat > "$TMP/proxy-slots-$host.json" <<JSON
{"schema":"overpulse-ai-slots-v1","endpoint":"http://$host:$PROXY_PORT/v1","failover_chain":["local"],"active_slot":"local","slots":{"local":{"label":"Local Ultron","provider":"local","endpoint":"http://$host:$PROXY_PORT/v1","model":"ultron-local","env_key":""}}}
JSON
  run_capture "ai-route $host bypasses dead proxy" 0 env HOME="$HOME1" OVERPULSE_SLOTS_JSON="$TMP/proxy-slots-$host.json" OVERPULSE_CLOUD_KEYS="$TMP/none.env" http_proxy="http://127.0.0.1:1" https_proxy="http://127.0.0.1:1" HTTP_PROXY="http://127.0.0.1:1" HTTPS_PROXY="http://127.0.0.1:1" ALL_PROXY="http://127.0.0.1:1" no_proxy="" NO_PROXY="" "$HOME1/bin/overpulse-ai-route" ask "ping"
  check_contains "ai-route $host local response" "$TMP/cmd.out" '"response": "pong-local"'
done
check_contains "local mock saw chat path" "$MOCK_LOG" '"path": "/v1/chat/completions"'
check_contains "local mock saw no auth header" "$MOCK_LOG" '"auth": ""'
: > "$MOCK_LOG"
cat > "$TMP/proxy-slots-keyed.json" <<JSON
{"schema":"overpulse-ai-slots-v1","endpoint":"http://127.0.0.1:$PROXY_PORT/v1","failover_chain":["local"],"active_slot":"local","slots":{"local":{"label":"Loopback with keyed provider","provider":"openrouter","endpoint":"http://127.0.0.1:$PROXY_PORT/v1","model":"loopback-model","env_key":"GROQ_API_KEY"}}}
JSON
run_capture "ai-route keyed loopback still succeeds" 0 env HOME="$HOME1" OVERPULSE_SLOTS_JSON="$TMP/proxy-slots-keyed.json" OVERPULSE_CLOUD_KEYS="$TMP/none.env" GROQ_API_KEY="sk-loopback-secret" http_proxy="http://127.0.0.1:1" https_proxy="http://127.0.0.1:1" HTTP_PROXY="http://127.0.0.1:1" HTTPS_PROXY="http://127.0.0.1:1" ALL_PROXY="http://127.0.0.1:1" no_proxy="" NO_PROXY="" "$HOME1/bin/overpulse-ai-route" ask "ping"
check_contains "keyed loopback local response" "$TMP/cmd.out" '"response": "pong-local"'
check_contains "keyed loopback mock saw no auth header" "$MOCK_LOG" '"auth": ""'
if grep -qF 'sk-loopback-secret' "$MOCK_LOG"; then fail "keyed loopback never receives cloud key"; else pass "keyed loopback never receives cloud key"; fi
kill "$MOCK_PID" 2>/dev/null || true
wait "$MOCK_PID" 2>/dev/null || true
MOCK_PID=""

run_capture "pc-compat launch ok without lock" 0 "${TOOL_ENV[@]}" "$HOME1/bin/overpulse-pc-compat" launch
check_contains "pc-compat launch JSON" "$TMP/cmd.out" '"action":"launch"'
run_capture "pc-compat status ok" 0 "${TOOL_ENV[@]}" "$HOME1/bin/overpulse-pc-compat" status
if python3 - "$TMP/cmd.out" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["schema"] == "overpulse-pc-compat-v1", d
assert d["compat"] == "unified" and d["status"] == "ready", d
PY
then pass "pc-compat status reports unified compat"; else fail "pc-compat status reports unified compat"; fi
rm -f "$HOME1/.local/state/overpulse/optimizer-state.json"
run_capture "optimize first pass runs" 0 "${TOOL_ENV[@]}" "$HOME1/bin/overpulse-optimize"
check_contains "optimize first pass status" "$TMP/cmd.out" '"status": "optimized"'
run_capture "optimize second pass runs" 0 "${TOOL_ENV[@]}" "$HOME1/bin/overpulse-optimize"
check_contains "optimize second pass is noop" "$TMP/cmd.out" '"status": "noop_optimal"'
set +e
"${TOOL_ENV[@]}" "$HOME1/bin/overpulse-convert" input.png pdf > "$TMP/cmd.out" 2>&1
rc=$?
set -e
if [ "$rc" -eq 1 ] && grep -qF "Filee CLI not installed" "$TMP/cmd.out"; then pass "convert reports missing Filee CLI"; else fail "convert reports missing Filee CLI"; fi

# First boot copies staged configs and tools into a fresh home
HOME2="$TMP/home2"
env HOME="$HOME2" OVERPULSE_STAGE_ROOT="$STAGE1" "$HOME1/bin/overpulse-first-boot"
check "first-boot copies user slots" test -f "$HOME2/.local/share/aicore/slots.json"
check "first-boot copies dex parity" test -f "$HOME2/.config/overpulse/dex-parity.json"
check "first-boot copies desktop theme" test -f "$HOME2/.config/overpulse/desktop-theme.json"
check "first-boot copies zorin layout" test -f "$HOME2/.config/overpulse/zorin-layout.json"
check "first-boot copies hub manifest" test -f "$HOME2/.config/overpulse/hub-manifest.json"
check "first-boot copies control center" test -f "$HOME2/.config/overpulse/control-center.json"
check "first-boot copies audio eq" test -f "$HOME2/.config/overpulse/audio-eq.json"
check "first-boot copies editable tools" test -x "$HOME2/bin/overpulse-convert"
check "first-boot copies desktop mode tool" test -x "$HOME2/bin/overpulse-desktop-mode"
check "first-boot seeds canonical set-home" cmp -s "$REPO/bin/overpulse-set-home" "$HOME2/bin/overpulse-set-home"
check "first-boot seeds canonical fetch-models.sh" cmp -s "$REPO/bin/overpulse-fetch-models.sh" "$HOME2/bin/overpulse-fetch-models.sh"
check "first-boot seeds canonical first-boot" cmp -s "$REPO/bin/overpulse-first-boot" "$HOME2/bin/overpulse-first-boot"
check "first-boot seeds canonical optimize" cmp -s "$REPO/bin/overpulse-optimize" "$HOME2/bin/overpulse-optimize"
check "first-boot seeds canonical pack-release" cmp -s "$REPO/bin/overpulse-pack-release" "$HOME2/bin/overpulse-pack-release"
check_contains "first-boot seeds desktop-mode.state" "$HOME2/.local/state/overpulse/desktop-mode.state" "phone"
check_contains "first-boot seeds phone-hud.state" "$HOME2/.local/state/overpulse/phone-hud.state" "active"
check_contains "first-boot seeds external-display.state" "$HOME2/.local/state/overpulse/external-display.state" "disconnected"
check_contains "first-boot seeds control-mode.state" "$HOME2/.local/state/overpulse/control-mode.state" "auto"
check_contains "first-boot seeds audio-eq.state" "$HOME2/.local/state/overpulse/audio-eq.state" "balanced"

# Pack release: NUL-safe filenames, secret exclusion, checksum validation, bad version
printf 'spaced content\n' > "$STAGE1/system/etc/overpulse/space test.txt"
RELEASES="$TMP/releases"
list_archive() {
  case "$1" in
    *.tar.zst) zstd -dc "$1" | tar -tf - ;;
    *) tar -tzf "$1" ;;
  esac
}
run_capture "pack-release succeeds" 0 env HOME="$HOME1" OVERPULSE_STAGE_ROOT="$STAGE1" OVERPULSE_RELEASE_OUT="$RELEASES" "$HOME1/bin/overpulse-pack-release" 2.5-agent
ARCHIVE="$(find "$RELEASES" -maxdepth 1 -type f \( -name 'overpulse-os-2.5-agent-*.tar.gz' -o -name 'overpulse-os-2.5-agent-*.tar.zst' \) | head -n 1)"
check "archive and sha256 exist" test -s "$ARCHIVE" -a -s "${ARCHIVE}.sha256"
check "archive sha256 verifies" bash -c "cd '$RELEASES' && sha256sum -c '$(basename "$ARCHIVE").sha256' >/dev/null"
if list_archive "$ARCHIVE" | grep -F 'space test.txt' >/dev/null; then pass "archive keeps spaced filename"; else fail "archive keeps spaced filename"; fi
if list_archive "$ARCHIVE" | grep -qE 'cloud-keys\.env|play-certification\.json'; then fail "archive excludes secrets"; else pass "archive excludes secrets"; fi
if [ -f "$STAGE1/SHA256SUMS" ] && ! grep -qE 'cloud-keys\.env|play-certification\.json' "$STAGE1/SHA256SUMS" && (cd "$STAGE1" && sha256sum -c SHA256SUMS >/dev/null); then
  pass "stage checksums verify and exclude secrets"
else
  fail "stage checksums verify and exclude secrets"
fi
set +e
env HOME="$HOME1" OVERPULSE_STAGE_ROOT="$STAGE1" OVERPULSE_RELEASE_OUT="$RELEASES" "$HOME1/bin/overpulse-pack-release" 'bad/version' > "$TMP/cmd.out" 2>&1
rc=$?
set -e
[ "$rc" -eq 2 ] && pass "pack-release rejects bad version" || fail "pack-release rejects bad version"

# Hub UI polish updates canonical + embedded together
check_contains "Hub UI polish marker added" "$REPO_TMP/hub-ui/index.html" "/* overpulse-desktop-polish-v2 */"
check_contains "Hub UI polish CSS scoped" "$REPO_TMP/hub-ui/index.html" '@media (min-width:981px){body[data-ui-mode="desktop-hub"],body[data-mode="desktop"]'
check_contains "Hub UI polish gates phone HUD" "$REPO_TMP/hub-ui/index.html" 'body[data-ui-mode="desktop-hub"] .op-phone-hud{display:none !important;}'
if python3 - "$REPO_TMP/hub-ui/index.html" "$REPO_TMP/overpulse-all-in.sh" <<'PY'
import sys
from pathlib import Path
html = Path(sys.argv[1]).read_text("utf-8")
text = Path(sys.argv[2]).read_text("utf-8")
start = "cat <<'HTMLEOF' > \"$HUB_DIR/index.html\"\n"
assert start in text
body = text.split(start, 1)[1].split("\nHTMLEOF\n", 1)[0] + "\n"
assert body == html, "embedded index.html differs"
PY
then pass "Hub UI embedded copy stays synced"; else fail "Hub UI embedded copy stays synced"; fi

# AOSP wiring: device common tools/configs, unified mk, generator package, inherit lines
check "AOSP desktop Android.bp uses Java sources" bash -c "grep -qF 'srcs: [\"src/**/*.java\"]' '$AOSP/vendor/overpulse/packages/apps/OverPulseDesktop/Android.bp' && ! grep -qF '*.kt' '$AOSP/vendor/overpulse/packages/apps/OverPulseDesktop/Android.bp'"
check "AOSP desktop activity exists" test -f "$AOSP/vendor/overpulse/packages/apps/OverPulseDesktop/src/com/overpulse/desktop/OverPulseDesktopActivity.java"
check "AOSP desktop shell asset exists" test -f "$AOSP/vendor/overpulse/packages/apps/OverPulseDesktop/assets/desktop-shell.html"
check "AOSP desktop mk exists" test -f "$AOSP/device/overpulse/common/overpulse_desktop.mk"
check "AOSP legacy Kotlin scaffold not written" test ! -e "$AOSP/packages/apps/OverPulseDesktop/Android.bp"
for tool in overpulse-desktop-mode overpulse-ai-route overpulse-ai-slot overpulse-pc-compat overpulse-convert overpulse-ultron-audit overpulse-optimize overpulse-pack-release overpulse-first-boot; do
  check "AOSP device tool $tool" test -x "$AOSP/device/overpulse/common/bin/$tool"
done
for f in aicore/slots.json aicore/ai-slots.json dex-parity.json hub-manifest.json control-center.json audio-eq.json launcher-config.json pc_compat.json overpulse-system.prop desktop/dex-parity.json desktop/desktop-theme.json desktop/zorin-layout.json desktop/surface-gating.css linux/addons/filee/manifest.json; do
  check "AOSP device config $f" test -f "$AOSP/device/overpulse/common/config/$f"
done
check "AOSP freeform permissions xml" test -f "$AOSP/device/overpulse/common/permissions/android.software.freeform_window_management.xml"
check "AOSP privapp permissions xml" test -f "$AOSP/device/overpulse/common/permissions/privapp-permissions-overpulse.xml"
check "AOSP init rc" test -f "$AOSP/device/overpulse/common/init/init.overpulse.rc"
check "AOSP init rc passes init rc validation" \
  bash "$HERE/validate-init-rc.sh" "$AOSP/device/overpulse/common/init/init.overpulse.rc"
check_contains "AOSP unified mk packages OverPulsePlayHub" "$AOSP/device/overpulse/common/overpulse_unified.mk" "PRODUCT_PACKAGES += OverPulsePlayHub"
check_contains "AOSP unified mk exports system properties" "$AOSP/device/overpulse/common/overpulse_unified.mk" "PRODUCT_SYSTEM_PROPERTIES += \\"
check_contains "AOSP unified mk copies init rc" "$AOSP/device/overpulse/common/overpulse_unified.mk" 'init.overpulse.rc:$(TARGET_COPY_OUT_SYSTEM)/etc/init/init.overpulse.rc'
check_contains "AOSP unified mk copies privapp permissions" "$AOSP/device/overpulse/common/overpulse_unified.mk" 'privapp-permissions-overpulse.xml:$(TARGET_COPY_OUT_SYSTEM_EXT)/etc/permissions/privapp-permissions-overpulse.xml'
PLAYHUB_AOSP="$AOSP/vendor/overpulse/packages/apps/OverPulsePlayHub"
for f in Android.bp AndroidManifest.xml src/com/overpulse/playhub/MainActivity.kt src/com/overpulse/playhub/UpdateCache.kt res/xml/network_security_config.xml; do
  check "AOSP PlayHub file $f exists" test -s "$PLAYHUB_AOSP/$f"
done
check "AOSP PlayHub web asset dir exists" test -d "$PLAYHUB_AOSP/assets/www"
check_contains "AOSP PlayHub uses virtual HTTPS origin" "$PLAYHUB_AOSP/src/com/overpulse/playhub/MainActivity.kt" 'playhub.overpulse.local'
check_contains "AOSP PlayHub loads bundled index" "$PLAYHUB_AOSP/src/com/overpulse/playhub/MainActivity.kt" 'https://$localHost/index.html'
check_contains "AOSP PlayHub handles embedded updates API" "$PLAYHUB_AOSP/src/com/overpulse/playhub/MainActivity.kt" 'api/updates/check'
PLAYHUB_CACHE="$PLAYHUB_AOSP/src/com/overpulse/playhub/UpdateCache.kt"
check_contains "AOSP PlayHub caches update reports" "$PLAYHUB_CACHE" 'UPDATE_CACHE_TTL_MS'
check_contains "AOSP PlayHub enforces update force cooldown" "$PLAYHUB_CACHE" 'UPDATE_FORCE_COOLDOWN_MS'
check_contains "AOSP PlayHub shortens cache for failed update checks" "$PLAYHUB_CACHE" 'UPDATE_FAILURE_TTL_MS'
check_contains "AOSP PlayHub bounds total update fetch time" "$PLAYHUB_CACHE" 'UPDATE_FETCH_BUDGET_MS'
check_contains "AOSP PlayHub uses monotonic cache clock" "$PLAYHUB_AOSP/src/com/overpulse/playhub/MainActivity.kt" 'SystemClock.elapsedRealtime()'
check_contains "AOSP PlayHub uses daemon update workers" "$PLAYHUB_AOSP/src/com/overpulse/playhub/MainActivity.kt" 'isDaemon = true'
check_contains "AOSP PlayHub reads updater force flag" "$PLAYHUB_AOSP/src/com/overpulse/playhub/MainActivity.kt" 'getQueryParameter("force") == "1"'
check_contains "AOSP PlayHub routes updates through cache policy" "$PLAYHUB_AOSP/src/com/overpulse/playhub/MainActivity.kt" 'updateCache.get(SystemClock.elapsedRealtime(), force)'
check_contains "AOSP PlayHub picks update TTL from GitHub reachability" "$PLAYHUB_AOSP/src/com/overpulse/playhub/MainActivity.kt" 'updateTtlMs(remoteReachable)'
check_contains "AOSP PlayHub marks cached update responses" "$PLAYHUB_AOSP/src/com/overpulse/playhub/MainActivity.kt" 'put("cached", true)'
if bash "$REPO/tools/test-playhub-update-cache.sh" > "$TMP/playhub-update-cache-test.out" 2>&1; then
  pass "PlayHub update cache TTL, force cooldown, and failure TTL behavior"
else
  fail "PlayHub update cache TTL, force cooldown, and failure TTL behavior"
  sed -n '1,80p' "$TMP/playhub-update-cache-test.out" >&2
fi
check_contains "AOSP PlayHub embeds update targets" "$PLAYHUB_AOSP/src/com/overpulse/playhub/MainActivity.kt" 'libretro/RetroArch'
check_contains "AOSP PlayHub fetches live GitHub releases" "$PLAYHUB_AOSP/src/com/overpulse/playhub/MainActivity.kt" 'api.github.com/repos/'
check_contains "AOSP PlayHub handles WebView file chooser" "$PLAYHUB_AOSP/src/com/overpulse/playhub/MainActivity.kt" 'onShowFileChooser'
check_contains "AOSP PlayHub returns file chooser results" "$PLAYHUB_AOSP/src/com/overpulse/playhub/MainActivity.kt" 'onActivityResult'
check_contains "AOSP PlayHub supports multiple file picks" "$PLAYHUB_AOSP/src/com/overpulse/playhub/MainActivity.kt" 'EXTRA_ALLOW_MULTIPLE'
if python3 - "$AOSP" <<'PY'
import re, sys
from pathlib import Path
root = Path(sys.argv[1])
mk = root / "device/overpulse/arm64/overpulse_arm64.mk"
text = mk.read_text("utf-8")
assert "inherit-product, device/overpulse/common/overpulse_unified.mk" in text
assert "inherit-product, device/overpulse/common/overpulse_desktop.mk" in text
unified = (root / "device/overpulse/common/overpulse_unified.mk").read_text("utf-8")
assert unified.startswith("# Generated by overpulse-agent-master.sh.")
flat = unified.replace("\\\n", " ")
entries = [t for t in flat.split() if t.startswith("device/overpulse/common/") and ":" in t]
assert len(entries) >= 15, entries
for entry in entries:
    src, dst = entry.split(":", 1)
    assert (root / src).exists(), f"missing source {src}"
    assert "$(TARGET_COPY_OUT_SYSTEM" in dst, entry
PY
then pass "AOSP unified mk sources exist and inherit lines are present"; else fail "AOSP unified mk sources exist and inherit lines are present"; fi

# Second apply is idempotent
cp "$HOME1/.local/share/aicore/slots.json" "$TMP/slots-first.json"
"${ENV_APPLY[@]}" bash "$SCRIPT" > "$TMP/apply2.log" 2>&1 && pass "second apply completes" || { fail "second apply completes"; sed -n '1,40p' "$TMP/apply2.log" >&2; }
check "slots stay stable after second apply" cmp -s "$TMP/slots-first.json" "$HOME1/.local/share/aicore/slots.json"
check "Hub UI marker stays single" test "$(grep -cF '/* overpulse-desktop-polish-v2 */' "$REPO_TMP/hub-ui/index.html")" = 1
if python3 - "$REPO_TMP/hub-ui/index.html" "$REPO_TMP/overpulse-all-in.sh" <<'PY'
import sys
from pathlib import Path
html = Path(sys.argv[1]).read_text("utf-8")
text = Path(sys.argv[2]).read_text("utf-8")
body = text.split("cat <<'HTMLEOF' > \"$HUB_DIR/index.html\"\n", 1)[1].split("\nHTMLEOF\n", 1)[0] + "\n"
assert body == html
PY
then pass "Hub UI stays synced after second apply"; else fail "Hub UI stays synced after second apply"; fi
check "unified mk inherit stays single" test "$(grep -cF 'inherit-product, device/overpulse/common/overpulse_unified.mk' "$AOSP/device/overpulse/arm64/overpulse_arm64.mk")" = 1
check "desktop mk inherit stays single" test "$(grep -cF 'inherit-product, device/overpulse/common/overpulse_desktop.mk' "$AOSP/device/overpulse/arm64/overpulse_arm64.mk")" = 1

# Check-only after apply reports healthy state and passes staged syntax/checksum checks
CO2_JSON="$TMP/check-only2.json"
env -u AOSP_ROOT HOME="$HOME1" OVERPULSE_STAGE_ROOT="$STAGE1" OVERPULSE_REPO_ROOT="$REPO_TMP" bash "$SCRIPT" --check-only > "$CO2_JSON"
if python3 - "$CO2_JSON" "$HOME1" "$STAGE1" <<'PY'
import json, sys
from pathlib import Path
r = json.load(open(sys.argv[1], encoding="utf-8"))
home, stage = Path(sys.argv[2]), Path(sys.argv[3])
assert r["stage_exists"] is True and r["workload_lock_active"] is False, r
assert r["secrets_excluded_from_checksums"] is True, r
assert r["secrets_ok"] is True, r
assert r["secrets_staged"] == {"cloud-keys.env": [], "play-certification.json": []}, r
assert r["secret_modes"] == {"cloud-keys.env": "0o600", "play-certification.json": "0o600"}, r
assert len(r["quoted_env_warnings"]) == 1 and r["quoted_env_warnings"][0]["key"] == "GROQ_API_KEY", r
assert all(v == "present" for v in r["script_syntax"].values()), r
assert len(r["slot_files"]) == 4, r
for path, info in r["slot_files"].items():
    assert isinstance(info, dict), (path, info)
    assert info["chain"] == ["local", "groq", "gemini", "openrouter"], (path, info)
    assert info["active"] == "local", (path, info)
    assert info["bad_endpoints"] == [], (path, info)
    assert info["schema"] == "overpulse-ai-slots-v1" and info["endpoint"] == "http://127.0.0.1:9999/v1", (path, info)
assert r["slots_ok"] is True and r["failover_chain_ok"] is True and r["endpoints_ok"] is True and r["endpoint_schema"] is True, r
assert r["local_proxy_bypass"] is True, r
assert r["health_proxy_bypass"] is True, r
assert r["workload_deferral"] == {"overpulse-ai-route": True, "overpulse-optimize": True, "overpulse-desktop-mode": True, "overpulse-convert": True}, r
assert r["state_isolation"] is True and r["css_surface_gating"] is True, r
assert r["audit_ok"] is True, r
PY
then pass "check-only after apply reports healthy state"; else fail "check-only after apply reports healthy state"; fi

# Fresh home gets the full default failover chain and isolated secrets.
FRESH_HOME="$TMP/fresh-home"
run_capture "fresh apply seeds full failover chain" 0 env HOME="$FRESH_HOME" OVERPULSE_REPO_ROOT="$REPO_TMP" OVERPULSE_VERSION="2.5-fresh" bash "$SCRIPT"
check "fresh cloud-keys.env mode 600" test "$(stat -c %a "$FRESH_HOME/.config/overpulse/cloud-keys.env")" = 600
check "fresh play-certification.json mode 600" test "$(stat -c %a "$FRESH_HOME/.config/overpulse/play-certification.json")" = 600
if python3 - "$FRESH_HOME/.local/share/aicore/slots.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["schema"] == "overpulse-ai-slots-v1", d
assert d["endpoint"] == "http://127.0.0.1:8081/v1", d
assert d["failover_chain"] == ["groq", "gemini", "openrouter", "local"], d
assert d["active_slot"] == "local", d
for name, env in (("groq", "GROQ_API_KEY"), ("gemini", "GEMINI_API_KEY"), ("openrouter", "OPENROUTER_API_KEY")):
    s = d["slots"][name]
    assert s["provider"] == name and s["env_key"] == env and s["endpoint"].startswith("https://"), s
PY
then pass "fresh slots keep groq -> gemini -> openrouter chain"; else fail "fresh slots keep groq -> gemini -> openrouter chain"; fi
check "fresh stage excludes secrets" bash -c "! find '$FRESH_HOME/overpulse-os-stage' \( -name cloud-keys.env -o -name play-certification.json \) -print -quit | grep -q ."
FRESH_ARCHIVE="$(find "$FRESH_HOME/overpulse-releases" -maxdepth 1 -type f \( -name 'overpulse-os-2.5-fresh-*.tar.gz' -o -name 'overpulse-os-2.5-fresh-*.tar.zst' \) | head -n 1)"
check "fresh archive exists" test -s "$FRESH_ARCHIVE"
check "fresh archive excludes secrets" bash -c "! { case '$FRESH_ARCHIVE' in *.tar.zst) zstd -dc '$FRESH_ARCHIVE';; *) cat '$FRESH_ARCHIVE';; esac; } | tar -tf - | grep -qE 'cloud-keys\\.env|play-certification\\.json'"
check "fresh stage checksums exclude secrets" bash -c "[ -f '$FRESH_HOME/overpulse-os-stage/SHA256SUMS' ] && ! grep -qE 'cloud-keys\\.env|play-certification\\.json' '$FRESH_HOME/overpulse-os-stage/SHA256SUMS' && (cd '$FRESH_HOME/overpulse-os-stage' && sha256sum -c SHA256SUMS >/dev/null)"

# .gitignore keeps private AI keys and certification out of git.
check_contains ".gitignore excludes cloud-keys.env" "$REPO/.gitignore" "cloud-keys.env"
check_contains ".gitignore excludes play-certification.json" "$REPO/.gitignore" "play-certification.json"

# Bad version rejected before any writes
BAD_HOME="$TMP/bad-home"
run_capture "bad OVERPULSE_VERSION exits 2" 2 env -u AOSP_ROOT HOME="$BAD_HOME" OVERPULSE_REPO_ROOT="$REPO_TMP" OVERPULSE_VERSION='bad/ver' bash "$SCRIPT"
check "bad version writes nothing" test ! -e "$BAD_HOME"

# PlayHub preflight failures must stop before any stage or release writes.
MISS_HOME="$TMP/miss-home"
MISS_OUT="$TMP/miss-release"
set +e
env HOME="$MISS_HOME" OVERPULSE_REPO_ROOT="$REPO_TMP" OVERPULSE_VERSION="2.5-miss" \
  OVERPULSE_PLAYHUB_DIR="$TMP/no-such-playhub" OVERPULSE_PLAYHUB_BUILD=1 \
  OVERPULSE_RELEASE_OUT="$MISS_OUT" bash "$SCRIPT" > "$TMP/miss.log" 2>&1
rc=$?
set -e
if [ "$rc" -ne 0 ]; then pass "missing PlayHub folder fails"; else fail "missing PlayHub folder fails"; fi
check_contains "missing PlayHub folder reports error" "$TMP/miss.log" "OVERPULSE_PLAYHUB_DIR not found"
check "missing PlayHub folder writes no HOME" test ! -e "$MISS_HOME"
check "missing PlayHub folder writes no release" test ! -e "$MISS_OUT"

FAIL_APP="$TMP/playhub-fail"
FAIL_BIN="$TMP/failbin"
FAIL_HOME="$TMP/playhub-fail-home"
FAIL_OUT="$TMP/playhub-fail-release"
mkdir -p "$FAIL_APP" "$FAIL_BIN"
printf '{"name":"playhub-fail","private":true,"scripts":{"build":"exit 1"}}\n' > "$FAIL_APP/package.json"
cat > "$FAIL_BIN/npm" <<'SH'
#!/usr/bin/env bash
[ "${1:-}" = "run" ] && [ "${2:-}" = "build" ] || exit 2
printf '%s\n' "$PWD" > "$NPM_FAIL_LOG"
exit 1
SH
chmod +x "$FAIL_BIN/npm"
set +e
env PATH="$FAIL_BIN:$PATH" HOME="$FAIL_HOME" OVERPULSE_REPO_ROOT="$REPO_TMP" \
  OVERPULSE_VERSION="2.5-fail" OVERPULSE_PLAYHUB_DIR="$FAIL_APP" \
  OVERPULSE_PLAYHUB_BUILD=1 OVERPULSE_RELEASE_OUT="$FAIL_OUT" \
  NPM_FAIL_LOG="$TMP/npm-fail.log" bash "$SCRIPT" > "$TMP/fail.log" 2>&1
rc=$?
set -e
if [ "$rc" -ne 0 ]; then pass "failed PlayHub build fails"; else fail "failed PlayHub build fails"; fi
check_contains "failed PlayHub build reports error" "$TMP/fail.log" "PlayHub build failed"
check "failed PlayHub build ran in app folder" bash -c "[ \"\$(cat '$TMP/npm-fail.log')\" = '$FAIL_APP' ]"
check "failed PlayHub build writes no HOME" test ! -e "$FAIL_HOME"
check "failed PlayHub build writes no release" test ! -e "$FAIL_OUT"

NODIST_APP="$TMP/playhub-nodist"
NODIST_BIN="$TMP/nodistbin"
NODIST_HOME="$TMP/playhub-nodist-home"
NODIST_OUT="$TMP/playhub-nodist-release"
mkdir -p "$NODIST_APP" "$NODIST_BIN"
printf '{"name":"playhub-nodist","private":true,"scripts":{"build":"true"}}\n' > "$NODIST_APP/package.json"
cat > "$NODIST_BIN/npm" <<'SH'
#!/usr/bin/env bash
[ "${1:-}" = "run" ] && [ "${2:-}" = "build" ] || exit 2
printf '%s\n' "$PWD" > "$NPM_NODIST_LOG"
exit 0
SH
chmod +x "$NODIST_BIN/npm"
set +e
env PATH="$NODIST_BIN:$PATH" HOME="$NODIST_HOME" OVERPULSE_REPO_ROOT="$REPO_TMP" \
  OVERPULSE_VERSION="2.5-nodist" OVERPULSE_PLAYHUB_DIR="$NODIST_APP" \
  OVERPULSE_PLAYHUB_BUILD=1 OVERPULSE_RELEASE_OUT="$NODIST_OUT" \
  NPM_NODIST_LOG="$TMP/npm-nodist.log" bash "$SCRIPT" > "$TMP/nodist.log" 2>&1
rc=$?
set -e
if [ "$rc" -ne 0 ]; then pass "PlayHub build without dist fails"; else fail "PlayHub build without dist fails"; fi
check_contains "PlayHub build without dist reports error" "$TMP/nodist.log" "PlayHub build finished without dist"
check "PlayHub build without dist writes no HOME" test ! -e "$NODIST_HOME"
check "PlayHub build without dist writes no release" test ! -e "$NODIST_OUT"

NODIST2_APP="$TMP/playhub-nodist-existing"
NODIST2_HOME="$TMP/playhub-nodist-existing-home"
NODIST2_OUT="$TMP/playhub-nodist-existing-release"
mkdir -p "$NODIST2_APP"
set +e
env -u OVERPULSE_PLAYHUB_BUILD HOME="$NODIST2_HOME" OVERPULSE_REPO_ROOT="$REPO_TMP" \
  OVERPULSE_VERSION="2.5-nodist2" OVERPULSE_PLAYHUB_DIR="$NODIST2_APP" \
  OVERPULSE_RELEASE_OUT="$NODIST2_OUT" bash "$SCRIPT" > "$TMP/nodist2.log" 2>&1
rc=$?
set -e
if [ "$rc" -ne 0 ]; then pass "PlayHub folder without dist fails"; else fail "PlayHub folder without dist fails"; fi
check_contains "PlayHub folder without dist reports error" "$TMP/nodist2.log" "PlayHub dist/ not found"
check "PlayHub folder without dist writes no HOME" test ! -e "$NODIST2_HOME"
check "PlayHub folder without dist writes no release" test ! -e "$NODIST2_OUT"

# Outer repo root execution via relative overpulse-src/ path with PlayHub build.
OUTER="$TMP/outer-repo"
OUTER_HOME="$TMP/outer-home"
OUTER_AOSP="$TMP/outer-aosp"
PLAYHUB_APP="$TMP/playhub-app"
FAKEBIN="$TMP/fakebin"
mkdir -p "$OUTER/overpulse-src" "$OUTER_AOSP/packages/apps" \
  "$OUTER_AOSP/device/overpulse/arm64" "$PLAYHUB_APP" "$FAKEBIN"
cp "$SCRIPT" "$OUTER/overpulse-src/overpulse-agent-master.sh"
cp "$REPO/overpulse-desktop-master.sh" "$OUTER/overpulse-src/overpulse-desktop-master.sh"
cp -R "$REPO/bin" "$OUTER/overpulse-src/bin"
cp -R "$REPO/config" "$OUTER/overpulse-src/config"
mkdir -p "$OUTER/overpulse-src/tools"
cp "$REPO/tools/merge-unified-mk.py" "$OUTER/overpulse-src/tools/merge-unified-mk.py"
cp -R "$REPO_TMP/hub-ui" "$OUTER/overpulse-src/hub-ui"
cp "$REPO_TMP/overpulse-all-in.sh" "$OUTER/overpulse-src/overpulse-all-in.sh"
printf 'PRODUCT_NAME := overpulse_arm64\n' > "$OUTER_AOSP/device/overpulse/arm64/overpulse_arm64.mk"
printf '{"name":"playhub-test","private":true,"scripts":{"build":"true"}}\n' > "$PLAYHUB_APP/package.json"
cat > "$FAKEBIN/npm" <<'SH'
#!/usr/bin/env bash
[ "${1:-}" = "run" ] && [ "${2:-}" = "build" ] || exit 2
printf '%s\n' "$PWD" > "$NPM_BUILD_LOG"
mkdir -p "$PWD/dist"
printf '<!doctype html><title>built playhub</title>\n' > "$PWD/dist/index.html"
SH
chmod +x "$FAKEBIN/npm"
set +e
( cd "$OUTER" && env -u OVERPULSE_REPO_ROOT PATH="$FAKEBIN:$PATH" HOME="$OUTER_HOME" \
  AOSP_ROOT="$OUTER_AOSP" OVERPULSE_VERSION="2.5-outer" \
  OVERPULSE_PLAYHUB_DIR="$PLAYHUB_APP" OVERPULSE_PLAYHUB_BUILD=1 \
  NPM_BUILD_LOG="$TMP/npm-build.log" bash ./overpulse-src/overpulse-agent-master.sh \
  > "$TMP/outer-apply.log" 2>&1 )
rc=$?
set -e
if [ "$rc" -eq 0 ]; then pass "outer-root apply with PlayHub build completes"; else fail "outer-root apply with PlayHub build completes (exit $rc)"; sed -n '1,20p' "$TMP/outer-apply.log" >&2; fi
check "PlayHub build ran in the app folder" bash -c "[ \"\$(cat '$TMP/npm-build.log')\" = '$PLAYHUB_APP' ]"
check "PlayHub built dist exists" test -f "$PLAYHUB_APP/dist/index.html"
check_contains "outer apply staged PlayHub bundle" "$OUTER_HOME/overpulse-os-stage/system/etc/overpulse/playhub-ui/index.html" "built playhub"
check_contains "outer apply bundled PlayHub assets in AOSP app" "$OUTER_AOSP/vendor/overpulse/packages/apps/OverPulsePlayHub/assets/www/index.html" "built playhub"
check "outer apply generated OverPulseDesktop package" test -f "$OUTER_AOSP/vendor/overpulse/packages/apps/OverPulseDesktop/src/com/overpulse/desktop/OverPulseDesktopActivity.java"
check_contains "outer apply audit is healthy" "$TMP/outer-apply.log" '"audit_ok": true'
set +e
( cd "$OUTER" && env -u OVERPULSE_REPO_ROOT HOME="$OUTER_HOME" bash ./overpulse-src/overpulse-agent-master.sh --check-only > "$TMP/outer-check.json" 2>&1 )
rc=$?
set -e
if [ "$rc" -eq 0 ] && python3 - "$TMP/outer-check.json" <<'PY'
import json, sys
r = json.load(open(sys.argv[1], encoding="utf-8"))
assert r["audit_ok"] is True, r
assert r["css_surface_gating"] is True, r
assert r["launcher_and_permissions_ok"] is True and r["perf_configs_ok"] is True, r
PY
then pass "outer-root check-only reports healthy audit"; else fail "outer-root check-only reports healthy audit"; fi

printf 'result: %d passed, %d failed\n' "$PASSED" "$FAILED"
[ "$FAILED" -eq 0 ]
