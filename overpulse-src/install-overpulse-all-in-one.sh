#!/usr/bin/env bash
# Overpulse OS all-in-one installer: lock-screen mood drawer, Navigation Circle,
# PC compatibility audit/launcher, Ultron command center, staged defaults, and
# quickstart guide. It does not modify root or system files.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOME_DIR="${HOME:-/data/data/com.termux/files/home}"
CFG_DIR="${OVERPULSE_CFG_DIR:-$HOME_DIR/.config/overpulse}"
AICORE_DIR="${OVERPULSE_AICORE_DIR:-$HOME_DIR/.local/share/aicore}"
STATE_AICORE="${OVERPULSE_STATE_DIR:-$HOME_DIR/.local/state/aicore}"
STAGE_DIR="${OVERPULSE_STAGE_DIR:-$HOME_DIR/overpulse-os-stage}"
STAGE_ETC="${OVERPULSE_STAGE_ETC:-$STAGE_DIR/system/etc/overpulse}"
BIN_DIR="${OVERPULSE_BIN_DIR:-$HOME_DIR/bin}"
WORKER_DIR="${OVERPULSE_WORKER_DIR:-$HOME_DIR/overpulse-worker}"
HUB_DIR="$WORKER_DIR/hub-ui"
SRV="${OVERPULSE_SERVER_PY:-$HUB_DIR/server.py}"
TS="$(date +%Y%m%d_%H%M%S)"
BACKUP_DIR="${OVERPULSE_BACKUP_DIR:-$HOME_DIR/.local/state/overpulse/all-in-one-backups/$TS}"
if [ -e "$BACKUP_DIR" ]; then
  BACKUP_DIR="${BACKUP_DIR}_$$"
fi

command -v python3 >/dev/null 2>&1 || {
  echo "python3 is required. Run: pkg install python" >&2
  exit 1
}

mkdir -p "$CFG_DIR" "$AICORE_DIR/models" "$STATE_AICORE" "$STAGE_ETC" "$BIN_DIR" "$WORKER_DIR" "$HUB_DIR" "$BACKUP_DIR"

# 1. Backup existing files before touching anything.
for f in \
  "$CFG_DIR/mood-lockscreen.json" \
  "$CFG_DIR/nav-circle.json" \
  "$CFG_DIR/pc-compat.json" \
  "$CFG_DIR/command-center.json" \
  "$CFG_DIR/gaming-hud.json" \
  "$CFG_DIR/desktop.json" \
  "$CFG_DIR/gaming-hud-overlay.html" \
  "$CFG_DIR/lockscreen-mood-drawer.html" \
  "$CFG_DIR/nav-circle-overlay.html" \
  "$AICORE_DIR/slots.json" \
  "$BIN_DIR/overpulse-mood-drawer" \
  "$BIN_DIR/overpulse-nav-circle" \
  "$BIN_DIR/overpulse-pc-compat" \
  "$BIN_DIR/overpulse-ultron" \
  "$BIN_DIR/overpulse-gaming-hud" \
  "$BIN_DIR/overpulse-ultron-advisor" \
  "$BIN_DIR/overpulse-ultron-ask" \
  "$BIN_DIR/overpulse-ultron-audit" \
  "$BIN_DIR/overpulse-optimize" \
  "$BIN_DIR/overpulse-pack-release" \
  "$STAGE_DIR/system/bin/overpulse-gaming-hud" \
  "$STAGE_DIR/system/bin/overpulse-ultron-advisor" \
  "$STAGE_DIR/system/bin/overpulse-ultron-ask" \
  "$STAGE_DIR/system/bin/overpulse-ultron-audit" \
  "$STAGE_DIR/system/bin/overpulse-optimize" \
  "$STAGE_DIR/system/bin/overpulse-pack-release" \
  "$STAGE_DIR/system/bin/overpulse-first-boot" \
  "$SRV" \
  "$STAGE_DIR/README-QUICKSTART.md"
do
  if [ -f "$f" ]; then
    cp "$f" "$BACKUP_DIR/$(basename "$f").bak"
  fi
done

# 2. Lock-Screen Mood Drawer CLI. Prefer the repo copy with mood_state.py so
# extra commands (set-mood, set-wave, set-moments, set) stay available.
if [ -f "$HERE/bin/overpulse-mood-drawer" ] && [ -f "$HERE/hub-ui/mood_state.py" ]; then
  cp "$HERE/bin/overpulse-mood-drawer" "$BIN_DIR/overpulse-mood-drawer"
  cp "$HERE/hub-ui/mood_state.py" "$BIN_DIR/mood_state.py"
  cp "$HERE/hub-ui/mood_state.py" "$HUB_DIR/mood_state.py"
  chmod +x "$BIN_DIR/overpulse-mood-drawer"
elif [ ! -x "$BIN_DIR/overpulse-mood-drawer" ]; then
  cat <<'MOOD_FALLBACK_EOF' > "$BIN_DIR/overpulse-mood-drawer"
#!/usr/bin/env bash
set -euo pipefail

LOCK_JSON="${OVERPULSE_MOOD_JSON:-$HOME/.config/overpulse/mood-lockscreen.json}"
CMD="${1:-status}"
ARG="${2:-}"

python3 - "$LOCK_JSON" "$CMD" "$ARG" <<'PY'
import json, os, sys, tempfile
from pathlib import Path

path = Path(sys.argv[1])
cmd = sys.argv[2]
arg = sys.argv[3]
DEFAULT_WAVE = [44, 28, 49, 46, 16, 42, 43, 30, 39, 36, 34, 48, 46, 26, 56, 62, 41, 68, 63, 72]

def atomic_write(dest: Path, payload: dict) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=dest.parent, prefix=".tmp_", suffix=".json")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(payload, f, indent=2)
            f.write("\n")
        os.replace(tmp, dest)
    except Exception:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise

