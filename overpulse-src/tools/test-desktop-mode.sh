#!/usr/bin/env bash
# Self-test for Desktop Mode: configs, Hub UI shell, and /api/desktop endpoints.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
INDEX="$REPO/hub-ui/index.html"
SERVER="$REPO/hub-ui/server.py"
TMP="$(mktemp -d)"
SRV_PID=""
cleanup() {
  if [ -n "${SRV_PID:-}" ]; then
    kill "$SRV_PID" 2>/dev/null || true
    wait "$SRV_PID" 2>/dev/null || true
  fi
  rm -rf "$TMP"
}
trap cleanup EXIT

pass=0
fail=0
ok() { printf 'ok    %s\n' "$*"; pass=$((pass + 1)); }
bad() { printf 'FAIL  %s\n' "$*" >&2; fail=$((fail + 1)); }

for t in bash python3 grep sha256sum curl; do
  command -v "$t" >/dev/null 2>&1 || { echo "missing tool: $t" >&2; exit 1; }
done

# --- Config schema and desktop mode presence -------------------------------
if python3 - "$REPO" <<'PY'
import json, sys
from pathlib import Path

repo = Path(sys.argv[1])
desktop = json.loads((repo / "config/overpulse/desktop.json").read_text(encoding="utf-8"))
assert desktop["schema"] == "overpulse-desktop-v1", desktop
assert desktop["mode"] == "desktop"
assert desktop["wallpaper"] == "cyberpunk-tokyo", desktop["wallpaper"]
assert desktop["controls"] == {
    "volume": 70, "brightness": 80, "display_hz": 120,
    "dolby": "Cinema", "ultron_ai": True, "workload_profile": "Clear",
}, desktop["controls"]
assert set(desktop["toggles"]) == {"wifi", "bluetooth", "gaming_hud", "audio"}
assert all(isinstance(v, bool) for v in desktop["toggles"].values())
assert len(desktop["notifications"]) >= 3
assert all(n["id"] and n["title"] and n["glyph"] for n in desktop["notifications"])
notice_ids = {n["id"] for n in desktop["notifications"]}
assert {"pc-compat", "adreno-vulkan", "calendar"} <= notice_ids, notice_ids
ids = {s["id"] for s in desktop["schedule"]}
assert {"morning", "work", "standup", "game", "gamenight", "night"} <= ids, ids
assert all(isinstance(s["enabled"], bool) for s in desktop["schedule"])
apps = {"web", "files", "pc", "gaming", "terminal", "vm", "store", "settings", "trash", "power"}
assert set(desktop["windows"]) == apps, desktop["windows"].keys()
for app, win in desktop["windows"].items():
    for key in ("x", "y", "w", "h"):
        assert isinstance(win[key], int) and not isinstance(win[key], bool), (app, key)
    assert win["open"] is False and win["minimized"] is False, app
assert desktop["trash"] == []
for name in ("os_modes.json", "modes.json"):
    cfg = json.loads((repo / "config/overpulse" / name).read_text(encoding="utf-8"))
    mode = cfg["modes"]["desktop"]
    assert mode["label"] == "Desktop Mode", name
    assert mode["desktop"] is True and mode["accent"] == "#38f2ff", name
PY
then
  ok "desktop config and desktop mode entries are valid"
else
  bad "desktop config or mode entries are invalid"
fi

# --- Hub UI static shell, safety, and JS syntax -----------------------------
if python3 - "$INDEX" "$TMP/desktop.js" <<'PY'
import re, sys
from pathlib import Path

