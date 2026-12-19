#!/usr/bin/env bash
# Self-test for the Gaming AI HUD CLI, overlay fragment, Hub API, and installer.
# Runs in temporary HOME trees and never writes to the real user profile.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
CLI="$REPO/bin/overpulse-gaming-hud"
ADVISOR="$REPO/bin/overpulse-ultron-advisor"
ASK="$REPO/bin/overpulse-ultron-ask"
AUDIT="$REPO/bin/overpulse-ultron-audit"
OPTIMIZE="$REPO/bin/overpulse-optimize"
PACK="$REPO/bin/overpulse-pack-release"
FIRST_BOOT="$REPO/bin/overpulse-first-boot"
OVERLAY="$REPO/hub-ui/gaming-hud-overlay.html"
CFG="$REPO/config/overpulse/gaming-hud.json"
MASTER="$REPO/overpulse-gaming-hud-master.sh"
SERVER="$REPO/hub-ui/server.py"
TMP="$(mktemp -d)"
SRV_PID=""
MOCK_PID=""
ASK_PID=""
cleanup() {
  for pid in "${SRV_PID:-}" "${MOCK_PID:-}" "${ASK_PID:-}"; do
    if [ -n "$pid" ]; then
      kill "$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
    fi
  done
  rm -rf "$TMP"
}
trap cleanup EXIT

pass=0
fail=0
ok() { printf 'ok    %s\n' "$*"; pass=$((pass + 1)); }
bad() { printf 'FAIL  %s\n' "$*" >&2; fail=$((fail + 1)); }

for t in bash python3 cmp sha256sum grep; do
  command -v "$t" >/dev/null 2>&1 || { echo "missing tool: $t" >&2; exit 1; }
done

# --- Static files -----------------------------------------------------------
if [ -x "$CLI" ] && [ -x "$ADVISOR" ] && [ -x "$ASK" ] && [ -x "$AUDIT" ] \
  && [ -x "$OPTIMIZE" ] && [ -x "$PACK" ] && [ -x "$FIRST_BOOT" ] \
  && [ -s "$OVERLAY" ] && [ -s "$CFG" ] && [ -x "$MASTER" ]; then
  ok "repo files exist and CLIs are executable"
else
  bad "repo files missing or not executable"
fi

if bash -n "$CLI" && bash -n "$ADVISOR" && bash -n "$ASK" && bash -n "$AUDIT" \
  && bash -n "$OPTIMIZE" && bash -n "$PACK" && bash -n "$FIRST_BOOT" \
  && bash -n "$MASTER" && python3 - "$CFG" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["schema"] == "overpulse-gaming-hud-v2", d
assert d["platform"] == "auto"
assert d["thermal_profile"] == "OverPulse Max"
assert d["game_mode"] == "fast"
assert d["ai_frame_gen"] is True
assert d["android"] == {
    "refresh_hz": 120, "touch_overlay": True,
    "renderer": "skiavkthreaded", "latch_unsignaled": True,
}
assert d["pc"] == {
    "dxvk_shader_cache": True, "compat_layer": "auto",
    "dinput_override": "dinput8", "borderless_fullscreen": True,
}
assert d["telemetry"]["fps"] == 120
assert d["telemetry"]["cpu"] == 42
assert d["telemetry"]["gpu"] == 78
assert d["telemetry"]["npu"] == 65
assert d["telemetry"]["temp_c"] == 38
assert d["telemetry"]["wave"] == [48, 52, 46, 55, 50, 62, 58, 76, 60, 54, 68, 72, 64, 59, 63]
PY
then
  ok "CLI, installer, and default config are valid"
else
  bad "CLI, installer, or default config is invalid"
fi

# --- Overlay fragment checks ------------------------------------------------
if python3 - "$OVERLAY" "$TMP/overlay.js" <<'PY'
import sys
from html.parser import HTMLParser
from pathlib import Path

html = Path(sys.argv[1]).read_text(encoding="utf-8")
out = Path(sys.argv[2])
required = [
    'id="op-gaming-hud"', 'class="op-hud-wrap"', 'data-platform="pc"',
    'id="op-ai-orb"', 'class="op-orb-face"', '•‿•',
    'class="op-panel"', 'aria-label="OverPulse Gaming AI HUD"',
    'class="op-nav"', 'data-tab="controls"', 'data-tab="performance"',
    'data-tab="ai-boost"', 'data-tab="keyboard"', 'data-tab="exit"',
    'data-plat="android"', 'data-plat="pc"', 'data-set="ai_frame_gen"',
    'data-set="dxvk_shader_cache"', 'data-set="workload_lock"',
    'data-set="touch_overlay"',     'data-profile="OverPulse Max"',
    'data-profile="Balanced"', 'data-profile="Battery"',
    'data-game-mode="fast"', 'data-game-mode="medium"',
    'data-game-mode="save"', 'id="op-game-mode-detail"',
    'data-hz="120"', 'id="op-fps"', 'id="op-spark"', 'id="op-spark-line"',
    'stroke="url(#opGrad)"', 'id="op-cpu-val"', 'id="op-gpu-val"',
    'id="op-npu-val"', 'id="op-temp"', 'id="op-lock-state"',
    'id="op-hud-reopen"', 'id="op-panel-title"', 'id="op-platform-detail"',
    'id="op-ultron-advice"', 'class="op-advice"', 'op-ultron-card',
    'Tap the AI orb to scan CPU, GPU &amp; RAM for best game settings.',
    'id="op-ask-ultron-form"', 'id="op-ask-ultron-input"', 'id="op-ask-ultron-answer"',
    'id="op-ask-ultron-send"', 'maxlength="2000"',
    'fetch("/api/gaming-hud"', 'fetch("/api/ultron/advise"', 'fetch("/api/ultron/ask"',
    'function fetchAdvice()', 'function submitUltronQuestion(',
    'ultronAskInFlight', 'AbortController',
    'answerEl.textContent', 'overpulse:ai-assist',
    'overpulse:gaming-hud-change', 'http://127.0.0.1:8081/v1',
    'textContent', 'addEventListener',
]
missing = [item for item in required if item not in html]
if missing:
    raise SystemExit("overlay missing: " + ", ".join(missing))
import re
boost = re.search(r'<section[^>]*id="op-panel-ai-boost"[^>]*>(.*?)</section>', html, re.S)
if not boost:
    raise SystemExit("AI Boost panel missing")
for item in ('id="op-ask-ultron-form"', 'id="op-ask-ultron-input"', 'id="op-ask-ultron-answer"'):
    if item not in boost.group(1):
        raise SystemExit("Ask Ultron input is not in the AI Boost panel: " + item)