def normalize(raw: dict) -> dict:
    data = dict(raw) if isinstance(raw, dict) else {}
    data["schema"] = "overpulse-mood-lock-v1"
    data["locked"] = bool(data.get("locked", True))
    try:
        mood = int(data.get("mood", 57))
    except (TypeError, ValueError):
        mood = 57
    data["mood"] = max(10, min(99, mood))
    try:
        app_idx = int(data.get("app_index", 0))
    except (TypeError, ValueError):
        app_idx = 0
    data["app_index"] = max(0, app_idx)
    wave = data.get("wave")
    if not isinstance(wave, list) or not wave:
        wave = list(DEFAULT_WAVE)
    else:
        cleaned = []
        for v in wave[-20:]:
            try:
                cleaned.append(max(0, min(100, int(v))))
            except (TypeError, ValueError):
                cleaned.append(50)
        while len(cleaned) < 20:
            cleaned.insert(0, cleaned[0])
        wave = cleaned
    data["wave"] = wave
    moments = data.get("moments")
    data["moments"] = moments[:3] if isinstance(moments, list) else []
    drawer = data.get("drawer") if isinstance(data.get("drawer"), dict) else {}
    state = drawer.get("state", "docked")
    drawer["state"] = state if state in ("docked", "open") else "docked"
    side = drawer.get("side", "right")
    drawer["side"] = side if side in ("left", "right") else "right"
    drawer["swipe_to_dismiss"] = bool(drawer.get("swipe_to_dismiss", True))
    data["drawer"] = drawer
    return data

existing = {}
if path.exists():
    try:
        existing = json.loads(path.read_text(encoding="utf-8"))
    except Exception:
        existing = {}
data = normalize(existing)
if not path.exists() or existing != data:
    atomic_write(path, data)

if cmd == "status":
    print(data["drawer"]["state"])
elif cmd == "json":
    print(json.dumps(data))
elif cmd == "open":
    data["drawer"]["state"] = "open"
    atomic_write(path, data)
    print("open")
elif cmd in ("dock", "dismiss", "close"):
    data["drawer"]["state"] = "docked"
    atomic_write(path, data)
    print("docked")
elif cmd == "toggle":
    data["drawer"]["state"] = "docked" if data["drawer"]["state"] == "open" else "open"
    atomic_write(path, data)
    print(data["drawer"]["state"])
elif cmd == "set-state":
    if arg not in ("docked", "open"):
        raise SystemExit("set-state requires 'docked' or 'open'")
    data["drawer"]["state"] = arg
    atomic_write(path, data)
    print(arg)
else:
    raise SystemExit("Usage: overpulse-mood-drawer status|json|open|dock|toggle|set-state <docked|open>")
PY
MOOD_FALLBACK_EOF
  chmod +x "$BIN_DIR/overpulse-mood-drawer"
fi
bash -n "$BIN_DIR/overpulse-mood-drawer"

# 3. Navigation Circle CLI. Prefer the repo copy.
if [ -f "$HERE/bin/overpulse-nav-circle" ]; then
  cp "$HERE/bin/overpulse-nav-circle" "$BIN_DIR/overpulse-nav-circle"
  chmod +x "$BIN_DIR/overpulse-nav-circle"
elif [ ! -x "$BIN_DIR/overpulse-nav-circle" ]; then
  cat <<'NAV_FALLBACK_EOF' > "$BIN_DIR/overpulse-nav-circle"
#!/usr/bin/env bash
set -euo pipefail

NAV_JSON="${OVERPULSE_NAV_JSON:-$HOME/.config/overpulse/nav-circle.json}"
LOCK_FILE="${OVERPULSE_WORKLOAD_LOCK:-$HOME/.local/state/aicore/active_workload}"
CMD="${1:-status}"
ARG="${2:-}"

python3 - "$NAV_JSON" "$LOCK_FILE" "$CMD" "$ARG" <<'PY'
import json, os, sys, tempfile
from pathlib import Path

path = Path(sys.argv[1])
lock_path = Path(sys.argv[2])
cmd = sys.argv[3]
arg = sys.argv[4]
VALID_MODES = ("auto", "gaming", "relax", "entertainment")

def atomic_write(dest: Path, payload: dict) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=dest.parent, prefix=".tmp_", suffix=".json")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(payload, f, indent=2)
            f.write("\n")
        os.replace(tmp, dest)
    except Exception:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise

existing = {}
if path.exists():
    try:
        existing = json.loads(path.read_text(encoding="utf-8"))
    except Exception:
        existing = {}
data = dict(existing) if isinstance(existing, dict) else {}
data["schema"] = "overpulse-nav-circle-v1"
data.setdefault("enabled", True)
mode = data.get("mode", "auto")
data["mode"] = mode if mode in VALID_MODES else "auto"
data.setdefault("bottom_scrim", True)
data.setdefault("blur_when_idle", True)
data["ai_endpoint"] = "http://127.0.0.1:8081/v1"
gestures = data.get("gestures") if isinstance(data.get("gestures"), dict) else {}
gestures.setdefault("tap", "home_or_hub")
gestures.setdefault("swipe_left", "back")
gestures.setdefault("swipe_right", "drawer_toggle")
gestures.setdefault("long_press", "ai_assist_local")
data["gestures"] = gestures
rows = data.get("rows")
if not isinstance(rows, list) or not rows:
    data["rows"] = [
        {"id": "display", "label": "Display", "sub": "Brightness, eye comfort, colour, font size"},
        {"id": "sound", "label": "Sound", "sub": "Volume, vibration, Do Not Disturb"},
        {"id": "gestures", "label": "Gestures", "sub": "Navigation, quick actions, motion"},
        {"id": "privacy", "label": "Privacy", "sub": "Permissions, account activity, data & privacy"},
        {"id": "system", "label": "System", "sub": "Languages, time, backup, updates"},
    ]