html = Path(sys.argv[1]).read_text(encoding="utf-8")
out = Path(sys.argv[2])
required = [
    'id="desktop-shell"', 'class="op-desktop-shell"', 'id="desktop-topbar"',
    'id="desktop-back"', 'id="desktop-home"', 'id="desktop-clock"',
    'id="desktop-network"', 'id="desktop-lock-pill"', 'id="desktop-ultron"',
    'id="desktop-workspace"', 'id="desktop-windows"', 'id="desktop-rail"',
    'class="op-desktop-quick-panel"', 'op_clay_circle_btn',
    'data-desktop-quick="wifi"', 'data-desktop-quick="bluetooth"',
    'data-desktop-quick="gaming_hud"', 'data-desktop-quick="display"',
    'data-desktop-quick="audio"', 'data-desktop-quick="ultron"',
    'data-desktop-quick="workload"', 'data-quick-state="workload"',
    'class="op-desktop-rail-card"', 'id="desktop-status-pill"',
    'id="desktop-pill-temp"', 'id="desktop-pill-clock"', 'id="desktop-pill-lock"',
    'id="desktop-notifications"', 'id="desktop-schedule"',
    'id="desktop-dock"', 'class="op-desktop-dock"',
    'data-desktop-app="web"', 'data-desktop-app="files"',
    'data-desktop-app="pc"', 'data-desktop-app="gaming"',
    'data-desktop-app="settings"', 'data-desktop-app="trash"',
    'data-desktop-app="power"', 'is-power',
    'id="desktop-ultron-drawer"', 'id="desktop-ultron-form"',
    'id="tab-desktop"', 'background: #E0121724;', 'border-radius: 20px;',
    'linear-gradient(160deg, #F5FFFFFF 0%, #DCE6F7 100%)', 'border-radius: 28px;',
    'linear-gradient(145deg, #25324C 0%, #141B2B 100%)', 'border-radius: 22px;',
    'border: 1.5px solid rgba(56, 242, 255, 0.68);',
    'body[data-mode="desktop"] .shell', 'body[data-mode="desktop"] .nav-circle-shell',
    'data-ui-mode="phone-hud"', 'data-ui-mode="desktop-hub"',
    'body[data-ui-mode="phone-hud"] .op-desktop-shell', 'body[data-ui-mode="desktop-hub"] .shell',
    'document.body.dataset.uiMode',
    'id="desktop-workspace-mode"', 'OVERPULSE DESKTOP', 'Synthwave Mix',
    'id="desktop-media-ticker"', 'id="desktop-media-label"', '98% AC',
    'id="desktop-power-label"', 'id="desktop-left-rail"', 'class="op-desktop-left-rail"',
    'id="desktop-shortcuts"', 'id="desktop-telemetry-badge"', 'id="desktop-telemetry-text"',
    'id="desktop-workspace-tabs"', 'data-desktop-workspace-tab="cyberpunk-tokyo"',
    'data-desktop-workspace-tab="rgb-galaxy"', 'id="desktop-app-drawer"',
    'id="desktop-drawer-search"', 'id="desktop-drawer-tabs"',
    'data-desktop-category="all"', 'data-desktop-category="desktop"',
    'data-desktop-category="gaming"', 'data-desktop-category="linux-vm"',
    'data-desktop-category="media"', 'data-desktop-category="system"',
    'id="desktop-drawer-grid"', 'id="desktop-drawer-empty"',
    'id="desktop-volume"', 'id="desktop-brightness"',
    'data-desktop-slider="volume"', 'data-desktop-slider="brightness"',
    'Tactical Controls', 'Schedule &amp; Calendar', 'Dolby Audio', 'Local Ultron AI',
    'Clear or Balanced', 'id="desktop-dock-apps"', 'data-desktop-drawer-open',
    'data-desktop-app="terminal"', 'data-desktop-app="vm"', 'data-desktop-app="store"',
    'DESKTOP_APP_DRAWER', 'renderDesktopDrawer', 'buildDesktopTerminal',
    'buildDesktopVm', 'buildDesktopStore', 'runDesktopTerminalCommand',
    'desktopSave({ controls:', 'desktopSave({ wallpaper:',
    'fetch("/api/desktop"', 'desktopSave({ window:', 'desktopSave({ dismiss_notification:',
    'desktopSave({ schedule:', 'desktopSave({ toggles:', 'startDesktopDrag', 'startDesktopResize',
    'openLocalWeb', 'apiErrorMessage', 'textContent', 'addEventListener',
    '"Game Mode"', 'updateDesktopGaming("game_mode"',
    '[["fast", "Fast"], ["medium", "Medium"], ["save", "Save"]]',
]
missing = [item for item in required if item not in html]
if missing:
    raise SystemExit("index missing: " + ", ".join(missing))
