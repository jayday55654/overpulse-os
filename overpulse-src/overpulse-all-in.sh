#!/usr/bin/env bash
# Overpulse OS v2.5 one-shot installer: Hub UI server, launcher, CLI route, repo sync.
set -euo pipefail

HOME_DIR="${HOME:-/data/data/com.termux/files/home}"
BIN_DIR="$HOME_DIR/bin"
WORKER_DIR="$HOME_DIR/overpulse-worker"
HUB_DIR="$WORKER_DIR/hub-ui"
STATE_DIR="$HOME_DIR/.local/state/aicore"
MODEL_DIR="$HOME_DIR/.local/share/aicore"
CFG_DIR="$HOME_DIR/.config/overpulse"
STAGE_ETC="$HOME_DIR/overpulse-os-stage/system/etc/overpulse"
STAGE_BIN="$HOME_DIR/overpulse-os-stage/system/bin"
REPO_DIR="$HOME_DIR/overpulse-os-repo"
ROUTER="$BIN_DIR/overpulse"
LOG_FILE="$HOME_DIR/bgworker.log"
ALLIN="$HOME_DIR/overpulse-all-in.sh"

command -v python3 >/dev/null 2>&1 || { echo "python3 is required. Run: pkg install python" >&2; exit 1; }
mkdir -p "$BIN_DIR" "$WORKER_DIR" "$HUB_DIR" "$STATE_DIR" "$MODEL_DIR" "$CFG_DIR" "$STAGE_ETC" "$STAGE_BIN"
NAV_BACKUP_DIR="$HOME_DIR/.local/state/overpulse/nav-backups"
mkdir -p "$NAV_BACKUP_DIR"
NAV_BACKUP_TS="$(date +%Y%m%d_%H%M%S)"
for nav_file in "$CFG_DIR/nav-circle.json" "$HUB_DIR/server.py"; do
  if [ -f "$nav_file" ]; then
    cp "$nav_file" "$NAV_BACKUP_DIR/$(basename "$nav_file").${NAV_BACKUP_TS}.bak" 2>/dev/null || true
  fi
done
touch "$CFG_DIR/deepseek.env" "$LOG_FILE"
chmod 600 "$CFG_DIR/deepseek.env"
export PATH="$BIN_DIR:$PATH"

echo "=== [1/4] Writing Telemetry + SSE Logs + GGUF Server API ==="
cat <<'PYEOF' > "$HUB_DIR/server.py"
import argparse
import copy
import glob
import http.server
import json
import os
import platform
import re
import shlex
import shutil
import signal
import socketserver
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request
from pathlib import Path
from urllib.parse import urlparse

try:
    import mood_state
except ImportError:
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    import mood_state

HOME = Path.home()
HUB_ROOT = Path(__file__).resolve().parent
STATE_DIR = HOME / ".local/state/aicore"
MODEL_DIR = HOME / ".local/share/aicore"
CFG_DIR = HOME / ".config/overpulse"
LOG_FILE = HOME / "bgworker.log"
WORKLOAD_FLAG = STATE_DIR / "active_workload"
BOOT_FLAG = CFG_DIR / "hub_autostart"
LLAMA_PID_FILE = STATE_DIR / "llama_server.pid"
LLAMA_HOST = "127.0.0.1"
LLAMA_PORT = 8081
LLAMA_BASE = f"http://{LLAMA_HOST}:{LLAMA_PORT}"
LLAMA_FAST_CFG_FILE = CFG_DIR / "llama-fast-flags.env"
LLAMA_FAST_STAGE_FILE = HOME / "overpulse-os-stage/system/etc/overpulse/llama-fast-flags.env"
DEFAULT_LLAMA_FAST_FLAGS = "-fa on -ctk f8_e4m3 -ctv f8_e4m3 --ubatch-size 512 --keep -1"
LLAMA_FALLBACK_WATCH_S = 90.0
_LLAMA_LOCK = threading.Lock()
CHAT_TIMEOUT = 45
MAX_CHAT_REPLY_BYTES = 2_000_000
PC_CFG_FILE = CFG_DIR / "pc_compat.json"
MODES_CFG_FILE = CFG_DIR / "os_modes.json"
DEFAULT_MODES_STAGE = HOME / "overpulse-os-stage/system/etc/overpulse/modes.json"
BG_AI_CFG_FILE = CFG_DIR / "background-ai-roles.json"
BG_AI_STAGE_FILE = HOME / "overpulse-os-stage/system/etc/overpulse/background-ai-roles.json"
AICORE_DIR = HOME / ".local/share/aicore"
SLOTS_FILE = AICORE_DIR / "slots.json"
SLOTS_STAGE_FILE = HOME / "overpulse-os-stage/system/etc/overpulse/ai-slots.json"
LOCKSCREEN_CFG_FILE = CFG_DIR / "lockscreen-assistant.json"
LOCKSCREEN_STAGE_FILE = HOME / "overpulse-os-stage/system/etc/overpulse/lockscreen-assistant.json"
FIRST_BOOT_FILE = CFG_DIR / "first-boot.json"
DESKTOP_CFG_FILE = CFG_DIR / "desktop.json"
DESKTOP_STAGE_FILE = HOME / "overpulse-os-stage/system/etc/overpulse/desktop.json"
PC_COMPAT_MANIFEST_FILE = CFG_DIR / "pc-compat.json"
PC_COMPAT_STAGE_FILE = HOME / "overpulse-os-stage/system/etc/overpulse/pc-compat.json"
MOOD_LOCK_FILE = CFG_DIR / "mood-lockscreen.json"
MOOD_LOCK_STAGE_FILE = HOME / "overpulse-os-stage/system/etc/overpulse/mood-lockscreen.json"
NAV_CIRCLE_FILE = CFG_DIR / "nav-circle.json"
NAV_CIRCLE_STAGE_FILE = HOME / "overpulse-os-stage/system/etc/overpulse/nav-circle.json"
COMMAND_CENTER_FILE = CFG_DIR / "command-center.json"
COMMAND_CENTER_STAGE_FILE = HOME / "overpulse-os-stage/system/etc/overpulse/command-center.json"
GAMING_HUD_FILE = CFG_DIR / "gaming-hud.json"
GAMING_HUD_STAGE_FILE = HOME / "overpulse-os-stage/system/etc/overpulse/gaming-hud.json"
LAYOUT_CFG_FILE = CFG_DIR / "layout.json"
LAYOUT_MODES = {
    "classic-android": {
        "label": "Standard Android",
        "navigation": "standard-gestures-or-bar",
        "ai_task_bar": False,
    },
    "futuristic-ai": {
        "label": "Futuristic AI OS",
        "navigation": "compact-mini-dpad",
        "ai_task_bar": True,
        "mini_dpad": {
            "left": "prev-page-or-home-if-none",
            "center": "home",
            "right": "next-page-or-home-if-none",
            "swipe_horizontal": "page-or-home-if-none",
        },
    },
}
MAX_BODY = 65536
RESERVED_PORTS = (45157, 45158)
DECODER_TIMEOUT = 10
GAMES_SCAN_TIMEOUT = 15
GAME_CATALOG_FILE = STATE_DIR / "hub-catalog.json"
_LOCAL_OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def _is_loopback_url(url):
    try:
        host = (urlparse(str(url)).hostname or "").lower()
    except ValueError:
        return False
    return host in ("localhost", "127.0.0.1", "::1", "0.0.0.0") or host.startswith("127.")


def _open_url(request_or_url, timeout):
    url = request_or_url.full_url if isinstance(request_or_url, urllib.request.Request) else str(request_or_url)
    if _is_loopback_url(url):
        if not isinstance(request_or_url, urllib.request.Request):
            request_or_url = urllib.request.Request(url)
        return _LOCAL_OPENER.open(request_or_url, timeout=timeout)
    return urllib.request.urlopen(request_or_url, timeout=timeout)


def _atomic_write_text(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    try:
        mode = path.stat().st_mode & 0o777
    except OSError:
        mode = 0o644
    fd, tmp_name = tempfile.mkstemp(prefix="." + path.name + ".", suffix=".tmp", dir=str(path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(text)
        os.chmod(tmp_name, mode)
        os.replace(tmp_name, path)
    except BaseException:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def guard_busy():
    return (
        WORKLOAD_FLAG.exists()
        or (HOME / "overpulse-check" / "overpulse.lock").exists()
        or (HOME / "overpulse.lock").exists()
    )


def read_llama_pid():
    if not LLAMA_PID_FILE.exists():
        return None
    try:
        pid = int(LLAMA_PID_FILE.read_text().strip())
        os.kill(pid, 0)
        return pid
    except PermissionError:
        return pid
    except (ValueError, ProcessLookupError, OSError):
        LLAMA_PID_FILE.unlink(missing_ok=True)
        return None


def _parse_env_text(text):
    values = {}
    for raw_line in text.splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("export "):
            line = line[7:].strip()
        if "=" not in line:
            continue
        key, value = line.split("=", 1)
        key = key.strip()
        if not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", key):
            continue
        value = value.strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in ("'", '"'):
            value = value[1:-1]
        elif " #" in value:
            value = value.split(" #", 1)[0].rstrip()
        values[key] = value
    return values


def _filter_llama_extra_flags(args):
    blocked = {"-m", "--model", "--host", "--port"}
    blocked_prefixes = ("--model=", "--host=", "--port=")
    filtered = []
    skip_next = False
    for arg in args:
        arg = str(arg)
        if skip_next:
            skip_next = False
            continue
        if arg in blocked:
            skip_next = True
            continue
        if arg.startswith(blocked_prefixes):
            continue
        if not arg or "\x00" in arg:
            continue
        filtered.append(arg)
        if len(filtered) >= 32:
            break
    return filtered


def _llama_url_host(host):
    if host in ("0.0.0.0", "::"):
        return "127.0.0.1"
    if ":" in host and not host.startswith("["):
        return f"[{host}]"
    return host


def read_llama_fast_config():
    data = {}
    for path in (LLAMA_FAST_CFG_FILE, LLAMA_FAST_STAGE_FILE):
        try:
            if path.is_file():
                data = _parse_env_text(path.read_text(encoding="utf-8", errors="replace"))
                break
        except OSError:
            continue
    host = str(data.get("LLAMA_HOST", LLAMA_HOST) or LLAMA_HOST).strip().strip("[]")
    if not host or len(host) > 255 or not re.fullmatch(r"[A-Za-z0-9_.:%-]+", host):
        host = LLAMA_HOST
    port_raw = str(data.get("LLAMA_PORT", LLAMA_PORT) or LLAMA_PORT).strip()
    try:
        port = int(port_raw)
    except ValueError:
        port = LLAMA_PORT
    if not (1 <= port <= 65535):
        port = LLAMA_PORT
    raw_flags = data.get("LLAMA_EXTRA_FLAGS", DEFAULT_LLAMA_FAST_FLAGS)
    if not isinstance(raw_flags, str):
        raw_flags = ""
    try:
        parsed = shlex.split(raw_flags)[:64]
    except ValueError:
        parsed = []
    return {
        "host": host,
        "port": port,
        "extra_flags": _filter_llama_extra_flags(parsed),
    }


def llama_base():
    cfg = read_llama_fast_config()
    return f"http://{_llama_url_host(cfg['host'])}:{cfg['port']}"


def check_llama_endpoint():
    try:
        with _open_url(f"{llama_base()}/health", timeout=1.2) as resp:
            return resp.status == 200
    except (urllib.error.URLError, OSError, ValueError):
        return False


def _llama_log(message):
    try:
        STATE_DIR.mkdir(parents=True, exist_ok=True)
        stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        with open(STATE_DIR / "llama_server.log", "ab") as handle:
            handle.write(f"[overpulse {stamp}] {message}\n".encode("utf-8", errors="replace"))
    except OSError:
        pass


def _spawn_llama(model_name, cfg, extra_flags):
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    with open(STATE_DIR / "llama_server.log", "ab") as llama_log:
        if extra_flags:
            _llama_log("fast flags: " + " ".join(extra_flags))
        return subprocess.Popen(
            [
                "llama-server", "-m", str(MODEL_DIR / model_name),
                "--host", cfg["host"], "--port", str(cfg["port"]), *extra_flags,
            ],
            stdout=llama_log,
            stderr=subprocess.STDOUT,
            start_new_session=True,
        )


def _wait_llama_exit(proc, seconds):
    deadline = time.monotonic() + seconds
    while True:
        code = proc.poll()
        if code is not None:
            return code
        if time.monotonic() >= deadline:
            return None
        time.sleep(0.05)


def _clear_llama_state(expected_pid=None):
    if expected_pid is not None:
        try:
            current_pid = LLAMA_PID_FILE.read_text(encoding="utf-8").strip()
        except OSError:
            return False
        if current_pid != str(expected_pid):
            return False
    LLAMA_PID_FILE.unlink(missing_ok=True)
    try:
        if WORKLOAD_FLAG.exists() and WORKLOAD_FLAG.read_text(errors="replace").startswith("llama-server:"):
            WORKLOAD_FLAG.unlink(missing_ok=True)
    except OSError:
        pass
    return True


def _watch_llama_startup(proc, model_name, cfg, allow_fallback):
    base = f"http://{_llama_url_host(cfg['host'])}:{cfg['port']}"

    def watch():
        deadline = time.monotonic() + LLAMA_FALLBACK_WATCH_S
        while time.monotonic() < deadline:
            if proc.poll() is not None:
                _handle_llama_early_exit(proc, model_name, cfg, allow_fallback)
                return
            try:
                with _open_url(f"{base}/health", timeout=0.6) as resp:
                    if resp.status == 200:
                        return
            except (urllib.error.URLError, OSError, ValueError):
                pass
            time.sleep(0.75)

    threading.Thread(target=watch, name="overpulse-llama-startup", daemon=True).start()


def _handle_llama_early_exit(proc, model_name, cfg, allow_fallback):
    with _LLAMA_LOCK:
        try:
            current_pid = LLAMA_PID_FILE.read_text(encoding="utf-8").strip()
        except OSError:
            return
        if current_pid != str(proc.pid):
            return
        _llama_log(f"llama-server pid {proc.pid} exited during startup (code {proc.poll()})")
        try:
            flag_text = WORKLOAD_FLAG.read_text(errors="replace").strip()
        except OSError:
            flag_text = ""
        can_retry = allow_fallback and bool(cfg.get("extra_flags")) and (not flag_text or flag_text.startswith("llama-server:"))
        if not can_retry:
            _clear_llama_state(proc.pid)
            return
        _llama_log("retrying llama-server without fast flags")
        try:
            fallback = _spawn_llama(model_name, cfg, [])
        except OSError as error:
            _llama_log(f"llama-server fallback failed to start: {error}")
            _clear_llama_state(proc.pid)
            return
        try:
            LLAMA_PID_FILE.write_text(str(fallback.pid))
            WORKLOAD_FLAG.write_text(f"llama-server:{model_name}\n")
        except OSError as error:
            _llama_log(f"could not record fallback llama-server state: {error}")
            try:
                fallback.terminate()
            except OSError:
                pass
            _clear_llama_state()
            return
        _watch_llama_startup(fallback, model_name, cfg, False)


_OVERPULSE_MTIME_CACHE = {}


def _read_json_cached(path):
    path_key = str(path)
    try:
        st = path.stat()
    except OSError:
        _OVERPULSE_MTIME_CACHE.pop(path_key, None)
        return None
    key = (path_key, st.st_mtime_ns, st.st_size)
    cached = _OVERPULSE_MTIME_CACHE.get(path_key)
    if cached and cached[0] == key:
        return copy.deepcopy(cached[1])
    data = json.loads(path.read_text(encoding="utf-8"))
    _OVERPULSE_MTIME_CACHE[path_key] = (key, data)
    return copy.deepcopy(data)


def read_pc_manifest():
    for path in (PC_COMPAT_MANIFEST_FILE, PC_CFG_FILE, PC_COMPAT_STAGE_FILE):
        if not path.exists():
            continue
        try:
            data = _read_json_cached(path)
        except (OSError, json.JSONDecodeError, UnicodeDecodeError):
            continue
        if isinstance(data, dict):
            return data
    return {}


def read_pc_config():
    defaults = {"backend": "fex-arm64ec", "profile": "balanced", "driver": "turnip-vulkan"}
    if not PC_CFG_FILE.exists():
        manifest = read_pc_manifest()
        if isinstance(manifest, dict):
            for key in defaults:
                if manifest.get(key) is not None:
                    defaults[key] = manifest[key]
        return defaults
    try:
        data = _read_json_cached(PC_CFG_FILE)
    except (OSError, json.JSONDecodeError, UnicodeDecodeError):
        return defaults
    if isinstance(data, dict):
        for key in defaults:
            if data.get(key) is not None:
                defaults[key] = data[key]
    return defaults


def write_pc_config(cfg):
    _atomic_write_text(PC_CFG_FILE, json.dumps(cfg, indent=2) + "\n")
    _OVERPULSE_MTIME_CACHE.pop(str(PC_CFG_FILE), None)


def read_layout_config():
    mode = "futuristic-ai"
    if LAYOUT_CFG_FILE.exists():
        try:
            data = _read_json_cached(LAYOUT_CFG_FILE)
        except (OSError, json.JSONDecodeError, UnicodeDecodeError):
            data = {}
        if isinstance(data, dict):
            candidate = data.get("mode") or data.get("default_mode")
            if candidate in LAYOUT_MODES:
                mode = candidate
    return {"mode": mode, "modes": LAYOUT_MODES}


def write_layout_config(mode):
    CFG_DIR.mkdir(parents=True, exist_ok=True)
    data = {}
    if LAYOUT_CFG_FILE.exists():
        try:
            loaded = json.loads(LAYOUT_CFG_FILE.read_text(encoding="utf-8"))
            if isinstance(loaded, dict):
                data = loaded
        except (OSError, json.JSONDecodeError, UnicodeDecodeError):
            data = {}
    data.setdefault("schema", "overpulse-layout-modes-v1")
    data.setdefault("default_mode", "futuristic-ai")
    data.setdefault("modes", LAYOUT_MODES)
    data["mode"] = mode
    _atomic_write_text(LAYOUT_CFG_FILE, json.dumps(data, indent=2) + "\n")
    _OVERPULSE_MTIME_CACHE.pop(str(LAYOUT_CFG_FILE), None)


DEFAULT_MODES_CONFIG = {
    "schema": "overpulse-modes-v3",
    "active_mode": "auto",
    "allow_user_customization": True,
    "auto_rules": {
        "idle_seconds_to_relax": 90,
        "on_workload_guard_busy": "gaming",
        "on_media_playing": "relax",
        "on_wide_cinema_frame": "entertainment",
    },
    "widgets": [
        {"id": "music-player", "label": "Music Player", "enabled": True, "placement": "both", "size": "wide", "order": 1, "accent": "#2dd4bf", "show_controls": True, "show_lyrics_slot": True, "visualizer": "minimal-bar"},
        {"id": "clock-date", "label": "Clock & Date", "enabled": True, "placement": "both", "size": "medium", "order": 2, "accent": "#38f2ff", "format_24h": False},
        {"id": "thermals-hud", "label": "Thermals & Guard", "enabled": True, "placement": "home", "size": "small", "order": 3, "accent": "#f97316"},
        {"id": "ai-prompt", "label": "Local AI Prompt", "enabled": True, "placement": "home", "size": "wide", "order": 4, "accent": "#38f2ff"},
        {"id": "game-launcher", "label": "PC / Game Quick Launch", "enabled": True, "placement": "big-picture", "size": "wide", "order": 5, "accent": "#f97316"},
    ],
    "modes": {
        "auto": {"label": "Auto Mode", "description": "Switches automatically based on workload guard, media playback, and idle timer", "accent": "#38f2ff", "animations": "adaptive", "blur": True, "hide_chrome": False},
        "relax": {"label": "Relax / Music Mode", "description": "Big Picture music player & chill desk panel with paused canvas for 0% stutter", "accent": "#2dd4bf", "animations": "off", "blur": False, "hide_chrome": True, "big_picture": True, "music": {"enabled": True, "show_clock": True, "show_controls": True, "show_lyrics_slot": True, "visualizer": "minimal-bar", "sleep_timer_minutes": 0, "dim_percent": 25}},
        "gaming": {"label": "Gaming Mode", "description": "Zero-stutter Big Picture HUD, performance profile target, effects paused", "accent": "#f97316", "animations": "off", "blur": False, "hide_chrome": False, "big_picture": True, "pc_profile": "performance"},
        "entertainment": {"label": "Entertainment Mode", "description": "Wide cinema-friendly layout with minimal chrome and paused canvas", "accent": "#e879f9", "animations": "off", "blur": False, "hide_chrome": True, "big_picture": True, "wide_frame": True},
        "device-care": {"label": "Device Care", "description": "Cool slate controls, quick toggles, and schedule sheet", "accent": "#94a3b8", "animations": "off", "blur": False, "hide_chrome": False, "big_picture": False},
        "benchmark": {"label": "Benchmark HUD", "description": "Telemetry radar, activity bars, and thermal readouts", "accent": "#38bdf8", "animations": "off", "blur": False, "hide_chrome": False, "big_picture": False},
        "desktop": {"label": "Desktop Mode", "description": "Cyberpunk Tokyo and RGB Galaxy desktop with telemetry bar, quick-launch rail, crystal app drawer, tactical controls, alerts, dock, and freeform windows", "accent": "#38f2ff", "animations": "adaptive", "blur": True, "hide_chrome": False, "big_picture": False, "desktop": True},
    },
}


def _default_modes_config():
    return json.loads(json.dumps(DEFAULT_MODES_CONFIG))


def read_modes_config():
    data = None
    for path in (MODES_CFG_FILE, DEFAULT_MODES_STAGE):
        if not path.exists():
            continue
        try:
            loaded = _read_json_cached(path)
        except (OSError, json.JSONDecodeError, UnicodeDecodeError):
            continue
        if isinstance(loaded, dict):
            data = loaded
            break
    base = _default_modes_config()
    if not isinstance(data, dict):
        return base
    merged = dict(base)
    merged.update(data)
    if not isinstance(merged.get("modes"), dict) or not merged["modes"]:
        merged["modes"] = base["modes"]
    if not isinstance(merged.get("widgets"), list):
        merged["widgets"] = base["widgets"]
    if not isinstance(merged.get("auto_rules"), dict):
        merged["auto_rules"] = base["auto_rules"]
    if merged.get("active_mode") not in merged["modes"]:
        merged["active_mode"] = "auto" if "auto" in merged["modes"] else next(iter(merged["modes"]))
    return merged


def read_bg_ai_config():
    for path in (BG_AI_CFG_FILE, BG_AI_STAGE_FILE):
        if not path.exists():
            continue
        try:
            loaded = _read_json_cached(path)
        except (OSError, json.JSONDecodeError, UnicodeDecodeError):
            continue
        if isinstance(loaded, dict):
            return loaded
    return {"schema": "overpulse-bg-ai-roles-v1", "shared_endpoint": "http://127.0.0.1:8081/v1", "roles": []}


DEFAULT_AI_SLOTS = {
    "schema": "overpulse-ai-slots-v1",
    "endpoint": "http://127.0.0.1:8081/v1",
    "active_slot": "fast",
    "slots": {
        "fast": {"label": "Gemma 4 Edge (Lock Screen & Guard)", "model_file": "gemma-4-e4b-q4_k_m.gguf", "ctx_size": 4096, "threads": 4},
        "vision": {"label": "Qwen 3.5 Multimodal (Camera / OCR)", "model_file": "qwen3.5-4b-q4_k_m.gguf", "ctx_size": 4096, "threads": 4},
        "coder": {"label": "Coding / Reasoning Slot", "model_file": "qwen3.8-27b-q4_k_m.gguf", "ctx_size": 8192, "threads": 6},
    },
}

DEFAULT_LOCKSCREEN_CONFIG = {
    "schema": "overpulse-lockscreen-ai-v1",
    "slot": "fast",
    "first_boot_guided_login": True,
    "post_reboot_front_assistant": True,
    "credential_unlock_required": True,
    "allow_shell_execution": False,
    "allow_secret_read": False,
    "system_prompt": "You are the Overpulse OS assistant. Help with first-boot setup, mode switching, and device diagnostics. Never bypass authentication, expose credentials, or run unapproved shell commands.",
}

DEFAULT_FIRST_BOOT = {
    "schema": "overpulse-first-boot-v1",
    "completed": False,
    "default_mode": "auto",
    "model_dir": "~/.local/share/aicore",
    "selected_model": "",
    "auto_run_doctor": True,
}

DEFAULT_MOOD_WAVE = mood_state.DEFAULT_WAVE
DEFAULT_MOOD_LOCK = mood_state.DEFAULT_MOOD_LOCK

VALID_NAV_MODES = ("auto", "gaming", "relax", "entertainment")
DEFAULT_NAV_ROWS = [
    {"id": "display", "glyph": "◐", "label": "Display", "sub": "Brightness, eye comfort, colour, font size"},
    {"id": "sound", "glyph": "♪", "label": "Sound", "sub": "Volume, vibration, Do Not Disturb"},
    {"id": "gestures", "glyph": "⇆", "label": "Gestures", "sub": "Navigation, quick actions, motion"},
    {"id": "privacy", "glyph": "◈", "label": "Privacy", "sub": "Permissions, account activity, data & privacy"},
    {"id": "system", "glyph": "⚙", "label": "System", "sub": "Languages, time, backup, updates"},
]
DEFAULT_NAV_GESTURES = {
    "tap": "home_or_hub",
    "swipe_left": "back",
    "swipe_right": "drawer_toggle",
    "long_press": "ai_assist_local",
}
DEFAULT_NAV_CIRCLE = {
    "schema": "overpulse-nav-circle-v1",
    "enabled": True,
    "mode": "auto",
    "bottom_scrim": True,
    "blur_when_idle": True,
    "ai_endpoint": "http://127.0.0.1:8081/v1",
    "gestures": dict(DEFAULT_NAV_GESTURES),
    "rows": [dict(row) for row in DEFAULT_NAV_ROWS],
}
NAV_RUNTIME_KEYS = ("workload_busy", "effective_blur", "guard_state")


def read_ai_slots():
    data = None
    for path in (SLOTS_FILE, SLOTS_STAGE_FILE):
        if not path.exists():
            continue
        try:
            loaded = _read_json_cached(path)
        except (OSError, json.JSONDecodeError, UnicodeDecodeError):
            continue
        if isinstance(loaded, dict):
            data = loaded
            break
    if not isinstance(data, dict):
        return json.loads(json.dumps(DEFAULT_AI_SLOTS))
    slots = data.get("slots") if isinstance(data.get("slots"), dict) else {}
    if not slots:
        slots = json.loads(json.dumps(DEFAULT_AI_SLOTS["slots"]))
    active = data.get("active_slot")
    if active not in slots:
        active = next(iter(slots))
    return {
        "schema": data.get("schema", "overpulse-ai-slots-v1"),
        "endpoint": data.get("endpoint", "http://127.0.0.1:8081/v1"),
        "active_slot": active,
        "slots": slots,
    }


def read_lockscreen_config():
    data = None
    for path in (LOCKSCREEN_CFG_FILE, LOCKSCREEN_STAGE_FILE):
        if not path.exists():
            continue
        try:
            loaded = _read_json_cached(path)
        except (OSError, json.JSONDecodeError, UnicodeDecodeError):
            continue
        if isinstance(loaded, dict):
            data = loaded
            break
    merged = json.loads(json.dumps(DEFAULT_LOCKSCREEN_CONFIG))
    if isinstance(data, dict):
        merged.update(data)
    # Security guardrails are fixed and cannot be enabled by config edits.
    merged["credential_unlock_required"] = True
    merged["allow_shell_execution"] = False
    merged["allow_secret_read"] = False
    return merged


def read_first_boot():
    merged = json.loads(json.dumps(DEFAULT_FIRST_BOOT))
    if FIRST_BOOT_FILE.exists():
        try:
            loaded = _read_json_cached(FIRST_BOOT_FILE)
        except (OSError, json.JSONDecodeError, UnicodeDecodeError):
            loaded = None
        if isinstance(loaded, dict):
            merged.update(loaded)
    return merged


def write_first_boot(data):
    _atomic_write_text(FIRST_BOOT_FILE, json.dumps(data, indent=2) + "\n")
    _OVERPULSE_MTIME_CACHE.pop(str(FIRST_BOOT_FILE), None)


normalize_mood_lock = mood_state.normalize_mood_lock


def read_mood_lock():
    return mood_state.load_mood_lock((MOOD_LOCK_FILE, MOOD_LOCK_STAGE_FILE), reader=_read_json_cached)


def write_mood_lock(data):
    saved = mood_state.save_mood_lock(MOOD_LOCK_FILE, data)
    _OVERPULSE_MTIME_CACHE.pop(str(MOOD_LOCK_FILE), None)
    return saved


def collect_mood_lock_state():
    return mood_state.collect_mood_lock_state(read_mood_lock())


def normalize_command_center(raw):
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


def read_command_center():
    for path in (COMMAND_CENTER_FILE, COMMAND_CENTER_STAGE_FILE):
        if not path.exists():
            continue
        try:
            loaded = _read_json_cached(path)
        except (OSError, json.JSONDecodeError, UnicodeDecodeError):
            continue
        if isinstance(loaded, dict):
            return normalize_command_center(loaded)
    return normalize_command_center({})


def collect_command_center_state():
    data = read_command_center()
    data["workload_busy"] = WORKLOAD_FLAG.exists()
    return data


GAMING_HUD_ACTIVE_TABS = ("controls", "performance", "ai-boost", "keyboard")
GAMING_HUD_PROFILES = ("OverPulse Max", "Balanced", "Battery")
GAMING_HUD_GAME_MODES = ("fast", "medium", "save")
GAMING_HUD_MODE_PROFILE = {"fast": "OverPulse Max", "medium": "Balanced", "save": "Battery"}
GAMING_HUD_PROFILE_MODE = {profile: mode for mode, profile in GAMING_HUD_MODE_PROFILE.items()}
GAMING_HUD_PLATFORMS = ("auto", "android", "pc")
GAMING_HUD_LAYERS = ("auto", "fex", "box64", "proton", "native")
GAMING_HUD_TOKEN_RE = re.compile(r"^[A-Za-z0-9._-]{1,40}$")
GAMING_HUD_LOCK_PREFIX = "gaming-hud-"
DEFAULT_GAMING_HUD = {
    "schema": "overpulse-gaming-hud-v2",
    "platform": "auto",
    "active_tab": "performance",
    "game_mode": "fast",
    "ai_frame_gen": True,
    "thermal_profile": "OverPulse Max",
    "android": {"refresh_hz": 120, "touch_overlay": True, "renderer": "skiavkthreaded", "latch_unsignaled": True},
    "pc": {"dxvk_shader_cache": True, "compat_layer": "auto", "dinput_override": "dinput8", "borderless_fullscreen": True},
    "telemetry": {"fps": 120, "cpu": 42, "gpu": 78, "npu": 65, "temp_c": 38, "wave": [48, 52, 46, 55, 50, 62, 58, 76, 60, 54, 68, 72, 64, 59, 63]},
}


def detect_gaming_platform():
    if os.environ.get("ANDROID_ROOT") or os.environ.get("PREFIX", "").startswith("/data/data/com.termux"):
        return "android"
    if platform.system().lower() in ("windows", "linux", "darwin"):
        return "pc"
    return "android"


def _gaming_hud_bool(value, default):
    if isinstance(value, bool):
        return value
    if isinstance(value, str):
        text = value.strip().lower()
        if text in ("1", "true", "on", "yes"):
            return True
        if text in ("0", "false", "off", "no"):
            return False
    return default


def _gaming_hud_int(value, default, low, high):
    if isinstance(value, bool):
        return default
    try:
        number = int(value)
    except (TypeError, ValueError):
        return default
    return max(low, min(high, number))


def _gaming_hud_token(value, default):
    return value if isinstance(value, str) and GAMING_HUD_TOKEN_RE.match(value) else default


def normalize_gaming_hud(raw):
    source = raw if isinstance(raw, dict) else {}
    data = copy.deepcopy(source)
    data["schema"] = DEFAULT_GAMING_HUD["schema"]
    data["platform"] = source.get("platform") if source.get("platform") in GAMING_HUD_PLATFORMS else "auto"
    data["active_tab"] = source.get("active_tab") if source.get("active_tab") in GAMING_HUD_ACTIVE_TABS else "performance"
    data["ai_frame_gen"] = _gaming_hud_bool(source.get("ai_frame_gen"), True)
    profile = source.get("thermal_profile") if source.get("thermal_profile") in GAMING_HUD_PROFILES else "OverPulse Max"
    mode = source.get("game_mode")
    mode = mode.strip().lower() if isinstance(mode, str) else ""
    if mode in GAMING_HUD_GAME_MODES:
        data["game_mode"] = mode
        data["thermal_profile"] = GAMING_HUD_MODE_PROFILE[mode]
    else:
        data["game_mode"] = GAMING_HUD_PROFILE_MODE[profile]
        data["thermal_profile"] = profile
    android = source.get("android") if isinstance(source.get("android"), dict) else {}
    data["android"] = {
        "refresh_hz": _gaming_hud_int(android.get("refresh_hz"), 120, 30, 360),
        "touch_overlay": _gaming_hud_bool(android.get("touch_overlay"), True),
        "renderer": _gaming_hud_token(android.get("renderer"), "skiavkthreaded"),
        "latch_unsignaled": _gaming_hud_bool(android.get("latch_unsignaled"), True),
    }
    pc = source.get("pc") if isinstance(source.get("pc"), dict) else {}
    data["pc"] = {
        "dxvk_shader_cache": _gaming_hud_bool(pc.get("dxvk_shader_cache"), True),
        "compat_layer": pc.get("compat_layer") if pc.get("compat_layer") in GAMING_HUD_LAYERS else "auto",
        "dinput_override": _gaming_hud_token(pc.get("dinput_override"), "dinput8"),
        "borderless_fullscreen": _gaming_hud_bool(pc.get("borderless_fullscreen"), True),
    }
    telemetry = source.get("telemetry") if isinstance(source.get("telemetry"), dict) else {}
    wave = telemetry.get("wave") if isinstance(telemetry.get("wave"), list) and telemetry.get("wave") else DEFAULT_GAMING_HUD["telemetry"]["wave"]
    data["telemetry"] = {
        "fps": _gaming_hud_int(telemetry.get("fps"), 120, 0, 1000),
        "cpu": _gaming_hud_int(telemetry.get("cpu"), 42, 0, 100),
        "gpu": _gaming_hud_int(telemetry.get("gpu"), 78, 0, 100),
        "npu": _gaming_hud_int(telemetry.get("npu"), 65, 0, 100),
        "temp_c": _gaming_hud_int(telemetry.get("temp_c"), 38, -40, 150),
        "wave": [_gaming_hud_int(item, 50, 0, 100) for item in wave[-20:]],
    }
    data["detected_platform"] = detect_gaming_platform()
    data["workload_lock"] = WORKLOAD_FLAG.exists()
    data["active_platform"] = data["detected_platform"] if data["platform"] == "auto" else data["platform"]
    return data


def read_gaming_hud():
    raw = None
    for path in (GAMING_HUD_FILE, GAMING_HUD_STAGE_FILE):
        if not path.exists():
            continue
        try:
            loaded = _read_json_cached(path)
        except (OSError, json.JSONDecodeError, UnicodeDecodeError):
            continue
        if isinstance(loaded, dict):
            raw = loaded
            break
    return normalize_gaming_hud(raw or {})


def write_gaming_hud(data):
    _atomic_write_text(GAMING_HUD_FILE, json.dumps(data, indent=2) + "\n")
    _OVERPULSE_MTIME_CACHE.pop(str(GAMING_HUD_FILE), None)


def collect_gaming_hud_state():
    return {"ok": True, **read_gaming_hud()}


def _gaming_hud_set_lock(enabled, data):
    WORKLOAD_FLAG.parent.mkdir(parents=True, exist_ok=True)
    if enabled:
        if not WORKLOAD_FLAG.exists():
            WORKLOAD_FLAG.write_text(f"{GAMING_HUD_LOCK_PREFIX}{data['active_platform']}\n", encoding="utf-8")
    elif WORKLOAD_FLAG.exists():
        try:
            owner = WORKLOAD_FLAG.read_text(encoding="utf-8", errors="ignore").strip()
        except OSError:
            owner = ""
        if owner.startswith(GAMING_HUD_LOCK_PREFIX):
            WORKLOAD_FLAG.unlink()


def apply_gaming_hud_update(data, body):
    if "action" in body and body.get("action") not in ("set", None):
        return None, "Unknown gaming HUD action"
    key = body.get("key")
    if not isinstance(key, str) or not key:
        return None, "Missing gaming HUD key"
    value = body.get("value")
    updated = copy.deepcopy(data)
    updated["active_platform"] = updated["detected_platform"] if updated["platform"] == "auto" else updated["platform"]

    def require_bool(name):
        if isinstance(value, bool):
            return value
        if isinstance(value, str) and value.strip().lower() in ("1", "true", "on", "yes", "0", "false", "off", "no"):
            return value.strip().lower() in ("1", "true", "on", "yes")
        raise ValueError(f"{name} must be true or false")

    def require_int(name, low, high):
        if isinstance(value, bool) or not isinstance(value, (int, str)):
            raise ValueError(f"{name} must be an integer")
        try:
            number = int(value)
        except (TypeError, ValueError):
            raise ValueError(f"{name} must be an integer")
        if number < low or number > high:
            raise ValueError(f"{name} must be between {low} and {high}")
        return number

    try:
        if key == "platform":
            if value not in GAMING_HUD_PLATFORMS:
                raise ValueError("platform must be: auto, android, or pc")
            updated["platform"] = value
        elif key == "ai_frame_gen":
            updated["ai_frame_gen"] = require_bool(key)
        elif key == "dxvk_shader_cache":
            updated["pc"]["dxvk_shader_cache"] = require_bool(key)
        elif key == "compat_layer":
            if value not in GAMING_HUD_LAYERS:
                raise ValueError("compat_layer must be one of: " + ", ".join(GAMING_HUD_LAYERS))
            updated["pc"]["compat_layer"] = value
        elif key == "refresh_hz":
            updated["android"]["refresh_hz"] = require_int(key, 30, 360)
        elif key == "touch_overlay":
            updated["android"]["touch_overlay"] = require_bool(key)
        elif key == "renderer":
            if not isinstance(value, str) or not GAMING_HUD_TOKEN_RE.match(value):
                raise ValueError("renderer must be 1-40 letters, digits, dot, dash, or underscore")
            updated["android"]["renderer"] = value
        elif key == "workload_lock":
            enabled = require_bool(key)
            _gaming_hud_set_lock(enabled, updated)
            updated["workload_lock"] = WORKLOAD_FLAG.exists()
        elif key == "thermal_profile":
            if value not in GAMING_HUD_PROFILES:
                raise ValueError("thermal_profile must be one of: " + ", ".join(GAMING_HUD_PROFILES))
            updated["thermal_profile"] = value
            updated["game_mode"] = GAMING_HUD_PROFILE_MODE[value]
        elif key == "game_mode":
            mode = value.strip().lower() if isinstance(value, str) else ""
            if mode not in GAMING_HUD_GAME_MODES:
                raise ValueError("game_mode must be one of: " + ", ".join(GAMING_HUD_GAME_MODES))
            updated["game_mode"] = mode
            updated["thermal_profile"] = GAMING_HUD_MODE_PROFILE[mode]
        elif key == "active_tab":
            if value not in GAMING_HUD_ACTIVE_TABS:
                raise ValueError("active_tab must be one of: " + ", ".join(GAMING_HUD_ACTIVE_TABS))
            updated["active_tab"] = value
        else:
            raise ValueError("Unknown gaming HUD key")
    except ValueError as error:
        return None, str(error)
    updated["active_platform"] = updated["detected_platform"] if updated["platform"] == "auto" else updated["platform"]
    return updated, None


def _gaming_cli_path(name):
    for candidate in (HOME / "bin" / name, HUB_ROOT.parent / "bin" / name):
        if candidate.is_file() and os.access(candidate, os.X_OK):
            return str(candidate)
    return None


def run_gaming_cli_json(name, args, timeout=20):
    exe = _gaming_cli_path(name)
    if not exe:
        return None, f"{name} is not installed"
    try:
        proc = subprocess.run([exe, *args], capture_output=True, text=True, timeout=timeout, check=False)
    except (OSError, subprocess.SubprocessError) as error:
        return None, f"{name} failed: {error}"
    if proc.returncode != 0:
        detail = (proc.stderr or proc.stdout or "").strip().splitlines()
        message = detail[-1][:300] if detail else f"exit code {proc.returncode}"
        return None, f"{name} failed: {message}"
    try:
        data = json.loads(proc.stdout)
    except (json.JSONDecodeError, ValueError):
        return None, f"{name} returned invalid JSON"
    if not isinstance(data, dict):
        return None, f"{name} returned invalid JSON"
    return data, None


def normalize_nav_circle(raw):
    data = copy.deepcopy(raw) if isinstance(raw, dict) else {}
    for key in NAV_RUNTIME_KEYS:
        data.pop(key, None)
    data["schema"] = "overpulse-nav-circle-v1"
    data["enabled"] = bool(data.get("enabled", True))
    mode = data.get("mode", "auto")
    data["mode"] = mode if mode in VALID_NAV_MODES else "auto"
    data["bottom_scrim"] = bool(data.get("bottom_scrim", True))
    data["blur_when_idle"] = bool(data.get("blur_when_idle", True))
    data["ai_endpoint"] = "http://127.0.0.1:8081/v1"
    gestures = data.get("gestures")
    gestures = gestures if isinstance(gestures, dict) else {}
    data["gestures"] = {
        "tap": str(gestures.get("tap", DEFAULT_NAV_GESTURES["tap"]))[:160],
        "swipe_left": str(gestures.get("swipe_left", DEFAULT_NAV_GESTURES["swipe_left"]))[:160],
        "swipe_right": str(gestures.get("swipe_right", DEFAULT_NAV_GESTURES["swipe_right"]))[:160],
        "long_press": str(gestures.get("long_press", DEFAULT_NAV_GESTURES["long_press"]))[:160],
    }
    rows = data.get("rows")
    if not isinstance(rows, list) or not rows:
        data["rows"] = copy.deepcopy(DEFAULT_NAV_ROWS)
    else:
        glyphs = {row["id"]: row["glyph"] for row in DEFAULT_NAV_ROWS}
        cleaned = []
        for index, row in enumerate(rows[:12]):
            if not isinstance(row, dict):
                continue
            rid = str(row.get("id", f"row-{index + 1}"))[:60]
            cleaned.append({
                "id": rid,
                "glyph": str(row.get("glyph", glyphs.get(rid, "•")))[:8],
                "label": str(row.get("label", rid))[:80],
                "sub": str(row.get("sub", ""))[:200],
            })
        data["rows"] = cleaned or copy.deepcopy(DEFAULT_NAV_ROWS)
    return data


def read_nav_circle():
    data = None
    for path in (NAV_CIRCLE_FILE, NAV_CIRCLE_STAGE_FILE):
        if not path.exists():
            continue
        try:
            loaded = _read_json_cached(path)
        except (OSError, json.JSONDecodeError, UnicodeDecodeError):
            continue
        if isinstance(loaded, dict):
            data = loaded
            break
    if not isinstance(data, dict):
        return normalize_nav_circle(copy.deepcopy(DEFAULT_NAV_CIRCLE))
    return normalize_nav_circle(data)


def write_nav_circle(data):
    normalized = normalize_nav_circle(data)
    _atomic_write_text(NAV_CIRCLE_FILE, json.dumps(normalized, indent=2) + "\n")
    _OVERPULSE_MTIME_CACHE.pop(str(NAV_CIRCLE_FILE), None)


def collect_nav_circle_state():
    data = read_nav_circle()
    busy = guard_busy()
    data["workload_busy"] = busy
    data["guard_state"] = "BUSY" if busy else "CLEAR"
    data["effective_blur"] = bool(data["blur_when_idle"] and not busy and data["mode"] == "auto")
    return {"ok": True, **data}


def sync_nav_mode(mode):
    if mode not in VALID_NAV_MODES:
        return
    data = read_nav_circle()
    if data.get("mode") == mode:
        return
    data["mode"] = mode
    try:
        write_nav_circle(data)
    except OSError:
        pass


def collect_lockscreen_state():
    slots = read_ai_slots()
    active = slots.get("active_slot")
    slot_map = slots.get("slots") if isinstance(slots.get("slots"), dict) else {}
    active_info = slot_map.get(active) if isinstance(slot_map.get(active), dict) else {}
    modes = read_modes_config()
    mode_list = []
    for mode_id, info in (modes.get("modes") or {}).items():
        if isinstance(info, dict):
            mode_list.append({"id": mode_id, "label": info.get("label", mode_id)})
    return {
        "ok": True,
        "schema": "overpulse-lockscreen-state-v1",
        "first_boot": read_first_boot(),
        "assistant": read_lockscreen_config(),
        "slots": {
            "active_slot": active,
            "endpoint": slots.get("endpoint", "http://127.0.0.1:8081/v1"),
            "active": active_info,
            "available": sorted(slot_map.keys()),
        },
        "guard_state": "BUSY" if guard_busy() else "CLEAR",
        "llama_endpoint_ok": check_llama_endpoint(),
        "os_mode": modes.get("active_mode", "auto"),
        "modes": mode_list,
        "security": {
            "credential_unlock_required": True,
            "allow_shell_execution": False,
            "allow_secret_read": False,
            "password_storage": "never",
        },
    }


def write_modes_config(data):
    _atomic_write_text(MODES_CFG_FILE, json.dumps(data, indent=2) + "\n")
    _OVERPULSE_MTIME_CACHE.pop(str(MODES_CFG_FILE), None)


def validate_modes_update(cfg, body):
    updated = json.loads(json.dumps(cfg))
    modes = updated.get("modes") or {}
    if "active_mode" in body:
        active = body.get("active_mode")
        if not isinstance(active, str) or active not in modes:
            return None, "Invalid active_mode"
        updated["active_mode"] = active
    if "auto_rules" in body:
        rules = body.get("auto_rules")
        if not isinstance(rules, dict):
            return None, "auto_rules must be an object"
        merged_rules = dict(updated.get("auto_rules") or {})
        for key, value in rules.items():
            if key == "idle_seconds_to_relax":
                if isinstance(value, bool) or not isinstance(value, int) or not (0 <= value <= 86400):
                    return None, "Invalid idle_seconds_to_relax"
                merged_rules[key] = value
            elif key in ("on_workload_guard_busy", "on_media_playing", "on_wide_cinema_frame"):
                if not isinstance(value, str) or value not in modes:
                    return None, f"Invalid auto_rules.{key}"
                merged_rules[key] = value
            else:
                return None, f"Unknown auto_rules field: {key}"
        updated["auto_rules"] = merged_rules
    if "modes" in body:
        patches = body.get("modes")
        if not isinstance(patches, dict):
            return None, "modes must be an object"
        str_fields = {"label", "description", "accent", "animations", "pc_profile"}
        bool_fields = {"blur", "hide_chrome", "big_picture", "wide_frame", "desktop"}
        music_bool = {"enabled", "show_clock", "show_controls", "show_lyrics_slot"}
        for name, patch in patches.items():
            if name not in modes:
                return None, f"Unknown mode: {name}"
            if not isinstance(patch, dict):
                return None, f"Mode patch must be an object: {name}"
            target = modes[name]
            for field, value in patch.items():
                if field in str_fields:
                    if not isinstance(value, str):
                        return None, f"Invalid {name}.{field}"
                    target[field] = value[:300]
                elif field in bool_fields:
                    if not isinstance(value, bool):
                        return None, f"Invalid {name}.{field}"
                    target[field] = value
                elif field == "music":
                    if not isinstance(value, dict):
                        return None, f"Invalid {name}.music"
                    music = dict(target.get("music") or {})
                    for mkey, mval in value.items():
                        if mkey in music_bool:
                            if not isinstance(mval, bool):
                                return None, f"Invalid {name}.music.{mkey}"
                            music[mkey] = mval
                        elif mkey == "visualizer":
                            if not isinstance(mval, str):
                                return None, f"Invalid {name}.music.{mkey}"
                            music[mkey] = mval[:80]
                        elif mkey == "sleep_timer_minutes":
                            if isinstance(mval, bool) or not isinstance(mval, int) or not (0 <= mval <= 600):
                                return None, f"Invalid {name}.music.{mkey}"
                            music[mkey] = mval
                        elif mkey == "dim_percent":
                            if isinstance(mval, bool) or not isinstance(mval, int) or not (0 <= mval <= 100):
                                return None, f"Invalid {name}.music.{mkey}"
                            music[mkey] = mval
                        else:
                            return None, f"Unknown music field: {mkey}"
                    target["music"] = music
                else:
                    return None, f"Unknown mode field: {name}.{field}"
    if "widgets" in body:
        widgets_in = body.get("widgets")
        if not isinstance(widgets_in, list):
            return None, "widgets must be a list"
        widgets = updated.get("widgets") or []
        by_id = {w.get("id"): w for w in widgets if isinstance(w, dict) and isinstance(w.get("id"), str)}
        allowed_placements = ("home", "big-picture", "both")
        for item in widgets_in:
            if not isinstance(item, dict):
                return None, "Each widget must be an object"
            wid = item.get("id")
            if wid not in by_id:
                return None, f"Unknown widget: {wid}"
            widget = by_id[wid]
            for field, value in item.items():
                if field == "id":
                    continue
                if field == "placement":
                    if value not in allowed_placements:
                        return None, f"Invalid placement for {wid}"
                    widget[field] = value
                elif field in ("enabled", "show_controls", "show_lyrics_slot", "format_24h"):
                    if not isinstance(value, bool):
                        return None, f"Invalid {wid}.{field}"
                    widget[field] = value
                elif field == "order":
                    if isinstance(value, bool) or not isinstance(value, int):
                        return None, f"Invalid {wid}.order"
                    widget[field] = value
                elif field in ("label", "accent", "visualizer"):
                    if not isinstance(value, str):
                        return None, f"Invalid {wid}.{field}"
                    widget[field] = value[:120]
                elif field == "size":
                    if value not in ("small", "medium", "wide"):
                        return None, f"Invalid size for {wid}"
                    widget[field] = value
                else:
                    return None, f"Unknown widget field: {wid}.{field}"
        if all(isinstance(w, dict) and isinstance(w.get("order"), int) for w in widgets):
            widgets = sorted(widgets, key=lambda w: w["order"])
        updated["widgets"] = widgets
    return updated, None


def forward_chat(prompt, system_prompt):
    payload = json.dumps({
        "messages": [
            {"role": "system", "content": system_prompt or "You are a concise local AI assistant inside Overpulse OS."},
            {"role": "user", "content": prompt},
        ],
        "stream": False,
        "temperature": 0.4,
    }).encode("utf-8")
    req = urllib.request.Request(
        f"{llama_base()}/v1/chat/completions",
        data=payload,
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    with _open_url(req, timeout=CHAT_TIMEOUT) as resp:
        raw = resp.read(MAX_CHAT_REPLY_BYTES + 1)
    if len(raw) > MAX_CHAT_REPLY_BYTES:
        raise ValueError("chat reply exceeds size limit")
    data = json.loads(raw.decode("utf-8", errors="replace"))
    if not isinstance(data, dict):
        raise ValueError("invalid chat response")
    choices = data.get("choices") or []
    if choices and isinstance(choices[0], dict):
        msg = choices[0].get("message") or {}
        if isinstance(msg, dict):
            return str(msg.get("content") or "")
    return str(data.get("content") or "")


def tail_log_lines(max_lines=25):
    if not LOG_FILE.exists():
        return []
    try:
        with open(LOG_FILE, "rb") as handle:
            handle.seek(0, os.SEEK_END)
            size = handle.tell()
            handle.seek(max(0, size - 16384))
            text = handle.read().decode("utf-8", errors="replace")
    except OSError:
        return []
    return text.splitlines()[-max_lines:]


def collect_device_profile():
    mem_total_mb = 0
    mem_avail_mb = 0
    try:
        for line in Path("/proc/meminfo").read_text().splitlines():
            if line.startswith("MemTotal:"):
                mem_total_mb = int(line.split()[1]) // 1024
            elif line.startswith("MemAvailable:"):
                mem_avail_mb = int(line.split()[1]) // 1024
    except (OSError, ValueError, IndexError):
        pass
    cores = os.cpu_count() or 0
    if (mem_total_mb and mem_total_mb <= 3072) or (cores and cores <= 4):
        hint = "eco"
    elif (mem_total_mb and mem_total_mb <= 6144) or (cores and cores <= 6):
        hint = "balanced"
    elif mem_total_mb >= 8192 and cores >= 8:
        hint = "turbo"
    else:
        hint = "balanced"
    return {
        "cores": cores,
        "ram_total_mb": mem_total_mb,
        "ram_avail_mb": mem_avail_mb,
        "profile_hint": hint,
    }


def collect_decoder_capabilities():
    tools = [
        name for name in ("ffmpeg", "ffprobe", "mpv", "vlc", "gst-discoverer-1.0", "mediainfo")
        if shutil.which(name)
    ]
    codec_files = []
    codecs = []
    patterns = (
        "/vendor/etc/media_codecs*.xml",
        "/system/etc/media_codecs*.xml",
        "/product/etc/media_codecs*.xml",
        "/etc/media_codecs*.xml",
    )
    for pattern in patterns:
        for path_str in sorted(glob.glob(pattern)):
            path = Path(path_str)
            if not path.is_file():
                continue
            codec_files.append(str(path))
            try:
                text = path.read_text(errors="replace")[:262144]
            except OSError:
                continue
            for name in re.findall(r"(?:OMX|c2)\.[A-Za-z0-9_.-]+", text):
                if name not in codecs:
                    codecs.append(name)
                if len(codecs) >= 24:
                    break
            if len(codecs) >= 24:
                break
    video_devs = sorted(glob.glob("/dev/video*"))[:4]
    dri_devs = sorted(glob.glob("/dev/dri/*"))[:4]
    egl_hint = ""
    if shutil.which("getprop"):
        try:
            egl_proc = subprocess.run(
                ["getprop", "ro.hardware.egl"],
                capture_output=True, text=True, timeout=2, check=False,
            )
            egl_hint = (egl_proc.stdout or "").strip()[:80]
        except (OSError, subprocess.SubprocessError):
            egl_hint = ""
    evidence = []
    if codec_files:
        evidence.append("codec config: " + ", ".join(codec_files[:3]))
    if video_devs:
        evidence.append("video devices: " + ", ".join(video_devs))
    if dri_devs:
        evidence.append("dri devices: " + ", ".join(dri_devs))
    if egl_hint:
        evidence.append("egl: " + egl_hint)
    hardware_decode = "likely" if evidence else "unknown"
    decode_mode = "hardware-capable" if evidence else "software-fallback"
    software_tools = [
        name for name in tools
        if name in ("ffmpeg", "ffprobe", "mpv", "vlc", "gst-discoverer-1.0")
    ]
    software_fallback = (
        "available" if software_tools
        else "limited (no ffmpeg/ffprobe/mpv/vlc found)"
    )
    warnings = [
        "Hardware decode depends on vendor codecs and the app using them; Overpulse only detects available hints and does not add codecs.",
        "Software decoding uses the CPU. On older phones it can add heat and drain battery. Test short clips first and watch temperature.",
    ]
    return {
        "ok": True,
        "source": "live",
        "arch": platform.machine() or "unknown",
        "decode_mode": decode_mode,
        "npu_apu_tpu_accel": "not a feature yet",
        "hardware_decode": hardware_decode,
        "hardware_evidence": "; ".join(evidence) if evidence else "No Android media codec config, video/DRI device, or EGL hint found.",
        "software_fallback": software_fallback,
        "software_tools": tools,
        "codecs": codecs[:24],
        "warnings": warnings,
        "checked_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
    }


def _safe_decoder_input(value):
    if not isinstance(value, str):
        return None, "Input must be text"
    value = value.strip()
    if not value:
        return None, "Enter a media file path or an http(s) stream URL"
    if len(value) > 2048:
        return None, "Input is too long (maximum 2048 characters)"
    if "\x00" in value or "\n" in value or "\r" in value or re.search(r"[;&|`$<>]", value):
        return None, "Input contains unsafe characters; use a plain path or http(s) URL"
    if value.startswith(("http://", "https://")):
        parsed = urlparse(value)
        if not parsed.hostname:
            return None, "Stream URL is not valid"
        return value, None
    path = Path(value).expanduser()
    if not path.is_file():
        return None, "Local file not found: " + value
    return str(path), None


def probe_decoder(payload):
    caps = collect_decoder_capabilities()
    mode = str(payload.get("mode", "auto") or "auto").strip().lower()
    if mode not in ("auto", "hardware", "software"):
        return {"ok": False, "error": "Mode must be auto, hardware, or software", "capabilities": caps}
    clean, error = _safe_decoder_input(payload.get("input", ""))
    if error:
        return {"ok": False, "error": error, "capabilities": caps}
    kind = "stream" if clean.startswith(("http://", "https://")) else "file"
    warnings = list(caps["warnings"])
    if mode == "software" or caps["hardware_decode"] != "likely" or not caps["software_fallback"].startswith("available"):
        warnings.append("Software fallback may be used. On older phones, CPU decoding can increase heat and battery drain.")
    result = {
        "ok": True,
        "action": "probe",
        "input_kind": kind,
        "mode": mode,
        "capabilities": caps,
        "warnings": warnings,
    }
    ffprobe = shutil.which("ffprobe")
    if not ffprobe:
        result["probe_available"] = False
        result["note"] = "ffprobe is not installed. Capability report only; no media was opened."
        return result
    args = [
        ffprobe, "-v", "error",
        "-show_entries", "format=format_name,duration,bit_rate:stream=index,codec_type,codec_name,width,height,r_frame_rate",
        "-of", "json", clean,
    ]
    try:
        proc = subprocess.run(args, capture_output=True, text=True, timeout=DECODER_TIMEOUT, check=False)
    except subprocess.TimeoutExpired:
        return {"ok": False, "error": f"Decode probe timed out after {DECODER_TIMEOUT}s", "capabilities": caps}
    except OSError as error:
        return {"ok": False, "error": f"Could not run ffprobe: {error}", "capabilities": caps}
    if proc.returncode != 0:
        lines = (proc.stderr or "").strip().splitlines()
        return {"ok": False, "error": (lines[-1] if lines else "ffprobe failed")[:300], "capabilities": caps}
    try:
        parsed = json.loads(proc.stdout or "{}")
    except json.JSONDecodeError:
        parsed = {"raw": (proc.stdout or "")[:1000]}
    result["probe_available"] = True
    result["probe"] = parsed
    return result


def find_games_scanner():
    candidates = []
    override = os.environ.get("OVERPULSE_HUB_SCAN", "").strip()
    if override:
        candidates.append(Path(override))
    candidates.extend([
        HUB_ROOT.parent / "bin" / "overpulse-hub-scan",
        HUB_ROOT.parent.parent / "bin" / "overpulse-hub-scan",
        HUB_ROOT.parent / "overpulse-hub-scan",
        Path.home() / "bin" / "overpulse-hub-scan",
        Path("/opt/overpulse-os/overpulse-hub-scan"),
    ])
    found = shutil.which("overpulse-hub-scan")
    if found:
        candidates.append(Path(found))
    for candidate in candidates:
        try:
            if candidate.is_file():
                return candidate
        except OSError:
            continue
    return None


def _read_games_catalog():
    if not GAME_CATALOG_FILE.is_file():
        return None
    try:
        data = _read_json_cached(GAME_CATALOG_FILE)
    except (OSError, json.JSONDecodeError, UnicodeDecodeError):
        return None
    if not isinstance(data, dict) or not isinstance(data.get("games"), list):
        return None
    return data


def collect_games_catalog():
    data = _read_games_catalog()
    if data is None:
        return {
            "ok": True,
            "source": "empty",
            "catalog_path": str(GAME_CATALOG_FILE),
            "pc_runner_ready": False,
            "games": [],
            "note": "No game catalog yet. Run a scan to index Android and PC games.",
        }
    return {
        "ok": True,
        "source": "cache",
        "catalog_path": str(GAME_CATALOG_FILE),
        "pc_runner_ready": bool(data.get("pc_runner_ready", False)),
        "games": data.get("games", []),
    }


def scan_games_catalog():
    scanner = find_games_scanner()
    if scanner is None:
        return {
            "ok": False,
            "error": "Game scanner not found. Install bin/overpulse-hub-scan or set OVERPULSE_HUB_SCAN.",
        }
    env = os.environ.copy()
    env.setdefault("OVERPULSE_STATE_DIR", str(STATE_DIR))
    env.setdefault("OVERPULSE_CATALOG", str(GAME_CATALOG_FILE))
    try:
        proc = subprocess.run(
            ["sh", str(scanner)],
            capture_output=True, text=True, timeout=GAMES_SCAN_TIMEOUT,
            check=False, env=env,
        )
    except subprocess.TimeoutExpired:
        return {"ok": False, "error": f"Game scan timed out after {GAMES_SCAN_TIMEOUT}s"}
    except OSError as error:
        return {"ok": False, "error": f"Could not run game scanner: {error}"}
    if proc.returncode != 0:
        lines = (proc.stderr or proc.stdout or "").strip().splitlines()
        return {"ok": False, "error": (lines[-1] if lines else "Game scan failed")[:300]}
    data = _read_games_catalog()
    if data is None:
        return {"ok": False, "error": "Game scanner did not write a valid catalog"}
    result = {
        "ok": True,
        "source": "scan",
        "catalog_path": str(GAME_CATALOG_FILE),
        "pc_runner_ready": bool(data.get("pc_runner_ready", False)),
        "games": data.get("games", []),
        "scanned_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
    }
    return result


def collect_telemetry():
    thermals = []
    for zone in sorted(glob.glob("/sys/class/thermal/thermal_zone*/temp")):
        try:
            raw = Path(zone).read_text().strip()
            val = int(raw)
            temp_c = round(val / 1000.0, 1) if val > 200 else float(val)
            zdir = Path(zone).parent
            ztype = (zdir / "type").read_text().strip() if (zdir / "type").exists() else zdir.name
            thermals.append({"zone": zdir.name, "type": ztype, "temp_c": temp_c})
        except (OSError, ValueError):
            continue

    gguf_models = (
        sorted(p.name for p in MODEL_DIR.glob("*.gguf") if p.is_file())
        if MODEL_DIR.exists()
        else []
    )
    llama_pid = read_llama_pid()
    endpoint_ok = check_llama_endpoint()

    return {
        "os_target": "android-arm64+pc-compat",
        "guard_state": "BUSY" if guard_busy() else "CLEAR",
        "thermals": thermals[:6],
        "gguf_models": gguf_models,
        "boot_hub_enabled": BOOT_FLAG.exists(),
        "llama_running": llama_pid is not None or endpoint_ok,
        "llama_pid": llama_pid,
        "llama_endpoint_ok": endpoint_ok,
        "pc_compat": read_pc_config(),
        "layout": read_layout_config(),
        "os_mode": read_modes_config().get("active_mode", "auto"),
        "workload_guard": "BUSY" if guard_busy() else "CLEAR",
        "recent_logs": tail_log_lines(25),
        "device": collect_device_profile(),
    }


DESKTOP_APP_NAMES = ("web", "files", "pc", "gaming", "terminal", "vm", "store", "settings", "trash", "power")
DESKTOP_TOGGLE_KEYS = ("wifi", "bluetooth", "gaming_hud", "audio")
DEFAULT_DESKTOP_WINDOWS = {
    "web": {"x": 40, "y": 72, "w": 520, "h": 380, "open": False, "minimized": False},
    "files": {"x": 90, "y": 96, "w": 460, "h": 340, "open": False, "minimized": False},
    "pc": {"x": 140, "y": 120, "w": 480, "h": 360, "open": False, "minimized": False},
    "gaming": {"x": 190, "y": 144, "w": 460, "h": 320, "open": False, "minimized": False},
    "terminal": {"x": 170, "y": 100, "w": 560, "h": 360, "open": False, "minimized": False},
    "vm": {"x": 110, "y": 90, "w": 520, "h": 380, "open": False, "minimized": False},
    "store": {"x": 150, "y": 110, "w": 520, "h": 380, "open": False, "minimized": False},
    "settings": {"x": 120, "y": 88, "w": 480, "h": 400, "open": False, "minimized": False},
    "trash": {"x": 160, "y": 140, "w": 400, "h": 300, "open": False, "minimized": False},
    "power": {"x": 240, "y": 220, "w": 360, "h": 260, "open": False, "minimized": False},
}
DEFAULT_DESKTOP_CONFIG = {
    "schema": "overpulse-desktop-v1",
    "mode": "desktop",
    "wallpaper": "cyberpunk-tokyo",
    "controls": {
        "volume": 70,
        "brightness": 80,
        "display_hz": 120,
        "dolby": "Cinema",
        "ultron_ai": True,
        "workload_profile": "Clear",
    },
    "toggles": {"wifi": True, "bluetooth": True, "gaming_hud": False, "audio": True},
    "notifications": [
        {"id": "pc-compat", "group": "System", "glyph": "PC", "title": "PC Compatibility", "body": "FEX-Emu, Box64, Proton and DInput bridge active.", "tone": "cyan"},
        {"id": "adreno-vulkan", "group": "Linux Bridge", "glyph": "VK", "title": "Adreno / Vulkan Linux Bridge", "body": "Adreno Vulkan bridge active for Linux and VM containers.", "tone": "lavender"},
        {"id": "calendar", "group": "Schedule", "glyph": "CAL", "title": "Calendar", "body": "Upcoming: Team Standup at 10:30 and Game Night at 20:00.", "tone": "amber"},
    ],
    "schedule": [
        {"id": "morning", "time": "07:30", "label": "Morning Relax", "mode": "relax", "enabled": True},
        {"id": "work", "time": "09:00", "label": "Focus Work", "mode": "auto", "enabled": True},
        {"id": "standup", "time": "10:30", "label": "Team Standup", "mode": "auto", "enabled": True},
        {"id": "game", "time": "18:00", "label": "Gaming Session", "mode": "gaming", "enabled": True},
        {"id": "gamenight", "time": "20:00", "label": "Game Night", "mode": "gaming", "enabled": True},
        {"id": "night", "time": "23:00", "label": "Night Relax", "mode": "relax", "enabled": False},
    ],
    "windows": json.loads(json.dumps(DEFAULT_DESKTOP_WINDOWS)),
    "trash": [],
}


def _desktop_text(value, limit, default=""):
    if not isinstance(value, str):
        return default
    return value.strip()[:limit]


def _normalize_desktop_item(item, index):
    if not isinstance(item, dict):
        return None
    tone = _desktop_text(item.get("tone"), 20, "cyan")
    if tone not in ("cyan", "lavender", "amber", "red"):
        tone = "cyan"
    glyph = _desktop_text(item.get("glyph"), 8, "OP") or "OP"
    return {
        "id": _desktop_text(item.get("id"), 60) or f"item-{index}",
        "group": _desktop_text(item.get("group"), 40, "Alert") or "Alert",
        "glyph": glyph,
        "title": _desktop_text(item.get("title"), 120, "Alert") or "Alert",
        "body": _desktop_text(item.get("body"), 400),
        "tone": tone,
    }


def _normalize_desktop_window(raw, default):
    out = dict(default)
    if not isinstance(raw, dict):
        return out
    for key in ("x", "y"):
        value = raw.get(key)
        if isinstance(value, (int, float)) and not isinstance(value, bool):
            out[key] = max(0, min(4000, int(value)))
    for key, low, high in (("w", 280, 1600), ("h", 180, 1200)):
        value = raw.get(key)
        if isinstance(value, (int, float)) and not isinstance(value, bool):
            out[key] = max(low, min(high, int(value)))
    for key in ("open", "minimized"):
        if isinstance(raw.get(key), bool):
            out[key] = raw[key]
    if not out["open"]:
        out["minimized"] = False
    return out


def normalize_desktop_config(raw):
    data = copy.deepcopy(raw) if isinstance(raw, dict) else {}
    out = copy.deepcopy(DEFAULT_DESKTOP_CONFIG)
    out["schema"] = "overpulse-desktop-v1"
    out["mode"] = "desktop"
    wallpaper = _desktop_text(data.get("wallpaper"), 60)
    if wallpaper in ("cyberpunk-tokyo", "rgb-galaxy", "midnight-holo", "pearl-clay", "slate-aurora"):
        out["wallpaper"] = wallpaper
    raw_controls = data.get("controls") if isinstance(data.get("controls"), dict) else {}
    controls = out["controls"]
    for key in ("volume", "brightness"):
        value = raw_controls.get(key)
        if isinstance(value, (int, float)) and not isinstance(value, bool):
            controls[key] = max(0, min(100, int(value)))
    hz = raw_controls.get("display_hz")
    if isinstance(hz, (int, float)) and not isinstance(hz, bool) and int(hz) in (60, 90, 120, 144):
        controls["display_hz"] = int(hz)
    dolby = _desktop_text(raw_controls.get("dolby"), 20, controls["dolby"])
    if dolby in ("Cinema", "Music", "Game", "Off"):
        controls["dolby"] = dolby
    if isinstance(raw_controls.get("ultron_ai"), bool):
        controls["ultron_ai"] = raw_controls["ultron_ai"]
    workload_profile = _desktop_text(raw_controls.get("workload_profile"), 20, controls["workload_profile"])
    if workload_profile in ("Clear", "Balanced"):
        controls["workload_profile"] = workload_profile
    raw_toggles = data.get("toggles") if isinstance(data.get("toggles"), dict) else {}
    for key in DESKTOP_TOGGLE_KEYS:
        if isinstance(raw_toggles.get(key), bool):
            out["toggles"][key] = raw_toggles[key]
    if isinstance(data.get("notifications"), list):
        cleaned, seen = [], set()
        for index, item in enumerate(data["notifications"][:20]):
            norm = _normalize_desktop_item(item, index)
            if norm and norm["id"] not in seen:
                seen.add(norm["id"])
                cleaned.append(norm)
        out["notifications"] = cleaned
    if isinstance(data.get("schedule"), list):
        cleaned, seen = [], set()
        for index, item in enumerate(data["schedule"][:12]):
            if not isinstance(item, dict):
                continue
            sid = _desktop_text(item.get("id"), 60) or f"slot-{index}"
            if sid in seen:
                continue
            seen.add(sid)
            time_text = _desktop_text(item.get("time"), 5, "09:00")
            if not re.fullmatch(r"\d{2}:\d{2}", time_text):
                time_text = "09:00"
            else:
                hour, minute = map(int, time_text.split(":"))
                if hour > 23 or minute > 59:
                    time_text = "09:00"
            cleaned.append({
                "id": sid,
                "time": time_text,
                "label": _desktop_text(item.get("label"), 80, sid) or sid,
                "mode": _desktop_text(item.get("mode"), 40, "auto") or "auto",
                "enabled": bool(item.get("enabled", True)),
            })
        out["schedule"] = cleaned
    raw_windows = data.get("windows") if isinstance(data.get("windows"), dict) else {}
    out["windows"] = {
        app: _normalize_desktop_window(raw_windows.get(app), DEFAULT_DESKTOP_WINDOWS[app])
        for app in DESKTOP_APP_NAMES
    }
    raw_trash = data.get("trash") if isinstance(data.get("trash"), list) else []
    trash, seen = [], set()
    for index, item in enumerate(raw_trash[:20]):
        norm = _normalize_desktop_item(item, index)
        if norm and norm["id"] not in seen:
            seen.add(norm["id"])
            trash.append(norm)
    out["trash"] = trash
    return out


def read_desktop_config():
    raw = None
    for path in (DESKTOP_CFG_FILE, DESKTOP_STAGE_FILE):
        if not path.exists():
            continue
        try:
            loaded = _read_json_cached(path)
        except (OSError, json.JSONDecodeError, UnicodeDecodeError):
            continue
        if isinstance(loaded, dict):
            raw = loaded
            break
    return normalize_desktop_config(raw or {})


def write_desktop_config(data):
    saved = normalize_desktop_config(data)
    _atomic_write_text(DESKTOP_CFG_FILE, json.dumps(saved, indent=2) + "\n")
    _OVERPULSE_MTIME_CACHE.pop(str(DESKTOP_CFG_FILE), None)
    return saved


def apply_desktop_update(cfg, body):
    updated = copy.deepcopy(cfg)
    allowed = {"action", "wallpaper", "controls", "toggles", "dismiss_notification", "schedule", "window", "clear_trash"}
    unknown = sorted(set(body.keys()) - allowed)
    if unknown:
        return None, f"Unknown desktop field: {unknown[0]}"
    if "action" in body:
        action = body.get("action")
        if action == "reset":
            return normalize_desktop_config({}), None
        if action == "reset_notifications":
            updated["notifications"] = copy.deepcopy(DEFAULT_DESKTOP_CONFIG["notifications"])
            return normalize_desktop_config(updated), None
        if action == "clear_trash":
            updated["trash"] = []
            return normalize_desktop_config(updated), None
        return None, "Unknown desktop action"
    if "clear_trash" in body:
        if not isinstance(body.get("clear_trash"), bool):
            return None, "clear_trash must be true or false"
        if body.get("clear_trash"):
            updated["trash"] = []
    if "wallpaper" in body:
        wallpaper = body.get("wallpaper")
        if not isinstance(wallpaper, str) or wallpaper not in ("cyberpunk-tokyo", "rgb-galaxy", "midnight-holo", "pearl-clay", "slate-aurora"):
            return None, "Invalid desktop wallpaper"
        updated["wallpaper"] = wallpaper
    if "controls" in body:
        controls = body.get("controls")
        if not isinstance(controls, dict):
            return None, "controls must be an object"
        allowed_controls = {"volume", "brightness", "display_hz", "dolby", "ultron_ai", "workload_profile"}
        unknown_controls = sorted(set(controls.keys()) - allowed_controls)
        if unknown_controls:
            return None, f"Unknown desktop control: {unknown_controls[0]}"
        for key in ("volume", "brightness"):
            if key in controls:
                value = controls.get(key)
                if isinstance(value, bool) or not isinstance(value, (int, float)):
                    return None, f"Control {key} must be a number"
                if value < 0 or value > 100:
                    return None, f"Control {key} must be between 0 and 100"
                updated["controls"][key] = int(value)
        if "display_hz" in controls:
            hz = controls.get("display_hz")
            if isinstance(hz, bool) or not isinstance(hz, (int, float)) or int(hz) not in (60, 90, 120, 144):
                return None, "display_hz must be 60, 90, 120, or 144"
            updated["controls"]["display_hz"] = int(hz)
        if "dolby" in controls:
            dolby = controls.get("dolby")
            if not isinstance(dolby, str) or dolby not in ("Cinema", "Music", "Game", "Off"):
                return None, "dolby must be Cinema, Music, Game, or Off"
            updated["controls"]["dolby"] = dolby
        if "ultron_ai" in controls:
            if not isinstance(controls.get("ultron_ai"), bool):
                return None, "ultron_ai must be true or false"
            updated["controls"]["ultron_ai"] = controls["ultron_ai"]
        if "workload_profile" in controls:
            workload_profile = controls.get("workload_profile")
            if workload_profile not in ("Clear", "Balanced"):
                return None, "workload_profile must be Clear or Balanced"
            updated["controls"]["workload_profile"] = workload_profile
    if "toggles" in body:
        toggles = body.get("toggles")
        if not isinstance(toggles, dict):
            return None, "toggles must be an object"
        for key, value in toggles.items():
            if key not in DESKTOP_TOGGLE_KEYS:
                return None, f"Unknown desktop toggle: {key}"
            if not isinstance(value, bool):
                return None, f"Toggle {key} must be true or false"
            updated["toggles"][key] = value
    if "dismiss_notification" in body:
        nid = body.get("dismiss_notification")
        if not isinstance(nid, str) or not nid or len(nid) > 60:
            return None, "Invalid notification id"
        found = next((item for item in updated.get("notifications", []) if item.get("id") == nid), None)
        if found is None:
            return None, "Unknown notification"
        updated["notifications"] = [item for item in updated.get("notifications", []) if item.get("id") != nid]
        updated["trash"] = ([found] + list(updated.get("trash", [])))[:20]
    if "schedule" in body:
        patches = body.get("schedule")
        if not isinstance(patches, list):
            return None, "schedule must be a list"
        by_id = {item.get("id"): item for item in updated.get("schedule", []) if isinstance(item, dict)}
        for patch in patches:
            if not isinstance(patch, dict):
                return None, "Each schedule patch must be an object"
            if set(patch.keys()) - {"id", "enabled"}:
                return None, "Unknown schedule field"
            sid = patch.get("id")
            if not isinstance(sid, str) or sid not in by_id:
                return None, "Unknown schedule id"
            enabled = patch.get("enabled")
            if not isinstance(enabled, bool):
                return None, "Schedule enabled must be true or false"
            by_id[sid]["enabled"] = enabled
    if "window" in body:
        win = body.get("window")
        if not isinstance(win, dict):
            return None, "window must be an object"
        if set(win.keys()) - {"app", "x", "y", "w", "h", "open", "minimized"}:
            return None, "Unknown window field"
        app = win.get("app")
        if app not in DESKTOP_APP_NAMES:
            return None, "Unknown desktop app"
        current = dict(updated["windows"][app])
        for key in ("x", "y"):
            if key in win:
                value = win.get(key)
                if isinstance(value, bool) or not isinstance(value, (int, float)):
                    return None, f"Window {key} must be a number"
                current[key] = max(0, min(4000, int(value)))
        for key, low, high in (("w", 280, 1600), ("h", 180, 1200)):
            if key in win:
                value = win.get(key)
                if isinstance(value, bool) or not isinstance(value, (int, float)):
                    return None, f"Window {key} must be a number"
                current[key] = max(low, min(high, int(value)))
        for key in ("open", "minimized"):
            if key in win:
                value = win.get(key)
                if not isinstance(value, bool):
                    return None, f"Window {key} must be true or false"
                current[key] = value
        if not current.get("open"):
            current["minimized"] = False
        updated["windows"][app] = current
    return normalize_desktop_config(updated), None


def collect_desktop_places():
    specs = (
        ("home", "Home", HOME),
        ("config", "Config", CFG_DIR),
        ("stage", "Stage", HOME / "overpulse-os-stage"),
        ("releases", "Releases", HOME / "overpulse-releases"),
        ("models", "Models", MODEL_DIR),
    )
    places = []
    for pid, label, path in specs:
        entry = {"id": pid, "label": label, "path": str(path), "exists": False, "count": 0, "entries": []}
        if path.is_dir():
            entry["exists"] = True
            names = []
            try:
                for child in sorted(path.iterdir(), key=lambda p: p.name):
                    if child.name.startswith("."):
                        continue
                    if len(names) < 40:
                        names.append(child.name)
                entry["count"] = len(names)
                entry["entries"] = names[:6]
            except OSError:
                pass
        places.append(entry)
    return places


def collect_desktop_state():
    cfg = read_desktop_config()
    modes = read_modes_config()
    return {
        "ok": True,
        "schema": "overpulse-desktop-state-v1",
        "config": cfg,
        "runtime": {
            "active_mode": modes.get("active_mode", "auto"),
            "workload_guard": "BUSY" if guard_busy() else "CLEAR",
            "pc_compat": read_pc_config(),
            "llama_running": read_llama_pid() is not None,
        },
        "places": collect_desktop_places(),
    }


class OverpulseHandler(http.server.BaseHTTPRequestHandler):
    def _send_json(self, code, data, head_only=False):
        payload = json.dumps(data).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        if not head_only:
            self.wfile.write(payload)

    def _serve_index(self, head_only=False):
        try:
            payload = (HUB_ROOT / "index.html").read_bytes()
        except OSError:
            self._send_json(500, {"ok": False, "error": "Hub UI index.html is missing"}, head_only=head_only)
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        if not head_only:
            self.wfile.write(payload)

    def do_GET(self):
        parsed = urlparse(self.path)
        if parsed.path == "/api/lockscreen":
            self._send_json(200, collect_lockscreen_state())
            return

        if parsed.path in ("/api/mood-lockscreen", "/api/mood-lock"):
            self._send_json(200, collect_mood_lock_state())
            return

        if parsed.path == "/api/ultron":
            self._send_json(200, collect_command_center_state())
            return

        if parsed.path == "/api/nav-circle":
            self._send_json(200, collect_nav_circle_state())
            return

        if parsed.path == "/api/gaming-hud":
            self._send_json(200, collect_gaming_hud_state())
            return

        if parsed.path == "/api/desktop":
            self._send_json(200, collect_desktop_state())
            return

        if parsed.path == "/api/pc/config":
            self._send_json(200, {"ok": True, "pc_compat": read_pc_config(), "manifest": read_pc_manifest()})
            return

        if parsed.path == "/api/status":
            self._send_json(200, collect_telemetry())
            return

        if parsed.path == "/api/decoder":
            self._send_json(200, collect_decoder_capabilities())
            return

        if parsed.path == "/api/games":
            self._send_json(200, collect_games_catalog())
            return

        if parsed.path == "/api/layout":
            self._send_json(200, {"ok": True, "layout": read_layout_config()})
            return

        if parsed.path == "/api/bg-ai":
            bg = read_bg_ai_config()
            roles = bg.get("roles") if isinstance(bg.get("roles"), list) else []
            self._send_json(200, {
                "ok": True,
                "schema": bg.get("schema", "overpulse-bg-ai-roles-v1"),
                "shared_endpoint": bg.get("shared_endpoint", "http://127.0.0.1:8081/v1"),
                "roles": roles,
                "guard_state": "BUSY" if WORKLOAD_FLAG.exists() else "CLEAR",
            })
            return

        if parsed.path == "/api/modes/config":
            self._send_json(200, read_modes_config())
            return

        if parsed.path == "/api/logs/stream":
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream; charset=utf-8")
            self.send_header("Cache-Control", "no-cache")
            self.send_header("Connection", "keep-alive")
            self.end_headers()

            last_snapshot = None
            start_ts = time.monotonic()
            try:
                while time.monotonic() - start_ts < 120:
                    lines = tail_log_lines(25)
                    snap = "\n".join(lines)
                    if snap != last_snapshot:
                        last_snapshot = snap
                        event = f"data: {json.dumps({'lines': lines})}\n\n".encode("utf-8")
                        self.wfile.write(event)
                    else:
                        self.wfile.write(b": keepalive\n\n")
                    self.wfile.flush()
                    time.sleep(1.5)
            except (BrokenPipeError, ConnectionResetError, OSError):
                pass
            return

        if parsed.path in ("/", "/index.html"):
            self._serve_index()
            return
        self._send_json(404, {"ok": False, "error": "Not found"})

    def do_HEAD(self):
        parsed = urlparse(self.path)
        if parsed.path in ("/", "/index.html"):
            self._serve_index(head_only=True)
            return
        self._send_json(404, {"ok": False, "error": "Not found"}, head_only=True)

    def do_POST(self):
        parsed = urlparse(self.path)
        try:
            length = int(self.headers.get("Content-Length", "0") or "0")
        except ValueError:
            length = -1
        if length < 0 or length > MAX_BODY:
            self._send_json(413, {"ok": False, "error": "Request body too large"})
            return
        raw_body = self.rfile.read(length) if length > 0 else b"{}"
        try:
            body = json.loads(raw_body.decode("utf-8") or "{}")
            if not isinstance(body, dict):
                raise ValueError
        except (json.JSONDecodeError, UnicodeDecodeError, ValueError):
            self._send_json(400, {"ok": False, "error": "Invalid JSON body"})
            return

        if parsed.path in ("/api/mood-lockscreen", "/api/mood-lock", "/api/mood-lock/drawer"):
            action = "set-state" if parsed.path == "/api/mood-lock/drawer" else str(body.get("action", "status") or "status").lower()
            data = read_mood_lock()
            try:
                data = mood_state.apply_action(data, action, body)
            except mood_state.MoodStateError as error:
                self._send_json(400, {"ok": False, "error": str(error)})
                return
            try:
                write_mood_lock(data)
            except OSError as error:
                self._send_json(500, {"ok": False, "error": f"Could not save mood lock state: {error}"})
                return
            self._send_json(200, collect_mood_lock_state())
            return

        if parsed.path == "/api/gaming-hud":
            updated, error = apply_gaming_hud_update(read_gaming_hud(), body)
            if error:
                self._send_json(400, {"ok": False, "error": error})
                return
            persisted = {key: value for key, value in updated.items() if key != "active_platform"}
            try:
                write_gaming_hud(persisted)
            except OSError as error:
                self._send_json(500, {"ok": False, "error": f"Could not save gaming HUD state: {error}"})
                return
            self._send_json(200, collect_gaming_hud_state())
            return

        if parsed.path == "/api/ultron/advise":
            game = body.get("game", "current game")
            if not isinstance(game, str):
                self._send_json(400, {"ok": False, "error": "game must be a string"})
                return
            game = " ".join(game.split())[:120] or "current game"
            data, error = run_gaming_cli_json("overpulse-ultron-advisor", [game], timeout=20)
            if error:
                self._send_json(502, {"ok": False, "error": error})
                return
            self._send_json(200, data)
            return

        if parsed.path == "/api/ultron/ask":
            question = body.get("question", "")
            if not isinstance(question, str) or not question.strip():
                self._send_json(400, {"ok": False, "error": "question is required"})
                return
            question = " ".join(question.split())
            if len(question) > 2000:
                self._send_json(400, {"ok": False, "error": "question is too long"})
                return
            data, error = run_gaming_cli_json("overpulse-ultron-ask", [question], timeout=25)
            if error:
                self._send_json(502, {"ok": False, "error": error})
                return
            if data.get("ok") is False:
                self._send_json(503, data)
                return
            self._send_json(200, data)
            return

        if parsed.path == "/api/nav-circle":
            action = str(body.get("action", "status") or "status").lower()
            data = read_nav_circle()
            if action == "enable":
                data["enabled"] = True
            elif action == "disable":
                data["enabled"] = False
            elif action == "toggle":
                data["enabled"] = not data["enabled"]
            elif action == "mode":
                mode = body.get("mode")
                if mode not in VALID_NAV_MODES:
                    self._send_json(400, {"ok": False, "error": "mode must be one of: " + ", ".join(VALID_NAV_MODES)})
                    return
                data["mode"] = mode
            elif action == "set":
                incoming = body.get("config") if isinstance(body.get("config"), dict) else body
                if "enabled" in incoming:
                    data["enabled"] = bool(incoming.get("enabled"))
                if "mode" in incoming:
                    if incoming.get("mode") not in VALID_NAV_MODES:
                        self._send_json(400, {"ok": False, "error": "mode must be one of: " + ", ".join(VALID_NAV_MODES)})
                        return
                    data["mode"] = incoming.get("mode")
                if "bottom_scrim" in incoming:
                    data["bottom_scrim"] = bool(incoming.get("bottom_scrim"))
                if "blur_when_idle" in incoming:
                    data["blur_when_idle"] = bool(incoming.get("blur_when_idle"))
                if "gestures" in incoming:
                    if not isinstance(incoming.get("gestures"), dict):
                        self._send_json(400, {"ok": False, "error": "gestures must be an object"})
                        return
                    gestures = dict(data.get("gestures") or {})
                    for key in ("tap", "swipe_left", "swipe_right", "long_press"):
                        if key in incoming["gestures"]:
                            gestures[key] = str(incoming["gestures"][key])[:160]
                    data["gestures"] = gestures
                if "rows" in incoming:
                    if not isinstance(incoming.get("rows"), list) or not incoming.get("rows"):
                        self._send_json(400, {"ok": False, "error": "rows must be a non-empty list"})
                        return
                    data["rows"] = incoming["rows"]
            elif action != "status":
                self._send_json(400, {"ok": False, "error": "Unknown nav circle action"})
                return
            try:
                if action != "status":
                    write_nav_circle(data)
            except OSError as error:
                self._send_json(500, {"ok": False, "error": f"Could not save nav circle state: {error}"})
                return
            self._send_json(200, collect_nav_circle_state())
            return

        if parsed.path == "/api/first-boot":
            if any(("pass" in key.lower() or "secret" in key.lower()) for key in body):
                self._send_json(400, {"ok": False, "error": "Passwords are not accepted by the Hub API; use the OS keyguard."})
                return
            completed = body.get("completed")
            if not isinstance(completed, bool):
                self._send_json(400, {"ok": False, "error": "completed must be true or false"})
                return
            account = body.get("account", "")
            if not isinstance(account, str) or len(account) > 120:
                self._send_json(400, {"ok": False, "error": "Invalid account label"})
                return
            updated = read_first_boot()
            updated["completed"] = completed
            if account.strip():
                updated["account"] = account.strip()[:120]
            updated["updated_at"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
            try:
                write_first_boot(updated)
            except OSError as error:
                self._send_json(500, {"ok": False, "error": f"Could not save first-boot state: {error}"})
                return
            self._send_json(200, {"ok": True, "first_boot": updated, "lockscreen": collect_lockscreen_state()})
            return

        if parsed.path == "/api/control":
            action = body.get("action", "")
            if action == "toggle_boot_hub":
                if BOOT_FLAG.exists():
                    BOOT_FLAG.unlink(missing_ok=True)
                else:
                    BOOT_FLAG.parent.mkdir(parents=True, exist_ok=True)
                    BOOT_FLAG.touch()
            elif action == "toggle_guard":
                STATE_DIR.mkdir(parents=True, exist_ok=True)
                if WORKLOAD_FLAG.exists():
                    WORKLOAD_FLAG.unlink(missing_ok=True)
                else:
                    WORKLOAD_FLAG.write_text("hub-ui-manual\n")
            else:
                self._send_json(400, {"ok": False, "error": "Unknown control action"})
                return
            self._send_json(200, collect_telemetry())
            return

        if parsed.path == "/api/decoder":
            action = str(body.get("action", "inspect") or "inspect").lower()
            if action in ("inspect", "caps", "status"):
                self._send_json(200, collect_decoder_capabilities())
            elif action == "probe":
                result = probe_decoder(body)
                self._send_json(200 if result.get("ok") else 400, result)
            else:
                self._send_json(400, {"ok": False, "error": "Unknown decoder action"})
            return

        if parsed.path == "/api/games":
            action = str(body.get("action", "scan") or "scan").lower()
            if action == "scan":
                result = scan_games_catalog()
            elif action in ("status", "list"):
                result = collect_games_catalog()
            else:
                self._send_json(400, {"ok": False, "error": "Unknown games action"})
                return
            self._send_json(200 if result.get("ok") else 500, result)
            return

        if parsed.path == "/api/desktop":
            updated, error = apply_desktop_update(read_desktop_config(), body)
            if error:
                self._send_json(400, {"ok": False, "error": error})
                return
            try:
                saved = write_desktop_config(updated)
            except OSError as error:
                self._send_json(500, {"ok": False, "error": f"Could not save desktop config: {error}"})
                return
            self._send_json(200, {"ok": True, "config": saved, "desktop": saved})
            return

        if parsed.path == "/api/pc/config":
            cfg = read_pc_config()
            allowed = {
                "backend": ("fex-arm64ec", "box64"),
                "profile": ("eco", "balanced", "performance"),
                "driver": ("turnip-vulkan", "system-vulkan", "wined3d-gl"),
            }
            for key, values in allowed.items():
                if key not in body:
                    continue
                value = body.get(key)
                if value not in values:
                    self._send_json(400, {"ok": False, "error": f"Invalid {key}"})
                    return
                cfg[key] = value
            try:
                write_pc_config(cfg)
            except OSError as error:
                self._send_json(500, {"ok": False, "error": f"Could not save PC config: {error}"})
                return
            self._send_json(200, {"ok": True, "pc_compat": cfg})
            return

        if parsed.path == "/api/layout":
            mode = body.get("mode")
            if mode not in LAYOUT_MODES:
                self._send_json(400, {"ok": False, "error": "Invalid layout mode"})
                return
            try:
                write_layout_config(mode)
            except OSError as error:
                self._send_json(500, {"ok": False, "error": f"Could not save layout config: {error}"})
                return
            self._send_json(200, {"ok": True, "layout": read_layout_config()})
            return

        if parsed.path == "/api/mode":
            active = body.get("active_mode", body.get("mode"))
            cfg = read_modes_config()
            if not isinstance(active, str) or active not in cfg.get("modes", {}):
                self._send_json(400, {"ok": False, "error": "Invalid active_mode"})
                return
            cfg["active_mode"] = active
            try:
                write_modes_config(cfg)
            except OSError as error:
                self._send_json(500, {"ok": False, "error": f"Could not save modes config: {error}"})
                return
            sync_nav_mode(active)
            self._send_json(200, {"ok": True, "active_mode": active, "os_mode": active, "config": cfg})
            return

        if parsed.path == "/api/modes/config":
            updated, error = validate_modes_update(read_modes_config(), body)
            if error:
                self._send_json(400, {"ok": False, "error": error})
                return
            try:
                write_modes_config(updated)
            except OSError as error:
                self._send_json(500, {"ok": False, "error": f"Could not save modes config: {error}"})
                return
            sync_nav_mode(updated.get("active_mode", "auto"))
            self._send_json(200, {"ok": True, "active_mode": updated.get("active_mode", "auto"), "os_mode": updated.get("active_mode", "auto"), "config": updated})
            return

        if parsed.path == "/api/llm":
            action = body.get("action", "")
            model_name = os.path.basename(str(body.get("model", "") or ""))
            if action == "start":
                if not model_name or not (MODEL_DIR / model_name).is_file():
                    self._send_json(400, {"ok": False, "error": "Select a valid .gguf model in ~/.local/share/aicore"})
                    return
                if shutil.which("llama-server") is None:
                    self._send_json(400, {"ok": False, "error": "llama-server binary not found in PATH"})
                    return
                with _LLAMA_LOCK:
                    if read_llama_pid() is not None:
                        self._send_json(409, {"ok": False, "error": "llama-server is already running", "telemetry": collect_telemetry()})
                        return
                    cfg = read_llama_fast_config()
                    STATE_DIR.mkdir(parents=True, exist_ok=True)
                    used_flags = bool(cfg["extra_flags"])
                    used_fallback = False
                    try:
                        WORKLOAD_FLAG.write_text(f"llama-server:{model_name}\n")
                        proc = _spawn_llama(model_name, cfg, cfg["extra_flags"])
                        code = _wait_llama_exit(proc, 0.4)
                        if code is not None and used_flags:
                            _llama_log(f"llama-server exited with fast flags (code {code}); retrying without fast flags")
                            proc = _spawn_llama(model_name, cfg, [])
                            used_flags = False
                            used_fallback = True
                            code = _wait_llama_exit(proc, 0.4)
                        if code is not None:
                            _llama_log(f"llama-server exited during startup (code {code}); see llama_server.log")
                            _clear_llama_state()
                            self._send_json(500, {"ok": False, "error": f"llama-server exited during startup (code {code}). Check ~/.local/state/aicore/llama_server.log.", "llama_fast_flags_fallback": used_fallback})
                            return
                        LLAMA_PID_FILE.write_text(str(proc.pid))
                        _watch_llama_startup(proc, model_name, cfg, used_flags)
                    except OSError as error:
                        _clear_llama_state()
                        self._send_json(500, {"ok": False, "error": f"Could not start llama-server: {error}"})
                        return
                self._send_json(200, {
                    "ok": True,
                    "llama_fast_flags": used_flags,
                    "llama_fast_flags_fallback": used_fallback,
                    "telemetry": collect_telemetry(),
                })
                return

            if action == "stop":
                with _LLAMA_LOCK:
                    pid = read_llama_pid()
                    if pid is not None:
                        try:
                            os.kill(pid, signal.SIGTERM)
                        except ProcessLookupError:
                            pid = None
                    if pid is not None:
                        deadline = time.monotonic() + 5
                        while time.monotonic() < deadline:
                            try:
                                reaped, _ = os.waitpid(pid, os.WNOHANG)
                                if reaped == pid:
                                    pid = None
                                    break
                            except ChildProcessError:
                                pass
                            try:
                                os.kill(pid, 0)
                            except ProcessLookupError:
                                pid = None
                                break
                            time.sleep(0.2)
                        if pid is not None:
                            try:
                                os.kill(pid, signal.SIGKILL)
                            except ProcessLookupError:
                                pass
                            try:
                                os.waitpid(pid, 0)
                            except ChildProcessError:
                                pass
                    LLAMA_PID_FILE.unlink(missing_ok=True)
                    if WORKLOAD_FLAG.exists() and WORKLOAD_FLAG.read_text(errors="replace").startswith("llama-server:"):
                        WORKLOAD_FLAG.unlink(missing_ok=True)
                self._send_json(200, {"ok": True, "telemetry": collect_telemetry()})
                return

            self._send_json(400, {"ok": False, "error": "Unknown llm action"})
            return

        if parsed.path == "/api/llm/chat":
            if guard_busy():
                self._send_json(409, {"ok": False, "error": "Workload guard is BUSY; local AI is paused."})
                return
            prompt = str(body.get("prompt", "") or "").strip()
            system_prompt = str(body.get("system", "") or "").strip()
            if not prompt:
                self._send_json(400, {"ok": False, "error": "Prompt cannot be empty"})
                return
            if len(prompt) > 8000 or len(system_prompt) > 4000:
                self._send_json(400, {"ok": False, "error": "Prompt is too long"})
                return
            t0 = time.monotonic()
            try:
                reply = forward_chat(prompt, system_prompt)
            except urllib.error.HTTPError as error:
                self._send_json(502, {"ok": False, "error": f"llama-server returned HTTP {error.code}"})
                return
            except urllib.error.URLError as error:
                reason = error.reason
                if isinstance(reason, TimeoutError) or "timed out" in str(reason).lower():
                    self._send_json(504, {"ok": False, "error": f"llama-server timed out after {CHAT_TIMEOUT}s"})
                else:
                    cfg = read_llama_fast_config()
                    self._send_json(503, {"ok": False, "error": f"llama-server unreachable on {cfg['host']}:{cfg['port']} ({reason})"})
                return
            except TimeoutError:
                self._send_json(504, {"ok": False, "error": f"llama-server timed out after {CHAT_TIMEOUT}s"})
                return
            except (OSError, ValueError) as error:
                self._send_json(502, {"ok": False, "error": f"Invalid llama-server response: {error}"})
                return
            elapsed_s = round(time.monotonic() - t0, 2)
            self._send_json(200, {"ok": True, "reply": reply, "elapsed_s": elapsed_s})
            return

        self._send_json(404, {"ok": False, "error": "Unknown endpoint"})

    def log_message(self, format, *args):
        pass


class ThreadingTCPServer(socketserver.ThreadingMixIn, socketserver.TCPServer):
    allow_reuse_address = True
    daemon_threads = True


def parse_port(argv):
    parser = argparse.ArgumentParser(description="Overpulse OS Hub UI server")
    parser.add_argument("--port", type=int, default=8765)
    args = parser.parse_args(argv)
    if not (1 <= args.port <= 65535):
        raise SystemExit(f"Port {args.port} is out of range.")
    if args.port in RESERVED_PORTS:
        raise SystemExit(f"Port {args.port} is reserved and blocked.")
    return args.port


def main():
    port = parse_port(sys.argv[1:])
    try:
        httpd = ThreadingTCPServer((LLAMA_HOST, port), OverpulseHandler)
    except OSError as error:
        raise SystemExit(f"Cannot listen on {LLAMA_HOST}:{port}: {error}")
    with httpd:
        print(f"Overpulse Hub UI serving at http://{LLAMA_HOST}:{port}/", flush=True)
        httpd.serve_forever()


if __name__ == "__main__":
    main()
PYEOF
cat <<'MOODSTATEEOF' > "$HUB_DIR/mood_state.py"
"""Shared mood lock-screen state, normalization, and actions.

This module is the single source of truth for the mood lock-screen config.
The Hub UI server and the overpulse-mood-drawer CLI both call it so they
normalize data and apply drawer actions in the same way.
"""
import copy
import json
import os
import sys
import tempfile
from pathlib import Path

SCHEMA = "overpulse-mood-lock-v1"
DEFAULT_WAVE = [
    44, 28, 49, 46, 16, 42, 43, 30, 39, 36,
    34, 48, 46, 26, 56, 62, 41, 68, 63, 72,
]
DEFAULT_MOMENTS = [
    {"label": "Morning", "value": "Calm"},
    {"label": "Focus", "value": "Steady"},
    {"label": "Evening", "value": "Low"},
]
DEFAULT_DRAWER = {"state": "docked", "side": "right", "swipe_to_dismiss": True}
DEFAULT_MOOD_LOCK = {
    "schema": SCHEMA,
    "locked": True,
    "mood": 57,
    "app_index": 0,
    "wave": list(DEFAULT_WAVE),
    "moments": copy.deepcopy(DEFAULT_MOMENTS),
    "drawer": dict(DEFAULT_DRAWER),
}
MOOD_MIN = 10
MOOD_MAX = 99
WAVE_MIN = 0
WAVE_MAX = 100
WAVE_LENGTH = 20
MOMENTS_LIMIT = 3
DRAWER_STATES = ("docked", "open")
DRAWER_SIDES = ("left", "right")


class MoodStateError(ValueError):
    """Raised when a mood control request is invalid."""


def _clamp_int(value, default, low, high):
    try:
        number = int(value)
    except (TypeError, ValueError):
        return default
    return max(low, min(high, number))


def normalize_wave(wave):
    if not isinstance(wave, list) or not wave:
        return list(DEFAULT_WAVE)
    cleaned = []
    for value in wave[-WAVE_LENGTH:]:
        try:
            cleaned.append(max(WAVE_MIN, min(WAVE_MAX, int(value))))
        except (TypeError, ValueError):
            cleaned.append(50)
    while len(cleaned) < WAVE_LENGTH:
        cleaned.insert(0, cleaned[0])
    return cleaned


def normalize_moments(moments):
    if not isinstance(moments, list):
        return []
    cleaned = []
    for item in moments[:MOMENTS_LIMIT]:
        if isinstance(item, dict):
            entry = copy.deepcopy(item)
            label = entry.get("label", entry.get("name", "Moment"))
            value = entry.get("value", entry.get("mood", ""))
            entry["label"] = "" if label is None else str(label)[:120]
            entry["value"] = "" if value is None else str(value)[:120]
            cleaned.append(entry)
        else:
            cleaned.append({"label": "" if item is None else str(item)[:120], "value": ""})
    return cleaned


def normalize_mood_lock(raw):
    data = copy.deepcopy(raw) if isinstance(raw, dict) else {}
    # The API envelope owns "ok"; a config file must never override it.
    data.pop("ok", None)
    data["schema"] = SCHEMA
    data["locked"] = bool(data.get("locked", True))
    data["mood"] = _clamp_int(data.get("mood", 57), 57, MOOD_MIN, MOOD_MAX)
    data["app_index"] = max(0, _clamp_int(data.get("app_index", 0), 0, 0, 10**9))
    data["wave"] = normalize_wave(data.get("wave"))
    data["moments"] = normalize_moments(data.get("moments"))
    drawer = data.get("drawer")
    drawer = copy.deepcopy(drawer) if isinstance(drawer, dict) else {}
    state = drawer.get("state", "docked")
    drawer["state"] = state if state in DRAWER_STATES else "docked"
    side = drawer.get("side", "right")
    drawer["side"] = side if side in DRAWER_SIDES else "right"
    drawer["swipe_to_dismiss"] = bool(drawer.get("swipe_to_dismiss", True))
    data["drawer"] = drawer
    return data


def collect_mood_lock_state(data):
    payload = normalize_mood_lock(data)
    payload.pop("ok", None)
    payload["ok"] = True
    return payload


def load_mood_lock(paths, reader=None):
    for path in paths:
        path = Path(path)
        if not path.exists():
            continue
        try:
            loaded = reader(path) if reader is not None else json.loads(path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError, UnicodeDecodeError):
            continue
        if isinstance(loaded, dict):
            return normalize_mood_lock(loaded)
    return normalize_mood_lock({})


def save_mood_lock(path, data):
    path = Path(path)
    payload = normalize_mood_lock(data)
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=".tmp_", suffix=".json")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(payload, handle, indent=2)
            handle.write("\n")
        os.replace(tmp, path)
    except Exception:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise
    return payload


def _first(payload, keys):
    for key in keys:
        if key in payload:
            return payload[key]
    return None


def _parse_mood(value):
    if isinstance(value, bool):
        raise MoodStateError("mood must be an integer")
    try:
        mood = int(value)
    except (TypeError, ValueError):
        raise MoodStateError("mood must be an integer")
    return max(MOOD_MIN, min(MOOD_MAX, mood))


def _parse_wave(value):
    if isinstance(value, str):
        text = value.strip()
        if not text:
            raise MoodStateError("wave must be a list of numbers")
        try:
            parsed = json.loads(text)
        except json.JSONDecodeError:
            parsed = [part.strip() for part in text.replace(" ", ",").split(",") if part.strip()]
        value = parsed
    if not isinstance(value, list):
        raise MoodStateError("wave must be a list of numbers")
    if not value:
        raise MoodStateError("wave must not be empty")
    return normalize_wave(value)


def _parse_moments(value):
    if isinstance(value, str):
        text = value.strip()
        if not text:
            return []
        try:
            value = json.loads(text)
        except json.JSONDecodeError:
            items = []
            for part in text.replace(";", ",").split(","):
                part = part.strip()
                if not part:
                    continue
                if "=" in part:
                    label, mood_value = part.split("=", 1)
                    items.append({"label": label.strip(), "value": mood_value.strip()})
                else:
                    items.append(part)
            value = items
    if not isinstance(value, list):
        raise MoodStateError("moments must be a list")
    return normalize_moments(value)


def apply_set(data, incoming):
    if not isinstance(incoming, dict):
        raise MoodStateError("set requires an object")
    data = normalize_mood_lock(data)
    if "mood" in incoming or "score" in incoming:
        data["mood"] = _parse_mood(incoming.get("mood", incoming.get("score")))
    if "wave" in incoming or "values" in incoming:
        data["wave"] = _parse_wave(incoming.get("wave", incoming.get("values")))
    if "moments" in incoming or "items" in incoming:
        data["moments"] = _parse_moments(incoming.get("moments", incoming.get("items")))
    return normalize_mood_lock(data)


def apply_action(data, action="status", payload=None):
    payload = payload if isinstance(payload, dict) else {}
    action = str(action or "status").strip().lower()
    data = normalize_mood_lock(data)

    if action in ("", "status"):
        if any(key in payload for key in ("mood", "score", "wave", "values", "moments", "items")):
            return apply_set(data, payload)
        return data
    if action == "open":
        data["drawer"]["state"] = "open"
    elif action in ("dock", "dismiss", "close"):
        data["drawer"]["state"] = "docked"
    elif action == "toggle":
        data["drawer"]["state"] = "docked" if data["drawer"]["state"] == "open" else "open"
    elif action == "set-state":
        state = payload.get("state")
        if state is None and isinstance(payload.get("drawer"), dict):
            state = payload["drawer"].get("state")
        if state not in DRAWER_STATES:
            raise MoodStateError("state must be docked or open")
        data["drawer"]["state"] = state
    elif action in ("set-mood", "mood", "score"):
        value = _first(payload, ("mood", "score", "value"))
        if value is None:
            raise MoodStateError("mood is required")
        data["mood"] = _parse_mood(value)
    elif action in ("set-wave", "wave"):
        value = _first(payload, ("wave", "values", "value"))
        if value is None:
            raise MoodStateError("wave is required")
        data["wave"] = _parse_wave(value)
    elif action in ("set-moments", "moments"):
        value = _first(payload, ("moments", "items", "value"))
        if value is None:
            raise MoodStateError("moments is required")
        data["moments"] = _parse_moments(value)
    elif action == "set":
        if "config" in payload:
            incoming = payload.get("config")
            if not isinstance(incoming, dict):
                raise MoodStateError("config must be an object")
        else:
            incoming = payload
        data = apply_set(data, incoming)
    else:
        raise MoodStateError("Unknown mood action")
    return normalize_mood_lock(data)


def cli_main(argv, default_path=None):
    args = list(argv or [])
    cmd = (args[0] if args else "status").strip().lower()
    rest = args[1:]
    raw_path = default_path or os.environ.get("OVERPULSE_MOOD_JSON") or (Path.home() / ".config/overpulse/mood-lockscreen.json")
    path = Path(raw_path).expanduser()

    existing = {}
    if path.exists():
        try:
            existing = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError, UnicodeDecodeError):
            existing = {}
    data = normalize_mood_lock(existing)
    mutated = (not path.exists()) or (existing != data)

    def save():
        nonlocal data
        data = save_mood_lock(path, data)

    if cmd == "status":
        if mutated:
            save()
        print(data["drawer"]["state"])
    elif cmd == "json":
        if mutated:
            save()
        print(json.dumps(data))
    elif cmd == "open":
        data["drawer"]["state"] = "open"
        save()
        print("open")
    elif cmd in ("dock", "dismiss", "close"):
        data["drawer"]["state"] = "docked"
        save()
        print("docked")
    elif cmd == "toggle":
        data["drawer"]["state"] = "docked" if data["drawer"]["state"] == "open" else "open"
        save()
        print(data["drawer"]["state"])
    elif cmd == "set-state":
        if not rest or rest[0] not in DRAWER_STATES:
            raise SystemExit("set-state requires 'docked' or 'open'")
        data["drawer"]["state"] = rest[0]
        save()
        print(rest[0])
    elif cmd in ("set-mood", "mood", "score"):
        if not rest:
            raise SystemExit("set-mood requires a score")
        try:
            data = apply_action(data, "set-mood", {"mood": rest[0]})
        except MoodStateError as error:
            raise SystemExit(str(error))
        save()
        print(data["mood"])
    elif cmd in ("set-wave", "wave"):
        if not rest:
            raise SystemExit("set-wave requires a list of numbers")
        try:
            data = apply_action(data, "set-wave", {"wave": " ".join(rest)})
        except MoodStateError as error:
            raise SystemExit(str(error))
        save()
        print(json.dumps(data["wave"]))
    elif cmd in ("set-moments", "moments"):
        if not rest:
            raise SystemExit("set-moments requires a JSON list or label=value pairs")
        try:
            data = apply_action(data, "set-moments", {"moments": " ".join(rest)})
        except MoodStateError as error:
            raise SystemExit(str(error))
        save()
        print(json.dumps(data["moments"]))
    elif cmd == "set":
        if not rest:
            raise SystemExit("set requires a JSON object")
        try:
            payload = json.loads(" ".join(rest))
        except json.JSONDecodeError as error:
            raise SystemExit(f"set requires valid JSON: {error}")
        if not isinstance(payload, dict):
            raise SystemExit("set requires a JSON object")
        try:
            data = apply_action(data, "set", payload)
        except MoodStateError as error:
            raise SystemExit(str(error))
        save()
        print(json.dumps(data))
    else:
        raise SystemExit(
            "Usage: overpulse-mood-drawer status|json|open|dock|toggle|"
            "set-state <docked|open>|set-mood <score>|set-wave <v1,v2,...>|"
            "set-moments <json|label=value,...>|set <json>"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(cli_main(sys.argv[1:]))
MOODSTATEEOF
python3 -c 'import ast, sys; ast.parse(open(sys.argv[1], encoding="utf-8").read())' "$HUB_DIR/server.py"

cat <<'HTMLEOF' > "$HUB_DIR/index.html"
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width,initial-scale=1" />
  <title>Overpulse Hub UI</title>
  <style>
    :root {
      --bg-top: #1a2234;
      --bg-bottom: #cfd8e8;
      --card: rgba(255, 255, 255, 0.14);
      --card-light: rgba(244, 247, 252, 0.82);
      --border: rgba(255, 255, 255, 0.22);
      --ink: #f4f7fb;
      --ink-dark: #151c28;
      --accent: #38f2ff;
      --accent-2: #7dd3fc;
      --blur: 18px;
      --radius: 26px;
      --shadow: 0 18px 46px rgba(5, 10, 24, 0.32);
      --op-spring-snappy: cubic-bezier(0.2, 1.28, 0.32, 1);
      --op-spring-soft: cubic-bezier(0.22, 1.16, 0.36, 1);
      --op-ease-out: cubic-bezier(0.16, 1, 0.3, 1);
    }
    body[data-mode="relax"] { --bg-top: #162436; --bg-bottom: #9cb3c9; --accent: #2dd4bf; --accent-2: #99f6e4; }
    body[data-mode="gaming"] {
      --bg-top: #160d09; --bg-bottom: #3a1608; --accent: #ff7a1a; --accent-2: #ffb347;
      --card: rgba(255, 150, 60, 0.08); --card-light: rgba(255, 165, 70, 0.16); --ink-dark: #fff3e6;
      --border: rgba(255, 170, 90, 0.22); --shadow: 0 18px 46px rgba(20, 6, 0, 0.45);
    }
    body[data-mode="entertainment"] { --bg-top: #1a2234; --bg-bottom: #cfd8e8; --accent: #7dd3fc; --accent-2: #c4b5fd; }
    body[data-mode="device-care"] { --bg-top: #1b2430; --bg-bottom: #8fa3b8; --accent: #94a3b8; --accent-2: #cbd5e1; }
    body[data-mode="benchmark"] { --bg-top: #08111f; --bg-bottom: #1e3a5f; --accent: #38bdf8; --accent-2: #7dd3fc; }
    body.no-blur, body:not([data-mode="auto"]) { --blur: 0px; }

    * { box-sizing: border-box; }
    body {
      margin: 0; min-height: 100vh; font-family: system-ui, -apple-system, sans-serif;
      color: var(--ink); background: linear-gradient(175deg, var(--bg-top) 0%, var(--bg-bottom) 100%);
      padding: 18px; position: relative; overflow-x: hidden;
    }
    body::before {
      content: ""; position: fixed; inset: -20% -10% auto -10%; height: 70vh; pointer-events: none;
      background:
        radial-gradient(circle at 18% 22%, color-mix(in srgb, var(--accent) 22%, transparent), transparent 42%),
        radial-gradient(circle at 82% 12%, color-mix(in srgb, var(--accent-2) 18%, transparent), transparent 38%);
      filter: blur(18px); opacity: 0.7; z-index: -1;
    }
    .shell { max-width: 1040px; margin: 0 auto; display: grid; gap: 16px; }
    .api-error {
      padding: 11px 14px; border-radius: 16px; border: 1px solid rgba(248, 113, 113, 0.6);
      background: rgba(127, 29, 29, 0.78); color: #fee2e2; font-size: 0.82rem;
      font-weight: 600; line-height: 1.35; overflow-wrap: anywhere;
    }
    .api-error.hidden { display: none; }
    .topbar {
      display: flex; flex-wrap: wrap; gap: 10px; align-items: center; justify-content: space-between;
      padding: 14px 18px; border-radius: var(--radius);
      background: var(--card); border: 1px solid var(--border); backdrop-filter: blur(var(--blur));
      box-shadow: var(--shadow);
    }
    .brand { display: grid; gap: 2px; }
    .brand small { letter-spacing: 0.16em; text-transform: uppercase; font-size: 0.62rem; opacity: 0.65; }
    .modes, .view-tabs { display: flex; flex-wrap: wrap; gap: 8px; }
    .mode-btn, .pill-btn {
      border: 1px solid var(--border); background: rgba(10, 14, 22, 0.35);
      color: var(--ink); padding: 8px 14px; border-radius: 999px; cursor: pointer; font-weight: 600;
      transition: transform 240ms var(--op-spring-snappy), opacity 220ms var(--op-ease-out);
    }
    .mode-btn:hover, .pill-btn:hover { transform: translate3d(0, -1px, 0); border-color: var(--accent); }
    .mode-btn:active, .pill-btn:active { transform: translate3d(0, 0, 0) scale(0.96); }
    .mode-btn.active { background: var(--accent); color: #091018; border-color: transparent; box-shadow: 0 0 22px color-mix(in srgb, var(--accent) 55%, transparent); }

    .hero-grid { display: grid; grid-template-columns: minmax(0, 1.04fr) minmax(0, 0.96fr); gap: 16px; }
    .card {
      border-radius: var(--radius); padding: 18px;
      background: var(--card); border: 1px solid var(--border); backdrop-filter: blur(var(--blur));
      box-shadow: var(--shadow);
    }
    .card.frosted-light {
      background: linear-gradient(150deg, var(--card-light), color-mix(in srgb, var(--card-light) 72%, transparent));
      color: var(--ink-dark); border-color: rgba(255, 255, 255, 0.62);
    }
    body[data-mode="gaming"] .card.frosted-light { border-color: var(--border); }

    .hero-stage {
      height: 214px; border-radius: 20px; display: grid; place-items: center; position: relative;
      background:
        radial-gradient(circle at 76% 18%, color-mix(in srgb, var(--accent) 38%, transparent), transparent 34%),
        radial-gradient(circle at 18% 82%, rgba(129, 140, 248, 0.34), transparent 44%),
        linear-gradient(160deg, #0b1224 0%, #1c2947 55%, #3a4a72 100%);
      box-shadow: inset 0 0 62px rgba(56, 242, 255, 0.12), 0 20px 45px rgba(0, 0, 0, 0.32);
      margin-bottom: 14px; overflow: hidden;
    }
    body[data-mode="gaming"] .hero-stage {
      background:
        radial-gradient(circle at 76% 18%, rgba(255, 140, 40, 0.48), transparent 36%),
        radial-gradient(circle at 20% 85%, rgba(180, 55, 12, 0.55), transparent 48%),
        linear-gradient(160deg, #160a06 0%, #3c1608 58%, #6d2a0b 100%);
      box-shadow: inset 0 0 62px rgba(255, 122, 26, 0.18), 0 20px 45px rgba(20, 6, 0, 0.48);
    }
    body[data-mode="relax"] .hero-stage {
      background:
        radial-gradient(circle at 76% 18%, rgba(45, 212, 191, 0.35), transparent 34%),
        radial-gradient(circle at 18% 82%, rgba(56, 120, 160, 0.35), transparent 44%),
        linear-gradient(160deg, #0c1c28 0%, #17364a 58%, #36627a 100%);
    }
    body[data-mode="entertainment"] .hero-stage {
      background:
        radial-gradient(circle at 76% 18%, rgba(125, 211, 252, 0.38), transparent 34%),
        radial-gradient(circle at 18% 82%, rgba(129, 140, 248, 0.34), transparent 44%),
        linear-gradient(160deg, #0b1224 0%, #1c2947 55%, #3a4a72 100%);
    }
    .hero-stage::before {
      content: ""; position: absolute; inset: 56% -25% -45% -25%;
      background-image:
        linear-gradient(rgba(125, 211, 252, 0.3) 1px, transparent 1px),
        linear-gradient(90deg, rgba(125, 211, 252, 0.3) 1px, transparent 1px);
      background-size: 30px 30px; transform: perspective(320px) rotateX(64deg);
      transform-origin: top center; opacity: 0.55; pointer-events: none;
    }
    .hero-stage svg { width: 172px; height: 172px; position: relative; z-index: 1; filter: drop-shadow(0 18px 24px rgba(0, 0, 0, 0.35)); }
    .hero-meta { display: flex; flex-wrap: wrap; gap: 6px; margin-top: 12px; }
    .chip { font-size: 0.68rem; font-weight: 700; letter-spacing: 0.06em; text-transform: uppercase; padding: 5px 10px; border-radius: 999px; border: 1px solid var(--border); background: rgba(10, 14, 22, 0.28); }
    .frosted-light .chip { background: rgba(21, 28, 40, 0.08); border-color: rgba(21, 28, 40, 0.14); }
    body[data-mode="gaming"] .frosted-light .chip { background: rgba(0, 0, 0, 0.2); border-color: var(--border); }

    .quick-actions { display: flex; flex-wrap: wrap; gap: 8px; margin: 12px 0; }
    .frosted-light .pill-btn { color: var(--ink-dark); background: rgba(255, 255, 255, 0.78); border-color: rgba(21, 28, 40, 0.12); }
    body[data-mode="gaming"] .frosted-light .pill-btn { color: var(--ink-dark); background: rgba(0, 0, 0, 0.24); border-color: var(--border); }
    .frosted-light .badge { color: var(--ink-dark); background: rgba(21, 28, 40, 0.1); }
    body[data-mode="gaming"] .frosted-light .badge { background: rgba(0, 0, 0, 0.24); }
    .quick-matrix { display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 8px; }
    .quick-tile {
      border: 1px solid rgba(21, 28, 40, 0.12); background: rgba(255, 255, 255, 0.62); color: var(--ink-dark);
      border-radius: 16px; padding: 10px 6px; display: grid; gap: 5px; justify-items: center;
      font-size: 0.7rem; font-weight: 700; cursor: pointer; transition: transform 240ms var(--op-spring-snappy), opacity 220ms var(--op-ease-out);
      box-shadow: 0 6px 16px rgba(20, 30, 55, 0.1);
    }
    .quick-tile:hover { transform: translate3d(0, -2px, 0); }
    .quick-tile:active { transform: translate3d(0, 0, 0) scale(0.97); }
    .quick-tile .q-icon { width: 26px; height: 26px; border-radius: 10px; display: grid; place-items: center; background: rgba(21, 28, 40, 0.1); font-size: 0.9rem; }
    .quick-tile.active-tile { background: var(--ink-dark); color: #fff; border-color: transparent; }
    .quick-tile.active-tile .q-icon { background: rgba(255, 255, 255, 0.18); }
    body[data-mode="gaming"] .quick-tile { background: rgba(0, 0, 0, 0.26); color: var(--ink-dark); border-color: var(--border); }
    body[data-mode="gaming"] .quick-tile .q-icon { background: rgba(255, 255, 255, 0.1); }
    body[data-mode="gaming"] .quick-tile.active-tile { background: var(--accent); color: #1a0d05; }
    body[data-mode="gaming"] .quick-tile.active-tile .q-icon { background: rgba(0, 0, 0, 0.14); color: #1a0d05; }

    .section-head { display: flex; flex-wrap: wrap; justify-content: space-between; align-items: center; gap: 6px 8px; margin-bottom: 12px; }
    .section-head > div { flex: 1 1 180px; min-width: 0; }
    .section-head > .muted, .section-head > .badge { flex-shrink: 0; white-space: nowrap; }
    .section-head h2 { margin: 0; font-size: 1rem; line-height: 1.25; }
    .widgets-grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(220px, 1fr)); gap: 12px; }
    .widget {
      border-radius: 22px; padding: 14px 15px;
      background: linear-gradient(145deg, rgba(255, 255, 255, 0.13), rgba(12, 17, 27, 0.54));
      border: 1px solid var(--border); display: grid; gap: 10px;
      box-shadow: 0 14px 28px rgba(4, 8, 20, 0.28), inset 0 1px 0 rgba(255, 255, 255, 0.12);
      transition: transform 240ms var(--op-spring-snappy), opacity 220ms var(--op-ease-out);
    }
    body[data-mode="gaming"] .widget { background: linear-gradient(145deg, rgba(255, 150, 60, 0.14), rgba(30, 12, 5, 0.62)); }
    .widget:hover { transform: translate3d(0, -2px, 0); border-color: var(--accent); }
    .widget.wide { grid-column: span 2; }
    .widget-top { display: flex; justify-content: space-between; align-items: flex-start; gap: 8px; }
    .widget-title { display: flex; align-items: center; gap: 9px; }
    .widget-icon { width: 34px; height: 34px; border-radius: 12px; display: grid; place-items: center; font-size: 0.72rem; font-weight: 800; letter-spacing: 0.04em; background: color-mix(in srgb, var(--accent) 22%, transparent); color: var(--accent); border: 1px solid color-mix(in srgb, var(--accent) 35%, transparent); }
    .widget-list { display: grid; gap: 6px; }
    .widget-row { display: flex; justify-content: space-between; align-items: center; gap: 8px; font-size: 0.8rem; }
    .row { display: flex; justify-content: space-between; align-items: center; gap: 8px; }
    .muted { opacity: 0.78; font-size: 0.86rem; }
    .badge { font-size: 0.72rem; padding: 3px 9px; border-radius: 999px; background: rgba(255, 255, 255, 0.14); border: 1px solid var(--border); }

    .telemetry-card { background: linear-gradient(150deg, rgba(12, 18, 34, 0.72), rgba(32, 45, 76, 0.4)); }
    body[data-mode="gaming"] .telemetry-card { background: linear-gradient(150deg, rgba(30, 13, 6, 0.78), rgba(80, 29, 7, 0.36)); border-color: var(--border); }
    .telemetry-body { display: grid; grid-template-columns: 190px minmax(0, 1fr); gap: 16px; align-items: center; }
    .radar { width: 190px; height: 190px; }
    .radar-grid { fill: none; stroke: rgba(255, 255, 255, 0.16); stroke-width: 1; }
    .radar-axis { stroke: rgba(255, 255, 255, 0.14); stroke-width: 1; }
    .radar-area { fill: color-mix(in srgb, var(--accent) 26%, transparent); stroke: var(--accent); stroke-width: 2.4; filter: drop-shadow(0 0 8px color-mix(in srgb, var(--accent) 60%, transparent)); transition: transform 320ms var(--op-spring-soft), opacity 280ms var(--op-ease-out); transform-box: fill-box; transform-origin: center; }
    .radar-label { fill: rgba(244, 247, 251, 0.72); font-size: 7px; font-weight: 700; letter-spacing: 0.04em; }
    .bars { display: grid; gap: 10px; }
    .bar-row { display: grid; gap: 4px; }
    .bar-head { display: flex; justify-content: space-between; font-size: 0.76rem; font-weight: 600; }
    .bar-track { height: 8px; border-radius: 999px; background: rgba(255, 255, 255, 0.12); overflow: hidden; }
    .bar-fill { height: 100%; width: 100%; border-radius: 999px; background: linear-gradient(90deg, var(--accent-2), var(--accent)); box-shadow: 0 0 12px color-mix(in srgb, var(--accent) 50%, transparent); transform-origin: left center; transform: scaleX(var(--bar-scale, 0.4)); transition: transform 380ms var(--op-spring-soft); }
    .stat-row { display: grid; grid-template-columns: repeat(auto-fit, minmax(120px, 1fr)); gap: 10px; margin-top: 14px; }
    .stat-box { padding: 10px 12px; border-radius: 16px; background: rgba(10, 14, 22, 0.32); border: 1px solid var(--border); }
    .stat-box .muted { font-size: 0.7rem; text-transform: uppercase; letter-spacing: 0.08em; }
    .stat-box strong { font-size: 0.95rem; }

    .roles-list { display: grid; grid-template-columns: repeat(auto-fit, minmax(235px, 1fr)); gap: 10px; }
    .role-item {
      display: flex; justify-content: space-between; align-items: center; gap: 10px;
      padding: 12px 14px; border-radius: 18px; background: rgba(10, 14, 22, 0.4); border: 1px solid var(--border);
      box-shadow: inset 0 1px 0 rgba(255, 255, 255, 0.06);
    }
    body[data-mode="gaming"] .role-item { background: rgba(35, 14, 5, 0.46); }
    .role-left { display: flex; align-items: center; gap: 10px; }
    .role-icon { width: 32px; height: 32px; border-radius: 12px; display: grid; place-items: center; font-size: 0.68rem; font-weight: 800; background: rgba(255, 255, 255, 0.1); border: 1px solid var(--border); color: var(--accent); }
    .role-name { display: grid; gap: 2px; }

    .schedule-sheet { padding-bottom: 16px; }
    .sheet-grid { display: grid; grid-template-columns: minmax(0, 1.1fr) minmax(0, 0.9fr); gap: 18px; }
    .sheet-title { font-size: 0.78rem; font-weight: 800; letter-spacing: 0.08em; text-transform: uppercase; opacity: 0.62; margin-bottom: 8px; }
    .schedule-list { display: grid; gap: 6px; }
    .schedule-row { display: flex; justify-content: space-between; align-items: center; gap: 10px; padding: 8px 11px; border-radius: 14px; background: rgba(255, 255, 255, 0.5); border: 1px solid rgba(21, 28, 40, 0.1); font-size: 0.8rem; }
    body[data-mode="gaming"] .schedule-row { background: rgba(0, 0, 0, 0.2); border-color: var(--border); }
    .schedule-row strong { font-size: 0.76rem; }
    .scene-row { display: flex; flex-wrap: wrap; gap: 7px; margin-bottom: 12px; }
    .scene-chip { border: 1px solid rgba(21, 28, 40, 0.14); background: rgba(255, 255, 255, 0.62); color: var(--ink-dark); padding: 7px 11px; border-radius: 999px; font-size: 0.74rem; font-weight: 700; cursor: pointer; }
    .scene-chip.active { background: var(--ink-dark); color: #fff; }
    body[data-mode="gaming"] .scene-chip { background: rgba(0, 0, 0, 0.22); color: var(--ink-dark); border-color: var(--border); }
    body[data-mode="gaming"] .scene-chip.active { background: var(--accent); color: #1a0d05; }
    .care-row { display: flex; justify-content: space-between; gap: 10px; padding: 7px 0; border-top: 1px solid rgba(21, 28, 40, 0.1); font-size: 0.8rem; }
    body[data-mode="gaming"] .care-row { border-color: var(--border); }
    .care-row strong { font-weight: 700; }

    /* Each reference layout is limited to its matching mode. Auto keeps the full home screen. */
    body[data-mode="relax"] #hero-section { grid-template-columns: 1fr; }
    body[data-mode="relax"] #hero-section .hero-card,
    body[data-mode="relax"] #telemetry-section,
    body[data-mode="relax"] #schedule-section,
    body[data-mode="relax"] #mode-apps-section { display: none; }
    body[data-mode="gaming"] #widgets-section,
    body[data-mode="gaming"] #telemetry-section,
    body[data-mode="gaming"] #schedule-section,
    body[data-mode="gaming"] #mode-apps-section { display: none; }
    body[data-mode="entertainment"] #widgets-section,
    body[data-mode="entertainment"] #telemetry-section,
    body[data-mode="entertainment"] #roles-section,
    body[data-mode="entertainment"] #schedule-section,
    body[data-mode="entertainment"] #mode-apps-section { display: none; }
    body[data-mode="device-care"] #hero-section { grid-template-columns: 1fr; }
    body[data-mode="device-care"] #hero-section .hero-card,
    body[data-mode="device-care"] #widgets-section,
    body[data-mode="device-care"] #telemetry-section,
    body[data-mode="device-care"] #roles-section,
    body[data-mode="device-care"] #mode-apps-section { display: none; }
    body[data-mode="benchmark"] #hero-section,
    body[data-mode="benchmark"] #widgets-section,
    body[data-mode="benchmark"] #roles-section,
    body[data-mode="benchmark"] #schedule-section,
    body[data-mode="benchmark"] #mode-apps-section { display: none; }

    .mode-apps-grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(150px, 1fr)); gap: 10px; }
    .mode-app {
      display: flex; align-items: center; gap: 10px; padding: 12px; border-radius: 18px;
      border: 1px solid var(--border); background: rgba(10, 14, 22, 0.35); color: var(--ink);
      cursor: pointer; text-align: left; font: inherit; transition: transform 240ms var(--op-spring-snappy), opacity 220ms var(--op-ease-out);
    }
    .mode-app:hover { transform: translate3d(0, -2px, 0); border-color: var(--accent); }
    .mode-app:active { transform: translate3d(0, 0, 0) scale(0.98); }
    .mode-app.active { border-color: var(--accent); box-shadow: 0 0 18px color-mix(in srgb, var(--accent) 35%, transparent); }
    .mode-app-icon { width: 38px; height: 38px; flex: 0 0 38px; border-radius: 13px; display: grid; place-items: center; font-size: 0.72rem; font-weight: 800; background: color-mix(in srgb, var(--accent) 22%, transparent); color: var(--accent); border: 1px solid color-mix(in srgb, var(--accent) 35%, transparent); }
    .mode-app-text { display: grid; gap: 2px; min-width: 0; }
    .mode-app-name { font-size: 0.82rem; font-weight: 700; }
    .mode-app-desc { font-size: 0.68rem; opacity: 0.72; line-height: 1.25; }

    .lockscreen-overlay {
      position: fixed; inset: 0; z-index: 100; display: flex; align-items: flex-start; justify-content: center;
      padding: 18px; overflow-y: auto; color: #f8f7ff;
      background:
        radial-gradient(circle at 18% 18%, rgba(232, 121, 249, 0.34), transparent 42%),
        radial-gradient(circle at 82% 12%, rgba(99, 102, 241, 0.42), transparent 44%),
        linear-gradient(160deg, #0b0a1f 0%, #1a1238 55%, #2a1450 100%);
    }
    .lockscreen-overlay.hidden { display: none; }
    .lock-shell { width: min(100%, 520px); margin: auto; display: grid; gap: 12px; }
    .lock-topbar { display: flex; justify-content: space-between; align-items: center; gap: 10px; padding: 0 4px; }
    .lock-brand { display: flex; align-items: center; gap: 9px; font-size: 0.72rem; font-weight: 800; letter-spacing: 0.14em; text-transform: uppercase; }
    .lock-close { border: 1px solid rgba(255, 255, 255, 0.25); background: rgba(255, 255, 255, 0.1); color: #f8f7ff; border-radius: 999px; padding: 8px 14px; min-height: 40px; font-weight: 700; cursor: pointer; }
    .lock-panel {
      border-radius: 28px; padding: 22px;
      background: linear-gradient(150deg, rgba(255, 255, 255, 0.15), rgba(20, 16, 48, 0.58));
      border: 1px solid rgba(255, 255, 255, 0.24); backdrop-filter: blur(22px);
      box-shadow: 0 24px 70px rgba(0, 0, 0, 0.45), inset 0 1px 0 rgba(255, 255, 255, 0.18);
    }
    .lock-panel.hidden { display: none; }
    .lock-orb { width: 84px; height: 84px; border-radius: 50%; margin: 0 auto 14px; background: radial-gradient(circle at 35% 30%, #fff, #f0abfc 25%, #a855f7 55%, #4f46e5 100%); box-shadow: 0 0 40px rgba(232, 121, 249, 0.65), inset 0 0 24px rgba(255, 255, 255, 0.4); }
    .lock-orb.small { width: 34px; height: 34px; margin: 0; flex: 0 0 34px; box-shadow: 0 0 18px rgba(232, 121, 249, 0.55); }
    .lock-panel h2 { margin: 0 0 6px; font-size: 1.35rem; text-align: center; }
    .lock-hub-head h2, .lock-hub-head .lock-sub { text-align: left; }
    .lock-sub { margin: 0 0 14px; text-align: center; font-size: 0.86rem; opacity: 0.8; }
    .lock-steps { display: flex; flex-wrap: wrap; gap: 6px; justify-content: center; margin-bottom: 14px; }
    .lock-step { font-size: 0.66rem; font-weight: 700; letter-spacing: 0.05em; text-transform: uppercase; padding: 5px 9px; border-radius: 999px; border: 1px solid rgba(255, 255, 255, 0.2); background: rgba(255, 255, 255, 0.08); }
    .lock-step.active { background: linear-gradient(135deg, #e879f9, #818cf8); border-color: transparent; color: #fff; }
    .lock-panel label { display: grid; gap: 6px; font-size: 0.76rem; font-weight: 700; margin-bottom: 12px; }
    .lock-panel input { width: 100%; min-height: 44px; border-radius: 14px; border: 1px solid rgba(255, 255, 255, 0.22); background: rgba(8, 8, 24, 0.45); color: #f8f7ff; padding: 10px 12px; font: inherit; font-size: 0.9rem; }
    .lock-panel input::placeholder { color: rgba(248, 247, 255, 0.5); }
    .lock-pass { display: flex; gap: 8px; align-items: center; }
    .lock-pass input { flex: 1; min-width: 0; }
    .lock-pass button { min-height: 44px; border-radius: 14px; border: 1px solid rgba(255, 255, 255, 0.22); background: rgba(255, 255, 255, 0.1); color: #f8f7ff; padding: 0 12px; font-weight: 700; cursor: pointer; }
    .lock-primary { width: 100%; min-height: 46px; border: 0; border-radius: 16px; background: linear-gradient(135deg, #e879f9, #818cf8); color: #fff; font-weight: 800; font-size: 0.9rem; cursor: pointer; box-shadow: 0 12px 28px rgba(168, 85, 247, 0.35); }
    .lock-row { display: flex; flex-wrap: wrap; justify-content: space-between; gap: 8px; align-items: center; margin-top: 12px; }
    .lock-link { border: 0; background: none; color: #f0abfc; font: inherit; font-size: 0.78rem; font-weight: 700; cursor: pointer; padding: 6px 0; text-decoration: underline; }
    .lock-note { font-size: 0.68rem; opacity: 0.68; line-height: 1.3; }
    .lock-endpoint { margin-top: 12px; padding: 9px 11px; border-radius: 14px; background: rgba(8, 8, 24, 0.35); border: 1px solid rgba(255, 255, 255, 0.16); font-size: 0.76rem; }
    .lock-hub-head { display: flex; align-items: center; gap: 12px; margin-bottom: 14px; }
    .lock-newchat { width: 100%; min-height: 52px; border-radius: 18px; border: 1px solid rgba(255, 255, 255, 0.24); background: linear-gradient(135deg, rgba(232, 121, 249, 0.28), rgba(129, 140, 248, 0.28)); color: #fff; font: inherit; font-weight: 800; font-size: 0.95rem; cursor: pointer; margin-bottom: 12px; }
    .lock-tiles { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 8px; margin-bottom: 12px; }
    .lock-tile, .lock-quick { min-height: 44px; border-radius: 14px; border: 1px solid rgba(255, 255, 255, 0.2); background: rgba(255, 255, 255, 0.08); color: #f8f7ff; font: inherit; font-size: 0.78rem; font-weight: 700; cursor: pointer; padding: 8px 10px; }
    .lock-reply { min-height: 52px; padding: 11px 12px; border-radius: 14px; background: rgba(8, 8, 24, 0.38); border: 1px solid rgba(255, 255, 255, 0.16); font-size: 0.8rem; line-height: 1.4; margin-bottom: 12px; }
    .lock-dock { display: flex; justify-content: center; gap: 8px; }
    .lock-dock button { flex: 1; min-height: 40px; border-radius: 999px; border: 1px solid rgba(255, 255, 255, 0.2); background: rgba(255, 255, 255, 0.08); color: #f8f7ff; font: inherit; font-size: 0.76rem; font-weight: 700; cursor: pointer; }
    .lock-quick-cards { display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 8px; margin-bottom: 12px; }
    .lock-composer { display: flex; gap: 8px; margin-bottom: 10px; }
    .lock-composer input { flex: 1; min-width: 0; }
    .lock-composer button { min-height: 44px; border: 0; border-radius: 14px; padding: 0 14px; background: linear-gradient(135deg, #e879f9, #818cf8); color: #fff; font-weight: 800; cursor: pointer; }
    .lock-unlock-pill { width: 100%; min-height: 44px; border-radius: 999px; border: 1px solid rgba(240, 171, 252, 0.55); background: rgba(232, 121, 249, 0.16); color: #fff; font: inherit; font-weight: 800; cursor: pointer; }
    .lock-unlock-drawer { margin-top: 10px; padding: 12px; border-radius: 16px; background: rgba(8, 8, 24, 0.42); border: 1px solid rgba(255, 255, 255, 0.18); display: grid; gap: 8px; }
    .lock-unlock-drawer.hidden { display: none; }
    .lock-unlock-drawer form { display: flex; gap: 8px; }
    .lock-unlock-drawer input { flex: 1; min-width: 0; }
    .lock-unlock-drawer button[type="submit"] { min-height: 44px; border: 0; border-radius: 14px; padding: 0 14px; background: linear-gradient(135deg, #e879f9, #818cf8); color: #fff; font-weight: 800; cursor: pointer; }
    .lock-guard { padding: 12px 14px; border-radius: 18px; background: rgba(250, 204, 21, 0.16); border: 1px solid rgba(250, 204, 21, 0.45); color: #fef9c3; display: grid; gap: 3px; font-size: 0.78rem; }
    .lock-guard.hidden { display: none; }
    .lock-guard strong { font-size: 0.82rem; }
    .mood-tab {
      position: fixed; right: 0; top: 38%; z-index: 120; padding: 12px 8px;
      border-radius: 14px 0 0 14px; border: 1px solid rgba(255, 255, 255, 0.25);
      background: linear-gradient(135deg, #e879f9, #818cf8); color: #fff;
      font: inherit; font-size: 0.72rem; font-weight: 800; cursor: pointer;
    }
    .lock-shell[data-drawer-state="open"] .mood-tab { display: none; }
    .mood-drawer {
      position: fixed; top: 10%; right: 12px; width: min(340px, 88vw); z-index: 130;
      border-radius: 24px; padding: 16px; touch-action: pan-y;
      transition: transform 300ms var(--op-spring-soft);
      background: linear-gradient(150deg, rgba(255, 255, 255, 0.16), rgba(20, 16, 48, 0.72));
      border: 1px solid rgba(255, 255, 255, 0.24); color: #f8f7ff;
      backdrop-filter: blur(22px); box-shadow: 0 24px 70px rgba(0, 0, 0, 0.45);
    }
    .mood-drawer.is-docked { transform: translateX(calc(100% + 28px)); }
    .mood-drawer.is-dragging { transition: none; }
    .mood-head { display: flex; justify-content: space-between; align-items: center; gap: 10px; margin-bottom: 8px; }
    .mood-head strong { display: block; font-size: 1.6rem; line-height: 1; }
    .mood-label { font-size: 0.64rem; text-transform: uppercase; letter-spacing: 0.12em; opacity: 0.7; }
    .mood-head button {
      min-height: 36px; border-radius: 999px; border: 1px solid rgba(255, 255, 255, 0.22);
      background: rgba(255, 255, 255, 0.1); color: #f8f7ff; font: inherit;
      font-size: 0.72rem; font-weight: 700; cursor: pointer; padding: 0 12px;
    }
    .mood-spark-line { fill: none; stroke: #f0abfc; stroke-width: 2.4; stroke-linecap: round; stroke-linejoin: round; filter: drop-shadow(0 0 6px rgba(232, 121, 249, 0.6)); }
    .mood-spark-fill { fill: rgba(232, 121, 249, 0.16); }
    .mood-moment { display: flex; justify-content: space-between; gap: 8px; margin-top: 8px; padding: 8px 10px; border-radius: 12px; background: rgba(8, 8, 24, 0.35); border: 1px solid rgba(255, 255, 255, 0.12); font-size: 0.74rem; }
    .mood-moment span:last-child { opacity: 0.72; white-space: nowrap; }

    .nav-circle-shell {
      position: fixed; inset: 0; z-index: 110; pointer-events: none; color: #161b22;
    }
    .nav-circle-shell[data-enabled="false"] .nav-rows,
    .nav-circle-shell[data-enabled="false"] .nav-dock,
    .nav-circle-shell[data-enabled="false"] .nav-scrim { display: none; }
    .nav-rows {
      position: absolute; left: 50%; top: max(64px, 9vh); transform: translateX(-50%);
      width: min(430px, calc(100vw - 24px)); max-height: min(66vh, 540px); overflow-y: auto;
      display: grid; gap: 10px; padding: 12px; border-radius: 28px; pointer-events: auto;
      background: rgba(238, 241, 245, 0.88); border: 1px solid rgba(255, 255, 255, 0.72);
      box-shadow: 0 22px 60px rgba(4, 8, 20, 0.42); color: #161b22;
      backdrop-filter: blur(22px); -webkit-backdrop-filter: blur(22px);
    }
    .nav-rows[hidden] { display: none; }
    .nav-circle-shell[data-blur="off"] .nav-rows {
      backdrop-filter: none; -webkit-backdrop-filter: none; background: #eef1f5;
    }
    .nav-row {
      display: flex; align-items: center; gap: 12px; width: 100%; padding: 12px 14px;
      border-radius: 18px; border: 1px solid rgba(21, 28, 40, 0.08);
      background: rgba(255, 255, 255, 0.82); color: #161b22; font: inherit; text-align: left;
      cursor: pointer; box-shadow: 0 6px 16px rgba(20, 30, 55, 0.08);
      backdrop-filter: blur(16px); -webkit-backdrop-filter: blur(16px);
    }
    .nav-circle-shell[data-blur="off"] .nav-row {
      backdrop-filter: none; -webkit-backdrop-filter: none; background: #f7f9fc;
    }
    .nav-row-glyph {
      width: 36px; height: 36px; flex: 0 0 36px; border-radius: 12px; display: grid; place-items: center;
      font-size: 1rem; color: #0e7490; background: rgba(56, 242, 255, 0.18);
      border: 1px solid rgba(56, 242, 255, 0.38);
    }
    .nav-row-text { display: grid; gap: 2px; flex: 1; min-width: 0; }
    .nav-row-label { font-size: 0.86rem; font-weight: 700; }
    .nav-row-sub { font-size: 0.68rem; color: rgba(21, 28, 40, 0.68); line-height: 1.25; overflow-wrap: anywhere; }
    .nav-row-chevron { font-size: 1.25rem; line-height: 1; color: rgba(21, 28, 40, 0.45); flex-shrink: 0; }
    .nav-scrim {
      position: fixed; inset: auto 0 0 0; height: 230px; pointer-events: none;
      background: linear-gradient(to bottom, rgba(10, 15, 24, 0), rgba(8, 12, 20, 0.92));
    }
    .nav-scrim[hidden] { display: none; }
    .nav-dock {
      position: fixed; left: 0; right: 0; bottom: max(20px, env(safe-area-inset-bottom, 20px));
      display: flex; flex-direction: column; align-items: center; gap: 8px; z-index: 25; pointer-events: none;
    }
    .nav-circle {
      pointer-events: auto; width: 68px; height: 68px; border-radius: 999px;
      border: 2px solid rgba(173, 232, 255, 0.9);
      background: radial-gradient(circle at 50% 50%, rgba(12, 20, 34, 0.34), rgba(125, 211, 252, 0.3));
      box-shadow: 0 0 24px rgba(125, 211, 252, 0.65), inset 0 0 14px rgba(125, 211, 252, 0.35);
      touch-action: none; cursor: pointer; appearance: none; -webkit-appearance: none;
    }
    .nav-label {
      color: #d6dde6; font-size: 12px; letter-spacing: 0.02em; white-space: nowrap;
      pointer-events: none; text-shadow: 0 1px 8px rgba(0, 0, 0, 0.55);
    }
    .nav-status {
      position: fixed; left: 50%; transform: translateX(-50%);
      bottom: calc(max(20px, env(safe-area-inset-bottom, 20px)) + 106px);
      max-width: calc(100vw - 24px); padding: 7px 12px; border-radius: 999px;
      background: rgba(8, 12, 24, 0.82); border: 1px solid rgba(125, 211, 252, 0.35); color: #e6f4ff;
      font-size: 0.72rem; pointer-events: none; white-space: nowrap; overflow: hidden; text-overflow: ellipsis;
    }
    .nav-status:empty { display: none; }
    .nav-ai-sheet {
      position: fixed; left: 50%; transform: translateX(-50%);
      bottom: calc(max(20px, env(safe-area-inset-bottom, 20px)) + 108px);
      width: min(400px, calc(100vw - 24px)); max-height: 56vh; overflow-y: auto; z-index: 26;
      pointer-events: auto; display: grid; gap: 8px; padding: 14px; border-radius: 22px; color: #f4f7fb;
      background: linear-gradient(150deg, rgba(16, 22, 38, 0.96), rgba(8, 12, 24, 0.94));
      border: 1px solid rgba(125, 211, 252, 0.4); box-shadow: 0 24px 60px rgba(0, 0, 0, 0.5);
    }
    .nav-ai-sheet.hidden { display: none; }
    .nav-ai-head { display: flex; justify-content: space-between; align-items: center; gap: 10px; }
    .nav-ai-head strong { display: block; font-size: 0.86rem; }
    .nav-ai-endpoint { font-size: 0.68rem; color: #93c5fd; }
    .nav-ai-close {
      min-height: 34px; border-radius: 999px; border: 1px solid rgba(255, 255, 255, 0.22);
      background: rgba(255, 255, 255, 0.1); color: #f4f7fb; font: inherit; font-size: 0.72rem;
      font-weight: 700; cursor: pointer; padding: 0 12px;
    }
    .nav-ai-reply {
      padding: 9px 11px; border-radius: 14px; background: rgba(8, 8, 24, 0.45);
      border: 1px solid rgba(255, 255, 255, 0.14); font-size: 0.78rem; line-height: 1.4; overflow-wrap: anywhere;
    }
    .nav-ai-form { display: flex; gap: 8px; }
    .nav-ai-form input {
      flex: 1; min-width: 0; min-height: 42px; border-radius: 14px; border: 1px solid rgba(255, 255, 255, 0.22);
      background: rgba(8, 8, 24, 0.5); color: #f4f7fb; padding: 8px 10px; font: inherit; font-size: 0.82rem;
    }
    .nav-ai-form button {
      min-height: 42px; border: 0; border-radius: 14px; padding: 0 14px;
      background: linear-gradient(135deg, #38f2ff, #60a5fa); color: #06121c;
      font: inherit; font-weight: 800; cursor: pointer;
    }

    @media (max-width: 820px) {
      .hero-grid, .telemetry-body, .sheet-grid { grid-template-columns: 1fr; }
      .widget.wide { grid-column: span 1; }
      .radar { margin: 0 auto; }
      .quick-matrix { grid-template-columns: repeat(3, minmax(0, 1fr)); }
    }
    @media (max-width: 520px) {
      body { padding: 12px; }
      .topbar { padding: 12px; }
      .brand, .modes, .view-tabs { flex: 1 1 100%; }
      .mode-btn, .pill-btn { min-height: 40px; padding: 8px 12px; font-size: 0.78rem; }
      .hero-stage { height: 190px; }
      .quick-matrix { grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 6px; }
      .quick-tile { min-height: 62px; padding: 9px 4px; font-size: 0.64rem; }
      .quick-tile .q-icon { width: 24px; height: 24px; }
      .widget .pill-btn { min-height: 38px; }
      .scene-chip { min-height: 38px; padding: 8px 12px; }
      .stat-box { padding: 9px 10px; }
      .stat-box strong { font-size: 0.9rem; overflow-wrap: anywhere; }
      .modes { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); }
      .mode-btn { width: 100%; }
      .mode-apps-grid { grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 8px; }
      .mode-app { padding: 10px; gap: 8px; }
      .mode-app-icon { width: 32px; height: 32px; flex-basis: 32px; font-size: 0.64rem; }
      .mode-app-name { font-size: 0.74rem; }
      .mode-app-desc { font-size: 0.62rem; }
      .lock-panel { padding: 16px; border-radius: 22px; }
      .lock-quick-cards { grid-template-columns: 1fr; }
      .lock-orb { width: 68px; height: 68px; }
      .nav-rows { top: 56px; width: calc(100vw - 16px); padding: 8px; gap: 8px; border-radius: 22px; max-height: 62vh; }
      .nav-row { padding: 10px 11px; gap: 10px; border-radius: 15px; }
      .nav-row-glyph { width: 32px; height: 32px; flex-basis: 32px; font-size: 0.9rem; }
      .nav-row-label { font-size: 0.8rem; }
      .nav-row-sub { font-size: 0.62rem; }
      .nav-circle { width: 62px; height: 62px; }
      .nav-label { font-size: 11px; }
      .nav-ai-sheet { width: calc(100vw - 20px); padding: 12px; }
    }
    @media (max-width: 350px) {
      .stat-row { grid-template-columns: 1fr; }
      .nav-circle { width: 56px; height: 56px; }
      .nav-dock { bottom: 14px; }
      .nav-row { gap: 8px; padding: 9px 10px; }
      .nav-row-glyph { width: 28px; height: 28px; flex-basis: 28px; font-size: 0.82rem; }
      .nav-row-sub { font-size: 0.6rem; }
    }

    /* ---------- Desktop mode: dual-tone holographic clay shell ---------- */
    .op-desktop-shell { display: none; }
    /* Surface isolation: Phone HUD and Desktop Hub are gated by data-ui-mode. */
    body[data-ui-mode="desktop-hub"] .shell,
    body[data-ui-mode="desktop-hub"] .nav-circle-shell { display: none !important; }
    body[data-ui-mode="desktop-hub"] .op-desktop-shell { display: block; }
    body[data-ui-mode="phone-hud"] .op-desktop-shell { display: none !important; }
    body[data-mode="desktop"] {
      --accent: #38f2ff;
      --accent-2: #c4b5fd;
      padding: 12px;
      min-height: 100vh;
      background:
        radial-gradient(circle at 12% 8%, rgba(56, 242, 255, 0.18), transparent 36%),
        radial-gradient(circle at 88% 92%, rgba(192, 132, 252, 0.18), transparent 42%),
        linear-gradient(160deg, #0b1120 0%, #141d31 55%, #1b2742 100%);
    }
    body[data-mode="desktop"] .shell,
    body[data-mode="desktop"] .nav-circle-shell { display: none; }
    body[data-mode="desktop"] .op-desktop-shell { display: block; }
    body[data-mode="desktop"]::before { opacity: 0.42; }
    .op-desktop-frame {
      position: relative; max-width: 1560px; margin: 0 auto;
      min-height: calc(100vh - 24px); padding-bottom: 112px;
      display: grid; gap: 14px; align-content: start;
    }
    .op-desktop-topbar {
      position: sticky; top: 8px; z-index: 55;
      display: flex; flex-wrap: wrap; align-items: center; gap: 10px;
      padding: 9px 14px; border-radius: 20px;
      background: #E0121724;
      border: 1.5px solid rgba(56, 242, 255, 0.72);
      box-shadow: 0 14px 34px rgba(2, 6, 16, 0.46), inset 0 1px 0 rgba(255, 255, 255, 0.12), 0 0 24px rgba(56, 242, 255, 0.14);
      backdrop-filter: blur(20px); -webkit-backdrop-filter: blur(20px);
    }
    .op-topbar-nav { display: flex; align-items: center; gap: 6px; }
    .op-topbar-round {
      width: 38px; height: 38px; border-radius: 999px; border: 1px solid rgba(125, 211, 252, 0.3);
      background: linear-gradient(145deg, rgba(45, 60, 92, 0.82), rgba(16, 24, 42, 0.92));
      color: #e8f4ff; font: inherit; font-weight: 800; cursor: pointer;
      box-shadow: 4px 4px 10px rgba(2, 6, 16, 0.45), -3px -3px 8px rgba(96, 130, 190, 0.12);
      display: grid; place-items: center;
    }
    .op-topbar-round:hover { border-color: rgba(56, 242, 255, 0.8); box-shadow: 0 0 18px rgba(56, 242, 255, 0.32); }
    .op-topbar-brand { display: flex; align-items: baseline; gap: 8px; font-weight: 900; letter-spacing: 0.16em; font-size: 0.92rem; color: #f2f8ff; }
    .op-topbar-brand small { letter-spacing: 0.08em; font-weight: 700; font-size: 0.6rem; opacity: 0.65; text-transform: uppercase; }
    .op-topbar-status { margin-left: auto; display: flex; flex-wrap: wrap; align-items: center; gap: 7px; }
    .op-topbar-chip {
      display: inline-flex; align-items: center; gap: 6px; min-height: 32px; padding: 5px 11px; border-radius: 999px;
      border: 1px solid rgba(125, 211, 252, 0.26); background: rgba(10, 16, 30, 0.55); color: #dcecff;
      font-size: 0.68rem; font-weight: 800; letter-spacing: 0.05em; text-transform: uppercase; white-space: nowrap;
    }
    .op-topbar-chip .op-chip-dot { width: 7px; height: 7px; border-radius: 999px; background: #38f2ff; box-shadow: 0 0 9px #38f2ff; }
    .op-topbar-chip.is-busy { border-color: rgba(251, 191, 36, 0.6); color: #fde68a; }
    .op-topbar-chip.is-busy .op-chip-dot { background: #fbbf24; box-shadow: 0 0 9px #fbbf24; }
    .op-topbar-ultron {
      min-height: 36px; padding: 6px 14px; border-radius: 999px; cursor: pointer; font: inherit; font-weight: 900;
      font-size: 0.7rem; letter-spacing: 0.08em; color: #07121c; border: 1px solid rgba(196, 181, 253, 0.65);
      background: linear-gradient(135deg, #38f2ff 0%, #a5b4fc 55%, #c4b5fd 100%);
      box-shadow: 0 0 22px rgba(56, 242, 255, 0.35), 5px 5px 12px rgba(2, 6, 16, 0.38);
    }
    .op-topbar-ultron:hover { filter: brightness(1.06); }
    .op-desktop-main { display: grid; grid-template-columns: minmax(0, 1fr) 340px; gap: 14px; align-items: start; }
    .op-desktop-workspace {
      position: relative; min-height: calc(100vh - 218px); border-radius: 30px; overflow: hidden;
      border: 1.5px solid transparent;
      background:
        radial-gradient(circle at 16% 16%, rgba(56, 242, 255, 0.16), transparent 38%),
        radial-gradient(circle at 84% 82%, rgba(192, 132, 252, 0.16), transparent 42%),
        linear-gradient(155deg, #0c1220 0%, #141d31 52%, #1c2945 100%) padding-box,
        linear-gradient(135deg, rgba(56, 242, 255, 0.7), rgba(196, 181, 253, 0.62)) border-box;
      box-shadow: inset 0 0 90px rgba(56, 242, 255, 0.06), 0 22px 48px rgba(2, 6, 16, 0.42);
    }
    .op-desktop-workspace::before {
      content: ""; position: absolute; inset: 0; pointer-events: none; opacity: 0.55;
      background-image:
        linear-gradient(rgba(125, 211, 252, 0.05) 1px, transparent 1px),
        linear-gradient(90deg, rgba(125, 211, 252, 0.05) 1px, transparent 1px);
      background-size: 38px 38px;
    }
    .op-desktop-watermark {
      position: absolute; left: 22px; top: 18px; pointer-events: none; user-select: none;
      display: grid; gap: 4px; color: rgba(226, 240, 255, 0.72);
    }
    .op-desktop-watermark strong { font-size: 1.35rem; letter-spacing: 0.22em; font-weight: 900; }
    .op-desktop-watermark span { font-size: 0.68rem; letter-spacing: 0.16em; text-transform: uppercase; opacity: 0.66; }
    .op-desktop-shortcuts { position: absolute; left: 20px; top: 94px; display: grid; gap: 8px; z-index: 3; }
    .op-desktop-shortcut {
      display: flex; align-items: center; gap: 9px; padding: 8px 12px 8px 8px; border-radius: 16px; cursor: pointer;
      border: 1px solid rgba(125, 211, 252, 0.22); background: rgba(14, 22, 40, 0.58); color: #e9f3ff; font: inherit;
      font-size: 0.72rem; font-weight: 800; text-align: left; backdrop-filter: blur(14px); -webkit-backdrop-filter: blur(14px);
      box-shadow: 6px 8px 18px rgba(2, 6, 16, 0.3), inset 0 1px 0 rgba(255, 255, 255, 0.08);
    }
    .op-desktop-shortcut:hover { border-color: rgba(56, 242, 255, 0.75); }
    .op-desktop-shortcut-icon {
      width: 30px; height: 30px; border-radius: 11px; display: grid; place-items: center;
      background: linear-gradient(145deg, rgba(56, 242, 255, 0.24), rgba(192, 132, 252, 0.24)); color: #7df6ff;
      border: 1px solid rgba(125, 211, 252, 0.32); font-size: 0.68rem; font-weight: 900;
    }
    .op-desktop-windows { position: absolute; inset: 0; z-index: 5; pointer-events: none; }
    .op-desktop-window {
      position: absolute; min-width: 240px; min-height: 180px; pointer-events: auto;
      display: flex; flex-direction: column; overflow: hidden; border-radius: 24px; color: #eef5ff;
      background: linear-gradient(155deg, rgba(18, 26, 44, 0.96), rgba(24, 36, 62, 0.92));
      border: 1.5px solid rgba(125, 211, 252, 0.45);
      box-shadow: 0 24px 60px rgba(2, 6, 16, 0.62), inset 0 1px 0 rgba(255, 255, 255, 0.12), 0 0 26px rgba(56, 242, 255, 0.12);
      backdrop-filter: blur(18px); -webkit-backdrop-filter: blur(18px);
    }
    .op-desktop-window.is-minimized { display: none; }
    .op-desktop-window.is-dragging { transition: none; user-select: none; }
    .op-window-titlebar {
      display: flex; align-items: center; gap: 8px; padding: 10px 12px; cursor: grab; touch-action: none; user-select: none;
      background: linear-gradient(120deg, rgba(56, 242, 255, 0.14), rgba(192, 132, 252, 0.12));
      border-bottom: 1px solid rgba(125, 211, 252, 0.2);
    }
    .op-window-titlebar:active { cursor: grabbing; }
    .op-window-title { flex: 1; min-width: 0; font-size: 0.74rem; font-weight: 900; letter-spacing: 0.1em; text-transform: uppercase; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
    .op-window-actions { display: flex; gap: 5px; }
    .op-window-btn {
      width: 30px; height: 30px; border-radius: 999px; border: 1px solid rgba(125, 211, 252, 0.28);
      background: rgba(8, 14, 28, 0.55); color: #eaf4ff; font: inherit; font-weight: 900; cursor: pointer;
      display: grid; place-items: center; line-height: 1;
    }
    .op-window-btn:hover { border-color: rgba(56, 242, 255, 0.8); }
    .op-window-btn.is-close:hover { border-color: rgba(248, 113, 113, 0.85); color: #fecaca; }
    .op-window-body { flex: 1; min-height: 0; overflow: auto; padding: 12px; font-size: 0.76rem; line-height: 1.42; display: grid; gap: 10px; align-content: start; }
    .op-window-resize {
      position: absolute; right: 2px; bottom: 2px; width: 20px; height: 20px; cursor: nwse-resize; touch-action: none;
      background: linear-gradient(135deg, transparent 48%, rgba(125, 211, 252, 0.55) 50%, transparent 56%, transparent 68%, rgba(125, 211, 252, 0.4) 70%, transparent 76%);
    }
    .op-win-card { padding: 10px 12px; border-radius: 16px; background: rgba(255, 255, 255, 0.06); border: 1px solid rgba(125, 211, 252, 0.18); display: grid; gap: 6px; }
    .op-win-card strong { font-size: 0.78rem; }
    .op-win-muted { opacity: 0.72; font-size: 0.7rem; line-height: 1.35; }
    .op-win-row { display: flex; justify-content: space-between; align-items: center; gap: 8px; padding: 6px 0; border-top: 1px solid rgba(125, 211, 252, 0.12); font-size: 0.72rem; }
    .op-win-row:first-child { border-top: 0; }
    .op-win-row strong { font-weight: 800; text-align: right; }
    .op-win-actions { display: flex; flex-wrap: wrap; gap: 6px; }
    .op-win-btn {
      min-height: 34px; padding: 6px 11px; border-radius: 12px; border: 1px solid rgba(125, 211, 252, 0.28);
      background: rgba(10, 16, 30, 0.55); color: #e8f3ff; font: inherit; font-size: 0.7rem; font-weight: 800; cursor: pointer;
    }
    .op-win-btn:hover { border-color: rgba(56, 242, 255, 0.8); }
    .op-win-btn.is-active { background: linear-gradient(135deg, rgba(56, 242, 255, 0.28), rgba(196, 181, 253, 0.26)); border-color: rgba(56, 242, 255, 0.78); color: #f4fdff; box-shadow: 0 0 14px rgba(56, 242, 255, 0.25); }
    .op-win-btn.is-danger { border-color: rgba(248, 113, 113, 0.6); color: #fecaca; background: rgba(127, 29, 29, 0.38); }
    .op-win-form { display: flex; gap: 6px; flex-wrap: wrap; }
    .op-win-input {
      flex: 1 1 170px; min-width: 0; min-height: 36px; padding: 7px 10px; border-radius: 12px;
      border: 1px solid rgba(125, 211, 252, 0.3); background: rgba(6, 10, 22, 0.6); color: #eef6ff; font: inherit; font-size: 0.74rem;
    }
    .op-win-input::placeholder { color: rgba(220, 235, 255, 0.45); }
    .op-win-reply { padding: 9px 10px; border-radius: 13px; border: 1px solid rgba(125, 211, 252, 0.18); background: rgba(5, 9, 20, 0.48); font-size: 0.72rem; white-space: pre-wrap; overflow-wrap: anywhere; min-height: 18px; }
    .op-win-badge { display: inline-flex; align-items: center; gap: 5px; padding: 3px 8px; border-radius: 999px; border: 1px solid rgba(125, 211, 252, 0.28); background: rgba(56, 242, 255, 0.12); color: #a5f3fc; font-size: 0.64rem; font-weight: 800; }
    .op-win-badge.is-ok { color: #bbf7d0; border-color: rgba(74, 222, 128, 0.4); background: rgba(22, 101, 52, 0.28); }
    .op-win-badge.is-warn { color: #fde68a; border-color: rgba(251, 191, 36, 0.45); background: rgba(120, 53, 15, 0.35); }
    .op-desktop-rail { display: grid; gap: 14px; }
    .op-desktop-quick-panel {
      border-radius: 28px; padding: 16px;
      background: linear-gradient(155deg, #1b2438 0%, #111827 100%);
      border: 1px solid rgba(125, 211, 252, 0.22);
      box-shadow: inset 0 1px 0 rgba(255, 255, 255, 0.08), 0 18px 38px rgba(2, 6, 16, 0.38);
    }
    .op-desktop-panel-head { display: flex; justify-content: space-between; align-items: center; gap: 8px; margin-bottom: 12px; }
    .op-desktop-panel-head h2 { margin: 0; font-size: 0.74rem; letter-spacing: 0.14em; text-transform: uppercase; }
    .op-quick-grid { display: grid; grid-template-columns: repeat(4, minmax(0, 1fr)); gap: 12px 8px; }
    .op-quick-item { display: grid; justify-items: center; gap: 5px; min-width: 0; text-align: center; }
    .op_clay_circle_btn {
      width: 56px; height: 56px; border-radius: 999px; cursor: pointer; position: relative;
      display: grid; place-items: center; color: #e8f1ff; font: inherit; font-weight: 900; font-size: 0.72rem;
      background: linear-gradient(145deg, #2b3854 0%, #182033 100%);
      border: 1.5px solid rgba(125, 211, 252, 0.2);
      box-shadow: 8px 8px 16px rgba(4, 8, 18, 0.55), -6px -6px 14px rgba(96, 130, 190, 0.14), inset 2px 2px 4px rgba(255, 255, 255, 0.1);
      transition: transform 240ms var(--op-spring-snappy), opacity 220ms var(--op-ease-out);
    }
    .op_clay_circle_btn:hover { transform: translate3d(0, -2px, 0); border-color: rgba(56, 242, 255, 0.7); }
    .op_clay_circle_btn:active { transform: translate3d(0, 0, 0) scale(0.96); box-shadow: inset 5px 5px 10px rgba(4, 8, 18, 0.6), inset -3px -3px 8px rgba(96, 130, 190, 0.14); }
    .op_clay_circle_btn.is-active {
      color: #7df6ff; border-color: rgba(56, 242, 255, 0.92);
      box-shadow: 0 0 22px rgba(56, 242, 255, 0.42), inset 0 0 14px rgba(56, 242, 255, 0.2), 5px 5px 12px rgba(4, 8, 18, 0.45);
    }
    .op_clay_circle_btn.is-busy { color: #fde68a; border-color: rgba(251, 191, 36, 0.85); box-shadow: 0 0 20px rgba(251, 191, 36, 0.34), inset 0 0 12px rgba(251, 191, 36, 0.16); }
    .op-quick-glyph { font-size: 0.82rem; letter-spacing: 0.02em; }
    .op-quick-label { font-size: 0.58rem; font-weight: 800; color: #e3eeff; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; max-width: 100%; }
    .op-quick-state { font-size: 0.58rem; font-weight: 700; letter-spacing: 0.05em; text-transform: uppercase; color: rgba(190, 220, 250, 0.66); white-space: nowrap; }
    .op-desktop-rail-card {
      border-radius: 28px; padding: 16px; color: #151c2a;
      background: linear-gradient(160deg, #F5FFFFFF 0%, #DCE6F7 100%);
      border: 1px solid rgba(255, 255, 255, 0.92);
      box-shadow: 14px 18px 36px rgba(2, 6, 16, 0.34), inset 0 1px 0 #ffffff;
    }
    .op-rail-head { display: flex; justify-content: space-between; align-items: center; gap: 8px; }
    .op-rail-head h2 { margin: 0; font-size: 0.86rem; font-weight: 900; letter-spacing: 0.01em; }
    .op-rail-badge { padding: 3px 9px; border-radius: 999px; background: rgba(21, 28, 42, 0.09); border: 1px solid rgba(21, 28, 42, 0.12); font-size: 0.64rem; font-weight: 800; }
    .op-desktop-status-pill {
      margin: 10px 0 14px; padding: 10px 14px; border-radius: 22px; display: flex; justify-content: space-between; align-items: center; gap: 8px;
      background: linear-gradient(145deg, #25324C 0%, #141B2B 100%); color: #e8f4ff;
      box-shadow: inset 4px 4px 10px rgba(4, 8, 18, 0.55), inset -3px -3px 8px rgba(96, 130, 190, 0.16), 0 8px 18px rgba(10, 18, 36, 0.2);
      font-size: 0.7rem; font-weight: 800; letter-spacing: 0.03em;
    }
    .op-pill-item { display: inline-flex; align-items: center; gap: 5px; white-space: nowrap; }
    .op-pill-item strong { color: #7df6ff; font-weight: 900; }
    .op-pill-item.is-busy strong { color: #fde68a; }
    .op-rail-title { font-size: 0.64rem; font-weight: 900; letter-spacing: 0.12em; text-transform: uppercase; color: rgba(21, 28, 42, 0.58); margin: 12px 0 7px; }
    .op-notice-list { display: grid; gap: 7px; max-height: 232px; overflow-y: auto; padding-right: 2px; }
    .op-desktop-notice {
      display: flex; align-items: flex-start; gap: 9px; padding: 9px 10px; border-radius: 18px;
      background: rgba(255, 255, 255, 0.74); border: 1px solid rgba(255, 255, 255, 0.95);
      box-shadow: 0 8px 16px rgba(38, 56, 92, 0.12), inset 0 1px 0 #ffffff;
    }
    .op-notice-badge {
      width: 32px; height: 32px; flex: 0 0 32px; border-radius: 999px; display: grid; place-items: center;
      font-size: 0.6rem; font-weight: 900; color: #06121c;
      background: linear-gradient(145deg, #a5f3fc, #38bdf8);
      box-shadow: 4px 4px 9px rgba(30, 58, 95, 0.22), -3px -3px 7px rgba(255, 255, 255, 0.85);
    }
    .op-desktop-notice.tone-lavender .op-notice-badge { background: linear-gradient(145deg, #ddd6fe, #a78bfa); }
    .op-desktop-notice.tone-amber .op-notice-badge { background: linear-gradient(145deg, #fde68a, #f59e0b); }
    .op-desktop-notice.tone-red .op-notice-badge { background: linear-gradient(145deg, #fecaca, #f87171); }
    .op-notice-text { flex: 1; min-width: 0; display: grid; gap: 2px; }
    .op-notice-text strong { font-size: 0.74rem; line-height: 1.2; }
    .op-notice-meta { font-size: 0.58rem; font-weight: 800; letter-spacing: 0.08em; text-transform: uppercase; color: rgba(21, 28, 42, 0.5); }
    .op-notice-body { font-size: 0.68rem; line-height: 1.32; color: rgba(21, 28, 42, 0.78); overflow-wrap: anywhere; }
    .op-notice-dismiss {
      width: 26px; height: 26px; flex: 0 0 26px; border-radius: 999px; cursor: pointer; font: inherit; font-weight: 900;
      border: 1px solid rgba(21, 28, 42, 0.12); background: rgba(255, 255, 255, 0.7); color: #334155;
    }
    .op-notice-dismiss:hover { color: #b91c1c; border-color: rgba(185, 28, 28, 0.4); }
    .op-desktop-empty { padding: 12px; border-radius: 16px; background: rgba(255, 255, 255, 0.52); border: 1px dashed rgba(21, 28, 42, 0.18); font-size: 0.7rem; font-weight: 700; color: rgba(21, 28, 42, 0.64); text-align: center; }
    .op-schedule-list { display: grid; gap: 6px; }
    .op-desktop-schedule-row {
      display: flex; align-items: center; gap: 9px; padding: 7px 9px; border-radius: 16px;
      background: rgba(255, 255, 255, 0.66); border: 1px solid rgba(255, 255, 255, 0.9);
      box-shadow: 0 6px 12px rgba(38, 56, 92, 0.1);
    }
    .op-schedule-badge {
      width: 28px; height: 28px; flex: 0 0 28px; border-radius: 999px; display: grid; place-items: center;
      background: linear-gradient(145deg, #f8fafc, #cbd5e1); border: 1px solid rgba(21, 28, 42, 0.1);
      font-size: 0.64rem; font-weight: 900; color: #1e293b;
    }
    .op-schedule-text { flex: 1; min-width: 0; display: grid; gap: 1px; }
    .op-schedule-text strong { font-size: 0.7rem; }
    .op-schedule-text span { font-size: 0.6rem; color: rgba(21, 28, 42, 0.62); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
    .op-desktop-switch {
      width: 42px; height: 24px; flex: 0 0 42px; border-radius: 999px; cursor: pointer; border: 1px solid rgba(21, 28, 42, 0.14);
      background: rgba(21, 28, 42, 0.16); position: relative;
    }
    .op-desktop-switch::after {
      content: ""; position: absolute; top: 2px; left: 2px; width: 18px; height: 18px; border-radius: 999px;
      background: #ffffff; box-shadow: 0 2px 5px rgba(15, 23, 42, 0.25); transition: transform 220ms var(--op-spring-snappy);
    }
    .op-desktop-switch.is-on { background: linear-gradient(135deg, #38f2ff, #60a5fa); border-color: rgba(14, 116, 144, 0.35); }
    .op-desktop-switch.is-on::after { transform: translateX(18px); }
    .op-desktop-dock {
      position: fixed; left: calc(50% - 177px); bottom: max(16px, env(safe-area-inset-bottom, 16px)); transform: translateX(-50%); z-index: 70;
      display: flex; align-items: center; gap: 5px; padding: 8px 12px; border-radius: 28px;
      border: 1.5px solid rgba(56, 242, 255, 0.68);
      background: rgba(12, 18, 32, 0.8);
      backdrop-filter: blur(22px); -webkit-backdrop-filter: blur(22px);
      box-shadow: 0 20px 50px rgba(2, 6, 16, 0.55), inset 0 1px 0 rgba(255, 255, 255, 0.12), 0 0 28px rgba(56, 242, 255, 0.16);
      max-width: calc(100vw - 20px); overflow-x: auto; scrollbar-width: none;
    }
    .op-desktop-dock::-webkit-scrollbar { display: none; }
    .op-dock-app {
      min-width: 56px; display: grid; justify-items: center; gap: 3px; padding: 5px 7px; border-radius: 18px; cursor: pointer;
      border: 1px solid transparent; background: transparent; color: #e6f0ff; font: inherit; font-size: 0.58rem; font-weight: 800;
      letter-spacing: 0.03em; transition: transform 240ms var(--op-spring-snappy), opacity 220ms var(--op-ease-out);
    }
    .op-dock-app:hover { transform: translate3d(0, -2px, 0); background: rgba(56, 242, 255, 0.08); }
    .op-dock-app:active { transform: translate3d(0, 0, 0) scale(0.95); }
    .op-dock-app.is-open { background: rgba(56, 242, 255, 0.13); border-color: rgba(56, 242, 255, 0.4); }
    .op-dock-app.is-minimized { opacity: 0.72; }
    .op-dock-icon {
      width: 36px; height: 36px; border-radius: 13px; display: grid; place-items: center; font-size: 0.64rem; font-weight: 900; color: #dff8ff;
      background: linear-gradient(145deg, #263552 0%, #131c2e 100%);
      border: 1px solid rgba(125, 211, 252, 0.32);
      box-shadow: 5px 5px 11px rgba(2, 6, 16, 0.5), -3px -3px 8px rgba(96, 130, 190, 0.12), inset 0 1px 0 rgba(255, 255, 255, 0.14);
    }
    .op-dock-app.is-open .op-dock-icon { border-color: rgba(56, 242, 255, 0.9); box-shadow: 0 0 16px rgba(56, 242, 255, 0.42), inset 0 0 10px rgba(56, 242, 255, 0.16); color: #7df6ff; }
    .op-dock-divider { width: 1px; align-self: stretch; margin: 8px 3px; background: linear-gradient(to bottom, transparent, rgba(125, 211, 252, 0.35), transparent); }
    .op-dock-app.is-power .op-dock-icon {
      background: linear-gradient(145deg, #ff7a7a 0%, #b91c1c 100%); color: #fff5f5;
      border-color: rgba(255, 180, 180, 0.68); box-shadow: 0 0 18px rgba(248, 113, 113, 0.5), inset 0 1px 0 rgba(255, 255, 255, 0.22);
    }
    .op-desktop-ultron-drawer {
      position: fixed; top: 76px; right: 16px; width: min(360px, calc(100vw - 24px)); max-height: calc(100vh - 190px); overflow-y: auto; z-index: 80;
      border-radius: 26px; padding: 14px; display: grid; gap: 10px; color: #eef5ff;
      background: linear-gradient(160deg, rgba(19, 28, 48, 0.98), rgba(10, 16, 30, 0.98));
      border: 1.5px solid rgba(196, 181, 253, 0.52);
      box-shadow: 0 28px 70px rgba(0, 0, 0, 0.55), 0 0 26px rgba(196, 181, 253, 0.18);
    }
    .op-desktop-ultron-drawer.hidden { display: none; }
    .op-ultron-head { display: flex; justify-content: space-between; align-items: center; gap: 8px; }
    .op-ultron-head strong { display: block; font-size: 0.82rem; letter-spacing: 0.1em; }
    .op-ultron-head span { font-size: 0.64rem; color: #a5b4fc; overflow-wrap: anywhere; }
    .op-desktop-ultron-status { padding: 8px 10px; border-radius: 13px; border: 1px solid rgba(125, 211, 252, 0.2); background: rgba(5, 9, 20, 0.48); font-size: 0.68rem; color: #cbd5e1; }
    .op-desktop-ultron-reply { padding: 9px 10px; border-radius: 13px; border: 1px solid rgba(125, 211, 252, 0.2); background: rgba(5, 9, 20, 0.48); font-size: 0.72rem; line-height: 1.4; white-space: pre-wrap; overflow-wrap: anywhere; min-height: 34px; }
    .op-ultron-form { display: flex; gap: 6px; }
    .op-ultron-form input { flex: 1; min-width: 0; }
    .op-desktop-api-error {
      padding: 9px 12px; border-radius: 14px; border: 1px solid rgba(248, 113, 113, 0.6);
      background: rgba(127, 29, 29, 0.78); color: #fee2e2; font-size: 0.7rem; font-weight: 700; overflow-wrap: anywhere;
    }
    .op-desktop-api-error.hidden { display: none; }
    @media (min-width: 981px) {
      body[data-mode="desktop"] { overflow: hidden; height: 100vh; }
      .op-desktop-frame { height: calc(100vh - 24px); min-height: 0; padding-bottom: 100px; grid-template-rows: auto minmax(0, 1fr); align-content: stretch; }
      .op-desktop-main { min-height: 0; align-items: stretch; }
      .op-desktop-workspace { min-height: 0; height: 100%; }
      .op-desktop-rail { min-height: 0; overflow-y: auto; align-content: start; padding-right: 2px; scrollbar-width: thin; scrollbar-color: rgba(125, 211, 252, 0.35) transparent; }
    }
    @media (max-width: 980px) {
      .op-desktop-main { grid-template-columns: 1fr; }
      .op-desktop-workspace { min-height: 480px; }
      .op-desktop-rail { grid-template-columns: repeat(2, minmax(0, 1fr)); align-items: start; }
      .op-desktop-dock { left: 50%; }
    }
    @media (max-width: 720px) {
      .op-desktop-rail { grid-template-columns: 1fr; }
    }
    @media (max-width: 520px) {
      body[data-mode="desktop"] { padding: 8px; }
      .op-desktop-topbar { padding: 8px 10px; border-radius: 18px; gap: 7px; }
      .op-topbar-brand { font-size: 0.78rem; letter-spacing: 0.1em; }
      .op-topbar-brand small { display: none; }
      .op-topbar-chip { min-height: 28px; padding: 4px 8px; font-size: 0.58rem; }
      .op-topbar-ultron { min-height: 32px; padding: 5px 10px; font-size: 0.62rem; }
      .op-desktop-workspace { min-height: 430px; border-radius: 24px; }
      .op-desktop-shortcuts { position: static; padding: 12px; grid-template-columns: repeat(2, minmax(0, 1fr)); }
      .op-desktop-window { min-width: 220px; border-radius: 20px; }
      .op-desktop-quick-panel, .op-desktop-rail-card { padding: 13px; border-radius: 22px; }
      .op-quick-grid { grid-template-columns: repeat(4, minmax(0, 1fr)); gap: 10px 6px; }
      .op_clay_circle_btn { width: 50px; height: 50px; }
      .op-quick-label { font-size: 0.6rem; }
      .op-quick-state { font-size: 0.52rem; }
      .op-desktop-dock { bottom: max(10px, env(safe-area-inset-bottom, 10px)); padding: 6px 8px; gap: 3px; border-radius: 24px; }
      .op-dock-app { min-width: 48px; padding: 4px 4px; font-size: 0.52rem; }
      .op-dock-icon { width: 32px; height: 32px; font-size: 0.58rem; }
      .op-desktop-ultron-drawer { top: 64px; right: 8px; }
    }
    /* ---------- Desktop replica: telemetry bar, quick-launch rail, crystal drawer, tactical controls ---------- */
    .op-topbar-brand { flex-direction: column; align-items: flex-start; gap: 1px; line-height: 1.1; }
    .op-topbar-mode { font-size: 0.92rem; letter-spacing: 0.16em; }
    .op-topbar-brand small { font-size: 0.52rem; letter-spacing: 0.18em; opacity: 0.66; }
    .op-topbar-media { display: inline-flex; align-items: center; gap: 6px; min-height: 32px; max-width: 190px; padding: 5px 11px; border-radius: 999px; border: 1px solid rgba(196, 181, 253, 0.38); background: rgba(10, 16, 30, 0.58); color: #ecd9ff; font: inherit; font-size: 0.64rem; font-weight: 800; cursor: pointer; white-space: nowrap; overflow: hidden; }
    .op-topbar-media:hover { border-color: rgba(240, 171, 252, 0.8); }
    .op-media-eq { flex: 0 0 auto; color: #f0abfc; font-size: 0.6rem; letter-spacing: -1px; animation: opEqPulse 1.3s ease-in-out infinite; }
    .op-media-track { overflow: hidden; text-overflow: ellipsis; }
    @keyframes opEqPulse { 0%, 100% { opacity: 1; } 50% { opacity: 0.4; } }
    .op-topbar-power { border-color: rgba(74, 222, 128, 0.45); color: #c7f9d4; }
    .op-topbar-power .op-chip-dot { background: #4ade80; box-shadow: 0 0 9px #4ade80; }
    .op-desktop-main { grid-template-columns: 78px minmax(0, 1fr) 340px; }
    .op-desktop-left-rail { position: relative; z-index: 6; align-self: start; display: grid; gap: 8px; padding: 9px 7px; border-radius: 24px; background: rgba(10, 16, 30, 0.76); border: 1.5px solid rgba(56, 242, 255, 0.38); box-shadow: 0 18px 38px rgba(2, 6, 16, 0.42), inset 0 1px 0 rgba(255, 255, 255, 0.1); backdrop-filter: blur(16px); -webkit-backdrop-filter: blur(16px); }
    .op-left-rail-title { text-align: center; font-size: 0.48rem; font-weight: 900; letter-spacing: 0.12em; text-transform: uppercase; color: rgba(165, 243, 252, 0.7); padding: 2px 0 4px; border-bottom: 1px solid rgba(125, 211, 252, 0.16); }
    .op-desktop-shortcuts { position: static; left: auto; top: auto; z-index: auto; display: grid; gap: 7px; padding: 0; }
    .op-desktop-shortcut { flex-direction: column; align-items: center; justify-content: center; gap: 4px; padding: 7px 3px; border-radius: 17px; text-align: center; font-size: 0.52rem; line-height: 1.15; min-width: 0; }
    .op-desktop-shortcut span:last-child { max-width: 100%; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
    .op-desktop-shortcut-icon { width: 34px; height: 34px; flex: 0 0 34px; border-radius: 12px; font-size: 0.58rem; }
    .op-desktop-shortcut.is-open { border-color: rgba(56, 242, 255, 0.8); box-shadow: 0 0 16px rgba(56, 242, 255, 0.24); }
    .op-desktop-workspace { isolation: isolate; }
    .op-desktop-scene { position: absolute; inset: 0; z-index: 0; overflow: hidden; pointer-events: none; }
    .op-desktop-watermark { z-index: 3; }
    .op-desktop-telemetry-badge { position: absolute; right: 18px; top: 18px; z-index: 4; display: inline-flex; align-items: center; gap: 7px; padding: 7px 12px; border-radius: 999px; border: 1px solid rgba(74, 222, 128, 0.5); background: rgba(6, 18, 16, 0.72); color: #c8ffe0; font-size: 0.64rem; font-weight: 900; letter-spacing: 0.08em; text-transform: uppercase; box-shadow: 0 0 18px rgba(74, 222, 128, 0.22); }
    .op-telemetry-dot { width: 8px; height: 8px; border-radius: 999px; background: #4ade80; box-shadow: 0 0 10px #4ade80; animation: opPulseDot 1.6s ease-in-out infinite; }
    @keyframes opPulseDot { 50% { opacity: 0.4; transform: scale(0.85); } }
    .op-workspace-tabs { position: absolute; left: 50%; top: 18px; transform: translateX(-50%); z-index: 4; display: flex; gap: 4px; padding: 4px; border-radius: 999px; border: 1px solid rgba(125, 211, 252, 0.28); background: rgba(8, 14, 28, 0.72); backdrop-filter: blur(14px); -webkit-backdrop-filter: blur(14px); }
    .op-workspace-tab { border: 0; border-radius: 999px; padding: 6px 11px; background: transparent; color: #cfe6ff; font: inherit; font-size: 0.58rem; font-weight: 900; letter-spacing: 0.06em; text-transform: uppercase; cursor: pointer; white-space: nowrap; }
    .op-workspace-tab:hover { color: #fff; }
    .op-workspace-tab.is-active { color: #06111e; background: linear-gradient(135deg, #38f2ff, #c4b5fd); box-shadow: 0 0 14px rgba(56, 242, 255, 0.32); }
    .op-scene-sun, .op-scene-skyline, .op-scene-grid, .op-scene-stars, .op-scene-nebula { position: absolute; inset: 0; opacity: 0; transition: opacity 0.35s ease; }
    .op-scene-sun { background: radial-gradient(circle at 74% 30%, #ff4fd8 0%, #ff8a3d 18%, rgba(255, 79, 216, 0.32) 30%, transparent 52%); }
    .op-scene-skyline { background: linear-gradient(to top, rgba(4, 8, 20, 0.98) 0%, rgba(5, 10, 26, 0.9) 17%, transparent 17.5%), repeating-linear-gradient(90deg, rgba(7, 12, 30, 0.95) 0px, rgba(7, 12, 30, 0.95) 22px, transparent 22px, transparent 34px); background-size: 100% 100%, 100% 44%; background-position: center bottom; background-repeat: no-repeat; mask-image: linear-gradient(to top, #000 0 45%, transparent 82%); -webkit-mask-image: linear-gradient(to top, #000 0 45%, transparent 82%); }
    .op-scene-grid { inset: auto 0 0 0; height: 46%; background-image: linear-gradient(rgba(56, 242, 255, 0.42) 1px, transparent 1px), linear-gradient(90deg, rgba(255, 79, 216, 0.36) 1px, transparent 1px); background-size: 46px 30px; transform: perspective(420px) rotateX(62deg); transform-origin: center bottom; }
    .op-scene-stars { background-image: radial-gradient(1.5px 1.5px at 20px 30px, #fff, transparent), radial-gradient(1px 1px at 90px 80px, #bfe9ff, transparent), radial-gradient(1.5px 1.5px at 140px 46px, #ffd6fb, transparent), radial-gradient(1px 1px at 62px 132px, #fff, transparent); background-size: 180px 170px; }
    .op-scene-nebula { background: radial-gradient(circle at 24% 26%, rgba(56, 242, 255, 0.34), transparent 42%), radial-gradient(circle at 78% 34%, rgba(255, 79, 216, 0.34), transparent 44%), radial-gradient(circle at 58% 82%, rgba(147, 51, 234, 0.42), transparent 50%), radial-gradient(circle at 12% 84%, rgba(59, 130, 246, 0.34), transparent 46%); }
    .op-desktop-workspace[data-desktop-workspace="cyberpunk-tokyo"] .op-scene-sun,
    .op-desktop-workspace[data-desktop-workspace="cyberpunk-tokyo"] .op-scene-skyline { opacity: 1; }
    .op-desktop-workspace[data-desktop-workspace="cyberpunk-tokyo"] .op-scene-grid { opacity: 0.86; }
    .op-desktop-workspace[data-desktop-workspace="rgb-galaxy"] .op-scene-stars { opacity: 0.95; }
    .op-desktop-workspace[data-desktop-workspace="rgb-galaxy"] .op-scene-nebula { opacity: 0.95; }
    .op-desktop-workspace[data-desktop-workspace="rgb-galaxy"] { background: radial-gradient(circle at 24% 26%, rgba(56, 242, 255, 0.16), transparent 40%), radial-gradient(circle at 78% 34%, rgba(255, 79, 216, 0.16), transparent 42%), linear-gradient(155deg, #080b1c 0%, #140b2c 52%, #1d113d 100%) padding-box, linear-gradient(135deg, rgba(56, 242, 255, 0.7), rgba(255, 79, 216, 0.62)) border-box; }
    .op-desktop-windows { z-index: 5; }
    .op-desktop-app-drawer { position: absolute; inset: 0; z-index: 30; display: grid; place-items: center; padding: 14px; background: rgba(4, 8, 18, 0.62); backdrop-filter: blur(14px); -webkit-backdrop-filter: blur(14px); }
    .op-desktop-app-drawer.hidden { display: none; }
    .op-drawer-card { width: min(680px, 100%); max-height: 100%; overflow-y: auto; display: grid; gap: 10px; padding: 16px; border-radius: 28px; background: linear-gradient(155deg, rgba(20, 30, 54, 0.98), rgba(9, 14, 30, 0.98)); border: 1.5px solid rgba(56, 242, 255, 0.52); box-shadow: 0 30px 80px rgba(0, 0, 0, 0.6), 0 0 30px rgba(56, 242, 255, 0.16); color: #eef5ff; }
    .op-drawer-head { display: flex; justify-content: space-between; align-items: center; gap: 10px; }
    .op-drawer-head strong { display: block; font-size: 0.82rem; letter-spacing: 0.14em; }
    .op-drawer-head span { display: block; margin-top: 2px; font-size: 0.6rem; color: #9fd8ff; }
    .op-drawer-search { width: 100%; min-height: 40px; padding: 8px 12px; border-radius: 15px; border: 1px solid rgba(125, 211, 252, 0.32); background: rgba(4, 8, 20, 0.62); color: #eef6ff; font: inherit; font-size: 0.74rem; }
    .op-drawer-tabs { display: flex; flex-wrap: wrap; gap: 6px; }
    .op-drawer-tab { padding: 6px 11px; border-radius: 999px; border: 1px solid rgba(125, 211, 252, 0.26); background: rgba(10, 16, 30, 0.55); color: #cfe6ff; font: inherit; font-size: 0.58rem; font-weight: 900; letter-spacing: 0.06em; text-transform: uppercase; cursor: pointer; }
    .op-drawer-tab.is-active { color: #06111e; background: linear-gradient(135deg, #38f2ff, #c4b5fd); border-color: transparent; }
    .op-drawer-grid { display: grid; grid-template-columns: repeat(4, minmax(0, 1fr)); gap: 12px 6px; padding: 6px 2px 2px; }
    .op-crystal-tile { width: 78px; height: 78px; margin: 12px auto; padding: 0; transform: rotate(45deg); transform-origin: 50% 50%; border-radius: 20px; border: 1.5px solid rgba(125, 211, 252, 0.48); background: linear-gradient(145deg, rgba(56, 242, 255, 0.2), rgba(192, 132, 252, 0.18)); color: #eef8ff; cursor: pointer; font: inherit; box-shadow: 8px 8px 18px rgba(2, 6, 16, 0.46), -4px -4px 12px rgba(96, 130, 190, 0.14), inset 0 1px 0 rgba(255, 255, 255, 0.24); transition: transform 260ms var(--op-spring-snappy), opacity 220ms var(--op-ease-out); }
    .op-crystal-tile:hover { transform: rotate(45deg) translate3d(0, 0, 0) scale(1.06); border-color: rgba(56, 242, 255, 0.95); box-shadow: 0 0 24px rgba(56, 242, 255, 0.4), inset 0 1px 0 rgba(255, 255, 255, 0.3); }
    .op-crystal-tile:active { transform: rotate(45deg) translate3d(0, 0, 0) scale(0.94); }
    .op-crystal-inner { width: 100%; height: 100%; transform: rotate(-45deg); display: grid; place-items: center; align-content: center; gap: 1px; padding: 6px; text-align: center; }
    .op-crystal-inner strong { font-size: 0.74rem; font-weight: 900; color: #7df6ff; }
    .op-crystal-inner span { font-size: 0.5rem; font-weight: 800; line-height: 1.1; max-width: 72px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
    .op-crystal-inner small { font-size: 0.44rem; font-weight: 700; color: rgba(203, 225, 255, 0.66); text-transform: uppercase; letter-spacing: 0.04em; }
    .op-drawer-empty { padding: 14px; text-align: center; font-size: 0.7rem; font-weight: 800; color: rgba(220, 235, 255, 0.66); }
    .op-drawer-empty.hidden { display: none; }
    .op-tactical-sliders { display: grid; gap: 9px; margin-bottom: 12px; padding: 10px 11px; border-radius: 18px; background: rgba(8, 14, 28, 0.44); border: 1px solid rgba(125, 211, 252, 0.18); }
    .op-slider-row { display: grid; grid-template-columns: 62px minmax(0, 1fr) 40px; align-items: center; gap: 8px; font-size: 0.62rem; font-weight: 800; color: #dcecff; }
    .op-slider-row input[type="range"] { width: 100%; accent-color: #38f2ff; cursor: pointer; }
    .op-slider-row strong { text-align: right; color: #7df6ff; font-size: 0.62rem; }
    .op-desktop-dock { left: 50%; }
    .op-terminal-output { min-height: 150px; max-height: 210px; overflow: auto; padding: 10px; border-radius: 14px; border: 1px solid rgba(125, 211, 252, 0.2); background: rgba(3, 7, 16, 0.72); color: #bdf7d6; font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace; font-size: 0.68rem; line-height: 1.45; white-space: pre-wrap; overflow-wrap: anywhere; }
    .op-terminal-form { display: flex; gap: 6px; }
    .op-store-grid, .op-vm-grid { display: grid; gap: 8px; }
    .op-store-card, .op-vm-card { display: grid; gap: 5px; padding: 10px 11px; border-radius: 15px; background: rgba(255, 255, 255, 0.06); border: 1px solid rgba(125, 211, 252, 0.18); }
    .op-store-head { display: flex; justify-content: space-between; align-items: center; gap: 8px; }
    .op-store-head strong { font-size: 0.76rem; }
    @media (max-width: 1180px) {
      .op-desktop-main { grid-template-columns: 72px minmax(0, 1fr) 310px; }
      .op-workspace-tabs { top: auto; bottom: 16px; }
    }
    @media (max-width: 980px) {
      .op-desktop-main { grid-template-columns: 1fr; }
      .op-desktop-left-rail { display: block; padding: 7px; }
      .op-left-rail-title { display: none; }
      .op-desktop-shortcuts { display: flex; gap: 7px; overflow-x: auto; scrollbar-width: none; }
      .op-desktop-shortcut { flex: 1 0 70px; }
      .op-workspace-tabs { top: 14px; bottom: auto; }
      .op-desktop-workspace { min-height: 540px; }
    }
    @media (max-width: 720px) {
      .op-drawer-grid { grid-template-columns: repeat(3, minmax(0, 1fr)); }
      .op-topbar-media { max-width: 140px; }
    }
    @media (max-width: 520px) {
      .op-desktop-shortcut { padding: 6px 4px; }
      .op-desktop-workspace { min-height: 520px; }
      .op-desktop-telemetry-badge { right: 10px; top: 10px; padding: 5px 8px; font-size: 0.54rem; }
      .op-desktop-watermark { left: 14px; top: 12px; }
      .op-desktop-watermark strong { font-size: 1.02rem; }
      .op-workspace-tabs { left: 10px; right: 10px; transform: none; top: auto; bottom: 10px; justify-content: center; }
      .op-workspace-tab { padding: 5px 8px; font-size: 0.52rem; }
      .op-drawer-grid { grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 8px 0; }
      .op-crystal-tile { width: 64px; height: 64px; margin: 9px auto; border-radius: 17px; }
      .op-crystal-inner span { font-size: 0.44rem; max-width: 58px; }
      .op-crystal-inner strong { font-size: 0.64rem; }
      .op-crystal-inner small { display: none; }
      .op-desktop-dock { left: 50%; }
      .op-tactical-sliders { padding: 8px 9px; }
    }
    /* overpulse-spring-motion-v2.6 */
    .is-springing { will-change: transform, opacity; }
    .op-desktop-window, .op-desktop-app-drawer, .op-shell-surface {
      backface-visibility: hidden; -webkit-backface-visibility: hidden;
    }
    /* The app drawer overlay fades with opacity only; no stacked animated blur. */
    .op-desktop-app-drawer { background: rgba(4, 8, 18, 0.86); backdrop-filter: none; -webkit-backdrop-filter: none; }
    .op-drawer-card { transform-origin: 50% 58%; }
    .op-desktop-window { transform-origin: 50% 45%; }
    .op-drawer-tab, .op-workspace-tab, .op-topbar-round, .op-topbar-ultron, .op-win-btn, .scene-chip {
      transition: transform 240ms var(--op-spring-snappy), opacity 220ms var(--op-ease-out);
    }
    .op-drawer-tab:hover, .op-workspace-tab:hover, .op-topbar-round:hover, .op-topbar-ultron:hover, .op-win-btn:hover, .scene-chip:hover {
      transform: translate3d(0, -1px, 0);
    }
    .op-drawer-tab:active, .op-workspace-tab:active, .op-topbar-round:active, .op-topbar-ultron:active, .op-win-btn:active, .scene-chip:active {
      transform: translate3d(0, 0, 0) scale(0.96);
    }
    @media (prefers-reduced-motion: reduce) {
      *, *::before, *::after {
        animation-duration: 0.001ms !important;
        animation-iteration-count: 1 !important;
        transition-duration: 0.001ms !important;
        scroll-behavior: auto !important;
      }
      .is-springing { will-change: auto !important; }
    }
  
/* overpulse-desktop-polish-v2 */
body[data-ui-mode="phone-hud"] .op-desktop-shell{display:none !important;}
body[data-ui-mode="desktop-hub"] .op-phone-hud{display:none !important;}
@media (min-width:981px){body[data-ui-mode="desktop-hub"],body[data-mode="desktop"]{height:100dvh;overscroll-behavior:none;}}
.op-notice-list,.op-desktop-rail,.op-schedule-list{overscroll-behavior:contain;}
</style>
</head>
<body data-mode="auto" data-ui-mode="phone-hud">
  <div class="shell">
    <header class="topbar">
      <div class="brand">
        <strong>OVERPULSE OS</strong>
        <span class="muted" id="mode-subtitle">• Auto Mode</span>
        <small twilight frost • local only</small>
      </div>
      <div class="modes" id="mode-buttons"></div>
      <div class="view-tabs">
        <button class="pill-btn" id="tab-home">Home</button>
        <button class="pill-btn" id="tab-big">Big Picture</button>
        <button class="pill-btn" id="tab-desktop" type="button">Desktop</button>
        <button class="pill-btn" id="tab-nav" type="button">Navigation</button>
        <button class="pill-btn" id="toggle-blur" type="button" aria-pressed="true">Blur: ON</button>
      </div>
    </header>

    <div class="api-error hidden" id="api-error" role="alert" aria-live="assertive"></div>

    <section class="hero-grid" id="hero-section">
      <div class="card dark-card hero-card">
        <div class="hero-stage">
          <svg viewBox="0 0 120 120" aria-hidden="true">
            <defs>
              <linearGradient id="isoTop" x1="0" y1="0" x2="1" y2="1">
                <stop offset="0%" stop-color="#f8fafc" />
                <stop offset="100%" stop-color="#93c5fd" />
              </linearGradient>
              <linearGradient id="isoLeft" x1="0" y1="0" x2="0" y2="1">
                <stop offset="0%" stop-color="#60a5fa" />
                <stop offset="100%" stop-color="#1d4ed8" />
              </linearGradient>
              <linearGradient id="isoRight" x1="0" y1="0" x2="0" y2="1">
                <stop offset="0%" stop-color="#38bdf8" />
                <stop offset="100%" stop-color="#0e7490" />
              </linearGradient>
              <radialGradient id="isoGlow" cx="50%" cy="40%" r="50%">
                <stop offset="0%" stop-color="#fde68a" stop-opacity="0.95" />
                <stop offset="100%" stop-color="#f59e0b" stop-opacity="0.2" />
              </radialGradient>
            </defs>
            <circle cx="92" cy="24" r="13" fill="url(#isoGlow)" />
            <polygon points="60,64 108,86 60,108 12,86" fill="rgba(125,211,252,0.18)" stroke="rgba(125,211,252,0.65)" stroke-width="1.2" />
            <polygon points="60,72 94,88 60,103 26,88" fill="rgba(15,23,42,0.42)" stroke="rgba(125,211,252,0.38)" stroke-width="1" />
            <polygon points="60,30 82,41 60,52 38,41" fill="url(#isoTop)" />
            <polygon points="38,41 60,52 60,83 38,72" fill="url(#isoLeft)" opacity="0.92" />
            <polygon points="82,41 60,52 60,83 82,72" fill="url(#isoRight)" opacity="0.88" />
            <polygon points="60,37 72,43 60,49 48,43" fill="rgba(255,255,255,0.55)" />
            <polygon points="26,50 44,59 26,68 8,59" fill="rgba(191,219,254,0.22)" stroke="rgba(191,219,254,0.65)" stroke-width="0.9" />
            <polygon points="94,46 110,54 94,62 78,54" fill="rgba(125,211,252,0.2)" stroke="rgba(125,211,252,0.65)" stroke-width="0.9" />
            <polygon points="94,39 110,47 94,55 78,47" fill="rgba(224,242,254,0.28)" />
            <circle cx="60" cy="66" r="4.5" fill="#fef3c7" opacity="0.95" />
            <circle cx="60" cy="24" r="2.2" fill="#e0f2fe" opacity="0.85" />
          </svg>
        </div>
        <div class="row">
          <div>
            <div class="muted">Active Surface</div>
            <strong id="surface-label">Home Screen</strong>
          </div>
          <span class="badge" id="guard-pill">Guard: ?</span>
        </div>
        <div class="hero-meta">
          <span class="chip">Twilight Isometric</span>
          <span class="chip" id="hero-mode-chip">Auto Mode</span>
          <span class="chip" id="hero-role-chip">6 roles ready</span>
        </div>
      </div>

      <div class="card frosted-light quick-card">
        <div class="row" style="margin-bottom:10px;">
          <div>
            <strong>Music / Relax Deck</strong>
            <div class="muted">Light frosted quick controls</div>
          </div>
          <span class="badge">Endpoint: 8081</span>
        </div>
        <p class="muted" style="margin:0 0 12px;">Syncs with os_modes.json, overpulse-game-handoff, and Home / Big Picture widgets.</p>
        <div class="quick-actions">
          <button class="pill-btn" type="button" data-mode-quick="relax">Relax / Music</button>
          <button class="pill-btn" type="button" data-mode-quick="gaming">Gaming HUD</button>
        </div>
        <div class="quick-matrix" id="quick-toggles">
          <button class="quick-tile" type="button" data-quick="blur"><span class="q-icon">◐</span><span>Frost Blur</span></button>
          <button class="quick-tile" type="button" data-quick="home"><span class="q-icon">▦</span><span>Home Deck</span></button>
          <button class="quick-tile" type="button" data-quick="big"><span class="q-icon">▣</span><span>Big Picture</span></button>
          <button class="quick-tile" type="button" data-quick="auto"><span class="q-icon">◈</span><span>Auto Scene</span></button>
          <button class="quick-tile" type="button" data-quick="relax"><span class="q-icon">♪</span><span>Relax Scene</span></button>
          <button class="quick-tile" type="button" data-quick="gaming"><span class="q-icon">⚡</span><span>Gaming Scene</span></button>
        </div>
      </div>
    </section>

    <section class="card" id="widgets-section">
      <div class="section-head">
        <div>
          <h2>Customizable Widgets</h2>
          <div class="muted">Translucent diorama cards with placement controls</div>
        </div>
        <span class="muted" id="widget-count">0 shown</span>
      </div>
      <div class="widgets-grid" id="widgets-grid"></div>
    </section>

    <section class="card telemetry-card" id="telemetry-section">
      <div class="section-head">
        <div>
          <h2>Benchmark &amp; Thermal HUD</h2>
          <div class="muted">Telemetry radar, activity bars, and local model readouts</div>
        </div>
        <span class="badge" id="bench-profile">balanced</span>
      </div>
      <div class="telemetry-body">
        <svg class="radar" viewBox="0 0 200 200" aria-label="Telemetry radar">
          <polygon class="radar-grid" points="100,24 172,76 145,162 55,162 28,76" />
          <polygon class="radar-grid" points="100,48 149,84 131,141 69,141 51,84" opacity="0.8" />
          <polygon class="radar-grid" points="100,72 126,91 117,120 83,120 74,91" opacity="0.65" />
          <line class="radar-axis" x1="100" y1="100" x2="100" y2="24" />
          <line class="radar-axis" x1="100" y1="100" x2="172" y2="76" />
          <line class="radar-axis" x1="100" y1="100" x2="145" y2="162" />
          <line class="radar-axis" x1="100" y1="100" x2="55" y2="162" />
          <line class="radar-axis" x1="100" y1="100" x2="28" y2="76" />
          <polygon id="radar-poly" class="radar-area" points="100,55 148,84 131,141 69,141 52,84" />
          <text class="radar-label" x="100" y="14" text-anchor="middle">CPU</text>
          <text class="radar-label" x="180" y="78" text-anchor="start">GPU</text>
          <text class="radar-label" x="150" y="176" text-anchor="middle">RAM</text>
          <text class="radar-label" x="50" y="176" text-anchor="middle">THERM</text>
          <text class="radar-label" x="34" y="78" text-anchor="end">LAT</text>
        </svg>
        <div class="bars" id="activity-bars"></div>
      </div>
      <div class="stat-row" id="stat-row">
        <div class="stat-box"><div class="muted">Free RAM</div><strong id="stat-ram">—</strong></div>
        <div class="stat-box"><div class="muted">Cores</div><strong id="stat-cores">—</strong></div>
        <div class="stat-box"><div class="muted">Local LLM</div><strong id="stat-llm">—</strong></div>
        <div class="stat-box"><div class="muted">Workload Guard</div><strong id="stat-guard">—</strong></div>
      </div>
    </section>

    <section class="card" id="roles-section">
      <div class="section-head">
        <div>
          <h2>Background AI Roles</h2>
          <div class="muted">Compact icon matrix of local background agents</div>
        </div>
        <span class="muted" id="roles-summary">Shared 127.0.0.1:8081</span>
      </div>
      <div class="roles-list" id="roles-list"></div>
    </section>

    <section class="card frosted-light schedule-sheet" id="schedule-section">
      <div class="section-head">
        <div>
          <h2>Scene Sheet &amp; Device Care</h2>
          <div class="muted">Cool slate controls, scheduled routines, and offline status</div>
        </div>
        <span class="badge">Offline-first</span>
      </div>
      <div class="sheet-grid">
        <div>
          <div class="sheet-title">Schedule &amp; Auto Rules</div>
          <div class="schedule-list" id="schedule-list"></div>
        </div>
        <div>
          <div class="sheet-title">Scenes &amp; Device Care</div>
          <div class="scene-row" id="scene-chips"></div>
          <div class="care-row"><span>Workload guard</span><strong id="care-guard">CLEAR</strong></div>
          <div class="care-row"><span>Local AI endpoint</span><strong id="care-endpoint">127.0.0.1:8081</strong></div>
          <div class="care-row"><span>Device Care</span><strong id="care-summary">checking...</strong></div>
        </div>
      </div>
    </section>

    <section class="card" id="mode-apps-section">
      <div class="section-head">
        <div>
          <h2>Mode Apps</h2>
          <div class="muted">One app per mode • tap to enter</div>
        </div>
        <span class="badge" id="mode-apps-count">6 modes</span>
      </div>
      <div class="mode-apps-grid" id="mode-apps-grid"></div>
    </section>
  </div>

  <div class="lockscreen-overlay hidden" id="lockscreen-overlay" role="dialog" aria-modal="true" aria-labelledby="lock-title">
    <div class="lock-shell" data-drawer-state="docked">
      <div class="lock-topbar">
        <div class="lock-brand"><span class="lock-orb small"></span> OVERPULSE AI LOCK</div>
        <button class="lock-close" id="lock-close" type="button">Close</button>
      </div>

      <section class="lock-panel" id="lock-auth-panel">
        <div class="lock-orb"></div>
        <h2 id="lock-title">Welcome to Overpulse OS</h2>
        <p class="lock-sub" id="lock-auth-sub">First-boot guided setup</p>
        <div class="lock-steps" id="lock-steps">
          <span class="lock-step active" data-step="1">1 Account</span>
          <span class="lock-step" data-step="2">2 Local AI</span>
          <span class="lock-step" data-step="3">3 Mode</span>
        </div>
        <form id="lock-auth-form" autocomplete="off">
          <label>Account or email
            <input id="lock-account" type="text" inputmode="email" placeholder="you@example.com" maxlength="120" autocomplete="off" />
          </label>
          <label>Password
            <div class="lock-pass">
              <input id="lock-password" type="password" placeholder="Device password" maxlength="200" autocomplete="off" />
              <button type="button" id="lock-toggle-pass">Show</button>
            </div>
          </label>
          <button class="lock-primary" type="submit" id="lock-auth-submit">Continue</button>
        </form>
        <div class="lock-row">
          <button type="button" class="lock-link" id="lock-recovery">Recovery help</button>
          <span class="lock-note">Password stays in this form. It is never stored or sent.</span>
        </div>
        <div class="lock-endpoint" id="lock-endpoint">Local endpoint: checking...</div>
        <div class="lock-reply" id="lock-auth-reply">The assistant guides account login, local endpoint check, and mode selection.</div>
      </section>

      <section class="lock-panel hidden" id="lock-hub-panel">
        <div class="lock-hub-head">
          <div class="lock-orb small"></div>
          <div>
            <h2 id="lock-greeting">Welcome back</h2>
            <p class="lock-sub">AI hub ready</p>
          </div>
        </div>
        <button class="lock-newchat" id="lock-newchat" type="button">New Chat</button>
        <div class="lock-tiles">
          <button class="lock-tile" type="button" data-lock-action="status">Device status</button>
          <button class="lock-tile" type="button" data-lock-action="modes">Mode hints</button>
          <button class="lock-tile" type="button" data-lock-action="endpoint">Local endpoint</button>
          <button class="lock-tile" type="button" data-lock-action="lockscreen">AI Front Lock</button>
        </div>
        <div class="lock-reply" id="lock-reply">Ask a public question or choose a quick task.</div>
        <div class="lock-dock">
          <button type="button" data-lock-nav="home">Home</button>
          <button type="button" data-lock-nav="chat">Chat</button>
          <button type="button" data-lock-nav="lock">Lock</button>
        </div>
      </section>

      <section class="lock-panel hidden" id="lock-front-panel">
        <div class="lock-orb"></div>
        <h2>AI Front Stage</h2>
        <p class="lock-sub" id="lock-front-sub">Ask about status, modes, or setup.</p>
        <div class="lock-quick-cards">
          <button class="lock-quick" type="button" data-lock-prompt="Show device status">Device status</button>
          <button class="lock-quick" type="button" data-lock-prompt="Which mode should I use?">Mode hints</button>
          <button class="lock-quick" type="button" data-lock-prompt="Check local AI endpoint">Local endpoint</button>
        </div>
        <div class="lock-reply" id="lock-front-reply">Cached status only until you unlock.</div>
        <form class="lock-composer" id="lock-composer-form">
          <input id="lock-prompt" type="text" placeholder="Ask a public prompt..." maxlength="200" autocomplete="off" />
          <button type="submit">Send</button>
        </form>
        <button class="lock-unlock-pill" id="lock-unlock-pill" type="button">Unlock with password</button>
        <div class="lock-unlock-drawer hidden" id="lock-unlock-drawer">
          <form id="lock-unlock-form">
            <input id="lock-unlock-password" type="password" placeholder="Password" maxlength="200" autocomplete="off" />
            <button type="submit">Unlock</button>
          </form>
          <button type="button" class="lock-link" id="lock-unlock-cancel">Cancel</button>
        </div>
      </section>

      <div class="lock-guard hidden" id="lock-guard">
        <strong>Workload guard BUSY</strong>
        <span>Heavy AI jobs are paused. Cached status only. Password unlock stays active.</span>
      </div>

      <button id="mood-tab" class="mood-tab" type="button" aria-label="Open mood widget">Mood</button>
      <aside id="mood-drawer" class="mood-drawer is-docked" aria-label="Mood telemetry">
        <div class="mood-head">
          <div><span class="mood-label">Mood</span><strong id="mood-score">57</strong></div>
          <button id="mood-dismiss" type="button">Hide</button>
        </div>
        <svg id="mood-spark" viewBox="0 0 200 44" width="100%" height="44" aria-hidden="true"></svg>
        <div id="mood-moments"></div>
      </aside>
    </div>
  </div>

  <section class="op-desktop-shell" id="desktop-shell" aria-label="OverPulse Desktop">
    <div class="op-desktop-frame">
      <header class="op-desktop-topbar" id="desktop-topbar">
        <div class="op-topbar-nav">
          <button class="op-topbar-round" id="desktop-back" type="button" aria-label="Back" title="Back">←</button>
          <button class="op-topbar-round" id="desktop-home" type="button" aria-label="Home" title="Home">⌂</button>
        </div>
        <div class="op-topbar-brand"><span class="op-topbar-mode" id="desktop-workspace-mode">OVERPULSE DESKTOP</span><small>GAMING OS 2.6</small></div>
        <button class="op-topbar-media" id="desktop-media-ticker" type="button" title="Switch local media ticker"><span class="op-media-eq" aria-hidden="true">▮▮▮</span><span class="op-media-track" id="desktop-media-label">Synthwave Mix</span></button>
        <div class="op-topbar-status">
          <span class="op-topbar-chip op-topbar-power" id="desktop-power-chip"><span class="op-chip-dot" aria-hidden="true"></span><span id="desktop-power-label">98% AC</span></span>
          <span class="op-topbar-chip" id="desktop-network"><span class="op-chip-dot" aria-hidden="true"></span><span id="desktop-network-label">NET ONLINE</span></span>
          <span class="op-topbar-chip" id="desktop-lock-pill"><span class="op-chip-dot" aria-hidden="true"></span><span id="desktop-lock-label">LOCK CLEAR</span></span>
          <span class="op-topbar-chip" aria-label="Live clock"><span id="desktop-clock">--:--</span></span>
          <button class="op-topbar-ultron" id="desktop-ultron" type="button" aria-expanded="false" aria-controls="desktop-ultron-drawer">ULTRON</button>
        </div>
      </header>

      <div class="op-desktop-main">
        <aside class="op-desktop-left-rail" id="desktop-left-rail" aria-label="Quick launch rail">
          <div class="op-left-rail-title">Quick Launch</div>
          <div class="op-desktop-shortcuts" id="desktop-shortcuts" aria-label="Pinned desktop apps">
            <button class="op-desktop-shortcut" type="button" data-desktop-app="web" title="Web"><span class="op-desktop-shortcut-icon">WEB</span><span>Web</span></button>
            <button class="op-desktop-shortcut" type="button" data-desktop-app="files" title="Files"><span class="op-desktop-shortcut-icon">FILE</span><span>Files</span></button>
            <button class="op-desktop-shortcut" type="button" data-desktop-app="pc" title="PC Compat • FEX-Emu, Box64, Proton, DInput"><span class="op-desktop-shortcut-icon">PC</span><span>PC Compat</span></button>
            <button class="op-desktop-shortcut" type="button" data-desktop-app="gaming" title="Gaming HUD"><span class="op-desktop-shortcut-icon">GH</span><span>Gaming HUD</span></button>
            <button class="op-desktop-shortcut" type="button" data-desktop-app="terminal" title="Terminal"><span class="op-desktop-shortcut-icon">T&gt;</span><span>Terminal</span></button>
            <button class="op-desktop-shortcut" type="button" data-desktop-app="vm" title="VM Containers • Adreno / Vulkan Linux Bridge"><span class="op-desktop-shortcut-icon">VM</span><span>VM Containers</span></button>
          </div>
        </aside>

        <div class="op-desktop-workspace" id="desktop-workspace" data-desktop-workspace="cyberpunk-tokyo" role="region" aria-label="Desktop workspace">
          <div class="op-desktop-scene" id="desktop-scene" aria-hidden="true">
            <div class="op-scene-sun"></div>
            <div class="op-scene-skyline"></div>
            <div class="op-scene-grid"></div>
            <div class="op-scene-stars"></div>
            <div class="op-scene-nebula"></div>
          </div>
          <div class="op-desktop-watermark" aria-hidden="true"><strong>OVERPULSE</strong><span id="desktop-watermark-sub">Cyberpunk Tokyo • Neon grid</span></div>
          <div class="op-desktop-telemetry-badge" id="desktop-telemetry-badge" title="Live GPU telemetry"><span class="op-telemetry-dot" aria-hidden="true"></span><span id="desktop-telemetry-text">GPU LIVE • 120 FPS</span></div>
          <div class="op-workspace-tabs" id="desktop-workspace-tabs" role="tablist" aria-label="Workspace theme">
            <button class="op-workspace-tab is-active" type="button" role="tab" aria-selected="true" data-desktop-workspace-tab="cyberpunk-tokyo">Cyberpunk Tokyo</button>
            <button class="op-workspace-tab" type="button" role="tab" aria-selected="false" data-desktop-workspace-tab="rgb-galaxy">RGB Galaxy</button>
          </div>
          <div class="op-desktop-windows" id="desktop-windows" aria-live="polite"></div>
          <div class="op-desktop-app-drawer hidden" id="desktop-app-drawer" role="dialog" aria-label="Crystal app drawer">
            <div class="op-drawer-card">
              <div class="op-drawer-head">
                <div><strong>CRYSTAL APP DRAWER</strong><span id="desktop-drawer-caption">12 apps • local launcher</span></div>
                <button class="op-window-btn is-close" id="desktop-drawer-close" type="button" aria-label="Close app drawer">×</button>
              </div>
              <input class="op-drawer-search" id="desktop-drawer-search" type="search" placeholder="Search apps, games, Linux tools..." maxlength="80" autocomplete="off" aria-label="Search apps" />
              <div class="op-drawer-tabs" id="desktop-drawer-tabs" role="tablist" aria-label="App categories">
                <button class="op-drawer-tab is-active" type="button" role="tab" aria-selected="true" data-desktop-category="all">All</button>
                <button class="op-drawer-tab" type="button" role="tab" aria-selected="false" data-desktop-category="desktop">Desktop</button>
                <button class="op-drawer-tab" type="button" role="tab" aria-selected="false" data-desktop-category="gaming">Gaming</button>
                <button class="op-drawer-tab" type="button" role="tab" aria-selected="false" data-desktop-category="linux-vm">Linux / VM</button>
                <button class="op-drawer-tab" type="button" role="tab" aria-selected="false" data-desktop-category="media">Media</button>
                <button class="op-drawer-tab" type="button" role="tab" aria-selected="false" data-desktop-category="system">System</button>
              </div>
              <div class="op-drawer-grid" id="desktop-drawer-grid"></div>
              <div class="op-drawer-empty hidden" id="desktop-drawer-empty">No crystal apps match this search.</div>
            </div>
          </div>
        </div>

        <aside class="op-desktop-rail" id="desktop-rail" aria-label="Tactical controls and notifications">
          <div class="op-desktop-api-error hidden" id="desktop-api-error" role="alert" aria-live="assertive"></div>
          <section class="op-desktop-quick-panel" aria-labelledby="desktop-quick-title">
            <div class="op-desktop-panel-head">
              <h2 id="desktop-quick-title">Tactical Controls</h2>
              <span class="op-rail-badge">Quick Settings</span>
            </div>
            <div class="op-tactical-sliders">
              <label class="op-slider-row"><span>Volume</span><input id="desktop-volume" data-desktop-slider="volume" type="range" min="0" max="100" step="1" value="70" aria-label="Volume" /><strong data-slider-value="volume" id="desktop-volume-value">70%</strong></label>
              <label class="op-slider-row"><span>Brightness</span><input id="desktop-brightness" data-desktop-slider="brightness" type="range" min="0" max="100" step="1" value="80" aria-label="Brightness" /><strong data-slider-value="brightness" id="desktop-brightness-value">80%</strong></label>
            </div>
            <div class="op-quick-grid" id="desktop-quick-grid">
              <div class="op-quick-item">
                <button class="op_clay_circle_btn" type="button" data-desktop-quick="wifi" aria-pressed="true" aria-label="Wi-Fi"><span class="op-quick-glyph">W</span></button>
                <span class="op-quick-label">Wi-Fi</span><span class="op-quick-state" data-quick-state="wifi">On</span>
              </div>
              <div class="op-quick-item">
                <button class="op_clay_circle_btn" type="button" data-desktop-quick="bluetooth" aria-pressed="true" aria-label="Bluetooth"><span class="op-quick-glyph">B</span></button>
                <span class="op-quick-label">Bluetooth</span><span class="op-quick-state" data-quick-state="bluetooth">On</span>
              </div>
              <div class="op-quick-item">
                <button class="op_clay_circle_btn" type="button" data-desktop-quick="gaming_hud" aria-pressed="false" aria-label="Gaming HUD"><span class="op-quick-glyph">GH</span></button>
                <span class="op-quick-label">Gaming HUD</span><span class="op-quick-state" data-quick-state="gaming_hud">HUD Off</span>
              </div>
              <div class="op-quick-item">
                <button class="op_clay_circle_btn" type="button" data-desktop-quick="display" aria-label="Display Mode"><span class="op-quick-glyph">▣</span></button>
                <span class="op-quick-label">Display Mode</span><span class="op-quick-state" data-quick-state="display">120Hz</span>
              </div>
              <div class="op-quick-item">
                <button class="op_clay_circle_btn" type="button" data-desktop-quick="audio" aria-pressed="true" aria-label="Dolby Audio"><span class="op-quick-glyph">♪</span></button>
                <span class="op-quick-label">Dolby Audio</span><span class="op-quick-state" data-quick-state="audio">Cinema</span>
              </div>
              <div class="op-quick-item">
                <button class="op_clay_circle_btn" type="button" data-desktop-quick="ultron" aria-pressed="true" aria-label="Local Ultron AI"><span class="op-quick-glyph">UL</span></button>
                <span class="op-quick-label">Local Ultron AI</span><span class="op-quick-state" data-quick-state="ultron">Active</span>
              </div>
              <div class="op-quick-item">
                <button class="op_clay_circle_btn" type="button" data-desktop-quick="workload" aria-label="Workload profile Clear or Balanced"><span class="op-quick-glyph">LK</span></button>
                <span class="op-quick-label" title="Clear / Balanced workload lock">Workload</span><span class="op-quick-state" data-quick-state="workload">Clear</span>
              </div>
            </div>
          </section>

          <section class="op-desktop-rail-card" id="desktop-rail-card" aria-labelledby="desktop-rail-title">
            <div class="op-rail-head">
              <h2 id="desktop-rail-title">Schedule &amp; Calendar</h2>
              <span class="op-rail-badge" id="desktop-notice-count">0 alerts</span>
            </div>
            <div class="op-desktop-status-pill" id="desktop-status-pill" aria-label="Status pill">
              <span class="op-pill-item" title="Temperature"><strong id="desktop-pill-temp">38°C</strong></span>
              <span class="op-pill-item"><strong id="desktop-pill-clock">--:--</strong></span>
              <span class="op-pill-item" id="desktop-pill-lock-wrap"><span class="op-chip-dot" aria-hidden="true"></span><strong id="desktop-pill-lock">LOCK CLEAR</strong></span>
            </div>
            <div class="op-rail-title">Alerts</div>
            <div class="op-notice-list" id="desktop-notifications"></div>
            <div class="op-rail-title">Daily Schedule</div>
            <div class="op-schedule-list" id="desktop-schedule"></div>
          </section>
        </aside>
      </div>

      <footer class="op-desktop-dock" id="desktop-dock" aria-label="Segmented app dock">
        <button class="op-dock-app" id="desktop-dock-apps" type="button" data-desktop-drawer-open aria-controls="desktop-app-drawer"><span class="op-dock-icon">⊞</span><span>Apps</span></button>
        <button class="op-dock-app" type="button" data-desktop-app="web"><span class="op-dock-icon">WEB</span><span>Web</span></button>
        <button class="op-dock-app" type="button" data-desktop-app="files"><span class="op-dock-icon">FILE</span><span>Files</span></button>
        <button class="op-dock-app" type="button" data-desktop-app="pc"><span class="op-dock-icon">PC</span><span>PC Compat</span></button>
        <button class="op-dock-app" type="button" data-desktop-app="gaming"><span class="op-dock-icon">GH</span><span>Gaming HUD</span></button>
        <button class="op-dock-app" type="button" data-desktop-app="terminal"><span class="op-dock-icon">T&gt;</span><span>Terminal</span></button>
        <button class="op-dock-app" type="button" data-desktop-app="store"><span class="op-dock-icon">ST</span><span>Store</span></button>
        <span class="op-dock-divider" aria-hidden="true"></span>
        <button class="op-dock-app" type="button" data-desktop-app="settings"><span class="op-dock-icon">⚙</span><span>Settings</span></button>
        <button class="op-dock-app" type="button" data-desktop-app="trash"><span class="op-dock-icon">TR</span><span>Trash</span></button>
        <span class="op-dock-divider" aria-hidden="true"></span>
        <button class="op-dock-app is-power" type="button" data-desktop-app="power"><span class="op-dock-icon">⏻</span><span>Power</span></button>
      </footer>
    </div>

    <aside class="op-desktop-ultron-drawer hidden" id="desktop-ultron-drawer" role="dialog" aria-label="ULTRON drawer" aria-modal="false">
      <div class="op-ultron-head">
        <div><strong>ULTRON</strong><span>127.0.0.1:8081/v1 • local AI</span></div>
        <button class="op-window-btn" id="desktop-ultron-close" type="button" aria-label="Close ULTRON drawer">×</button>
      </div>
      <div class="op-desktop-ultron-status" id="desktop-ultron-status">Local AI is ready for a short question.</div>
      <div class="op-desktop-ultron-reply" id="desktop-ultron-reply">Tap a prompt or ask ULTRON about the desktop, guard state, or local endpoint.</div>
      <div class="op-win-actions">
        <button class="op-win-btn" type="button" data-desktop-ultron-prompt="Show device status">Device status</button>
        <button class="op-win-btn" type="button" data-desktop-ultron-prompt="Which display mode should I use?">Mode hints</button>
        <button class="op-win-btn" type="button" data-desktop-ultron-prompt="Check local AI endpoint">Local endpoint</button>
      </div>
      <form class="op-ultron-form" id="desktop-ultron-form">
        <input class="op-win-input" id="desktop-ultron-prompt" type="text" placeholder="Ask ULTRON..." maxlength="2000" autocomplete="off" />
        <button class="op-win-btn is-active" id="desktop-ultron-send" type="submit">Send</button>
      </form>
    </aside>
  </section>

  <section class="nav-circle-shell" id="nav-circle-shell" data-mode="auto" data-blur="on" data-enabled="true" data-open="false" aria-label="Navigation Circle">
    <div id="nav-rows" class="nav-rows" aria-label="Quick settings" hidden></div>
    <div class="nav-scrim" id="nav-scrim" aria-hidden="true"></div>
    <div class="nav-status" id="nav-status" role="status" aria-live="polite"></div>
    <div class="nav-ai-sheet hidden" id="nav-ai-sheet" role="dialog" aria-modal="false" aria-labelledby="nav-ai-title">
      <div class="nav-ai-head">
        <div>
          <strong id="nav-ai-title">Local AI Assistant</strong>
          <span class="nav-ai-endpoint">127.0.0.1:8081</span>
        </div>
        <button id="nav-ai-close" class="nav-ai-close" type="button" aria-label="Close local AI assistant">Close</button>
      </div>
      <div class="nav-ai-reply" id="nav-ai-reply">Local AI at 127.0.0.1:8081. Ask a short question.</div>
      <form class="nav-ai-form" id="nav-ai-form">
        <input id="nav-ai-prompt" type="text" placeholder="Ask the local assistant..." maxlength="2000" autocomplete="off" />
        <button type="submit" id="nav-ai-send">Send</button>
      </form>
    </div>
    <div class="nav-dock">
      <button id="nav-circle-btn" class="nav-circle" type="button" aria-label="Navigation Circle" aria-haspopup="true" aria-expanded="false"></button>
      <span class="nav-label">Navigation Circle</span>
    </div>
  </section>

  <script>
    /* Physics spring engine. Animates transform and opacity only; starts are
       snappy, settles are soft, and a new call interrupts from current values. */
    const OverPulseMotion = (() => {
      const reduceQuery = window.matchMedia ? window.matchMedia("(prefers-reduced-motion: reduce)") : null;
      const active = new WeakMap();
      const DEFAULTS = { x: 0, y: 0, scale: 1, rotate: 0, opacity: 1 };
      function reduced() { return Boolean(reduceQuery && reduceQuery.matches); }
      function write(el, values, keys) {
        if (keys.indexOf("opacity") !== -1) el.style.opacity = String(Math.max(0, Math.min(1, values.opacity)));
        if (keys.some((k) => k !== "opacity")) {
          el.style.transform = `translate3d(${values.x.toFixed(2)}px, ${values.y.toFixed(2)}px, 0) scale(${values.scale.toFixed(4)}) rotate(${values.rotate.toFixed(2)}deg)`;
        }
      }
      function clear(el, keys) {
        el.classList.remove("is-springing", "is-launching");
        el.style.willChange = "";
        if (keys.indexOf("opacity") !== -1) el.style.opacity = "";
        if (keys.some((k) => k !== "opacity")) el.style.transform = "";
      }
      function spring(el, from, to, options) {
        if (!el || !to) return () => {};
        const opts = options || {};
        const keys = Object.keys(to);
        const prev = active.get(el);
        const current = {};
        const velocities = {};
        keys.forEach((k) => {
          const fallback = typeof to[k] === "number" ? to[k] : (DEFAULTS[k] ?? 0);
          let base = from && typeof from[k] === "number" ? from[k] : fallback;
          if (prev && typeof prev.current[k] === "number" && from && typeof from[k] === "number") base = prev.current[k];
          current[k] = base;
          velocities[k] = prev && typeof prev.velocities[k] === "number" && from && typeof from[k] === "number" ? prev.velocities[k] : 0;
        });
        if (prev) prev.cancel(false);
        if (opts.className) el.classList.add(opts.className);
        el.classList.add("is-springing");
        if (reduced()) {
          keys.forEach((k) => { if (typeof to[k] === "number") current[k] = to[k]; });
          write(el, current, keys);
          clear(el, keys);
          if (opts.onDone) opts.onDone();
          return () => {};
        }
        const stiffness = Number(opts.stiffness) || 360;
        const damping = Number(opts.damping) || 32;
        const mass = Number(opts.mass) || 1;
        const delay = Number(opts.delay) || 0;
        const clearOnDone = opts.clear !== false;
        const handle = { current, velocities, raf: 0, cancel: null };
        active.set(el, handle);
        write(el, current, keys);
        let last = 0;
        let elapsed = 0;
        function stop() {
          if (handle.raf) cancelAnimationFrame(handle.raf);
          handle.raf = 0;
          if (active.get(el) === handle) active.delete(el);
        }
        handle.cancel = (applyFinal) => {
          stop();
          el.classList.remove("is-springing", "is-launching");
          if (applyFinal) {
            keys.forEach((k) => { if (typeof to[k] === "number") current[k] = to[k]; });
            write(el, current, keys);
            if (clearOnDone) clear(el, keys);
          }
        };
        function tick(now) {
          if (active.get(el) !== handle) return;
          if (!last) last = now;
          let dt = Math.min(0.033, Math.max(0, (now - last) / 1000));
          last = now;
          if (delay > 0) {
            elapsed += dt * 1000;
            if (elapsed < delay) { handle.raf = requestAnimationFrame(tick); return; }
            dt = 0;
          }
          let settled = true;
          if (dt > 0) {
            const sub = dt > 0.0167 ? 2 : 1;
            const step = dt / sub;
            for (let s = 0; s < sub; s += 1) {
              keys.forEach((k) => {
                if (typeof to[k] !== "number") return;
                const accel = (-stiffness * (current[k] - to[k]) - damping * velocities[k]) / mass;
                velocities[k] += accel * step;
                current[k] += velocities[k] * step;
              });
            }
          }
          keys.forEach((k) => {
            if (typeof to[k] !== "number") return;
            const posTol = k === "scale" ? 0.0008 : (k === "opacity" ? 0.001 : 0.03);
            const velTol = k === "scale" ? 0.004 : 0.03;
            if (Math.abs(current[k] - to[k]) > posTol || Math.abs(velocities[k]) > velTol) settled = false;
          });
          if (now - (handle.startedAt || (handle.startedAt = now)) > 1300) settled = true;
          if (settled) {
            keys.forEach((k) => { if (typeof to[k] === "number") current[k] = to[k]; });
            write(el, current, keys);
            stop();
            el.classList.remove("is-springing", "is-launching");
            if (clearOnDone) clear(el, keys);
            if (opts.onDone) opts.onDone();
            return;
          }
          write(el, current, keys);
          handle.raf = requestAnimationFrame(tick);
        }
        handle.raf = requestAnimationFrame(tick);
        return () => handle.cancel(false);
      }
      function reset(el) {
        if (!el) return;
        const prev = active.get(el);
        if (prev) prev.cancel(false);
        el.classList.remove("is-springing", "is-launching");
        el.style.willChange = "";
        el.style.transform = "";
        el.style.opacity = "";
      }
      return { spring, reset, reduced };
    })();
    let renderedUiMode = document.body.dataset.uiMode || "phone-hud";
    let renderedMode = document.body.dataset.mode || "auto";

    const FALLBACK = {
      active_mode: "auto",
      auto_rules: {
        idle_seconds_to_relax: 90,
        on_workload_guard_busy: "gaming",
        on_media_playing: "relax",
        on_wide_cinema_frame: "entertainment"
      },
      modes: {
        auto: { label: "Auto Mode", blur: true },
        relax: { label: "Relax / Music Mode", blur: false },
        gaming: { label: "Gaming Mode", blur: false },
        entertainment: { label: "Entertainment Mode", blur: false },
        "device-care": { label: "Device Care", blur: false },
        benchmark: { label: "Benchmark HUD", blur: false },
        desktop: { label: "Desktop Mode", blur: true }
      },
      widgets: [
        { id: "music-player", label: "Music Player", enabled: true, placement: "both", size: "wide", order: 1 },
        { id: "clock-date", label: "Clock & Date", enabled: true, placement: "both", size: "medium", order: 2 },
        { id: "thermals-hud", label: "Thermals & Guard", enabled: true, placement: "home", size: "small", order: 3 },
        { id: "game-launcher", label: "PC / Game Launch", enabled: true, placement: "big-picture", size: "wide", order: 4 }
      ]
    };

    const WIDGET_META = {
      "music-player": { icon: "MP", sub: "Ambient deck • 8081" },
      "clock-date": { icon: "CD", sub: "Clock, date & routine" },
      "thermals-hud": { icon: "TH", sub: "Thermals & workload guard" },
      "ai-prompt": { icon: "AI", sub: "Local prompt entry" },
      "game-launcher": { icon: "GM", sub: "PC / game handoff" }
    };
    const ROLE_META = {
      "optimizer": "OPT", "coder": "COD", "thermal-guard": "THG",
      "music-dj": "DJ", "camera-vision": "CAM", "device-care": "DC"
    };
    const MODE_APP_META = {
      auto: { icon: "AH", desc: "Twilight Frost home" },
      relax: { icon: "RM", desc: "Diorama cards & icon matrix" },
      gaming: { icon: "GH", desc: "Amber command cards" },
      entertainment: { icon: "BF", desc: "Baseline Frost" },
      "device-care": { icon: "DC", desc: "Slate controls & scene sheet" },
      benchmark: { icon: "BH", desc: "Telemetry radar & bars" },
      desktop: { icon: "DS", desc: "Clay dock, rail & windows" }
    };

    const state = {
      view: "home", config: FALLBACK, roles: [], guard: "CLEAR",
      status: {}, metrics: { cpu: 58, gpu: 52, ram: 46, therm: 38, lat: 34 }
    };
    const lockState = {
      open: false, panel: "auth", firstBoot: null, assistant: null, slots: null,
      guard: "CLEAR", endpointOk: false, modes: [], mood: null
    };
    const NAV_FALLBACK = {
      schema: "overpulse-nav-circle-v1",
      enabled: true,
      mode: "auto",
      bottom_scrim: true,
      blur_when_idle: true,
      ai_endpoint: "127.0.0.1:8081/v1",
      gestures: { tap: "home_or_hub", swipe_left: "back", swipe_right: "drawer_toggle", long_press: "ai_assist_local" },
      rows: [
        { id: "display", glyph: "◐", label: "Display", sub: "Brightness, eye comfort, colour, font size" },
        { id: "sound", glyph: "♪", label: "Sound", sub: "Volume, vibration, Do Not Disturb" },
        { id: "gestures", glyph: "⇆", label: "Gestures", sub: "Navigation, quick actions, motion" },
        { id: "privacy", glyph: "◈", label: "Privacy", sub: "Permissions, account activity, data & privacy" },
        { id: "system", glyph: "⚙", label: "System", sub: "Languages, time, backup, updates" }
      ],
      workload_busy: false,
      guard_state: "CLEAR"
    };
    const navState = {
      config: NAV_FALLBACK, open: false, aiOpen: false,
      status: "", statusTimer: null
    };
    const DESKTOP_APPS = {
      web: { title: "Web" },
      files: { title: "Files" },
      pc: { title: "PC Compat" },
      gaming: { title: "Gaming HUD" },
      terminal: { title: "Terminal" },
      vm: { title: "VM Containers" },
      store: { title: "Store" },
      settings: { title: "Settings" },
      trash: { title: "Trash" },
      power: { title: "Power" }
    };
    const DESKTOP_FALLBACK = {
      schema: "overpulse-desktop-v1", mode: "desktop", wallpaper: "cyberpunk-tokyo",
      controls: { volume: 70, brightness: 80, display_hz: 120, dolby: "Cinema", ultron_ai: true, workload_profile: "Clear" },
      toggles: { wifi: true, bluetooth: true, gaming_hud: false, audio: true },
      notifications: [
        { id: "pc-compat", group: "System", glyph: "PC", title: "PC Compatibility", body: "FEX-Emu, Box64, Proton and DInput bridge active.", tone: "cyan" },
        { id: "adreno-vulkan", group: "Linux Bridge", glyph: "VK", title: "Adreno / Vulkan Linux Bridge", body: "Adreno Vulkan bridge active for Linux and VM containers.", tone: "lavender" },
        { id: "calendar", group: "Schedule", glyph: "CAL", title: "Calendar", body: "Upcoming: Team Standup at 10:30 and Game Night at 20:00.", tone: "amber" }
      ],
      schedule: [
        { id: "morning", time: "07:30", label: "Morning Relax", mode: "relax", enabled: true },
        { id: "work", time: "09:00", label: "Focus Work", mode: "auto", enabled: true },
        { id: "standup", time: "10:30", label: "Team Standup", mode: "auto", enabled: true },
        { id: "game", time: "18:00", label: "Gaming Session", mode: "gaming", enabled: true },
        { id: "gamenight", time: "20:00", label: "Game Night", mode: "gaming", enabled: true },
        { id: "night", time: "23:00", label: "Night Relax", mode: "relax", enabled: false }
      ],
      windows: {
        web: { x: 40, y: 72, w: 520, h: 380, open: false, minimized: false },
        files: { x: 90, y: 96, w: 460, h: 340, open: false, minimized: false },
        pc: { x: 140, y: 120, w: 480, h: 360, open: false, minimized: false },
        gaming: { x: 190, y: 144, w: 460, h: 320, open: false, minimized: false },
        terminal: { x: 170, y: 100, w: 560, h: 360, open: false, minimized: false },
        vm: { x: 110, y: 90, w: 520, h: 380, open: false, minimized: false },
        store: { x: 150, y: 110, w: 520, h: 380, open: false, minimized: false },
        settings: { x: 120, y: 88, w: 480, h: 400, open: false, minimized: false },
        trash: { x: 160, y: 140, w: 400, h: 300, open: false, minimized: false },
        power: { x: 240, y: 220, w: 360, h: 260, open: false, minimized: false }
      },
      trash: []
    };
    const DESKTOP_APP_DRAWER = [
      { id: "browser", label: "Browser", glyph: "WB", category: "desktop", target: "web", hint: "Local browser" },
      { id: "steam", label: "Steam", glyph: "ST", category: "gaming", target: "store", hint: "Game library" },
      { id: "lutris", label: "Lutris", glyph: "LT", category: "gaming", target: "vm", hint: "Linux runners" },
      { id: "terminal", label: "Terminal", glyph: "T>", category: "linux-vm", target: "terminal", hint: "Local shell" },
      { id: "vscode", label: "VS Code", glyph: "VS", category: "desktop", target: "files", hint: "Code workspace" },
      { id: "blender", label: "Blender", glyph: "BL", category: "media", target: "gaming", hint: "3D + GPU" },
      { id: "files", label: "Files", glyph: "FL", category: "desktop", target: "files", hint: "Home folders" },
      { id: "discord", label: "Discord", glyph: "DC", category: "media", target: "web", hint: "Local chat" },
      { id: "spotify", label: "Spotify", glyph: "SP", category: "media", target: "store", hint: "Music app" },
      { id: "sysmon", label: "Sys Monitor", glyph: "SM", category: "system", target: "gaming", hint: "GPU + temps" },
      { id: "wine", label: "Wine / Proton", glyph: "WP", category: "linux-vm", target: "pc", hint: "PC compat" },
      { id: "settings", label: "Settings", glyph: "⚙", category: "system", target: "settings", hint: "System" }
    ];
    const DESKTOP_MEDIA_TRACKS = ["Synthwave Mix", "Neon Drift FM", "Tokyo Rain Lo-Fi"];
    const desktopState = {
      config: null, runtime: {}, places: [], previousMode: "auto", loaded: false,
      z: 40, dragging: null, resizing: null, ultronOpen: false,
      drawerOpen: false, drawerCategory: "all", drawerQuery: "", mediaIndex: 0,
      terminalLines: ["OverPulse Desktop terminal • local sandbox", "Type help for commands."], terminalCwd: "~",
      vmRunning: { ubuntu: false, debian: true, wine: true },
      webUrl: "http://127.0.0.1:8765/", pc: null, pcManifest: null, pcError: "",
      gaming: null, gamingError: ""
    };

    function fmtMem(mb) {
      const n = Number(mb) || 0;
      return n >= 1024 ? `${(n / 1024).toFixed(1)} GB` : `${Math.round(n)} MB`;
    }

    function esc(value) {
      return String(value ?? "").replace(/[&<>"']/g, (ch) => ({
        "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;"
      }[ch]));
    }

    const apiErrors = {};
    function renderApiErrors() {
      const box = document.getElementById("api-error");
      if (!box) return;
      const messages = Object.values(apiErrors);
      box.textContent = messages.join(" ");
      box.classList.toggle("hidden", messages.length === 0);
    }
    function showApiError(key, message) {
      apiErrors[key] = String(message || "API request failed.");
      renderApiErrors();
    }
    function clearApiError(key) {
      if (!(key in apiErrors)) return;
      delete apiErrors[key];
      renderApiErrors();
    }
    async function responseError(response) {
      let detail = `HTTP ${response.status}`;
      try {
        const data = await response.json();
        if (data && data.error) detail += ` (${String(data.error).slice(0, 200)})`;
      } catch (_) {}
      return new Error(detail);
    }
    function apiErrorMessage(label, path, error) {
      const detail = String((error && error.message) || "request failed");
      return `${label} request failed (${path}): ${detail}`;
    }

    function desktopNode(tag, className, text) {
      const el = document.createElement(tag);
      if (className) el.className = className;
      if (text !== undefined && text !== null) el.textContent = String(text);
      return el;
    }

    function desktopWindowEl(app) {
      return document.querySelector(`#desktop-windows .op-desktop-window[data-app="${app}"]`);
    }

    function desktopGuard() {
      return state.guard || (desktopState.runtime && desktopState.runtime.workload_guard) || "CLEAR";
    }

    function desktopUpdateClock() {
      const now = new Date();
      let text = "--:--";
      try {
        text = now.toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" });
      } catch (_) {
        text = `${String(now.getHours()).padStart(2, "0")}:${String(now.getMinutes()).padStart(2, "0")}`;
      }
      const top = document.getElementById("desktop-clock");
      const pill = document.getElementById("desktop-pill-clock");
      if (top) top.textContent = text;
      if (pill) pill.textContent = text;
    }

    function desktopTempText() {
      const s = state.status || {};
      const thermals = Array.isArray(s.thermals) ? s.thermals : [];
      const first = thermals.find((t) => t && typeof t.temp_c === "number");
      if (first) return `${Math.round(first.temp_c * 10) / 10}°C`;
      return `${Math.round(Number(state.metrics && state.metrics.therm) || 38)}°C`;
    }

    async function loadDesktop() {
      try {
        const r = await fetch("/api/desktop");
        if (!r.ok) throw await responseError(r);
        const d = await r.json();
        if (d && d.config) {
          desktopState.config = d.config;
          desktopState.runtime = d.runtime || {};
          desktopState.places = Array.isArray(d.places) ? d.places : [];
          desktopState.loaded = true;
          clearApiError("desktop");
        }
      } catch (error) {
        if (!desktopState.config) {
          desktopState.config = JSON.parse(JSON.stringify(DESKTOP_FALLBACK));
          desktopState.loaded = true;
        }
        showApiError("desktop", apiErrorMessage("Desktop", "/api/desktop", error));
      }
      renderDesktop();
    }

    async function desktopSave(payload) {
      if (!desktopState.config) return;
      try {
        const r = await fetch("/api/desktop", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify(payload)
        });
        if (!r.ok) throw await responseError(r);
        const d = await r.json();
        if (d && d.config) desktopState.config = d.config;
        clearApiError("desktop");
      } catch (error) {
        showApiError("desktop", apiErrorMessage("Desktop update", "/api/desktop", error));
      }
      renderDesktop();
    }

    function desktopControls(cfg) {
      const defaults = { volume: 70, brightness: 80, display_hz: 120, dolby: "Cinema", ultron_ai: true, workload_profile: "Clear" };
      const raw = cfg && cfg.controls && typeof cfg.controls === "object" ? cfg.controls : {};
      return { ...defaults, ...raw };
    }

    function desktopWorkspaceTheme(cfg) {
      return cfg && cfg.wallpaper === "rgb-galaxy" ? "rgb-galaxy" : "cyberpunk-tokyo";
    }

    function desktopTelemetryText(cfg) {
      const controls = desktopControls(cfg);
      const m = state.metrics || {};
      const gpu = Math.max(0, Math.min(100, Math.round(Number(m.gpu) || 52)));
      const hz = Number(controls.display_hz) || 120;
      return `GPU ${gpu}% LIVE • ${hz} FPS`;
    }

    function renderDesktopChrome(cfg) {
      desktopUpdateClock();
      const controls = desktopControls(cfg);
      const toggles = cfg.toggles || {};
      const guard = desktopGuard();
      const theme = desktopWorkspaceTheme(cfg);
      const ws = document.getElementById("desktop-workspace");
      if (ws) ws.dataset.desktopWorkspace = theme;
      const sub = document.getElementById("desktop-watermark-sub");
      if (sub) sub.textContent = theme === "rgb-galaxy" ? "RGB Galaxy • Crystal app drawer" : "Cyberpunk Tokyo • Neon grid";
      document.querySelectorAll("[data-desktop-workspace-tab]").forEach((tab) => {
        const active = tab.dataset.desktopWorkspaceTab === theme;
        tab.classList.toggle("is-active", active);
        tab.setAttribute("aria-selected", active ? "true" : "false");
      });
      const telemetry = document.getElementById("desktop-telemetry-text");
      if (telemetry) telemetry.textContent = desktopTelemetryText(cfg);
      const media = document.getElementById("desktop-media-label");
      if (media) {
        const track = DESKTOP_MEDIA_TRACKS[desktopState.mediaIndex % DESKTOP_MEDIA_TRACKS.length];
        media.textContent = toggles.audio === false ? "Audio paused" : track;
      }
      const power = document.getElementById("desktop-power-label");
      if (power) power.textContent = "98% AC";
      const vol = document.getElementById("desktop-volume");
      const bright = document.getElementById("desktop-brightness");
      if (vol) vol.value = String(controls.volume);
      if (bright) bright.value = String(controls.brightness);
      const volValue = document.querySelector('[data-slider-value="volume"]');
      const brightValue = document.querySelector('[data-slider-value="brightness"]');
      if (volValue) volValue.textContent = `${controls.volume}%`;
      if (brightValue) brightValue.textContent = `${controls.brightness}%`;
      const netLabel = document.getElementById("desktop-network-label");
      const netChip = document.getElementById("desktop-network");
      const netText = toggles.wifi === false ? "WI-FI OFF" : (navigator.onLine === false ? "NET LOCAL" : "NET ONLINE");
      if (netLabel) netLabel.textContent = netText;
      if (netChip) netChip.classList.toggle("is-busy", toggles.wifi === false || navigator.onLine === false);
      const lockLabel = document.getElementById("desktop-lock-label");
      const lockChip = document.getElementById("desktop-lock-pill");
      if (lockLabel) lockLabel.textContent = `LOCK ${guard}`;
      if (lockChip) lockChip.classList.toggle("is-busy", guard !== "CLEAR");
      const ultraTop = document.getElementById("desktop-ultron");
      if (ultraTop) ultraTop.setAttribute("aria-expanded", desktopState.ultronOpen ? "true" : "false");
    }

    function renderDesktopQuick(cfg) {
      const toggles = cfg.toggles || {};
      const controls = desktopControls(cfg);
      const guard = desktopGuard();
      const hz = Number(controls.display_hz) || 120;
      const activeStates = {
        wifi: toggles.wifi === true, bluetooth: toggles.bluetooth === true,
        gaming_hud: toggles.gaming_hud === true, audio: toggles.audio === true,
        display: true, ultron: controls.ultron_ai !== false, workload: (controls.workload_profile || "Clear") === "Clear"
      };
      const labels = {
        wifi: toggles.wifi === false ? "Off" : "On",
        bluetooth: toggles.bluetooth === false ? "Off" : "On",
        gaming_hud: toggles.gaming_hud === true ? "HUD On" : "HUD Off",
        display: `${hz}Hz`,
        audio: toggles.audio === false ? "Off" : (controls.dolby || "Cinema"),
        ultron: controls.ultron_ai === false ? "Off" : "Active",
        workload: controls.workload_profile || "Clear"
      };
      document.querySelectorAll("[data-desktop-quick]").forEach((btn) => {
        const id = btn.dataset.desktopQuick;
        btn.classList.toggle("is-active", Boolean(activeStates[id]));
        btn.classList.toggle("is-busy", id === "workload" && guard !== "CLEAR");
        if (id in toggles) btn.setAttribute("aria-pressed", toggles[id] ? "true" : "false");
        if (id === "ultron") btn.setAttribute("aria-pressed", controls.ultron_ai === false ? "false" : "true");
        if (id === "display") btn.setAttribute("aria-label", `Display Mode ${hz}Hz`);
        if (id === "workload") btn.setAttribute("aria-label", `Workload profile ${controls.workload_profile || "Clear"}`);
        const stateEl = document.querySelector(`[data-quick-state="${id}"]`);
        if (stateEl) stateEl.textContent = labels[id] || "";
      });
    }

    function dismissDesktopNotification(id) {
      const cfg = desktopState.config;
      if (!cfg || !Array.isArray(cfg.notifications)) return;
      const index = cfg.notifications.findIndex((n) => n.id === id);
      if (index < 0) return;
      const item = cfg.notifications.splice(index, 1)[0];
      cfg.trash = [item, ...(Array.isArray(cfg.trash) ? cfg.trash : [])].slice(0, 20);
      renderDesktop();
      desktopSave({ dismiss_notification: id });
    }

    function toggleDesktopSchedule(id, current) {
      const cfg = desktopState.config;
      if (!cfg || !Array.isArray(cfg.schedule)) return;
      const item = cfg.schedule.find((row) => row.id === id);
      if (!item) return;
      const next = !current;
      item.enabled = next;
      renderDesktop();
      desktopSave({ schedule: [{ id, enabled: next }] });
    }

    function renderDesktopRail(cfg) {
      const guard = desktopGuard();
      const notifications = Array.isArray(cfg.notifications) ? cfg.notifications : [];
      const schedule = Array.isArray(cfg.schedule) ? cfg.schedule : [];
      const count = document.getElementById("desktop-notice-count");
      if (count) count.textContent = `${notifications.length} alert${notifications.length === 1 ? "" : "s"}`;
      const temp = document.getElementById("desktop-pill-temp");
      if (temp) temp.textContent = desktopTempText();
      const pillLock = document.getElementById("desktop-pill-lock");
      const pillWrap = document.getElementById("desktop-pill-lock-wrap");
      if (pillLock) pillLock.textContent = `LOCK ${guard}`;
      if (pillWrap) pillWrap.classList.toggle("is-busy", guard !== "CLEAR");
      const list = document.getElementById("desktop-notifications");
      if (list) {
        list.textContent = "";
        if (!notifications.length) {
          list.appendChild(desktopNode("div", "op-desktop-empty", "No alerts. Everything is quiet."));
        }
        notifications.forEach((item) => {
          const row = desktopNode("div", `op-desktop-notice tone-${item.tone || "cyan"}`);
          const badge = desktopNode("span", "op-notice-badge", item.glyph || "OP");
          badge.setAttribute("aria-hidden", "true");
          const text = desktopNode("div", "op-notice-text");
          text.appendChild(desktopNode("strong", "", item.title || "Alert"));
          text.appendChild(desktopNode("span", "op-notice-meta", item.group || "Alert"));
          if (item.body) text.appendChild(desktopNode("span", "op-notice-body", item.body));
          const dismiss = desktopNode("button", "op-notice-dismiss", "×");
          dismiss.type = "button";
          dismiss.setAttribute("aria-label", `Dismiss ${item.title || "alert"}`);
          dismiss.addEventListener("click", () => dismissDesktopNotification(item.id));
          row.append(badge, text, dismiss);
          list.appendChild(row);
        });
      }
      const scheduleList = document.getElementById("desktop-schedule");
      if (scheduleList) {
        scheduleList.textContent = "";
        if (!schedule.length) {
          scheduleList.appendChild(desktopNode("div", "op-desktop-empty", "No schedule rows yet."));
        }
        const glyphOf = (mode) => ({ relax: "≈", auto: "◈", gaming: "⚡", entertainment: "▣", desktop: "▦" }[mode] || "•");
        schedule.forEach((item) => {
          const row = desktopNode("div", "op-desktop-schedule-row");
          const badge = desktopNode("span", "op-schedule-badge", glyphOf(item.mode));
          badge.setAttribute("aria-hidden", "true");
          const text = desktopNode("div", "op-schedule-text");
          text.appendChild(desktopNode("strong", "", `${item.time || "--:--"} • ${item.label || "Routine"}`));
          text.appendChild(desktopNode("span", "", `Mode: ${item.mode || "auto"}`));
          const sw = desktopNode("button", "op-desktop-switch" + (item.enabled ? " is-on" : ""));
          sw.type = "button";
          sw.setAttribute("role", "switch");
          sw.setAttribute("aria-checked", item.enabled ? "true" : "false");
          sw.setAttribute("aria-label", `Toggle ${item.label || "schedule"}`);
          sw.addEventListener("click", () => toggleDesktopSchedule(item.id, Boolean(item.enabled)));
          row.append(badge, text, sw);
          scheduleList.appendChild(row);
        });
      }
    }

    function renderDesktopDrawer() {
      const drawer = document.getElementById("desktop-app-drawer");
      if (!drawer) return;
      if (desktopState.drawerOpen) {
        delete drawer.dataset.springClosing;
        drawer.classList.remove("hidden");
      } else if (!drawer.dataset.springClosing) {
        drawer.classList.add("hidden");
      }
      document.querySelectorAll("[data-desktop-drawer-open]").forEach((btn) => btn.setAttribute("aria-expanded", desktopState.drawerOpen ? "true" : "false"));
      if (!desktopState.drawerOpen) return;
      const query = String(desktopState.drawerQuery || "").trim().toLowerCase();
      const category = desktopState.drawerCategory || "all";
      const caption = document.getElementById("desktop-drawer-caption");
      const filtered = DESKTOP_APP_DRAWER.filter((app) => {
        const catOk = category === "all" || app.category === category;
        const hay = `${app.label} ${app.hint} ${app.category}`.toLowerCase();
        return catOk && (!query || hay.includes(query));
      });
      if (caption) caption.textContent = `${filtered.length} of ${DESKTOP_APP_DRAWER.length} crystal apps • ${category === "all" ? "all categories" : category.replace("-", " / ")}`;
      document.querySelectorAll("[data-desktop-category]").forEach((tab) => {
        const active = tab.dataset.desktopCategory === category;
        tab.classList.toggle("is-active", active);
        tab.setAttribute("aria-selected", active ? "true" : "false");
      });
      const search = document.getElementById("desktop-drawer-search");
      if (search && document.activeElement !== search && search.value !== String(desktopState.drawerQuery || "")) search.value = desktopState.drawerQuery || "";
      const grid = document.getElementById("desktop-drawer-grid");
      const empty = document.getElementById("desktop-drawer-empty");
      if (grid) {
        grid.textContent = "";
        filtered.forEach((app) => {
          const tile = desktopNode("button", "op-crystal-tile");
          tile.type = "button";
          tile.dataset.drawerApp = app.id;
          tile.setAttribute("aria-label", `${app.label} • ${app.hint}`);
          const inner = desktopNode("span", "op-crystal-inner");
          inner.appendChild(desktopNode("strong", "", app.glyph));
          inner.appendChild(desktopNode("span", "", app.label));
          inner.appendChild(desktopNode("small", "", app.hint));
          tile.appendChild(inner);
          tile.addEventListener("click", () => openDesktopDrawerApp(app.id));
          grid.appendChild(tile);
        });
      }
      if (empty) empty.classList.toggle("hidden", filtered.length > 0);
    }

    function springDrawerOpen(drawer, card) {
      if (!drawer) return;
      OverPulseMotion.spring(drawer, { x: 0, y: 0, scale: 1, rotate: 0, opacity: 0 }, { x: 0, y: 0, scale: 1, rotate: 0, opacity: 1 }, { stiffness: 430, damping: 38 });
      if (card) {
        OverPulseMotion.spring(card, { x: 0, y: 28, scale: 0.88, rotate: -7, opacity: 0 }, { x: 0, y: 0, scale: 1, rotate: 0, opacity: 1 }, { stiffness: 330, damping: 27 });
      }
      drawer.querySelectorAll(".op-crystal-tile").forEach((tile, index) => {
        OverPulseMotion.spring(tile, { x: 0, y: 14, scale: 0.72, rotate: 30, opacity: 0 }, { x: 0, y: 0, scale: 1, rotate: 45, opacity: 1 }, { stiffness: 430, damping: 30, delay: 24 + index * 16 });
      });
    }

    function toggleDesktopDrawer(force) {
      const open = typeof force === "boolean" ? force : !desktopState.drawerOpen;
      desktopState.drawerOpen = open;
      const drawer = document.getElementById("desktop-app-drawer");
      if (open) {
        toggleDesktopUltron(false);
        if (drawer) {
          delete drawer.dataset.springClosing;
          drawer.classList.remove("hidden");
        }
        renderDesktopDrawer();
        const card = drawer ? drawer.querySelector(".op-drawer-card") : null;
        springDrawerOpen(drawer, card);
      } else {
        document.querySelectorAll("[data-desktop-drawer-open]").forEach((btn) => btn.setAttribute("aria-expanded", "false"));
        if (drawer && !drawer.classList.contains("hidden")) {
          const card = drawer.querySelector(".op-drawer-card");
          drawer.dataset.springClosing = "1";
          OverPulseMotion.spring(drawer, { x: 0, y: 0, scale: 1, rotate: 0, opacity: 1 }, { x: 0, y: 0, scale: 1, rotate: 0, opacity: 0 }, { stiffness: 430, damping: 40 });
          OverPulseMotion.spring(card, { x: 0, y: 0, scale: 1, rotate: 0, opacity: 1 }, { x: 0, y: 18, scale: 0.92, rotate: 5, opacity: 0 }, { stiffness: 430, damping: 38, onDone: () => {
            if (!desktopState.drawerOpen) {
              drawer.classList.add("hidden");
              delete drawer.dataset.springClosing;
              OverPulseMotion.reset(drawer);
              OverPulseMotion.reset(card);
            }
          } });
        } else {
          renderDesktopDrawer();
        }
      }
    }

    function openDesktopDrawerApp(id) {
      const app = DESKTOP_APP_DRAWER.find((item) => item.id === id);
      if (!app) return;
      if (desktopState.drawerOpen) toggleDesktopDrawer(false);
      else renderDesktopDrawer();
      const cfg = desktopState.config;
      if (cfg && cfg.windows && cfg.windows[app.target]) openDesktopApp(app.target);
    }

    async function setDesktopWorkspace(theme) {
      const cfg = desktopState.config;
      if (!cfg) return;
      const next = theme === "rgb-galaxy" ? "rgb-galaxy" : "cyberpunk-tokyo";
      cfg.wallpaper = next;
      desktopState.drawerOpen = false;
      renderDesktop();
      const workspace = document.getElementById("desktop-workspace");
      if (workspace) {
        OverPulseMotion.spring(workspace, { x: 0, y: 10, scale: 0.988, rotate: 0, opacity: 0.62 }, { x: 0, y: 0, scale: 1, rotate: 0, opacity: 1 }, { stiffness: 340, damping: 32 });
      }
      await desktopSave({ wallpaper: next });
    }

    function cycleDesktopMedia() {
      desktopState.mediaIndex = (desktopState.mediaIndex + 1) % DESKTOP_MEDIA_TRACKS.length;
      renderDesktopChrome(desktopState.config || DESKTOP_FALLBACK);
    }

    function renderDesktop() {
      const cfg = desktopState.config || DESKTOP_FALLBACK;
      renderDesktopChrome(cfg);
      renderDesktopQuick(cfg);
      renderDesktopRail(cfg);
      renderDesktopWindows(cfg);
      renderDesktopDrawer();
      renderDesktopUltronStatus();
      const err = document.getElementById("desktop-api-error");
      if (err) {
        err.textContent = apiErrors.desktop || "";
        err.classList.toggle("hidden", !apiErrors.desktop);
      }
    }

    function clampDesktopGeometry(app, el, geom) {
      const ws = document.getElementById("desktop-workspace");
      const wsW = ws ? ws.clientWidth : 900;
      const wsH = ws ? ws.clientHeight : 560;
      geom.w = Math.max(280, Math.min(Math.round(geom.w), Math.max(280, wsW - 8)));
      geom.h = Math.max(180, Math.min(Math.round(geom.h), Math.max(180, wsH - 8)));
      geom.x = Math.max(4, Math.min(Math.round(geom.x), Math.max(4, wsW - geom.w - 4)));
      geom.y = Math.max(4, Math.min(Math.round(geom.y), Math.max(4, wsH - geom.h - 4)));
      if (el) {
        el.style.width = `${geom.w}px`;
        el.style.height = `${geom.h}px`;
        el.style.left = `${geom.x}px`;
        el.style.top = `${geom.y}px`;
      }
      return geom;
    }

    function renderDesktopWindows(cfg) {
      const layer = document.getElementById("desktop-windows");
      if (!layer) return;
      const ws = document.getElementById("desktop-workspace");
      const wsW = ws ? ws.clientWidth : 900;
      const wsH = ws ? ws.clientHeight : 560;
      Object.keys(DESKTOP_APPS).forEach((app) => {
        const geom = cfg.windows && cfg.windows[app];
        if (!geom) return;
        let el = desktopWindowEl(app);
        if (!geom.open) {
          if (el) el.remove();
          return;
        }
        if (!el) el = createDesktopWindow(app, layer);
        if (desktopState.dragging !== app && desktopState.resizing !== app) {
          const fitW = Math.max(280, Math.min(geom.w, Math.max(280, wsW - 8)));
          const fitH = Math.max(180, Math.min(geom.h, Math.max(180, wsH - 8)));
          const left = Math.max(4, Math.min(geom.x, Math.max(4, wsW - fitW - 4)));
          const top = Math.max(4, Math.min(geom.y, Math.max(4, wsH - fitH - 4)));
          el.style.width = `${fitW}px`;
          el.style.height = `${fitH}px`;
          el.style.left = `${left}px`;
          el.style.top = `${top}px`;
        }
        el.classList.toggle("is-minimized", Boolean(geom.minimized));
        el.setAttribute("aria-hidden", geom.minimized ? "true" : "false");
      });
      document.querySelectorAll("[data-desktop-app]").forEach((btn) => {
        const app = btn.dataset.desktopApp;
        const geom = cfg.windows && cfg.windows[app];
        btn.classList.toggle("is-open", Boolean(geom && geom.open && !geom.minimized));
        btn.classList.toggle("is-minimized", Boolean(geom && geom.open && geom.minimized));
      });
    }

    function focusDesktopWindow(app) {
      const el = desktopWindowEl(app);
      if (!el) return;
      desktopState.z += 1;
      el.style.zIndex = String(desktopState.z);
    }

    function saveDesktopWindow(app) {
      const cfg = desktopState.config;
      if (!cfg || !cfg.windows || !cfg.windows[app]) return;
      const g = cfg.windows[app];
      desktopSave({ window: { app, x: g.x, y: g.y, w: g.w, h: g.h, open: Boolean(g.open), minimized: Boolean(g.minimized) } });
    }

    function openDesktopApp(app) {
      const cfg = desktopState.config;
      if (!cfg || !cfg.windows || !cfg.windows[app]) return;
      const geom = cfg.windows[app];
      if (geom.open && !geom.minimized) {
        focusDesktopWindow(app);
        return;
      }
      geom.open = true;
      geom.minimized = false;
      const ws = document.getElementById("desktop-workspace");
      clampDesktopGeometry(app, desktopWindowEl(app), geom);
      renderDesktop();
      const launchEl = desktopWindowEl(app);
      if (launchEl) {
        OverPulseMotion.spring(launchEl, { x: 0, y: 22, scale: 0.92, rotate: 0, opacity: 0 }, { x: 0, y: 0, scale: 1, rotate: 0, opacity: 1 }, { stiffness: 350, damping: 29 });
      }
      focusDesktopWindow(app);
      saveDesktopWindow(app);
    }

    function minimizeDesktopWindow(app) {
      const cfg = desktopState.config;
      if (!cfg || !cfg.windows || !cfg.windows[app]) return;
      cfg.windows[app].open = true;
      cfg.windows[app].minimized = true;
      renderDesktop();
      saveDesktopWindow(app);
    }

    function closeDesktopWindow(app) {
      const cfg = desktopState.config;
      if (!cfg || !cfg.windows || !cfg.windows[app]) return;
      cfg.windows[app].open = false;
      cfg.windows[app].minimized = false;
      renderDesktop();
      saveDesktopWindow(app);
    }

    function startDesktopDrag(event, app) {
      if (event.button !== undefined && event.button !== 0) return;
      if (event.target.closest("button, input, select, textarea, a")) return;
      const el = desktopWindowEl(app);
      const cfg = desktopState.config;
      if (!el || !cfg || !cfg.windows || !cfg.windows[app]) return;
      event.preventDefault();
      focusDesktopWindow(app);
      const geom = cfg.windows[app];
      const startX = event.clientX;
      const startY = event.clientY;
      const startLeft = el.offsetLeft;
      const startTop = el.offsetTop;
      desktopState.dragging = app;
      el.classList.add("is-dragging");
      const move = (ev) => {
        if (desktopState.dragging !== app) return;
        const x = startLeft + (ev.clientX - startX);
        const y = startTop + (ev.clientY - startY);
        el.style.left = `${x}px`;
        el.style.top = `${y}px`;
        geom.x = Math.round(x);
        geom.y = Math.round(y);
      };
      const end = () => {
        if (desktopState.dragging !== app) return;
        document.removeEventListener("pointermove", move);
        document.removeEventListener("pointerup", end);
        document.removeEventListener("pointercancel", end);
        desktopState.dragging = null;
        el.classList.remove("is-dragging");
        clampDesktopGeometry(app, el, geom);
        saveDesktopWindow(app);
      };
      document.addEventListener("pointermove", move);
      document.addEventListener("pointerup", end);
      document.addEventListener("pointercancel", end);
    }

    function startDesktopResize(event, app) {
      if (event.button !== undefined && event.button !== 0) return;
      const el = desktopWindowEl(app);
      const cfg = desktopState.config;
      if (!el || !cfg || !cfg.windows || !cfg.windows[app]) return;
      event.preventDefault();
      event.stopPropagation();
      focusDesktopWindow(app);
      const geom = cfg.windows[app];
      const startX = event.clientX;
      const startY = event.clientY;
      const startW = geom.w;
      const startH = geom.h;
      desktopState.resizing = app;
      const move = (ev) => {
        if (desktopState.resizing !== app) return;
        geom.w = Math.max(280, startW + (ev.clientX - startX));
        geom.h = Math.max(180, startH + (ev.clientY - startY));
        clampDesktopGeometry(app, el, geom);
      };
      const end = () => {
        if (desktopState.resizing !== app) return;
        document.removeEventListener("pointermove", move);
        document.removeEventListener("pointerup", end);
        document.removeEventListener("pointercancel", end);
        desktopState.resizing = null;
        clampDesktopGeometry(app, el, geom);
        saveDesktopWindow(app);
      };
      document.addEventListener("pointermove", move);
      document.addEventListener("pointerup", end);
      document.addEventListener("pointercancel", end);
    }

    function createDesktopWindow(app, layer) {
      const meta = DESKTOP_APPS[app] || { title: app };
      const el = desktopNode("section", "op-desktop-window");
      el.dataset.app = app;
      el.setAttribute("role", "dialog");
      el.setAttribute("aria-label", meta.title);
      el.style.zIndex = String(++desktopState.z);
      const bar = desktopNode("div", "op-window-titlebar");
      bar.appendChild(desktopNode("span", "op-window-title", meta.title));
      const actions = desktopNode("div", "op-window-actions");
      const minBtn = desktopNode("button", "op-window-btn", "−");
      minBtn.type = "button";
      minBtn.setAttribute("aria-label", `Minimize ${meta.title}`);
      minBtn.addEventListener("click", (ev) => { ev.stopPropagation(); minimizeDesktopWindow(app); });
      const closeBtn = desktopNode("button", "op-window-btn is-close", "×");
      closeBtn.type = "button";
      closeBtn.setAttribute("aria-label", `Close ${meta.title}`);
      closeBtn.addEventListener("click", (ev) => { ev.stopPropagation(); closeDesktopWindow(app); });
      actions.append(minBtn, closeBtn);
      bar.appendChild(actions);
      bar.addEventListener("pointerdown", (ev) => startDesktopDrag(ev, app));
      el.addEventListener("pointerdown", () => focusDesktopWindow(app), true);
      const body = desktopNode("div", "op-window-body");
      body.dataset.app = app;
      const resize = desktopNode("div", "op-window-resize");
      resize.setAttribute("aria-hidden", "true");
      resize.addEventListener("pointerdown", (ev) => startDesktopResize(ev, app));
      el.append(bar, body, resize);
      layer.appendChild(el);
      buildDesktopAppBody(app, body);
      return el;
    }

    function buildDesktopAppBody(app, body) {
      if (app === "web") buildDesktopWeb(body);
      else if (app === "files") buildDesktopFiles(body);
      else if (app === "pc") refreshDesktopPc(body);
      else if (app === "gaming") refreshDesktopGaming(body);
      else if (app === "terminal") buildDesktopTerminal(body);
      else if (app === "vm") buildDesktopVm(body);
      else if (app === "store") buildDesktopStore(body);
      else if (app === "settings") buildDesktopSettings(body);
      else if (app === "trash") buildDesktopTrash(body);
      else if (app === "power") buildDesktopPower(body);
    }

    function buildDesktopTerminal(body) {
      body.textContent = "";
      const out = desktopNode("div", "op-terminal-output");
      out.setAttribute("aria-live", "polite");
      out.textContent = desktopState.terminalLines.join("\n");
      const form = desktopNode("form", "op-terminal-form");
      const input = desktopNode("input", "op-win-input");
      input.type = "text";
      input.placeholder = "help, ls, gpu, hz 144, theme rgb-galaxy, open store";
      input.setAttribute("aria-label", "Terminal command");
      const send = desktopNode("button", "op-win-btn is-active", "Run");
      send.type = "submit";
      form.append(input, send);
      form.addEventListener("submit", (event) => {
        event.preventDefault();
        const raw = input.value.trim();
        if (!raw) return;
        input.value = "";
        desktopState.terminalLines.push(`overpulse@desktop ${desktopState.terminalCwd}$ ${raw}`);
        runDesktopTerminalCommand(raw);
        if (desktopState.terminalLines.length > 80) desktopState.terminalLines = desktopState.terminalLines.slice(-80);
        out.textContent = desktopState.terminalLines.join("\n");
        out.scrollTop = out.scrollHeight;
      });
      body.append(out, form);
    }

    function runDesktopTerminalCommand(raw) {
      const cfg = desktopState.config;
      const parts = raw.split(/\s+/);
      const cmd = (parts[0] || "").toLowerCase();
      const controls = desktopControls(cfg);
      const push = (line) => desktopState.terminalLines.push(line);
      if (cmd === "help") { push("Commands: help, ls, pwd, whoami, date, gpu, hz <60|90|120|144>, theme <cyberpunk-tokyo|rgb-galaxy>, hud, ultron, open <web|files|pc|gaming|terminal|vm|store|settings>, clear"); return; }
      if (cmd === "clear") { desktopState.terminalLines = ["OverPulse Desktop terminal • local sandbox"]; return; }
      if (cmd === "ls") { push("Desktop  Documents  Downloads  Games  Linux  Media  config  desktop.json"); return; }
      if (cmd === "pwd") { push(`/home/overpulse/${desktopState.terminalCwd === "~" ? "" : desktopState.terminalCwd}`); return; }
      if (cmd === "whoami") { push("overpulse"); return; }
      if (cmd === "date") { push(new Date().toString()); return; }
      if (cmd === "gpu" || cmd === "status") { push(`${desktopTelemetryText(cfg)} • Guard ${desktopGuard()} • PC FEX-Emu / Box64 / Proton / DInput`); return; }
      if (cmd === "hz") {
        const hz = Number(parts[1]);
        if ([60, 90, 120, 144].includes(hz)) {
          if (cfg) { cfg.controls = controls; cfg.controls.display_hz = hz; }
          push(`Display refresh rate set to ${hz} Hz.`);
          renderDesktop();
          desktopSave({ controls: { display_hz: hz } });
        } else push("Usage: hz <60|90|120|144>");
        return;
      }
      if (cmd === "theme") {
        const theme = parts[1] === "rgb-galaxy" ? "rgb-galaxy" : (parts[1] === "cyberpunk-tokyo" ? "cyberpunk-tokyo" : "");
        if (theme) { setDesktopWorkspace(theme); push(`Workspace theme set to ${theme}.`); } else push("Usage: theme <cyberpunk-tokyo|rgb-galaxy>");
        return;
      }
      if (cmd === "hud") {
        if (cfg && cfg.toggles) cfg.toggles.gaming_hud = !(cfg.toggles.gaming_hud === true);
        push(`Gaming HUD ${cfg && cfg.toggles && cfg.toggles.gaming_hud ? "enabled" : "disabled"}.`);
        renderDesktop();
        desktopSave({ toggles: { gaming_hud: Boolean(cfg && cfg.toggles && cfg.toggles.gaming_hud) } });
        return;
      }
      if (cmd === "ultron") {
        const next = !(controls.ultron_ai !== false);
        if (cfg) { cfg.controls = controls; cfg.controls.ultron_ai = next; }
        push(`Local Ultron AI ${next ? "active" : "off"}.`);
        renderDesktop();
        desktopSave({ controls: { ultron_ai: next } });
        return;
      }
      if (cmd === "open") {
        const target = (parts[1] || "").toLowerCase();
        if (cfg && cfg.windows && cfg.windows[target]) { push(`Opening ${target}...`); openDesktopApp(target); } else push("Usage: open <web|files|pc|gaming|terminal|vm|store|settings>");
        return;
      }
      push(`Unknown command: ${cmd}. Type help.`);
    }

    function buildDesktopVm(body) {
      body.textContent = "";
      const running = desktopState.vmRunning || (desktopState.vmRunning = { ubuntu: false, debian: true, wine: true });
      body.appendChild(desktopNode("div", "op-win-muted", "PC Compatibility bridge: FEX-Emu, Box64, Proton, DInput. Adreno / Vulkan Linux Bridge: active."));
      const list = desktopNode("div", "op-vm-grid");
      [
        ["ubuntu", "Ubuntu 24.04 ARM64", "Container rootfs • Linux / VM"],
        ["debian", "Debian 12 Rootfs", "Container rootfs • Linux / VM"],
        ["wine", "Wine / Proton Runtime", "FEX-Emu + Box64 + DXVK async"]
      ].forEach(([id, name, detail]) => {
        const card = desktopNode("div", "op-vm-card");
        const head = desktopNode("div", "op-store-head");
        head.appendChild(desktopNode("strong", "", name));
        head.appendChild(desktopNode("span", "op-win-badge" + (running[id] ? " is-ok" : ""), running[id] ? "RUNNING" : "STOPPED"));
        card.appendChild(head);
        card.appendChild(desktopNode("div", "op-win-muted", detail));
        const actions = desktopNode("div", "op-win-actions");
        const toggle = desktopNode("button", "op-win-btn" + (running[id] ? " is-danger" : " is-active"), running[id] ? "Stop container" : "Start container");
        toggle.type = "button";
        toggle.addEventListener("click", () => { running[id] = !running[id]; buildDesktopVm(body); });
        const pcBtn = desktopNode("button", "op-win-btn", "PC Compat");
        pcBtn.type = "button";
        pcBtn.addEventListener("click", () => openDesktopApp("pc"));
        actions.append(toggle, pcBtn);
        card.appendChild(actions);
        list.appendChild(card);
      });
      body.appendChild(list);
    }

    function buildDesktopStore(body) {
      body.textContent = "";
      body.appendChild(desktopNode("div", "op-win-muted", "Local app catalog. Entries open the matching desktop surface; no remote downloads run from this window."));
      const grid = desktopNode("div", "op-store-grid");
      [
        ["Steam", "Gaming", "Game library and Proton launcher", "store", "ST"],
        ["Lutris", "Gaming", "Linux runners and Wine prefixes", "vm", "LT"],
        ["Discord", "Media", "Local chat surface", "web", "DC"],
        ["Spotify", "Media", "Synthwave Mix and local playback", "web", "SP"],
        ["VS Code", "Desktop", "Code workspace and file browser", "files", "VS"],
        ["Blender", "Media", "3D render and GPU preview", "gaming", "BL"]
      ].forEach(([name, category, detail, target, glyph]) => {
        const card = desktopNode("div", "op-store-card");
        const head = desktopNode("div", "op-store-head");
        head.appendChild(desktopNode("strong", "", `${glyph} • ${name}`));
        head.appendChild(desktopNode("span", "op-win-badge", category));
        card.appendChild(head);
        card.appendChild(desktopNode("div", "op-win-muted", detail));
        const open = desktopNode("button", "op-win-btn is-active", `Open ${name}`);
        open.type = "button";
        open.addEventListener("click", () => openDesktopApp(target));
        card.appendChild(open);
        grid.appendChild(card);
      });
      body.appendChild(grid);
    }

    function openLocalWeb(url, replyEl) {
      if (desktopState.config && desktopState.config.toggles && desktopState.config.toggles.wifi === false) {
        if (replyEl) replyEl.textContent = "Wi-Fi is off in quick settings. Turn it on to open local pages.";
        return;
      }
      let parsed;
      try {
        parsed = new URL(url);
      } catch (_) {
        if (replyEl) replyEl.textContent = "Enter a valid local address.";
        return;
      }
      const hosts = ["127.0.0.1", "localhost", "[::1]"];
      if (!["http:", "https:"].includes(parsed.protocol) || !hosts.includes(parsed.hostname)) {
        if (replyEl) replyEl.textContent = "Only local addresses open here (127.0.0.1, localhost, or [::1]).";
        return;
      }
      if (replyEl) replyEl.textContent = `Opening local address ${parsed.href}`;
      window.open(parsed.href, "_blank", "noopener");
    }

    function buildDesktopWeb(body) {
      body.textContent = "";
      body.appendChild(desktopNode("div", "op-win-muted", "Local web launcher. Only 127.0.0.1, localhost, and [::1] addresses open here."));
      const form = desktopNode("form", "op-win-form");
      const input = desktopNode("input", "op-win-input");
      input.type = "text";
      input.value = desktopState.webUrl;
      input.placeholder = "http://127.0.0.1:8765/";
      input.setAttribute("aria-label", "Local web address");
      const openBtn = desktopNode("button", "op-win-btn is-active", "Open");
      openBtn.type = "submit";
      form.append(input, openBtn);
      const quickLinks = [
        ["Hub UI", "http://127.0.0.1:8765/"],
        ["Local AI", "http://127.0.0.1:8081/"]
      ];
      const quick = desktopNode("div", "op-win-actions");
      const reply = desktopNode("div", "op-win-reply", "Hub UI: http://127.0.0.1:8765/ • Local AI: http://127.0.0.1:8081/");
      quickLinks.forEach(([label, url]) => {
        const b = desktopNode("button", "op-win-btn", label);
        b.type = "button";
        b.addEventListener("click", () => { input.value = url; desktopState.webUrl = url; openLocalWeb(url, reply); });
        quick.appendChild(b);
      });
      form.addEventListener("submit", (event) => {
        event.preventDefault();
        const url = input.value.trim();
        if (!url) return;
        desktopState.webUrl = url;
        openLocalWeb(url, reply);
      });
      body.append(form, quick, reply);
    }

    function buildDesktopFiles(body) {
      body.textContent = "";
      const head = desktopNode("div", "op-win-actions");
      const refresh = desktopNode("button", "op-win-btn", "Refresh");
      refresh.type = "button";
      refresh.addEventListener("click", async () => {
        await loadDesktop();
        if (document.body.contains(body)) buildDesktopFiles(body);
      });
      head.appendChild(refresh);
      body.append(head, desktopNode("div", "op-win-muted", "Read-only places. These fixed folders stay inside the user home area."));
      const places = Array.isArray(desktopState.places) ? desktopState.places : [];
      if (!places.length) body.appendChild(desktopNode("div", "op-win-reply", "No places found. Tap Refresh."));
      places.forEach((place) => {
        const card = desktopNode("div", "op-win-card");
        card.appendChild(desktopNode("strong", "", `${place.label || place.id} • ${place.exists ? `${place.count || 0} items` : "not created yet"}`));
        card.appendChild(desktopNode("div", "op-win-muted", place.path || ""));
        if (Array.isArray(place.entries) && place.entries.length) {
          card.appendChild(desktopNode("div", "op-win-muted", place.entries.join(" • ")));
        }
        body.appendChild(card);
      });
    }

    async function refreshDesktopPc(body) {
      body.textContent = "";
      body.appendChild(desktopNode("div", "op-win-muted", "Loading PC compatibility..."));
      desktopState.pcError = "";
      try {
        const r = await fetch("/api/pc/config");
        if (!r.ok) throw await responseError(r);
        const d = await r.json();
        desktopState.pc = d.pc_compat || {};
        desktopState.pcManifest = d.manifest || {};
      } catch (error) {
        desktopState.pc = desktopState.pc || { backend: "fex-arm64ec", profile: "balanced", driver: "turnip-vulkan" };
        desktopState.pcManifest = desktopState.pcManifest || {};
        desktopState.pcError = apiErrorMessage("PC config", "/api/pc/config", error);
      }
      if (document.body.contains(body)) buildDesktopPc(body);
    }

    function buildDesktopPc(body) {
      body.textContent = "";
      const pc = desktopState.pc || {};
      const manifest = desktopState.pcManifest || {};
      const layers = manifest.layers && typeof manifest.layers === "object" ? manifest.layers : {};
      const summary = desktopNode("div", "op-win-card");
      summary.appendChild(desktopNode("strong", "", "Active PC profile"));
      summary.appendChild(desktopNode("div", "op-win-reply", `${pc.backend || "fex-arm64ec"} • ${pc.profile || "balanced"} • ${pc.driver || "turnip-vulkan"}`));
      if (desktopState.pcError) summary.appendChild(desktopNode("div", "op-win-muted", desktopState.pcError));
      body.appendChild(summary);
      const layerCard = desktopNode("div", "op-win-card");
      layerCard.appendChild(desktopNode("strong", "", "Compatibility layers"));
      [["FEX", layers.fex], ["Box64", layers.box64], ["Proton", layers.proton], ["DInput", layers.dinput]].forEach(([label, info]) => {
        const row = desktopNode("div", "op-win-row");
        row.appendChild(desktopNode("span", "", label));
        const text = info ? `${info.enabled === false ? "Off" : "On"} • ${info.profile || info.mode || info.override_dll || "default"}` : "default";
        row.appendChild(desktopNode("strong", "", text));
        layerCard.appendChild(row);
      });
      body.appendChild(layerCard);
      const fill = (key, values, current) => {
        const card = desktopNode("div", "op-win-card");
        card.appendChild(desktopNode("strong", "", key[0].toUpperCase() + key.slice(1)));
        const actions = desktopNode("div", "op-win-actions");
        values.forEach((value) => {
          const b = desktopNode("button", "op-win-btn" + (value === current ? " is-active" : ""), value);
          b.type = "button";
          b.addEventListener("click", () => saveDesktopPcField(key, value, body));
          actions.appendChild(b);
        });
        card.appendChild(actions);
        body.appendChild(card);
      };
      fill("profile", ["eco", "balanced", "performance"], pc.profile);
      fill("backend", ["fex-arm64ec", "box64"], pc.backend);
      fill("driver", ["turnip-vulkan", "system-vulkan", "wined3d-gl"], pc.driver);
    }

    async function saveDesktopPcField(key, value, body) {
      try {
        const payload = {};
        payload[key] = value;
        const r = await fetch("/api/pc/config", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(payload) });
        if (!r.ok) throw await responseError(r);
        const d = await r.json();
        desktopState.pc = d.pc_compat || desktopState.pc || {};
        desktopState.pcError = "";
        clearApiError("desktop-pc");
      } catch (error) {
        desktopState.pcError = apiErrorMessage("PC config", "/api/pc/config", error);
      }
      if (document.body.contains(body)) buildDesktopPc(body);
      renderDesktop();
    }

    async function refreshDesktopGaming(body) {
      body.textContent = "";
      body.appendChild(desktopNode("div", "op-win-muted", "Loading Gaming HUD..."));
      desktopState.gamingError = "";
      try {
        const r = await fetch("/api/gaming-hud");
        if (!r.ok) throw await responseError(r);
        desktopState.gaming = await r.json();
      } catch (error) {
        desktopState.gamingError = apiErrorMessage("Gaming HUD", "/api/gaming-hud", error);
      }
      if (document.body.contains(body)) buildDesktopGaming(body);
    }

    function buildDesktopGaming(body) {
      body.textContent = "";
      const d = desktopState.gaming;
      if (!d) {
        const card = desktopNode("div", "op-win-card");
        card.appendChild(desktopNode("strong", "", "Gaming HUD unavailable"));
        card.appendChild(desktopNode("div", "op-win-muted", desktopState.gamingError || "No HUD data yet."));
        const refresh = desktopNode("button", "op-win-btn", "Retry");
        refresh.type = "button";
        refresh.addEventListener("click", () => refreshDesktopGaming(body));
        card.appendChild(refresh);
        body.appendChild(card);
        return;
      }
      const telemetry = d.telemetry || {};
      const head = desktopNode("div", "op-win-card");
      head.appendChild(desktopNode("strong", "", "Performance"));
      head.appendChild(desktopNode("div", "op-win-reply", `${telemetry.fps ?? 0} FPS • CPU ${telemetry.cpu ?? 0}% • GPU ${telemetry.gpu ?? 0}% • NPU ${telemetry.npu ?? 0}% • ${telemetry.temp_c ?? 0}°C`));
      const lockRow = desktopNode("div", "op-win-row");
      lockRow.appendChild(desktopNode("span", "", "Workload lock"));
      const lockBadge = desktopNode("span", "op-win-badge" + (d.workload_lock ? " is-warn" : " is-ok"), d.workload_lock ? "BUSY" : "CLEAR");
      lockRow.appendChild(lockBadge);
      head.appendChild(lockRow);
      body.appendChild(head);
      const modeCard = desktopNode("div", "op-win-card");
      modeCard.appendChild(desktopNode("strong", "", "Game Mode"));
      modeCard.appendChild(desktopNode("div", "op-win-muted", "Fast, Medium, or Save. Each mode sets its thermal profile."));
      const modeActions = desktopNode("div", "op-win-actions");
      [["fast", "Fast"], ["medium", "Medium"], ["save", "Save"]].forEach(([mode, label]) => {
        const b = desktopNode("button", "op-win-btn" + (d.game_mode === mode ? " is-active" : ""), label);
        b.type = "button";
        b.addEventListener("click", () => updateDesktopGaming("game_mode", mode, body));
        modeActions.appendChild(b);
      });
      modeCard.appendChild(modeActions);
      body.appendChild(modeCard);
      const profileCard = desktopNode("div", "op-win-card");
      profileCard.appendChild(desktopNode("strong", "", "Thermal profile"));
      const profileActions = desktopNode("div", "op-win-actions");
      ["OverPulse Max", "Balanced", "Battery"].forEach((profile) => {
        const b = desktopNode("button", "op-win-btn" + (d.thermal_profile === profile ? " is-active" : ""), profile);
        b.type = "button";
        b.addEventListener("click", () => updateDesktopGaming("thermal_profile", profile, body));
        profileActions.appendChild(b);
      });
      profileCard.appendChild(profileActions);
      body.appendChild(profileCard);
      const actions = desktopNode("div", "op-win-actions");
      const lockBtn = desktopNode("button", "op-win-btn" + (d.workload_lock ? " is-danger" : ""), d.workload_lock ? "Release workload lock" : "Hold workload lock");
      lockBtn.type = "button";
      lockBtn.addEventListener("click", () => updateDesktopGaming("workload_lock", !d.workload_lock, body));
      const refresh = desktopNode("button", "op-win-btn", "Refresh");
      refresh.type = "button";
      refresh.addEventListener("click", () => refreshDesktopGaming(body));
      const modeBtn = desktopNode("button", "op-win-btn is-active", "Switch to Gaming Mode");
      modeBtn.type = "button";
      modeBtn.addEventListener("click", () => setMode("gaming"));
      actions.append(lockBtn, refresh, modeBtn);
      body.appendChild(actions);
    }

    async function updateDesktopGaming(key, value, body) {
      try {
        const r = await fetch("/api/gaming-hud", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ key, value }) });
        if (!r.ok) throw await responseError(r);
        desktopState.gaming = await r.json();
        desktopState.gamingError = "";
        await refreshStatus();
        renderDesktop();
      } catch (error) {
        desktopState.gamingError = apiErrorMessage("Gaming HUD update", "/api/gaming-hud", error);
        showApiError("desktop", desktopState.gamingError);
      }
      if (document.body.contains(body)) buildDesktopGaming(body);
    }

    async function saveDesktopControl(key, value, body) {
      const cfg = desktopState.config;
      if (!cfg) return;
      cfg.controls = desktopControls(cfg);
      cfg.controls[key] = value;
      renderDesktop();
      await desktopSave({ controls: { [key]: value } });
      if (body && document.body.contains(body)) buildDesktopSettings(body);
    }

    function buildDesktopSettings(body) {
      body.textContent = "";
      const cfg = desktopState.config || DESKTOP_FALLBACK;
      const controls = desktopControls(cfg);
      const modes = (state.config && state.config.modes) || {};
      const modesCard = desktopNode("div", "op-win-card");
      modesCard.appendChild(desktopNode("strong", "", "Display Mode"));
      const modeActions = desktopNode("div", "op-win-actions");
      Object.entries(modes).forEach(([id, info]) => {
        const active = (state.config.active_mode || "auto") === id;
        const b = desktopNode("button", "op-win-btn" + (active ? " is-active" : ""), (info && info.label) || id);
        b.type = "button";
        b.addEventListener("click", () => setMode(id));
        modeActions.appendChild(b);
      });
      modesCard.appendChild(modeActions);
      body.appendChild(modesCard);
      const workspaceCard = desktopNode("div", "op-win-card");
      workspaceCard.appendChild(desktopNode("strong", "", "Workspace Theme"));
      const wsActions = desktopNode("div", "op-win-actions");
      [["cyberpunk-tokyo", "Cyberpunk Tokyo"], ["rgb-galaxy", "RGB Galaxy"]].forEach(([id, label]) => {
        const b = desktopNode("button", "op-win-btn" + (desktopWorkspaceTheme(cfg) === id ? " is-active" : ""), label);
        b.type = "button";
        b.addEventListener("click", async () => {
          await setDesktopWorkspace(id);
          if (document.body.contains(body)) buildDesktopSettings(body);
        });
        wsActions.appendChild(b);
      });
      workspaceCard.appendChild(wsActions);
      body.appendChild(workspaceCard);
      const controlsCard = desktopNode("div", "op-win-card");
      controlsCard.appendChild(desktopNode("strong", "", "Tactical Controls"));
      const addChoiceRow = (label, options, current, onPick) => {
        const row = desktopNode("div", "op-win-row");
        row.appendChild(desktopNode("span", "", label));
        const actions = desktopNode("div", "op-win-actions");
        options.forEach(([value, text]) => {
          const b = desktopNode("button", "op-win-btn" + (value === current ? " is-active" : ""), text);
          b.type = "button";
          b.addEventListener("click", () => onPick(value));
          actions.appendChild(b);
        });
        row.appendChild(actions);
        controlsCard.appendChild(row);
      };
      addChoiceRow("Display refresh rate", ["60", "90", "120", "144"].map((hz) => [hz, `${hz} Hz`]), String(controls.display_hz), (value) => saveDesktopControl("display_hz", Number(value), body));
      addChoiceRow("Dolby Audio profile", ["Cinema", "Music", "Game", "Off"].map((v) => [v, v]), controls.dolby, (value) => saveDesktopControl("dolby", value, body));
      addChoiceRow("Workload profile", ["Clear", "Balanced"].map((v) => [v, v]), controls.workload_profile, (value) => saveDesktopControl("workload_profile", value, body));
      addChoiceRow("Local Ultron AI", [["true", "On"], ["false", "Off"]], controls.ultron_ai === false ? "false" : "true", (value) => saveDesktopControl("ultron_ai", value === "true", body));
      body.appendChild(controlsCard);
      const togglesCard = desktopNode("div", "op-win-card");
      togglesCard.appendChild(desktopNode("strong", "", "Desktop Toggles"));
      const toggles = cfg.toggles || {};
      [["wifi", "Wi-Fi"], ["bluetooth", "Bluetooth"], ["gaming_hud", "Gaming HUD"], ["audio", "Audio"]].forEach(([id, label]) => {
        const row = desktopNode("div", "op-win-row");
        row.appendChild(desktopNode("span", "", label));
        const b = desktopNode("button", "op-win-btn" + (toggles[id] ? " is-active" : ""), toggles[id] ? "On" : "Off");
        b.type = "button";
        b.addEventListener("click", () => {
          const next = !(desktopState.config.toggles[id] === true);
          desktopState.config.toggles[id] = next;
          renderDesktop();
          desktopSave({ toggles: { [id]: next } }).then(() => { if (document.body.contains(body)) buildDesktopSettings(body); });
        });
        row.appendChild(b);
        togglesCard.appendChild(row);
      });
      body.appendChild(togglesCard);
      const about = desktopNode("div", "op-win-card");
      about.appendChild(desktopNode("strong", "", "Desktop workspace"));
      about.appendChild(desktopNode("div", "op-win-muted", "Freeform windows keep their size and position in ~/.config/overpulse/desktop.json. Saved layouts stay local."));
      const reset = desktopNode("button", "op-win-btn is-danger", "Reset desktop layout and alerts");
      reset.type = "button";
      reset.addEventListener("click", async () => {
        await desktopSave({ action: "reset" });
        if (document.body.contains(body)) buildDesktopSettings(body);
      });
      about.appendChild(reset);
      body.appendChild(about);
    }

    function buildDesktopTrash(body) {
      body.textContent = "";
      const cfg = desktopState.config || DESKTOP_FALLBACK;
      const trash = Array.isArray(cfg.trash) ? cfg.trash : [];
      const head = desktopNode("div", "op-win-card");
      head.appendChild(desktopNode("strong", "", `Dismissed alerts • ${trash.length}`));
      head.appendChild(desktopNode("div", "op-win-muted", "Dismissed alerts stay here until you clear the trash."));
      const clear = desktopNode("button", "op-win-btn is-danger", "Clear Trash");
      clear.type = "button";
      clear.disabled = trash.length === 0;
      clear.addEventListener("click", async () => {
        await desktopSave({ action: "clear_trash" });
        if (document.body.contains(body)) buildDesktopTrash(body);
      });
      head.appendChild(clear);
      body.appendChild(head);
      if (!trash.length) {
        body.appendChild(desktopNode("div", "op-win-reply", "Trash is empty."));
        return;
      }
      trash.forEach((item) => {
        const card = desktopNode("div", "op-win-card");
        card.appendChild(desktopNode("strong", "", item.title || "Alert"));
        card.appendChild(desktopNode("div", "op-win-muted", `${item.group || "Alert"} • ${item.body || ""}`));
        body.appendChild(card);
      });
    }

    function buildDesktopPower(body) {
      body.textContent = "";
      const card = desktopNode("div", "op-win-card");
      card.appendChild(desktopNode("strong", "", "Power and session"));
      card.appendChild(desktopNode("div", "op-win-muted", "Power actions stay inside the user interface. OverPulse does not reboot or power off the device from here."));
      const actions = desktopNode("div", "op-win-actions");
      const exitBtn = desktopNode("button", "op-win-btn is-active", "Exit Desktop");
      exitBtn.type = "button";
      exitBtn.addEventListener("click", exitDesktop);
      const lockBtn = desktopNode("button", "op-win-btn", "Lock Screen");
      lockBtn.type = "button";
      lockBtn.addEventListener("click", () => openLockscreen("front"));
      const reloadBtn = desktopNode("button", "op-win-btn", "Reload Hub UI");
      reloadBtn.type = "button";
      reloadBtn.addEventListener("click", () => location.reload());
      actions.append(exitBtn, lockBtn, reloadBtn);
      card.appendChild(actions);
      body.appendChild(card);
    }

    function exitDesktop() {
      const target = desktopState.previousMode && desktopState.previousMode !== "desktop" ? desktopState.previousMode : "auto";
      state.view = "home";
      setMode(target);
    }

    function toggleDesktopUltron(force) {
      const open = typeof force === "boolean" ? force : !desktopState.ultronOpen;
      desktopState.ultronOpen = open;
      const drawer = document.getElementById("desktop-ultron-drawer");
      if (drawer) drawer.classList.toggle("hidden", !open);
      const topBtn = document.getElementById("desktop-ultron");
      if (topBtn) topBtn.setAttribute("aria-expanded", open ? "true" : "false");
      const quickBtn = document.querySelector('[data-desktop-quick="ultron"]');
      if (quickBtn) {
        quickBtn.setAttribute("aria-expanded", open ? "true" : "false");
        quickBtn.classList.toggle("is-active", open);
      }
      if (open) renderDesktopUltronStatus();
    }

    function renderDesktopUltronStatus() {
      const statusEl = document.getElementById("desktop-ultron-status");
      if (!statusEl) return;
      const s = state.status || {};
      const guard = desktopGuard();
      const endpoint = (s.llama_endpoint_ok || s.llama_running || desktopState.runtime.llama_running) ? "online" : "offline";
      const pc = desktopState.runtime.pc_compat || s.pc_compat || {};
      statusEl.textContent = `Guard ${guard} • Mode ${(state.config && state.config.active_mode) || "auto"} • Local AI ${endpoint} • PC ${pc.profile || "balanced"}`;
    }

    async function sendDesktopUltron(prompt) {
      const input = document.getElementById("desktop-ultron-prompt");
      const reply = document.getElementById("desktop-ultron-reply");
      const send = document.getElementById("desktop-ultron-send");
      const text = String(prompt !== undefined && prompt !== null ? prompt : (input ? input.value : "")).trim();
      if (!text) {
        if (reply) reply.textContent = "Enter a short question.";
        return;
      }
      if (reply) reply.textContent = "ULTRON is thinking...";
      if (send) send.disabled = true;
      try {
        const r = await fetch("/api/llm/chat", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ prompt: text })
        });
        if (!r.ok) throw await responseError(r);
        const d = await r.json();
        if (reply) reply.textContent = String(d.reply || "No reply.");
      } catch (error) {
        if (reply) reply.textContent = apiErrorMessage("ULTRON", "/api/llm/chat", error);
      } finally {
        if (send) send.disabled = false;
      }
    }

    async function handleDesktopQuick(id) {
      const cfg = desktopState.config;
      if (!cfg) return;
      const controls = desktopControls(cfg);
      cfg.controls = controls;
      if (id === "display") {
        const rates = [60, 90, 120, 144];
        const current = Number(controls.display_hz) || 120;
        const next = rates[(rates.indexOf(current) + 1) % rates.length];
        controls.display_hz = next;
        renderDesktop();
        await desktopSave({ controls: { display_hz: next } });
        return;
      }
      if (id === "ultron") {
        const next = controls.ultron_ai === false;
        controls.ultron_ai = next;
        renderDesktop();
        await desktopSave({ controls: { ultron_ai: next } });
        return;
      }
      if (id === "workload") {
        const next = controls.workload_profile === "Balanced" ? "Clear" : "Balanced";
        controls.workload_profile = next;
        renderDesktop();
        await refreshStatus();
        await desktopSave({ controls: { workload_profile: next } });
        return;
      }
      if (id in (cfg.toggles || {})) {
        const next = !(cfg.toggles[id] === true);
        cfg.toggles[id] = next;
        renderDesktop();
        await desktopSave({ toggles: { [id]: next } });
      }
    }

    function initDesktop() {
      const on = (id, fn) => { const el = document.getElementById(id); if (el) el.addEventListener("click", fn); };
      on("desktop-back", exitDesktop);
      on("desktop-home", () => { state.view = "home"; setMode("auto"); });
      on("desktop-ultron", () => toggleDesktopUltron());
      on("desktop-ultron-close", () => toggleDesktopUltron(false));
      on("desktop-media-ticker", cycleDesktopMedia);
      on("desktop-drawer-close", () => toggleDesktopDrawer(false));
      document.querySelectorAll("[data-desktop-drawer-open]").forEach((btn) => {
        btn.addEventListener("click", () => toggleDesktopDrawer());
      });
      document.querySelectorAll("[data-desktop-workspace-tab]").forEach((tab) => {
        tab.addEventListener("click", () => setDesktopWorkspace(tab.dataset.desktopWorkspaceTab));
      });
      document.querySelectorAll("[data-desktop-category]").forEach((tab) => {
        tab.addEventListener("click", () => {
          desktopState.drawerCategory = tab.dataset.desktopCategory || "all";
          renderDesktopDrawer();
          const grid = document.getElementById("desktop-drawer-grid");
          if (grid) {
            OverPulseMotion.spring(grid, { x: 0, y: 10, scale: 0.985, rotate: 0, opacity: 0.35 }, { x: 0, y: 0, scale: 1, rotate: 0, opacity: 1 }, { stiffness: 380, damping: 32 });
          }
        });
      });
      const drawer = document.getElementById("desktop-app-drawer");
      if (drawer) drawer.addEventListener("click", (event) => { if (event.target === drawer) toggleDesktopDrawer(false); });
      const search = document.getElementById("desktop-drawer-search");
      if (search) search.addEventListener("input", () => { desktopState.drawerQuery = search.value; renderDesktopDrawer(); });
      document.querySelectorAll("[data-desktop-slider]").forEach((input) => {
        const key = input.dataset.desktopSlider;
        input.addEventListener("input", () => {
          const cfg = desktopState.config;
          if (!cfg) return;
          const value = Math.max(0, Math.min(100, Math.round(Number(input.value) || 0)));
          cfg.controls = desktopControls(cfg);
          cfg.controls[key] = value;
          const label = document.querySelector(`[data-slider-value="${key}"]`);
          if (label) label.textContent = `${value}%`;
        });
        input.addEventListener("change", () => {
          const value = Math.max(0, Math.min(100, Math.round(Number(input.value) || 0)));
          desktopSave({ controls: { [key]: value } });
        });
      });
      document.querySelectorAll("[data-desktop-quick]").forEach((btn) => {
        btn.addEventListener("click", () => handleDesktopQuick(btn.dataset.desktopQuick));
      });
      document.querySelectorAll("[data-desktop-app]").forEach((btn) => {
        btn.addEventListener("click", () => openDesktopApp(btn.dataset.desktopApp));
      });
      const ultraForm = document.getElementById("desktop-ultron-form");
      if (ultraForm) {
        ultraForm.addEventListener("submit", (event) => {
          event.preventDefault();
          const input = document.getElementById("desktop-ultron-prompt");
          const prompt = input ? input.value.trim() : "";
          if (input) input.value = "";
          sendDesktopUltron(prompt);
        });
      }
      document.querySelectorAll("[data-desktop-ultron-prompt]").forEach((btn) => {
        btn.addEventListener("click", () => {
          const prompt = btn.dataset.desktopUltronPrompt || "";
          const input = document.getElementById("desktop-ultron-prompt");
          if (input) input.value = prompt;
          sendDesktopUltron(prompt);
        });
      });
      document.addEventListener("keydown", (event) => {
        if (event.key !== "Escape") return;
        if (desktopState.drawerOpen) toggleDesktopDrawer(false);
        else if (desktopState.ultronOpen) toggleDesktopUltron(false);
      });
      window.addEventListener("online", () => renderDesktop());
      window.addEventListener("offline", () => renderDesktop());
      setInterval(desktopUpdateClock, 1000);
      desktopUpdateClock();
    }

    async function loadData() {
      try {
        const r = await fetch("/api/modes/config");
        if (!r.ok) throw await responseError(r);
        const cfg = await r.json();
        state.config = { ...FALLBACK, ...cfg };
        state.config.modes = { ...FALLBACK.modes, ...(cfg.modes || {}) };
        state.config.widgets = Array.isArray(cfg.widgets) ? cfg.widgets : FALLBACK.widgets;
        clearApiError("modes-config");
      } catch (error) {
        showApiError("modes-config", apiErrorMessage("Modes config", "/api/modes/config", error));
      }
      try {
        const r = await fetch("/api/bg-ai");
        if (r.ok) {
          const d = await r.json();
          state.roles = Array.isArray(d.roles) ? d.roles : [];
        }
      } catch (_) {}
      await refreshStatus();
      await loadLockscreen();
      await loadMoodLock();
      await loadNav();
      await loadDesktop();
      render();
      const params = new URLSearchParams(location.search);
      const requestedMode = params.get("mode");
      if (requestedMode && state.config.modes && state.config.modes[requestedMode] && requestedMode !== state.config.active_mode) {
        await setMode(requestedMode);
      }
      if (params.get("app") === "desktop" && state.config.active_mode !== "desktop") {
        await setMode("desktop");
      }
      if (params.get("app") === "lockscreen") {
        openLockscreen(lockState.firstBoot && lockState.firstBoot.completed ? "front" : "auth");
      } else if (lockState.firstBoot && lockState.firstBoot.completed === false && params.get("home") !== "1") {
        openLockscreen("auth");
      }
      if (params.get("app") === "navcircle") {
        openNav(true);
      }
    }

    async function refreshStatus() {
      try {
        const r = await fetch("/api/status");
        if (!r.ok) throw await responseError(r);
        const s = await r.json();
        state.status = s;
        state.guard = s.workload_guard || s.active_workload || s.guard_state || "CLEAR";
        if (s.os_mode && !state.dirtyMode) state.config.active_mode = s.os_mode;
        const dev = s.device || {};
        const total = Number(dev.ram_total_mb) || 0;
        const avail = Number(dev.ram_avail_mb) || 0;
        const ramPct = total > 0 ? Math.round(((total - avail) / total) * 100) : 46;
        const cores = Number(dev.cores) || 0;
        state.metrics = {
          cpu: Math.max(18, Math.min(92, 42 + cores * 3 + (state.guard === "BUSY" ? 24 : 0))),
          gpu: state.config.active_mode === "gaming" ? 78 : 52,
          ram: Math.max(12, Math.min(94, ramPct)),
          therm: state.config.active_mode === "gaming" ? 66 : 38,
          lat: s.llama_running ? 28 : 76
        };
        lockState.guard = state.guard;
        lockState.endpointOk = Boolean(s.llama_endpoint_ok || s.llama_running);
        if (lockState.open) renderLockGuard();
        clearApiError("status");
      } catch (error) {
        showApiError("status", apiErrorMessage("Status", "/api/status", error));
      }
    }

    async function setMode(mode) {
      const previous = state.config.active_mode || "auto";
      if (mode === "desktop" && previous !== "desktop") desktopState.previousMode = previous;
      state.dirtyMode = true;
      state.config.active_mode = mode;
      render();
      try {
        const r = await fetch("/api/mode", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ mode })
        });
        if (!r.ok) throw await responseError(r);
        const d = await r.json();
        if (d.config) state.config = { ...state.config, ...d.config };
        else if (d.active_mode) state.config.active_mode = d.active_mode;
        clearApiError("mode");
      } catch (error) {
        showApiError("mode", apiErrorMessage("Mode change", "/api/mode", error));
      }
      state.dirtyMode = false;
      await refreshStatus();
      await loadNav();
      render();
    }

    async function togglePlacement(widgetId) {
      const order = ["home", "big-picture", "both"];
      const list = Array.isArray(state.config.widgets) ? state.config.widgets : [];
      const w = list.find(x => x.id === widgetId);
      if (!w) return;
      const previous = w.placement || "home";
      w.placement = order[(order.indexOf(previous) + 1) % order.length];
      render();
      try {
        const r = await fetch("/api/modes/config", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ widgets: list })
        });
        if (!r.ok) throw await responseError(r);
        clearApiError("widgets-save");
      } catch (error) {
        w.placement = previous;
        render();
        showApiError("widgets-save", apiErrorMessage("Widget placement update", "/api/modes/config", error));
      }
    }

    function renderQuickTiles(active) {
      document.querySelectorAll(".quick-tile").forEach((btn) => {
        const q = btn.dataset.quick;
        let on = false;
        if (q === "blur") on = blurEffective();
        else if (q === "home") on = state.view === "home";
        else if (q === "big") on = state.view === "big";
        else if (q === "auto" || q === "relax" || q === "gaming") on = active === q;
        btn.classList.toggle("active-tile", on);
      });
    }

    function renderTelemetry() {
      const m = state.metrics;
      const values = [
        ["CPU", m.cpu], ["GPU", m.gpu], ["RAM", m.ram], ["THERMAL", m.therm], ["LATENCY", m.lat]
      ];
      const bars = document.getElementById("activity-bars");
      if (bars) {
        bars.innerHTML = values.map(([label, val]) => {
          const safeVal = Number(val) || 0;
          return `
          <div class="bar-row">
            <div class="bar-head"><span>${esc(label)}</span><span>${esc(Math.round(safeVal))}%</span></div>
            <div class="bar-track"><div class="bar-fill" style="--bar-scale:${Math.max(0.08, Math.min(1, safeVal / 100)).toFixed(3)}"></div></div>
          </div>
        `;
        }).join("");
      }
      const axes = [[100, 24], [172, 76], [145, 162], [55, 162], [28, 76]];
      const vals = [m.cpu, m.gpu, m.ram, m.therm, m.lat];
      const pts = axes.map(([x, y], i) => {
        const ratio = Math.max(0.16, Math.min(1, vals[i] / 100));
        return [100 + (x - 100) * ratio, 100 + (y - 100) * ratio];
      }).map(([x, y]) => `${x.toFixed(1)},${y.toFixed(1)}`).join(" ");
      const poly = document.getElementById("radar-poly");
      if (poly) poly.setAttribute("points", pts);
      const s = state.status || {};
      const dev = s.device || {};
      const total = Number(dev.ram_total_mb) || 0;
      const avail = Number(dev.ram_avail_mb) || 0;
      const setText = (id, text) => { const e = document.getElementById(id); if (e) e.textContent = text; };
      setText("stat-ram", total > 0 ? `${fmtMem(avail)} / ${fmtMem(total)}` : "local");
      setText("stat-cores", dev.cores ? `${dev.cores} cores` : "auto");
      setText("stat-llm", s.llama_running ? "online" : "offline");
      setText("stat-guard", state.guard);
      setText("bench-profile", state.config.active_mode === "gaming" ? "turbo" : state.config.active_mode === "relax" ? "eco" : "balanced");
    }

    function renderSchedule(active) {
      const modes = state.config.modes || {};
      const rules = state.config.auto_rules || {};
      const labelOf = (id) => (modes[id] && modes[id].label) || id || "auto";
      const rows = [
        [`Idle ${rules.idle_seconds_to_relax ?? 90}s`, labelOf("relax")],
        ["Workload guard busy", labelOf(rules.on_workload_guard_busy || "gaming")],
        ["Media playing", labelOf(rules.on_media_playing || "relax")],
        ["Wide cinema frame", labelOf(rules.on_wide_cinema_frame || "entertainment")]
      ];
      const list = document.getElementById("schedule-list");
      if (list) {
        list.innerHTML = rows.map(([left, right]) => `<div class="schedule-row"><span>${esc(left)}</span><strong>${esc(right)}</strong></div>`).join("");
      }
      const chips = document.getElementById("scene-chips");
      if (chips) {
        chips.innerHTML = "";
        Object.entries(modes).forEach(([id, info]) => {
          const b = document.createElement("button");
          b.type = "button";
          b.className = "scene-chip" + (id === active ? " active" : "");
          b.textContent = (info && info.label) || id;
          b.onclick = () => setMode(id);
          chips.appendChild(b);
        });
      }
      const s = state.status || {};
      const dev = s.device || {};
      const total = Number(dev.ram_total_mb) || 0;
      const avail = Number(dev.ram_avail_mb) || 0;
      const care = document.getElementById("care-summary");
      if (care) care.textContent = total > 0 ? `${fmtMem(avail)} free • ${dev.cores || "?"} cores` : "no device telemetry";
      const cg = document.getElementById("care-guard");
      if (cg) cg.textContent = state.guard;
      const ce = document.getElementById("care-endpoint");
      if (ce) ce.textContent = s.llama_endpoint_ok || s.llama_running ? "127.0.0.1:8081 online" : "127.0.0.1:8081 offline";
    }

    function animateSurfaceSwap(previousUiMode, nextUiMode) {
      requestAnimationFrame(() => {
        const enteringDesktop = nextUiMode === "desktop-hub";
        const surface = enteringDesktop ? document.getElementById("desktop-shell") : document.querySelector("body > .shell");
        if (!surface) return;
        const dir = enteringDesktop ? 1 : -1;
        OverPulseMotion.spring(surface, { x: 0, y: dir * 18, scale: 0.988, rotate: 0, opacity: 0 }, { x: 0, y: 0, scale: 1, rotate: 0, opacity: 1 }, { stiffness: 300, damping: 30 });
      });
    }

    function animateModeContent(uiMode) {
      requestAnimationFrame(() => {
        const surface = uiMode === "desktop-hub" ? document.querySelector(".op-desktop-main") : document.querySelector("body > .shell");
        if (!surface) return;
        OverPulseMotion.spring(surface, { x: 0, y: 10, scale: 0.992, rotate: 0, opacity: 0.6 }, { x: 0, y: 0, scale: 1, rotate: 0, opacity: 1 }, { stiffness: 320, damping: 32 });
      });
    }

    function setPhoneView(view) {
      const next = view === "big" ? "big" : "home";
      if (state.view === next) return;
      state.view = next;
      render();
      requestAnimationFrame(() => {
        const surface = document.querySelector("body > .shell");
        if (!surface) return;
        OverPulseMotion.spring(surface, { x: next === "big" ? 16 : -16, y: 0, scale: 0.992, rotate: 0, opacity: 0.68 }, { x: 0, y: 0, scale: 1, rotate: 0, opacity: 1 }, { stiffness: 340, damping: 31 });
      });
    }

    function render() {
      const active = state.config.active_mode || "auto";
      const nextUiMode = active === "desktop" ? "desktop-hub" : "phone-hud";
      const previousUiMode = renderedUiMode;
      const previousMode = renderedMode;
      renderedUiMode = nextUiMode;
      renderedMode = active;
      document.body.dataset.mode = active;
      document.body.dataset.uiMode = nextUiMode;
      const modeObj = (state.config.modes || {})[active] || {};
      document.getElementById("mode-subtitle").textContent = "• " + (modeObj.label || active);
      const surfaceNames = { relax: "Relax Deck", gaming: "Gaming HUD", entertainment: "Cinema Surface", "device-care": "Device Care", benchmark: "Benchmark HUD", desktop: "Desktop Mode" };
      document.getElementById("surface-label").textContent = state.view === "big" ? "Big Picture" : (surfaceNames[active] || "Home Screen");
      document.getElementById("guard-pill").textContent = "Guard: " + state.guard;
      const hm = document.getElementById("hero-mode-chip");
      if (hm) hm.textContent = modeObj.label || active;
      const hr = document.getElementById("hero-role-chip");
      if (hr) hr.textContent = `${state.roles.filter(r => r.enabled !== false).length} roles ready`;

      const modeBtns = document.getElementById("mode-buttons");
      modeBtns.innerHTML = "";
      Object.entries(state.config.modes || {}).forEach(([id, info]) => {
        const b = document.createElement("button");
        b.type = "button";
        b.className = "mode-btn" + (id === active ? " active" : "");
        b.textContent = (info && info.label) || id;
        b.onclick = () => setMode(id);
        modeBtns.appendChild(b);
      });
      document.getElementById("tab-home").classList.toggle("active-tile", state.view === "home");
      document.getElementById("tab-big").classList.toggle("active-tile", state.view === "big");
      const tabDesktop = document.getElementById("tab-desktop");
      if (tabDesktop) tabDesktop.classList.toggle("active-tile", active === "desktop");
      const tabNav = document.getElementById("tab-nav");
      if (tabNav) tabNav.classList.toggle("active-tile", navState.open);
      renderQuickTiles(active);
      syncBlurLabel();

      const widgets = (Array.isArray(state.config.widgets) ? state.config.widgets : [])
        .slice()
        .sort((a, b) => (a.order ?? 99) - (b.order ?? 99))
        .filter(w => {
          if (w.enabled === false) return false;
          const p = w.placement || "home";
          if (p === "both") return true;
          return state.view === "big" ? p === "big-picture" : p === "home";
        });

      const grid = document.getElementById("widgets-grid");
      grid.innerHTML = "";
      widgets.forEach(w => {
        const meta = WIDGET_META[w.id] || { icon: (w.id || "W").slice(0, 2).toUpperCase(), sub: "Overpulse widget" };
        const el = document.createElement("div");
        el.className = "widget" + (w.size === "wide" ? " wide" : "");
        el.innerHTML = `
          <div class="widget-top">
            <div class="widget-title">
              <span class="widget-icon">${esc(meta.icon)}</span>
              <div>
                <strong>${esc(w.label || w.id)}</strong>
                <div class="muted">${esc(meta.sub)}</div>
              </div>
            </div>
            <span class="badge">${esc(w.placement || "home")}</span>
          </div>
          <div class="widget-list">
            <div class="widget-row">
              <span class="muted">Size: ${esc(w.size || "medium")} • ${w.enabled === false ? "disabled" : "enabled"}</span>
              <button class="pill-btn" type="button">Move</button>
            </div>
          </div>
        `;
        const moveBtn = el.querySelector("button.pill-btn");
        if (moveBtn) moveBtn.addEventListener("click", () => togglePlacement(w.id));
        grid.appendChild(el);
      });
      document.getElementById("widget-count").textContent = `${widgets.length} shown`;

      const rolesEl = document.getElementById("roles-list");
      rolesEl.innerHTML = "";
      const activeRoles = state.roles.filter(r => r.enabled !== false).length;
      document.getElementById("roles-summary").textContent =
        state.guard !== "CLEAR" ? `Paused (${state.guard})` : `${activeRoles}/${state.roles.length} active`;

      state.roles.forEach(r => {
        const div = document.createElement("div");
        div.className = "role-item";
        div.innerHTML = `
          <div class="role-left">
            <span class="role-icon">${esc(ROLE_META[r.id] || "AI")}</span>
            <div class="role-name">
              <strong>${esc(r.name || r.id)}</strong>
              <div class="muted">${esc(r.mode || "on-demand")}</div>
            </div>
          </div>
          <span class="badge">${r.enabled === false ? "OFF" : "ON"}</span>
        `;
        rolesEl.appendChild(div);
      });

      renderTelemetry();
      renderSchedule(active);
      renderModeApps(active);
      if (active === "desktop") renderDesktop();
      if (previousUiMode !== nextUiMode) animateSurfaceSwap(previousUiMode, nextUiMode);
      else if (previousMode !== active) animateModeContent(nextUiMode);
    }

    function renderModeApps(active) {
      const grid = document.getElementById("mode-apps-grid");
      if (!grid) return;
      grid.innerHTML = "";
      const modes = state.config.modes || {};
      Object.entries(modes).forEach(([id, info]) => {
        const meta = MODE_APP_META[id] || { icon: (id || "M").slice(0, 2).toUpperCase(), desc: (info && info.description) || "Overpulse mode" };
        const btn = document.createElement("button");
        btn.type = "button";
        btn.className = "mode-app" + (id === active ? " active" : "");
        btn.innerHTML = `<span class="mode-app-icon">${esc(meta.icon)}</span><span class="mode-app-text"><strong class="mode-app-name">${esc((info && info.label) || id)}</strong><span class="mode-app-desc">${esc(meta.desc)}</span></span>`;
        btn.addEventListener("click", () => setMode(id));
        grid.appendChild(btn);
      });
      const firstBootDone = Boolean(lockState.firstBoot && lockState.firstBoot.completed);
      const lockBtn = document.createElement("button");
      lockBtn.type = "button";
      lockBtn.className = "mode-app";
      lockBtn.innerHTML = `<span class="mode-app-icon">LS</span><span class="mode-app-text"><strong class="mode-app-name">Lock Screen AI</strong><span class="mode-app-desc">${firstBootDone ? "AI front lock & unlock" : "First-boot guided setup"}</span></span>`;
      lockBtn.addEventListener("click", () => openLockscreen(firstBootDone ? "front" : "auth"));
      grid.appendChild(lockBtn);
      const navBtn = document.createElement("button");
      navBtn.type = "button";
      navBtn.id = "mode-app-nav";
      navBtn.className = "mode-app";
      navBtn.innerHTML = `<span class="mode-app-icon">NC</span><span class="mode-app-text"><strong class="mode-app-name">Navigation Circle</strong><span class="mode-app-desc">Circle gestures &amp; quick settings</span></span>`;
      navBtn.addEventListener("click", () => openNav(!navState.open));
      grid.appendChild(navBtn);
      const count = document.getElementById("mode-apps-count");
      if (count) count.textContent = `${Object.keys(modes).length} modes`;
    }

    async function loadLockscreen() {
      try {
        const r = await fetch("/api/lockscreen");
        if (r.ok) {
          const d = await r.json();
          lockState.firstBoot = d.first_boot || null;
          lockState.assistant = d.assistant || null;
          lockState.slots = d.slots || null;
          lockState.guard = d.guard_state || lockState.guard || "CLEAR";
          lockState.endpointOk = Boolean(d.llama_endpoint_ok);
          lockState.modes = Array.isArray(d.modes) ? d.modes : [];
        }
      } catch (_) {}
      renderLockGuard();
    }

    async function loadMoodLock() {
      try {
        const r = await fetch("/api/mood-lockscreen");
        if (r.ok) {
          const d = await r.json();
          if (d && d.mood !== undefined) lockState.mood = d;
        }
      } catch (_) {}
      renderMoodDrawer();
    }

    function renderMoodSpark(wave) {
      const spark = document.getElementById("mood-spark");
      if (!spark) return;
      while (spark.firstChild) spark.removeChild(spark.firstChild);
      const vals = Array.isArray(wave) && wave.length ? wave.slice(-20) : [50];
      const step = vals.length > 1 ? 200 / (vals.length - 1) : 200;
      const pts = vals.map((v, i) => [i * step, 40 - (Math.max(0, Math.min(100, Number(v) || 0)) / 100) * 34]);
      const ns = "http://www.w3.org/2000/svg";
      const line = document.createElementNS(ns, "polyline");
      line.setAttribute("class", "mood-spark-line");
      line.setAttribute("points", pts.map(([x, y]) => `${x.toFixed(1)},${y.toFixed(1)}`).join(" "));
      spark.appendChild(line);
      const area = document.createElementNS(ns, "polygon");
      area.setAttribute("class", "mood-spark-fill");
      area.setAttribute("points", `0,44 ${pts.map(([x, y]) => `${x.toFixed(1)},${y.toFixed(1)}`).join(" ")} 200,44`);
      spark.insertBefore(area, line);
    }

    function renderMoodMoments(list) {
      const host = document.getElementById("mood-moments");
      if (!host) return;
      while (host.firstChild) host.removeChild(host.firstChild);
      (Array.isArray(list) ? list.slice(0, 3) : []).forEach((m) => {
        const row = document.createElement("div");
        row.className = "mood-moment";
        const left = document.createElement("span");
        const right = document.createElement("span");
        if (m && typeof m === "object") {
          left.textContent = String(m.label ?? m.name ?? "Moment");
          right.textContent = String(m.value ?? m.mood ?? "");
        } else {
          left.textContent = String(m ?? "");
          right.textContent = "";
        }
        row.appendChild(left);
        row.appendChild(right);
        host.appendChild(row);
      });
    }

    function renderMoodDrawer() {
      const mood = lockState.mood || { mood: 57, wave: [], moments: [], drawer: { state: "docked" } };
      const score = document.getElementById("mood-score");
      if (score) score.textContent = String(mood.mood ?? 57);
      renderMoodSpark(mood.wave);
      renderMoodMoments(mood.moments);
      const open = Boolean(mood.drawer && mood.drawer.state === "open");
      const drawer = document.getElementById("mood-drawer");
      if (drawer) {
        drawer.classList.toggle("is-docked", !open);
        drawer.classList.remove("is-dragging");
        drawer.style.transform = "";
      }
      const shell = document.querySelector(".lock-shell");
      if (shell) shell.dataset.drawerState = open ? "open" : "docked";
    }

    async function setMoodDrawer(open) {
      try {
        const r = await fetch("/api/mood-lockscreen", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ action: open ? "open" : "dock" })
        });
        if (r.ok) {
          const d = await r.json();
          if (d && d.mood !== undefined) lockState.mood = d;
        }
      } catch (_) {}
      renderMoodDrawer();
    }

    async function loadNav() {
      try {
        const r = await fetch("/api/nav-circle");
        if (r.ok) {
          const d = await r.json();
          if (d && typeof d === "object") {
            navState.config = { ...NAV_FALLBACK, ...d };
            navState.config.gestures = { ...NAV_FALLBACK.gestures, ...(d.gestures || {}) };
            navState.config.rows = Array.isArray(d.rows) && d.rows.length ? d.rows : NAV_FALLBACK.rows;
          }
        }
      } catch (_) {}
      if (state.guard === "BUSY" || lockState.guard === "BUSY") navState.config.workload_busy = true;
      renderNav();
    }

    function navBusy() {
      return Boolean(
        state.guard === "BUSY" || lockState.guard === "BUSY" ||
        navState.config.workload_busy || navState.config.guard_state === "BUSY"
      );
    }

    function renderNav() {
      const shell = document.getElementById("nav-circle-shell");
      if (!shell) return;
      const cfg = navState.config || NAV_FALLBACK;
      const enabled = cfg.enabled !== false;
      const busy = navBusy();
      const mode = state.config.active_mode || cfg.mode || "auto";
      const blurOn = cfg.blur_when_idle !== false && !busy && mode === "auto";
      shell.dataset.enabled = enabled ? "true" : "false";
      shell.dataset.mode = mode;
      shell.dataset.blur = blurOn ? "on" : "off";
      shell.dataset.open = navState.open ? "true" : "false";
      const circleBtn = document.getElementById("nav-circle-btn");
      if (circleBtn) {
        circleBtn.setAttribute("aria-expanded", navState.open ? "true" : "false");
        circleBtn.setAttribute("aria-label", navState.open ? "Close Navigation Circle settings" : "Navigation Circle");
      }
      const rowsEl = document.getElementById("nav-rows");
      if (rowsEl) {
        const rows = Array.isArray(cfg.rows) && cfg.rows.length ? cfg.rows : NAV_FALLBACK.rows;
        const sig = JSON.stringify(rows);
        if (rowsEl.dataset.sig !== sig) {
          rowsEl.dataset.sig = sig;
          while (rowsEl.firstChild) rowsEl.removeChild(rowsEl.firstChild);
          rows.forEach((row, index) => {
            const item = row && typeof row === "object" ? row : {};
            const rowId = String(item.id ?? `row-${index + 1}`);
            const btn = document.createElement("button");
            btn.type = "button";
            btn.className = "nav-row";
            btn.dataset.rowId = rowId;
            const glyph = document.createElement("span");
            glyph.className = "nav-row-glyph";
            glyph.setAttribute("aria-hidden", "true");
            glyph.textContent = String(item.glyph ?? "•");
            const text = document.createElement("span");
            text.className = "nav-row-text";
            const label = document.createElement("strong");
            label.className = "nav-row-label";
            label.textContent = String(item.label ?? rowId);
            const sub = document.createElement("span");
            sub.className = "nav-row-sub";
            sub.textContent = String(item.sub ?? "");
            text.appendChild(label);
            text.appendChild(sub);
            const chevron = document.createElement("span");
            chevron.className = "nav-row-chevron";
            chevron.setAttribute("aria-hidden", "true");
            chevron.textContent = "›";
            btn.appendChild(glyph);
            btn.appendChild(text);
            btn.appendChild(chevron);
            btn.addEventListener("click", () => navRowShortcut(rowId, label.textContent));
            rowsEl.appendChild(btn);
          });
        }
        rowsEl.hidden = !(navState.open && enabled);
      }
      const scrim = document.getElementById("nav-scrim");
      if (scrim) scrim.hidden = cfg.bottom_scrim === false;
      const status = document.getElementById("nav-status");
      if (status) status.textContent = navState.status;
      const ai = document.getElementById("nav-ai-sheet");
      if (ai) ai.classList.toggle("hidden", !navState.aiOpen);
      const tabNav = document.getElementById("tab-nav");
      if (tabNav) tabNav.classList.toggle("active-tile", navState.open);
    }

    function setNavStatus(text) {
      navState.status = String(text || "");
      const status = document.getElementById("nav-status");
      if (status) status.textContent = navState.status;
      if (navState.statusTimer) clearTimeout(navState.statusTimer);
      if (navState.status) {
        navState.statusTimer = setTimeout(() => {
          navState.status = "";
          const el = document.getElementById("nav-status");
          if (el) el.textContent = "";
        }, 3200);
      }
    }

    function openNav(open) {
      const cfg = navState.config || NAV_FALLBACK;
      if (open && cfg.enabled === false) {
        setNavStatus("Navigation Circle is disabled");
        return;
      }
      navState.open = Boolean(open);
      renderNav();
    }

    function closeNavAI() {
      navState.aiOpen = false;
      const ai = document.getElementById("nav-ai-sheet");
      if (ai) ai.classList.add("hidden");
    }

    function navTap() {
      navState.open = false;
      closeNavAI();
      state.view = "home";
      render();
      if (lockState.open) {
        const shell = document.querySelector("#lockscreen-overlay .lock-shell");
        if (shell) {
          if (!shell.hasAttribute("tabindex")) shell.setAttribute("tabindex", "-1");
          shell.focus({ preventScroll: true });
        }
        setNavStatus("Lock active • Hub UI focused");
        renderNav();
        return;
      }
      window.scrollTo({ top: 0, behavior: "auto" });
      const tab = document.getElementById("tab-home");
      if (tab) tab.focus({ preventScroll: true });
      setNavStatus("Home");
      renderNav();
    }

    function navBigPicture() {
      navState.open = false;
      closeNavAI();
      state.view = "big";
      render();
      const widgets = (Array.isArray(state.config.widgets) ? state.config.widgets : [])
        .filter(w => w && w.enabled !== false && (w.placement === "both" || w.placement === "big-picture"));
      const section = document.getElementById("widgets-section");
      if (section && !lockState.open) section.scrollIntoView({ block: "start", behavior: "auto" });
      setNavStatus(`Task switcher • ${widgets.length} Big Picture cards`);
      renderNav();
    }

    function navLongPress() {
      if (lockState.open) {
        setNavStatus("Unlock to use the local AI assistant");
        return;
      }
      navState.open = false;
      navState.aiOpen = true;
      const ai = document.getElementById("nav-ai-sheet");
      const reply = document.getElementById("nav-ai-reply");
      const prompt = document.getElementById("nav-ai-prompt");
      if (ai) ai.classList.remove("hidden");
      if (navBusy()) {
        if (reply) reply.textContent = "Paused: workload guard is BUSY. Local AI at 127.0.0.1:8081 is paused. No request sent.";
      } else if (reply && !reply.dataset.seeded) {
        reply.textContent = "Local AI at 127.0.0.1:8081. Ask a short question.";
        reply.dataset.seeded = "1";
      }
      renderNav();
      if (!navBusy() && prompt) prompt.focus();
    }

    async function sendNavAI() {
      const input = document.getElementById("nav-ai-prompt");
      const reply = document.getElementById("nav-ai-reply");
      const prompt = input ? input.value.trim() : "";
      if (!prompt) return;
      if (lockState.open) {
        if (reply) reply.textContent = "Unlock first. Locked AI prompts are disabled.";
        return;
      }
      if (navBusy()) {
        if (reply) reply.textContent = "Paused: workload guard is BUSY. Local AI at 127.0.0.1:8081 is paused. No request sent.";
        return;
      }
      if (input) input.value = "";
      if (reply) reply.textContent = "Contacting local AI at 127.0.0.1:8081...";
      try {
        const r = await fetch("/api/llm/chat", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ prompt, system: "You are the Overpulse Navigation Circle local assistant. Keep replies short and practical." })
        });
        const d = await r.json().catch(() => ({}));
        if (!r.ok || !d.ok) throw new Error(d.error || `HTTP ${r.status}`);
        if (reply) reply.textContent = String(d.reply || "");
      } catch (error) {
        if (reply) reply.textContent = navBusy()
          ? "Paused: workload guard is BUSY. Local AI at 127.0.0.1:8081 is paused. No request sent."
          : `Local AI unavailable at 127.0.0.1:8081 (${error && error.message ? error.message : "offline"}).`;
      }
    }

    function navRowShortcut(id, label) {
      if (id === "display") {
        toggleBlur();
        setNavStatus(`Display: frost blur ${blurEffective() ? "on" : "off"}`);
      } else if (id === "sound") {
        setMode("relax");
        setNavStatus("Sound: Relax / Music deck");
      } else if (id === "gestures") {
        navBigPicture();
      } else if (id === "privacy") {
        openNav(false);
        openLockscreen(lockState.firstBoot && lockState.firstBoot.completed ? "front" : "auth");
        setNavStatus("Privacy: credential unlock");
      } else if (id === "system") {
        openNav(false);
        const modes = document.getElementById("mode-buttons");
        if (modes && !lockState.open) modes.scrollIntoView({ block: "start", behavior: "auto" });
        setNavStatus("System: modes and updates");
      } else {
        setNavStatus(`${label || "Settings"} shortcut`);
      }
    }

    async function syncMoodDock() {
      try {
        const r = await fetch("/api/mood-lockscreen", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ action: "dock" })
        });
        if (r.ok) {
          const d = await r.json();
          if (d && d.mood !== undefined) {
            lockState.mood = d;
            renderMoodDrawer();
          }
        }
      } catch (_) {}
    }

    async function navEdgeBack(side) {
      const drawerOpen = Boolean(lockState.mood && lockState.mood.drawer && lockState.mood.drawer.state === "open");
      if (drawerOpen) {
        await setMoodDrawer(false);
        setNavStatus("Back • mood drawer docked");
        return;
      }
      await syncMoodDock();
      if (navState.aiOpen) {
        closeNavAI();
        setNavStatus("Back");
        renderNav();
        return;
      }
      if (navState.open) {
        openNav(false);
        setNavStatus("Back");
        return;
      }
      if (state.view === "big") {
        state.view = "home";
        render();
        setNavStatus("Back to Home");
        return;
      }
      setNavStatus(side === "left" ? "Back • docked" : "Docked");
    }

    (() => {
      const circleBtn = document.getElementById("nav-circle-btn");
      if (circleBtn) {
        let press = null;
        let holdTimer = null;
        let longFired = false;
        const clearHold = () => { if (holdTimer) { clearTimeout(holdTimer); holdTimer = null; } };
        circleBtn.addEventListener("contextmenu", (event) => event.preventDefault());
        circleBtn.addEventListener("pointerdown", (event) => {
          if (event.pointerType === "mouse" && event.button !== 0) return;
          const cfg = navState.config || NAV_FALLBACK;
          if (cfg.enabled === false) return;
          press = { x: event.clientX, y: event.clientY, id: event.pointerId, long: false };
          longFired = false;
          clearHold();
          try { if (circleBtn.setPointerCapture) circleBtn.setPointerCapture(event.pointerId); } catch (_) {}
          holdTimer = setTimeout(() => {
            if (!press) return;
            longFired = true;
            press.long = true;
            navLongPress();
          }, 600);
        });
        circleBtn.addEventListener("pointermove", (event) => {
          if (!press || press.long) return;
          if (Math.hypot(event.clientX - press.x, event.clientY - press.y) > 14) clearHold();
        });
        circleBtn.addEventListener("pointerup", (event) => {
          if (!press) return;
          clearHold();
          const dx = event.clientX - press.x;
          const dy = event.clientY - press.y;
          const wasLong = longFired;
          press = null;
          try {
            if (circleBtn.hasPointerCapture && circleBtn.hasPointerCapture(event.pointerId)) {
              circleBtn.releasePointerCapture(event.pointerId);
            }
          } catch (_) {}
          if (wasLong) return;
          if (dy <= -38 && Math.abs(dy) > Math.abs(dx)) { navBigPicture(); return; }
          if (Math.abs(dx) >= 38 && Math.abs(dx) > Math.abs(dy)) {
            navState.open = false;
            closeNavAI();
            setNavStatus(dx < 0 ? "Back" : "Docked");
            renderNav();
            return;
          }
          if (Math.hypot(dx, dy) < 16) navTap();
        });
        circleBtn.addEventListener("pointercancel", () => { clearHold(); press = null; longFired = false; });
        circleBtn.addEventListener("click", (event) => { if (event.detail === 0) navTap(); });
      }
      const aiClose = document.getElementById("nav-ai-close");
      if (aiClose) aiClose.addEventListener("click", () => { closeNavAI(); renderNav(); });
      const aiForm = document.getElementById("nav-ai-form");
      if (aiForm) aiForm.addEventListener("submit", (event) => { event.preventDefault(); sendNavAI(); });
      const tabNav = document.getElementById("tab-nav");
      if (tabNav) tabNav.addEventListener("click", () => openNav(!navState.open));
      let edge = null;
      window.addEventListener("pointerdown", (event) => {
        if (event.pointerType === "mouse" && event.button !== 0) return;
        const width = window.innerWidth || document.documentElement.clientWidth || 0;
        const side = event.clientX <= 28 ? "left" : (width - event.clientX <= 28 ? "right" : null);
        if (!side) { edge = null; return; }
        const target = event.target;
        if (target && target.closest && target.closest("input, textarea, select")) { edge = null; return; }
        edge = { side, x: event.clientX, y: event.clientY, fired: false };
      }, { passive: true });
      const edgeCheck = (event, threshold) => {
        if (!edge || edge.fired) return;
        const dx = event.clientX - edge.x;
        const dy = event.clientY - edge.y;
        if (Math.abs(dx) < threshold || Math.abs(dx) < Math.abs(dy) * 1.4) return;
        if ((edge.side === "left" && dx > 0) || (edge.side === "right" && dx < 0)) {
          edge.fired = true;
          navEdgeBack(edge.side);
        }
      };
      window.addEventListener("pointermove", (event) => edgeCheck(event, 48), { passive: true });
      window.addEventListener("pointerup", (event) => {
        edgeCheck(event, 60);
        edge = null;
      }, { passive: true });
      window.addEventListener("pointercancel", () => { edge = null; }, { passive: true });
    })();

    function openLockscreen(panel) {
      const overlay = document.getElementById("lockscreen-overlay");
      if (!overlay) return;
      lockState.open = true;
      closeNavAI();
      renderNav();
      overlay.classList.remove("hidden");
      showLockPanel(panel || (lockState.firstBoot && lockState.firstBoot.completed ? "front" : "auth"));
    }

    function closeLockscreen() {
      const overlay = document.getElementById("lockscreen-overlay");
      if (overlay) overlay.classList.add("hidden");
      lockState.open = false;
      const pass = document.getElementById("lock-password");
      if (pass) pass.value = "";
      const unlockPass = document.getElementById("lock-unlock-password");
      if (unlockPass) unlockPass.value = "";
    }

    function showLockPanel(panel) {
      lockState.panel = panel;
      ["auth", "hub", "front"].forEach((name) => {
        const el = document.getElementById(`lock-${name}-panel`);
        if (el) el.classList.toggle("hidden", name !== panel);
      });
      const drawer = document.getElementById("lock-unlock-drawer");
      if (drawer && panel !== "front") drawer.classList.add("hidden");
      renderLockscreen();
    }

    function renderLockscreen() {
      const firstBootDone = Boolean(lockState.firstBoot && lockState.firstBoot.completed);
      const account = (lockState.firstBoot && lockState.firstBoot.account) || "";
      const setText = (id, text) => { const el = document.getElementById(id); if (el) el.textContent = text; };
      setText("lock-title", firstBootDone ? "Unlock Overpulse OS" : "Welcome to Overpulse OS");
      setText("lock-auth-sub", firstBootDone ? "Sign in to open the AI hub" : "First-boot guided setup");
      setText("lock-auth-submit", firstBootDone ? "Sign in" : "Continue setup");
      setText("lock-greeting", account ? `Welcome, ${account}` : "Welcome back");
      setText("lock-endpoint", `Local endpoint: 127.0.0.1:8081 ${lockState.endpointOk ? "online" : "offline"} • slot ${lockState.slots && lockState.slots.active_slot ? lockState.slots.active_slot : "fast"}`);
      setText("lock-front-sub", lockState.guard === "BUSY" ? "Workload guard BUSY • cached status only" : "Ask about status, modes, or setup.");
      const accountInput = document.getElementById("lock-account");
      if (accountInput && account && !accountInput.value) accountInput.value = account;
      renderLockGuard();
      renderMoodDrawer();
    }

    function renderLockGuard() {
      const guard = document.getElementById("lock-guard");
      if (!guard) return;
      guard.classList.toggle("hidden", lockState.guard !== "BUSY");
    }

    function lockReply(prompt) {
      const text = String(prompt || "").toLowerCase();
      const activeId = state.config.active_mode || "auto";
      const modes = state.config.modes || {};
      const activeLabel = (modes[activeId] && modes[activeId].label) || activeId;
      if (lockState.guard === "BUSY") return "Workload guard is BUSY. Heavy AI jobs are paused. Cached status only. Password unlock stays active.";
      if (text.includes("mode")) {
        const labels = Object.values(modes).map((m) => (m && m.label) || "").filter(Boolean).join(", ");
        return `Active mode: ${activeLabel}. Available modes: ${labels}.`;
      }
      if (text.includes("endpoint") || text.includes("local") || text.includes("slot")) {
        const slot = lockState.slots && lockState.slots.active_slot ? lockState.slots.active_slot : "fast";
        return `Local AI endpoint 127.0.0.1:8081 is ${lockState.endpointOk ? "online" : "offline"}. Active slot: ${slot}.`;
      }
      if (text.includes("status") || text.includes("device") || text.includes("guard")) {
        const dev = (state.status && state.status.device) || {};
        const ram = dev.ram_avail_mb ? `${fmtMem(dev.ram_avail_mb)} free` : "RAM unknown";
        return `Guard: ${lockState.guard}. Mode: ${activeLabel}. ${ram}. Local endpoint: ${lockState.endpointOk ? "online" : "offline"}.`;
      }
      return "Lock-screen assistant answers public status prompts only until you unlock.";
    }

    function lockAction(action) {
      if (action === "lockscreen") { showLockPanel("front"); return; }
      let reply = "";
      if (action === "status") reply = lockReply("status");
      else if (action === "modes") reply = lockReply("modes");
      else if (action === "endpoint") reply = lockReply("endpoint");
      const el = document.getElementById("lock-reply");
      if (el) el.textContent = reply;
    }

    function blurEffective() {
      return (state.config.active_mode || "auto") === "auto" && !document.body.classList.contains("no-blur");
    }

    function syncBlurLabel() {
      const btn = document.getElementById("toggle-blur");
      if (!btn) return;
      const mode = state.config.active_mode || "auto";
      const on = blurEffective();
      btn.textContent = on ? "Blur: ON" : "Blur: OFF";
      btn.setAttribute("aria-pressed", on ? "true" : "false");
      btn.title = mode === "auto" ? "Toggle frosted blur" : "Blur is off in this mode. Tap to switch to Auto Mode.";
    }

    function toggleBlur() {
      const mode = state.config.active_mode || "auto";
      if (mode !== "auto") {
        document.body.classList.remove("no-blur");
        setMode("auto");
        return;
      }
      document.body.classList.toggle("no-blur");
      render();
    }

    document.querySelectorAll("[data-mode-quick]").forEach((btn) => {
      btn.addEventListener("click", () => setMode(btn.dataset.modeQuick));
    });
    document.getElementById("tab-home").onclick = () => setPhoneView("home");
    document.getElementById("tab-big").onclick = () => setPhoneView("big");
    const tabDesktopBtn = document.getElementById("tab-desktop");
    if (tabDesktopBtn) tabDesktopBtn.onclick = () => setMode("desktop");
    document.getElementById("toggle-blur").onclick = toggleBlur;
    document.querySelectorAll(".quick-tile").forEach((btn) => {
      btn.onclick = () => {
        const q = btn.dataset.quick;
        if (q === "blur") {
          toggleBlur();
        } else if (q === "home" || q === "big") {
          setPhoneView(q);
        } else if (q === "auto" || q === "relax" || q === "gaming") {
          setMode(q);
        }
      };
    });

    document.getElementById("mood-tab").addEventListener("click", () => setMoodDrawer(true));
    document.getElementById("mood-dismiss").addEventListener("click", () => setMoodDrawer(false));
    document.addEventListener("overpulse-mood-dock", (event) => {
      const d = event && event.detail;
      if (d && d.mood !== undefined) {
        lockState.mood = d;
        renderMoodDrawer();
      }
    });
    (() => {
      const drawer = document.getElementById("mood-drawer");
      if (!drawer) return;
      let dragStart = null;
      drawer.addEventListener("pointerdown", (event) => {
        if (event.target.closest("button, input, a, select, textarea")) return;
        if (!lockState.mood || !lockState.mood.drawer || lockState.mood.drawer.state !== "open") return;
        dragStart = { x: event.clientX, y: event.clientY };
        drawer.classList.add("is-dragging");
        if (drawer.setPointerCapture) drawer.setPointerCapture(event.pointerId);
      });
      drawer.addEventListener("pointermove", (event) => {
        if (!dragStart) return;
        const dx = event.clientX - dragStart.x;
        if (dx > 8) drawer.style.transform = `translateX(${dx}px)`;
      });
      drawer.addEventListener("pointerup", (event) => {
        if (!dragStart) return;
        const dx = event.clientX - dragStart.x;
        dragStart = null;
        drawer.classList.remove("is-dragging");
        drawer.style.transform = "";
        if (dx > 60) setMoodDrawer(false);
      });
      drawer.addEventListener("pointercancel", () => {
        dragStart = null;
        drawer.classList.remove("is-dragging");
        drawer.style.transform = "";
      });
    })();
    document.getElementById("lock-close").addEventListener("click", closeLockscreen);
    document.getElementById("lock-toggle-pass").addEventListener("click", () => {
      const input = document.getElementById("lock-password");
      const btn = document.getElementById("lock-toggle-pass");
      if (!input) return;
      const show = input.type === "password";
      input.type = show ? "text" : "password";
      btn.textContent = show ? "Hide" : "Show";
    });
    document.getElementById("lock-recovery").addEventListener("click", () => {
      const el = document.getElementById("lock-auth-reply");
      if (el) el.textContent = "Use your device account recovery. Overpulse never stores or sends your password.";
    });
    document.getElementById("lock-auth-form").addEventListener("submit", async (event) => {
      event.preventDefault();
      const accountInput = document.getElementById("lock-account");
      const passwordInput = document.getElementById("lock-password");
      const reply = document.getElementById("lock-auth-reply");
      const account = accountInput ? accountInput.value.trim() : "";
      const password = passwordInput ? passwordInput.value : "";
      if (!account || !password) {
        if (reply) reply.textContent = "Enter your account and password to continue.";
        return;
      }
      if (passwordInput) passwordInput.value = "";
      const firstBootDone = Boolean(lockState.firstBoot && lockState.firstBoot.completed);
      if (!firstBootDone) {
        try {
          const r = await fetch("/api/first-boot", {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({ completed: true, account })
          });
          if (r.ok) {
            const d = await r.json();
            lockState.firstBoot = d.first_boot || { ...(lockState.firstBoot || {}), completed: true, account };
            if (d.lockscreen) {
              lockState.assistant = d.lockscreen.assistant || lockState.assistant;
              lockState.slots = d.lockscreen.slots || lockState.slots;
              lockState.guard = d.lockscreen.guard_state || lockState.guard;
              lockState.endpointOk = Boolean(d.lockscreen.llama_endpoint_ok);
              lockState.modes = Array.isArray(d.lockscreen.modes) ? d.lockscreen.modes : lockState.modes;
            }
            renderModeApps(state.config.active_mode || "auto");
            showLockPanel("hub");
            return;
          }
        } catch (_) {}
        if (reply) reply.textContent = "Could not save first-boot setup. Try again.";
        return;
      }
      showLockPanel("hub");
    });
    document.getElementById("lock-newchat").addEventListener("click", () => {
      showLockPanel("front");
      const prompt = document.getElementById("lock-prompt");
      if (prompt) prompt.focus();
    });
    document.querySelectorAll("[data-lock-action]").forEach((btn) => {
      btn.addEventListener("click", () => lockAction(btn.dataset.lockAction));
    });
    document.querySelectorAll("[data-lock-nav]").forEach((btn) => {
      btn.addEventListener("click", () => {
        if (btn.dataset.lockNav === "home") closeLockscreen();
        else showLockPanel("front");
      });
    });
    document.querySelectorAll("[data-lock-prompt]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const prompt = btn.dataset.lockPrompt || "";
        const input = document.getElementById("lock-prompt");
        if (input) input.value = prompt;
        const reply = document.getElementById("lock-front-reply");
        if (reply) reply.textContent = lockReply(prompt);
      });
    });
    document.getElementById("lock-composer-form").addEventListener("submit", (event) => {
      event.preventDefault();
      const input = document.getElementById("lock-prompt");
      const reply = document.getElementById("lock-front-reply");
      const prompt = input ? input.value.trim() : "";
      if (!prompt) return;
      if (reply) reply.textContent = lockReply(prompt);
      if (input) input.value = "";
    });
    document.getElementById("lock-unlock-pill").addEventListener("click", () => {
      const drawer = document.getElementById("lock-unlock-drawer");
      if (drawer) drawer.classList.toggle("hidden");
      const input = document.getElementById("lock-unlock-password");
      if (input) input.focus();
    });
    document.getElementById("lock-unlock-cancel").addEventListener("click", () => {
      const drawer = document.getElementById("lock-unlock-drawer");
      if (drawer) drawer.classList.add("hidden");
      const input = document.getElementById("lock-unlock-password");
      if (input) input.value = "";
    });
    document.getElementById("lock-unlock-form").addEventListener("submit", (event) => {
      event.preventDefault();
      const input = document.getElementById("lock-unlock-password");
      const reply = document.getElementById("lock-front-reply");
      const password = input ? input.value : "";
      if (!password) {
        if (reply) reply.textContent = "Enter your device password to unlock.";
        return;
      }
      if (input) input.value = "";
      closeLockscreen();
    });

    initDesktop();
    loadData();
    setInterval(async () => {
      await refreshStatus();
      await loadNav();
      render();
    }, 6000);
  </script>
</body>
</html>
HTMLEOF

echo "=== [2/4] Writing hub-ui Launcher Command ==="
cat <<'SHEOF' > "$BIN_DIR/overpulse-hub-ui"
#!/usr/bin/env bash
set -euo pipefail
PORT=8765
NO_OPEN=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --port)
      [ "$#" -ge 2 ] || { echo "--port needs a value" >&2; exit 2; }
      PORT="$2"; shift 2 ;;
    --no-open) NO_OPEN=1; shift ;;
    -h|--help)
      echo "Usage: overpulse-hub-ui [--port N] [--no-open]"
      exit 0 ;;
    *)
      echo "Unknown option: $1" >&2
      exit 2 ;;
  esac
done
case "$PORT" in
  ''|*[!0-9]*)
    echo "Port must be a number: $PORT" >&2
    exit 2 ;;
esac
if [ "$PORT" -lt 1 ] || [ "$PORT" -gt 65535 ]; then
  echo "Port $PORT is out of range." >&2
  exit 2
fi
if [ "$PORT" = "45157" ] || [ "$PORT" = "45158" ]; then
  echo "Port $PORT is blocked as reserved." >&2
  exit 1
fi
SERVER="$HOME/overpulse-worker/hub-ui/server.py"
[ -f "$SERVER" ] || { echo "missing $SERVER; run overpulse-all-in.sh first" >&2; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "python3 is not installed" >&2; exit 1; }
URL="http://127.0.0.1:${PORT}/"
if [ "$NO_OPEN" -eq 0 ] && command -v termux-open-url >/dev/null 2>&1; then
  (sleep 1 && termux-open-url "$URL" >/dev/null 2>&1 || true) &
fi
exec python3 "$SERVER" --port "$PORT"
SHEOF
chmod +x "$BIN_DIR/overpulse-hub-ui"
bash -n "$BIN_DIR/overpulse-hub-ui"

echo "=== [2b/4] Installing Game Scanner + Crash Supervisor ==="
cat <<'HSCANEOF' > "$BIN_DIR/overpulse-hub-scan"
#!/system/bin/sh
# Overpulse OS game library scanner.
# Indexes Android game packages and PC .exe files into a small JSON catalog.
# Writes only inside the Overpulse state directory. No root is needed.

HOME_DIR="${HOME:-/data/overpulse}"
STATE_DIR="${OVERPULSE_STATE_DIR:-$HOME_DIR/.local/state/aicore}"
CATALOG="${OVERPULSE_CATALOG:-$STATE_DIR/hub-catalog.json}"
PC_GAMES_DIR="${OVERPULSE_PC_GAMES_DIR:-$HOME_DIR/overpulse-games}"
if [ -n "${OVERPULSE_PC_RUNNER:-}" ]; then
    PC_RUNNER="$OVERPULSE_PC_RUNNER"
elif command -v overpulse-pc-run >/dev/null 2>&1; then
    PC_RUNNER="$(command -v overpulse-pc-run)"
else
    PC_RUNNER="$HOME_DIR/.local/bin/overpulse-pc-run"
fi

mkdir -p "$STATE_DIR" 2>/dev/null || true
mkdir -p "$PC_GAMES_DIR" 2>/dev/null || true

json_escape() {
    printf '%s' "$1" | tr '\n\r\t' '   ' | sed 's/\\/\\\\/g; s/"/\\"/g'
}

PC_READY="false"
[ -x "$PC_RUNNER" ] && PC_READY="true"

TMP="${CATALOG}.tmp.$$"
trap 'rm -f "$TMP"' EXIT HUP INT TERM
COUNT=0

{
    echo "{"
    echo "  \"pc_runner_ready\": ${PC_READY},"
    echo "  \"games\": ["
    FIRST=1

    for exe in "$PC_GAMES_DIR"/*.exe "$PC_GAMES_DIR"/*/*.exe; do
        [ -f "$exe" ] || continue
        NAME="$(json_escape "$(basename "$exe" .exe)")"
        TARGET="$(json_escape "$exe")"
        RUNNER="$(json_escape "$PC_RUNNER")"
        [ "$FIRST" -eq 0 ] && echo ","
        printf '    {"title":"%s","type":"pc-native","target":"%s","runner":"%s"}' \
            "$NAME" "$TARGET" "$RUNNER"
        FIRST=0
        COUNT=$((COUNT + 1))
    done

    if command -v cmd >/dev/null 2>&1 && command -v dumpsys >/dev/null 2>&1; then
        for pkg in $(cmd package list packages -3 2>/dev/null | cut -d: -f2); do
            case "$pkg" in ''|*[!A-Za-z0-9._]*) continue ;; esac
            IS_GAME="$(dumpsys package "$pkg" 2>/dev/null | grep -c "category=GAME" || true)"
            if [ "${IS_GAME:-0}" -gt 0 ]; then
                PKG_ESC="$(json_escape "$pkg")"
                [ "$FIRST" -eq 0 ] && echo ","
                printf '    {"title":"%s","type":"android-native","target":"%s","runner":"monkey"}' \
                    "$PKG_ESC" "$PKG_ESC"
                FIRST=0
                COUNT=$((COUNT + 1))
            fi
        done
    fi

    echo ""
    echo "  ]"
    echo "}"
} > "$TMP" 2>/dev/null || {
    echo "overpulse-hub-scan: cannot write catalog: $CATALOG" >&2
    exit 1
}

mv "$TMP" "$CATALOG" || exit 1
chmod 0664 "$CATALOG" 2>/dev/null || true
trap - EXIT HUP INT TERM
echo "catalog=$CATALOG games=$COUNT pc_runner_ready=$PC_READY"
HSCANEOF
chmod +x "$BIN_DIR/overpulse-hub-scan"
sh -n "$BIN_DIR/overpulse-hub-scan"

cat <<'HSUPEOF' > "$BIN_DIR/overpulse-supervisor"
#!/system/bin/sh
# Lightweight crash-recovery supervisor for Overpulse OS.
# Restarts a failed command, but stops after too many crashes in one window so
# it can never create an infinite rapid restart loop.

HOME_DIR="${HOME:-/data/overpulse}"
STATE_DIR="${OVERPULSE_STATE_DIR:-$HOME_DIR/.local/state/aicore}"
LOG_FILE="${OVERPULSE_SUPERVISOR_LOG:-$STATE_DIR/supervisor.log}"
MAX_RESTARTS="${OVERPULSE_SUPERVISOR_MAX:-5}"
WINDOW_SEC="${OVERPULSE_SUPERVISOR_WINDOW:-60}"
DELAY_SEC="${OVERPULSE_SUPERVISOR_DELAY:-2}"

usage() {
    echo "usage: overpulse-supervisor [--max N] [--window SEC] [--delay SEC] <command> [args...]" >&2
}

is_uint() {
    case "${1:-}" in ''|*[!0-9]*) return 1 ;; esac
    return 0
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --max) [ "$#" -ge 2 ] || { usage; exit 2; }; MAX_RESTARTS="$2"; shift 2 ;;
        --window) [ "$#" -ge 2 ] || { usage; exit 2; }; WINDOW_SEC="$2"; shift 2 ;;
        --delay) [ "$#" -ge 2 ] || { usage; exit 2; }; DELAY_SEC="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        --) shift; break ;;
        -*) echo "overpulse-supervisor: unknown option: $1" >&2; usage; exit 2 ;;
        *) break ;;
    esac
done

[ "$#" -gt 0 ] || { usage; exit 2; }
for n in "$MAX_RESTARTS" "$WINDOW_SEC" "$DELAY_SEC"; do
    is_uint "$n" || { echo "overpulse-supervisor: numeric option needed" >&2; exit 2; }
done

mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null || true

log() {
    echo "$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo now) [SUPERVISOR] $1" >> "$LOG_FILE" 2>/dev/null || true
}

RESTART_COUNT=0
WINDOW_START="$(date +%s 2>/dev/null || echo 0)"
is_uint "$WINDOW_START" || WINDOW_START=0

log "Starting supervised command: $*"
while :; do
    "$@"
    EXIT_CODE=$?
    log "Process exited with code ${EXIT_CODE}"

    if [ "$EXIT_CODE" -eq 0 ] || [ "$EXIT_CODE" -eq 143 ] || [ "$EXIT_CODE" -eq 137 ]; then
        exit "$EXIT_CODE"
    fi

    NOW="$(date +%s 2>/dev/null || echo 0)"
    is_uint "$NOW" || NOW=0
    if [ "$WINDOW_START" -gt 0 ] && [ "$NOW" -gt 0 ] && [ $((NOW - WINDOW_START)) -gt "$WINDOW_SEC" ]; then
        RESTART_COUNT=0
        WINDOW_START="$NOW"
    fi

    RESTART_COUNT=$((RESTART_COUNT + 1))
    if [ "$RESTART_COUNT" -gt "$MAX_RESTARTS" ]; then
        log "Too many crashes (${MAX_RESTARTS}) within ${WINDOW_SEC}s; halting restart loop."
        exit "$EXIT_CODE"
    fi

    log "Restarting (${RESTART_COUNT}/${MAX_RESTARTS}) in ${DELAY_SEC}s..."
    sleep "$DELAY_SEC"
done
HSUPEOF
chmod +x "$BIN_DIR/overpulse-supervisor"
sh -n "$BIN_DIR/overpulse-supervisor"

echo "=== [2c/4] Installing PC Launcher, Upgrade Manager & New Manifests ==="
cat <<'PCLACHEOF' > "$BIN_DIR/overpulse-pc-launch"
#!/usr/bin/env bash
# Launch a Windows/x86_64 program through the PC compatibility layer.
# Reads defaults from ~/.config/overpulse/pc_compat.json and engages the
# Overpulse workload guard while the program runs.
set -euo pipefail

CFG_FILE="${OVERPULSE_PC_CONFIG:-$HOME/.config/overpulse/pc_compat.json}"
WORKLOAD_FLAG="${OVERPULSE_STATE_DIR:-$HOME/.local/state/aicore}/active_workload"
DRIVER="${OVERPULSE_PC_DRIVER:-}"

usage() {
  echo "Usage: overpulse-pc-launch [options] /path/to/program.exe [args...]"
  echo "Options:"
  echo "  --backend <fex-arm64ec|box64>"
  echo "  --profile <eco|balanced|performance>"
  echo "  --driver <turnip-vulkan|system-vulkan|wined3d-gl>"
  echo "  -h, --help"
}

if [ "$#" -lt 1 ]; then
  usage >&2
  exit 1
fi

BACKEND="${OVERPULSE_PC_BACKEND:-}"
PROFILE="${OVERPULSE_PC_PROFILE:-}"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --backend)
      [ "$#" -ge 2 ] || { echo "--backend needs a value" >&2; exit 2; }
      BACKEND="$2"; shift 2 ;;
    --profile)
      [ "$#" -ge 2 ] || { echo "--profile needs a value" >&2; exit 2; }
      PROFILE="$2"; shift 2 ;;
    --driver)
      [ "$#" -ge 2 ] || { echo "--driver needs a value" >&2; exit 2; }
      DRIVER="$2"; shift 2 ;;
    -h|--help)
      usage; exit 0 ;;
    --)
      shift; break ;;
    -*)
      echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    *)
      break ;;
  esac
done

TARGET_EXE="${1:-}"
if [ -z "$TARGET_EXE" ]; then
  usage >&2
  exit 1
fi
[ -f "$TARGET_EXE" ] || { echo "Target program not found: $TARGET_EXE" >&2; exit 1; }
shift

if [ -f "$CFG_FILE" ] && command -v python3 >/dev/null 2>&1; then
  eval "$(python3 - "$CFG_FILE" <<'PY'
import json, shlex, sys
try:
    data = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception:
    data = {}
if not isinstance(data, dict):
    data = {}
print("CFG_BACKEND=" + shlex.quote(str(data.get("backend", ""))))
print("CFG_PROFILE=" + shlex.quote(str(data.get("profile", ""))))
print("CFG_DRIVER=" + shlex.quote(str(data.get("driver", ""))))
PY
)"
  [ -n "$BACKEND" ] || BACKEND="${CFG_BACKEND:-}"
  [ -n "$PROFILE" ] || PROFILE="${CFG_PROFILE:-}"
  [ -n "$DRIVER" ] || DRIVER="${CFG_DRIVER:-}"
fi

BACKEND="${BACKEND:-fex-arm64ec}"
PROFILE="${PROFILE:-balanced}"
DRIVER="${DRIVER:-turnip-vulkan}"
case "$BACKEND" in
  fex-arm64ec|box64) ;;
  *) echo "Invalid backend: $BACKEND" >&2; exit 2 ;;
esac
case "$PROFILE" in
  eco|balanced|performance) ;;
  *) echo "Invalid profile: $PROFILE" >&2; exit 2 ;;
esac
case "$DRIVER" in
  turnip-vulkan|system-vulkan|wined3d-gl) ;;
  *) echo "Invalid driver: $DRIVER" >&2; exit 2 ;;
esac

WROTE_FLAG=0
FLAG_TOKEN=""
FLAG_TOKEN="pc-game:$(basename -- "$TARGET_EXE"):$BACKEND:$$"
cleanup() {
  if [ "$WROTE_FLAG" -eq 1 ] && [ -f "$WORKLOAD_FLAG" ]; then
    current="$(cat "$WORKLOAD_FLAG" 2>/dev/null || true)"
    if [ "$current" = "$FLAG_TOKEN" ]; then
      rm -f "$WORKLOAD_FLAG"
    fi
  fi
}
trap cleanup EXIT
if [ ! -f "$WORKLOAD_FLAG" ]; then
  mkdir -p "$(dirname "$WORKLOAD_FLAG")"
  printf '%s\n' "$FLAG_TOKEN" > "$WORKLOAD_FLAG"
  WROTE_FLAG=1
fi

export OVERPULSE_PC_BACKEND="$BACKEND"
export OVERPULSE_PC_PROFILE="$PROFILE"
export OVERPULSE_PC_DRIVER="$DRIVER"

if [ "$PROFILE" = "eco" ]; then
  export DXVK_FRAME_RATE=30
elif [ "$PROFILE" = "balanced" ]; then
  export DXVK_FRAME_RATE=60
else
  unset DXVK_FRAME_RATE || true
fi

case "$DRIVER" in
  wined3d-gl)
    export WINEDLLOVERRIDES="${WINEDLLOVERRIDES:-d3d9,d3d10core,d3d11,dxgi=n}"
    unset DXVK_HUD || true
    ;;
  turnip-vulkan|system-vulkan)
    export DXVK_HUD="${DXVK_HUD:-fps}"
    ;;
esac

WINE_BIN="${OVERPULSE_WINE_BIN:-}"
if [ -z "$WINE_BIN" ]; then
  if command -v wine >/dev/null 2>&1; then
    WINE_BIN="$(command -v wine)"
  elif command -v wine64 >/dev/null 2>&1; then
    WINE_BIN="$(command -v wine64)"
  fi
fi
if [ -z "$WINE_BIN" ]; then
  echo "Wine runtime not found in PATH (set OVERPULSE_WINE_BIN to override)." >&2
  exit 1
fi
WINE_PATH="$WINE_BIN"
case "$WINE_PATH" in
  */*) ;;
  *) WINE_PATH="$(command -v "$WINE_PATH" 2>/dev/null || true)" ;;
esac
[ -n "$WINE_PATH" ] && [ -x "$WINE_PATH" ] || { echo "Wine runtime is not executable: $WINE_BIN" >&2; exit 1; }

FEX_BIN="${OVERPULSE_FEX_BIN:-}"
if [ "$BACKEND" = "fex-arm64ec" ] && [ -z "$FEX_BIN" ]; then
  if command -v FEXLoader >/dev/null 2>&1; then
    FEX_BIN="$(command -v FEXLoader)"
  elif command -v FEXInterpreter >/dev/null 2>&1; then
    FEX_BIN="$(command -v FEXInterpreter)"
  fi
fi
if [ "$BACKEND" = "fex-arm64ec" ]; then
  if [ -z "$FEX_BIN" ]; then
    echo "FEX-ARM64EC runtime (FEXLoader or FEXInterpreter) not found in PATH (set OVERPULSE_FEX_BIN to override)." >&2
    exit 1
  fi
  case "$FEX_BIN" in
    */*) [ -x "$FEX_BIN" ] || { echo "FEX runtime is not executable: $FEX_BIN" >&2; exit 1; } ;;
    *) FEX_BIN="$(command -v "$FEX_BIN" 2>/dev/null || true)"; [ -n "$FEX_BIN" ] || { echo "FEX runtime not found: $FEX_BIN" >&2; exit 1; } ;;
  esac
fi

set +e
case "$BACKEND" in
  box64)
    command -v box64 >/dev/null 2>&1 || { echo "box64 not installed in PATH." >&2; exit 1; }
    export BOX64_DYNAREC="${BOX64_DYNAREC:-1}"
    export BOX64_DYNAREC_SAFEFLAGS="${BOX64_DYNAREC_SAFEFLAGS:-1}"
    box64 "$WINE_PATH" "$TARGET_EXE" "$@"
    rc=$?
    ;;
  fex-arm64ec)
    export OVERPULSE_FEX_BIN="$FEX_BIN"
    "$FEX_BIN" "$WINE_PATH" "$TARGET_EXE" "$@"
    rc=$?
    ;;
esac
set -e
exit "$rc"
PCLACHEOF
chmod +x "$BIN_DIR/overpulse-pc-launch"
bash -n "$BIN_DIR/overpulse-pc-launch"

cat <<'UPGMGREOF' > "$BIN_DIR/overpulse-upgrade-manager"
#!/usr/bin/env bash
# Check upstream stack baselines and verify/stage update bundles safely.
# This tool never downloads or executes remote code and never installs a bundle.
set -euo pipefail

HOME_DIR="${HOME:-/data/data/com.termux/files/home}"
CFG_DIR="$HOME_DIR/.config/overpulse"
STAGE_ETC="$HOME_DIR/overpulse-os-stage/system/etc/overpulse"
STATE_OS="$HOME_DIR/.local/state/overpulse"
BACKUP_DIR="$STATE_OS/backups"
STAGING_DIR="$STATE_OS/staging"

usage() {
  echo "Usage: overpulse-upgrade-manager {check|stage <file> <sha256>}"
  echo "  check                 Compare local baselines with latest GitHub releases"
  echo "  stage <file> <sha256> Verify SHA-256, back up manifests, copy bundle to staging"
}

cmd="${1:-check}"
[ "$#" -gt 0 ] && shift

find_registry() {
  if [ -n "${OVERPULSE_STACK_REGISTRY:-}" ] && [ -f "$OVERPULSE_STACK_REGISTRY" ]; then
    printf '%s\n' "$OVERPULSE_STACK_REGISTRY"
  elif [ -f "$STAGE_ETC/stack-versions.json" ]; then
    printf '%s\n' "$STAGE_ETC/stack-versions.json"
  elif [ -f "$CFG_DIR/stack-versions.json" ]; then
    printf '%s\n' "$CFG_DIR/stack-versions.json"
  else
    return 1
  fi
}

check_upstream() {
  local registry
  registry="$(find_registry)" || {
    echo "ERROR: stack-versions.json not found in $STAGE_ETC or $CFG_DIR" >&2
    exit 1
  }
  command -v python3 >/dev/null 2>&1 || { echo "ERROR: python3 is not installed" >&2; exit 1; }
  echo "Checking upstream GitHub releases for Overpulse OS stack..."
  python3 - "$registry" <<'PY'
import json
import sys
import urllib.error
import urllib.parse
import urllib.request

try:
    reg = json.loads(open(sys.argv[1], encoding="utf-8").read())
    components = reg.get("components", {})
except (OSError, json.JSONDecodeError, AttributeError) as exc:
    print(f"ERROR: invalid registry: {exc}", file=sys.stderr)
    raise SystemExit(1)
if not isinstance(components, dict) or not components:
    print("ERROR: registry has no components", file=sys.stderr)
    raise SystemExit(1)

for name, meta in components.items():
    if not isinstance(meta, dict):
        continue
    repo = str(meta.get("repo", ""))
    base = str(meta.get("baseline_tag", "unknown"))
    latest = "unavailable"
    if repo and repo.count("/") == 1 and all(p.replace("-", "").replace("_", "").replace(".", "").isalnum() for p in repo.split("/")):
        url = f"https://api.github.com/repos/{urllib.parse.quote(repo)}/releases/latest"
        req = urllib.request.Request(url, headers={"User-Agent": "OverpulseOS-Upgrader/1.0"})
        try:
            with urllib.request.urlopen(req, timeout=5) as resp:
                latest = json.loads(resp.read(262144).decode("utf-8")).get("tag_name") or "none"
        except urllib.error.HTTPError as exc:
            latest = f"http-{exc.code}"
        except Exception:
            latest = "offline/timeout"
    print(f"  {name:14s} | repo: {repo:26s} | baseline: {base:12s} | latest: {latest}")
PY
}

verify_and_stage() {
  local bundle_path="${1:-}" expected_sha="${2:-}" actual_sha ts stage_target backup_target
  if [ -z "$bundle_path" ] || [ -z "$expected_sha" ]; then
    usage >&2
    exit 1
  fi
  [ -f "$bundle_path" ] || { echo "ERROR: File not found: $bundle_path" >&2; exit 1; }
  command -v sha256sum >/dev/null 2>&1 || { echo "ERROR: sha256sum not available" >&2; exit 1; }
  expected_sha="$(printf '%s' "$expected_sha" | tr 'A-F' 'a-f')"
  case "$expected_sha" in
    *[!0-9a-f]*|'')
      echo "ERROR: expected SHA-256 must be 64 hex characters." >&2
      exit 1 ;;
  esac
  if [ "${#expected_sha}" -ne 64 ]; then
    echo "ERROR: expected SHA-256 must be 64 hex characters." >&2
    exit 1
  fi
  actual_sha="$(sha256sum "$bundle_path" | awk '{print $1}')"
  if [ "$actual_sha" != "$expected_sha" ]; then
    echo "SECURITY BLOCK: SHA-256 mismatch! Expected $expected_sha, got $actual_sha" >&2
    exit 2
  fi

  ts="$(date +%Y%m%d-%H%M%S)"
  backup_target="$BACKUP_DIR/$ts"
  stage_target="$STAGING_DIR/$ts"
  mkdir -p "$backup_target" "$stage_target"
  if [ -d "$STAGE_ETC" ]; then
    cp -a "$STAGE_ETC" "$backup_target/" 2>/dev/null || true
  fi
  if [ -d "$CFG_DIR" ]; then
    mkdir -p "$backup_target/config-overpulse"
    for f in stack-versions.json gaming-profiles.json obtainium-apps.json privacy-net.conf pc_compat.json layout.json layout-modes.json keymap-cpugpu-hub.json device-care.json maps-sources.json camera-ai.json os_modes.json background-ai-roles.json first-boot.json stack-versions-2026.json; do
      if [ -f "$CFG_DIR/$f" ]; then
        cp -a "$CFG_DIR/$f" "$backup_target/config-overpulse/" 2>/dev/null || true
      fi
    done
  fi
  cp "$bundle_path" "$stage_target/$(basename -- "$bundle_path")"
  echo "Verified SHA-256 ($actual_sha). Backup saved to $backup_target"
  echo "Staged bundle copied to $stage_target (not installed or executed)."
}

case "$cmd" in
  check) check_upstream ;;
  stage) verify_and_stage "$@" ;;
  -h|--help|help) usage ;;
  *) usage >&2; exit 1 ;;
esac
UPGMGREOF
chmod +x "$BIN_DIR/overpulse-upgrade-manager"
bash -n "$BIN_DIR/overpulse-upgrade-manager"

if [ ! -f "$BIN_DIR/apply-overpulse-tier.sh" ]; then
  cat <<'APPLYTIEREOF' > "$BIN_DIR/apply-overpulse-tier.sh"
#!/usr/bin/env bash
# Apply an Overpulse graphics profile to an Android build.prop file.
# Usage: bash apply-overpulse-tier.sh /path/to/system/build.prop [eco|balanced|turbo|universal|performance]
set -euo pipefail

PROP_FILE="${1:-./system/build.prop}"
MODE="${2:-balanced}" # eco (low power) | balanced (safe default) | turbo (newer GPUs) | universal/performance aliases

if [ ! -f "$PROP_FILE" ]; then
  echo "ERROR: Property file not found: $PROP_FILE" >&2
  echo "Usage: bash apply-overpulse-tier.sh /path/to/system/build.prop [eco|balanced|turbo|universal|performance]" >&2
  exit 1
fi

case "$MODE" in
  eco|balanced|turbo|universal|performance) ;;
  *)
    echo "ERROR: Unknown mode: $MODE" >&2
    echo "Usage: bash apply-overpulse-tier.sh /path/to/system/build.prop [eco|balanced|turbo|universal|performance]" >&2
    exit 2
    ;;
esac

# Keep the first backup so the original file is never lost on repeated runs.
if [ ! -f "${PROP_FILE}.bak" ]; then
  cp "$PROP_FILE" "${PROP_FILE}.bak"
fi

set_prop() {
  local key="$1"
  local val="$2"
  if grep -qE "^${key}=" "$PROP_FILE"; then
    sed -i "s|^${key}=.*|${key}=${val}|" "$PROP_FILE"
  else
    printf '\n%s=%s\n' "$key" "$val" >> "$PROP_FILE"
  fi
}

case "$MODE" in
  eco)
    # Low-power profile for older phones or constrained VMs.
    set_prop "debug.hwui.renderer" "skiagl"
    set_prop "debug.renderengine.backend" "skiagl"
    set_prop "debug.sf.latch_unsignaled" "0"
    set_prop "debug.sf.auto_latch_unsignaled" "0"
    set_prop "debug.sf.disable_backpressure" "0"
    set_prop "ro.surface_flinger.use_content_detection_for_refresh_rate" "true"
    set_prop "debug.overpulse.profile" "eco"
    set_prop "debug.overpulse.low_power" "1"
    ;;
  balanced|universal)
    # Balanced profile meant to boot reliably across both newer and older phones.
    set_prop "debug.hwui.renderer" "skiagl"
    set_prop "debug.renderengine.backend" "skiagl"
    set_prop "debug.sf.latch_unsignaled" "1"
    set_prop "debug.sf.auto_latch_unsignaled" "0"
    set_prop "debug.sf.disable_backpressure" "0"
    set_prop "ro.surface_flinger.use_content_detection_for_refresh_rate" "true"
    set_prop "debug.overpulse.profile" "balanced"
    set_prop "debug.overpulse.low_power" "0"
    ;;
  turbo|performance)
    # Aggressive profile aimed at newer devices with strong Vulkan drivers.
    set_prop "debug.hwui.renderer" "skiavk"
    set_prop "debug.renderengine.backend" "skiavkthreaded"
    set_prop "debug.sf.latch_unsignaled" "1"
    set_prop "debug.sf.auto_latch_unsignaled" "1"
    set_prop "debug.sf.disable_backpressure" "1"
    set_prop "ro.surface_flinger.use_content_detection_for_refresh_rate" "false"
    set_prop "debug.overpulse.profile" "turbo"
    set_prop "debug.overpulse.low_power" "0"
    ;;
esac

echo "Applied [$MODE] Overpulse graphics profile to $PROP_FILE (backup: ${PROP_FILE}.bak)"
grep -E "^(debug\.hwui\.renderer|debug\.renderengine\.backend|debug\.sf\.(latch_unsignaled|auto_latch_unsignaled|disable_backpressure)|ro\.surface_flinger\.use_content_detection_for_refresh_rate|debug\.overpulse\.(profile|low_power))=" "$PROP_FILE" || true
APPLYTIEREOF
  chmod +x "$BIN_DIR/apply-overpulse-tier.sh"
else
  echo "Keeping existing $BIN_DIR/apply-overpulse-tier.sh"
fi
bash -n "$BIN_DIR/apply-overpulse-tier.sh"

cat <<'OSPTACHEOF' > "$BIN_DIR/overpulse-os-patch"
#!/usr/bin/env bash
# Apply a graphics profile to a STAGED Android build.prop file.
# This tool works only on a staging folder under $HOME (or a path you pass).
# It delegates to the canonical apply-overpulse-tier.sh so the graphics profile
# values have one owner. It never edits the live /system partition and never
# writes init rc files. The adaptive early-boot tuner is already shipped as
# overpulse-tier-early.sh and started by device/overpulse/arm64/overpulse.rc.
set -euo pipefail

HOME_DIR="${HOME:-/data/data/com.termux/files/home}"
STAGE_ROOT="${2:-${OVERPULSE_OS_STAGE:-$HOME_DIR/overpulse-os-stage}}"
PROP_FILE="${1:-$STAGE_ROOT/system/build.prop}"
MODE="${3:-balanced}"

case "$MODE" in
  eco|balanced|turbo|universal|performance) ;;
  *)
    echo "Usage: overpulse-os-patch [build.prop] [stage_root] [eco|balanced|turbo|performance]" >&2
    exit 2
    ;;
esac

# Refuse to touch the live Android system partition.
case "$PROP_FILE" in
  /system/*|/system) echo "ERROR: refusing to patch live system path: $PROP_FILE" >&2; exit 1 ;;
esac
if [ "$STAGE_ROOT" = "/" ] || [ "$STAGE_ROOT" = "/system" ]; then
  echo "ERROR: refusing to use live path as stage root: $STAGE_ROOT" >&2
  exit 1
fi

APPLY_TIER="${OVERPULSE_APPLY_TIER:-}"
if [ -z "$APPLY_TIER" ]; then
  SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  for candidate in \
    "$SELF_DIR/apply-overpulse-tier.sh" \
    "$SELF_DIR/../apply-overpulse-tier.sh" \
    "$HOME_DIR/bin/apply-overpulse-tier.sh" \
    "$HOME_DIR/overpulse-os-repo/apply-overpulse-tier.sh" \
    "$HOME_DIR/overpulse-os/apply-overpulse-tier.sh" \
    "/opt/overpulse-os/apply-overpulse-tier.sh" \
    "/system/opt/overpulse-os/apply-overpulse-tier.sh"; do
    if [ -f "$candidate" ]; then
      APPLY_TIER="$candidate"
      break
    fi
  done
fi
if [ -z "$APPLY_TIER" ] || [ ! -f "$APPLY_TIER" ]; then
  echo "ERROR: apply-overpulse-tier.sh not found (set OVERPULSE_APPLY_TIER)." >&2
  exit 1
fi

mkdir -p "$(dirname "$PROP_FILE")"
[ -f "$PROP_FILE" ] || : > "$PROP_FILE"

bash "$APPLY_TIER" "$PROP_FILE" "$MODE"
echo "Staged graphics profile applied. No init rc was written; boot tuning uses overpulse-tier-early.sh."
OSPTACHEOF
chmod +x "$BIN_DIR/overpulse-os-patch"
bash -n "$BIN_DIR/overpulse-os-patch"

cat <<'OSPACKEOF' > "$BIN_DIR/overpulse-os-package"
#!/usr/bin/env bash
# Package a staged Overpulse OS tree into a stage archive with SHA-256 sums.
# It never creates a placeholder image. If a real image (over 10 MB) is already
# in the output folder, it is compressed with xz and added to the checksums.
# To build a flashable image from a real base image, use tools/make-android-image.sh.
set -euo pipefail

HOME_DIR="${HOME:-/data/data/com.termux/files/home}"
STAGE_DIR="${1:-${OVERPULSE_OS_STAGE:-$HOME_DIR/overpulse-os-stage}}"
OUT_DIR="${2:-${OVERPULSE_OS_DIST:-$HOME_DIR/overpulse-os-dist}}"
NAME="${3:-overpulse-os-arm64}"

case "$NAME" in
  ''|*/*|.*) echo "ERROR: invalid package name: $NAME" >&2; exit 1 ;;
esac
if [ ! -d "$STAGE_DIR" ]; then
  echo "ERROR: stage folder not found: $STAGE_DIR" >&2
  exit 1
fi
if [ -z "$(find "$STAGE_DIR" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" ]; then
  echo "ERROR: stage folder is empty: $STAGE_DIR" >&2
  exit 1
fi
command -v zip >/dev/null 2>&1 || { echo "ERROR: zip is not installed." >&2; exit 1; }

mkdir -p "$OUT_DIR"
ARCHIVE="$OUT_DIR/${NAME}-stage.zip"
rm -f "$ARCHIVE"
(cd "$STAGE_DIR" && zip -qr "$ARCHIVE" .) || { echo "ERROR: zip failed." >&2; exit 1; }
echo "Built stage archive: $ARCHIVE"

FILES=("$(basename -- "$ARCHIVE")")

# Only use an existing real image. Never write a fake or empty image file.
# Check name-matching images first, then any other real .img in the output folder.
REAL_IMG=""
for candidate in "$OUT_DIR/${NAME}.img" "$OUT_DIR/${NAME}-system.img"; do
  if [ -f "$candidate" ]; then
    sz="$(wc -c < "$candidate" 2>/dev/null || echo 0)"
    case "$sz" in ''|*[!0-9]*) sz=0 ;; esac
    if [ "$sz" -gt 10485760 ]; then
      REAL_IMG="$candidate"
      break
    fi
  fi
done
if [ -z "$REAL_IMG" ]; then
  while IFS= read -r candidate; do
    sz="$(wc -c < "$candidate" 2>/dev/null || echo 0)"
    case "$sz" in ''|*[!0-9]*) sz=0 ;; esac
    if [ "$sz" -gt 10485760 ]; then
      REAL_IMG="$candidate"
      break
    fi
  done < <(find "$OUT_DIR" -maxdepth 1 -type f -name '*.img' 2>/dev/null)
fi

if [ -n "$REAL_IMG" ]; then
  if command -v xz >/dev/null 2>&1; then
    xz -zkf "$REAL_IMG" || { echo "ERROR: xz failed." >&2; exit 1; }
    echo "Built compressed image: ${REAL_IMG}.xz"
    FILES+=("$(basename -- "${REAL_IMG}.xz")")
  else
    echo "Note: xz is not installed; skipped compression of $REAL_IMG"
    FILES+=("$(basename -- "$REAL_IMG")")
  fi
else
  echo "Note: no real OS image (>10 MB) found in $OUT_DIR."
  echo "No placeholder image was created. Build a real image with tools/make-android-image.sh."
fi

if command -v sha256sum >/dev/null 2>&1; then
  (
    cd "$OUT_DIR" || exit 1
    : > "${NAME}-SHA256SUMS"
    for f in "${FILES[@]}"; do
      sha256sum "$f" >> "${NAME}-SHA256SUMS"
    done
  )
  echo "Wrote SHA-256 manifest: $OUT_DIR/${NAME}-SHA256SUMS"
else
  echo "Note: sha256sum not available; skipped checksum manifest."
fi
OSPACKEOF
chmod +x "$BIN_DIR/overpulse-os-package"
bash -n "$BIN_DIR/overpulse-os-package"

cat <<'DEVPROFEOF' > "$BIN_DIR/overpulse-dev-profile"
#!/usr/bin/env bash
# Select the active Overpulse OS development profile and write a small manifest.
# This tool only writes ~/overpulse-dev-kit/dev-manifest.json (or the directory
# set by OVERPULSE_DEV_KIT). It does not build, flash, or run anything.
set -euo pipefail

HOME_DIR="${HOME:-/data/data/com.termux/files/home}"
DEV_DIR="${OVERPULSE_DEV_KIT:-$HOME_DIR/overpulse-dev-kit}"
DIST_DIR="${OVERPULSE_OS_DIST:-$HOME_DIR/overpulse-os-dist}"
REPO_DIR="${OVERPULSE_REPO_DIR:-$HOME_DIR/overpulse-os-repo}"
PROFILE="${1:-pc-compat-lab}"

case "$PROFILE" in
  dev-fast|pc-compat-lab|release-audit) ;;
  *)
    echo "Usage: overpulse-dev-profile {dev-fast|pc-compat-lab|release-audit}" >&2
    exit 1
    ;;
esac

mkdir -p "$DEV_DIR/profiles" "$DIST_DIR"

# Only report an image as present when a real image file exists.
# Check the user-space dist folder and normal repo build output folders.
# This tool never creates a placeholder image.
HAS_REAL_IMG="false"
for root in "$DIST_DIR" "$REPO_DIR/dist" "$HOME_DIR/overpulse-os/dist"; do
  [ -d "$root" ] || continue
  while IFS= read -r f; do
    sz="$(wc -c < "$f" 2>/dev/null || echo 0)"
    case "$sz" in ''|*[!0-9]*) sz=0 ;; esac
    if [ "$sz" -gt 10485760 ]; then
      HAS_REAL_IMG="true"
      break 2
    fi
  done < <(find "$root" -maxdepth 3 -type f -name '*.img' 2>/dev/null)
done

cat <<JSONEOF > "$DEV_DIR/dev-manifest.json"
{
  "project": "Overpulse OS",
  "target": "android-arm64+pc-compat",
  "active_dev_profile": "$PROFILE",
  "full_os_image_present": $HAS_REAL_IMG
}
JSONEOF

echo "Activated dev profile: $PROFILE ($DEV_DIR/dev-manifest.json)"
DEVPROFEOF
chmod +x "$BIN_DIR/overpulse-dev-profile"
bash -n "$BIN_DIR/overpulse-dev-profile"

cat <<'DEVDOCTOREOF' > "$BIN_DIR/overpulse-dev-doctor"
#!/usr/bin/env bash
# Check which build and packaging tools are available on this machine.
# Read-only: this tool never installs anything and never changes files.
set -euo pipefail

echo "=== Overpulse OS Reconstruction Doctor ==="
for cmd in python3 curl sha256sum zip xz zstd simg2img img2simg; do
  if command -v "$cmd" >/dev/null 2>&1; then
    printf "  %-12s : OK (%s)\n" "$cmd" "$(command -v "$cmd")"
  else
    printf "  %-12s : MISSING (optional)\n" "$cmd"
  fi
done
DEVDOCTOREOF
chmod +x "$BIN_DIR/overpulse-dev-doctor"
bash -n "$BIN_DIR/overpulse-dev-doctor"

cat <<'SUPEROPTEOF' > "$BIN_DIR/overpulse-super-optimize"
#!/usr/bin/env bash
# Apply one tuning profile to Hub UI, PC compatibility, and the staged keymap.
# Validates the mode first, saves a snapshot, and rolls back on a failed check.
set -euo pipefail

HOME_DIR="${HOME:-/data/data/com.termux/files/home}"
CFG_DIR="$HOME_DIR/.config/overpulse"
STAGE_ETC="$HOME_DIR/overpulse-os-stage/system/etc/overpulse"
STATE_AI="$HOME_DIR/.local/state/aicore"
BACKUP_ROOT="$HOME_DIR/.local/state/overpulse/backups"
HUB_DIR="$HOME_DIR/overpulse-worker/hub-ui"

MODE="${1:-balanced}"
case "$MODE" in
  eco|balanced|turbo) ;;
  *)
    echo "Usage: overpulse-super-optimize {eco|balanced|turbo}" >&2
    exit 1
    ;;
esac

mkdir -p "$CFG_DIR" "$STAGE_ETC" "$STATE_AI" "$BACKUP_ROOT"

TS="$(date +%Y%m%d-%H%M%S)"
SNAP_DIR="$BACKUP_ROOT/pre-opt-$TS"
mkdir -p "$SNAP_DIR"
cp -a "$CFG_DIR" "$SNAP_DIR/config" 2>/dev/null || true
cp -a "$STAGE_ETC" "$SNAP_DIR/stage-etc" 2>/dev/null || true

rollback_on_error() {
  echo "[ROLLBACK] Validation failed; restoring from $SNAP_DIR" >&2
  [ -d "$SNAP_DIR/config" ] && cp -a "$SNAP_DIR/config/." "$CFG_DIR/" 2>/dev/null || true
  [ -d "$SNAP_DIR/stage-etc" ] && cp -a "$SNAP_DIR/stage-etc/." "$STAGE_ETC/" 2>/dev/null || true
}
trap rollback_on_error ERR

case "$MODE" in
  eco)
    PC_PROF="eco"
    HUB_PROF="eco"
    ;;
  balanced)
    PC_PROF="balanced"
    HUB_PROF="balanced"
    ;;
  turbo)
    PC_PROF="performance"
    HUB_PROF="performance"
    ;;
esac

python3 - "$CFG_DIR/pc_compat.json" "$HOME_DIR/overpulse-pc-games" "$PC_PROF" <<'PY'
import json, os, sys
path, shared_dir, prof = sys.argv[1], sys.argv[2], sys.argv[3]
data = {}
if os.path.isfile(path):
    try:
        data = json.loads(open(path).read())
    except Exception:
        data = {}
if not isinstance(data, dict):
    data = {}
data.setdefault("backend", "fex-arm64ec")
data.setdefault("driver", "turnip-vulkan")
data["shared_dir"] = shared_dir
data["profile"] = prof
tmp = f"{path}.tmp.{os.getpid()}"
with open(tmp, "w") as f:
    json.dump(data, f, indent=2)
    f.write("\n")
os.replace(tmp, path)
PY

if [ -f "$STAGE_ETC/keymap-cpugpu-hub.json" ]; then
  python3 - "$STAGE_ETC/keymap-cpugpu-hub.json" "$HUB_PROF" <<'PY'
import json, os, sys
p, prof = sys.argv[1], sys.argv[2]
data = json.loads(open(p).read())
data.setdefault("cpu_gpu_nonroot_hub", {})["active_profile"] = prof
tmp = f"{p}.tmp.{os.getpid()}"
with open(tmp, "w") as f:
    json.dump(data, f, indent=2)
    f.write("\n")
os.replace(tmp, p)
PY
fi

# Clean stale lock only if llama-server is not running
if [ -f "$STATE_AI/active_workload" ] && [ ! -f "$STATE_AI/llama_server.pid" ]; then
  rm -f "$STATE_AI/active_workload"
fi

# Deterministic post-change verification
bash -n "${BASH_SOURCE[0]}"
if [ -f "$HUB_DIR/server.py" ]; then
  python3 - "$HUB_DIR/server.py" <<'PY'
import ast, sys
ast.parse(open(sys.argv[1], encoding="utf-8").read())
PY
fi
python3 - "$CFG_DIR/pc_compat.json" <<'PY'
import json, sys
json.loads(open(sys.argv[1]).read())
PY
if [ -f "$STAGE_ETC/keymap-cpugpu-hub.json" ]; then
  python3 - "$STAGE_ETC/keymap-cpugpu-hub.json" <<'PY'
import json, sys
json.loads(open(sys.argv[1]).read())
PY
fi

trap - ERR
echo "[PASS] Super-Optimize ($MODE) applied and verified. Snapshot saved: $SNAP_DIR"
SUPEROPTEOF
chmod +x "$BIN_DIR/overpulse-super-optimize"
bash -n "$BIN_DIR/overpulse-super-optimize"

cat <<'LAYOUTPATCHEOF' > "$BIN_DIR/overpulse-layout-patch"
#!/usr/bin/env bash
# Stage Overpulse layout modes and set the active layout without replacing the Hub UI.
# Usage: overpulse-layout-patch [classic-android|futuristic-ai|status|--force]
set -euo pipefail

HOME_DIR="${HOME:-/data/data/com.termux/files/home}"
STAGE_ETC="$HOME_DIR/overpulse-os-stage/system/etc/overpulse"
CFG_DIR="$HOME_DIR/.config/overpulse"

FORCE=0
ACTION="apply"
case "${1:-}" in
  ""|apply)
    ACTION="apply"
    ;;
  --force)
    FORCE=1
    ;;
  status)
    ACTION="status"
    ;;
  classic-android|futuristic-ai)
    ACTION="set"
    MODE="$1"
    ;;
  -h|--help)
    echo "Usage: overpulse-layout-patch [classic-android|futuristic-ai|status|--force]"
    exit 0
    ;;
  *)
    echo "Usage: overpulse-layout-patch [classic-android|futuristic-ai|status|--force]" >&2
    exit 1
    ;;
esac

write_manifest() {
  local target="$1"
  cat <<'JSONEOF' > "${target}.tmp.$$"
{
  "schema": "overpulse-layout-modes-v1",
  "default_mode": "futuristic-ai",
  "modes": {
    "classic-android": {
      "label": "Standard Android",
      "navigation": "standard-gestures-or-bar",
      "ai_task_bar": false
    },
    "futuristic-ai": {
      "label": "Futuristic AI OS",
      "navigation": "compact-mini-dpad",
      "ai_task_bar": true,
      "mini_dpad": {
        "left": "prev-page-or-home-if-none",
        "center": "home",
        "right": "next-page-or-home-if-none",
        "swipe_horizontal": "page-or-home-if-none"
      }
    }
  }
}
JSONEOF
  mv "${target}.tmp.$$" "$target"
}

if [ "$ACTION" = "status" ]; then
  if [ -f "$CFG_DIR/layout.json" ]; then
    python3 - "$CFG_DIR/layout.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
print("layout_mode=" + str(data.get("mode") or data.get("default_mode") or "futuristic-ai"))
PY
  else
    echo "layout_mode=futuristic-ai (not configured yet)"
  fi
  exit 0
fi

mkdir -p "$STAGE_ETC" "$CFG_DIR"

if [ ! -f "$STAGE_ETC/layout-modes.json" ] || [ "$FORCE" = 1 ]; then
  write_manifest "$STAGE_ETC/layout-modes.json"
  echo "Staged $STAGE_ETC/layout-modes.json"
else
  echo "Keeping existing $STAGE_ETC/layout-modes.json"
fi

if [ ! -f "$CFG_DIR/layout-modes.json" ] || [ "$FORCE" = 1 ]; then
  write_manifest "$CFG_DIR/layout-modes.json"
  echo "Wrote $CFG_DIR/layout-modes.json"
else
  echo "Keeping existing $CFG_DIR/layout-modes.json"
fi

if [ ! -f "$CFG_DIR/layout.json" ]; then
  cp "$CFG_DIR/layout-modes.json" "$CFG_DIR/layout.json"
  echo "Created $CFG_DIR/layout.json"
fi

if [ "$ACTION" = "set" ]; then
  python3 - "$CFG_DIR/layout.json" "$MODE" "$CFG_DIR/layout-modes.json" <<'PY'
import json, os, sys
cfg_path, mode, manifest_path = sys.argv[1], sys.argv[2], sys.argv[3]
if mode not in ("classic-android", "futuristic-ai"):
    raise SystemExit("Invalid layout mode: " + mode)
try:
    data = json.load(open(cfg_path))
except Exception:
    data = {}
if not isinstance(data, dict):
    data = {}
try:
    manifest = json.load(open(manifest_path))
except Exception:
    manifest = {}
if isinstance(manifest, dict):
    data.setdefault("schema", manifest.get("schema", "overpulse-layout-modes-v1"))
    data.setdefault("modes", manifest.get("modes", {}))
data.setdefault("default_mode", "futuristic-ai")
data["mode"] = mode
tmp = f"{cfg_path}.tmp.{os.getpid()}"
with open(tmp, "w") as f:
    json.dump(data, f, indent=2)
    f.write("\n")
os.replace(tmp, cfg_path)
PY
  echo "Layout mode set to $MODE"
fi

bash -n "${BASH_SOURCE[0]}"
python3 - "$STAGE_ETC/layout-modes.json" "$CFG_DIR/layout-modes.json" "$CFG_DIR/layout.json" <<'PY'
import json, sys
for path in sys.argv[1:]:
    data = json.load(open(path, encoding="utf-8"))
    if not isinstance(data, dict):
        raise SystemExit("Invalid JSON object: " + path)
mode = json.load(open(sys.argv[3], encoding="utf-8"))
cur = mode.get("mode") or mode.get("default_mode")
if cur not in ("classic-android", "futuristic-ai"):
    raise SystemExit("Invalid layout mode in config: " + str(cur))
print("[PASS] layout-modes.json and layout.json are valid (mode=" + cur + "). Hub UI layout controls are built in.")
PY
LAYOUTPATCHEOF
chmod +x "$BIN_DIR/overpulse-layout-patch"
bash -n "$BIN_DIR/overpulse-layout-patch"

cat <<'HUBTUNEEOF' > "$BIN_DIR/overpulse-hub-tune"
#!/usr/bin/env bash
# Non-root keymapper and CPU/GPU profile hub for the staged Overpulse config.
set -euo pipefail

HOME_DIR="${HOME:-/data/data/com.termux/files/home}"
STAGE_ETC="$HOME_DIR/overpulse-os-stage/system/etc/overpulse"
CFG_DIR="$HOME_DIR/.config/overpulse"
WORKLOAD_FLAG="$HOME_DIR/.local/state/aicore/active_workload"
SUB="${1:-status}"

if [ -f "$STAGE_ETC/keymap-cpugpu-hub.json" ]; then
  CFG="$STAGE_ETC/keymap-cpugpu-hub.json"
else
  CFG="$CFG_DIR/keymap-cpugpu-hub.json"
fi
if [ ! -f "$CFG" ] && [ -f "$HOME_DIR/overpulse-os-stage/system/etc/overpulse/keymap-cpugpu-hub.json" ]; then
  CFG="$HOME_DIR/overpulse-os-stage/system/etc/overpulse/keymap-cpugpu-hub.json"
fi
if [ ! -f "$CFG" ] && [ -f "$CFG_DIR/keymap-cpugpu-hub.json" ]; then
  CFG="$CFG_DIR/keymap-cpugpu-hub.json"
fi

case "$SUB" in
  status)
    echo "=== Overpulse Non-Root Keymapper & CPU/GPU Hub ==="
    if [ -f "$CFG" ]; then cat "$CFG"; else echo "Config missing: $CFG"; fi
    echo "Guard active: $([ -f "$WORKLOAD_FLAG" ] && echo "YES ($WORKLOAD_FLAG)" || echo "NO")"
    ;;
  profile)
    prof="${2:-balanced}"
    case "$prof" in
      eco|balanced|performance) ;;
      *) echo "Usage: overpulse-hub-tune profile {eco|balanced|performance}" >&2; exit 1 ;;
    esac
    if [ ! -f "$CFG" ]; then
      echo "ERROR: config missing: $CFG (run overpulse-all-in.sh or overpulse layout-patch first)" >&2
      exit 1
    fi
    python3 - "$CFG" "$prof" <<'PY'
import json, os, sys
p, prof = sys.argv[1], sys.argv[2]
data = json.loads(open(p, encoding="utf-8").read())
if not isinstance(data, dict):
    raise SystemExit("Invalid keymap config")
data.setdefault("cpu_gpu_nonroot_hub", {})["active_profile"] = prof
tmp = f"{p}.tmp.{os.getpid()}"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
    f.write("\n")
os.replace(tmp, p)
json.load(open(p, encoding="utf-8"))
print(f"Updated non-root CPU/GPU profile to: {prof}")
PY
    ;;
  game-session)
    state="${2:-start}"
    mkdir -p "$(dirname "$WORKLOAD_FLAG")"
    if [ "$state" = "start" ]; then
      echo "keymapper-gaming-session" > "$WORKLOAD_FLAG"
      echo "Workload guard set to BUSY for gaming + keymapper."
    elif [ "$state" = "stop" ]; then
      if [ -f "$WORKLOAD_FLAG" ] && ! grep -qx 'keymapper-gaming-session' "$WORKLOAD_FLAG"; then
        echo "Another workload owns the guard; leaving $WORKLOAD_FLAG untouched."
        exit 0
      fi
      rm -f "$WORKLOAD_FLAG"
      echo "Workload guard cleared."
    else
      echo "Usage: overpulse-hub-tune game-session {start|stop}" >&2
      exit 1
    fi
    ;;
  ai-agent)
    agent="${2:-aider}"
    export OPENAI_API_BASE="http://127.0.0.1:8081/v1"
    export OPENAI_API_KEY="local-no-key-needed"
    if [ "$agent" = "aider" ] && command -v aider >/dev/null 2>&1; then
      exec aider --openai-api-base "$OPENAI_API_BASE" --openai-api-key "$OPENAI_API_KEY"
    elif [ "$agent" = "opencode" ] && command -v opencode >/dev/null 2>&1; then
      exec opencode
    else
      echo "Agent '$agent' not installed yet. Run 'llama-server' on 127.0.0.1:8081 and install 'opencode' or 'aider'."
    fi
    ;;
  *)
    echo "Usage: overpulse-hub-tune {status|profile <eco|balanced|performance>|game-session <start|stop>|ai-agent <aider|opencode>}"
    exit 1
    ;;
esac
HUBTUNEEOF
chmod +x "$BIN_DIR/overpulse-hub-tune"
bash -n "$BIN_DIR/overpulse-hub-tune"

cat <<'SUGATEEOF' > "$BIN_DIR/overpulse-su-gate"
#!/usr/bin/env bash
# Manage the staged su-gate token only. Never edits the live system or root files.
set -euo pipefail

HOME_DIR="${HOME:-/data/data/com.termux/files/home}"
STAGE_FLAG="$HOME_DIR/overpulse-os-stage/data/local/tmp/.overpulse_su_allow"

case "${1:-status}" in
  on)
    mkdir -p "$(dirname "$STAGE_FLAG")"
    touch "$STAGE_FLAG"
    echo "Gate token ON for local stage testing: $STAGE_FLAG"
    ;;
  off)
    rm -f "$STAGE_FLAG"
    echo "Gate token OFF (unrooted default restored)."
    ;;
  status)
    [ -f "$STAGE_FLAG" ] && echo "Gate token: ON ($STAGE_FLAG)" || echo "Gate token: OFF (default)"
    ;;
  *)
    echo "Usage: overpulse-su-gate {on|off|status}" >&2
    exit 1
    ;;
esac
SUGATEEOF
chmod +x "$BIN_DIR/overpulse-su-gate"
bash -n "$BIN_DIR/overpulse-su-gate"

cat <<'MAPCLIEOF' > "$BIN_DIR/overpulse-map-helper"
#!/usr/bin/env bash
# Mobile maps manifest status and safe cache cleanup.
set -euo pipefail

HOME_DIR="${HOME:-/data/data/com.termux/files/home}"
STAGE_ETC="$HOME_DIR/overpulse-os-stage/system/etc/overpulse"
CFG_DIR="$HOME_DIR/.config/overpulse"
CACHE_DIR="$HOME_DIR/.local/share/overpulse/map-cache"
mkdir -p "$CACHE_DIR"

CFG="$STAGE_ETC/maps-sources.json"
if [ ! -f "$CFG" ] && [ -f "$CFG_DIR/maps-sources.json" ]; then
  CFG="$CFG_DIR/maps-sources.json"
fi

case "${1:-status}" in
  status)
    echo "=== Overpulse Mobile Maps & Satellite Layer ==="
    if [ -f "$CFG" ]; then cat "$CFG"; else echo "Missing config: $CFG"; fi
    echo "Cache usage: $(du -sh "$CACHE_DIR" 2>/dev/null | awk '{print $1}')"
    ;;
  clear-cache)
    if [ -d "$CACHE_DIR" ]; then
      find "$CACHE_DIR" -mindepth 1 -maxdepth 1 -exec rm -rf -- {} +
    fi
    echo "Cleared map tile cache at $CACHE_DIR"
    ;;
  *)
    echo "Usage: overpulse-map-helper {status|clear-cache}" >&2
    exit 1
    ;;
esac
MAPCLIEOF
chmod +x "$BIN_DIR/overpulse-map-helper"
bash -n "$BIN_DIR/overpulse-map-helper"

cat <<'CAMCLIEOF' > "$BIN_DIR/overpulse-camera-helper"
#!/usr/bin/env bash
# Open-source AI camera manifest status and staged-file cleanup.
set -euo pipefail

HOME_DIR="${HOME:-/data/data/com.termux/files/home}"
STAGE_ETC="$HOME_DIR/overpulse-os-stage/system/etc/overpulse"
CFG_DIR="$HOME_DIR/.config/overpulse"
SHOTS_DIR="$HOME_DIR/.local/share/overpulse/camera-ai"
mkdir -p "$SHOTS_DIR"

CFG="$STAGE_ETC/camera-ai.json"
if [ ! -f "$CFG" ] && [ -f "$CFG_DIR/camera-ai.json" ]; then
  CFG="$CFG_DIR/camera-ai.json"
fi

case "${1:-status}" in
  status)
    echo "=== Overpulse Open-Source AI Camera Layer ==="
    if [ -f "$CFG" ]; then cat "$CFG"; else echo "Missing config: $CFG"; fi
    echo "Staged photos dir: $SHOTS_DIR ($(find "$SHOTS_DIR" -maxdepth 1 -type f 2>/dev/null | wc -l) files)"
    if command -v curl >/dev/null 2>&1 && curl -sf "http://127.0.0.1:8081/health" >/dev/null 2>&1; then
      echo "Local AI endpoint (127.0.0.1:8081): ONLINE"
    else
      echo "Local AI endpoint (127.0.0.1:8081): OFFLINE (start llama-server with a vision-capable GGUF for image tasks)"
    fi
    ;;
  clean-staged)
    if [ -d "$SHOTS_DIR" ]; then
      find "$SHOTS_DIR" -mindepth 1 -maxdepth 1 -exec rm -rf -- {} +
    fi
    echo "Cleared staged AI camera files in $SHOTS_DIR"
    ;;
  *)
    echo "Usage: overpulse-camera-helper {status|clean-staged}" >&2
    exit 1
    ;;
esac
CAMCLIEOF
chmod +x "$BIN_DIR/overpulse-camera-helper"
bash -n "$BIN_DIR/overpulse-camera-helper"

cat <<'DEVCAREEOF' > "$BIN_DIR/overpulse-device-care"
#!/bin/sh
# Overpulse Built-In Device Care (open-source / non-root, read-only checks).
echo "=== Overpulse Built-In Device Care (Open-Source / Non-Root) ==="
[ -r /proc/meminfo ] && awk '/MemTotal:|MemAvailable:/ {print "  " $1 " " $2 " kB"}' /proc/meminfo
df -h /data /storage/emulated/0 2>/dev/null || df -h /data 2>/dev/null || true
for z in /sys/class/thermal/thermal_zone*/temp; do
  [ -r "$z" ] || continue
  t="$(cat "$z" 2>/dev/null || echo 0)"
  [ "$t" -gt 200 ] 2>/dev/null && t="$((t / 1000))C" || t="${t}C"
  printf "  %-38s %s\n" "$z" "$t"
done
DEVCAREEOF
chmod +x "$BIN_DIR/overpulse-device-care"
sh -n "$BIN_DIR/overpulse-device-care"

cp "$BIN_DIR/overpulse-device-care" "$STAGE_BIN/overpulse-device-care"
sed -i "1s|^#!/bin/sh$|#!/system/bin/sh|" "$STAGE_BIN/overpulse-device-care"
chmod 755 "$STAGE_BIN/overpulse-device-care"

cat <<'OPENCODETOOLEOF' > "$BIN_DIR/overpulse-opencode"
#!/system/bin/sh
# Copy the staged OpenCode config to the user config only if missing, then run opencode.
set -eu

HOME_DIR="${HOME:-/data/data/com.termux/files/home}"
DEST_DIR="$HOME_DIR/.config/opencode"
DEST="$DEST_DIR/opencode.json"
SRC="${OVERPULSE_OPENCODE_CONFIG:-/system/etc/overpulse/opencode/opencode.json}"
if [ ! -f "$SRC" ] && [ -z "${OVERPULSE_OPENCODE_CONFIG:-}" ]; then
  STAGE_SRC="$HOME_DIR/overpulse-os-stage/system/etc/overpulse/opencode/opencode.json"
  [ -f "$STAGE_SRC" ] && SRC="$STAGE_SRC"
fi

if [ ! -f "$DEST" ] && [ -f "$SRC" ]; then
  mkdir -p "$DEST_DIR"
  cp "$SRC" "$DEST"
  echo "Copied OpenCode config to $DEST"
fi

if command -v opencode >/dev/null 2>&1; then
  exec opencode "$@"
fi
echo "opencode is not installed in PATH. Install it, then run overpulse-opencode again." >&2
exit 127
OPENCODETOOLEOF
chmod +x "$BIN_DIR/overpulse-opencode"
sh -n "$BIN_DIR/overpulse-opencode"
cp "$BIN_DIR/overpulse-opencode" "$STAGE_BIN/overpulse-opencode"
chmod 755 "$STAGE_BIN/overpulse-opencode"

cat <<'BGAITOOL_EOF' > "$BIN_DIR/overpulse-bg-ai"
#!/usr/bin/env bash
# Background AI roles CLI: status, list, enable/disable, and guarded local LLM runs.
set -euo pipefail

HOME_DIR="${HOME:-/data/data/com.termux/files/home}"
CFG_DIR="$HOME_DIR/.config/overpulse"
STAGE_ETC="$HOME_DIR/overpulse-os-stage/system/etc/overpulse"
WORKLOAD_FLAG="$HOME_DIR/.local/state/aicore/active_workload"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

find_config() {
  local p
  for p in \
    "$CFG_DIR/background-ai-roles.json" \
    "$STAGE_ETC/background-ai-roles.json" \
    "$SCRIPT_DIR/../config/overpulse/background-ai-roles.json"; do
    if [ -f "$p" ]; then
      printf '%s\n' "$p"
      return 0
    fi
  done
  return 1
}

usage() {
  echo "Usage: overpulse-bg-ai {status|list|enable <role_id>|disable <role_id>|run <role_id> \"<prompt>\"}" >&2
}

cmd="${1:-status}"
shift || true

case "$cmd" in
  status)
    CFG="$(find_config)" || { echo "ERROR: background-ai-roles.json not found" >&2; exit 1; }
    python3 - "$CFG" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1], encoding="utf-8"))
roles = cfg.get("roles") or []
enabled = sum(1 for r in roles if isinstance(r, dict) and r.get("enabled"))
print("config=" + sys.argv[1])
print("schema=" + str(cfg.get("schema", "")))
print("shared_endpoint=" + str(cfg.get("shared_endpoint", "http://127.0.0.1:8081/v1")))
print("max_concurrent_jobs=" + str(cfg.get("max_concurrent_jobs", 1)))
print("pause_on_workload_guard=" + str(bool(cfg.get("pause_on_workload_guard", True))).lower())
print(f"roles={len(roles)} enabled={enabled} disabled={len(roles) - enabled}")
PY
    echo "guard=$([ -f "$WORKLOAD_FLAG" ] && echo BUSY || echo CLEAR)"
    ;;
  list)
    CFG="$(find_config)" || { echo "ERROR: background-ai-roles.json not found" >&2; exit 1; }
    python3 - "$CFG" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1], encoding="utf-8"))
for role in cfg.get("roles") or []:
    if not isinstance(role, dict):
        continue
    state = "enabled" if role.get("enabled") else "disabled"
    print(f"{role.get('id','?')} | {role.get('name','')} | {state} | interval={role.get('interval_s',0)}s | mode={role.get('mode','')}")
PY
    ;;
  enable|disable)
    role_id="${1:-}"
    if [ -z "$role_id" ]; then usage; exit 1; fi
    CFG="$(find_config)" || { echo "ERROR: background-ai-roles.json not found" >&2; exit 1; }
    enabled="true"
    [ "$cmd" = "disable" ] && enabled="false"
    python3 - "$CFG" "$role_id" "$enabled" <<'PY'
import json, os, sys
path, role_id, enabled = sys.argv[1], sys.argv[2], sys.argv[3] == "true"
try:
    data = json.load(open(path, encoding="utf-8"))
except Exception as error:
    raise SystemExit(f"ERROR: invalid config: {error}")
if not isinstance(data, dict) or not isinstance(data.get("roles"), list):
    raise SystemExit("ERROR: config has no roles list")
found = False
for role in data["roles"]:
    if isinstance(role, dict) and role.get("id") == role_id:
        role["enabled"] = enabled
        found = True
        break
if not found:
    raise SystemExit(f"ERROR: unknown role: {role_id}")
tmp = f"{path}.tmp.{os.getpid()}"
with open(tmp, "w", encoding="utf-8") as fh:
    json.dump(data, fh, indent=2)
    fh.write("\n")
json.load(open(tmp, encoding="utf-8"))
os.replace(tmp, path)
print(f"Role {role_id} {'enabled' if enabled else 'disabled'}")
PY
    ;;
  run)
    role_id="${1:-}"
    shift || true
    prompt="$*"
    if [ -z "$role_id" ] || [ -z "$prompt" ]; then usage; exit 1; fi
    if [ -f "$WORKLOAD_FLAG" ]; then
      echo "[PAUSED] Workload guard is active"
      exit 0
    fi
    CFG="$(find_config)" || { echo "ERROR: background-ai-roles.json not found" >&2; exit 1; }
    python3 - "$CFG" "$role_id" "$prompt" <<'PY'
import json, sys, urllib.error, urllib.parse, urllib.request
path, role_id, prompt = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    cfg = json.load(open(path, encoding="utf-8"))
except Exception as error:
    raise SystemExit(f"ERROR: invalid config: {error}")
role = next((r for r in (cfg.get("roles") or []) if isinstance(r, dict) and r.get("id") == role_id), None)
if role is None:
    raise SystemExit(f"ERROR: unknown role: {role_id}")
if not role.get("enabled"):
    raise SystemExit(f"[DISABLED] Role {role_id} is disabled")
endpoint = str(cfg.get("shared_endpoint") or "http://127.0.0.1:8081/v1").rstrip("/")
url = endpoint + "/chat/completions"
system_prompt = f"{role.get('name','')}: {role.get('description','')}".strip()
payload = json.dumps({
    "messages": [
        {"role": "system", "content": system_prompt},
        {"role": "user", "content": prompt},
    ],
    "stream": False,
    "temperature": 0.4,
}).encode("utf-8")
req = urllib.request.Request(url, data=payload, headers={"Content-Type": "application/json"}, method="POST")
host = (urllib.parse.urlparse(endpoint).hostname or "").lower()
local = host in ("localhost", "127.0.0.1", "::1", "0.0.0.0") or host.startswith("127.")
opener = urllib.request.build_opener(urllib.request.ProxyHandler({})) if local else None
try:
    if opener is not None:
        with opener.open(req, timeout=45) as resp:
            raw = resp.read(2_000_001)
    else:
        with urllib.request.urlopen(req, timeout=45) as resp:
            raw = resp.read(2_000_001)
except urllib.error.HTTPError as error:
    raise SystemExit(f"[ERROR] llama-server returned HTTP {error.code}")
except (urllib.error.URLError, TimeoutError, OSError) as error:
    reason = getattr(error, "reason", error)
    raise SystemExit(f"[OFFLINE] llama-server unreachable at {endpoint} ({reason})")
if len(raw) > 2_000_000:
    raise SystemExit("[ERROR] llama-server reply is too large")
try:
    data = json.loads(raw.decode("utf-8", errors="replace"))
except json.JSONDecodeError:
    raise SystemExit("[ERROR] invalid JSON from llama-server")
choices = data.get("choices") if isinstance(data, dict) else None
reply = ""
if choices and isinstance(choices[0], dict):
    msg = choices[0].get("message") or {}
    if isinstance(msg, dict):
        reply = str(msg.get("content") or "")
if not reply and isinstance(data, dict):
    reply = str(data.get("content") or "")
print(reply if reply else "(empty reply)")
PY
    ;;
  -h|--help|help)
    usage
    ;;
  *)
    usage
    exit 1
    ;;
esac
BGAITOOL_EOF
chmod +x "$BIN_DIR/overpulse-bg-ai"
bash -n "$BIN_DIR/overpulse-bg-ai"
cp "$BIN_DIR/overpulse-bg-ai" "$STAGE_BIN/overpulse-bg-ai"
chmod 755 "$STAGE_BIN/overpulse-bg-ai"

cat <<'AIFAST_EOF' > "$BIN_DIR/overpulse-ai-fast"
#!/usr/bin/env bash
set -euo pipefail

CFG_DIR="$HOME/.config/overpulse"
AICORE_STATE="$HOME/.local/state/aicore"
LOCK_FILE="$AICORE_STATE/active_workload"
ROLES_FILE="$CFG_DIR/background-ai-roles.json"
FLAGS_FILE="$CFG_DIR/llama-fast-flags.env"
LLAMA_HOST="${LLAMA_HOST:-127.0.0.1}"
LLAMA_PORT="${LLAMA_PORT:-8081}"

load_flags_file() {
  local line key value
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line#"${line%%[![:space:]]*}"}"
    case "$line" in
      ''|'#'*) continue ;;
      export\ *) line="${line#export }" ;;
    esac
    case "$line" in
      *=*) ;;
      *) continue ;;
    esac
    key="${line%%=*}"
    key="${key//[[:space:]]/}"
    value="${line#*=}"
    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"
    if [ "${#value}" -ge 2 ]; then
      case "$value" in
        \"*\") value="${value#\"}"; value="${value%\"}" ;;
        \'*\') value="${value#\'}"; value="${value%\'}" ;;
        *" #"*) value="${value%% #*}"; value="${value%"${value##*[![:space:]]}"}" ;;
      esac
    fi
    case "$key" in
      LLAMA_HOST) LLAMA_HOST="$value" ;;
      LLAMA_PORT) LLAMA_PORT="$value" ;;
    esac
  done < "$FLAGS_FILE"
}

if [ -f "$FLAGS_FILE" ]; then
  load_flags_file
fi

if ! [[ "$LLAMA_PORT" =~ ^[0-9]{1,5}$ ]] || (( 10#$LLAMA_PORT < 1 || 10#$LLAMA_PORT > 65535 )); then
  LLAMA_PORT=8081
fi
if ! [[ "$LLAMA_HOST" =~ ^[A-Za-z0-9_.:%-]+$ ]]; then
  LLAMA_HOST=127.0.0.1
fi
URL_HOST="$LLAMA_HOST"
case "$URL_HOST" in
  *:*) URL_HOST="[$URL_HOST]" ;;
esac
ENDPOINT="${OVERPULSE_AI_URL:-http://${URL_HOST}:${LLAMA_PORT}/v1/chat/completions}"

CMD="${1:-status}"
ROLE="${2:-optimizer}"
shift 2 || true
PROMPT="${*:-}"

guard_active() {
  [ -f "$LOCK_FILE" ] || [ -f "$HOME/overpulse-check/overpulse.lock" ] || [ -f "$HOME/overpulse.lock" ]
}

guard_reason() {
  if [ -f "$LOCK_FILE" ]; then
    tr -d '[:space:]' < "$LOCK_FILE"
  else
    printf 'overpulse.lock'
  fi
}

if [ "$CMD" = "guard" ]; then
  if guard_active; then
    printf 'BUSY:%s\n' "$(guard_reason)"
  else
    printf 'CLEAR\n'
  fi
  exit 0
fi

if [ "$CMD" = "ask" ]; then
  if guard_active; then
    echo "[PAUSED] workload guard active"
    exit 0
  fi
  [ -n "$PROMPT" ] || { echo "Usage: overpulse-ai-fast ask <role> <prompt>"; exit 1; }

  PAYLOAD="$(OVERPULSE_ROLE="$ROLE" OVERPULSE_PROMPT="$PROMPT" OVERPULSE_ROLES_FILE="$ROLES_FILE" python3 - <<'PY'
import json, os
from pathlib import Path

role_id = os.environ["OVERPULSE_ROLE"]
prompt = os.environ["OVERPULSE_PROMPT"]
roles_path = Path(os.environ["OVERPULSE_ROLES_FILE"])

sys_msg = f"You are the {role_id} background worker. Be concise."
if roles_path.exists():
    try:
        data = json.loads(roles_path.read_text())
        for r in data.get("roles", []):
            if r.get("id") == role_id:
                if r.get("enabled") is False:
                    raise SystemExit(2)
                sys_msg = f"{r.get('name', role_id)}: {r.get('description', '')}".strip()
                break
    except SystemExit:
        raise
    except Exception:
        pass

print(json.dumps({
    "model": "local",
    "temperature": 0.2,
    "max_tokens": 256,
    "stream": False,
    "messages": [
        {"role": "system", "content": sys_msg},
        {"role": "user", "content": prompt},
    ],
}))
PY
)" || {
    rc=$?
    if [ "$rc" -eq 2 ]; then
      echo "[SKIPPED] role '$ROLE' disabled"
      exit 0
    fi
    exit "$rc"
  }

  curl -sfN --http1.1 --connect-timeout 1 --max-time 25 \
    -H "Content-Type: application/json" \
    -H "Connection: keep-alive" \
    -d "$PAYLOAD" \
    "$ENDPOINT"
  exit 0
fi

echo "Usage: overpulse-ai-fast guard | ask <role> <prompt>"
exit 1
AIFAST_EOF
chmod +x "$BIN_DIR/overpulse-ai-fast"
bash -n "$BIN_DIR/overpulse-ai-fast"
cp "$BIN_DIR/overpulse-ai-fast" "$STAGE_BIN/overpulse-ai-fast"
chmod 755 "$STAGE_BIN/overpulse-ai-fast"

cat <<'AISLOT_EOF' > "$BIN_DIR/overpulse-ai-slot"
#!/usr/bin/env bash
set -euo pipefail

AICORE_DIR="$HOME/.local/share/aicore"
CFG_DIR="$HOME/.config/overpulse"
SLOTS_FILE="${OVERPULSE_SLOTS_JSON:-$AICORE_DIR/slots.json}"
if [ ! -f "$SLOTS_FILE" ]; then
  STAGE_ROOT="${OVERPULSE_STAGE_ROOT:-$HOME/overpulse-os-stage}"
  if [ -f "$STAGE_ROOT/system/etc/overpulse/aicore/slots.json" ]; then
    SLOTS_FILE="$STAGE_ROOT/system/etc/overpulse/aicore/slots.json"
  elif [ -f "/system/etc/overpulse/aicore/slots.json" ]; then
    SLOTS_FILE="/system/etc/overpulse/aicore/slots.json"
  fi
fi
LOCK_AI_FILE="$CFG_DIR/lockscreen-assistant.json"

usage() {
  cat <<'EOF'
Usage: overpulse-ai-slot {status|list|current|show <slot>|use <slot>|set <slot>}
  status       Show the active AI slot and endpoint.
  list         List all model slots.
  current      Print the active slot id.
  show <slot>  Show one slot.
  use <slot>   Switch the active slot (alias: set).
EOF
}

CMD="${1:-status}"
ARG="${2:-}"

case "$CMD" in
  -h|--help|help)
    usage
    exit 0
    ;;
esac

python3 - "$SLOTS_FILE" "$LOCK_AI_FILE" "$CMD" "$ARG" <<'PY'
import json
import os
import sys
import tempfile
from pathlib import Path

slots_path = Path(sys.argv[1])
lock_path = Path(sys.argv[2])
cmd = sys.argv[3]
arg = sys.argv[4]


def atomic_write_json(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=".tmp_", suffix=".json")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(data, handle, indent=2)
            handle.write("\n")
        os.replace(tmp, path)
    except Exception:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise


def load_slots():
    if not slots_path.exists():
        raise SystemExit(f"ERROR: slots file not found: {slots_path}")
    try:
        data = json.loads(slots_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        raise SystemExit(f"ERROR: cannot read slots file: {error}")
    if not isinstance(data, dict) or not isinstance(data.get("slots"), dict) or not data["slots"]:
        raise SystemExit("ERROR: slots file has no slots")
    active = data.get("active_slot")
    if active not in data["slots"]:
        active = next(iter(data["slots"]))
        data["active_slot"] = active
    return data


def slot_line(slot_id, info, active):
    mark = "*" if slot_id == active else " "
    label = info.get("label", slot_id) if isinstance(info, dict) else str(info)
    model = (info.get("model_file") or info.get("model") or info.get("env_key") or "?") if isinstance(info, dict) else "?"
    return f"{mark} {slot_id}: {label} [{model}]"


data = load_slots()
slots = data["slots"]
active = data["active_slot"]

if cmd in ("status", "list"):
    print(f"Endpoint: {data.get('endpoint', 'http://127.0.0.1:8081/v1')}")
    print(f"Active slot: {active}")
    for slot_id, info in slots.items():
        print(slot_line(slot_id, info, active))
    raise SystemExit(0)

if cmd == "current":
    print(active)
    raise SystemExit(0)

if cmd == "show":
    if not arg:
        raise SystemExit("ERROR: show needs a slot id")
    if arg not in slots:
        raise SystemExit(f"ERROR: unknown slot: {arg}")
    info = slots[arg] if isinstance(slots[arg], dict) else {}
    print(f"slot: {arg}")
    print(f"label: {info.get('label', arg)}")
    print(f"model_file: {info.get('model_file', info.get('model', '?'))}")
    print(f"provider: {info.get('provider', 'local')}")
    print(f"endpoint: {info.get('endpoint', data.get('endpoint', '?'))}")
    print(f"ctx_size: {info.get('ctx_size', '?')}")
    print(f"threads: {info.get('threads', '?')}")
    print(f"active: {'yes' if arg == active else 'no'}")
    raise SystemExit(0)

if cmd in ("use", "set"):
    if not arg:
        raise SystemExit("ERROR: use needs a slot id")
    if arg not in slots:
        raise SystemExit(f"ERROR: unknown slot: {arg} (available: {', '.join(slots)})")
    data["active_slot"] = arg
    atomic_write_json(slots_path, data)
    if lock_path.exists():
        try:
            lock_data = json.loads(lock_path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            lock_data = None
        if isinstance(lock_data, dict):
            lock_data["slot"] = arg
            atomic_write_json(lock_path, lock_data)
    info = slots[arg] if isinstance(slots[arg], dict) else {}
    print(f"active_slot={arg}")
    print(f"Active slot: {arg} ({info.get('label', arg)})")
    raise SystemExit(0)

raise SystemExit(f"ERROR: unknown command: {cmd}")
PY
AISLOT_EOF
chmod +x "$BIN_DIR/overpulse-ai-slot"
bash -n "$BIN_DIR/overpulse-ai-slot"
cp "$BIN_DIR/overpulse-ai-slot" "$STAGE_BIN/overpulse-ai-slot"
chmod 755 "$STAGE_BIN/overpulse-ai-slot"

cat <<'MOODDRAWER_EOF' > "$BIN_DIR/overpulse-mood-drawer"
#!/usr/bin/env bash
set -euo pipefail

LOCK_JSON="${OVERPULSE_MOOD_JSON:-$HOME/.config/overpulse/mood-lockscreen.json}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODULE_DIR=""

for candidate in \
  "${OVERPULSE_MOOD_MODULE:-}" \
  "$HERE" \
  "$HERE/hub-ui" \
  "$HERE/../hub-ui" \
  "$HOME/overpulse-worker/hub-ui" \
  "/opt/overpulse-os/hub-ui"; do
  [ -n "$candidate" ] || continue
  if [ -f "$candidate/mood_state.py" ]; then
    MODULE_DIR="$candidate"
    break
  fi
  if [ -f "$candidate" ]; then
    MODULE_DIR="$(dirname "$candidate")"
    break
  fi
done

if [ -z "$MODULE_DIR" ]; then
  echo "overpulse-mood-drawer: mood_state.py not found" >&2
  exit 1
fi

export PYTHONPATH="$MODULE_DIR${PYTHONPATH:+:$PYTHONPATH}"
exec python3 - "$LOCK_JSON" "$@" <<'PY'
import sys
import mood_state

raise SystemExit(mood_state.cli_main(sys.argv[2:], default_path=sys.argv[1]))
PY
MOODDRAWER_EOF
chmod +x "$BIN_DIR/overpulse-mood-drawer"
bash -n "$BIN_DIR/overpulse-mood-drawer"
cp "$BIN_DIR/overpulse-mood-drawer" "$STAGE_BIN/overpulse-mood-drawer"
chmod 755 "$STAGE_BIN/overpulse-mood-drawer"

cat <<'NAVCIRCLE_EOF' > "$BIN_DIR/overpulse-nav-circle"
#!/usr/bin/env bash
set -euo pipefail

NAV_JSON="${OVERPULSE_NAV_JSON:-$HOME/.config/overpulse/nav-circle.json}"
LOCK_FILE="${OVERPULSE_WORKLOAD_LOCK:-$HOME/.local/state/aicore/active_workload}"
CMD="${1:-status}"
ARG="${2:-}"

python3 - "$NAV_JSON" "$LOCK_FILE" "$CMD" "$ARG" <<'PY'
import copy
import json
import os
import sys
import tempfile
from pathlib import Path

path = Path(sys.argv[1])
lock_path = Path(sys.argv[2])
cmd = sys.argv[3]
arg = sys.argv[4]

VALID_MODES = ("auto", "gaming", "relax", "entertainment")
DEFAULT_ROWS = [
    {"id": "display", "glyph": "◐", "label": "Display", "sub": "Brightness, eye comfort, colour, font size"},
    {"id": "sound", "glyph": "♪", "label": "Sound", "sub": "Volume, vibration, Do Not Disturb"},
    {"id": "gestures", "glyph": "⇆", "label": "Gestures", "sub": "Navigation, quick actions, motion"},
    {"id": "privacy", "glyph": "◈", "label": "Privacy", "sub": "Permissions, account activity, data & privacy"},
    {"id": "system", "glyph": "⚙", "label": "System", "sub": "Languages, time, backup, updates"},
]
DEFAULT_GESTURES = {
    "tap": "home_or_hub",
    "swipe_left": "back",
    "swipe_right": "drawer_toggle",
    "long_press": "ai_assist_local",
}
RUNTIME_KEYS = ("workload_busy", "effective_blur", "guard_state")


def normalize(raw):
    data = copy.deepcopy(raw) if isinstance(raw, dict) else {}
    for key in RUNTIME_KEYS:
        data.pop(key, None)
    data["schema"] = "overpulse-nav-circle-v1"
    data["enabled"] = bool(data.get("enabled", True))
    mode = data.get("mode", "auto")
    data["mode"] = mode if mode in VALID_MODES else "auto"
    data["bottom_scrim"] = bool(data.get("bottom_scrim", True))
    data["blur_when_idle"] = bool(data.get("blur_when_idle", True))
    data["ai_endpoint"] = "http://127.0.0.1:8081/v1"
    gestures = data.get("gestures")
    gestures = gestures if isinstance(gestures, dict) else {}
    data["gestures"] = {
        "tap": str(gestures.get("tap", DEFAULT_GESTURES["tap"]))[:160],
        "swipe_left": str(gestures.get("swipe_left", DEFAULT_GESTURES["swipe_left"]))[:160],
        "swipe_right": str(gestures.get("swipe_right", DEFAULT_GESTURES["swipe_right"]))[:160],
        "long_press": str(gestures.get("long_press", DEFAULT_GESTURES["long_press"]))[:160],
    }
    rows = data.get("rows")
    if not isinstance(rows, list) or not rows:
        data["rows"] = copy.deepcopy(DEFAULT_ROWS)
    else:
        data["rows"] = copy.deepcopy(rows[:12])
    return data


def atomic_write(dest, payload):
    dest.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=dest.parent, prefix=".tmp_", suffix=".json")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(payload, handle, indent=2)
            handle.write("\n")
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

data = normalize(existing)
mutated = (not path.exists()) or (existing != data)
if mutated:
    atomic_write(path, data)


def runtime_view(base):
    busy = lock_path.exists()
    view = copy.deepcopy(base)
    view["workload_busy"] = busy
    view["effective_blur"] = bool(base["blur_when_idle"] and not busy and base["mode"] == "auto")
    return view


if cmd == "status":
    print("enabled" if data["enabled"] else "disabled")
elif cmd == "json":
    print(json.dumps(runtime_view(data)))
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
        raise SystemExit(f"mode must be one of: {', '.join(VALID_MODES)}")
    data["mode"] = arg
    atomic_write(path, data)
    print(arg)
else:
    raise SystemExit("Usage: overpulse-nav-circle status|json|enable|disable|toggle|mode <auto|gaming|relax|entertainment>")
PY
NAVCIRCLE_EOF
chmod +x "$BIN_DIR/overpulse-nav-circle"
bash -n "$BIN_DIR/overpulse-nav-circle"
cp "$BIN_DIR/overpulse-nav-circle" "$STAGE_BIN/overpulse-nav-circle"
chmod 755 "$STAGE_BIN/overpulse-nav-circle"

cat <<'ULTRON_EOF' > "$BIN_DIR/overpulse-ultron"
#!/usr/bin/env bash
set -euo pipefail

CMD_JSON="${OVERPULSE_CMD_JSON:-${OVERPULSE_CFG_DIR:-$HOME/.config/overpulse}/command-center.json}"
LOCK_FILE="${OVERPULSE_WORKLOAD_LOCK:-${OVERPULSE_STATE_DIR:-$HOME/.local/state/aicore}/active_workload}"
OP="${1:-status}"

python3 - "$CMD_JSON" "$LOCK_FILE" "$OP" <<'PY'
import copy
import json
import os
import sys
import tempfile
from pathlib import Path

path = Path(sys.argv[1])
lock_path = Path(sys.argv[2])
op = sys.argv[3].strip().lower()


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
ULTRON_EOF
chmod +x "$BIN_DIR/overpulse-ultron"
bash -n "$BIN_DIR/overpulse-ultron"
cp "$BIN_DIR/overpulse-ultron" "$STAGE_BIN/overpulse-ultron"
chmod 755 "$STAGE_BIN/overpulse-ultron"

cat <<'MOODDRAWERHTMLEOF' > "$CFG_DIR/lockscreen-mood-drawer.html"
<div class="lock-shell" data-drawer-state="docked">
  <form class="lock-auth" onsubmit="return false;">
    <h2>Overpulse Lock</h2>
    <input id="lock-pin" type="password" placeholder="PIN or Password" autocomplete="current-password" />
    <button type="submit">Unlock</button>
  </form>

  <button id="mood-tab" class="mood-tab" type="button" aria-label="Open mood widget">Mood</button>

  <aside id="mood-drawer" class="mood-drawer is-docked" aria-label="Mood telemetry">
    <div class="mood-head">
      <div><span class="mood-label">Mood</span><strong id="mood-score">57</strong></div>
      <button id="mood-dismiss" type="button">Hide</button>
    </div>
    <svg id="mood-spark" viewBox="0 0 200 44" width="100%" height="44" aria-hidden="true"></svg>
    <div id="mood-moments"></div>
  </aside>
</div>

<style>
  .lock-shell { position: relative; min-height: 100vh; overflow: hidden; }
  .mood-tab {
    position: fixed; right: 0; top: 38%; z-index: 20;
    padding: 12px 8px; border-radius: 14px 0 0 14px; border: 0;
    background: linear-gradient(135deg, #e879f9, #818cf8); color: #fff;
    font: inherit; font-size: 0.72rem; font-weight: 800; cursor: pointer;
  }
  .lock-shell[data-drawer-state="open"] .mood-tab { display: none; }
  .mood-drawer {
    position: fixed; top: 10%; right: 12px; width: min(340px, 88vw); z-index: 30;
    border-radius: 24px; padding: 16px; touch-action: pan-y;
    transition: transform 220ms cubic-bezier(0.22, 1, 0.36, 1);
    background: linear-gradient(150deg, rgba(255, 255, 255, 0.16), rgba(20, 16, 48, 0.72));
    border: 1px solid rgba(255, 255, 255, 0.24); color: #f8f7ff;
    backdrop-filter: blur(22px); box-shadow: 0 24px 70px rgba(0, 0, 0, 0.45);
  }
  .mood-drawer.is-docked { transform: translateX(calc(100% + 28px)); }
  .mood-drawer.is-dragging { transition: none; }
  .mood-head { display: flex; justify-content: space-between; align-items: center; gap: 10px; margin-bottom: 8px; }
  .mood-head strong { display: block; font-size: 1.6rem; line-height: 1; }
  .mood-label { font-size: 0.64rem; text-transform: uppercase; letter-spacing: 0.12em; opacity: 0.7; }
  .mood-head button {
    min-height: 36px; border-radius: 999px; border: 1px solid rgba(255, 255, 255, 0.22);
    background: rgba(255, 255, 255, 0.1); color: #f8f7ff; font: inherit;
    font-size: 0.72rem; font-weight: 700; cursor: pointer; padding: 0 12px;
  }
  .mood-spark-line { fill: none; stroke: #f0abfc; stroke-width: 2.4; stroke-linecap: round; stroke-linejoin: round; filter: drop-shadow(0 0 6px rgba(232, 121, 249, 0.6)); }
  .mood-spark-fill { fill: rgba(232, 121, 249, 0.16); }
  .moment-row { display: flex; justify-content: space-between; gap: 8px; margin-top: 8px; padding: 8px 10px; border-radius: 12px; background: rgba(8, 8, 24, 0.35); border: 1px solid rgba(255, 255, 255, 0.12); font-size: 0.74rem; }
  .moment-row span:last-child { opacity: 0.72; white-space: nowrap; }
</style>

<script>
(function () {
  const shell = document.querySelector('.lock-shell');
  const drawer = document.getElementById('mood-drawer');
  const tab = document.getElementById('mood-tab');
  const dismiss = document.getElementById('mood-dismiss');
  const score = document.getElementById('mood-score');
  const spark = document.getElementById('mood-spark');
  const moments = document.getElementById('mood-moments');
  const SVG_NS = 'http://www.w3.org/2000/svg';
  let state = { drawer: { state: 'docked' } };
  let dragStart = null;

  function applyDrawer(open) {
    drawer.classList.toggle('is-docked', !open);
    drawer.classList.remove('is-dragging');
    drawer.style.transform = '';
    shell.dataset.drawerState = open ? 'open' : 'docked';
  }

  function renderSpark(wave) {
    while (spark.firstChild) spark.removeChild(spark.firstChild);
    const vals = Array.isArray(wave) && wave.length ? wave.slice(-20) : [50];
    const step = vals.length > 1 ? 200 / (vals.length - 1) : 200;
    const pts = vals.map((v, i) => [i * step, 40 - (Math.max(0, Math.min(100, Number(v) || 0)) / 100) * 34]);
    const line = document.createElementNS(SVG_NS, 'polyline');
    line.setAttribute('class', 'mood-spark-line');
    line.setAttribute('points', pts.map(([x, y]) => `${x.toFixed(1)},${y.toFixed(1)}`).join(' '));
    spark.appendChild(line);
    const area = document.createElementNS(SVG_NS, 'polygon');
    area.setAttribute('class', 'mood-spark-fill');
    area.setAttribute('points', `0,44 ${pts.map(([x, y]) => `${x.toFixed(1)},${y.toFixed(1)}`).join(' ')} 200,44`);
    spark.insertBefore(area, line);
  }

  function renderMoments(list) {
    while (moments.firstChild) moments.removeChild(moments.firstChild);
    (Array.isArray(list) ? list.slice(0, 3) : []).forEach((m) => {
      const row = document.createElement('div');
      row.className = 'moment-row';
      const left = document.createElement('span');
      const right = document.createElement('span');
      if (m && typeof m === 'object') {
        left.textContent = String(m.label ?? m.name ?? 'Moment');
        right.textContent = String(m.value ?? m.mood ?? '');
      } else {
        left.textContent = String(m ?? '');
        right.textContent = '';
      }
      row.appendChild(left);
      row.appendChild(right);
      moments.appendChild(row);
    });
  }

  function render() {
    score.textContent = String(state.mood ?? 57);
    renderSpark(state.wave);
    renderMoments(state.moments);
    applyDrawer(Boolean(state.drawer && state.drawer.state === 'open'));
  }

  async function save(action) {
    try {
      const r = await fetch('/api/mood-lockscreen', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ action })
      });
      if (r.ok) {
        const d = await r.json();
        if (d && d.mood !== undefined) state = d;
      }
    } catch (_) {}
    render();
  }

  function setOpen(open) {
    save(open ? 'open' : 'dock');
  }

  tab.addEventListener('click', () => setOpen(true));
  dismiss.addEventListener('click', () => setOpen(false));
  drawer.addEventListener('pointerdown', (e) => {
    if (e.target.closest('button, input, a, select, textarea')) return;
    dragStart = { x: e.clientX, y: e.clientY };
    drawer.classList.add('is-dragging');
    if (drawer.setPointerCapture) drawer.setPointerCapture(e.pointerId);
  });
  drawer.addEventListener('pointermove', (e) => {
    if (!dragStart) return;
    const dx = e.clientX - dragStart.x;
    if (Math.abs(dx) > 8) drawer.style.transform = `translateX(${Math.max(0, dx)}px)`;
  });
  drawer.addEventListener('pointerup', (e) => {
    if (!dragStart) return;
    const dx = e.clientX - dragStart.x;
    dragStart = null;
    drawer.classList.remove('is-dragging');
    drawer.style.transform = '';
    if (dx > 60) setOpen(false);
  });
  drawer.addEventListener('pointercancel', () => {
    dragStart = null;
    drawer.classList.remove('is-dragging');
    drawer.style.transform = '';
  });

  fetch('/api/mood-lockscreen')
    .then((r) => (r.ok ? r.json() : null))
    .then((d) => { if (d) { state = d; render(); } })
    .catch(() => render());
  render();
})();
</script>
MOODDRAWERHTMLEOF

cat <<'NAVCIRCLEHTMLEOF' > "$CFG_DIR/nav-circle-overlay.html"
<meta charset="utf-8" />
<section class="nav-circle-shell" id="nav-circle-shell" data-mode="auto" data-blur="on" data-enabled="true" data-open="false" aria-label="Navigation Circle">
  <div id="nav-rows" class="nav-rows" aria-label="Quick settings" hidden></div>
  <div class="nav-scrim" id="nav-scrim" aria-hidden="true"></div>
  <div class="nav-status" id="nav-status" role="status" aria-live="polite"></div>
  <div class="nav-ai-sheet hidden" id="nav-ai-sheet" role="dialog" aria-modal="false" aria-labelledby="nav-ai-title">
    <div class="nav-ai-head">
      <div>
        <strong id="nav-ai-title">Local AI Assistant</strong>
        <span class="nav-ai-endpoint">127.0.0.1:8081</span>
      </div>
      <button id="nav-ai-close" class="nav-ai-close" type="button" aria-label="Close local AI assistant">Close</button>
    </div>
    <div class="nav-ai-reply" id="nav-ai-reply">Local AI at 127.0.0.1:8081. Ask a short question.</div>
    <form class="nav-ai-form" id="nav-ai-form">
      <input id="nav-ai-prompt" type="text" placeholder="Ask the local assistant..." maxlength="2000" autocomplete="off" />
      <button type="submit" id="nav-ai-send">Send</button>
    </form>
  </div>
  <div class="nav-dock">
    <button id="nav-circle-btn" class="nav-circle" type="button" aria-label="Navigation Circle" aria-haspopup="true" aria-expanded="false"></button>
    <span class="nav-label">Navigation Circle</span>
  </div>
</section>

<style>
  .nav-circle-shell {
    position: fixed;
    inset: 0;
    z-index: 110;
    pointer-events: none;
    color: #161b22;
    font-family: system-ui, -apple-system, sans-serif;
  }
  .nav-circle-shell[data-enabled="false"] .nav-rows,
  .nav-circle-shell[data-enabled="false"] .nav-dock,
  .nav-circle-shell[data-enabled="false"] .nav-scrim {
    display: none;
  }
  .nav-rows {
    position: absolute;
    left: 50%;
    top: max(64px, 9vh);
    transform: translateX(-50%);
    width: min(430px, calc(100vw - 24px));
    max-height: min(66vh, 540px);
    overflow-y: auto;
    display: grid;
    gap: 10px;
    padding: 12px;
    border-radius: 28px;
    pointer-events: auto;
    background: rgba(238, 241, 245, 0.88);
    border: 1px solid rgba(255, 255, 255, 0.72);
    box-shadow: 0 22px 60px rgba(4, 8, 20, 0.42);
    backdrop-filter: blur(22px);
    -webkit-backdrop-filter: blur(22px);
    color: #161b22;
  }
  .nav-rows[hidden] { display: none; }
  .nav-circle-shell[data-blur="off"] .nav-rows {
    backdrop-filter: none;
    -webkit-backdrop-filter: none;
    background: #eef1f5;
  }
  .nav-row {
    display: flex;
    align-items: center;
    gap: 12px;
    width: 100%;
    padding: 12px 14px;
    border-radius: 18px;
    border: 1px solid rgba(21, 28, 40, 0.08);
    background: rgba(255, 255, 255, 0.82);
    backdrop-filter: blur(16px);
    -webkit-backdrop-filter: blur(16px);
    color: #161b22;
    font: inherit;
    text-align: left;
    cursor: pointer;
    box-shadow: 0 6px 16px rgba(20, 30, 55, 0.08);
  }
  .nav-circle-shell[data-blur="off"] .nav-row {
    backdrop-filter: none;
    -webkit-backdrop-filter: none;
    background: #f7f9fc;
  }
  .nav-row-glyph {
    width: 36px;
    height: 36px;
    flex: 0 0 36px;
    border-radius: 12px;
    display: grid;
    place-items: center;
    font-size: 1rem;
    color: #0e7490;
    background: rgba(56, 242, 255, 0.18);
    border: 1px solid rgba(56, 242, 255, 0.38);
  }
  .nav-row-text { display: grid; gap: 2px; flex: 1; min-width: 0; }
  .nav-row-label { font-size: 0.86rem; font-weight: 700; }
  .nav-row-sub { font-size: 0.68rem; color: rgba(21, 28, 40, 0.68); line-height: 1.25; overflow-wrap: anywhere; }
  .nav-row-chevron { font-size: 1.25rem; line-height: 1; color: rgba(21, 28, 40, 0.45); flex-shrink: 0; }
  .nav-scrim {
    position: fixed;
    inset: auto 0 0 0;
    height: 230px;
    pointer-events: none;
    background: linear-gradient(to bottom, rgba(10, 15, 24, 0), rgba(8, 12, 20, 0.92));
  }
  .nav-scrim[hidden] { display: none; }
  .nav-dock {
    position: fixed;
    left: 0;
    right: 0;
    bottom: max(20px, env(safe-area-inset-bottom, 20px));
    display: flex;
    flex-direction: column;
    align-items: center;
    gap: 8px;
    z-index: 25;
    pointer-events: none;
  }
  .nav-circle {
    pointer-events: auto;
    width: 68px;
    height: 68px;
    border-radius: 999px;
    border: 2px solid rgba(173, 232, 255, 0.9);
    background: radial-gradient(circle at 50% 50%, rgba(12, 20, 34, 0.34), rgba(125, 211, 252, 0.3));
    box-shadow: 0 0 24px rgba(125, 211, 252, 0.65), inset 0 0 14px rgba(125, 211, 252, 0.35);
    touch-action: none;
    cursor: pointer;
    appearance: none;
    -webkit-appearance: none;
  }
  .nav-label {
    color: #d6dde6;
    font-size: 12px;
    letter-spacing: 0.02em;
    white-space: nowrap;
    pointer-events: none;
    text-shadow: 0 1px 8px rgba(0, 0, 0, 0.55);
  }
  .nav-status {
    position: fixed;
    left: 50%;
    transform: translateX(-50%);
    bottom: calc(max(20px, env(safe-area-inset-bottom, 20px)) + 106px);
    max-width: calc(100vw - 24px);
    padding: 7px 12px;
    border-radius: 999px;
    background: rgba(8, 12, 24, 0.82);
    border: 1px solid rgba(125, 211, 252, 0.35);
    color: #e6f4ff;
    font-size: 0.72rem;
    pointer-events: none;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .nav-status:empty { display: none; }
  .nav-ai-sheet {
    position: fixed;
    left: 50%;
    bottom: calc(max(20px, env(safe-area-inset-bottom, 20px)) + 108px);
    transform: translateX(-50%);
    width: min(400px, calc(100vw - 24px));
    max-height: 56vh;
    overflow-y: auto;
    z-index: 26;
    pointer-events: auto;
    display: grid;
    gap: 8px;
    padding: 14px;
    border-radius: 22px;
    color: #f4f7fb;
    background: linear-gradient(150deg, rgba(16, 22, 38, 0.96), rgba(8, 12, 24, 0.94));
    border: 1px solid rgba(125, 211, 252, 0.4);
    box-shadow: 0 24px 60px rgba(0, 0, 0, 0.5);
  }
  .nav-ai-sheet.hidden { display: none; }
  .nav-ai-head { display: flex; justify-content: space-between; align-items: center; gap: 10px; }
  .nav-ai-head strong { display: block; font-size: 0.86rem; }
  .nav-ai-endpoint { font-size: 0.68rem; color: #93c5fd; }
  .nav-ai-close {
    min-height: 34px;
    border-radius: 999px;
    border: 1px solid rgba(255, 255, 255, 0.22);
    background: rgba(255, 255, 255, 0.1);
    color: #f4f7fb;
    font: inherit;
    font-size: 0.72rem;
    font-weight: 700;
    cursor: pointer;
    padding: 0 12px;
  }
  .nav-ai-reply {
    padding: 9px 11px;
    border-radius: 14px;
    background: rgba(8, 8, 24, 0.45);
    border: 1px solid rgba(255, 255, 255, 0.14);
    font-size: 0.78rem;
    line-height: 1.4;
    overflow-wrap: anywhere;
  }
  .nav-ai-form { display: flex; gap: 8px; }
  .nav-ai-form input {
    flex: 1;
    min-width: 0;
    min-height: 42px;
    border-radius: 14px;
    border: 1px solid rgba(255, 255, 255, 0.22);
    background: rgba(8, 8, 24, 0.5);
    color: #f4f7fb;
    padding: 8px 10px;
    font: inherit;
    font-size: 0.82rem;
  }
  .nav-ai-form button {
    min-height: 42px;
    border: 0;
    border-radius: 14px;
    padding: 0 14px;
    background: linear-gradient(135deg, #38f2ff, #60a5fa);
    color: #06121c;
    font: inherit;
    font-weight: 800;
    cursor: pointer;
  }
  @media (max-width: 520px) {
    .nav-rows { top: 56px; width: calc(100vw - 16px); padding: 8px; gap: 8px; border-radius: 22px; max-height: 62vh; }
    .nav-row { padding: 10px 11px; gap: 10px; border-radius: 15px; }
    .nav-row-glyph { width: 32px; height: 32px; flex-basis: 32px; font-size: 0.9rem; }
    .nav-row-label { font-size: 0.8rem; }
    .nav-row-sub { font-size: 0.62rem; }
    .nav-circle { width: 62px; height: 62px; }
    .nav-label { font-size: 11px; }
    .nav-ai-sheet { width: calc(100vw - 20px); padding: 12px; }
  }
  @media (max-width: 350px) {
    .nav-circle { width: 56px; height: 56px; }
    .nav-dock { bottom: 14px; }
    .nav-row { gap: 8px; padding: 9px 10px; }
    .nav-row-glyph { width: 28px; height: 28px; flex-basis: 28px; font-size: 0.82rem; }
    .nav-row-sub { font-size: 0.6rem; }
  }
</style>

<script>
(function () {
  const FALLBACK = {
    schema: "overpulse-nav-circle-v1",
    enabled: true,
    mode: "auto",
    bottom_scrim: true,
    blur_when_idle: true,
    ai_endpoint: "127.0.0.1:8081/v1",
    gestures: { tap: "home_or_hub", swipe_left: "back", swipe_right: "drawer_toggle", long_press: "ai_assist_local" },
    rows: [
      { id: "display", glyph: "◐", label: "Display", sub: "Brightness, eye comfort, colour, font size" },
      { id: "sound", glyph: "♪", label: "Sound", sub: "Volume, vibration, Do Not Disturb" },
      { id: "gestures", glyph: "⇆", label: "Gestures", sub: "Navigation, quick actions, motion" },
      { id: "privacy", glyph: "◈", label: "Privacy", sub: "Permissions, account activity, data & privacy" },
      { id: "system", glyph: "⚙", label: "System", sub: "Languages, time, backup, updates" }
    ],
    workload_busy: false,
    guard_state: "CLEAR"
  };

  const shell = document.getElementById("nav-circle-shell");
  const rowsEl = document.getElementById("nav-rows");
  const scrim = document.getElementById("nav-scrim");
  const statusEl = document.getElementById("nav-status");
  const circle = document.getElementById("nav-circle-btn");
  const aiSheet = document.getElementById("nav-ai-sheet");
  const aiReply = document.getElementById("nav-ai-reply");
  const aiPrompt = document.getElementById("nav-ai-prompt");
  const aiSend = document.getElementById("nav-ai-send");
  if (!shell || !rowsEl || !circle) return;

  let nav = Object.assign({}, FALLBACK);
  let open = true;
  let aiOpen = false;
  let rowsSig = "";
  let statusTimer = null;

  function lockOpen() {
    const overlay = document.getElementById("lockscreen-overlay");
    if (overlay) return !overlay.classList.contains("hidden");
    return document.body.dataset.locked === "1";
  }

  function busy() {
    return Boolean(nav.workload_busy || nav.guard_state === "BUSY");
  }

  function navBlurOn() {
    return nav.blur_when_idle !== false && !busy() && nav.mode === "auto";
  }

  function setStatus(text) {
    if (statusEl) statusEl.textContent = String(text || "");
    if (statusTimer) clearTimeout(statusTimer);
    if (text) statusTimer = setTimeout(() => { if (statusEl) statusEl.textContent = ""; }, 3200);
  }

  function applyState() {
    const enabled = nav.enabled !== false;
    shell.dataset.enabled = enabled ? "true" : "false";
    shell.dataset.mode = String(nav.mode || "auto");
    shell.dataset.blur = navBlurOn() ? "on" : "off";
    shell.dataset.open = open ? "true" : "false";
    circle.setAttribute("aria-expanded", open ? "true" : "false");
    circle.setAttribute("aria-label", open ? "Close Navigation Circle settings" : "Navigation Circle");
    if (scrim) scrim.hidden = nav.bottom_scrim === false;
    rowsEl.hidden = !(open && enabled);
    if (aiSheet) aiSheet.classList.toggle("hidden", !aiOpen);
  }

  function renderRows() {
    const rows = Array.isArray(nav.rows) && nav.rows.length ? nav.rows : FALLBACK.rows;
    const sig = JSON.stringify(rows);
    if (sig === rowsSig && rowsEl.childNodes.length) return;
    rowsSig = sig;
    rowsEl.replaceChildren();
    rows.forEach((row, index) => {
      const item = row && typeof row === "object" ? row : {};
      const id = String(item.id || "row-" + (index + 1));
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "nav-row";
      btn.dataset.rowId = id;
      const glyph = document.createElement("span");
      glyph.className = "nav-row-glyph";
      glyph.setAttribute("aria-hidden", "true");
      glyph.textContent = String(item.glyph || "•");
      const text = document.createElement("span");
      text.className = "nav-row-text";
      const label = document.createElement("strong");
      label.className = "nav-row-label";
      label.textContent = String(item.label || id);
      const sub = document.createElement("span");
      sub.className = "nav-row-sub";
      sub.textContent = String(item.sub || "");
      text.appendChild(label);
      text.appendChild(sub);
      const chevron = document.createElement("span");
      chevron.className = "nav-row-chevron";
      chevron.setAttribute("aria-hidden", "true");
      chevron.textContent = "›";
      btn.appendChild(glyph);
      btn.appendChild(text);
      btn.appendChild(chevron);
      btn.addEventListener("click", () => rowShortcut(id, label.textContent));
      rowsEl.appendChild(btn);
    });
  }

  function render() {
    applyState();
    renderRows();
  }

  function closeAI() {
    aiOpen = false;
    if (aiSheet) aiSheet.classList.add("hidden");
  }

  function rowShortcut(id, label) {
    if (id === "display") {
      nav.blur_when_idle = !nav.blur_when_idle;
      applyState();
      setStatus("Display: frost blur " + (navBlurOn() ? "on" : "off"));
    } else if (id === "privacy") {
      const shellEl = document.querySelector(".lock-shell");
      if (shellEl) {
        if (!shellEl.hasAttribute("tabindex")) shellEl.setAttribute("tabindex", "-1");
        shellEl.focus({ preventScroll: true });
      }
      setStatus("Privacy: credential unlock");
    } else if (id === "gestures") {
      open = false;
      render();
      setStatus("Gestures: task switcher");
    } else if (id === "sound") {
      open = false;
      render();
      setStatus("Sound: local media controls");
    } else {
      open = false;
      render();
      setStatus((label || "Settings") + " shortcut");
    }
  }

  function tapCircle() {
    open = false;
    closeAI();
    render();
    if (lockOpen()) {
      const shellEl = document.querySelector(".lock-shell");
      if (shellEl) {
        if (!shellEl.hasAttribute("tabindex")) shellEl.setAttribute("tabindex", "-1");
        shellEl.focus({ preventScroll: true });
      }
      setStatus("Lock active • Hub UI focused");
      return;
    }
    window.scrollTo({ top: 0, behavior: "auto" });
    setStatus("Home");
  }

  function swipeUp() {
    open = false;
    closeAI();
    render();
    setStatus("Task switcher • Big Picture");
    try {
      window.dispatchEvent(new CustomEvent("overpulse-nav-big-picture"));
    } catch (_) {}
  }

  function longPress() {
    if (lockOpen()) {
      setStatus("Unlock to use the local AI assistant");
      return;
    }
    open = false;
    aiOpen = true;
    render();
    if (aiReply) {
      aiReply.textContent = busy()
        ? "Paused: workload guard is BUSY. Local AI at 127.0.0.1:8081 is paused. No request sent."
        : "Local AI at 127.0.0.1:8081. Ask a short question.";
    }
    if (!busy() && aiPrompt) aiPrompt.focus();
  }

  async function sendAI() {
    const prompt = aiPrompt ? aiPrompt.value.trim() : "";
    if (!prompt) return;
    if (lockOpen()) {
      if (aiReply) aiReply.textContent = "Unlock first. Locked AI prompts are disabled.";
      return;
    }
    if (busy()) {
      if (aiReply) aiReply.textContent = "Paused: workload guard is BUSY. No request sent.";
      return;
    }
    if (aiPrompt) aiPrompt.value = "";
    if (aiReply) aiReply.textContent = "Contacting local AI at 127.0.0.1:8081...";
    try {
      const r = await fetch("/api/llm/chat", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ prompt, system: "You are the Overpulse Navigation Circle local assistant. Keep replies short and practical." })
      });
      const d = await r.json().catch(() => ({}));
      if (!r.ok || !d.ok) throw new Error(d.error || ("HTTP " + r.status));
      if (aiReply) aiReply.textContent = String(d.reply || "");
    } catch (error) {
      if (aiReply) aiReply.textContent = busy()
        ? "Paused: workload guard is BUSY. No request sent."
        : "Local AI unavailable at 127.0.0.1:8081 (" + (error && error.message ? error.message : "offline") + ").";
    }
  }

  async function syncMoodDock() {
    try {
      const r = await fetch("/api/mood-lockscreen", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ action: "dock" })
      });
      if (r.ok) {
        const d = await r.json();
        if (d && d.mood !== undefined) {
          const drawer = document.getElementById("mood-drawer");
          if (drawer) {
            const isOpen = Boolean(d.drawer && d.drawer.state === "open");
            drawer.classList.toggle("is-docked", !isOpen);
            drawer.classList.remove("is-dragging");
            drawer.style.transform = "";
          }
          const lockShell = document.querySelector(".lock-shell");
          if (lockShell) lockShell.dataset.drawerState = d.drawer && d.drawer.state === "open" ? "open" : "docked";
          document.dispatchEvent(new CustomEvent("overpulse-mood-dock", { detail: d }));
        }
      }
    } catch (_) {}
  }

  function edgeBack() {
    const drawer = document.getElementById("mood-drawer");
    if (drawer && !drawer.classList.contains("is-docked")) {
      syncMoodDock();
      setStatus("Back • mood drawer docked");
      return;
    }
    if (aiOpen) { closeAI(); render(); setStatus("Back"); syncMoodDock(); return; }
    if (open) { open = false; render(); setStatus("Back"); syncMoodDock(); return; }
    syncMoodDock();
    setStatus("Docked");
  }

  circle.addEventListener("contextmenu", (event) => event.preventDefault());
  let press = null;
  let holdTimer = null;
  let longFired = false;
  function clearHold() { if (holdTimer) { clearTimeout(holdTimer); holdTimer = null; } }

  circle.addEventListener("pointerdown", (event) => {
    if (event.pointerType === "mouse" && event.button !== 0) return;
    if (nav.enabled === false) return;
    press = { x: event.clientX, y: event.clientY, id: event.pointerId, long: false };
    longFired = false;
    clearHold();
    try { if (circle.setPointerCapture) circle.setPointerCapture(event.pointerId); } catch (_) {}
    holdTimer = setTimeout(() => {
      if (!press) return;
      longFired = true;
      press.long = true;
      longPress();
    }, 600);
  });

  circle.addEventListener("pointermove", (event) => {
    if (!press || press.long) return;
    if (Math.hypot(event.clientX - press.x, event.clientY - press.y) > 14) clearHold();
  });

  circle.addEventListener("pointerup", (event) => {
    if (!press) return;
    clearHold();
    const dx = event.clientX - press.x;
    const dy = event.clientY - press.y;
    const wasLong = longFired;
    press = null;
    try { if (circle.hasPointerCapture && circle.hasPointerCapture(event.pointerId)) circle.releasePointerCapture(event.pointerId); } catch (_) {}
    if (wasLong) return;
    if (dy >= 38 && Math.abs(dy) > Math.abs(dx)) { open = true; closeAI(); render(); setStatus("Quick settings"); return; }
    if (dy <= -38 && Math.abs(dy) > Math.abs(dx)) { swipeUp(); return; }
    if (Math.abs(dx) >= 38 && Math.abs(dx) > Math.abs(dy)) {
      open = false;
      closeAI();
      render();
      setStatus(dx < 0 ? "Back" : "Docked");
      return;
    }
    if (Math.hypot(dx, dy) < 16) tapCircle();
  });

  circle.addEventListener("pointercancel", () => { clearHold(); press = null; longFired = false; });
  circle.addEventListener("click", (event) => { if (event.detail === 0) tapCircle(); });

  const aiClose = document.getElementById("nav-ai-close");
  if (aiClose) aiClose.addEventListener("click", () => { closeAI(); render(); });
  const aiForm = document.getElementById("nav-ai-form");
  if (aiForm) aiForm.addEventListener("submit", (event) => { event.preventDefault(); sendAI(); });
  if (aiSend) aiSend.addEventListener("click", (event) => { event.preventDefault(); sendAI(); });

  let edge = null;
  window.addEventListener("pointerdown", (event) => {
    if (event.pointerType === "mouse" && event.button !== 0) return;
    const width = window.innerWidth || document.documentElement.clientWidth || 0;
    const side = event.clientX <= 28 ? "left" : (width - event.clientX <= 28 ? "right" : null);
    if (!side) { edge = null; return; }
    const target = event.target;
    if (target && target.closest && target.closest("input, textarea, select")) { edge = null; return; }
    edge = { side, x: event.clientX, y: event.clientY, fired: false };
  }, { passive: true });
  function edgeCheck(event, threshold) {
    if (!edge || edge.fired) return;
    const dx = event.clientX - edge.x;
    const dy = event.clientY - edge.y;
    if (Math.abs(dx) < threshold || Math.abs(dx) < Math.abs(dy) * 1.4) return;
    if ((edge.side === "left" && dx > 0) || (edge.side === "right" && dx < 0)) {
      edge.fired = true;
      edgeBack();
    }
  }
  window.addEventListener("pointermove", (event) => edgeCheck(event, 48), { passive: true });
  window.addEventListener("pointerup", (event) => {
    edgeCheck(event, 60);
    edge = null;
  }, { passive: true });
  window.addEventListener("pointercancel", () => { edge = null; }, { passive: true });

  async function load() {
    try {
      const r = await fetch("/api/nav-circle");
      if (r.ok) {
        const d = await r.json();
        if (d && typeof d === "object") {
          nav = Object.assign({}, FALLBACK, d);
          nav.gestures = Object.assign({}, FALLBACK.gestures, d.gestures || {});
          if (!Array.isArray(nav.rows) || !nav.rows.length) nav.rows = FALLBACK.rows;
        }
      }
    } catch (_) {}
    render();
  }

  load();
  setInterval(load, 6000);
})();
</script>
NAVCIRCLEHTMLEOF

cat <<'PROFILEPACK_EOF' > "$BIN_DIR/overpulse-profile-pack"
#!/usr/bin/env bash
set -euo pipefail

CFG_DIR="$HOME/.config/overpulse"
FILES=("os_modes.json" "keymap-cpugpu-hub.json" "background-ai-roles.json" "first-boot.json" "mood-lockscreen.json" "nav-circle.json" "command-center.json")
CMD="${1:-}"
TARGET="${2:-}"

usage() {
  echo "Usage: overpulse-profile-pack export <output.zip> | import <input.zip>"
  exit 1
}

[ -n "$CMD" ] && [ -n "$TARGET" ] || usage

case "$CMD" in
  export)
    python3 - "$CFG_DIR" "$TARGET" "${FILES[@]}" <<'PY'
import json, sys, zipfile
from pathlib import Path

cfg_dir, out_zip, *files = sys.argv[1:]
cfg_path = Path(cfg_dir)
out_path = Path(out_zip).expanduser()
out_path.parent.mkdir(parents=True, exist_ok=True)

added = []
with zipfile.ZipFile(out_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
    for name in files:
        p = cfg_path / name
        if p.exists():
            json.loads(p.read_text())  # validate before packing
            zf.write(p, arcname=name)
            added.append(name)

print(f"Exported {len(added)} config(s) to {out_path}: {', '.join(added)}")
PY
    ;;
  import)
    python3 - "$CFG_DIR" "$TARGET" "${FILES[@]}" <<'PY'
import json, os, sys, tempfile, zipfile
from pathlib import Path

cfg_dir, in_zip, *allowed = sys.argv[1:]
cfg_path = Path(cfg_dir)
cfg_path.mkdir(parents=True, exist_ok=True)
in_path = Path(in_zip).expanduser()

if not in_path.exists():
    raise SystemExit(f"Pack not found: {in_path}")

def atomic_write(dest: Path, text: str):
    fd, tmp = tempfile.mkstemp(dir=dest.parent, prefix=".tmp_", suffix=".json")
    try:
        with os.fdopen(fd, "w") as f:
            f.write(text)
        os.replace(tmp, dest)
    except Exception:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise

imported = []
with zipfile.ZipFile(in_path, "r") as zf:
    for name in zf.namelist():
        if name not in allowed:
            continue
        raw = zf.read(name).decode("utf-8")
        data = json.loads(raw)
        atomic_write(cfg_path / name, json.dumps(data, indent=2) + "\n")
        imported.append(name)

print(f"Imported {len(imported)} config(s) from {in_path}: {', '.join(imported)}")
PY
    ;;
  *)
    usage
    ;;
esac
PROFILEPACK_EOF
chmod +x "$BIN_DIR/overpulse-profile-pack"
bash -n "$BIN_DIR/overpulse-profile-pack"
cp "$BIN_DIR/overpulse-profile-pack" "$STAGE_BIN/overpulse-profile-pack"
chmod 755 "$STAGE_BIN/overpulse-profile-pack"

cat <<'GAMEHANDOFF_EOF' > "$BIN_DIR/overpulse-game-handoff"
#!/usr/bin/env bash
# Unified Game-Guard Auto-Handoff: save the active mode, switch to gaming with
# the workload guard, then restore the previous mode when the game session ends.
set -euo pipefail

CFG_DIR="$HOME/.config/overpulse"
STATE_DIR="$HOME/.local/state/aicore"
MODES_FILE="$CFG_DIR/os_modes.json"
LOCK_FILE="$STATE_DIR/active_workload"
PREV_MODE_FILE="$STATE_DIR/handoff_prev_mode"

usage() {
  echo "Usage: overpulse-game-handoff {status|start|stop}" >&2
  exit 1
}

read_mode() {
  python3 - "$1" <<'PY'
import json, sys
try:
    data = json.load(open(sys.argv[1], encoding="utf-8"))
    print(data.get("active_mode") or "auto")
except Exception:
    print("auto")
PY
}

set_mode() {
  python3 - "$1" "$2" <<'PY'
import json, os, sys, tempfile
from pathlib import Path

path, mode = Path(sys.argv[1]), sys.argv[2]
if not path.exists():
    raise SystemExit(f"ERROR: modes file not found: {path}")
data = json.loads(path.read_text(encoding="utf-8"))
modes = data.get("modes") if isinstance(data, dict) else None
if not isinstance(modes, dict) or mode not in modes:
    raise SystemExit(f"ERROR: unknown mode: {mode}")
data["active_mode"] = mode
path.parent.mkdir(parents=True, exist_ok=True)
fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=".tmp_", suffix=".json")
try:
    with os.fdopen(fd, "w", encoding="utf-8") as fh:
        json.dump(data, fh, indent=2)
        fh.write("\n")
    json.load(open(tmp, encoding="utf-8"))
    os.replace(tmp, path)
except Exception:
    if os.path.exists(tmp):
        os.unlink(tmp)
    raise
PY
}

cmd="${1:-status}"
case "$cmd" in
  status)
    current="$(read_mode "$MODES_FILE")"
    prev="none"
    if [ -f "$PREV_MODE_FILE" ]; then
      prev="$(cat "$PREV_MODE_FILE" 2>/dev/null || echo none)"
    fi
    echo "guard=$([ -f "$LOCK_FILE" ] && echo BUSY || echo CLEAR)"
    echo "mode=$current"
    echo "previous_mode=$prev"
    echo "modes_file=$MODES_FILE"
    echo "guard_file=$LOCK_FILE"
    ;;
  start)
    mkdir -p "$STATE_DIR"
    current="$(read_mode "$MODES_FILE")"
    if [ ! -f "$LOCK_FILE" ]; then
      printf '%s\n' "$current" > "$PREV_MODE_FILE"
      set_mode "$MODES_FILE" gaming
      : > "$LOCK_FILE"
      echo "[HANDOFF] Game mode active: save=$current -> gaming, guard=BUSY"
    else
      echo "[HANDOFF] Game mode already active, guard=BUSY"
    fi
    ;;
  stop|restore)
    prev=""
    if [ -f "$PREV_MODE_FILE" ]; then
      prev="$(cat "$PREV_MODE_FILE" 2>/dev/null || true)"
    fi
    if [ -n "$prev" ] && [ -f "$MODES_FILE" ]; then
      if set_mode "$MODES_FILE" "$prev" 2>/dev/null; then
        echo "[HANDOFF] Restored mode: $prev"
      else
        echo "[HANDOFF] Previous mode unavailable: $prev" >&2
      fi
    else
      echo "[HANDOFF] No previous mode saved"
    fi
    rm -f "$LOCK_FILE" "$PREV_MODE_FILE"
    echo "[HANDOFF] guard=CLEAR"
    ;;
  -h|--help|help)
    usage
    ;;
  *)
    usage
    ;;
esac
GAMEHANDOFF_EOF
chmod +x "$BIN_DIR/overpulse-game-handoff"
bash -n "$BIN_DIR/overpulse-game-handoff"
cp "$BIN_DIR/overpulse-game-handoff" "$STAGE_BIN/overpulse-game-handoff"
chmod 755 "$STAGE_BIN/overpulse-game-handoff"

cat <<'SNAPSHOT_EOF' > "$BIN_DIR/overpulse-snapshot"
#!/usr/bin/env bash
set -euo pipefail

CFG_DIR="$HOME/.config/overpulse"
SNAP_DIR="$HOME/.local/state/overpulse/snapshots"
mkdir -p "$SNAP_DIR"

CMD="${1:-list}"
ARG="${2:-manual}"

case "$CMD" in
  save)
    ts="$(date +%Y%m%d_%H%M%S)"
    safe_tag="$(echo "$ARG" | tr -cd 'a-zA-Z0-9_-')"
    out="$SNAP_DIR/${ts}_${safe_tag:-manual}.tar.gz"
    tar -czf "$out" -C "$HOME/.config" overpulse 2>/dev/null
    echo "Saved snapshot: $out"
    ;;
  list)
    ls -1t "$SNAP_DIR"/*.tar.gz 2>/dev/null || echo "No snapshots yet."
    ;;
  rollback)
    target="$ARG"
    if [ "$target" = "latest" ] || [ "$target" = "manual" ]; then
      target="$(ls -1t "$SNAP_DIR"/*.tar.gz 2>/dev/null | head -n 1 || true)"
    fi
    [ -n "$target" ] && [ -f "$target" ] || { echo "Snapshot not found."; exit 1; }
    tar -xzf "$target" -C "$HOME/.config"
    echo "Rolled back ~/.config/overpulse from: $target"
    ;;
  *)
    echo "Usage: overpulse-snapshot save [tag] | list | rollback [latest|path]"
    exit 1
    ;;
esac
SNAPSHOT_EOF
chmod +x "$BIN_DIR/overpulse-snapshot"
bash -n "$BIN_DIR/overpulse-snapshot"
cp "$BIN_DIR/overpulse-snapshot" "$STAGE_BIN/overpulse-snapshot"
chmod 755 "$STAGE_BIN/overpulse-snapshot"

cat <<'SELFHEAL_EOF' > "$BIN_DIR/overpulse-self-heal"
#!/usr/bin/env bash
set -euo pipefail

CFG_DIR="$HOME/.config/overpulse"
AICORE_STATE="$HOME/.local/state/aicore"
LOCK_FILE="$AICORE_STATE/active_workload"
SNAP_DIR="$HOME/.local/state/overpulse/snapshots"

echo "=== Overpulse Self-Heal ==="

# 1. Clear stale workload lock older than 12 hours
if [ -f "$LOCK_FILE" ]; then
  if find "$LOCK_FILE" -mmin +720 2>/dev/null | grep -q .; then
    rm -f "$LOCK_FILE"
    echo "[FIXED] Removed stale workload lock (>12h old)."
  else
    echo "[OK] Active workload lock present: $(cat "$LOCK_FILE" 2>/dev/null || echo 'busy')"
  fi
else
  echo "[OK] Workload lock is clear."
fi

# 2. Check llama-server PID file
PID_FILE="$AICORE_STATE/llama.pid"
if [ -f "$PID_FILE" ]; then
  pid="$(cat "$PID_FILE" 2>/dev/null || true)"
  if [ -z "$pid" ] || ! kill -0 "$pid" 2>/dev/null; then
    rm -f "$PID_FILE"
    echo "[FIXED] Cleaned dead llama.pid."
  else
    echo "[OK] llama-server running (PID $pid)."
  fi
fi

# 3. Validate all JSON files in ~/.config/overpulse
broken=0
for jf in "$CFG_DIR"/*.json; do
  [ -f "$jf" ] || continue
  if ! python3 -m json.tool "$jf" >/dev/null 2>&1; then
    echo "[WARN] Invalid JSON: $jf"
    broken=1
  fi
done
if [ "$broken" -eq 0 ]; then
  echo "[OK] All config JSON files are valid."
else
  latest="$(ls -1t "$SNAP_DIR"/*.tar.gz 2>/dev/null | head -n 1 || true)"
  [ -n "$latest" ] && echo "Tip: run 'overpulse-snapshot rollback latest' to restore $latest"
fi

# 4. Check for deprecated llama.cpp 1.0+ flags in local scripts
if grep -rn -- "--defrag-thold" "$HOME/bin" 2>/dev/null | grep -v "overpulse-self-heal"; then
  echo "[WARN] Found removed llama.cpp flag '--defrag-thold' (removed in llama.cpp v1.0.0)."
else
  echo "[OK] No deprecated llama.cpp v1.0.0 flags detected in ~/bin."
fi
SELFHEAL_EOF
chmod +x "$BIN_DIR/overpulse-self-heal"
bash -n "$BIN_DIR/overpulse-self-heal"
cp "$BIN_DIR/overpulse-self-heal" "$STAGE_BIN/overpulse-self-heal"
chmod 755 "$STAGE_BIN/overpulse-self-heal"

cat <<'BENCHLOOP_EOF' > "$BIN_DIR/overpulse-bench-loop"
#!/usr/bin/env bash
set -euo pipefail

OUT="$HOME/.local/state/overpulse/last_bench.json"
mkdir -p "$(dirname "$OUT")"

python3 - "$OUT" <<'PY'
import json, sys, time
from pathlib import Path

t0 = time.perf_counter()
acc = 0
for i in range(500000):
    acc += (i * 3) ^ (i >> 1)
elapsed_ms = round((time.perf_counter() - t0) * 1000, 2)

rec = "turbo" if elapsed_ms < 45 else ("balanced" if elapsed_ms < 90 else "eco")
report = {
    "schema": "overpulse-bench-v1",
    "loop_ms": elapsed_ms,
    "recommended_profile": rec,
    "checksum": acc & 0xFFFF
}
Path(sys.argv[1]).write_text(json.dumps(report, indent=2) + "\n")
print(json.dumps(report, indent=2))
PY
BENCHLOOP_EOF
chmod +x "$BIN_DIR/overpulse-bench-loop"
bash -n "$BIN_DIR/overpulse-bench-loop"
cp "$BIN_DIR/overpulse-bench-loop" "$STAGE_BIN/overpulse-bench-loop"
chmod 755 "$STAGE_BIN/overpulse-bench-loop"

cat <<'RECIPE_EOF' > "$BIN_DIR/overpulse-recipe"
#!/usr/bin/env bash
set -euo pipefail

REC_DIR="$HOME/.config/overpulse/recipes"
mkdir -p "$REC_DIR"
CMD="${1:-list}"
NAME="${2:-}"

case "$CMD" in
  list)
    ls -1 "$REC_DIR"/*.json 2>/dev/null || echo "No recipes yet. Create one with: overpulse-recipe init <game_id>"
    ;;
  init)
    [ -n "$NAME" ] || { echo "Usage: overpulse-recipe init <game_id>"; exit 1; }
    out="$REC_DIR/${NAME}.json"
    [ -f "$out" ] && { echo "Recipe already exists: $out"; exit 0; }
    cat <<JSON > "$out"
{
  "schema": "overpulse-recipe-v1",
  "id": "$NAME",
  "emulator": "fex",
  "fex_target": "FEX-2612.1",
  "box64_target": "v0.4.4",
  "box64_dynacache": true,
  "mode": "gaming",
  "use_game_handoff": true,
  "env": {
    "FEX_TSOENABLED": "0",
    "BOX64_DYNACACHE": "1"
  }
}
JSON
    echo "Created recipe: $out"
    ;;
  show)
    [ -n "$NAME" ] && [ -f "$REC_DIR/${NAME}.json" ] || { echo "Recipe not found."; exit 1; }
    python3 -m json.tool "$REC_DIR/${NAME}.json"
    ;;
  *)
    echo "Usage: overpulse-recipe list | init <game_id> | show <game_id>"
    exit 1
    ;;
esac
RECIPE_EOF
chmod +x "$BIN_DIR/overpulse-recipe"
bash -n "$BIN_DIR/overpulse-recipe"
cp "$BIN_DIR/overpulse-recipe" "$STAGE_BIN/overpulse-recipe"
chmod 755 "$STAGE_BIN/overpulse-recipe"

cat <<'PLUGIN_EOF' > "$BIN_DIR/overpulse-plugin"
#!/usr/bin/env bash
set -euo pipefail

PLUG_DIR="$HOME/.config/overpulse/plugins"
mkdir -p "$PLUG_DIR"

found=0
for manifest in "$PLUG_DIR"/*/plugin.json; do
  [ -f "$manifest" ] || continue
  found=1
  if python3 -m json.tool "$manifest" >/dev/null 2>&1; then
    echo "[VALID] $manifest"
  else
    echo "[INVALID JSON] $manifest"
  fi
done
if [ "$found" -eq 0 ]; then
  echo "No plugins installed in $PLUG_DIR (drop a folder with plugin.json to add one)."
fi
PLUGIN_EOF
chmod +x "$BIN_DIR/overpulse-plugin"
bash -n "$BIN_DIR/overpulse-plugin"
cp "$BIN_DIR/overpulse-plugin" "$STAGE_BIN/overpulse-plugin"
chmod 755 "$STAGE_BIN/overpulse-plugin"

cat <<'SANDBOX_EOF' > "$BIN_DIR/overpulse-sandbox"
#!/usr/bin/env bash
set -euo pipefail

SANDBOX_DIR="$(mktemp -d -t overpulse-sandbox-XXXXXX)"
echo "Created isolated Overpulse sandbox: $SANDBOX_DIR"
mkdir -p "$SANDBOX_DIR/config/overpulse" "$SANDBOX_DIR/state/aicore"
[ -d "$HOME/.config/overpulse" ] && cp -r "$HOME/.config/overpulse/." "$SANDBOX_DIR/config/overpulse/" 2>/dev/null || true

export XDG_CONFIG_HOME="$SANDBOX_DIR/config"
export OVERPULSE_SANDBOX="1"
export HUB_PORT="8766"

if [ $# -gt 0 ]; then
  "$@"
else
  echo "Run any command inside this sandbox, e.g.: overpulse-sandbox overpulse-self-heal"
fi
echo "Sandbox kept at: $SANDBOX_DIR (delete when finished)."
SANDBOX_EOF
chmod +x "$BIN_DIR/overpulse-sandbox"
bash -n "$BIN_DIR/overpulse-sandbox"
cp "$BIN_DIR/overpulse-sandbox" "$STAGE_BIN/overpulse-sandbox"
chmod 755 "$STAGE_BIN/overpulse-sandbox"

# New manifest files are deployed only if missing so local edits are preserved.
if [ ! -f "$CFG_DIR/stack-versions.json" ]; then
  cat <<'STACKJSONEOF' > "$CFG_DIR/stack-versions.json"
{
  "schema": "overpulse-stack-v1",
  "target": "android-arm64",
  "channel": "latest-verified",
  "components": {
    "fex_emu": { "repo": "FEX-Emu/FEX", "baseline_tag": "FEX-2612.1", "role": "ARM64EC / x86-64 translation" },
    "box64": { "repo": "ptitSeb/box64", "baseline_tag": "v0.3.8", "role": "x86-64 / Box32 dynamic recompiler" },
    "llama_cpp": { "repo": "ggml-org/llama.cpp", "baseline_tag": "v1.0.0", "role": "Local GGUF inference server (127.0.0.1:8081)" },
    "obtainium": { "repo": "ImranR98/Obtainium", "baseline_tag": "latest", "role": "Direct GitHub APK update tracker" },
    "rethink_dns": { "repo": "celzero/rethink-app", "baseline_tag": "latest", "role": "On-device firewall & encrypted DNS" }
  }
}
STACKJSONEOF
else
  echo "Keeping existing $CFG_DIR/stack-versions.json"
fi
if [ ! -f "$CFG_DIR/obtainium-apps.json" ]; then
  cat <<'OBTAINJSONEOF' > "$CFG_DIR/obtainium-apps.json"
{
  "schema": "overpulse-obtainium-v1",
  "apps": [
    { "id": "dev.imranr.obtainium", "name": "Obtainium", "url": "https://github.com/ImranR98/Obtainium" },
    { "id": "com.celzero.bravedns", "name": "RethinkDNS", "url": "https://github.com/celzero/rethink-app" },
    { "id": "com.tailscale.ipn", "name": "Tailscale", "url": "https://github.com/tailscale/tailscale-android" },
    { "id": "com.wireguard.android", "name": "WireGuard", "url": "https://github.com/WireGuard/wireguard-android" },
    { "id": "org.localsend.localsend_app", "name": "LocalSend", "url": "https://github.com/localsend/localsend" },
    { "id": "com.termux", "name": "Termux", "url": "https://github.com/termux/termux-app" }
  ]
}
OBTAINJSONEOF
else
  echo "Keeping existing $CFG_DIR/obtainium-apps.json"
fi
if [ ! -f "$CFG_DIR/privacy-net.conf" ]; then
  cat <<'PRIVCONFEOF' > "$CFG_DIR/privacy-net.conf"
BIND_HUB_HOST=127.0.0.1
BIND_HUB_PORT=8765
BIND_LLAMA_HOST=127.0.0.1
BIND_LLAMA_PORT=8081
REQUIRE_SHA256_VERIFY=true
ALLOW_AUTO_REMOTE_EXEC=false
RECOMMENDED_FIREWALL_NONROOT=RethinkDNS
RECOMMENDED_FIREWALL_ROOT=AFWall+
RECOMMENDED_MESH_VPN=Tailscale/WireGuard
PRIVCONFEOF
else
  echo "Keeping existing $CFG_DIR/privacy-net.conf"
fi
if [ ! -f "$CFG_DIR/gaming-profiles.json" ]; then
  cat <<'GAMEPROFEOF' > "$CFG_DIR/gaming-profiles.json"
{
  "default_backend": "fex-arm64ec",
  "fallback_backend": "box64",
  "revert_on_exit": true,
  "profiles": {
    "eco": { "target_fps": 30, "dxvk_hud": "fps", "thermal_bias": "cool" },
    "balanced": { "target_fps": 60, "dxvk_hud": "fps", "thermal_bias": "balanced" },
    "performance": { "target_fps": 0, "dxvk_hud": "fps,gpuload", "thermal_bias": "smooth" }
  }
}
GAMEPROFEOF
else
  echo "Keeping existing $CFG_DIR/gaming-profiles.json"
fi

if [ ! -f "$CFG_DIR/layout-modes.json" ]; then
  cat <<'LAYOUTMODESEOF' > "$CFG_DIR/layout-modes.json"
{
  "schema": "overpulse-layout-modes-v1",
  "default_mode": "futuristic-ai",
  "modes": {
    "classic-android": {
      "label": "Standard Android",
      "navigation": "standard-gestures-or-bar",
      "ai_task_bar": false
    },
    "futuristic-ai": {
      "label": "Futuristic AI OS",
      "navigation": "compact-mini-dpad",
      "ai_task_bar": true,
      "mini_dpad": {
        "left": "prev-page-or-home-if-none",
        "center": "home",
        "right": "next-page-or-home-if-none",
        "swipe_horizontal": "page-or-home-if-none"
      }
    }
  }
}
LAYOUTMODESEOF
  echo "Wrote $CFG_DIR/layout-modes.json"
else
  echo "Keeping existing $CFG_DIR/layout-modes.json"
fi
if [ ! -f "$CFG_DIR/layout.json" ]; then
  cp "$CFG_DIR/layout-modes.json" "$CFG_DIR/layout.json"
  echo "Created $CFG_DIR/layout.json"
fi
if [ ! -f "$STAGE_ETC/layout-modes.json" ]; then
  cp "$CFG_DIR/layout-modes.json" "$STAGE_ETC/layout-modes.json"
  echo "Staged $STAGE_ETC/layout-modes.json"
fi

if [ ! -f "$CFG_DIR/keymap-cpugpu-hub.json" ]; then
  cat <<'KEYMAPEOF' > "$CFG_DIR/keymap-cpugpu-hub.json"
{
  "schema": "overpulse-keymap-cpugpu-v1",
  "root_required_for_raw_clocks": true,
  "keymapper": {
    "mode": "shizuku-nonroot",
    "recommended_repos": [
      "kinou-p/android-open-mapper",
      "Hitorirt/klyro",
      "RikkaApps/Shizuku"
    ],
    "deadzone": 0.12,
    "overlay_opacity": 0.65
  },
  "cpu_gpu_nonroot_hub": {
    "active_profile": "balanced",
    "profiles": {
      "eco": {
        "fps_cap": 30,
        "background_throttle": true,
        "thermal_guard": "strict"
      },
      "balanced": {
        "fps_cap": 60,
        "background_throttle": true,
        "thermal_guard": "normal"
      },
      "performance": {
        "fps_cap": 0,
        "background_throttle": true,
        "thermal_guard": "relaxed",
        "note": "Non-root profile: prioritizes foreground workload & frame pacing without forcing raw sysfs clocks"
      }
    }
  },
  "free_ai_coding": {
    "local_endpoint": "http://127.0.0.1:8081/v1",
    "recommended_agents": [
      "opencode",
      "aider"
    ]
  }
}
KEYMAPEOF
  echo "Wrote $CFG_DIR/keymap-cpugpu-hub.json"
else
  echo "Keeping existing $CFG_DIR/keymap-cpugpu-hub.json"
fi
if [ ! -f "$STAGE_ETC/keymap-cpugpu-hub.json" ]; then
  cp "$CFG_DIR/keymap-cpugpu-hub.json" "$STAGE_ETC/keymap-cpugpu-hub.json"
  echo "Staged $STAGE_ETC/keymap-cpugpu-hub.json"
fi

if [ ! -f "$CFG_DIR/device-care.json" ]; then
  cat <<'DEVCARECFGEOF' > "$CFG_DIR/device-care.json"
{
  "schema": "overpulse-device-care-v1",
  "built_in_app": "OverpulseDeviceCare",
  "target_profile": "samsung-galaxy-compat",
  "mode": "open-source-nonroot",
  "recommended_oss_apps": [
    { "id": "ru.andr7e.deviceinfohw", "name": "Device Info HW", "repo": "andr7e/DeviceInfoHW" },
    { "id": "com.github.nickel5.systemmonitor", "name": "Open-Source System Monitor", "note": "Stage verified APK or build from source" }
  ],
  "checks": ["memory", "storage", "battery", "thermals"]
}
DEVCARECFGEOF
  echo "Wrote $CFG_DIR/device-care.json"
else
  echo "Keeping existing $CFG_DIR/device-care.json"
fi
if [ ! -f "$STAGE_ETC/device-care.json" ]; then
  cp "$CFG_DIR/device-care.json" "$STAGE_ETC/device-care.json"
  echo "Staged $STAGE_ETC/device-care.json"
fi

if [ ! -f "$CFG_DIR/maps-sources.json" ]; then
  cat <<'MAPSRCEOF' > "$CFG_DIR/maps-sources.json"
{
  "schema": "overpulse-mobile-maps-v1",
  "default_layer": "osm-standard",
  "cache_dir": "~/.local/share/overpulse/map-cache",
  "max_cache_mb": 512,
  "layers": {
    "osm-standard": {
      "label": "OpenStreetMap Mobile",
      "type": "xyz-raster",
      "url_template": "https://tile.openstreetmap.org/{z}/{x}/{y}.png",
      "attribution": "© OpenStreetMap contributors"
    },
    "satellite-world": {
      "label": "Satellite / Aerial Imagery",
      "type": "xyz-raster",
      "url_template": "https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}",
      "note": "Check provider terms and caching limits before bulk offline downloads"
    }
  },
  "recommended_oss_mobile_apps": [
    { "name": "Organic Maps", "notes": "Offline OpenStreetMap navigation & vector maps" },
    { "name": "OsmAnd", "notes": "Customizable offline maps with extra tile sources" }
  ]
}
MAPSRCEOF
  echo "Wrote $CFG_DIR/maps-sources.json"
else
  echo "Keeping existing $CFG_DIR/maps-sources.json"
fi
if [ ! -f "$STAGE_ETC/maps-sources.json" ]; then
  cp "$CFG_DIR/maps-sources.json" "$STAGE_ETC/maps-sources.json"
  echo "Staged $STAGE_ETC/maps-sources.json"
fi

if [ ! -f "$CFG_DIR/camera-ai.json" ]; then
  cat <<'CAMCFGEOF' > "$CFG_DIR/camera-ai.json"
{
  "schema": "overpulse-camera-ai-v1",
  "mode": "open-source-local-ai",
  "recommended_oss_camera_apps": [
    {
      "name": "PhotonCamera",
      "repo": "bjzhou/PhotonCamera",
      "highlights": ["Camera2 pipeline", "multi-frame stacking", "LUTs", "local AI depth/bokeh"]
    },
    {
      "name": "Libre Camera",
      "repo": "iakdis/librecamera",
      "highlights": ["open-source mobile UI", "format/resolution controls", "lightweight footprint"]
    }
  ],
  "ai_camera_features": {
    "local_vision_endpoint": "http://127.0.0.1:8081/v1",
    "scene_description": true,
    "document_ocr_helper": true,
    "keep_raw_and_lut_presets": true
  }
}
CAMCFGEOF
  echo "Wrote $CFG_DIR/camera-ai.json"
else
  echo "Keeping existing $CFG_DIR/camera-ai.json"
fi
if [ ! -f "$STAGE_ETC/camera-ai.json" ]; then
  cp "$CFG_DIR/camera-ai.json" "$STAGE_ETC/camera-ai.json"
  echo "Staged $STAGE_ETC/camera-ai.json"
fi

if [ ! -f "$STAGE_ETC/modes.json" ]; then
  cat <<'MODESEOF' > "$STAGE_ETC/modes.json"
{
  "schema": "overpulse-modes-v3",
  "active_mode": "auto",
  "allow_user_customization": true,
  "auto_rules": {
    "idle_seconds_to_relax": 90,
    "on_workload_guard_busy": "gaming",
    "on_media_playing": "relax",
    "on_wide_cinema_frame": "entertainment"
  },
  "widgets": [
    {
      "id": "music-player",
      "label": "Music Player",
      "enabled": true,
      "placement": "both",
      "size": "wide",
      "order": 1,
      "accent": "#2dd4bf",
      "show_controls": true,
      "show_lyrics_slot": true,
      "visualizer": "minimal-bar"
    },
    {
      "id": "clock-date",
      "label": "Clock & Date",
      "enabled": true,
      "placement": "both",
      "size": "medium",
      "order": 2,
      "accent": "#38f2ff",
      "format_24h": false
    },
    {
      "id": "thermals-hud",
      "label": "Thermals & Guard",
      "enabled": true,
      "placement": "home",
      "size": "small",
      "order": 3,
      "accent": "#f97316"
    },
    {
      "id": "ai-prompt",
      "label": "Local AI Prompt",
      "enabled": true,
      "placement": "home",
      "size": "wide",
      "order": 4,
      "accent": "#38f2ff"
    },
    {
      "id": "game-launcher",
      "label": "PC / Game Quick Launch",
      "enabled": true,
      "placement": "big-picture",
      "size": "wide",
      "order": 5,
      "accent": "#f97316"
    }
  ],
  "modes": {
    "auto": {
      "label": "Auto Mode",
      "description": "Switches automatically based on workload guard, media playback, and idle timer",
      "accent": "#38f2ff",
      "animations": "adaptive",
      "blur": true,
      "hide_chrome": false
    },
    "relax": {
      "label": "Relax / Music Mode",
      "description": "Big Picture music player & chill desk panel with paused canvas for 0% stutter",
      "accent": "#2dd4bf",
      "animations": "off",
      "blur": false,
      "hide_chrome": true,
      "big_picture": true,
      "music": {
        "enabled": true,
        "show_clock": true,
        "show_controls": true,
        "show_lyrics_slot": true,
        "visualizer": "minimal-bar",
        "sleep_timer_minutes": 0,
        "dim_percent": 25
      }
    },
    "gaming": {
      "label": "Gaming Mode",
      "description": "Zero-stutter Big Picture HUD, performance profile target, effects paused",
      "accent": "#f97316",
      "animations": "off",
      "blur": false,
      "hide_chrome": false,
      "big_picture": true,
      "pc_profile": "performance"
    },
    "entertainment": {
      "label": "Entertainment Mode",
      "description": "Wide cinema-friendly layout with minimal chrome and paused canvas",
      "accent": "#e879f9",
      "animations": "off",
      "blur": false,
      "hide_chrome": true,
      "big_picture": true,
      "wide_frame": true
    },
    "device-care": {
      "label": "Device Care",
      "description": "Cool slate controls, quick toggles, and schedule sheet",
      "accent": "#94a3b8",
      "animations": "off",
      "blur": false,
      "hide_chrome": false,
      "big_picture": false
    },
    "benchmark": {
      "label": "Benchmark HUD",
      "description": "Telemetry radar, activity bars, and thermal readouts",
      "accent": "#38bdf8",
      "animations": "off",
      "blur": false,
      "hide_chrome": false,
      "big_picture": false
    },
    "desktop": {
      "label": "Desktop Mode",
      "description": "Dual-tone holographic clay desktop with top bar, notifications rail, quick settings, dock, and freeform windows",
      "accent": "#38f2ff",
      "animations": "adaptive",
      "blur": true,
      "hide_chrome": false,
      "big_picture": false,
      "desktop": true
    }
  }
}
MODESEOF
  echo "Staged $STAGE_ETC/modes.json"
else
  echo "Keeping existing $STAGE_ETC/modes.json"
fi
if [ ! -f "$CFG_DIR/os_modes.json" ]; then
  cp "$STAGE_ETC/modes.json" "$CFG_DIR/os_modes.json"
  echo "Copied $CFG_DIR/os_modes.json"
fi

if [ ! -f "$STAGE_ETC/desktop.json" ]; then
  cat <<'DESKTOPJSONEOF' > "$STAGE_ETC/desktop.json"
{
  "schema": "overpulse-desktop-v1",
  "mode": "desktop",
  "wallpaper": "cyberpunk-tokyo",
  "controls": {
    "volume": 70,
    "brightness": 80,
    "display_hz": 120,
    "dolby": "Cinema",
    "ultron_ai": true,
    "workload_profile": "Clear"
  },
  "toggles": {
    "wifi": true,
    "bluetooth": true,
    "gaming_hud": false,
    "audio": true
  },
  "notifications": [
    {
      "id": "pc-compat",
      "group": "System",
      "glyph": "PC",
      "title": "PC Compatibility",
      "body": "FEX-Emu, Box64, Proton and DInput bridge active.",
      "tone": "cyan"
    },
    {
      "id": "adreno-vulkan",
      "group": "Linux Bridge",
      "glyph": "VK",
      "title": "Adreno / Vulkan Linux Bridge",
      "body": "Adreno Vulkan bridge active for Linux and VM containers.",
      "tone": "lavender"
    },
    {
      "id": "calendar",
      "group": "Schedule",
      "glyph": "CAL",
      "title": "Calendar",
      "body": "Upcoming: Team Standup at 10:30 and Game Night at 20:00.",
      "tone": "amber"
    }
  ],
  "schedule": [
    {
      "id": "morning",
      "time": "07:30",
      "label": "Morning Relax",
      "mode": "relax",
      "enabled": true
    },
    {
      "id": "work",
      "time": "09:00",
      "label": "Focus Work",
      "mode": "auto",
      "enabled": true
    },
    {
      "id": "standup",
      "time": "10:30",
      "label": "Team Standup",
      "mode": "auto",
      "enabled": true
    },
    {
      "id": "game",
      "time": "18:00",
      "label": "Gaming Session",
      "mode": "gaming",
      "enabled": true
    },
    {
      "id": "gamenight",
      "time": "20:00",
      "label": "Game Night",
      "mode": "gaming",
      "enabled": true
    },
    {
      "id": "night",
      "time": "23:00",
      "label": "Night Relax",
      "mode": "relax",
      "enabled": false
    }
  ],
  "windows": {
    "web": { "x": 40, "y": 72, "w": 520, "h": 380, "open": false, "minimized": false },
    "files": { "x": 90, "y": 96, "w": 460, "h": 340, "open": false, "minimized": false },
    "pc": { "x": 140, "y": 120, "w": 480, "h": 360, "open": false, "minimized": false },
    "gaming": { "x": 190, "y": 144, "w": 460, "h": 320, "open": false, "minimized": false },
    "terminal": { "x": 170, "y": 100, "w": 560, "h": 360, "open": false, "minimized": false },
    "vm": { "x": 110, "y": 90, "w": 520, "h": 380, "open": false, "minimized": false },
    "store": { "x": 150, "y": 110, "w": 520, "h": 380, "open": false, "minimized": false },
    "settings": { "x": 120, "y": 88, "w": 480, "h": 400, "open": false, "minimized": false },
    "trash": { "x": 160, "y": 140, "w": 400, "h": 300, "open": false, "minimized": false },
    "power": { "x": 240, "y": 220, "w": 360, "h": 260, "open": false, "minimized": false }
  },
  "trash": []
}
DESKTOPJSONEOF
  echo "Staged $STAGE_ETC/desktop.json"
else
  echo "Keeping existing $STAGE_ETC/desktop.json"
fi
if [ ! -f "$CFG_DIR/desktop.json" ]; then
  cp "$STAGE_ETC/desktop.json" "$CFG_DIR/desktop.json"
  echo "Copied $CFG_DIR/desktop.json"
fi

if [ ! -f "$STAGE_ETC/opencode/opencode.json" ]; then
  mkdir -p "$STAGE_ETC/opencode"
  cat <<'OPENCODEEOF' > "$STAGE_ETC/opencode/opencode.json"
{
  "$schema": "https://opencode.ai/config.json",
  "model": "local/local-gguf",
  "provider": {
    "local": {
      "npm": "@ai-sdk/openai-compatible",
      "name": "Overpulse Local AI (llama.cpp)",
      "options": {
        "baseURL": "http://127.0.0.1:8081/v1",
        "apiKey": "local-no-key-needed"
      },
      "models": {
        "local-gguf": {
          "name": "Local GGUF model"
        }
      }
    }
  }
}
OPENCODEEOF
  echo "Staged $STAGE_ETC/opencode/opencode.json"
else
  echo "Keeping existing $STAGE_ETC/opencode/opencode.json"
fi

if [ ! -f "$CFG_DIR/background-ai-roles.json" ]; then
  cat <<'BGAIROLESEOF' > "$CFG_DIR/background-ai-roles.json"
{
  "schema": "overpulse-bg-ai-roles-v1",
  "shared_endpoint": "http://127.0.0.1:8081/v1",
  "pause_on_workload_guard": true,
  "max_concurrent_jobs": 1,
  "roles": [
    { "id": "optimizer", "name": "System Optimizer", "enabled": true, "interval_s": 300, "mode": "eco-balanced-turbo", "description": "Watches thermals/RAM and suggests or applies Eco/Balanced/Turbo tuning." },
    { "id": "coder", "name": "Coding / OpenCode Agent", "enabled": true, "interval_s": 0, "mode": "on-demand", "description": "Local coding assistant routed to OpenCode/Aider via 127.0.0.1:8081." },
    { "id": "thermal-guard", "name": "Gaming & Thermal Guard", "enabled": true, "interval_s": 60, "mode": "active-monitor", "description": "Monitors thermal zones and pauses non-essential jobs during PC/game sessions." },
    { "id": "music-dj", "name": "Relax / Music Mode DJ", "enabled": true, "interval_s": 0, "mode": "on-demand", "description": "Handles Relax/Music Mode ambient layout, sleep timer, and track notes." },
    { "id": "camera-vision", "name": "AI Camera / Vision", "enabled": true, "interval_s": 0, "mode": "on-demand", "description": "Local scene description and OCR helper for staged photos." },
    { "id": "device-care", "name": "Device Care Monitor", "enabled": true, "interval_s": 600, "mode": "read-only", "description": "Summarizes memory, storage, battery, and thermal health." }
  ]
}
BGAIROLESEOF
  echo "Wrote $CFG_DIR/background-ai-roles.json"
else
  echo "Keeping existing $CFG_DIR/background-ai-roles.json"
fi
if [ ! -f "$STAGE_ETC/background-ai-roles.json" ] && [ -f "$CFG_DIR/background-ai-roles.json" ]; then
  cp "$CFG_DIR/background-ai-roles.json" "$STAGE_ETC/background-ai-roles.json"
  echo "Staged $STAGE_ETC/background-ai-roles.json"
fi

if [ ! -f "$CFG_DIR/first-boot.json" ]; then
  cat <<'FIRSTBOOTEOF' > "$CFG_DIR/first-boot.json"
{
  "schema": "overpulse-first-boot-v1",
  "completed": false,
  "default_mode": "auto",
  "model_dir": "~/.local/share/aicore",
  "selected_model": "",
  "auto_run_doctor": true
}
FIRSTBOOTEOF
  echo "Wrote $CFG_DIR/first-boot.json"
else
  echo "Keeping existing $CFG_DIR/first-boot.json"
fi
if [ ! -f "$STAGE_ETC/first-boot.json" ] && [ -f "$CFG_DIR/first-boot.json" ]; then
  cp "$CFG_DIR/first-boot.json" "$STAGE_ETC/first-boot.json"
  echo "Staged $STAGE_ETC/first-boot.json"
fi

if [ ! -f "$MODEL_DIR/slots.json" ]; then
  cat <<'AISLOTSCFGEOF' > "$MODEL_DIR/slots.json"
{
  "schema": "overpulse-ai-slots-v1",
  "endpoint": "http://127.0.0.1:8081/v1",
  "active_slot": "fast",
  "slots": {
    "fast": {
      "label": "Gemma 4 Edge (Lock Screen & Guard)",
      "model_file": "gemma-4-e4b-q4_k_m.gguf",
      "ctx_size": 4096,
      "threads": 4
    },
    "vision": {
      "label": "Qwen 3.5 Multimodal (Camera / OCR)",
      "model_file": "qwen3.5-4b-q4_k_m.gguf",
      "ctx_size": 4096,
      "threads": 4
    },
    "coder": {
      "label": "Coding / Reasoning Slot",
      "model_file": "qwen3.8-27b-q4_k_m.gguf",
      "ctx_size": 8192,
      "threads": 6
    },
    "command": {
      "label": "Ultron Command Center (Agentic Routing)",
      "model_file": "qwen3.5-4b-q4_k_m.gguf",
      "ctx_size": 8192,
      "threads": 4
    }
  }
}
AISLOTSCFGEOF
  echo "Wrote $MODEL_DIR/slots.json"
else
  echo "Keeping existing $MODEL_DIR/slots.json"
fi
if [ ! -f "$STAGE_ETC/ai-slots.json" ] && [ -f "$MODEL_DIR/slots.json" ]; then
  cp "$MODEL_DIR/slots.json" "$STAGE_ETC/ai-slots.json"
  echo "Staged $STAGE_ETC/ai-slots.json"
fi

if [ ! -f "$CFG_DIR/lockscreen-assistant.json" ]; then
  cat <<'LOCKSCREENCFGEOF' > "$CFG_DIR/lockscreen-assistant.json"
{
  "schema": "overpulse-lockscreen-ai-v1",
  "slot": "fast",
  "first_boot_guided_login": true,
  "post_reboot_front_assistant": true,
  "credential_unlock_required": true,
  "allow_shell_execution": false,
  "allow_secret_read": false,
  "system_prompt": "You are the Overpulse OS assistant. Help with first-boot setup, mode switching, and device diagnostics. Never bypass authentication, expose credentials, or run unapproved shell commands."
}
LOCKSCREENCFGEOF
  echo "Wrote $CFG_DIR/lockscreen-assistant.json"
else
  echo "Keeping existing $CFG_DIR/lockscreen-assistant.json"
fi
if [ ! -f "$STAGE_ETC/lockscreen-assistant.json" ] && [ -f "$CFG_DIR/lockscreen-assistant.json" ]; then
  cp "$CFG_DIR/lockscreen-assistant.json" "$STAGE_ETC/lockscreen-assistant.json"
  echo "Staged $STAGE_ETC/lockscreen-assistant.json"
fi

if [ ! -f "$CFG_DIR/mood-lockscreen.json" ]; then
  cat <<'MOODLOCKCFGEOF' > "$CFG_DIR/mood-lockscreen.json"
{
  "schema": "overpulse-mood-lock-v1",
  "locked": true,
  "mood": 57,
  "app_index": 0,
  "wave": [
    44,
    28,
    49,
    46,
    16,
    42,
    43,
    30,
    39,
    36,
    34,
    48,
    46,
    26,
    56,
    62,
    41,
    68,
    63,
    72
  ],
  "moments": [
    {
      "label": "Morning",
      "value": "Calm"
    },
    {
      "label": "Focus",
      "value": "Steady"
    },
    {
      "label": "Evening",
      "value": "Low"
    }
  ],
  "drawer": {
    "state": "docked",
    "side": "right",
    "swipe_to_dismiss": true
  }
}
MOODLOCKCFGEOF
  echo "Wrote $CFG_DIR/mood-lockscreen.json"
else
  echo "Keeping existing $CFG_DIR/mood-lockscreen.json"
fi
if [ ! -f "$STAGE_ETC/mood-lockscreen.json" ] && [ -f "$CFG_DIR/mood-lockscreen.json" ]; then
  cp "$CFG_DIR/mood-lockscreen.json" "$STAGE_ETC/mood-lockscreen.json"
  echo "Staged $STAGE_ETC/mood-lockscreen.json"
fi

if [ ! -f "$CFG_DIR/nav-circle.json" ]; then
  cat <<'NAVCIRCLECFGEOF' > "$CFG_DIR/nav-circle.json"
{
  "schema": "overpulse-nav-circle-v1",
  "enabled": true,
  "mode": "auto",
  "bottom_scrim": true,
  "blur_when_idle": true,
  "ai_endpoint": "http://127.0.0.1:8081/v1",
  "gestures": {
    "tap": "home_or_hub",
    "swipe_left": "back",
    "swipe_right": "drawer_toggle",
    "long_press": "ai_assist_local"
  },
  "rows": [
    {
      "id": "display",
      "glyph": "◐",
      "label": "Display",
      "sub": "Brightness, eye comfort, colour, font size"
    },
    {
      "id": "sound",
      "glyph": "♪",
      "label": "Sound",
      "sub": "Volume, vibration, Do Not Disturb"
    },
    {
      "id": "gestures",
      "glyph": "⇆",
      "label": "Gestures",
      "sub": "Navigation, quick actions, motion"
    },
    {
      "id": "privacy",
      "glyph": "◈",
      "label": "Privacy",
      "sub": "Permissions, account activity, data & privacy"
    },
    {
      "id": "system",
      "glyph": "⚙",
      "label": "System",
      "sub": "Languages, time, backup, updates"
    }
  ]
}
NAVCIRCLECFGEOF
  echo "Wrote $CFG_DIR/nav-circle.json"
else
  echo "Keeping existing $CFG_DIR/nav-circle.json"
fi
if [ -x "$BIN_DIR/overpulse-nav-circle" ]; then
  "$BIN_DIR/overpulse-nav-circle" status >/dev/null 2>&1 || true
fi
if [ ! -f "$STAGE_ETC/nav-circle.json" ] && [ -f "$CFG_DIR/nav-circle.json" ]; then
  cp "$CFG_DIR/nav-circle.json" "$STAGE_ETC/nav-circle.json"
  echo "Staged $STAGE_ETC/nav-circle.json"
fi

if [ ! -f "$CFG_DIR/command-center.json" ]; then
  cat <<'COMMANDCENTERCFGEOF' > "$CFG_DIR/command-center.json"
{
  "schema": "overpulse-command-center-v1",
  "slot": "command",
  "endpoint": "http://127.0.0.1:8081/v1",
  "hud_theme": "scifi-glass",
  "require_confirm_for_actions": true,
  "armed": false,
  "ultron": {
    "profile": "ultron-local-v1",
    "mode": "command-center",
    "allow_shell_execution": false,
    "allow_adb_remote": false,
    "voice_pipeline": "local-first"
  }
}
COMMANDCENTERCFGEOF
  echo "Wrote $CFG_DIR/command-center.json"
else
  echo "Keeping existing $CFG_DIR/command-center.json"
fi
if [ -x "$BIN_DIR/overpulse-ultron" ]; then
  "$BIN_DIR/overpulse-ultron" status >/dev/null 2>&1 || true
fi
if [ ! -f "$STAGE_ETC/command-center.json" ] && [ -f "$CFG_DIR/command-center.json" ]; then
  cp "$CFG_DIR/command-center.json" "$STAGE_ETC/command-center.json"
  echo "Staged $STAGE_ETC/command-center.json"
fi

if [ ! -f "$CFG_DIR/stack-versions-2026.json" ]; then
  cat <<'STACK2026EOF' > "$CFG_DIR/stack-versions-2026.json"
{
  "schema": "overpulse-stack-versions-2026-12",
  "fex_emu": {
    "target": "FEX-2612.1",
    "highlights": ["WOW64 AVX support", "CPUID faulting", "stale FEXServer socket fix", "ARM64EC improvements"]
  },
  "box64": {
    "target": "v0.4.4",
    "highlights": ["DynaCache enabled by default (up to 2GB)", "box64-configurator", "improved DRM game accuracy"]
  },
  "llama_cpp": {
    "target": "v1.0.0+",
    "recommended_flags": ["-ctk", "f8_e4m3", "-ctv", "f8_e4m3"],
    "deprecated_removed": ["--defrag-thold", "llama_set_warmup"],
    "highlights": ["FP8 KV cache", "MoE host-memory cache", "/v1/audio/speech", "SSRF/CORS/DNS-rebinding fixes"]
  }
}
STACK2026EOF
  echo "Wrote $CFG_DIR/stack-versions-2026.json"
else
  echo "Keeping existing $CFG_DIR/stack-versions-2026.json"
fi
if [ ! -f "$STAGE_ETC/stack-versions-2026.json" ] && [ -f "$CFG_DIR/stack-versions-2026.json" ]; then
  cp "$CFG_DIR/stack-versions-2026.json" "$STAGE_ETC/stack-versions-2026.json"
  echo "Staged $STAGE_ETC/stack-versions-2026.json"
fi

if [ ! -f "$CFG_DIR/llama-fast-flags.env" ]; then
  cat <<'LLAMAFASTEOF' > "$CFG_DIR/llama-fast-flags.env"
LLAMA_HOST="127.0.0.1"
LLAMA_PORT="8081"
LLAMA_EXTRA_FLAGS="-fa on -ctk f8_e4m3 -ctv f8_e4m3 --ubatch-size 512 --keep -1"
LLAMAFASTEOF
  echo "Wrote $CFG_DIR/llama-fast-flags.env"
else
  echo "Keeping existing $CFG_DIR/llama-fast-flags.env"
fi
if [ ! -f "$STAGE_ETC/llama-fast-flags.env" ] && [ -f "$CFG_DIR/llama-fast-flags.env" ]; then
  cp "$CFG_DIR/llama-fast-flags.env" "$STAGE_ETC/llama-fast-flags.env"
  echo "Staged $STAGE_ETC/llama-fast-flags.env"
fi

echo "=== [3/4] Routing hub-ui Inside ~/bin/overpulse ==="
if [ ! -f "$ROUTER" ]; then
  cat <<'RTR' > "$ROUTER"
#!/usr/bin/env bash
set -euo pipefail
cmd="${1:-hud}"
case "$cmd" in
  hub-ui)
    shift
    exec "$HOME/bin/overpulse-hub-ui" "$@"
    ;;
  hud|status)
    echo "Overpulse OS v2.5 | Guard: $([ -f "$HOME/.local/state/aicore/active_workload" ] || [ -f "$HOME/overpulse-check/overpulse.lock" ] || [ -f "$HOME/overpulse.lock" ] && echo BUSY || echo CLEAR)"
    ;;
  decoder|profile|*)
    if [ -n "${PREFIX:-}" ] && [ -x "$PREFIX/bin/aicore" ]; then
      exec "$PREFIX/bin/aicore" "$cmd" "$@"
    fi
    if [ -x "$HOME/.local/bin/aicore" ]; then
      exec "$HOME/.local/bin/aicore" "$cmd" "$@"
    fi
    echo "overpulse: $cmd needs the AICore engine (run install.sh first)" >&2
    echo "Usage: overpulse {hud|hub-ui|pc-launch|pc-compat|upgrade|os-patch|os-package|dev-profile|dev-doctor|super-optimize|layout-patch|hub-tune|su-gate|map-helper|camera-helper|device-care|bg-ai|ai-fast|ai-slot|mood-drawer|nav-circle|ultron|profile-pack|game-handoff|snapshot|self-heal|bench-loop|recipe|plugin|sandbox|decoder|profile|games|supervise}" >&2
    exit 1
    ;;
esac
RTR
fi
python3 - "$ROUTER" <<'PYEOF'
import sys
from pathlib import Path

p = Path(sys.argv[1])
text = p.read_text()
old_guard = '[ -f "$HOME/.local/state/aicore/active_workload" ] || [ -f "$HOME/overpulse.lock" ]'
new_guard = '[ -f "$HOME/.local/state/aicore/active_workload" ] || [ -f "$HOME/overpulse-check/overpulse.lock" ] || [ -f "$HOME/overpulse.lock" ]'
if old_guard in text:
    text = text.replace(old_guard, new_guard)

if "hud|hub-ui)" in text and 'exec "$HOME/bin/overpulse-hub-ui"' not in text:
    text = text.replace("hud|hub-ui)", "hud)", 1)

pre_case = text.split('case "$cmd" in', 1)[0]
router_shifted = any(line.strip().startswith("shift") for line in pre_case.splitlines())

for cmd, binary in (("hub-ui", "overpulse-hub-ui"), ("pc-launch", "overpulse-pc-launch"), ("pc-compat", "overpulse-pc-compat"), ("upgrade", "overpulse-upgrade-manager"), ("os-patch", "overpulse-os-patch"), ("os-package", "overpulse-os-package"), ("dev-profile", "overpulse-dev-profile"), ("dev-doctor", "overpulse-dev-doctor"), ("super-optimize", "overpulse-super-optimize"), ("layout-patch", "overpulse-layout-patch"), ("hub-tune", "overpulse-hub-tune"), ("su-gate", "overpulse-su-gate"), ("map-helper", "overpulse-map-helper"), ("camera-helper", "overpulse-camera-helper"), ("device-care", "overpulse-device-care"), ("bg-ai", "overpulse-bg-ai"), ("ai-fast", "overpulse-ai-fast"), ("ai-slot", "overpulse-ai-slot"), ("mood-drawer", "overpulse-mood-drawer"), ("nav-circle", "overpulse-nav-circle"), ("ultron", "overpulse-ultron"), ("profile-pack", "overpulse-profile-pack"), ("game-handoff", "overpulse-game-handoff"), ("snapshot", "overpulse-snapshot"), ("self-heal", "overpulse-self-heal"), ("bench-loop", "overpulse-bench-loop"), ("recipe", "overpulse-recipe"), ("plugin", "overpulse-plugin"), ("sandbox", "overpulse-sandbox")):
    marker = f"{cmd})"
    if marker in text:
        continue
    if cmd == "hub-ui" and 'exec "$HOME/bin/overpulse-hub-ui"' in text:
        continue
    if cmd == "pc-compat":
        snippet = (
            f"  {cmd})\n"
            + ("" if router_shifted else "    shift\n")
            + "    if [ -x \"$HOME/bin/overpulse-pc-compat\" ]; then\n"
            + "      exec \"$HOME/bin/overpulse-pc-compat\" \"$@\"\n"
            + "    fi\n"
            + "    echo \"overpulse: pc-compat missing (run overpulse-pc-compat-master.sh first)\" >&2\n"
            + "    exit 1\n"
            + "    ;;\n"
        )
    else:
        snippet = (
            f"  {cmd})\n"
            + ("" if router_shifted else "    shift\n")
            + f"    exec \"$HOME/bin/{binary}\" \"$@\"\n"
            "    ;;\n"
        )
    lines = text.splitlines(keepends=True)
    insert_at = None
    for i, line in enumerate(lines):
        stripped = line.strip()
        if stripped == "*)" or stripped.endswith("|*)"):
            insert_at = i
            break
    if insert_at is None:
        idx = text.rfind("esac")
        if idx == -1:
            raise SystemExit("No esac block found in ~/bin/overpulse")
        text = text[:idx] + snippet + text[idx:]
    else:
        text = ''.join(lines[:insert_at]) + snippet + ''.join(lines[insert_at:])
p.write_text(text)
PYEOF
bash -n "$ROUTER"
chmod +x "$ROUTER"

echo "=== [4/4] Syncing Repository (If Present) ==="
if [ -d "$REPO_DIR/.git" ]; then
  mkdir -p "$REPO_DIR/bin" "$REPO_DIR/hub-ui"
  cp "$ROUTER" "$REPO_DIR/bin/overpulse"
  cp "$BIN_DIR/overpulse-hub-ui" "$REPO_DIR/bin/overpulse-hub-ui"
  cp "$BIN_DIR/overpulse-hub-scan" "$REPO_DIR/bin/overpulse-hub-scan"
  cp "$BIN_DIR/overpulse-supervisor" "$REPO_DIR/bin/overpulse-supervisor"
  cp "$BIN_DIR/overpulse-pc-launch" "$REPO_DIR/bin/overpulse-pc-launch"
  cp "$BIN_DIR/overpulse-upgrade-manager" "$REPO_DIR/bin/overpulse-upgrade-manager"
  cp "$BIN_DIR/overpulse-os-patch" "$REPO_DIR/bin/overpulse-os-patch"
  cp "$BIN_DIR/overpulse-os-package" "$REPO_DIR/bin/overpulse-os-package"
  cp "$BIN_DIR/overpulse-dev-profile" "$REPO_DIR/bin/overpulse-dev-profile"
  cp "$BIN_DIR/overpulse-dev-doctor" "$REPO_DIR/bin/overpulse-dev-doctor"
  cp "$BIN_DIR/overpulse-super-optimize" "$REPO_DIR/bin/overpulse-super-optimize"
  cp "$BIN_DIR/overpulse-layout-patch" "$REPO_DIR/bin/overpulse-layout-patch"
  cp "$BIN_DIR/overpulse-hub-tune" "$REPO_DIR/bin/overpulse-hub-tune"
  cp "$BIN_DIR/overpulse-su-gate" "$REPO_DIR/bin/overpulse-su-gate"
  cp "$BIN_DIR/overpulse-map-helper" "$REPO_DIR/bin/overpulse-map-helper"
  cp "$BIN_DIR/overpulse-camera-helper" "$REPO_DIR/bin/overpulse-camera-helper"
  cp "$BIN_DIR/overpulse-device-care" "$REPO_DIR/bin/overpulse-device-care"
  cp "$BIN_DIR/overpulse-opencode" "$REPO_DIR/bin/overpulse-opencode"
  cp "$BIN_DIR/overpulse-bg-ai" "$REPO_DIR/bin/overpulse-bg-ai"
  cp "$BIN_DIR/overpulse-ai-fast" "$REPO_DIR/bin/overpulse-ai-fast"
  cp "$BIN_DIR/overpulse-ai-slot" "$REPO_DIR/bin/overpulse-ai-slot"
  cp "$BIN_DIR/overpulse-mood-drawer" "$REPO_DIR/bin/overpulse-mood-drawer"
  cp "$BIN_DIR/overpulse-nav-circle" "$REPO_DIR/bin/overpulse-nav-circle"
  cp "$BIN_DIR/overpulse-ultron" "$REPO_DIR/bin/overpulse-ultron"
  cp "$BIN_DIR/overpulse-profile-pack" "$REPO_DIR/bin/overpulse-profile-pack"
  cp "$BIN_DIR/overpulse-game-handoff" "$REPO_DIR/bin/overpulse-game-handoff"
  cp "$BIN_DIR/overpulse-snapshot" "$REPO_DIR/bin/overpulse-snapshot"
  cp "$BIN_DIR/overpulse-self-heal" "$REPO_DIR/bin/overpulse-self-heal"
  cp "$BIN_DIR/overpulse-bench-loop" "$REPO_DIR/bin/overpulse-bench-loop"
  cp "$BIN_DIR/overpulse-recipe" "$REPO_DIR/bin/overpulse-recipe"
  cp "$BIN_DIR/overpulse-plugin" "$REPO_DIR/bin/overpulse-plugin"
  cp "$BIN_DIR/overpulse-sandbox" "$REPO_DIR/bin/overpulse-sandbox"
  cp "$HUB_DIR/server.py" "$HUB_DIR/index.html" "$HUB_DIR/mood_state.py" "$REPO_DIR/hub-ui/"
  cp "$CFG_DIR/nav-circle-overlay.html" "$REPO_DIR/hub-ui/nav-circle-overlay.html"
  AUTO="$HOME_DIR/overpulse-auto-repair.sh"
  if [ -f "$AUTO" ]; then
    cp "$AUTO" "$REPO_DIR/overpulse-auto-repair.sh"
  fi
  if [ -f "$ALLIN" ]; then
    cp "$ALLIN" "$REPO_DIR/overpulse-all-in.sh"
  fi
  (
    cd "$REPO_DIR"
    git add bin/overpulse bin/overpulse-hub-ui bin/overpulse-hub-scan bin/overpulse-supervisor bin/overpulse-pc-launch bin/overpulse-upgrade-manager bin/overpulse-os-patch bin/overpulse-os-package bin/overpulse-dev-profile bin/overpulse-dev-doctor bin/overpulse-super-optimize bin/overpulse-layout-patch bin/overpulse-hub-tune bin/overpulse-su-gate bin/overpulse-map-helper bin/overpulse-camera-helper bin/overpulse-device-care bin/overpulse-opencode bin/overpulse-bg-ai bin/overpulse-ai-fast bin/overpulse-ai-slot bin/overpulse-mood-drawer bin/overpulse-nav-circle bin/overpulse-ultron bin/overpulse-profile-pack bin/overpulse-game-handoff bin/overpulse-snapshot bin/overpulse-self-heal bin/overpulse-bench-loop bin/overpulse-recipe bin/overpulse-plugin bin/overpulse-sandbox hub-ui/server.py hub-ui/index.html hub-ui/mood_state.py hub-ui/nav-circle-overlay.html
    if [ -d config/overpulse ]; then git add config/overpulse; fi
    if [ -f overpulse-all-in.sh ]; then git add overpulse-all-in.sh; fi
    if [ -f overpulse-auto-repair.sh ]; then git add overpulse-auto-repair.sh; fi
    if git diff --cached --quiet; then
      echo "Repository already has the latest hub-ui files."
    else
      git commit -m "Add Overpulse v2.5 Hub UI, SSE logs, GGUF controls, and CLI routing" || true
      git pull --rebase origin main || echo "Pull/rebase check needed"
      git push -u origin main || echo "Push check needed (auth/token)"
    fi
  )
fi

echo "All done! Launch with: overpulse hub-ui --no-open &"