if not path.exists() or existing != data:
    atomic_write(path, data)

if cmd == "status":
    print("enabled" if data["enabled"] else "disabled")
elif cmd == "json":
    busy = lock_path.exists()
    out = dict(data)
    out["workload_busy"] = busy
    out["effective_blur"] = bool(data["blur_when_idle"] and not busy and data["mode"] == "auto")
    print(json.dumps(out))
elif cmd == "enable":
    data["enabled"] = True
    atomic_write(path, data)
    print("enabled")
elif cmd == "disable":
    data["enabled"] = False
    atomic_write(path, data)
    print("disabled")
elif cmd == "toggle":
    data["enabled"] = not data["enabled"]
    atomic_write(path, data)
    print("enabled" if data["enabled"] else "disabled")
elif cmd == "mode":
    if arg not in VALID_MODES:
        raise SystemExit("mode must be one of: auto, gaming, relax, entertainment")
    data["mode"] = arg
    atomic_write(path, data)
    print(arg)
else:
    raise SystemExit("Usage: overpulse-nav-circle status|json|enable|disable|toggle|mode <auto|gaming|relax|entertainment>")
PY
NAV_FALLBACK_EOF
  chmod +x "$BIN_DIR/overpulse-nav-circle"
fi
bash -n "$BIN_DIR/overpulse-nav-circle"

# 4. PC Compatibility Layer Audit + Safe Workload-Guarded Launcher CLI.
# This is the fixed version: launch waits for the child, returns its exit code,
# and clears only its own workload lock.
cat <<'PCCOMPAT_FALLBACK_EOF' > "$BIN_DIR/overpulse-pc-compat"
#!/usr/bin/env bash
set -euo pipefail

CFG_DIR="${OVERPULSE_CFG_DIR:-$HOME/.config/overpulse}"
BIN_DIR="${OVERPULSE_BIN_DIR:-$HOME/bin}"
LOCK_FILE="${OVERPULSE_WORKLOAD_LOCK:-${OVERPULSE_STATE_DIR:-$HOME/.local/state/aicore}/active_workload}"
COMPAT_JSON="${OVERPULSE_PC_COMPAT_JSON:-$CFG_DIR/pc-compat.json}"