for banned in ("innerHTML", "outerHTML", "insertAdjacentHTML", "document.write",
               "eval(", "new Function", "<script src", "javascript:",
               "onclick=", "http://", "https://"):
    if banned == "http://" or banned == "https://":
        # Only the local Ultron endpoint may use http://; no remote URLs.
        cleaned = html.replace("http://127.0.0.1:8081/v1", "")
        if banned in cleaned:
            raise SystemExit(f"overlay has an external URL marker: {banned}")
        continue
    if banned in html:
        raise SystemExit(f"overlay has unsafe pattern: {banned}")

class ScriptCollector(HTMLParser):
    def __init__(self):
        super().__init__()
        self.in_script = False
        self.parts = []
    def handle_starttag(self, tag, attrs):
        if tag == "script":
            if self.in_script:
                raise SystemExit("nested script")
            self.in_script = True
    def handle_endtag(self, tag):
        if tag == "script":
            self.in_script = False
    def handle_data(self, data):
        if self.in_script:
            self.parts.append(data)

collector = ScriptCollector()
collector.feed(html)
script = "".join(collector.parts)
if "function load()" not in script or "function render()" not in script:
    raise SystemExit("overlay script is incomplete")
out.write_text(script, encoding="utf-8")
PY
then
  if command -v node >/dev/null 2>&1; then
    if node --check "$TMP/overlay.js" >/dev/null 2>"$TMP/node.err"; then
      ok "overlay has all guide controls, XSS-safe JS, and valid JS syntax"
    else
      bad "overlay JS syntax error: $(cat "$TMP/node.err")"
    fi
  else
    ok "overlay has all guide controls and XSS-safe JS (node not installed)"
  fi
else
  bad "overlay fragment checks failed"
fi

# --- CLI behavior -----------------------------------------------------------
CHOME="$TMP/cli-home"
mkdir -p "$CHOME"
HUD="$CHOME/.config/overpulse/gaming-hud.json"
LOCK="$CHOME/.local/state/aicore/active_workload"

status="$(HOME="$CHOME" "$CLI" status)"
expected="platform=pc (mode=auto) profile='OverPulse Max' game_mode=fast frame_gen=True dxvk=True hz=120 lock=CLEAR"
if [ "$status" = "$expected" ] && [ -s "$HUD" ]; then
  ok "CLI status line matches the expected format and seeds JSON"
else
  bad "CLI status mismatch: '$status'"
fi

if HOME="$CHOME" "$CLI" json | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["schema"] == "overpulse-gaming-hud-v2"
assert d["active_platform"] == "pc"
assert d["game_mode"] == "fast"
assert d["android"]["refresh_hz"] == 120
assert d["pc"]["dxvk_shader_cache"] is True
assert len(d["telemetry"]["wave"]) == 15
' && ANDROID_ROOT=/system HOME="$CHOME" "$CLI" json | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["detected_platform"] == "android", d
assert d["active_platform"] == "android", d
'; then
  ok "CLI json reports defaults, active platform, and Android detection"
else
  bad "CLI json output is wrong"
fi

if HOME="$CHOME" "$CLI" set platform android >/dev/null \
  && HOME="$CHOME" "$CLI" set ai_frame_gen off >/dev/null \
  && HOME="$CHOME" "$CLI" set dxvk_shader_cache no >/dev/null \
  && HOME="$CHOME" "$CLI" set compat_layer box64 >/dev/null \
  && HOME="$CHOME" "$CLI" set refresh_hz 144 >/dev/null \
  && HOME="$CHOME" "$CLI" set touch_overlay 0 >/dev/null \
  && HOME="$CHOME" "$CLI" set renderer freedreno_vk >/dev/null \
  && HOME="$CHOME" "$CLI" set thermal_profile Balanced >/dev/null \
  && HOME="$CHOME" "$CLI" set active_tab controls >/dev/null \
  && HOME="$CHOME" "$CLI" json | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["platform"] == "android"
assert d["active_platform"] == "android"
assert d["ai_frame_gen"] is False
assert d["pc"]["dxvk_shader_cache"] is False
assert d["pc"]["compat_layer"] == "box64"
assert d["android"]["refresh_hz"] == 144
assert d["android"]["touch_overlay"] is False
assert d["android"]["renderer"] == "freedreno_vk"
assert d["thermal_profile"] == "Balanced"
assert d["game_mode"] == "medium"
assert d["active_tab"] == "controls"
' && [ -z "$(find "$(dirname "$HUD")" -maxdepth 1 -name '.tmp_*' -print)" ]; then
  ok "CLI set persists validated values with an atomic JSON write"
else
  bad "CLI set or persistence failed"
fi

if HOME="$CHOME" "$CLI" set game_mode save >/dev/null \
  && HOME="$CHOME" "$CLI" json | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["game_mode"] == "save" and d["thermal_profile"] == "Battery", d
' \
  && HOME="$CHOME" "$CLI" set game_mode Medium >/dev/null \
  && HOME="$CHOME" "$CLI" json | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["game_mode"] == "medium" and d["thermal_profile"] == "Balanced", d
' \
  && HOME="$CHOME" "$CLI" set thermal_profile Battery >/dev/null \
  && HOME="$CHOME" "$CLI" json | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["game_mode"] == "save" and d["thermal_profile"] == "Battery", d
'; then
  ok "CLI game_mode Fast/Medium/Save maps to a thermal profile and back"
else
  bad "CLI game_mode mapping failed"
fi

before="$(sha256sum "$HUD" | awk '{print $1}')"
invalid_ok=1
for pair in "platform windows" "refresh_hz 999" "refresh_hz abc" "compat_layer wine" \
  "thermal_profile Turbo" "game_mode Turbo" "active_tab exit" "renderer ../../etc" \
  "ai_frame_gen maybe" "unknown_key 1"; do
  set -- $pair
  if HOME="$CHOME" "$CLI" set "$1" "$2" >/dev/null 2>&1; then
    invalid_ok=0
    echo "accepted invalid set: $pair" >&2
  fi
done
after="$(sha256sum "$HUD" | awk '{print $1}')"
if [ "$invalid_ok" = 1 ] && [ "$before" = "$after" ]; then
  ok "CLI rejects invalid keys and values without changing JSON"
else
  bad "CLI validation failed"
fi

if printf 'garbage\n' > "$HUD" \
  && HOME="$CHOME" "$CLI" status | grep -q "profile='OverPulse Max'" \
  && HOME="$CHOME" "$CLI" set platform auto >/dev/null \
  && python3 -c 'import json, sys; d = json.load(open(sys.argv[1], encoding="utf-8")); assert d["schema"] == "overpulse-gaming-hud-v2"' "$HUD"; then
  ok "CLI recovers from corrupt JSON and writes valid JSON again"
else
  bad "CLI corrupt JSON recovery failed"
fi

