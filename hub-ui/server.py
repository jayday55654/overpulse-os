import argparse
import glob
import http.server
import json
import os
import platform
import re
import shutil
import signal
import socketserver
import subprocess
import sys
import time
from pathlib import Path
from urllib.parse import urlparse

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
MAX_BODY = 65536
RESERVED_PORTS = (45157, 45158)
DECODER_TIMEOUT = 10
GAMES_SCAN_TIMEOUT = 15
GAME_CATALOG_FILE = STATE_DIR / "hub-catalog.json"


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
        data = json.loads(GAME_CATALOG_FILE.read_text(encoding="utf-8"))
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

    return {
        "guard_state": "BUSY" if guard_busy() else "CLEAR",
        "thermals": thermals[:6],
        "gguf_models": gguf_models,
        "boot_hub_enabled": BOOT_FLAG.exists(),
        "llama_running": llama_pid is not None,
        "llama_pid": llama_pid,
        "recent_logs": tail_log_lines(25),
        "device": collect_device_profile(),
    }


class OverpulseHandler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=str(HUB_ROOT), **kwargs)

    def _send_json(self, code, data):
        payload = json.dumps(data).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def do_GET(self):
        parsed = urlparse(self.path)
        if parsed.path == "/api/status":
            self._send_json(200, collect_telemetry())
            return

        if parsed.path == "/api/decoder":
            self._send_json(200, collect_decoder_capabilities())
            return

        if parsed.path == "/api/games":
            self._send_json(200, collect_games_catalog())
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

        if parsed.path == "/":
            self.path = "/index.html"
        return super().do_GET()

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
                if read_llama_pid() is not None:
                    self._send_json(409, {"ok": False, "error": "llama-server is already running", "telemetry": collect_telemetry()})
                    return
                STATE_DIR.mkdir(parents=True, exist_ok=True)
                WORKLOAD_FLAG.write_text(f"llama-server:{model_name}\n")
                try:
                    with open(STATE_DIR / "llama_server.log", "ab") as llama_log:
                        proc = subprocess.Popen(
                            ["llama-server", "-m", str(MODEL_DIR / model_name), "--host", LLAMA_HOST, "--port", str(LLAMA_PORT)],
                            stdout=llama_log,
                            stderr=subprocess.STDOUT,
                            start_new_session=True,
                        )
                except OSError as error:
                    WORKLOAD_FLAG.unlink(missing_ok=True)
                    self._send_json(500, {"ok": False, "error": f"Could not start llama-server: {error}"})
                    return
                LLAMA_PID_FILE.write_text(str(proc.pid))
                self._send_json(200, {"ok": True, "telemetry": collect_telemetry()})
                return

            if action == "stop":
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