CMD="${1:-audit}"
ARG1="${2:-}"
ARG2="${3:-}"
shift $(( $# > 3 ? 3 : $# )) || true

python3 - "$CFG_DIR" "$BIN_DIR" "$LOCK_FILE" "$COMPAT_JSON" "$CMD" "$ARG1" "$ARG2" "$@" <<'PY'
import json, os, re, shutil, subprocess, sys, tempfile
from pathlib import Path

cfg_dir = Path(sys.argv[1])
bin_dir = Path(sys.argv[2])
lock_path = Path(sys.argv[3])
compat_path = Path(sys.argv[4])
cmd = sys.argv[5]
arg1 = sys.argv[6]
arg2 = sys.argv[7]
extra_args = sys.argv[8:]

def atomic_write(dest: Path, payload: dict) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=dest.parent, prefix=".tmp_", suffix=".json")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(payload, f, indent=2)
            f.write("\n")
        os.replace(tmp, dest)
    except Exception:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise

def scan_existing() -> dict:
    found = {"fex": [], "box64": [], "proton": [], "wine": [], "dinput": [], "files": []}
    pattern = re.compile(r"(fex|box64|proton|wine|dinput|game-handoff)", re.IGNORECASE)
    self_paths = {(bin_dir / "overpulse-pc-compat").resolve(), compat_path.resolve()}
    for root in (cfg_dir, bin_dir):
        if not root.exists():
            continue
        for p in sorted(root.rglob("*")):
            if not p.is_file() or p.name.endswith(".bak"):
                continue
            try:
                if p.resolve() in self_paths:
                    continue
                if p.stat().st_size > 512_000:
                    continue
                text = p.read_text(encoding="utf-8", errors="ignore")
            except OSError:
                continue
            hits = sorted({m.group(1).lower() for m in pattern.finditer(text)})
            if hits:
                found["files"].append({"path": str(p), "tags": hits})
                for h in hits:
                    key = "wine" if h == "game-handoff" else h
                    if key in found and str(p) not in found[key]:
                        found[key].append(str(p))
    return found

def detect_binaries() -> dict:
    names = ["FEXLoader", "fexbox64", "box64", "wine", "wine64", "proton"]
    return {name: shutil.which(name) for name in names}

def load_existing_compat() -> dict:
    if compat_path.exists():
        try:
            data = json.loads(compat_path.read_text(encoding="utf-8"))
            if isinstance(data, dict):
                return data
        except Exception:
            pass
    return {}

def normalize(existing: dict, scan: dict, bins: dict) -> dict:
    out = dict(existing)
    out["schema"] = "overpulse-pc-compat-v1"
    out.setdefault("hub_integration", "pc-game-hub")
    out.setdefault("workload_lock_file", str(lock_path))
    out.setdefault("pause_background_ai_on_launch", True)
    defaults = {
        "fex": {"enabled": True, "profile": "FEX-2612.1", "arm64ec_avx": True, "binary": bins.get("FEXLoader") or bins.get("fexbox64")},
        "box64": {"enabled": True, "profile": "v0.4.4-dynacache", "binary": bins.get("box64")},
        "proton": {"enabled": True, "preferred": ["proton10.0-x64-1", "proton9.0-x64-3"], "binary": bins.get("proton") or bins.get("wine64") or bins.get("wine")},
        "dinput": {"enabled": True, "mode": "auto", "override_dll": "dinput8"},
    }
    raw_layers = out.get("layers") if isinstance(out.get("layers"), dict) else {}
    layers = {}
    for name, default_layer in defaults.items():
        current = raw_layers.get(name)
        merged = dict(default_layer)
        if isinstance(current, dict):
            merged.update(current)
        layers[name] = merged
    for name, current in raw_layers.items():
        if name not in layers and isinstance(current, dict):
            layers[name] = current
    out["layers"] = layers
    detected = out.get("detected_existing") if isinstance(out.get("detected_existing"), dict) else {}
    normalized_detected = {}
    for k in ("fex", "box64", "proton", "wine", "dinput"):
        prev = detected.get(k, [])
        if not isinstance(prev, list):
            prev = []
        refs = {str(item) for item in prev if isinstance(item, (str, int, float))}
        refs.update(scan.get(k, []))
        normalized_detected[k] = sorted(refs)
    out["detected_existing"] = normalized_detected
    out["detected_binaries"] = bins
    out["scanned_files"] = scan["files"]
    return out

scan = scan_existing()
bins = detect_binaries()
data = normalize(load_existing_compat(), scan, bins)
if not compat_path.exists():
    atomic_write(compat_path, data)

if cmd == "audit":
    atomic_write(compat_path, data)
    print(f"Manifest: {compat_path}")
    print(f"Workload lock: {lock_path} ({'BUSY' if lock_path.exists() else 'CLEAR'})")
    for k in ("fex", "box64", "proton", "dinput"):
        layer = data["layers"][k]
        refs = len(data["detected_existing"].get(k, []))
        print(f"  {k}: enabled={layer.get('enabled')} refs={refs} bin={layer.get('binary') or 'not-in-PATH'}")
    missing = [k for k, v in bins.items() if not v]
    if missing:
        print("  missing_in_PATH:", ", ".join(missing))
elif cmd == "json":
    data["workload_busy"] = lock_path.exists()
    print(json.dumps(data, indent=2))
elif cmd == "status":
    busy = "BUSY" if lock_path.exists() else "CLEAR"
    print(f"lock={busy} fex={data['layers']['fex']['enabled']} box64={data['layers']['box64']['enabled']} proton={data['layers']['proton']['enabled']}")
elif cmd == "set-runtime":
    if arg1 not in ("fex", "box64", "proton", "dinput") or not arg2:
        raise SystemExit("Usage: overpulse-pc-compat set-runtime <fex|box64|proton|dinput> <path-or-profile>")
    data["layers"][arg1]["binary"] = arg2
    atomic_write(compat_path, data)
    print(f"Updated {arg1}.binary -> {arg2}")
elif cmd == "launch":
    launch_cmd = [a for a in ([arg1, arg2] + extra_args) if a]
    if not launch_cmd:
        raise SystemExit("Usage: overpulse-pc-compat launch <command> [args...]")
    lock_path.parent.mkdir(parents=True, exist_ok=True)
    lock_token = f"pc-game-hub:{Path(launch_cmd[0]).name}:{os.getpid()}"
    wrote_lock = False
    if not lock_path.exists():
        lock_path.write_text(lock_token + "\n", encoding="utf-8")
        wrote_lock = True
    try:
        try:
            result = subprocess.run(launch_cmd)
        except FileNotFoundError:
            raise SystemExit(f"Command not found: {launch_cmd[0]}")
        except OSError as exc:
            raise SystemExit(f"Cannot launch {launch_cmd[0]}: {exc}")
        raise SystemExit(result.returncode)
    finally:
        if wrote_lock and lock_path.exists():
            try:
                if lock_path.read_text(encoding="utf-8", errors="replace").strip() == lock_token:
                    lock_path.unlink()
            except OSError:
                pass
else:
    raise SystemExit("Usage: overpulse-pc-compat audit|status|json|set-runtime <layer> <val>|launch <cmd...>")
PY
PCCOMPAT_FALLBACK_EOF
chmod +x "$BIN_DIR/overpulse-pc-compat"
bash -n "$BIN_DIR/overpulse-pc-compat"

# 5. Ultron Command-Center CLI.
cat <<'ULTRON_FALLBACK_EOF' > "$BIN_DIR/overpulse-ultron"
#!/usr/bin/env bash
set -euo pipefail

CMD_JSON="${OVERPULSE_CMD_JSON:-${OVERPULSE_CFG_DIR:-$HOME/.config/overpulse}/command-center.json}"
LOCK_FILE="${OVERPULSE_WORKLOAD_LOCK:-${OVERPULSE_STATE_DIR:-$HOME/.local/state/aicore}/active_workload}"
OP="${1:-status}"

python3 - "$CMD_JSON" "$LOCK_FILE" "$OP" <<'PY'
import copy, json, os, sys, tempfile
from pathlib import Path

path, lock_path, op = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3].strip().lower()

def atomic_write(dest: Path, payload: dict) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=dest.parent, prefix=".tmp_", suffix=".json")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(payload, f, indent=2)
            f.write("\n")
        os.replace(tmp, dest)
    except Exception:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise

def normalize(raw) -> dict:
    data = copy.deepcopy(raw) if isinstance(raw, dict) else {}
    data["schema"] = "overpulse-command-center-v1"
    data["slot"] = str(data.get("slot", "command"))[:80] or "command"
    data["endpoint"] = str(data.get("endpoint", "http://127.0.0.1:8081/v1"))[:240] or "http://127.0.0.1:8081/v1"
    data["hud_theme"] = str(data.get("hud_theme", "scifi-glass"))[:80] or "scifi-glass"
    data["require_confirm_for_actions"] = bool(data.get("require_confirm_for_actions", True))
    data["armed"] = bool(data.get("armed", False))
    ultron = data.get("ultron") if isinstance(data.get("ultron"), dict) else {}
    ultron["profile"] = "ultron-local-v1"
    ultron["mode"] = str(ultron.get("mode", "command-center"))[:80] or "command-center"
    ultron["allow_shell_execution"] = False
    ultron["allow_adb_remote"] = False
    ultron["voice_pipeline"] = str(ultron.get("voice_pipeline", "local-first"))[:80] or "local-first"
    data["ultron"] = ultron
    return data

