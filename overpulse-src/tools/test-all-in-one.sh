#!/usr/bin/env bash
# Self-test for install-overpulse-all-in-one.sh. Runs in a temporary HOME.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
INSTALLER="$REPO/install-overpulse-all-in-one.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

pass=0
fail=0
ok() { printf 'ok    %s\n' "$*"; pass=$((pass + 1)); }
bad() { printf 'FAIL  %s\n' "$*" >&2; fail=$((fail + 1)); }
check() { if "$@"; then ok "$DESC"; else bad "$DESC"; fi; }

# Pre-existing custom slot must survive the merge.
mkdir -p "$TMP/.local/share/aicore" "$TMP/overpulse-worker/hub-ui"
cat > "$TMP/.local/share/aicore/slots.json" <<'JSON'
{
  "schema": "overpulse-ai-slots-v1",
  "endpoint": "http://127.0.0.1:8081/v1",
  "active_slot": "custom",
  "slots": {
    "custom": {"label": "My Custom Slot", "model_file": "custom.gguf", "ctx_size": 2048, "threads": 2}
  }
}
JSON
cat > "$TMP/overpulse-worker/hub-ui/server.py" <<'PY'
import os
from pathlib import Path

class Handler:
    def do_GET(self):
        if self.path == "/api/bg-ai":
            pass

    def do_POST(self):
        if self.path == "/api/mode":
            pass
PY

DESC="installer writes CLIs, configs, stage files, and quickstart"
if HOME="$TMP" bash "$INSTALLER" >"$TMP/install.out" 2>"$TMP/install.err"; then
  all_ok=1
  for f in \
    "$TMP/bin/overpulse-mood-drawer" \
    "$TMP/bin/overpulse-nav-circle" \
    "$TMP/bin/overpulse-pc-compat" \
    "$TMP/bin/overpulse-ultron" \
    "$TMP/bin/overpulse-gaming-hud" \
    "$TMP/bin/overpulse-ultron-advisor" \
    "$TMP/bin/overpulse-ultron-ask" \
    "$TMP/bin/overpulse-ultron-audit" \
    "$TMP/bin/overpulse-optimize" \
    "$TMP/bin/overpulse-pack-release" \
    "$TMP/.config/overpulse/mood-lockscreen.json" \
    "$TMP/.config/overpulse/nav-circle.json" \
    "$TMP/.config/overpulse/pc-compat.json" \
    "$TMP/.config/overpulse/command-center.json" \
    "$TMP/.config/overpulse/gaming-hud.json" \
    "$TMP/.config/overpulse/lockscreen-mood-drawer.html" \
    "$TMP/.config/overpulse/nav-circle-overlay.html" \
    "$TMP/.config/overpulse/gaming-hud-overlay.html" \
    "$TMP/overpulse-os-stage/system/bin/overpulse-gaming-hud" \
    "$TMP/overpulse-os-stage/system/bin/overpulse-ultron-advisor" \
    "$TMP/overpulse-os-stage/system/bin/overpulse-ultron-ask" \
    "$TMP/overpulse-os-stage/system/bin/overpulse-ultron-audit" \
    "$TMP/overpulse-os-stage/system/bin/overpulse-optimize" \
    "$TMP/overpulse-os-stage/system/bin/overpulse-pack-release" \
    "$TMP/overpulse-os-stage/system/bin/overpulse-first-boot" \
    "$TMP/overpulse-os-stage/system/etc/overpulse/mood-lockscreen.json" \
    "$TMP/overpulse-os-stage/system/etc/overpulse/nav-circle.json" \
    "$TMP/overpulse-os-stage/system/etc/overpulse/pc-compat.json" \
    "$TMP/overpulse-os-stage/system/etc/overpulse/command-center.json" \
    "$TMP/overpulse-os-stage/system/etc/overpulse/gaming-hud.json" \
    "$TMP/overpulse-os-stage/system/etc/overpulse/ui/gaming-hud-overlay.html" \
    "$TMP/overpulse-os-stage/README-QUICKSTART.md"; do
    [ -e "$f" ] || { all_ok=0; echo "missing $f" >&2; }
  done
  [ "$all_ok" = 1 ] && ok "$DESC" || bad "$DESC"
else
  bad "$DESC"
fi