# Workload lock ownership: hold our own lock; never delete a foreign lock.
if HOME="$CHOME" "$CLI" set workload_lock on >/dev/null \
  && [ "$(cat "$LOCK")" = "gaming-hud-pc" ] \
  && HOME="$CHOME" "$CLI" status | grep -q 'lock=BUSY' \
  && HOME="$CHOME" "$CLI" set workload_lock off >/dev/null \
  && [ ! -e "$LOCK" ] \
  && HOME="$CHOME" "$CLI" status | grep -q 'lock=CLEAR'; then
  ok "CLI workload lock turns on with its owner tag and clears itself"
else
  bad "CLI workload lock on/off failed"
fi

mkdir -p "$(dirname "$LOCK")"
printf 'pc-game-hub:test:123\n' > "$LOCK"
lock_kept=0
if HOME="$CHOME" "$CLI" set workload_lock off >/dev/null \
  && [ "$(cat "$LOCK")" = "pc-game-hub:test:123" ] \
  && HOME="$CHOME" "$CLI" status | grep -q 'lock=BUSY' \
  && HOME="$CHOME" "$CLI" set workload_lock 1 >/dev/null \
  && [ "$(cat "$LOCK")" = "pc-game-hub:test:123" ]; then
  lock_kept=1
fi
rm -f "$LOCK"
if [ "$lock_kept" = 1 ]; then
  ok "CLI keeps foreign workload locks and reports BUSY"
else
  bad "CLI deleted or replaced a foreign workload lock"
fi

# --- Ultron advisor, ask, and first-boot seeder -----------------------------
ADV_HOME="$TMP/advisor-home"
mkdir -p "$ADV_HOME/.config/overpulse"
cat > "$ADV_HOME/.config/overpulse/gaming-hud.json" <<'JSON'
{
  "platform": "android",
  "thermal_profile": "OverPulse Max",
  "ai_frame_gen": false,
  "android": {"refresh_hz": 120},
  "pc": {"dxvk_shader_cache": true},
  "telemetry": {"fps": 90, "cpu": 70, "gpu": 80, "npu": 65, "temp_c": 52}
}
JSON
printf 'MemTotal: 8000000 kB\nMemAvailable: 512000 kB\n' > "$TMP/meminfo-hot"
printf 'MemTotal: 4000000 kB\nMemAvailable: 2560000 kB\n' > "$TMP/meminfo-cool"
PC_HOME="$TMP/advisor-pc"
mkdir -p "$PC_HOME/.config/overpulse"
cat > "$PC_HOME/.config/overpulse/gaming-hud.json" <<'JSON'
{
  "platform": "pc",
  "thermal_profile": "OverPulse Max",
  "ai_frame_gen": false,
  "android": {"refresh_hz": 120},
  "pc": {"dxvk_shader_cache": false},
  "telemetry": {"fps": 120, "cpu": 30, "gpu": 70, "npu": 40, "temp_c": 38}
}
JSON
if HOME="$ADV_HOME" OVERPULSE_MEMINFO="$TMP/meminfo-hot" "$ADVISOR" "Test Game" > "$TMP/adv-hot.json" \
  && HOME="$PC_HOME" OVERPULSE_MEMINFO="$TMP/meminfo-cool" "$ADVISOR" "PC Game" > "$TMP/adv-pc.json" \
  && python3 - "$TMP/adv-hot.json" "$TMP/adv-pc.json" <<'PY'
import json, sys
hot = json.load(open(sys.argv[1], encoding="utf-8"))
pc = json.load(open(sys.argv[2], encoding="utf-8"))
assert hot["ok"] is True and hot["schema"] == "overpulse-ultron-advice-v1", hot
assert hot["game"] == "Test Game" and hot["platform"] == "android", hot
assert hot["memory"]["available_mb"] == 500 and hot["memory"]["pressure"] == "high", hot
hot_recs = {item["setting"]: item["value"] for item in hot["recommendations"]}
assert hot_recs.get("thermal_profile") == "Battery", hot_recs
assert hot_recs.get("refresh_hz") == 60, hot_recs
assert hot_recs.get("workload_lock") is True, hot_recs
assert hot_recs.get("background_apps") == "close unused apps", hot_recs
assert "ai_frame_gen" not in hot_recs, hot_recs
assert "Test Game" in hot["advice"] and "52" in hot["advice"], hot["advice"]
assert pc["ok"] is True and pc["platform"] == "pc", pc
assert pc["memory"]["pressure"] == "low", pc["memory"]
pc_recs = {item["setting"]: item["value"] for item in pc["recommendations"]}
assert pc_recs.get("dxvk_shader_cache") is True, pc_recs
assert pc_recs.get("ai_frame_gen") is True, pc_recs
assert "thermal_profile" not in pc_recs and "refresh_hz" not in pc_recs, pc_recs
PY
then
  ok "Ultron advisor builds safe Android and PC advice from HUD, lock, and RAM data"
else
  bad "Ultron advisor output is wrong"
fi

if HOME="$TMP/ask-home" OVERPULSE_ULTRON_ENDPOINT="http://127.0.0.1:1/v1" "$ASK" "hello" \
  | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["ok"] is False and "not reachable" in d["error"].lower(), d
' \
  && HOME="$TMP/ask-home" "$ASK" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["ok"] is False and "required" in d["error"].lower(), d
'; then
  ok "Ultron ask CLI returns JSON errors for offline and empty questions"
else
  bad "Ultron ask CLI error handling failed"
fi

# Cloud endpoint formats, key auth, and key isolation for the ask CLI.
cat > "$TMP/ask-mock.py" <<'PY'
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer

log_path = sys.argv[2]


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0") or "0")
        body = json.loads(self.rfile.read(length).decode("utf-8")) if length else {}
        headers = {k.lower(): v for k, v in self.headers.items()}
        with open(log_path, "a", encoding="utf-8") as fh:
            fh.write(json.dumps({"path": self.path, "headers": headers}) + "\n")
        if self.path.endswith(":generateContent"):
            question = ""
            contents = body.get("contents") if isinstance(body, dict) else None
            if isinstance(contents, list) and contents and isinstance(contents[0], dict):
                parts = contents[0].get("parts")
                if isinstance(parts, list) and parts and isinstance(parts[0], dict):
                    question = str(parts[0].get("text", ""))
            reply = {"candidates": [{"content": {"parts": [{"text": "gemini reply: " + question}]}}]}
            self.send_response(200)
        elif self.path.endswith("/chat/completions"):
            question = ""
            messages = body.get("messages") if isinstance(body, dict) else None
            if isinstance(messages, list):
                for msg in reversed(messages):
                    if isinstance(msg, dict) and msg.get("role") == "user":
                        question = str(msg.get("content", ""))
                        break
            reply = {"choices": [{"message": {"role": "assistant", "content": "openai reply: " + question}}]}
            self.send_response(200)
        else:
            reply = {"error": "not found"}
            self.send_response(404)
        raw = json.dumps(reply).encode("utf-8")
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def log_message(self, *args):
        pass