existing = {}
if path.exists():
    try:
        existing = json.loads(path.read_text(encoding="utf-8"))
    except Exception:
        existing = {}
data = normalize(existing)
mutated = (not path.exists()) or (existing != data)
busy = lock_path.exists()

if op in ("-h", "--help", "help"):
    print("Usage: overpulse-ultron status|json|endpoint|arm|standby")
    raise SystemExit(0)
if op == "endpoint":
    if mutated:
        atomic_write(path, data)
    print(data["endpoint"])
elif op == "json":
    if mutated:
        atomic_write(path, data)
    out = dict(data)
    out["workload_busy"] = busy
    print(json.dumps(out, indent=2))
elif op == "arm":
    data["armed"] = not busy
    atomic_write(path, data)
    print("paused-workload" if busy else ("armed" if data["armed"] else "standby"))
elif op == "standby":
    data["armed"] = False
    atomic_write(path, data)
    print("standby")
elif op == "status":
    if mutated:
        atomic_write(path, data)
    print("paused-workload" if busy else ("armed" if data["armed"] else "standby"))
else:
    raise SystemExit("Usage: overpulse-ultron status|json|endpoint|arm|standby")
PY
ULTRON_FALLBACK_EOF
chmod +x "$BIN_DIR/overpulse-ultron"
bash -n "$BIN_DIR/overpulse-ultron"

# 6. Merge the 'command' (Ultron) slot into slots.json without clobbering
# existing slots.
python3 - "$AICORE_DIR/slots.json" <<'PY'
import json, os, sys, tempfile
from pathlib import Path

p = Path(sys.argv[1])
data = {}
if p.exists():
    try:
        data = json.loads(p.read_text(encoding="utf-8"))
    except Exception:
        data = {}
if not isinstance(data, dict):
    data = {}
data.setdefault("schema", "overpulse-ai-slots-v1")
data.setdefault("endpoint", "http://127.0.0.1:8081/v1")
data.setdefault("active_slot", "fast")
slots = data.get("slots")
if not isinstance(slots, dict):
    slots = {}
    data["slots"] = slots
slots.setdefault("command", {
    "label": "Ultron Command Center (Agentic Routing)",
    "model_file": "qwen3.5-4b-q4_k_m.gguf",
    "ctx_size": 8192,
    "threads": 4,
})
p.parent.mkdir(parents=True, exist_ok=True)
fd, tmp = tempfile.mkstemp(dir=p.parent, prefix=".tmp_", suffix=".json")
try:
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2)
        f.write("\n")
    os.replace(tmp, p)
except Exception:
    if os.path.exists(tmp):
        os.unlink(tmp)
    raise
PY

# 7. Seed and stage defaults. Never overwrite existing stage edits.
"$BIN_DIR/overpulse-mood-drawer" status >/dev/null
"$BIN_DIR/overpulse-nav-circle" status >/dev/null
"$BIN_DIR/overpulse-pc-compat" audit >/dev/null
"$BIN_DIR/overpulse-ultron" status >/dev/null

if [ -f "$HERE/config/overpulse/desktop.json" ]; then
  if [ ! -f "$CFG_DIR/desktop.json" ]; then
    cp "$HERE/config/overpulse/desktop.json" "$CFG_DIR/desktop.json"
  fi
  if [ ! -f "$STAGE_ETC/desktop.json" ]; then
    cp "$HERE/config/overpulse/desktop.json" "$STAGE_ETC/desktop.json"
  fi
fi
for name in mood-lockscreen.json nav-circle.json pc-compat.json command-center.json; do
  if [ -f "$CFG_DIR/$name" ] && [ ! -f "$STAGE_ETC/$name" ]; then
    cp "$CFG_DIR/$name" "$STAGE_ETC/$name"
  fi
done

# 8. Lock-screen mood drawer UI fragment. Prefer the repo copy; keep an
# existing fragment; otherwise write a small XSS-safe fallback.
if [ -f "$HERE/hub-ui/lockscreen-mood-drawer.html" ]; then
  cp "$HERE/hub-ui/lockscreen-mood-drawer.html" "$CFG_DIR/lockscreen-mood-drawer.html"
elif [ ! -f "$CFG_DIR/lockscreen-mood-drawer.html" ]; then
  cat <<'MOODHTML_FALLBACK_EOF' > "$CFG_DIR/lockscreen-mood-drawer.html"
<div class="lock-shell" data-drawer-state="docked">
  <form class="lock-auth" onsubmit="return false;">
    <h2>Overpulse Lock</h2>
    <input type="password" placeholder="PIN or Password" autocomplete="current-password" />
    <button type="submit">Unlock</button>
  </form>
  <button id="mood-tab" class="mood-tab" type="button" aria-label="Open mood widget">Mood</button>
  <aside id="mood-drawer" class="mood-drawer is-docked" aria-label="Mood telemetry">
    <div class="mood-head">
      <strong id="mood-score">57</strong>
      <button id="mood-dismiss" type="button">Hide</button>
    </div>
    <svg id="mood-spark" viewBox="0 0 200 44" width="100%" height="44" aria-hidden="true"></svg>
    <div id="mood-moments"></div>
  </aside>
</div>
<style>
  .lock-shell { position: relative; min-height: 100vh; overflow: hidden; }
  .mood-tab { position: fixed; right: 0; top: 38%; z-index: 20; padding: 12px 8px; border-radius: 14px 0 0 14px; border: 0; }
  .lock-shell[data-drawer-state="open"] .mood-tab { display: none; }
  .mood-drawer { position: fixed; top: 10%; right: 12px; width: min(340px, 88vw); z-index: 30; border-radius: 24px; padding: 16px; touch-action: pan-y; transition: transform 220ms cubic-bezier(0.22, 1, 0.36, 1); }
  .mood-drawer.is-docked { transform: translateX(calc(100% + 28px)); }
  .mood-drawer.is-dragging { transition: none; }
  .moment-row { display: flex; justify-content: space-between; gap: 8px; margin-top: 8px; }