for banned in ("eval(", "new Function", "javascript:", "document.write", "innerHTML = item", "onclick="):
    if banned in html:
        raise SystemExit(f"desktop shell has unsafe pattern: {banned}")
# No remote URLs other than harmless XML namespace references.
cleaned = html.replace("http://www.w3.org/2000/svg", "").replace("http://127.0.0.1", "").replace("http://localhost", "")
if "http://" in cleaned or "https://" in cleaned:
    raise SystemExit("desktop shell has an external URL marker")
scripts = re.findall(r"<script[^>]*>(.*?)</script>", html, re.S)
if len(scripts) != 1:
    raise SystemExit(f"expected one inline script, found {len(scripts)}")
out.write_text(scripts[0], encoding="utf-8")
PY
then
  if command -v node >/dev/null 2>&1; then
    if node --check "$TMP/desktop.js" >/dev/null 2>"$TMP/node.err"; then
      ok "Hub UI desktop shell has all surfaces, safe local links, and valid JS"
    else
      bad "Hub UI desktop script has a syntax error: $(cat "$TMP/node.err")"
    fi
  else
    ok "Hub UI desktop shell has all surfaces and safe local links"
  fi
else
  bad "Hub UI desktop shell failed static checks"
fi

# --- First-boot seeding -----------------------------------------------------
FB_HOME="$TMP/fb-home"
FB_STAGE="$TMP/fb-stage"
mkdir -p "$FB_STAGE/system/etc/overpulse" "$FB_HOME/.config/overpulse"
cp "$REPO/config/overpulse/desktop.json" "$FB_STAGE/system/etc/overpulse/desktop.json"
if HOME="$FB_HOME" OVERPULSE_STAGE_DIR="$FB_STAGE" bash "$REPO/bin/overpulse-first-boot" >/dev/null 2>&1 \
  && cmp -s "$REPO/config/overpulse/desktop.json" "$FB_HOME/.config/overpulse/desktop.json"; then
  printf '{"custom":"keep"}\n' > "$FB_HOME/.config/overpulse/desktop.json"
  if HOME="$FB_HOME" OVERPULSE_STAGE_DIR="$FB_STAGE" bash "$REPO/bin/overpulse-first-boot" >/dev/null 2>&1 \
    && grep -qF '"custom":"keep"' "$FB_HOME/.config/overpulse/desktop.json"; then
    ok "first-boot seeds desktop.json and keeps existing user edits"
  else
    bad "first-boot overwrote desktop.json"
  fi
else
  bad "first-boot did not seed desktop.json"
fi

# --- Server API and persistence --------------------------------------------
HOME_DIR="$TMP/home"
mkdir -p "$HOME_DIR" "$TMP/bin"
PORT="$(python3 - <<'PY'
import socket
s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()
PY
)"
HOME="$HOME_DIR" python3 "$SERVER" --port "$PORT" > "$TMP/server.log" 2>&1 &
SRV_PID=$!
ready=0
for _ in $(seq 1 60); do
  if curl -fsS "http://127.0.0.1:$PORT/api/desktop" > "$TMP/desktop0.json" 2>/dev/null; then
    ready=1; break
  fi
  sleep 0.1
done
if [ "$ready" = 1 ]; then
  ok "Hub UI server starts and serves GET /api/desktop"
else
  bad "Hub UI server did not start for desktop API test"
  cat "$TMP/server.log" >&2 || true
  exit 1
fi

python3 - "$TMP/desktop0.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["ok"] is True and d["schema"] == "overpulse-desktop-state-v1", d
cfg = d["config"]
assert cfg["schema"] == "overpulse-desktop-v1", cfg
assert cfg["mode"] == "desktop"
assert cfg["wallpaper"] == "cyberpunk-tokyo", cfg["wallpaper"]
assert cfg["controls"] == {
    "volume": 70, "brightness": 80, "display_hz": 120,
    "dolby": "Cinema", "ultron_ai": True, "workload_profile": "Clear",
}, cfg["controls"]
assert len(cfg["notifications"]) == 3 and cfg["trash"] == []
for app in ("web", "pc", "gaming", "terminal", "vm", "store", "settings"):
    assert app in cfg["windows"], app