DESC="mood drawer and nav circle commands work"
if [ "$(HOME="$TMP" "$TMP/bin/overpulse-mood-drawer" status)" = "docked" ] \
  && HOME="$TMP" "$TMP/bin/overpulse-mood-drawer" open >/dev/null \
  && [ "$(HOME="$TMP" "$TMP/bin/overpulse-mood-drawer" status)" = "open" ] \
  && [ "$(HOME="$TMP" "$TMP/bin/overpulse-mood-drawer" set-mood 70)" = "70" ] \
  && [ "$(HOME="$TMP" "$TMP/bin/overpulse-nav-circle" status)" = "enabled" ] \
  && HOME="$TMP" "$TMP/bin/overpulse-nav-circle" mode gaming >/dev/null \
  && python3 -c 'import json, sys; assert json.load(open(sys.argv[1], encoding="utf-8"))["mode"] == "gaming"' "$TMP/.config/overpulse/nav-circle.json"; then
  ok "$DESC"
else
  bad "$DESC"
fi

DESC="ultron arm, standby, and workload lock guard work"
ultron_ok=0
if [ "$(HOME="$TMP" "$TMP/bin/overpulse-ultron" status)" = "standby" ] \
  && [ "$(HOME="$TMP" "$TMP/bin/overpulse-ultron" endpoint)" = "http://127.0.0.1:8081/v1" ] \
  && [ "$(HOME="$TMP" "$TMP/bin/overpulse-ultron" arm)" = "armed" ] \
  && [ "$(HOME="$TMP" "$TMP/bin/overpulse-ultron" status)" = "armed" ] \
  && [ "$(HOME="$TMP" "$TMP/bin/overpulse-ultron" standby)" = "standby" ]; then
  mkdir -p "$TMP/.local/state/aicore"
  echo "pc-game-hub:test" > "$TMP/.local/state/aicore/active_workload"
  if [ "$(HOME="$TMP" "$TMP/bin/overpulse-ultron" status)" = "paused-workload" ] \
    && [ "$(HOME="$TMP" "$TMP/bin/overpulse-ultron" arm)" = "paused-workload" ] \
    && HOME="$TMP" "$TMP/bin/overpulse-ultron" json | grep -q '"workload_busy": true'; then
    ultron_ok=1
  fi
  rm -f "$TMP/.local/state/aicore/active_workload"
fi
[ "$ultron_ok" = 1 ] && ok "$DESC" || bad "$DESC"

DESC="pc-compat launch returns child exit code and clears its lock"
pc_ok=0
set +e
HOME="$TMP" "$TMP/bin/overpulse-pc-compat" launch /bin/sh -c 'exit 7' >"$TMP/launch.out" 2>"$TMP/launch.err"
rc=$?
set -e
if [ "$rc" -eq 7 ] && [ ! -e "$TMP/.local/state/aicore/active_workload" ]; then
  pc_ok=1
fi
[ "$pc_ok" = 1 ] && ok "$DESC" || bad "$DESC"

DESC="gaming hud CLI, staged defaults, and quickstart work"
gaming_ok=0
if [ "$(HOME="$TMP" "$TMP/bin/overpulse-gaming-hud" status)" = "platform=pc (mode=auto) profile='OverPulse Max' game_mode=fast frame_gen=True dxvk=True hz=120 lock=CLEAR" ] \
  && HOME="$TMP" "$TMP/bin/overpulse-gaming-hud" set ai_frame_gen off >/dev/null \
  && HOME="$TMP" "$TMP/bin/overpulse-gaming-hud" set refresh_hz 90 >/dev/null \
  && python3 -c 'import json, sys; d = json.load(open(sys.argv[1], encoding="utf-8")); assert d["ai_frame_gen"] is False; assert d["android"]["refresh_hz"] == 90' "$TMP/.config/overpulse/gaming-hud.json" \
  && cmp -s "$REPO/bin/overpulse-gaming-hud" "$TMP/overpulse-os-stage/system/bin/overpulse-gaming-hud" \
  && cmp -s "$REPO/bin/overpulse-ultron-advisor" "$TMP/overpulse-os-stage/system/bin/overpulse-ultron-advisor" \
  && cmp -s "$REPO/bin/overpulse-ultron-ask" "$TMP/overpulse-os-stage/system/bin/overpulse-ultron-ask" \
  && cmp -s "$REPO/bin/overpulse-ultron-audit" "$TMP/overpulse-os-stage/system/bin/overpulse-ultron-audit" \
  && cmp -s "$REPO/bin/overpulse-optimize" "$TMP/overpulse-os-stage/system/bin/overpulse-optimize" \
  && cmp -s "$REPO/bin/overpulse-pack-release" "$TMP/overpulse-os-stage/system/bin/overpulse-pack-release" \
  && cmp -s "$REPO/bin/overpulse-first-boot" "$TMP/overpulse-os-stage/system/bin/overpulse-first-boot" \
  && cmp -s "$REPO/hub-ui/gaming-hud-overlay.html" "$TMP/overpulse-os-stage/system/etc/overpulse/ui/gaming-hud-overlay.html" \
  && HOME="$TMP" "$TMP/bin/overpulse-ultron-advisor" "Test Game" | python3 -c 'import json, sys; d = json.load(sys.stdin); assert d["ok"] is True and d["schema"] == "overpulse-ultron-advice-v1"' \
  && HOME="$TMP" "$TMP/bin/overpulse-ultron-audit" | python3 -c 'import json, sys; d = json.load(sys.stdin); assert d["schema"] == "overpulse-ultron-audit-v1" and d["slots_json_valid"] is True and d["configs_and_ui"][".config/overpulse/gaming-hud.json"] is True' \
  && grep -q 'Gaming AI HUD' "$TMP/overpulse-os-stage/README-QUICKSTART.md" \
  && grep -q 'overpulse-gaming-hud status' "$TMP/overpulse-os-stage/README-QUICKSTART.md"; then
  gaming_ok=1