</style>
<script>
  (() => {
    const shell = document.querySelector(".lock-shell");
    const drawer = document.getElementById("mood-drawer");
    const tab = document.getElementById("mood-tab");
    const dismissBtn = document.getElementById("mood-dismiss");
    const scoreEl = document.getElementById("mood-score");
    const sparkEl = document.getElementById("mood-spark");
    const momentsEl = document.getElementById("mood-moments");
    let startX = null, dragDelta = 0;
    function renderSpark(wave) {
      sparkEl.replaceChildren();
      if (!Array.isArray(wave) || wave.length < 2) return;
      const pts = wave.map((v, i) => {
        const x = (i / (wave.length - 1)) * 196 + 2;
        const y = 40 - (Math.max(0, Math.min(100, Number(v) || 0)) / 100) * 36;
        return `${x.toFixed(1)},${y.toFixed(1)}`;
      }).join(" ");
      const poly = document.createElementNS("http://www.w3.org/2000/svg", "polyline");
      poly.setAttribute("fill", "none");
      poly.setAttribute("stroke", "#56d6e8");
      poly.setAttribute("stroke-width", "2.5");
      poly.setAttribute("points", pts);
      sparkEl.appendChild(poly);
    }
    function renderMoments(moments) {
      momentsEl.replaceChildren();
      if (!Array.isArray(moments)) return;
      for (const m of moments.slice(0, 2)) {
        const row = document.createElement("div");
        row.className = "moment-row";
        const label = document.createElement("strong");
        label.textContent = String(m.label || "");
        const app = document.createElement("span");
        app.textContent = String(m.app || "");
        const score = document.createElement("span");
        score.textContent = m.score == null ? "" : String(m.score);
        row.append(label, app, score);
        momentsEl.appendChild(row);
      }
    }
    function applyState(data) {
      if (!data || typeof data !== "object") return;
      if (typeof data.mood === "number") scoreEl.textContent = String(data.mood);
      const state = data.drawer && data.drawer.state === "open" ? "open" : "docked";
      shell.dataset.drawerState = state;
      drawer.classList.toggle("is-docked", state !== "open");
      drawer.style.transform = "";
      if (Array.isArray(data.wave)) renderSpark(data.wave);
      if (Array.isArray(data.moments)) renderMoments(data.moments);
    }
    async function hydrate() {
      try {
        const r = await fetch("/api/mood-lock");
        if (r.ok) applyState(await r.json());
      } catch (_) {}
    }
    async function setDrawer(state) {
      applyState({ drawer: { state } });
      try {
        await fetch("/api/mood-lock/drawer", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ state })
        });
      } catch (_) {}
    }
    tab.addEventListener("click", () => setDrawer("open"));
    dismissBtn.addEventListener("click", () => setDrawer("docked"));
    drawer.addEventListener("pointerdown", (e) => {
      if (e.target === dismissBtn) return;
      startX = e.clientX; dragDelta = 0;
      drawer.setPointerCapture(e.pointerId);
      drawer.classList.add("is-dragging");
    });
    drawer.addEventListener("pointermove", (e) => {
      if (startX === null) return;
      dragDelta = Math.max(0, e.clientX - startX);
      drawer.style.transform = `translateX(${dragDelta}px)`;
    });
    function finishDrag(e) {
      if (startX === null) return;
      drawer.classList.remove("is-dragging");
      if (drawer.hasPointerCapture(e.pointerId)) drawer.releasePointerCapture(e.pointerId);
      const shouldDock = dragDelta > 64;
      startX = null; dragDelta = 0; drawer.style.transform = "";
      if (shouldDock) setDrawer("docked");
    }
    drawer.addEventListener("pointerup", finishDrag);
    drawer.addEventListener("pointercancel", finishDrag);
    hydrate();
  })();
</script>
MOODHTML_FALLBACK_EOF
fi

# 9. Navigation Circle UI overlay. Prefer the repo copy; keep an existing
# fragment; otherwise write a small XSS-safe fallback.
if [ -f "$HERE/hub-ui/nav-circle-overlay.html" ]; then
  cp "$HERE/hub-ui/nav-circle-overlay.html" "$CFG_DIR/nav-circle-overlay.html"
elif [ ! -f "$CFG_DIR/nav-circle-overlay.html" ]; then
  cat <<'NAVHTML_FALLBACK_EOF' > "$CFG_DIR/nav-circle-overlay.html"
<section class="nav-circle-shell" data-mode="auto" data-blur="on">
  <div id="nav-rows" class="nav-rows" aria-label="Quick settings"></div>
  <div class="nav-scrim" aria-hidden="true"></div>
  <div class="nav-dock">
    <button id="nav-circle-btn" class="nav-circle" type="button" aria-label="Navigation Circle"></button>
    <span class="nav-label">Navigation Circle</span>
  </div>