assert cfg["windows"]["web"]["open"] is False
assert d["runtime"]["workload_guard"] in ("CLEAR", "BUSY")
assert isinstance(d["places"], list) and any(p["id"] == "config" for p in d["places"])
PY
ok "desktop API returns normalized state, runtime, and places"

post() {
  local path="$1" payload="$2" out="$3"
  curl -fsS -X POST -H 'Content-Type: application/json' -d "$payload" "http://127.0.0.1:$PORT$path" > "$out"
}

if post /api/desktop '{"toggles":{"wifi":false,"gaming_hud":true}}' "$TMP/toggles.json" \
  && post /api/desktop '{"dismiss_notification":"pc-compat"}' "$TMP/dismiss.json" \
  && post /api/desktop '{"schedule":[{"id":"night","enabled":true}]}' "$TMP/schedule.json" \
  && post /api/desktop '{"window":{"app":"web","x":120,"y":88,"w":640,"h":420,"open":true,"minimized":false}}' "$TMP/window.json" \
  && post /api/desktop '{"controls":{"volume":42,"brightness":55,"display_hz":144,"dolby":"Music","ultron_ai":false,"workload_profile":"Balanced"}}' "$TMP/controls.json" \
  && post /api/desktop '{"wallpaper":"rgb-galaxy"}' "$TMP/wallpaper.json" \
  && python3 - "$TMP/toggles.json" "$TMP/dismiss.json" "$TMP/schedule.json" "$TMP/window.json" "$TMP/controls.json" "$TMP/wallpaper.json" "$HOME_DIR/.config/overpulse/desktop.json" <<'PY'
import json, sys
toggles = json.load(open(sys.argv[1], encoding="utf-8"))["config"]
assert toggles["toggles"]["wifi"] is False and toggles["toggles"]["gaming_hud"] is True, toggles
dismiss = json.load(open(sys.argv[2], encoding="utf-8"))["config"]
assert all(n["id"] != "pc-compat" for n in dismiss["notifications"]), dismiss
assert dismiss["trash"][0]["id"] == "pc-compat", dismiss["trash"]
sched = json.load(open(sys.argv[3], encoding="utf-8"))["config"]
night = next(s for s in sched["schedule"] if s["id"] == "night")
assert night["enabled"] is True, night
win = json.load(open(sys.argv[4], encoding="utf-8"))["config"]["windows"]["web"]
assert win == {"x": 120, "y": 88, "w": 640, "h": 420, "open": True, "minimized": False}, win
controls = json.load(open(sys.argv[5], encoding="utf-8"))["config"]["controls"]
assert controls == {"volume": 42, "brightness": 55, "display_hz": 144, "dolby": "Music", "ultron_ai": False, "workload_profile": "Balanced"}, controls
wallpaper = json.load(open(sys.argv[6], encoding="utf-8"))["config"]["wallpaper"]
assert wallpaper == "rgb-galaxy", wallpaper
persisted = json.load(open(sys.argv[7], encoding="utf-8"))
assert persisted["schema"] == "overpulse-desktop-v1"
assert persisted["windows"]["web"]["open"] is True
assert persisted["toggles"]["wifi"] is False
assert persisted["controls"]["display_hz"] == 144 and persisted["controls"]["ultron_ai"] is False
assert persisted["wallpaper"] == "rgb-galaxy"
PY
then
  ok "desktop API persists toggles, dismissals/trash, schedule, window geometry, controls, and wallpaper atomically"
else
  bad "desktop API persistence failed"
fi

# Clamping and validation.
if post /api/desktop '{"window":{"app":"power","x":-50,"y":9000,"w":10,"h":99999,"open":true}}' "$TMP/clamp.json" \
  && python3 - "$TMP/clamp.json" <<'PY'
import json, sys
win = json.load(open(sys.argv[1], encoding="utf-8"))["config"]["windows"]["power"]
assert win["x"] == 0 and win["y"] == 4000 and win["w"] == 280 and win["h"] == 1200, win
assert win["open"] is True
PY
then
  ok "desktop API clamps window geometry to safe bounds"
else
  bad "desktop API window clamp failed"
fi

