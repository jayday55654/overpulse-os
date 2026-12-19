#!/usr/bin/env bash
# Test overpulse-pc-compat-master.sh in a temporary HOME.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
ok() { printf 'ok    %s\n' "$*"; }

for t in bash python3 find grep sha256sum cmp; do
  command -v "$t" >/dev/null 2>&1 || fail "missing tool: $t"
done

MASTER="$REPO/overpulse-pc-compat-master.sh"
[ -f "$MASTER" ] || fail "missing $MASTER"
[ -x "$MASTER" ] || fail "$MASTER is not executable"
bash -n "$MASTER" || fail "$MASTER has a syntax error"

HOME_DIR="$TMP/home"
FAKEBIN="$TMP/fakebin"
mkdir -p "$HOME_DIR/.config/overpulse" "$HOME_DIR/bin" \
  "$HOME_DIR/overpulse-os-stage/system/etc/overpulse" "$FAKEBIN"
cat > "$FAKEBIN/box64" <<'SH'
#!/usr/bin/env bash
exit 0
SH
cat > "$FAKEBIN/wine" <<'SH'
#!/usr/bin/env bash
exit 0
SH
chmod +x "$FAKEBIN/box64" "$FAKEBIN/wine"

# Existing files to back up and merge.
printf '#!/usr/bin/env bash\necho old handoff\n' > "$HOME_DIR/bin/overpulse-game-handoff"
printf '#!/usr/bin/env bash\necho old compat\n' > "$HOME_DIR/bin/overpulse-pc-compat"
printf '{"active_mode":"auto"}\n' > "$HOME_DIR/.config/overpulse/os_modes.json"
printf '{"cpu_gpu_nonroot_hub":{"active_profile":"balanced"}}\n' > "$HOME_DIR/.config/overpulse/keymap-cpugpu-hub.json"
printf 'FEX box64 proton wine dinput game-handoff\n' > "$HOME_DIR/.config/overpulse/legacy-notes.txt"
cat > "$HOME_DIR/.config/overpulse/pc-compat.json" <<'JSON'
{
  "custom_top": "keep",
  "layers": {
    "fex": {"enabled": false, "custom_fex": "keep"},
    "extra": {"enabled": true}
  }
}
JSON
printf '{"keep":true}\n' > "$HOME_DIR/overpulse-os-stage/system/etc/overpulse/pc-compat.json"

HOME="$HOME_DIR" PATH="$FAKEBIN:$PATH" bash "$MASTER" > "$TMP/install.out" 2> "$TMP/install.err"
[ ! -s "$TMP/install.err" ] || fail "installer wrote to stderr: $(cat "$TMP/install.err")"
grep -qF 'PC compatibility master install complete.' "$TMP/install.out" || fail "installer did not finish"
BIN="$HOME_DIR/bin/overpulse-pc-compat"
CFG="$HOME_DIR/.config/overpulse/pc-compat.json"
STAGE="$HOME_DIR/overpulse-os-stage/system/etc/overpulse/pc-compat.json"
LOCK="$HOME_DIR/.local/state/aicore/active_workload"
[ -x "$BIN" ] || fail "installed CLI is missing or not executable"
[ -s "$CFG" ] || fail "manifest missing"
[ -s "$STAGE" ] || fail "staged manifest missing"
ok "installer writes CLI, manifest, and staged manifest"

python3 - "$CFG" "$HOME_DIR/.config/overpulse/legacy-notes.txt" "$FAKEBIN/box64" "$FAKEBIN/wine" <<'PY'
import json, sys
from pathlib import Path
cfg = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
legacy = sys.argv[2]
box64 = sys.argv[3]
wine = sys.argv[4]
assert cfg["schema"] == "overpulse-pc-compat-v1"
assert cfg["hub_integration"] == "pc-game-hub"
assert cfg["pause_background_ai_on_launch"] is True
assert cfg["custom_top"] == "keep"
layers = cfg["layers"]
assert layers["fex"]["enabled"] is False
assert layers["fex"]["custom_fex"] == "keep"
assert layers["fex"]["profile"] == "FEX-2612.1"
assert layers["box64"]["enabled"] is True
assert layers["box64"]["profile"] == "v0.4.4-dynacache"
assert layers["box64"]["binary"] == box64
assert layers["proton"]["enabled"] is True
assert layers["proton"]["binary"] == wine
assert layers["dinput"]["enabled"] is True
assert layers["dinput"]["override_dll"] == "dinput8"
assert layers["extra"] == {"enabled": True}
for key in ("fex", "box64", "proton", "wine", "dinput"):
    assert legacy in cfg["detected_existing"][key], (key, cfg["detected_existing"][key])