</section>
<style>
  .nav-circle-shell { position: relative; min-height: 100%; background: #eef1f5; color: #161b22; overflow: hidden; }
  .nav-rows { display: grid; gap: 10px; padding: 16px 16px 140px; }
  .nav-row { display: flex; align-items: center; justify-content: space-between; padding: 14px 16px; border-radius: 18px; background: rgba(255, 255, 255, 0.78); backdrop-filter: blur(16px); }
  .nav-circle-shell[data-blur="off"] .nav-row { backdrop-filter: none; background: #f6f8fb; }
  .nav-scrim { position: fixed; inset: auto 0 0 0; height: 220px; pointer-events: none; background: linear-gradient(to bottom, rgba(10, 15, 24, 0), rgba(8, 12, 20, 0.92)); }
  .nav-dock { position: fixed; left: 0; right: 0; bottom: 24px; display: flex; flex-direction: column; align-items: center; gap: 8px; z-index: 25; }
  .nav-circle { width: 68px; height: 68px; border-radius: 999px; border: 2px solid rgba(173, 232, 255, 0.9); background: radial-gradient(circle at 50% 50%, rgba(12, 20, 34, 0.25), rgba(125, 211, 252, 0.28)); box-shadow: 0 0 24px rgba(125, 211, 252, 0.65); touch-action: none; }
  .nav-label { color: #d6dde6; font-size: 12px; letter-spacing: 0.02em; }
</style>
<script>
  (() => {
    const shell = document.querySelector(".nav-circle-shell");
    const rowsEl = document.getElementById("nav-rows");
    const circle = document.getElementById("nav-circle-btn");
    let startX = null, holdTimer = null, longPressed = false;
    function renderRows(rows) {
      rowsEl.replaceChildren();
      for (const r of (rows || [])) {
        const card = document.createElement("div");
        card.className = "nav-row";
        const left = document.createElement("div");
        const title = document.createElement("strong");
        title.textContent = String(r.label || "");
        const sub = document.createElement("div");
        sub.textContent = String(r.sub || "");
        left.append(title, sub);
        const chev = document.createElement("span");
        chev.textContent = ">";
        card.append(left, chev);
        rowsEl.appendChild(card);
      }
    }
    async function hydrate() {
      try {
        const r = await fetch("/api/nav-circle");
        if (!r.ok) return;
        const data = await r.json();
        shell.dataset.mode = data.mode || "auto";
        shell.dataset.blur = data.effective_blur ? "on" : "off";
        renderRows(data.rows);
      } catch (_) {}
    }
    circle.addEventListener("pointerdown", (e) => {
      startX = e.clientX; longPressed = false;
      circle.setPointerCapture(e.pointerId);
      holdTimer = setTimeout(() => {
        longPressed = true;
        window.dispatchEvent(new CustomEvent("overpulse:ai-assist", { detail: { source: "nav-circle" } }));
      }, 420);
    });
    circle.addEventListener("pointerup", (e) => {
      clearTimeout(holdTimer);
      if (circle.hasPointerCapture(e.pointerId)) circle.releasePointerCapture(e.pointerId);
      if (longPressed || startX === null) return;
      const dx = e.clientX - startX; startX = null;
      if (dx < -48) window.dispatchEvent(new CustomEvent("overpulse:nav-back"));
      else if (dx > 48) window.dispatchEvent(new CustomEvent("overpulse:nav-drawer"));
      else window.dispatchEvent(new CustomEvent("overpulse:nav-home"));
    });
    hydrate();
  })();
</script>
NAVHTML_FALLBACK_EOF
fi

# 10. Dual Android + PC Gaming AI HUD CLI, config, and overlay fragment.
if [ -f "$HERE/bin/overpulse-gaming-hud" ]; then
  cp "$HERE/bin/overpulse-gaming-hud" "$BIN_DIR/overpulse-gaming-hud"
  chmod 755 "$BIN_DIR/overpulse-gaming-hud"
elif [ ! -x "$BIN_DIR/overpulse-gaming-hud" ]; then
  echo "Gaming HUD CLI missing. Run from the overpulse-src folder: $HERE/bin/overpulse-gaming-hud" >&2
  exit 1
fi
bash -n "$BIN_DIR/overpulse-gaming-hud"
if [ ! -f "$CFG_DIR/gaming-hud.json" ] && [ -f "$HERE/config/overpulse/gaming-hud.json" ]; then
  cp "$HERE/config/overpulse/gaming-hud.json" "$CFG_DIR/gaming-hud.json"
fi
if [ -f "$HERE/hub-ui/gaming-hud-overlay.html" ]; then
  cp "$HERE/hub-ui/gaming-hud-overlay.html" "$CFG_DIR/gaming-hud-overlay.html"
fi
"$BIN_DIR/overpulse-gaming-hud" json >/dev/null
for name in overpulse-ultron-advisor overpulse-ultron-ask overpulse-ultron-audit overpulse-optimize overpulse-pack-release; do
  if [ -f "$HERE/bin/$name" ]; then
    cp "$HERE/bin/$name" "$BIN_DIR/$name"
    chmod 755 "$BIN_DIR/$name"
    bash -n "$BIN_DIR/$name"
  fi
done

STAGE_UI="$STAGE_ETC/ui"
STAGE_BIN="$STAGE_DIR/system/bin"
mkdir -p "$STAGE_UI" "$STAGE_BIN"
cp "$BIN_DIR/overpulse-gaming-hud" "$STAGE_BIN/overpulse-gaming-hud"
chmod 755 "$STAGE_BIN/overpulse-gaming-hud"
for name in overpulse-ultron-advisor overpulse-ultron-ask overpulse-ultron-audit overpulse-optimize overpulse-pack-release; do
  if [ -f "$BIN_DIR/$name" ]; then
    cp "$BIN_DIR/$name" "$STAGE_BIN/$name"
    chmod 755 "$STAGE_BIN/$name"
  fi
done
if [ -f "$HERE/bin/overpulse-first-boot" ]; then
  cp "$HERE/bin/overpulse-first-boot" "$STAGE_BIN/overpulse-first-boot"
  chmod 755 "$STAGE_BIN/overpulse-first-boot"
fi
if [ -f "$CFG_DIR/gaming-hud.json" ] && [ ! -f "$STAGE_ETC/gaming-hud.json" ]; then
  cp "$CFG_DIR/gaming-hud.json" "$STAGE_ETC/gaming-hud.json"
fi
if [ -f "$CFG_DIR/gaming-hud-overlay.html" ] && [ ! -f "$STAGE_UI/gaming-hud-overlay.html" ]; then
  cp "$CFG_DIR/gaming-hud-overlay.html" "$STAGE_UI/gaming-hud-overlay.html"
fi

# 11. Optional AST-checked server.py route patch. Adds only missing routes and
# supports both self.path and parsed.path route styles.
if [ -f "$SRV" ]; then
  python3 - "$SRV" <<'PY'
import ast
import sys
from pathlib import Path

p = Path(sys.argv[1])
src = p.read_text(encoding="utf-8")
if '"/api/ultron"' in src and '"/api/mood-lock"' in src and '"/api/mood-lock/drawer"' in src:
    print("server.py already has the Ultron and mood-lock routes")
    raise SystemExit(0)

if 'if parsed.path == "/api/bg-ai":' in src:
    path_expr = "parsed.path"
elif 'if self.path == "/api/bg-ai":' in src:
    path_expr = "self.path"
else:
    print("Skipped server.py route patch (GET anchor not matched)")
    raise SystemExit(0)

if 'if parsed.path == "/api/mode":' in src:
    post_expr = "parsed.path"
elif 'if self.path == "/api/mode":' in src:
    post_expr = "self.path"
else:
    print("Skipped server.py route patch (POST anchor not matched)")
    raise SystemExit(0)

get_routes = ""
if '"/api/mood-lock"' not in src:
    get_routes += f'''
        if {path_expr} == "/api/mood-lock":
            import subprocess
            out = subprocess.check_output([os.path.expanduser("~/bin/overpulse-mood-drawer"), "json"], text=True)
            body = out.encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
'''
if '"/api/nav-circle"' not in src:
    get_routes += f'''
        if {path_expr} == "/api/nav-circle":
            import subprocess
            out = subprocess.check_output([os.path.expanduser("~/bin/overpulse-nav-circle"), "json"], text=True)
            body = out.encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
'''
if '"/api/ultron"' not in src:
    get_routes += f'''
        if {path_expr} == "/api/ultron":
            import subprocess
            out = subprocess.check_output([os.path.expanduser("~/bin/overpulse-ultron"), "json"], text=True)
            body = out.encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
'''

post_routes = ""
if '"/api/mood-lock/drawer"' not in src:
    post_routes = f'''
        if {post_expr} == "/api/mood-lock/drawer":
            import json, subprocess
            length = int(self.headers.get("Content-Length", "0") or "0")
            raw = self.rfile.read(length).decode("utf-8") if length > 0 else "{{}}"
            payload = json.loads(raw or "{{}}")
            state = payload.get("state")
            if state not in ("open", "docked"):
                self.send_response(400)
                self.end_headers()
                return
            subprocess.check_call([os.path.expanduser("~/bin/overpulse-mood-drawer"), "set-state", state])
            body = json.dumps({{"ok": True, "state": state}}).encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
'''

patched = src
if get_routes:
    patched = patched.replace(f'        if {path_expr} == "/api/bg-ai":', get_routes + f'        if {path_expr} == "/api/bg-ai":', 1)
if post_routes:
    patched = patched.replace(f'        if {post_expr} == "/api/mode":', post_routes + f'        if {post_expr} == "/api/mode":', 1)
ast.parse(patched)
p.write_text(patched, encoding="utf-8")
print("Patched missing server.py routes")
PY
fi

# 12. User-friendly Quickstart Guide.
cat <<'EOF' > "$STAGE_DIR/README-QUICKSTART.md"
# Overpulse OS — Quickstart Guide

## 1. First-Time Setup (Runs Once)
`bash install-overpulse-all-in-one.sh`

Configures backups, lock-screen Mood drawer, Navigation Circle, PC compatibility audit, Gaming AI HUD, and the Ultron command-center slot without modifying root or system files.

## 2. Everyday Experience
- **Lock Screen:** PIN/password stays clear by default. Tap the **Mood** edge tab to open the widget, or swipe it right to tuck it back away.
- **Navigation Circle:** Tap for Hub/Home, swipe left for Back, swipe right for Drawer toggle, and long-press for local AI assist (`127.0.0.1:8081`). Blur automatically turns off during active gaming workloads.
- **Gaming AI HUD:** Open the right-edge HUD for live FPS, CPU, GPU, NPU and temperature data. Use the tabs Controls, Performance, AI Boost, Keyboard, and Exit. Toggle AI Frame Gen, DXVK Shader Cache, Workload Lock, refresh rate, and thermal profile. Tap the bottom-left AI orb to scan CPU, GPU, and RAM for best game settings and ask local Ultron (`127.0.0.1:8081`).
- **Ultron Audit:** Run `overpulse-ultron-audit` to print a JSON health report for workers, configs, first-boot seeding, AI slots, and local Ultron.
- **Optimizer & Release Packer:** Run `overpulse-optimize` to clean stray state and prune old temp files and backups (it defers while the workload lock is active). Run `overpulse-pack-release [version]` to verify the stage checksums and pack a release archive.
- **Ultron Command Center:** Toggle **Armed** / **Standby** inside the Hub UI. When a PC game launches, background AI automatically switches to **paused-workload**.
- **PC Game Hub:** Launch PC titles with `overpulse-pc-compat launch <cmd>` so the workload guard turns on and clears automatically.

## 3. Bring Your Own Runtimes (Optional)
- **Local AI:** Put `llama-server` in `PATH` and drop `.gguf` models in `~/.local/share/aicore/models/`.
- **PC Compatibility:** Install FEX, Box64, or Proton in `PATH` or register custom paths via `overpulse-pc-compat set-runtime <fex|box64|proton> /path/to/binary`.

## 4. Quick Health Check
`overpulse-ultron status && overpulse-pc-compat status && overpulse-gaming-hud status && overpulse-nav-circle status && overpulse-mood-drawer status && overpulse-ultron-audit`
EOF

echo "All-in-one Overpulse OS install complete. Backups: $BACKUP_DIR"