HTTPServer(("0.0.0.0", int(sys.argv[1])), Handler).serve_forever()
PY
ASK_PORT="$(python3 -c 'import socket; s=socket.socket(); s.bind(("0.0.0.0", 0)); print(s.getsockname()[1]); s.close()')"
ASK_HOST="$(python3 - <<'PY'
import socket
ip = ""
try:
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.connect(("8.8.8.8", 80))
    ip = s.getsockname()[0]
    s.close()
except OSError:
    pass
if not ip or ip.startswith("127."):
    ip = "127.0.0.1"
print(ip)
PY
)"
ASK_LOG="$TMP/ask-mock.jsonl"
python3 "$TMP/ask-mock.py" "$ASK_PORT" "$ASK_LOG" > "$TMP/ask-mock.log" 2>&1 &
ASK_PID=$!
ask_ready=0
for _ in $(seq 1 100); do
  if python3 - "$ASK_PORT" <<'PY' 2>/dev/null
import socket, sys
with socket.create_connection(("127.0.0.1", int(sys.argv[1])), timeout=0.2):
    pass
PY
  then
    ask_ready=1
    break
  fi
  sleep 0.05
done
ASK_HOME="$TMP/ask-cloud-home"
mkdir -p "$ASK_HOME/.local/share/aicore"
printf 'GROQ_API_KEY="test-groq-key"\nGEMINI_API_KEY="test-gemini-key"\n' > "$TMP/ask-keys.env"
cat > "$TMP/ask-groq-slots.json" <<JSON
{"active_slot":"groq_slot","slots":{"groq_slot":{"provider":"groq","endpoint":"http://$ASK_HOST:$ASK_PORT/v1beta/openai","model":"mock","env_key":"GROQ_API_KEY"}}}
JSON
cat > "$TMP/ask-gemini-slots.json" <<JSON
{"active_slot":"gemini_slot","slots":{"gemini_slot":{"provider":"gemini","endpoint":"http://$ASK_HOST:$ASK_PORT/v1beta","model":"gemini-2.5-flash","env_key":"GEMINI_API_KEY"}}}
JSON
cat > "$TMP/ask-local-slots.json" <<JSON
{"active_slot":"local_slot","slots":{"local_slot":{"provider":"local","endpoint":"http://127.0.0.1:$ASK_PORT/v1","model":"ultron-local","env_key":"GROQ_API_KEY"}}}
JSON
if [ "$ask_ready" = 1 ] && [ "${ASK_HOST#127.}" = "$ASK_HOST" ] \
  && HOME="$ASK_HOME" OVERPULSE_SLOTS_FILE="$TMP/ask-groq-slots.json" \
    OVERPULSE_CLOUD_KEYS="$TMP/ask-keys.env" NO_PROXY="*" no_proxy="*" \
    "$ASK" "groq q" > "$TMP/ask-groq.out" 2> "$TMP/ask-groq.err" \
  && HOME="$ASK_HOME" OVERPULSE_SLOTS_FILE="$TMP/ask-gemini-slots.json" \
    OVERPULSE_CLOUD_KEYS="$TMP/ask-keys.env" NO_PROXY="*" no_proxy="*" \
    "$ASK" "gemini q" > "$TMP/ask-gemini.out" 2> "$TMP/ask-gemini.err" \
  && GROQ_API_KEY="test-groq-key" HOME="$ASK_HOME" OVERPULSE_SLOTS_FILE="$TMP/ask-local-slots.json" \
    OVERPULSE_CLOUD_KEYS="$TMP/ask-keys.env" \
    "$ASK" "local q" > "$TMP/ask-local.out" 2> "$TMP/ask-local.err" \
  && python3 - "$TMP" <<'PY'
import json, sys
from pathlib import Path

tmp = Path(sys.argv[1])
lines = [json.loads(line) for line in (tmp / "ask-mock.jsonl").read_text(encoding="utf-8").splitlines() if line.strip()]
assert len(lines) == 3, lines
groq, gemini, local = lines
assert groq["path"] == "/v1beta/openai/chat/completions", groq
assert groq["headers"].get("authorization") == "Bearer test-groq-key", groq["headers"]
assert "x-goog-api-key" not in groq["headers"], groq["headers"]
assert gemini["path"] == "/v1beta/models/gemini-2.5-flash:generateContent", gemini
assert gemini["headers"].get("x-goog-api-key") == "test-gemini-key", gemini["headers"]
assert "authorization" not in gemini["headers"], gemini["headers"]
assert local["path"] == "/v1/chat/completions", local
assert "authorization" not in local["headers"], local["headers"]
assert "x-goog-api-key" not in local["headers"], local["headers"]

groq_out = json.loads((tmp / "ask-groq.out").read_text(encoding="utf-8"))
gemini_out = json.loads((tmp / "ask-gemini.out").read_text(encoding="utf-8"))
local_out = json.loads((tmp / "ask-local.out").read_text(encoding="utf-8"))
assert groq_out["ok"] is True and groq_out["answer"] == "openai reply: groq q", groq_out
assert groq_out["model"] == "mock", groq_out
assert gemini_out["ok"] is True and gemini_out["answer"] == "gemini reply: gemini q", gemini_out
assert gemini_out["model"] == "gemini-2.5-flash", gemini_out
assert local_out["ok"] is True and local_out["answer"] == "openai reply: local q", local_out
for item in (groq_out, gemini_out, local_out):
    assert set(("ok", "question", "answer", "endpoint", "model")).issubset(item), item
for name in ("ask-groq.err", "ask-gemini.err", "ask-local.err"):
    assert (tmp / name).read_text(encoding="utf-8") == "", name
combined = "".join((tmp / name).read_text(encoding="utf-8") for name in ("ask-groq.out", "ask-gemini.out", "ask-local.out"))
assert "test-groq-key" not in combined and "test-gemini-key" not in combined
PY
then
  ok "Ultron ask CLI builds OpenAI-compatible and Gemini URLs, sends keys only to remote endpoints, and never leaks key values"
else
  bad "Ultron ask CLI cloud endpoint or key safety checks failed: $(cat "$TMP/ask-groq.err" "$TMP/ask-gemini.err" "$TMP/ask-local.err" 2>/dev/null)"
fi
kill "$ASK_PID" 2>/dev/null || true
wait "$ASK_PID" 2>/dev/null || true
ASK_PID=""

FB_HOME="$TMP/first-boot-home"
FB_STAGE="$FB_HOME/overpulse-os-stage"
mkdir -p "$FB_STAGE/system/etc/overpulse/aicore" "$FB_STAGE/system/etc/overpulse/ui" \
  "$FB_STAGE/system/bin" "$FB_HOME/.config/overpulse" "$FB_HOME/bin"