bad_ok=1
before_hash="$(sha256sum "$HOME_DIR/.config/overpulse/desktop.json" | awk '{print $1}')"
for payload in '{"toggles":{"wifi":"yes"}}' '{"toggles":{"unknown":true}}' '{"dismiss_notification":"missing"}' \
  '{"schedule":[{"id":"missing","enabled":true}]}' '{"window":{"app":"hack","open":true}}' \
  '{"window":{"app":"web","w":true}}' '{"action":"reboot"}' '{"unknown":1}' \
  '{"wallpaper":"remote"}' '{"controls":"bad"}' '{"controls":{"volume":101}}' \
  '{"controls":{"brightness":true}}' '{"controls":{"display_hz":75}}' \
  '{"controls":{"dolby":"Mono"}}' '{"controls":{"ultron_ai":"yes"}}' \
  '{"controls":{"workload_profile":"Max"}}' '{"controls":{"unknown":1}}'; do
  code="$(curl -sS -o "$TMP/bad.json" -w '%{http_code}' -X POST -H 'Content-Type: application/json' -d "$payload" "http://127.0.0.1:$PORT/api/desktop")"
  if [ "$code" != "400" ]; then
    bad_ok=0
    echo "accepted invalid desktop payload: $payload (HTTP $code)" >&2
  fi
done
after_hash="$(sha256sum "$HOME_DIR/.config/overpulse/desktop.json" | awk '{print $1}')"
if [ "$bad_ok" = 1 ] && [ "$before_hash" = "$after_hash" ] && [ -z "$(find "$(dirname "$HOME_DIR/.config/overpulse/desktop.json")" -maxdepth 1 -name '*.tmp' -print -quit)" ]; then
  ok "desktop API rejects invalid payloads without changing saved state"
else
  bad "desktop API validation or atomic cleanup failed"
fi

# Reset, PC config GET, mode switch, and offline safe edit path.
if post /api/desktop '{"action":"clear_trash"}' "$TMP/clear.json" \
  && post /api/desktop '{"action":"reset"}' "$TMP/reset.json" \
  && post /api/mode '{"mode":"desktop"}' "$TMP/mode.json" \
  && curl -fsS "http://127.0.0.1:$PORT/api/pc/config" > "$TMP/pc.json" \
  && python3 - "$TMP/clear.json" "$TMP/reset.json" "$TMP/mode.json" "$HOME_DIR/.config/overpulse/os_modes.json" "$TMP/pc.json" <<'PY'
import json, sys
clear = json.load(open(sys.argv[1], encoding="utf-8"))["config"]
assert clear["trash"] == [], clear["trash"]
reset = json.load(open(sys.argv[2], encoding="utf-8"))["config"]
assert reset["toggles"] == {"wifi": True, "bluetooth": True, "gaming_hud": False, "audio": True}
assert reset["controls"] == {"volume": 70, "brightness": 80, "display_hz": 120, "dolby": "Cinema", "ultron_ai": True, "workload_profile": "Clear"}
assert reset["wallpaper"] == "cyberpunk-tokyo"
assert reset["windows"]["web"]["open"] is False
assert len(reset["notifications"]) == 3
modes = json.load(open(sys.argv[3], encoding="utf-8"))
assert modes["active_mode"] == "desktop" and "desktop" in modes["config"]["modes"]
saved_modes = json.load(open(sys.argv[4], encoding="utf-8"))
assert saved_modes["active_mode"] == "desktop" and "desktop" in saved_modes["modes"]
pc = json.load(open(sys.argv[5], encoding="utf-8"))
assert pc["ok"] is True and "pc_compat" in pc and "manifest" in pc
PY
then
  ok "desktop API supports clear_trash, reset, desktop mode switch, and PC config read"
else
  bad "desktop API reset/mode/PC config checks failed"
fi

# PC config write endpoint and cleanup; no remote requests are made by server.
if post /api/pc/config '{"profile":"performance"}' "$TMP/pcwrite.json" \
  && python3 - "$TMP/pcwrite.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["ok"] is True and d["pc_compat"]["profile"] == "performance", d
PY
then
  ok "PC config update endpoint works for the desktop PC window"
else
  bad "PC config update endpoint failed"
fi

printf 'result: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