assert cfg["detected_binaries"]["box64"] == box64
assert cfg["detected_binaries"]["wine"] == wine
assert cfg["detected_binaries"]["FEXLoader"] is None
assert any(item["path"] == legacy for item in cfg["scanned_files"])
assert not any(item["path"].endswith("overpulse-pc-compat") for item in cfg["scanned_files"])
assert not any(item["path"].endswith("pc-compat.json") for item in cfg["scanned_files"])
PY
ok "manifest merges defaults, preserves custom fields, and detects existing references"

BACKUP_DIR="$HOME_DIR/.local/state/overpulse/pc-compat-backups"
for pattern in 'pc-compat.json.*.bak' 'keymap-cpugpu-hub.json.*.bak' 'os_modes.json.*.bak' 'overpulse-game-handoff.*.bak' 'overpulse-pc-compat.*.bak' 'staged-pc-compat.json.*.bak'; do
  find "$BACKUP_DIR" -maxdepth 1 -type f -name "$pattern" -print -quit | grep -q . \
    || fail "missing backup matching $pattern"
done
grep -qF '"keep":true' "$STAGE" || fail "existing staged manifest was overwritten"
ok "installer backs up existing files and keeps an existing staged manifest"

# CLI audit, json, status.
HOME="$HOME_DIR" PATH="$FAKEBIN:$PATH" "$BIN" audit > "$TMP/audit.out"
grep -qF "Manifest: $CFG" "$TMP/audit.out" || fail "audit did not print manifest path"
grep -qF 'fex: enabled=False' "$TMP/audit.out" || fail "audit did not show merged fex state"
grep -qF 'missing_in_PATH:' "$TMP/audit.out" || fail "audit did not report missing binaries"
HOME="$HOME_DIR" PATH="$FAKEBIN:$PATH" "$BIN" json > "$TMP/json.out"
python3 - "$TMP/json.out" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["workload_busy"] is False
assert data["custom_top"] == "keep"
assert data["layers"]["box64"]["binary"].endswith("/box64")
PY
HOME="$HOME_DIR" PATH="$FAKEBIN:$PATH" "$BIN" status > "$TMP/status.out"
grep -qF 'lock=CLEAR fex=False box64=True proton=True' "$TMP/status.out" || fail "status output is wrong"
ok "audit, json, and status commands work"

# set-runtime.
HOME="$HOME_DIR" PATH="$FAKEBIN:$PATH" "$BIN" set-runtime box64 /custom/box64 > "$TMP/set.out"
grep -qF 'Updated box64.binary -> /custom/box64' "$TMP/set.out" || fail "set-runtime output is wrong"
python3 - "$CFG" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["layers"]["box64"]["binary"] == "/custom/box64"
PY
set +e
HOME="$HOME_DIR" PATH="$FAKEBIN:$PATH" "$BIN" set-runtime bogus value > "$TMP/bad-set.out" 2>&1
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "set-runtime accepted an unknown layer"
grep -qF 'Usage: overpulse-pc-compat set-runtime' "$TMP/bad-set.out" || fail "set-runtime usage missing"
ok "set-runtime updates a layer and rejects unknown layers"

# launch: arguments, exit code, and workload lock cleanup.
FAKECMD="$TMP/fakecmd"
cat > "$FAKECMD" <<'SH'
#!/usr/bin/env bash
for arg in "$@"; do
  printf 'arg:%s\n' "$arg"
done
if [ -f "$FAKE_LOCK" ]; then
  printf 'lock:busy\n'
else
  printf 'lock:clear\n'