cp "$CFG" "$FB_STAGE/system/etc/overpulse/gaming-hud.json"
for name in mood-lockscreen.json nav-circle.json pc-compat.json command-center.json; do
  printf '{"seed":"%s"}\n' "$name" > "$FB_STAGE/system/etc/overpulse/$name"
done
printf '{"schema":"seeded-slots"}\n' > "$FB_STAGE/system/etc/overpulse/aicore/slots.json"
for name in lockscreen-mood-drawer.html nav-circle-overlay.html; do
  printf '<div>seed %s</div>\n' "$name" > "$FB_STAGE/system/etc/overpulse/ui/$name"
done
cp "$OVERLAY" "$FB_STAGE/system/etc/overpulse/ui/gaming-hud-overlay.html"
for name in overpulse-mood-drawer overpulse-nav-circle overpulse-ultron \
  overpulse-gaming-hud overpulse-ultron-advisor overpulse-ultron-ask \
  overpulse-ultron-audit overpulse-optimize overpulse-pack-release; do
  cp "$REPO/bin/$name" "$FB_STAGE/system/bin/$name"
done
cp "$FIRST_BOOT" "$FB_STAGE/system/bin/overpulse-first-boot"
printf '#!/usr/bin/env bash\necho pc-compat\n' > "$FB_STAGE/system/bin/overpulse-pc-compat"
chmod +x "$FB_STAGE/system/bin/overpulse-pc-compat"
cp "$CLI" "$FB_STAGE/system/bin/overpulse-ai-route"
printf '{"user":"keep"}\n' > "$FB_HOME/.config/overpulse/gaming-hud.json"
printf '#!/usr/bin/env bash\necho keep\n' > "$FB_HOME/bin/overpulse-ultron-ask"
if HOME="$FB_HOME" bash "$FIRST_BOOT" > "$TMP/first-boot.out" 2> "$TMP/first-boot.err"; then
  fb_ok=1
  [ -s "$FB_HOME/.config/overpulse/mood-lockscreen.json" ] || fb_ok=0
  [ -s "$FB_HOME/.config/overpulse/pc-compat.json" ] || fb_ok=0
  [ -s "$FB_HOME/.config/overpulse/lockscreen-mood-drawer.html" ] || fb_ok=0
  [ -s "$FB_HOME/.config/overpulse/nav-circle-overlay.html" ] || fb_ok=0
  cmp -s "$OVERLAY" "$FB_HOME/.config/overpulse/gaming-hud-overlay.html" || fb_ok=0
  grep -q '"seeded-slots"' "$FB_HOME/.local/share/aicore/slots.json" || fb_ok=0
  grep -q '"user":"keep"' "$FB_HOME/.config/overpulse/gaming-hud.json" || fb_ok=0
  grep -q 'echo keep' "$FB_HOME/bin/overpulse-ultron-ask" || fb_ok=0
  [ -x "$FB_HOME/bin/overpulse-gaming-hud" ] || fb_ok=0
  [ -x "$FB_HOME/bin/overpulse-ultron-advisor" ] || fb_ok=0
  [ -x "$FB_HOME/bin/overpulse-ultron-audit" ] || fb_ok=0
  [ -x "$FB_HOME/bin/overpulse-optimize" ] || fb_ok=0
  [ -x "$FB_HOME/bin/overpulse-pack-release" ] || fb_ok=0
  [ -x "$FB_HOME/bin/overpulse-ai-route" ] || fb_ok=0
  [ -d "$FB_HOME/.local/share/aicore/models" ] || fb_ok=0
  [ -d "$FB_HOME/.local/state/aicore" ] || fb_ok=0
  [ ! -s "$TMP/first-boot.err" ] || fb_ok=0
  if [ "$fb_ok" = 1 ]; then
    ok "first-boot seeds missing configs, UI, slots, and CLIs without overwriting user files"
  else
    bad "first-boot seeding result is wrong"
  fi
else
  bad "first-boot failed: $(cat "$TMP/first-boot.err")"
fi
FB_HELP="$TMP/first-boot-help"
mkdir -p "$FB_HELP"
if HOME="$FB_HELP" bash "$FIRST_BOOT" --help > "$TMP/first-boot-help.out" 2> "$TMP/first-boot-help.err" \
  && [ ! -s "$TMP/first-boot-help.err" ] \
  && grep -qF 'Usage: overpulse-first-boot' "$TMP/first-boot-help.out" \
  && [ -z "$(find "$FB_HELP" -mindepth 1 -print -quit)" ]; then
  ok "first-boot --help prints usage without writing files"
else
  bad "first-boot --help failed or wrote files"
fi

# --- Hub UI server API ------------------------------------------------------
SRV_HOME="$TMP/server-home"
mkdir -p "$SRV_HOME/bin"
cp "$CLI" "$SRV_HOME/bin/overpulse-gaming-hud"
cp "$ADVISOR" "$SRV_HOME/bin/overpulse-ultron-advisor"
cp "$ASK" "$SRV_HOME/bin/overpulse-ultron-ask"
chmod 755 "$SRV_HOME/bin/overpulse-gaming-hud" "$SRV_HOME/bin/overpulse-ultron-advisor" "$SRV_HOME/bin/overpulse-ultron-ask"
printf 'MemTotal: 8000000 kB\nMemAvailable: 512000 kB\n' > "$TMP/meminfo-server"
MOCK_PORT="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')"
cat > "$TMP/mock-ultron.py" <<'PY'
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer

class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.endswith("/models"):
            raw = b'{"data":[{"id":"mock-ultron"}]}'
            self.send_response(200)
        else:
            raw = b'{"error":"not found"}'
            self.send_response(404)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0") or "0")
        body = json.loads(self.rfile.read(length).decode("utf-8")) if length else {}
        question = ""
        messages = body.get("messages") if isinstance(body, dict) else None
        if isinstance(messages, list):
            for msg in reversed(messages):
                if isinstance(msg, dict) and msg.get("role") == "user":
                    question = str(msg.get("content", ""))
                    break
        if self.path.endswith("/chat/completions"):
            reply = {"choices": [{"message": {"role": "assistant", "content": "mock ultron reply: " + question}}]}
            raw = json.dumps(reply).encode("utf-8")
            self.send_response(200)
        else:
            raw = b'{"error":"not found"}'
            self.send_response(404)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def log_message(self, *args):
        pass

HTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
PY
python3 "$TMP/mock-ultron.py" "$MOCK_PORT" > "$TMP/mock-ultron.log" 2>&1 &
MOCK_PID=$!
PORT="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')"
HOME="$SRV_HOME" OVERPULSE_ULTRON_ENDPOINT="http://127.0.0.1:$MOCK_PORT/v1" \
  OVERPULSE_MEMINFO="$TMP/meminfo-server" \
  python3 "$SERVER" --port "$PORT" > "$TMP/server.log" 2>&1 &
