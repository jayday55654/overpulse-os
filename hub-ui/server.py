import argparse
import glob
import http.server
import json
import os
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