fi
exit "${FAKE_RC:-0}"
SH
chmod +x "$FAKECMD"
set +e
HOME="$HOME_DIR" PATH="$FAKEBIN:$PATH" FAKE_LOCK="$LOCK" FAKE_RC=7 "$BIN" launch "$FAKECMD" one two "three four" > "$TMP/launch.out" 2>&1
rc=$?
set -e
[ "$rc" = 7 ] || fail "launch did not return the child exit code (got $rc)"
grep -qx 'arg:one' "$TMP/launch.out" || fail "launch lost first argument"
grep -qx 'arg:two' "$TMP/launch.out" || fail "launch lost second argument"
grep -qx 'arg:three four' "$TMP/launch.out" || fail "launch lost quoted argument"
[ "$(grep -c '^arg:' "$TMP/launch.out")" = 3 ] || fail "launch duplicated arguments"
grep -qx 'lock:busy' "$TMP/launch.out" || fail "launch did not set the workload lock"
[ ! -e "$LOCK" ] || fail "launch left the workload lock behind"
ok "launch passes arguments once, returns the exit code, and clears its lock"

# launch must not remove a lock owned by another workload.
printf 'other-workload\n' > "$LOCK"
HOME="$HOME_DIR" PATH="$FAKEBIN:$PATH" FAKE_LOCK="$LOCK" FAKE_RC=0 "$BIN" launch "$FAKECMD" > "$TMP/launch2.out" 2>&1
grep -qx 'lock:busy' "$TMP/launch2.out" || fail "launch did not see the existing lock"
[ "$(cat "$LOCK")" = "other-workload" ] || fail "launch removed another workload's lock"
rm -f "$LOCK"
ok "launch preserves an existing workload lock"

set +e
HOME="$HOME_DIR" PATH="$FAKEBIN:$PATH" "$BIN" launch definitely-not-a-command > "$TMP/missing.out" 2>&1
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "launch succeeded for a missing command"
grep -qF 'Command not found: definitely-not-a-command' "$TMP/missing.out" || fail "missing command error is unclear"
[ ! -e "$LOCK" ] || fail "missing command left the workload lock behind"
ok "launch reports a missing command and clears its lock"

# Idempotency.
before_cfg="$(sha256sum "$CFG")"
before_bin="$(sha256sum "$BIN")"
HOME="$HOME_DIR" PATH="$FAKEBIN:$PATH" bash "$MASTER" > "$TMP/install2.out" 2> "$TMP/install2.err"
[ ! -s "$TMP/install2.err" ] || fail "second installer run wrote to stderr: $(cat "$TMP/install2.err")"
after_cfg="$(sha256sum "$CFG")"
after_bin="$(sha256sum "$BIN")"
[ "$before_cfg" = "$after_cfg" ] || fail "second installer run changed the manifest"
[ "$before_bin" = "$after_bin" ] || fail "second installer run changed the CLI"
grep -qF '"keep":true' "$STAGE" || fail "second installer run overwrote the staged manifest"
ok "second installer run is idempotent"

# Invalid manifest repair and fresh staging.
INVALID_HOME="$TMP/invalid-home"
mkdir -p "$INVALID_HOME/.config/overpulse"
printf '{not-json\n' > "$INVALID_HOME/.config/overpulse/pc-compat.json"
HOME="$INVALID_HOME" PATH="$FAKEBIN:$PATH" bash "$MASTER" > "$TMP/invalid.out" 2> "$TMP/invalid.err"
[ ! -s "$TMP/invalid.err" ] || fail "invalid-manifest repair wrote to stderr: $(cat "$TMP/invalid.err")"
INVALID_CFG="$INVALID_HOME/.config/overpulse/pc-compat.json"
INVALID_STAGE="$INVALID_HOME/overpulse-os-stage/system/etc/overpulse/pc-compat.json"
python3 - "$INVALID_CFG" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["schema"] == "overpulse-pc-compat-v1"
assert data["layers"]["box64"]["enabled"] is True
PY
cmp -s "$INVALID_CFG" "$INVALID_STAGE" || fail "fresh staged manifest differs from config manifest"
ok "invalid manifest is repaired and a fresh manifest is staged"

echo "result: 10 passed, 0 failed"