SRV_PID=$!
ready=0
for _ in $(seq 1 100); do
  if python3 - "$PORT" "$MOCK_PORT" <<'PY' 2>/dev/null
import socket, sys
with socket.create_connection(("127.0.0.1", int(sys.argv[1])), timeout=0.2):
    pass
with socket.create_connection(("127.0.0.1", int(sys.argv[2])), timeout=0.2):
    pass
PY
  then
    ready=1
    break
  fi
  sleep 0.05
done
if [ "$ready" = 1 ]; then
  if HOME="$SRV_HOME" python3 - "$PORT" "$SRV_HOME" <<'PY'
import hashlib, json, os, sys, urllib.error, urllib.request
from pathlib import Path

port, home = int(sys.argv[1]), Path(sys.argv[2])
base = f"http://127.0.0.1:{port}"
hud_file = home / ".config/overpulse/gaming-hud.json"
lock_file = home / ".local/state/aicore/active_workload"


def call(method, path, body=None, expect=200):
    data = json.dumps(body).encode("utf-8") if body is not None else None
    req = urllib.request.Request(base + path, data=data, method=method,
                                 headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=5) as resp:
            code, raw = resp.status, resp.read()
    except urllib.error.HTTPError as error:
        code, raw = error.code, error.read()
    assert code == expect, (method, path, body, code, raw)
    return json.loads(raw.decode("utf-8"))


def set_key(key, value, expect=200):
    return call("POST", "/api/gaming-hud", {"action": "set", "key": key, "value": value}, expect)


state = call("GET", "/api/gaming-hud")
assert state["ok"] is True and state["schema"] == "overpulse-gaming-hud-v2", state
assert state["thermal_profile"] == "OverPulse Max", state
assert state["active_platform"] == "pc", state
assert state["game_mode"] == "fast", state
assert state["workload_lock"] is False, state

state = set_key("thermal_profile", "Balanced")
assert state["thermal_profile"] == "Balanced" and state["ok"] is True, state
assert state["game_mode"] == "medium", state
saved = json.loads(hud_file.read_text(encoding="utf-8"))
assert saved["thermal_profile"] == "Balanced", saved
assert saved["game_mode"] == "medium", saved
assert "ok" not in saved and "active_platform" not in saved, saved

state = set_key("game_mode", "save")
assert state["game_mode"] == "save" and state["thermal_profile"] == "Battery", state
state = set_key("game_mode", "fast")
assert state["game_mode"] == "fast" and state["thermal_profile"] == "OverPulse Max", state
state = set_key("game_mode", "medium")
assert state["game_mode"] == "medium" and state["thermal_profile"] == "Balanced", state

state = set_key("platform", "android")
assert state["active_platform"] == "android", state
state = set_key("refresh_hz", 144)
state = set_key("ai_frame_gen", "off")
state = set_key("touch_overlay", False)
state = set_key("renderer", "freedreno_vk")
state = set_key("compat_layer", "box64")
state = set_key("active_tab", "keyboard")
assert state["android"]["refresh_hz"] == 144, state
assert state["ai_frame_gen"] is False, state
assert state["android"]["touch_overlay"] is False, state
assert state["android"]["renderer"] == "freedreno_vk", state
assert state["pc"]["compat_layer"] == "box64", state
assert state["active_tab"] == "keyboard", state

state = set_key("workload_lock", True)
assert state["workload_lock"] is True, state
assert lock_file.read_text(encoding="utf-8") == "gaming-hud-android\n"
state = set_key("workload_lock", False)
assert state["workload_lock"] is False and not lock_file.exists(), state

lock_file.parent.mkdir(parents=True, exist_ok=True)
lock_file.write_text("pc-game-hub:foreign:9\n", encoding="utf-8")
state = set_key("workload_lock", False)
assert state["workload_lock"] is True, state
assert lock_file.read_text(encoding="utf-8") == "pc-game-hub:foreign:9\n"
state = set_key("workload_lock", True)
assert lock_file.read_text(encoding="utf-8") == "pc-game-hub:foreign:9\n"
lock_file.unlink()
state = call("GET", "/api/gaming-hud")
assert state["workload_lock"] is False, state

before_hash = hashlib.sha256(hud_file.read_bytes()).hexdigest()
for body, expect in (
    ({"action": "set", "key": "refresh_hz", "value": 999}, 400),
    ({"action": "set", "key": "renderer", "value": "../bad"}, 400),
    ({"action": "set", "key": "thermal_profile", "value": "Turbo"}, 400),
    ({"action": "set", "key": "game_mode", "value": "Turbo"}, 400),
    ({"action": "set", "key": "game_mode", "value": 5}, 400),
    ({"action": "set", "key": "unknown_key", "value": 1}, 400),
    ({"action": "reset", "key": "refresh_hz", "value": 120}, 400),
    ({"action": "set", "value": 120}, 400),
):
    error = call("POST", "/api/gaming-hud", body, expect)
    assert error.get("ok") is False and error.get("error"), error
assert hashlib.sha256(hud_file.read_bytes()).hexdigest() == before_hash

state = call("GET", "/api/gaming-hud")
assert state["thermal_profile"] == "Balanced", state
assert state["platform"] == "android", state
assert state["active_tab"] == "keyboard", state
assert state["android"]["refresh_hz"] == 144, state
assert state["ai_frame_gen"] is False, state

advice = call("POST", "/api/ultron/advise", {"game": "Test Game"})
assert advice["ok"] is True and advice["schema"] == "overpulse-ultron-advice-v1", advice
assert advice["game"] == "Test Game" and advice["platform"] == "android", advice
assert advice["memory"]["available_mb"] == 500 and advice["memory"]["pressure"] == "high", advice
advice_recs = {item["setting"]: item["value"] for item in advice["recommendations"]}
assert advice_recs.get("ai_frame_gen") is True, advice_recs
assert "background_apps" in advice_recs, advice_recs
assert advice["advice"] and "Test Game" in advice["advice"], advice
error = call("POST", "/api/ultron/advise", {"game": 123}, 400)
assert error.get("ok") is False, error

answer = call("POST", "/api/ultron/ask", {"question": "Which profile should I use?"})
assert answer["ok"] is True, answer
assert answer["answer"] == "mock ultron reply: Which profile should I use?", answer
for bad_body in ({"question": ""}, {"question": "   "}, {"question": 5}, {"question": "x" * 2001}):
    error = call("POST", "/api/ultron/ask", bad_body, 400)
    assert error.get("ok") is False, error