fi
[ "$gaming_ok" = 1 ] && ok "$DESC" || bad "$DESC"

DESC="slots merge preserves existing slots and adds command"
if grep -q '"custom"' "$TMP/.local/share/aicore/slots.json" \
  && grep -q '"command"' "$TMP/.local/share/aicore/slots.json" \
  && grep -q 'Ultron Command Center' "$TMP/.local/share/aicore/slots.json"; then
  ok "$DESC"
else
  bad "$DESC"
fi

DESC="server.py patch adds missing ultron and mood-lock routes safely"
if grep -q '"/api/ultron"' "$TMP/overpulse-worker/hub-ui/server.py" \
  && grep -q '"/api/mood-lock"' "$TMP/overpulse-worker/hub-ui/server.py" \
  && grep -q '"/api/mood-lock/drawer"' "$TMP/overpulse-worker/hub-ui/server.py" \
  && python3 -c 'import ast, sys; ast.parse(open(sys.argv[1], encoding="utf-8").read())' "$TMP/overpulse-worker/hub-ui/server.py"; then
  ok "$DESC"
else
  bad "$DESC"
fi

DESC="second run is idempotent and preserves custom config and staged edits"
python3 - "$TMP/.config/overpulse/command-center.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p, encoding="utf-8"))
d["hud_theme"] = "custom-theme"
json.dump(d, open(p, "w", encoding="utf-8"), indent=2)
PY
echo '{"custom": true}' > "$TMP/overpulse-os-stage/system/etc/overpulse/command-center.json"
echo '{"custom": true}' > "$TMP/overpulse-os-stage/system/etc/overpulse/gaming-hud.json"
echo '<div>staged overlay edit</div>' > "$TMP/overpulse-os-stage/system/etc/overpulse/ui/gaming-hud-overlay.html"
if HOME="$TMP" bash "$INSTALLER" >"$TMP/install2.out" 2>"$TMP/install2.err" \
  && grep -q 'custom-theme' "$TMP/.config/overpulse/command-center.json" \
  && grep -q '"custom": true' "$TMP/overpulse-os-stage/system/etc/overpulse/command-center.json" \
  && grep -q '"custom": true' "$TMP/overpulse-os-stage/system/etc/overpulse/gaming-hud.json" \
  && grep -q 'staged overlay edit' "$TMP/overpulse-os-stage/system/etc/overpulse/ui/gaming-hud-overlay.html" \
  && python3 -c 'import json, sys; d = json.load(open(sys.argv[1], encoding="utf-8")); assert d["ai_frame_gen"] is False; assert d["android"]["refresh_hz"] == 90' "$TMP/.config/overpulse/gaming-hud.json"; then
  ok "$DESC"
else
  bad "$DESC"
fi

DESC="backups and quickstart were written"
backup_count="$(find "$TMP/.local/state/overpulse/all-in-one-backups" -type f 2>/dev/null | wc -l | tr -d ' ')"
if [ "$backup_count" -ge 1 ] && grep -q 'install-overpulse-all-in-one.sh' "$TMP/overpulse-os-stage/README-QUICKSTART.md"; then
  ok "$DESC"
else
  bad "$DESC"
fi

printf 'result: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
