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