print("server API ok")
PY
  then
    if HOME="$SRV_HOME" "$CLI" status | grep -q "platform=android (mode=android) profile='Balanced'"; then
      ok "Hub API GET/POST persists HUD state, validates input, and owns the workload lock"
    else
      bad "CLI does not read state written by the Hub API"
    fi
  else
    bad "Hub API gaming HUD checks failed"
  fi
else
  bad "Hub UI server did not start: $(cat "$TMP/server.log")"
fi

# --- Ultron audit CLI -------------------------------------------------------
cat > "$TMP/audit-slots.json" <<JSON
{
  "schema": "overpulse-ai-slots-v2",
  "endpoint": "http://127.0.0.1:$MOCK_PORT/v1",
  "failover_chain": ["command", "groq_fast"],
  "slots": {
    "command": {"provider": "local", "endpoint": "http://127.0.0.1:$MOCK_PORT/v1"},
    "groq_fast": {"provider": "groq", "model": "mock", "env_key": "GROQ_API_KEY"}
  }
}
JSON
mkdir -p "$FB_HOME/.local/state/aicore"
echo "test:lock" > "$FB_HOME/.local/state/aicore/active_workload"
printf '{bad json\n' > "$TMP/corrupt-slots.json"
if HOME="$FB_HOME" OVERPULSE_SLOTS_JSON="$TMP/audit-slots.json" GROQ_API_KEY="test-key" \
  "$AUDIT" > "$TMP/audit.json" 2> "$TMP/audit.err" \
  && [ ! -s "$TMP/audit.err" ] \
  && HOME="$FB_HOME" OVERPULSE_SLOTS_JSON="$TMP/corrupt-slots.json" \
  "$AUDIT" > "$TMP/audit-bad.json" 2> "$TMP/audit-bad.err" \
  && [ ! -s "$TMP/audit-bad.err" ] \
  && python3 - "$TMP/audit.json" "$TMP/audit-bad.json" "$MOCK_PORT" <<'PY'
import json, sys
report = json.load(open(sys.argv[1], encoding="utf-8"))
bad = json.load(open(sys.argv[2], encoding="utf-8"))
port = sys.argv[3]
assert report["schema"] == "overpulse-ultron-audit-v1", report
assert report["python3_available"] is True and report["workload_lock_active"] is True, report
assert report["slots_json_present"] is True and report["slots_json_valid"] is True, report
assert report["allow_cloud"] is False, report
assert report["ultron_endpoint"]["reachable"] is True, report["ultron_endpoint"]
assert report["ultron_endpoint"]["endpoint"] == f"http://127.0.0.1:{port}/v1/models", report
assert report["ai_slots"]["command"]["kind"] == "local", report
assert report["ai_slots"]["command"]["key_present"] is True, report
assert report["ai_slots"]["groq_fast"]["kind"] == "groq", report
assert report["ai_slots"]["groq_fast"]["model"] == "mock", report
assert report["ai_slots"]["groq_fast"]["key_present"] is True, report
assert report["first_boot"]["found"] is True, report
assert report["first_boot"]["executable"] is True, report
assert report["first_boot"]["seeds_audit"] is True, report
assert report["workers"]["overpulse-ultron-audit"]["exists"] is True, report
assert report["workers"]["overpulse-ultron-audit"]["executable"] is True, report
assert report["workers"]["overpulse-gaming-hud"]["exists"] is True, report
assert report["configs_and_ui"][".config/overpulse/gaming-hud.json"] is True, report
assert report["configs_and_ui"][".config/overpulse/gaming-hud-overlay.html"] is True, report
assert bad["slots_json_present"] is True and bad["slots_json_valid"] is False, bad
assert bad["slots_json_error"], bad
PY
then
  ok "Ultron audit reports workers, configs, first-boot, slots, lock, and local Ultron health"
else
  bad "Ultron audit output is wrong: $(cat "$TMP/audit.err" "$TMP/audit-bad.err" 2>/dev/null)"
fi
cleanup_server() {
  if [ -n "${SRV_PID:-}" ]; then
    kill "$SRV_PID" 2>/dev/null || true
    wait "$SRV_PID" 2>/dev/null || true
    SRV_PID=""
  fi
  if [ -n "${MOCK_PID:-}" ]; then
    kill "$MOCK_PID" 2>/dev/null || true
    wait "$MOCK_PID" 2>/dev/null || true
    MOCK_PID=""
  fi
}
cleanup_server

# --- Master installer -------------------------------------------------------
IHELP="$TMP/installer-help"
mkdir -p "$IHELP"
if HOME="$IHELP" bash "$MASTER" --help > "$TMP/master-help.out" 2> "$TMP/master-help.err" \
  && [ ! -s "$TMP/master-help.err" ] \
  && grep -qF 'Usage: bash overpulse-gaming-hud-master.sh' "$TMP/master-help.out" \
  && [ ! -e "$IHELP/.config" ] && [ ! -e "$IHELP/bin" ] && [ ! -e "$IHELP/overpulse-os-stage" ]; then
  ok "Gaming HUD installer --help prints usage without writing files"
else
  bad "Gaming HUD installer --help wrote files or failed"
fi

IHOME="$TMP/installer-home"
mkdir -p "$IHOME/.config/overpulse" "$IHOME/bin"
printf '{"platform":"pc","thermal_profile":"Battery"}\n' > "$IHOME/.config/overpulse/gaming-hud.json"
printf '<div>old overlay</div>\n' > "$IHOME/.config/overpulse/gaming-hud-overlay.html"
printf '#!/usr/bin/env bash\necho old\n' > "$IHOME/bin/overpulse-gaming-hud"
chmod +x "$IHOME/bin/overpulse-gaming-hud"
if HOME="$IHOME" bash "$MASTER" > "$TMP/install.out" 2> "$TMP/install.err"; then
  install_ok=1
  for f in \
    "$IHOME/bin/overpulse-gaming-hud" \
    "$IHOME/bin/overpulse-ultron-advisor" \
    "$IHOME/bin/overpulse-ultron-ask" \
    "$IHOME/bin/overpulse-ultron-audit" \
    "$IHOME/bin/overpulse-optimize" \
    "$IHOME/bin/overpulse-pack-release" \
    "$IHOME/.config/overpulse/gaming-hud.json" \
    "$IHOME/.config/overpulse/gaming-hud-overlay.html" \
    "$IHOME/overpulse-os-stage/system/bin/overpulse-gaming-hud" \
    "$IHOME/overpulse-os-stage/system/bin/overpulse-ultron-advisor" \
    "$IHOME/overpulse-os-stage/system/bin/overpulse-ultron-ask" \
    "$IHOME/overpulse-os-stage/system/bin/overpulse-ultron-audit" \
    "$IHOME/overpulse-os-stage/system/bin/overpulse-optimize" \
    "$IHOME/overpulse-os-stage/system/bin/overpulse-pack-release" \
    "$IHOME/overpulse-os-stage/system/bin/overpulse-first-boot" \
    "$IHOME/overpulse-os-stage/system/etc/overpulse/gaming-hud.json" \
    "$IHOME/overpulse-os-stage/system/etc/overpulse/ui/gaming-hud-overlay.html"; do
    [ -s "$f" ] || { install_ok=0; echo "missing $f" >&2; }
  done
  [ -x "$IHOME/bin/overpulse-gaming-hud" ] || install_ok=0
  [ -x "$IHOME/bin/overpulse-ultron-advisor" ] || install_ok=0
  [ -x "$IHOME/bin/overpulse-ultron-ask" ] || install_ok=0
  [ -x "$IHOME/bin/overpulse-ultron-audit" ] || install_ok=0
  [ -x "$IHOME/bin/overpulse-optimize" ] || install_ok=0
  [ -x "$IHOME/bin/overpulse-pack-release" ] || install_ok=0
  [ -x "$IHOME/overpulse-os-stage/system/bin/overpulse-gaming-hud" ] || install_ok=0
  [ -x "$IHOME/overpulse-os-stage/system/bin/overpulse-ultron-audit" ] || install_ok=0
  [ -x "$IHOME/overpulse-os-stage/system/bin/overpulse-optimize" ] || install_ok=0
  [ -x "$IHOME/overpulse-os-stage/system/bin/overpulse-pack-release" ] || install_ok=0
  [ -x "$IHOME/overpulse-os-stage/system/bin/overpulse-first-boot" ] || install_ok=0
  cmp -s "$CLI" "$IHOME/bin/overpulse-gaming-hud" || install_ok=0
  cmp -s "$ADVISOR" "$IHOME/bin/overpulse-ultron-advisor" || install_ok=0
  cmp -s "$ASK" "$IHOME/bin/overpulse-ultron-ask" || install_ok=0
  cmp -s "$AUDIT" "$IHOME/bin/overpulse-ultron-audit" || install_ok=0
  cmp -s "$OPTIMIZE" "$IHOME/bin/overpulse-optimize" || install_ok=0
  cmp -s "$PACK" "$IHOME/bin/overpulse-pack-release" || install_ok=0
  cmp -s "$FIRST_BOOT" "$IHOME/overpulse-os-stage/system/bin/overpulse-first-boot" || install_ok=0
  cmp -s "$ADVISOR" "$IHOME/overpulse-os-stage/system/bin/overpulse-ultron-advisor" || install_ok=0
  cmp -s "$ASK" "$IHOME/overpulse-os-stage/system/bin/overpulse-ultron-ask" || install_ok=0
  cmp -s "$AUDIT" "$IHOME/overpulse-os-stage/system/bin/overpulse-ultron-audit" || install_ok=0
  cmp -s "$OPTIMIZE" "$IHOME/overpulse-os-stage/system/bin/overpulse-optimize" || install_ok=0
  cmp -s "$PACK" "$IHOME/overpulse-os-stage/system/bin/overpulse-pack-release" || install_ok=0
  cmp -s "$OVERLAY" "$IHOME/.config/overpulse/gaming-hud-overlay.html" || install_ok=0
  cmp -s "$OVERLAY" "$IHOME/overpulse-os-stage/system/etc/overpulse/ui/gaming-hud-overlay.html" || install_ok=0
  cmp -s "$IHOME/.config/overpulse/gaming-hud.json" "$IHOME/overpulse-os-stage/system/etc/overpulse/gaming-hud.json" || install_ok=0
  backup_dir="$(find "$IHOME/.local/state/overpulse/gaming-hud-backups" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
  [ -n "$backup_dir" ] && [ -f "$backup_dir/gaming-hud.json.bak" ] && [ -f "$backup_dir/gaming-hud-overlay.html.bak" ] && [ -f "$backup_dir/overpulse-gaming-hud.bak" ] || install_ok=0
  grep -q '"Battery"' "$backup_dir/gaming-hud.json.bak" || install_ok=0
  grep -q 'old overlay' "$backup_dir/gaming-hud-overlay.html.bak" || install_ok=0
  if [ "$install_ok" = 1 ]; then
    ok "Gaming HUD installer backs up old files, keeps user config, and stages the bundle"
  else
    bad "Gaming HUD installer output is wrong"
  fi
else
  bad "Gaming HUD installer failed: $(cat "$TMP/install.out" "$TMP/install.err")"
fi

HOME="$IHOME" "$IHOME/bin/overpulse-gaming-hud" set thermal_profile Battery >/dev/null
printf '{"custom":true}\n' > "$IHOME/overpulse-os-stage/system/etc/overpulse/gaming-hud.json"
printf '<div>custom staged overlay</div>\n' > "$IHOME/overpulse-os-stage/system/etc/overpulse/ui/gaming-hud-overlay.html"
backups_before="$(find "$IHOME/.local/state/overpulse/gaming-hud-backups" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')"
sleep 1
if HOME="$IHOME" bash "$MASTER" > "$TMP/install2.out" 2> "$TMP/install2.err"; then
  backups_after="$(find "$IHOME/.local/state/overpulse/gaming-hud-backups" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')"
  if grep -q '"Battery"' "$IHOME/.config/overpulse/gaming-hud.json" \
    && grep -q '"custom":true' "$IHOME/overpulse-os-stage/system/etc/overpulse/gaming-hud.json" \
    && grep -q 'custom staged overlay' "$IHOME/overpulse-os-stage/system/etc/overpulse/ui/gaming-hud-overlay.html" \
    && [ "$backups_after" -gt "$backups_before" ] \
    && cmp -s "$CLI" "$IHOME/overpulse-os-stage/system/bin/overpulse-gaming-hud" \
    && cmp -s "$ADVISOR" "$IHOME/overpulse-os-stage/system/bin/overpulse-ultron-advisor" \
    && cmp -s "$ASK" "$IHOME/overpulse-os-stage/system/bin/overpulse-ultron-ask" \
    && cmp -s "$AUDIT" "$IHOME/overpulse-os-stage/system/bin/overpulse-ultron-audit" \
    && cmp -s "$OPTIMIZE" "$IHOME/overpulse-os-stage/system/bin/overpulse-optimize" \
    && cmp -s "$PACK" "$IHOME/overpulse-os-stage/system/bin/overpulse-pack-release" \
    && cmp -s "$FIRST_BOOT" "$IHOME/overpulse-os-stage/system/bin/overpulse-first-boot"; then
    ok "Gaming HUD installer rerun keeps user and staged edits and takes new backups"
  else
    bad "Gaming HUD installer rerun overwrote edits or skipped backups"
  fi
else
  bad "Gaming HUD installer second run failed: $(cat "$TMP/install2.out" "$TMP/install2.err")"
fi

printf 'result: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
