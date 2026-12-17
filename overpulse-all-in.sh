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
REPO_DIR="$HOME_DIR/overpulse-os-repo"
ROUTER="$BIN_DIR/overpulse"
LOG_FILE="$HOME_DIR/bgworker.log"
ALLIN="$HOME_DIR/overpulse-all-in.sh"

command -v python3 >/dev/null 2>&1 || { echo "python3 is required. Run: pkg install python" >&2; exit 1; }
mkdir -p "$BIN_DIR" "$WORKER_DIR" "$HUB_DIR" "$STATE_DIR" "$MODEL_DIR" "$CFG_DIR"
touch "$CFG_DIR/deepseek.env" "$LOG_FILE"
chmod 600 "$CFG_DIR/deepseek.env"
export PATH="$BIN_DIR:$PATH"

echo "=== [1/4] Writing Telemetry + SSE Logs + GGUF Server API ==="
cat <<'PYEOF' > "$HUB_DIR/server.py"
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
PYEOF
python3 -c 'import ast, sys; ast.parse(open(sys.argv[1], encoding="utf-8").read())' "$HUB_DIR/server.py"

cat <<'HTMLEOF' > "$HUB_DIR/index.html"
<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
  <title>Overpulse OS v2.5 — Android 18 Holographic Hub</title>
  <script src="https://www.gstatic.com/antigravity/web/dev/tailwindcss.min.js"></script>
  <style>
    * {
      box-sizing: border-box;
    }

    html, body {
      margin: 0;
      padding: 0;
      font-size: 14px;
    }

    /* Minimal fallback so tabs and drawers still work if the Tailwind CDN is offline */
    .hidden {
      display: none !important;
    }

    /* Spatial 3D holographic cards & glassmorphic surfaces */
    .op-stage {
      position: relative;
      overflow: hidden;
      min-height: 780px;
      border-radius: 28px;
      transition: background 0.55s ease, box-shadow 0.4s ease;
    }

    .op-stage.phone-frame {
      max-width: 440px;
      margin: 0 auto;
      border-radius: 42px;
      border: 6px solid color-mix(in srgb, var(--foreground) 16%, var(--border));
      box-shadow:
        0 28px 70px rgba(0, 0, 0, 0.35),
        inset 0 0 0 1px rgba(255, 255, 255, 0.14);
    }

    .op-stage.desktop-frame {
      max-width: 1180px;
      margin: 0 auto;
      border-radius: 28px;
      border: 1px solid color-mix(in srgb, var(--border) 80%, rgba(255, 255, 255, 0.2));
      box-shadow: 0 24px 64px rgba(0, 0, 0, 0.25);
    }

    .op-canvas {
      position: absolute;
      inset: 0;
      width: 100%;
      height: 100%;
      pointer-events: none;
      z-index: 0;
    }

    .op-aurora {
      position: absolute;
      inset: 0;
      pointer-events: none;
      z-index: 0;
      transition: opacity 0.5s ease, background 0.6s ease;
    }

    .op-layer {
      position: relative;
      z-index: 2;
    }

    /* Frosted adaptive glass card — guarantees high contrast in both host light and dark modes */
    .holo-card {
      position: relative;
      background: color-mix(in srgb, var(--card) 84%, transparent);
      backdrop-filter: blur(22px) saturate(145%);
      -webkit-backdrop-filter: blur(22px) saturate(145%);
      border: 1px solid color-mix(in srgb, var(--border) 72%, rgba(148, 226, 255, 0.35));
      border-radius: 22px;
      box-shadow:
        0 12px 32px rgba(0, 0, 0, 0.14),
        inset 0 1px 0 rgba(255, 255, 255, 0.22);
      transform-style: preserve-3d;
      transition: transform 0.22s cubic-bezier(0.22, 1, 0.36, 1),
                  box-shadow 0.25s ease,
                  border-color 0.25s ease,
                  background 0.25s ease;
      overflow: hidden;
    }

    .holo-card::before {
      content: "";
      position: absolute;
      inset: 0;
      border-radius: inherit;
      pointer-events: none;
      background: radial-gradient(
        420px circle at var(--mx, 50%) var(--my, 20%),
        rgba(120, 220, 255, 0.16),
        rgba(167, 139, 250, 0.06) 42%,
        transparent 70%
      );
      opacity: 0;
      transition: opacity 0.25s ease;
    }

    .holo-3d-on .holo-card:hover::before {
      opacity: 1;
    }

    .holo-pill {
      background: color-mix(in srgb, var(--card) 88%, transparent);
      backdrop-filter: blur(18px);
      -webkit-backdrop-filter: blur(18px);
      border: 1px solid color-mix(in srgb, var(--border) 78%, rgba(255, 255, 255, 0.24));
    }

    .qs-tile {
      position: relative;
      background: color-mix(in srgb, var(--card) 86%, transparent);
      backdrop-filter: blur(18px);
      -webkit-backdrop-filter: blur(18px);
      border: 1px solid color-mix(in srgb, var(--border) 75%, rgba(255, 255, 255, 0.2));
      border-radius: 20px;
      padding: 14px;
      text-align: left;
      cursor: pointer;
      transition: transform 0.2s ease, border-color 0.25s ease, box-shadow 0.25s ease, background 0.25s ease;
    }

    .qs-tile:hover {
      transform: translateY(-2px);
      border-color: var(--primary);
    }

    .qs-tile.is-active {
      background: color-mix(in srgb, var(--primary) 18%, var(--card) 84%);
      border-color: color-mix(in srgb, var(--primary) 65%, rgba(255, 255, 255, 0.3));
      box-shadow: 0 10px 26px color-mix(in srgb, var(--primary) 24%, transparent);
    }

    .qs-tile.is-warn {
      background: color-mix(in srgb, #f59e0b 18%, var(--card) 84%);
      border-color: rgba(245, 158, 11, 0.65);
      box-shadow: 0 10px 26px rgba(245, 158, 11, 0.2);
    }

    .qs-tile.is-danger {
      background: color-mix(in srgb, #ef4444 18%, var(--card) 84%);
      border-color: rgba(239, 68, 68, 0.65);
    }

    .game-cover-art {
      position: relative;
      overflow: hidden;
      border-radius: 16px;
    }

    .game-cover-art::after {
      content: "";
      position: absolute;
      inset: 0;
      background: linear-gradient(135deg, rgba(255,255,255,0.22) 0%, transparent 45%, rgba(0,0,0,0.28) 100%);
      pointer-events: none;
    }

    .pulse-ring {
      animation: opPulse 2.4s cubic-bezier(0.4, 0, 0.6, 1) infinite;
    }

    @keyframes opPulse {
      0%, 100% { opacity: 1; transform: scale(1); }
      50% { opacity: 0.45; transform: scale(1.18); }
    }

    .holo-grid-floor {
      position: absolute;
      left: -20%;
      right: -20%;
      bottom: -40px;
      height: 220px;
      background-image:
        linear-gradient(to right, rgba(56, 189, 248, 0.18) 1px, transparent 1px),
        linear-gradient(to bottom, rgba(56, 189, 248, 0.18) 1px, transparent 1px);
      background-size: 38px 38px;
      transform: perspective(420px) rotateX(64deg);
      mask-image: linear-gradient(to top, rgba(0,0,0,0.85), transparent);
      -webkit-mask-image: linear-gradient(to top, rgba(0,0,0,0.85), transparent);
      pointer-events: none;
      z-index: 1;
    }

    .scrollbar-thin::-webkit-scrollbar {
      width: 6px;
      height: 6px;
    }

    .scrollbar-thin::-webkit-scrollbar-thumb {
      background: color-mix(in srgb, var(--muted-foreground) 35%, transparent);
      border-radius: 999px;
    }

    /* Enforce 12px minimum readable typography floor */
    .min-readable {
      font-size: 12px;
      line-height: 1.4;
    }
  </style>
</head>
<body class="bg-[var(--background)] text-[var(--foreground)] antialiased p-3 sm:p-5">

  <!-- Top Frame & Wallpaper Quick Toolbar (Outside Phone/OS Frame for Instant Exploration) -->
  <div class="max-w-[1180px] mx-auto mb-3 flex flex-wrap items-center justify-between gap-2">
    <div class="flex items-center gap-2">
      <span class="holo-pill inline-flex items-center gap-2 px-3 py-1.5 rounded-full text-xs font-semibold">
        <span class="w-2.5 h-2.5 rounded-full bg-emerald-400 pulse-ring"></span>
        <span>Overpulse OS v2.5 Preview</span>
      </span>
      <span class="text-xs text-[var(--muted-foreground)] hidden sm:inline">
        Interactive Android 18 Holographic UI • Run <code class="px-1.5 py-0.5 rounded bg-[var(--secondary)] text-[var(--foreground)] font-mono">overpulse hub-ui</code> for live device mode
      </span>
    </div>

    <div class="flex items-center gap-2">
      <button id="btnDeviceMode" type="button" class="holo-pill px-3 py-1.5 rounded-full text-xs font-medium hover:border-[var(--primary)] transition cursor-pointer">
        Switch to Phone View
      </button>
      <button id="btnOpenWallpapers" type="button" class="holo-pill px-3 py-1.5 rounded-full text-xs font-medium hover:border-[var(--primary)] transition cursor-pointer">
        Wallpapers (6)
      </button>
    </div>
  </div>

  <!-- Main OS Stage -->
  <div id="opStage" class="op-stage desktop-frame holo-3d-on">
    <div id="opAurora" class="op-aurora"></div>
    <canvas id="opCanvas" class="op-canvas"></canvas>
    <div id="opGridFloor" class="holo-grid-floor opacity-60"></div>

    <div class="op-layer flex flex-col min-h-[760px] justify-between p-4 sm:p-6 gap-4">

      <!-- Android 18 Holographic Status Bar -->
      <header class="flex flex-wrap items-center justify-between gap-3">
        <div class="holo-pill flex items-center gap-3 px-4 py-2 rounded-full">
          <div class="w-7 h-7 rounded-full flex items-center justify-center bg-[var(--primary)] text-[var(--primary-foreground)] font-bold text-xs shadow">
            OP
          </div>
          <div>
            <div class="text-xs font-bold tracking-wide flex items-center gap-2">
              <span>OVERPULSE 18</span>
              <span id="statusClock" class="font-mono text-[var(--muted-foreground)]">14:30</span>
            </div>
            <div class="text-xs text-[var(--muted-foreground)]">User-Space Runtime • No Root</div>
          </div>
        </div>

        <div class="flex flex-wrap items-center gap-2">
          <!-- Guard Status Pill -->
          <div id="pillGuard" class="holo-pill flex items-center gap-2 px-3.5 py-2 rounded-full text-xs font-semibold">
            <span id="dotGuard" class="w-2.5 h-2.5 rounded-full bg-emerald-400"></span>
            <span id="labelGuard">GUARD: CLEAR</span>
          </div>
          <!-- Worker Pill -->
          <div id="pillWorker" class="holo-pill flex items-center gap-2 px-3.5 py-2 rounded-full text-xs font-semibold">
            <span id="dotWorker" class="w-2.5 h-2.5 rounded-full bg-sky-400 pulse-ring"></span>
            <span id="labelWorker">BGWORKER: RUNNING</span>
          </div>
          <!-- Wallpaper Pill -->
          <button id="btnCycleWallpaper" type="button" class="holo-pill px-3.5 py-2 rounded-full text-xs font-semibold hover:border-[var(--primary)] transition cursor-pointer">
            Theme: <span id="labelWallpaperName">Holo Prism 18</span>
          </button>
        </div>
      </header>

      <!-- Active Game / Priority Overlay Banner (Appears when launching a Play or SteamOS game) -->
      <div id="activeGameBanner" class="hidden holo-card p-4 border-amber-400/60">
        <div class="flex flex-wrap items-center justify-between gap-3">
          <div class="flex items-center gap-3">
            <div id="activeGameBadge" class="w-11 h-11 rounded-2xl flex items-center justify-center font-bold text-sm bg-amber-500/20 text-amber-400 border border-amber-400/40">
              PLAY
            </div>
            <div>
              <div class="text-sm font-bold flex items-center gap-2">
                <span id="activeGameTitle">Game Running</span>
                <span class="px-2 py-0.5 rounded-full text-xs bg-amber-500/20 text-amber-300 border border-amber-400/40">active_workload ENGAGED</span>
              </div>
              <div id="activeGameCmd" class="text-xs text-[var(--muted-foreground)] font-mono mt-0.5">
                overpulse game-launcher ...
              </div>
            </div>
          </div>
          <div class="flex items-center gap-2">
            <span id="activeGameTimer" class="text-xs font-mono px-3 py-1.5 rounded-full bg-[var(--secondary)]">00:00</span>
            <button id="btnExitGame" type="button" class="px-4 py-2 rounded-xl text-xs font-semibold bg-rose-500 text-white hover:bg-rose-600 transition cursor-pointer">
              Exit Game &amp; Release Guard
            </button>
          </div>
        </div>
      </div>

      <!-- Wallpaper Picker Drawer (Collapsible) -->
      <section id="wallpaperDrawer" class="hidden holo-card p-4">
        <div class="flex items-center justify-between mb-3">
          <div>
            <h2 class="text-sm font-bold">Android 18 Holographic Wallpaper Studio</h2>
            <p class="text-xs text-[var(--muted-foreground)]">Switch live 3D shaders and depth styles anytime — preference saves automatically.</p>
          </div>
          <button id="btnCloseWallpapers" type="button" class="px-3 py-1.5 rounded-xl text-xs font-medium bg-[var(--secondary)] hover:opacity-90 cursor-pointer">
            Done
          </button>
        </div>
        <div id="wallpaperGrid" class="grid grid-cols-2 sm:grid-cols-3 lg:grid-cols-6 gap-2.5"></div>
      </section>

      <!-- Main Tab Viewport -->
      <main id="mainContent" class="flex-1">

        <!-- TAB 1: CONTROL CENTER -->
        <section id="tab-control" class="space-y-4">

          <!-- Friendly Plain-English Health Hero Card -->
          <div class="holo-card p-5" data-tilt>
            <div class="flex flex-col lg:flex-row lg:items-center justify-between gap-4">
              <div class="space-y-1.5">
                <div class="inline-flex items-center gap-2 text-xs font-semibold text-[var(--primary)]">
                  <span>FRIENDLY CONTROL CENTER</span>
                  <span>•</span>
                  <span id="heroArch">aarch64 / ARM64</span>
                </div>
                <h1 id="heroHeadline" class="text-xl sm:text-2xl font-bold tracking-tight">
                  System Clear &amp; Protected
                </h1>
                <p id="heroSubtext" class="text-xs sm:text-sm text-[var(--muted-foreground)] max-w-2xl">
                  Background worker <code class="font-mono">bgworker</code> is quietly active inside <code class="font-mono">tmux</code> with wake-lock enabled. It automatically steps aside whenever you launch a Google Play game, SteamOS title, or AI job.
                </p>
              </div>

              <!-- 3D Telemetry Ring Cluster -->
              <div class="flex flex-wrap items-center gap-4">
                <div class="flex items-center gap-3 px-4 py-3 rounded-2xl bg-[var(--secondary)]/60 border border-[var(--border)]">
                  <svg class="w-14 h-14 -rotate-90" viewBox="0 0 64 64">
                    <circle cx="32" cy="32" r="26" fill="none" stroke="currentColor" stroke-width="6" class="opacity-15" />
                    <circle id="ramRing" cx="32" cy="32" r="26" fill="none" stroke="var(--primary)" stroke-width="6" stroke-linecap="round" stroke-dasharray="163.36" stroke-dashoffset="52" />
                  </svg>
                  <div>
                    <div class="text-xs text-[var(--muted-foreground)]">Free RAM</div>
                    <div id="ramValue" class="text-base font-bold font-mono">4,820 MB</div>
                    <div id="ramTotal" class="text-xs text-[var(--muted-foreground)]">of 8,192 MB</div>
                  </div>
                </div>

                <div class="flex items-center gap-3 px-4 py-3 rounded-2xl bg-[var(--secondary)]/60 border border-[var(--border)]">
                  <div class="w-11 h-11 rounded-2xl flex items-center justify-center bg-[var(--primary)]/15 text-[var(--primary)] font-bold text-sm">
                    AI
                  </div>
                  <div>
                    <div class="text-xs text-[var(--muted-foreground)]">Local LLM</div>
                    <div id="llmValue" class="text-base font-bold">LLAMA_CPP: yes</div>
                    <div class="text-xs text-[var(--muted-foreground)]">aicore router ready</div>
                  </div>
                </div>
              </div>
            </div>
          </div>

          <!-- Android 18 Quick Settings Tiles -->
          <div>
            <div class="flex items-center justify-between mb-2.5 px-1">
              <h2 class="text-sm font-bold">Quick Settings</h2>
              <span class="text-xs text-[var(--muted-foreground)]">Tap any tile to toggle or trigger</span>
            </div>
            <div id="qsGrid" class="grid grid-cols-2 sm:grid-cols-3 lg:grid-cols-6 gap-3">
              <!-- Tile 1: Background Worker -->
              <button id="tileWorker" type="button" class="qs-tile is-active">
                <div class="flex items-center justify-between mb-2">
                  <span class="w-8 h-8 rounded-xl bg-[var(--primary)]/20 text-[var(--primary)] flex items-center justify-center font-bold text-xs">TMX</span>
                  <span id="badgeWorker" class="text-xs font-semibold text-emerald-400">ON</span>
                </div>
                <div class="text-sm font-bold">Always-On Worker</div>
                <div id="descWorker" class="text-xs text-[var(--muted-foreground)] mt-0.5">tmux: bgworker</div>
              </button>

              <!-- Tile 2: Wake Lock -->
              <button id="tileWakeLock" type="button" class="qs-tile is-active">
                <div class="flex items-center justify-between mb-2">
                  <span class="w-8 h-8 rounded-xl bg-[var(--primary)]/20 text-[var(--primary)] flex items-center justify-center font-bold text-xs">WAK</span>
                  <span id="badgeWake" class="text-xs font-semibold text-emerald-400">ON</span>
                </div>
                <div class="text-sm font-bold">Wake Lock</div>
                <div class="text-xs text-[var(--muted-foreground)] mt-0.5">termux-wake-lock</div>
              </button>

              <!-- Tile 3: Priority Guard -->
              <button id="tileGuard" type="button" class="qs-tile">
                <div class="flex items-center justify-between mb-2">
                  <span class="w-8 h-8 rounded-xl bg-amber-500/20 text-amber-400 flex items-center justify-center font-bold text-xs">GRD</span>
                  <span id="badgeGuard" class="text-xs font-semibold text-[var(--muted-foreground)]">CLEAR</span>
                </div>
                <div class="text-sm font-bold">Game / AI Guard</div>
                <div id="descGuard" class="text-xs text-[var(--muted-foreground)] mt-0.5">active_workload off</div>
              </button>

              <!-- Tile 4: Hardware & AI Scan -->
              <button id="tileScan" type="button" class="qs-tile">
                <div class="flex items-center justify-between mb-2">
                  <span class="w-8 h-8 rounded-xl bg-sky-500/20 text-sky-400 flex items-center justify-center font-bold text-xs">HAL</span>
                  <span class="text-xs font-semibold text-[var(--primary)]">SCAN</span>
                </div>
                <div class="text-sm font-bold">Scan Hardware</div>
                <div class="text-xs text-[var(--muted-foreground)] mt-0.5">hal-detect + caps</div>
              </button>

              <!-- Tile 5: 3D Holo Motion -->
              <button id="tileHolo3D" type="button" class="qs-tile is-active">
                <div class="flex items-center justify-between mb-2">
                  <span class="w-8 h-8 rounded-xl bg-violet-500/20 text-violet-400 flex items-center justify-center font-bold text-xs">3D</span>
                  <span id="badgeHolo" class="text-xs font-semibold text-emerald-400">ON</span>
                </div>
                <div class="text-sm font-bold">3D Holo Motion</div>
                <div class="text-xs text-[var(--muted-foreground)] mt-0.5">Depth tilt &amp; shader</div>
              </button>

              <!-- Tile 6: Trim Logs & Reset Lock -->
              <button id="tileTrim" type="button" class="qs-tile">
                <div class="flex items-center justify-between mb-2">
                  <span class="w-8 h-8 rounded-xl bg-emerald-500/20 text-emerald-400 flex items-center justify-center font-bold text-xs">CLN</span>
                  <span id="badgeLogLines" class="text-xs font-semibold text-[var(--muted-foreground)]">14 ln</span>
                </div>
                <div class="text-sm font-bold">Clean &amp; Unlock</div>
                <div class="text-xs text-[var(--muted-foreground)] mt-0.5">overpulse trim</div>
              </button>
            </div>
          </div>

          <!-- Two-Column Insights: Guard Files + Quick Game Jump -->
          <div class="grid grid-cols-1 lg:grid-cols-2 gap-4">
            <div class="holo-card p-5 space-y-3" data-tilt>
              <div class="flex items-center justify-between">
                <h3 class="text-sm font-bold">Runtime Guards &amp; Paths</h3>
                <button id="btnRunSysGuard" type="button" class="px-3 py-1.5 rounded-xl text-xs font-semibold bg-[var(--primary)] text-[var(--primary-foreground)] hover:opacity-90 cursor-pointer">
                  Run sys-guard
                </button>
              </div>
              <div class="space-y-2 text-xs">
                <div class="flex items-center justify-between p-2.5 rounded-xl bg-[var(--secondary)]/60 border border-[var(--border)]">
                  <div>
                    <div class="font-semibold">Worker Lock</div>
                    <div class="font-mono text-[var(--muted-foreground)]">~/overpulse-check/overpulse.lock</div>
                  </div>
                  <button id="btnToggleLock" type="button" class="px-2.5 py-1 rounded-lg bg-[var(--card)] border border-[var(--border)] font-semibold cursor-pointer">
                    <span id="stateLockFile">ABSENT</span>
                  </button>
                </div>
                <div class="flex items-center justify-between p-2.5 rounded-xl bg-[var(--secondary)]/60 border border-[var(--border)]">
                  <div>
                    <div class="font-semibold">Active Workload Flag</div>
                    <div class="font-mono text-[var(--muted-foreground)]">~/.local/state/aicore/active_workload</div>
                  </div>
                  <span id="stateBusyFile" class="px-2.5 py-1 rounded-lg bg-[var(--card)] border border-[var(--border)] font-semibold">ABSENT</span>
                </div>
                <div class="flex items-center justify-between p-2.5 rounded-xl bg-[var(--secondary)]/60 border border-[var(--border)]">
                  <div>
                    <div class="font-semibold">Last sys-guard Sample</div>
                    <div id="lastSysGuard" class="font-mono text-[var(--muted-foreground)]">Ready to sample free RAM</div>
                  </div>
                </div>
              </div>
            </div>

            <div class="holo-card p-5 space-y-3" data-tilt>
              <div class="flex items-center justify-between">
                <div>
                  <h3 class="text-sm font-bold">Unified Game Hub Quick Launch</h3>
                  <p class="text-xs text-[var(--muted-foreground)]">Auto-wraps every launch with <code class="font-mono">overpulse game-launcher</code></p>
                </div>
                <button id="btnJumpGames" type="button" class="px-3 py-1.5 rounded-xl text-xs font-semibold bg-[var(--secondary)] hover:border-[var(--primary)] border border-[var(--border)] cursor-pointer">
                  Open Hub
                </button>
              </div>
              <div id="quickGameList" class="grid grid-cols-1 sm:grid-cols-2 gap-2.5"></div>
            </div>
          </div>
        </section>

        <!-- TAB 2: UNIFIED GAME HUB (GOOGLE PLAY + STEAMOS) -->
        <section id="tab-games" class="hidden space-y-4">

          <!-- Featured 3D Coverflow / Hero Banner -->
          <div id="featuredGameCard" class="holo-card p-5" data-tilt>
            <div class="flex flex-col md:flex-row md:items-center justify-between gap-4">
              <div class="space-y-2">
                <div class="flex flex-wrap items-center gap-2">
                  <span class="px-2.5 py-1 rounded-full text-xs font-bold bg-[var(--primary)] text-[var(--primary-foreground)]">
                    UNIFIED GAME HUB
                  </span>
                  <span id="featuredPlatform" class="px-2.5 py-1 rounded-full text-xs font-semibold bg-[var(--secondary)] border border-[var(--border)]">
                    SteamOS / Proton
                  </span>
                  <span class="px-2.5 py-1 rounded-full text-xs font-semibold bg-emerald-500/15 text-emerald-400 border border-emerald-400/30">
                    Auto Guard Protection
                  </span>
                </div>
                <h2 id="featuredTitle" class="text-xl sm:text-2xl font-bold">Hades II — SteamOS Deck Preset</h2>
                <p id="featuredDesc" class="text-xs sm:text-sm text-[var(--muted-foreground)] max-w-xl">
                  Launches inside <code class="font-mono">overpulse game-launcher</code> so <code class="font-mono">bgworker</code> pauses cleanly and your device dedicates memory &amp; thermal headroom to gameplay.
                </p>
                <div class="flex flex-wrap items-center gap-2 pt-1">
                  <button id="btnLaunchFeatured" type="button" class="px-5 py-2.5 rounded-xl text-xs font-bold bg-[var(--primary)] text-[var(--primary-foreground)] hover:opacity-90 shadow cursor-pointer">
                    Play Now (Engage Guard)
                  </button>
                  <div class="flex items-center gap-1 p-1 rounded-xl bg-[var(--secondary)] border border-[var(--border)]">
                    <button data-profile="Eco" type="button" class="perf-btn px-2.5 py-1 rounded-lg text-xs font-semibold cursor-pointer">Eco</button>
                    <button data-profile="Balanced" type="button" class="perf-btn px-2.5 py-1 rounded-lg text-xs font-semibold bg-[var(--primary)] text-[var(--primary-foreground)] cursor-pointer">Balanced</button>
                    <button data-profile="Turbo" type="button" class="perf-btn px-2.5 py-1 rounded-lg text-xs font-semibold cursor-pointer">Turbo</button>
                  </div>
                </div>
              </div>

              <!-- 3D Mini Deck Telemetry Card -->
              <div class="p-4 rounded-2xl bg-[var(--secondary)]/70 border border-[var(--border)] min-w-[230px] space-y-2">
                <div class="flex items-center justify-between text-xs">
                  <span class="text-[var(--muted-foreground)]">Profile</span>
                  <span id="perfProfileLabel" class="font-bold text-[var(--primary)]">Balanced</span>
                </div>
                <div class="flex items-center justify-between text-xs">
                  <span class="text-[var(--muted-foreground)]">Available RAM</span>
                  <span id="gameHeadroomRam" class="font-mono font-bold">4,820 MB</span>
                </div>
                <div class="flex items-center justify-between text-xs">
                  <span class="text-[var(--muted-foreground)]">Background Worker</span>
                  <span id="gameWorkerRule" class="font-semibold">Auto-Pause on Play</span>
                </div>
                <div class="flex items-center justify-between text-xs">
                  <span class="text-[var(--muted-foreground)]">Wrapper</span>
                  <span class="font-mono">game-launcher</span>
                </div>
              </div>
            </div>
          </div>

          <!-- Platform Filter & Add Custom Game -->
          <div class="flex flex-wrap items-center justify-between gap-3">
            <div class="flex flex-wrap items-center gap-2">
              <button data-filter="all" type="button" class="filter-btn px-4 py-2 rounded-full text-xs font-semibold bg-[var(--primary)] text-[var(--primary-foreground)] cursor-pointer">
                All Libraries
              </button>
              <button data-filter="play" type="button" class="filter-btn px-4 py-2 rounded-full text-xs font-semibold holo-pill cursor-pointer">
                Google Play (Android)
              </button>
              <button data-filter="steamos" type="button" class="filter-btn px-4 py-2 rounded-full text-xs font-semibold holo-pill cursor-pointer">
                SteamOS / Proton / Winlator
              </button>
            </div>
            <button id="btnToggleAddGame" type="button" class="px-4 py-2 rounded-full text-xs font-semibold bg-[var(--secondary)] border border-[var(--border)] hover:border-[var(--primary)] cursor-pointer">
              + Add Play / SteamOS Game
            </button>
          </div>

          <!-- Add Game Form (Hidden by Default) -->
          <form id="addGameForm" class="hidden holo-card p-4 space-y-3">
            <div class="text-sm font-bold">Add Game to Unified Hub</div>
            <div class="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-4 gap-3">
              <input id="newGameTitle" type="text" required placeholder="Game Title (e.g. Balatro)" class="px-3 py-2 rounded-xl text-xs bg-[var(--secondary)] border border-[var(--border)] text-[var(--foreground)]" />
              <select id="newGamePlatform" class="px-3 py-2 rounded-xl text-xs bg-[var(--secondary)] border border-[var(--border)] text-[var(--foreground)]">
                <option value="play">Google Play (Android)</option>
                <option value="steamos">SteamOS / Proton / Box64</option>
              </select>
              <input id="newGameEngine" type="text" placeholder="Runtime (e.g. Vulkan / Winlator)" class="px-3 py-2 rounded-xl text-xs bg-[var(--secondary)] border border-[var(--border)] text-[var(--foreground)]" />
              <input id="newGameCmd" type="text" required placeholder="Package or command (e.g. com.playstack.balatro)" class="px-3 py-2 rounded-xl text-xs font-mono bg-[var(--secondary)] border border-[var(--border)] text-[var(--foreground)]" />
            </div>
            <div class="flex items-center gap-2">
              <button type="submit" class="px-4 py-2 rounded-xl text-xs font-bold bg-[var(--primary)] text-[var(--primary-foreground)] cursor-pointer">
                Save to Library
              </button>
              <button id="btnCancelAddGame" type="button" class="px-4 py-2 rounded-xl text-xs font-semibold bg-[var(--secondary)] cursor-pointer">
                Cancel
              </button>
            </div>
          </form>

          <!-- Unified Library Grid -->
          <div id="gamesGrid" class="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 gap-4"></div>
        </section>

        <!-- TAB 3: AI CORE, DEEPSEEK & TERMUX HOOKS -->
        <section id="tab-ai" class="hidden space-y-4">
          <div class="grid grid-cols-1 lg:grid-cols-2 gap-4">
            <!-- DeepSeek Credentials Vault -->
            <div class="holo-card p-5 space-y-3" data-tilt>
              <div class="flex items-center justify-between">
                <div>
                  <h2 class="text-sm font-bold">DeepSeek Credentials Vault</h2>
                  <p class="text-xs text-[var(--muted-foreground)] font-mono">~/.config/overpulse/deepseek.env</p>
                </div>
                <span class="px-2.5 py-1 rounded-full text-xs font-semibold bg-emerald-500/15 text-emerald-400 border border-emerald-400/30">
                  chmod 600
                </span>
              </div>
              <div class="space-y-2">
                <label for="deepseekInput" class="block text-xs font-semibold text-[var(--muted-foreground)]">DEEPSEEK_API_KEY</label>
                <div class="flex gap-2">
                  <input id="deepseekInput" type="password" value="" placeholder="Stored in ~/.config/overpulse/deepseek.env" class="flex-1 px-3 py-2 rounded-xl text-xs font-mono bg-[var(--secondary)] border border-[var(--border)] text-[var(--foreground)]" />
                  <button id="btnToggleKeyVis" type="button" class="px-3 py-2 rounded-xl text-xs font-semibold bg-[var(--secondary)] border border-[var(--border)] cursor-pointer">
                    Show
                  </button>
                </div>
                <div class="flex items-center justify-between pt-1">
                  <span id="deepseekStatus" class="text-xs text-[var(--muted-foreground)]">Private key stored with user-only read/write (600)</span>
                  <button id="btnSaveDeepseek" type="button" class="px-4 py-2 rounded-xl text-xs font-bold bg-[var(--primary)] text-[var(--primary-foreground)] cursor-pointer">
                    Save Key
                  </button>
                </div>
              </div>
            </div>

            <!-- AI Autopilot & Capabilities -->
            <div class="holo-card p-5 space-y-3" data-tilt>
              <div class="flex items-center justify-between">
                <div>
                  <h2 class="text-sm font-bold">AICore &amp; Local LLM Autopilot</h2>
                  <p class="text-xs text-[var(--muted-foreground)]">Runs heavy AI workloads safely via <code class="font-mono">overpulse autopilot</code></p>
                </div>
                <span id="badgeLlama" class="px-2.5 py-1 rounded-full text-xs font-semibold bg-[var(--secondary)] border border-[var(--border)]">
                  llama.cpp: ready
                </span>
              </div>
              <div class="flex gap-2">
                <input id="autopilotCmdInput" type="text" value="llama-cli -m model.gguf -p 'System check'" class="flex-1 px-3 py-2 rounded-xl text-xs font-mono bg-[var(--secondary)] border border-[var(--border)] text-[var(--foreground)]" />
                <button id="btnRunAutopilot" type="button" class="px-4 py-2 rounded-xl text-xs font-bold bg-[var(--primary)] text-[var(--primary-foreground)] cursor-pointer">
                  Run
                </button>
              </div>
              <div id="autopilotResult" class="text-xs text-[var(--muted-foreground)] p-2.5 rounded-xl bg-[var(--secondary)]/60 border border-[var(--border)]">
                Tip: Autopilot engages <code class="font-mono">active_workload</code> while your AI task executes, then releases it automatically on exit.
              </div>
            </div>
          </div>

          <!-- Local GGUF Model Control (Live llama-server) -->
          <div class="holo-card p-5 space-y-3" data-tilt>
            <div class="flex flex-wrap items-center justify-between gap-2">
              <div>
                <h2 class="text-sm font-bold">Local GGUF Model Server</h2>
                <p class="text-xs text-[var(--muted-foreground)]">Models in <code class="font-mono">~/.local/share/aicore</code> • <code class="font-mono">llama-server</code> on 127.0.0.1:8081</p>
              </div>
              <span id="opLlamaState" class="px-2.5 py-1 rounded-full text-xs font-semibold bg-[var(--secondary)] border border-[var(--border)]">
                STOPPED
              </span>
            </div>
            <div class="flex flex-wrap gap-2">
              <select id="opModelSelect" class="flex-1 min-w-[180px] px-3 py-2 rounded-xl text-xs bg-[var(--secondary)] border border-[var(--border)] text-[var(--foreground)]">
                <option value="">Scanning .gguf models...</option>
              </select>
              <button id="opStartLlama" type="button" class="px-4 py-2 rounded-xl text-xs font-bold bg-[var(--primary)] text-[var(--primary-foreground)] cursor-pointer">
                Start llama-server
              </button>
              <button id="opStopLlama" type="button" class="px-4 py-2 rounded-xl text-xs font-semibold bg-[var(--secondary)] border border-[var(--border)] cursor-pointer">
                Stop
              </button>
            </div>
            <div id="opLlamaMsg" class="text-xs text-[var(--muted-foreground)] p-2.5 rounded-xl bg-[var(--secondary)]/60 border border-[var(--border)]">
              Pick a .gguf model and start the local AI server.
            </div>
          </div>

          <!-- Termux Boot & Widget Ecosystem -->
          <div class="holo-card p-5 space-y-3" data-tilt>
            <div class="flex flex-wrap items-center justify-between gap-2">
              <div>
                <h2 class="text-sm font-bold">Termux User-Space Hooks &amp; Canonical Paths</h2>
                <p class="text-xs text-[var(--muted-foreground)]">Zero root, zero system partition changes — strictly inside <code class="font-mono">$HOME</code></p>
              </div>
              <span class="px-3 py-1 rounded-full text-xs font-semibold bg-[var(--secondary)] border border-[var(--border)]">
                Boot + Widget Ready
              </span>
            </div>
            <div class="grid grid-cols-1 md:grid-cols-3 gap-3 text-xs">
              <div class="p-3.5 rounded-2xl bg-[var(--secondary)]/60 border border-[var(--border)] space-y-1">
                <div class="font-bold">Termux:Boot Hook</div>
                <div class="font-mono text-[var(--muted-foreground)] break-all">~/.termux/boot/overpulse.sh</div>
                <div class="text-emerald-400 font-semibold pt-1">Registered (chmod 755)</div>
              </div>
              <div class="p-3.5 rounded-2xl bg-[var(--secondary)]/60 border border-[var(--border)] space-y-1">
                <div class="font-bold">Termux:Widget Shortcuts</div>
                <div class="font-mono text-[var(--muted-foreground)]">overpulse-start.sh • status.sh • hub.sh</div>
                <div class="text-emerald-400 font-semibold pt-1">Ready in ~/.shortcuts</div>
              </div>
              <div class="p-3.5 rounded-2xl bg-[var(--secondary)]/60 border border-[var(--border)] space-y-1">
                <div class="font-bold">CLI &amp; Worker Root</div>
                <div class="font-mono text-[var(--muted-foreground)]">~/bin/overpulse • ~/overpulse-worker</div>
                <div class="text-sky-400 font-semibold pt-1">bash -n verified</div>
              </div>
            </div>
          </div>
        </section>

        <!-- TAB 4: LIVE LOGS & CLI -->
        <section id="tab-logs" class="hidden space-y-4">
          <div class="holo-card p-5 space-y-3">
            <div class="flex flex-wrap items-center justify-between gap-2">
              <div>
                <h2 class="text-sm font-bold">Live Worker Log (<code class="font-mono">~/bgworker.log</code>)</h2>
                <p class="text-xs text-[var(--muted-foreground)]">Auto-capped at 500 lines • Shows real guard skips &amp; heartbeats</p>
              </div>
              <div class="flex flex-wrap items-center gap-2">
                <button data-logfilter="ALL" type="button" class="log-filter-btn px-3 py-1.5 rounded-xl text-xs font-semibold bg-[var(--primary)] text-[var(--primary-foreground)] cursor-pointer">All</button>
                <button data-logfilter="OK" type="button" class="log-filter-btn px-3 py-1.5 rounded-xl text-xs font-semibold bg-[var(--secondary)] cursor-pointer">OK</button>
                <button data-logfilter="SKIP" type="button" class="log-filter-btn px-3 py-1.5 rounded-xl text-xs font-semibold bg-[var(--secondary)] cursor-pointer">SKIP</button>
                <button id="btnTrimLogsTab" type="button" class="px-3 py-1.5 rounded-xl text-xs font-semibold bg-emerald-500/20 text-emerald-400 border border-emerald-400/30 cursor-pointer">
                  Trim &amp; Clear Lock
                </button>
              </div>
            </div>

            <div id="logConsole" class="h-64 overflow-y-auto scrollbar-thin p-3.5 rounded-2xl bg-[var(--secondary)]/70 border border-[var(--border)] font-mono text-xs space-y-1"></div>

            <!-- Interactive Overpulse CLI Runner -->
            <div class="pt-1 space-y-2">
              <div class="flex flex-wrap items-center gap-2">
                <span class="text-xs font-bold">Quick Commands:</span>
                <button data-clicmd="hud" type="button" class="cli-chip px-2.5 py-1 rounded-lg text-xs font-mono bg-[var(--secondary)] border border-[var(--border)] hover:border-[var(--primary)] cursor-pointer">overpulse hud</button>
                <button data-clicmd="hal-detect" type="button" class="cli-chip px-2.5 py-1 rounded-lg text-xs font-mono bg-[var(--secondary)] border border-[var(--border)] hover:border-[var(--primary)] cursor-pointer">hal-detect</button>
                <button data-clicmd="caps-check" type="button" class="cli-chip px-2.5 py-1 rounded-lg text-xs font-mono bg-[var(--secondary)] border border-[var(--border)] hover:border-[var(--primary)] cursor-pointer">caps-check</button>
                <button data-clicmd="sys-guard" type="button" class="cli-chip px-2.5 py-1 rounded-lg text-xs font-mono bg-[var(--secondary)] border border-[var(--border)] hover:border-[var(--primary)] cursor-pointer">sys-guard</button>
                <button data-clicmd="trim" type="button" class="cli-chip px-2.5 py-1 rounded-lg text-xs font-mono bg-[var(--secondary)] border border-[var(--border)] hover:border-[var(--primary)] cursor-pointer">trim</button>
              </div>
              <pre id="cliOutput" class="p-3 rounded-xl bg-[var(--secondary)]/50 border border-[var(--border)] font-mono text-xs whitespace-pre-wrap text-[var(--foreground)]">Tap any command above to inspect Overpulse CLI output.</pre>
            </div>
          </div>
        </section>

      </main>

      <!-- Android 18 Bottom Floating Dock + Gesture Pill -->
      <footer class="space-y-2 pt-2">
        <nav class="holo-pill max-w-2xl mx-auto p-1.5 rounded-full grid grid-cols-4 gap-1 shadow-lg">
          <button data-tab="control" type="button" class="nav-btn py-2.5 px-2 rounded-full text-xs font-bold bg-[var(--primary)] text-[var(--primary-foreground)] transition cursor-pointer">
            Control
          </button>
          <button data-tab="games" type="button" class="nav-btn py-2.5 px-2 rounded-full text-xs font-bold text-[var(--muted-foreground)] hover:text-[var(--foreground)] transition cursor-pointer">
            Game Hub
          </button>
          <button data-tab="ai" type="button" class="nav-btn py-2.5 px-2 rounded-full text-xs font-bold text-[var(--muted-foreground)] hover:text-[var(--foreground)] transition cursor-pointer">
            AI &amp; Hooks
          </button>
          <button data-tab="logs" type="button" class="nav-btn py-2.5 px-2 rounded-full text-xs font-bold text-[var(--muted-foreground)] hover:text-[var(--foreground)] transition cursor-pointer">
            Logs &amp; CLI
          </button>
        </nav>
        <!-- Android Gesture Bar -->
        <div class="flex justify-center pt-1">
          <div class="w-32 h-1.5 rounded-full bg-[var(--foreground)] opacity-30"></div>
        </div>
      </footer>
    </div>
  </div>

  <!-- Toast Banner -->
  <div id="toast" class="fixed bottom-6 right-6 z-50 hidden holo-pill px-4 py-2.5 rounded-2xl text-xs font-semibold shadow-xl"></div>

  <script>
    (function () {
      const WALLPAPERS = [
        {
          id: "holo-prism",
          name: "Holo Prism 18",
          desc: "Iridescent Android 18 3D mesh",
          lightBg: "radial-gradient(circle at 18% 15%, rgba(56,189,248,0.28), transparent 45%), radial-gradient(circle at 82% 20%, rgba(168,85,247,0.24), transparent 48%), radial-gradient(circle at 50% 85%, rgba(34,211,238,0.2), transparent 50%), linear-gradient(135deg, #e8f4ff 0%, #f1ecff 50%, #e6fbff 100%)",
          darkBg: "radial-gradient(circle at 18% 15%, rgba(56,189,248,0.34), transparent 45%), radial-gradient(circle at 82% 20%, rgba(168,85,247,0.30), transparent 48%), radial-gradient(circle at 50% 85%, rgba(16,185,129,0.18), transparent 50%), linear-gradient(135deg, #060b18 0%, #0d132b 52%, #071926 100%)",
          particleRGB: "56, 189, 248",
          accentRGB: "168, 85, 247",
          showGrid: true
        },
        {
          id: "adaptive-os",
          name: "Adaptive OS",
          desc: "Matches host theme tokens",
          lightBg: "radial-gradient(circle at 20% 20%, color-mix(in srgb, var(--primary) 18%, transparent), transparent 55%), linear-gradient(160deg, var(--background), var(--secondary))",
          darkBg: "radial-gradient(circle at 20% 20%, color-mix(in srgb, var(--primary) 24%, transparent), transparent 55%), linear-gradient(160deg, var(--background), var(--secondary))",
          particleRGB: "125, 211, 252",
          accentRGB: "99, 102, 241",
          showGrid: false
        },
        {
          id: "nebula-aurora",
          name: "Nebula Aurora",
          desc: "Cosmic bioluminescent wave",
          lightBg: "radial-gradient(circle at 25% 15%, rgba(16,185,129,0.28), transparent 48%), radial-gradient(circle at 75% 75%, rgba(99,102,241,0.26), transparent 50%), linear-gradient(145deg, #e7fbf5 0%, #eae9ff 100%)",
          darkBg: "radial-gradient(circle at 25% 15%, rgba(16,185,129,0.35), transparent 48%), radial-gradient(circle at 75% 75%, rgba(99,102,241,0.35), transparent 50%), linear-gradient(145deg, #031317 0%, #0c0a26 100%)",
          particleRGB: "52, 211, 153",
          accentRGB: "129, 140, 248",
          showGrid: false
        },
        {
          id: "cyber-grid",
          name: "Cyber Grid 3D",
          desc: "Neon horizon perspective",
          lightBg: "radial-gradient(circle at 50% 10%, rgba(236,72,153,0.22), transparent 50%), linear-gradient(180deg, #eff6ff 0%, #e0e7ff 100%)",
          darkBg: "radial-gradient(circle at 50% 10%, rgba(236,72,153,0.28), transparent 50%), linear-gradient(180deg, #050816 0%, #090d24 100%)",
          particleRGB: "34, 211, 238",
          accentRGB: "244, 114, 182",
          showGrid: true
        },
        {
          id: "steamos-obsidian",
          name: "SteamOS Deck",
          desc: "Tactical Deck slate beam",
          lightBg: "radial-gradient(circle at 80% 15%, rgba(59,130,246,0.25), transparent 50%), linear-gradient(145deg, #e2e8f0 0%, #dbeafe 100%)",
          darkBg: "radial-gradient(circle at 80% 15%, rgba(59,130,246,0.35), transparent 50%), linear-gradient(145deg, #0b111a 0%, #111b2b 100%)",
          particleRGB: "96, 165, 250",
          accentRGB: "56, 189, 248",
          showGrid: true
        },
        {
          id: "solaris-dawn",
          name: "Solaris Dawn",
          desc: "Warm holographic horizon",
          lightBg: "radial-gradient(circle at 20% 20%, rgba(245,158,11,0.26), transparent 48%), radial-gradient(circle at 80% 70%, rgba(244,63,94,0.22), transparent 50%), linear-gradient(135deg, #fff7ed 0%, #fdf2f8 100%)",
          darkBg: "radial-gradient(circle at 20% 20%, rgba(245,158,11,0.30), transparent 48%), radial-gradient(circle at 80% 70%, rgba(244,63,94,0.26), transparent 50%), linear-gradient(135deg, #1b0f0a 0%, #1e0b1b 100%)",
          particleRGB: "251, 191, 36",
          accentRGB: "251, 113, 133",
          showGrid: false
        }
      ];

      const DEFAULT_GAMES = [
        {
          id: "hades2",
          title: "Hades II",
          platform: "steamos",
          engine: "SteamOS • Proton 9",
          cmd: "steam steam://rungameid/1145350",
          badge: "STEAM",
          gradient: "linear-gradient(135deg, #1d4ed8, #7c3aed)"
        },
        {
          id: "genshin",
          title: "Genshin Impact",
          platform: "play",
          engine: "Google Play • Vulkan",
          cmd: "com.miHoYo.GenshinImpact",
          badge: "PLAY",
          gradient: "linear-gradient(135deg, #0284c7, #2dd4bf)"
        },
        {
          id: "cyberpunk",
          title: "Cyberpunk 2077",
          platform: "steamos",
          engine: "Winlator • Box64 DXVK",
          cmd: "winlator --launch Cyberpunk2077",
          badge: "STEAM",
          gradient: "linear-gradient(135deg, #eab308, #db2777)"
        },
        {
          id: "wuthering",
          title: "Wuthering Waves",
          platform: "play",
          engine: "Google Play • ARM64",
          cmd: "com.kurogame.wutheringwaves.global",
          badge: "PLAY",
          gradient: "linear-gradient(135deg, #0f766e, #3b82f6)"
        },
        {
          id: "eldenring",
          title: "Elden Ring",
          platform: "steamos",
          engine: "SteamOS • Proton GE",
          cmd: "box64 eldenring.exe",
          badge: "STEAM",
          gradient: "linear-gradient(135deg, #b45309, #4338ca)"
        },
        {
          id: "playstore",
          title: "Google Play Games",
          platform: "play",
          engine: "Android Play Store",
          cmd: "com.google.android.play.games",
          badge: "PLAY",
          gradient: "linear-gradient(135deg, #16a34a, #06b6d4)"
        }
      ];

      const state = {
        phoneView: false,
        activeTab: "control",
        wallpaperIndex: 0,
        holo3D: true,
        workerRunning: true,
        wakeLock: true,
        lockPresent: false,
        busyFlag: false,
        arch: "aarch64",
        totalRamMb: 8192,
        freeRamMb: 4820,
        llamaCpp: "yes",
        llamaRunning: false,
        llamaPid: null,
        models: [],
        perfProfile: "Balanced",
        gameFilter: "all",
        logFilter: "ALL",
        activeGame: null,
        gameSeconds: 0,
        games: [...DEFAULT_GAMES],
        logs: [
          "2026-12-17T14:26:01Z [OK] Guarded background heartbeat",
          "2026-12-17T14:27:01Z [OK] Guarded background heartbeat",
          "2026-12-17T14:28:01Z [OK] Guarded background heartbeat"
        ]
      };

      const el = (id) => document.getElementById(id);

      function showToast(msg) {
        const t = el("toast");
        t.textContent = msg;
        t.classList.remove("hidden");
        clearTimeout(showToast._timer);
        showToast._timer = setTimeout(() => t.classList.add("hidden"), 2600);
      }

      function nowIso() {
        return new Date().toISOString().replace(/\.\d{3}Z$/, "Z");
      }

      function isLightTheme() {
        return document.documentElement.classList.contains("light");
      }

      function applyWallpaper() {
        const wp = WALLPAPERS[state.wallpaperIndex];
        const aurora = el("opAurora");
        const grid = el("opGridFloor");
        aurora.style.background = isLightTheme() ? wp.lightBg : wp.darkBg;
        grid.style.opacity = wp.showGrid ? "0.65" : "0";
        el("labelWallpaperName").textContent = wp.name;
        renderWallpaperGrid();
      }

      function renderWallpaperGrid() {
        const container = el("wallpaperGrid");
        container.innerHTML = "";
        WALLPAPERS.forEach((wp, idx) => {
          const btn = document.createElement("button");
          btn.type = "button";
          const active = idx === state.wallpaperIndex;
          btn.className = "text-left p-2.5 rounded-2xl border transition cursor-pointer " +
            (active
              ? "border-[var(--primary)] bg-[var(--primary)]/15"
              : "border-[var(--border)] bg-[var(--secondary)]/60 hover:border-[var(--primary)]");
          btn.innerHTML = `
            <div class="h-10 rounded-xl mb-2 border border-white/20" style="background: ${isLightTheme() ? wp.lightBg : wp.darkBg}"></div>
            <div class="text-xs font-bold truncate">${wp.name}</div>
            <div class="text-xs text-[var(--muted-foreground)] truncate">${wp.desc}</div>
          `;
          btn.addEventListener("click", () => {
            state.wallpaperIndex = idx;
            applyWallpaper();
            showToast("Wallpaper set to " + wp.name);
          });
          container.appendChild(btn);
        });
      }

      function getGuardState() {
        if (state.busyFlag || state.activeGame) return "BUSY";
        if (state.lockPresent) return "LOCKED";
        return "CLEAR";
      }

      function syncUI() {
        const guard = getGuardState();

        // Status bar pills
        el("labelGuard").textContent = "GUARD: " + guard;
        el("dotGuard").className = "w-2.5 h-2.5 rounded-full " +
          (guard === "CLEAR" ? "bg-emerald-400" : guard === "BUSY" ? "bg-amber-400 pulse-ring" : "bg-rose-400");

        el("labelWorker").textContent = state.workerRunning ? "BGWORKER: RUNNING" : "BGWORKER: STOPPED";
        el("dotWorker").className = "w-2.5 h-2.5 rounded-full " +
          (state.workerRunning ? "bg-sky-400 pulse-ring" : "bg-slate-400");

        // Hero plain-English banner
        if (guard === "BUSY") {
          el("heroHeadline").textContent = state.activeGame
            ? "Gaming Priority Mode: " + state.activeGame.title
            : "Workload Guard Engaged (BUSY)";
          el("heroSubtext").textContent =
            "Background worker automatically pauses while active_workload is present, giving your game or AI task uninterrupted RAM and CPU headroom.";
        } else if (guard === "LOCKED") {
          el("heroHeadline").textContent = "Worker Lock Present (LOCKED)";
          el("heroSubtext").textContent =
            "overpulse.lock exists so duplicate worker cycles are skipped. Tap 'Clean & Unlock' if a previous run ended unexpectedly.";
        } else if (!state.workerRunning) {
          el("heroHeadline").textContent = "Standby Mode (Worker Paused)";
          el("heroSubtext").textContent =
            "The tmux bgworker session is stopped. Tap 'Always-On Worker' anytime to resume guarded background heartbeats.";
        } else {
          el("heroHeadline").textContent = "System Clear & Protected";
          el("heroSubtext").textContent =
            "Background worker bgworker is quietly active inside tmux with wake-lock enabled. It automatically steps aside whenever you launch a Google Play game, SteamOS title, or AI job.";
        }

        // RAM ring
        const usedRatio = 1 - state.freeRamMb / state.totalRamMb;
        const circumference = 163.36;
        el("ramRing").setAttribute("stroke-dashoffset", (circumference * usedRatio).toFixed(1));
        el("ramValue").textContent = state.freeRamMb.toLocaleString() + " MB";
        el("ramTotal").textContent = "of " + state.totalRamMb.toLocaleString() + " MB";
        el("gameHeadroomRam").textContent = state.freeRamMb.toLocaleString() + " MB";
        el("llmValue").textContent = "LLAMA_CPP: " + state.llamaCpp;
        el("heroArch").textContent = state.arch + " / ARM64";

        // Quick Settings tiles
        el("tileWorker").className = "qs-tile " + (state.workerRunning ? "is-active" : "");
        el("badgeWorker").textContent = state.workerRunning ? "ON" : "OFF";
        el("badgeWorker").className = "text-xs font-semibold " + (state.workerRunning ? "text-emerald-400" : "text-[var(--muted-foreground)]");
        el("descWorker").textContent = state.workerRunning ? "tmux: bgworker" : "Session stopped";

        el("tileWakeLock").className = "qs-tile " + (state.wakeLock ? "is-active" : "");
        el("badgeWake").textContent = state.wakeLock ? "ON" : "OFF";
        el("badgeWake").className = "text-xs font-semibold " + (state.wakeLock ? "text-emerald-400" : "text-[var(--muted-foreground)]");

        el("tileGuard").className = "qs-tile " + (guard === "BUSY" ? "is-warn" : "");
        el("badgeGuard").textContent = guard;
        el("badgeGuard").className = "text-xs font-semibold " + (guard === "BUSY" ? "text-amber-400" : "text-[var(--muted-foreground)]");
        el("descGuard").textContent = guard === "BUSY" ? "active_workload on" : "active_workload off";

        el("tileHolo3D").className = "qs-tile " + (state.holo3D ? "is-active" : "");
        el("badgeHolo").textContent = state.holo3D ? "ON" : "OFF";
        el("opStage").classList.toggle("holo-3d-on", state.holo3D);

        el("badgeLogLines").textContent = state.logs.length + " ln";
        el("stateLockFile").textContent = state.lockPresent ? "PRESENT" : "ABSENT";
        el("stateBusyFile").textContent = (state.busyFlag || state.activeGame) ? "PRESENT" : "ABSENT";

        // Active game banner
        if (state.activeGame) {
          el("activeGameBanner").classList.remove("hidden");
          el("activeGameTitle").textContent = state.activeGame.title;
          el("activeGameBadge").textContent = state.activeGame.badge;
          el("activeGameCmd").textContent = "overpulse game-launcher " + state.activeGame.cmd;
        } else {
          el("activeGameBanner").classList.add("hidden");
        }

        renderLogs();
        renderGames();
      }

      function renderLogs() {
        const box = el("logConsole");
        const filtered = state.logs.filter((line) => {
          if (state.logFilter === "ALL") return true;
          return line.includes("[" + state.logFilter + "]");
        });
        box.innerHTML = filtered.map((line) => {
          const isSkip = line.includes("[SKIP]");
          const cls = isSkip ? "text-amber-400" : "text-emerald-400";
          return `<div class="${cls}">${escapeHtml(line)}</div>`;
        }).join("");
        box.scrollTop = box.scrollHeight;
      }

      function escapeHtml(str) {
        return str.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
      }

      function launchGame(game) {
        state.activeGame = game;
        state.busyFlag = true;
        state.gameSeconds = 0;
        state.freeRamMb = Math.max(2400, state.freeRamMb - 640);
        state.logs.push(nowIso() + " [SKIP] Active workload or lock present (" + game.title + ")");
        syncUI();
        showToast("Launched " + game.title + " • Priority Guard engaged");
      }

      function exitGame() {
        if (!state.activeGame) return;
        const title = state.activeGame.title;
        state.activeGame = null;
        state.busyFlag = false;
        state.freeRamMb = Math.min(state.totalRamMb - 1200, state.freeRamMb + 640);
        state.logs.push(nowIso() + " [OK] Guarded background heartbeat (released " + title + ")");
        syncUI();
        showToast("Exited " + title + " • Background worker resumed");
      }

      function renderGames() {
        // Quick 4 cards on Control tab
        const quick = el("quickGameList");
        quick.innerHTML = "";
        state.games.slice(0, 4).forEach((g) => {
          const btn = document.createElement("button");
          btn.type = "button";
          btn.className = "flex items-center gap-3 p-2.5 rounded-2xl bg-[var(--secondary)]/65 border border-[var(--border)] hover:border-[var(--primary)] text-left transition cursor-pointer";
          btn.innerHTML = `
            <div class="game-cover-art w-10 h-10 flex items-center justify-center text-white text-xs font-bold shrink-0" style="background:${g.gradient}">${g.badge}</div>
            <div class="min-w-0 flex-1">
              <div class="text-xs font-bold truncate">${escapeHtml(g.title)}</div>
              <div class="text-xs text-[var(--muted-foreground)] truncate">${escapeHtml(g.engine)}</div>
            </div>
          `;
          btn.addEventListener("click", () => launchGame(g));
          quick.appendChild(btn);
        });

        // Full library grid
        const grid = el("gamesGrid");
        grid.innerHTML = "";
        const items = state.games.filter((g) => state.gameFilter === "all" || g.platform === state.gameFilter);
        items.forEach((g) => {
          const card = document.createElement("div");
          card.className = "holo-card p-4 flex flex-col justify-between gap-3";
          card.setAttribute("data-tilt", "");
          const isPlay = g.platform === "play";
          const platBadge = isPlay ? "Google Play" : "SteamOS / PC";
          card.innerHTML = `
            <div class="flex items-start gap-3">
              <div class="game-cover-art w-14 h-14 flex items-center justify-center text-white text-xs font-bold shrink-0 shadow-md" style="background:${g.gradient}">
                ${g.badge}
              </div>
              <div class="min-w-0 flex-1">
                <span class="inline-block px-2 py-0.5 rounded-full text-xs font-semibold bg-[var(--secondary)] border border-[var(--border)] mb-1">${platBadge}</span>
                <h3 class="text-sm font-bold truncate">${escapeHtml(g.title)}</h3>
                <div class="text-xs text-[var(--muted-foreground)] truncate">${escapeHtml(g.engine)}</div>
              </div>
            </div>
            <div class="font-mono text-xs text-[var(--muted-foreground)] truncate px-2.5 py-1.5 rounded-xl bg-[var(--secondary)]/60 border border-[var(--border)]">
              ${escapeHtml(g.cmd)}
            </div>
            <div class="flex items-center justify-between gap-2">
              <button type="button" class="launch-btn flex-1 py-2 px-3 rounded-xl text-xs font-bold bg-[var(--primary)] text-[var(--primary-foreground)] hover:opacity-90 cursor-pointer">
                Play with Guard
              </button>
              <button type="button" class="focus-btn py-2 px-3 rounded-xl text-xs font-semibold bg-[var(--secondary)] border border-[var(--border)] cursor-pointer">
                Feature
              </button>
            </div>
          `;
          card.querySelector(".launch-btn").addEventListener("click", () => launchGame(g));
          card.querySelector(".focus-btn").addEventListener("click", () => {
            el("featuredTitle").textContent = g.title + " — " + g.engine;
            el("featuredPlatform").textContent = platBadge;
            el("btnLaunchFeatured").onclick = () => launchGame(g);
            showToast("Pinned " + g.title + " to Game Hub spotlight");
          });
          grid.appendChild(card);
        });
      }

      // Navigation tabs
      document.querySelectorAll(".nav-btn").forEach((btn) => {
        btn.addEventListener("click", () => {
          const target = btn.dataset.tab;
          state.activeTab = target;
          ["control", "games", "ai", "logs"].forEach((t) => {
            el("tab-" + t).classList.toggle("hidden", t !== target);
          });
          document.querySelectorAll(".nav-btn").forEach((b) => {
            const active = b.dataset.tab === target;
            b.className = "nav-btn py-2.5 px-2 rounded-full text-xs font-bold transition cursor-pointer " +
              (active
                ? "bg-[var(--primary)] text-[var(--primary-foreground)] shadow"
                : "text-[var(--muted-foreground)] hover:text-[var(--foreground)]");
          });
        });
      });

      // Wire interactive buttons
      el("btnJumpGames").addEventListener("click", () => {
        document.querySelector('.nav-btn[data-tab="games"]').click();
      });

      el("btnLaunchFeatured").onclick = () => launchGame(state.games[0]);
      el("btnExitGame").addEventListener("click", exitGame);

      el("btnDeviceMode").addEventListener("click", () => {
        state.phoneView = !state.phoneView;
        const stage = el("opStage");
        stage.classList.toggle("phone-frame", state.phoneView);
        stage.classList.toggle("desktop-frame", !state.phoneView);
        el("btnDeviceMode").textContent = state.phoneView ? "Switch to Wide Hub View" : "Switch to Phone View";
      });

      el("btnOpenWallpapers").addEventListener("click", () => {
        el("wallpaperDrawer").classList.toggle("hidden");
      });
      el("btnCloseWallpapers").addEventListener("click", () => {
        el("wallpaperDrawer").classList.add("hidden");
      });
      el("btnCycleWallpaper").addEventListener("click", () => {
        state.wallpaperIndex = (state.wallpaperIndex + 1) % WALLPAPERS.length;
        applyWallpaper();
        showToast("Wallpaper: " + WALLPAPERS[state.wallpaperIndex].name);
      });

      el("tileWorker").addEventListener("click", () => {
        state.workerRunning = !state.workerRunning;
        state.logs.push(nowIso() + (state.workerRunning
          ? " [OK] Started detached tmux session 'bgworker'"
          : " [SKIP] Background worker session stopped by user"));
        syncUI();
        showToast(state.workerRunning ? "bgworker started" : "bgworker stopped");
      });

      el("tileWakeLock").addEventListener("click", () => {
        state.wakeLock = !state.wakeLock;
        syncUI();
        showToast(state.wakeLock ? "termux-wake-lock acquired" : "termux-wake-lock released");
      });

      el("tileGuard").addEventListener("click", () => {
        state.busyFlag = !state.busyFlag;
        if (!state.busyFlag && state.activeGame) {
          state.activeGame = null;
        }
        state.logs.push(nowIso() + (state.busyFlag
          ? " [SKIP] Active workload or lock present (manual guard)"
          : " [OK] Guarded background heartbeat (guard cleared)"));
        syncUI();
        showToast(state.busyFlag ? "Priority Guard ON" : "Priority Guard OFF");
      });

      el("tileScan").addEventListener("click", () => {
        state.freeRamMb = Math.max(2800, Math.min(6800, state.freeRamMb + Math.round((Math.random() - 0.45) * 320)));
        syncUI();
        showToast("hal-detect & caps-check completed: " + state.arch + " • LLAMA_CPP=" + state.llamaCpp);
      });

      el("tileHolo3D").addEventListener("click", () => {
        state.holo3D = !state.holo3D;
        syncUI();
        showToast("3D Holographic Depth " + (state.holo3D ? "enabled" : "reduced"));
      });

      function trimAndUnlock() {
        state.lockPresent = false;
        if (state.logs.length > 500) {
          state.logs = state.logs.slice(-500);
        }
        syncUI();
        showToast("Trimmed logs (500 cap) and cleared overpulse.lock");
      }
      el("tileTrim").addEventListener("click", trimAndUnlock);
      el("btnTrimLogsTab").addEventListener("click", trimAndUnlock);

      el("btnToggleLock").addEventListener("click", () => {
        state.lockPresent = !state.lockPresent;
        syncUI();
        showToast(state.lockPresent ? "overpulse.lock set (LOCKED)" : "overpulse.lock cleared");
      });

      el("btnRunSysGuard").addEventListener("click", () => {
        const line = nowIso() + " | FREE_RAM_MB=" + state.freeRamMb + " | GUARD=" + getGuardState();
        el("lastSysGuard").textContent = line;
        showToast("sys-guard sampled: " + getGuardState());
      });

      // Performance profile buttons
      document.querySelectorAll(".perf-btn").forEach((btn) => {
        btn.addEventListener("click", () => {
          state.perfProfile = btn.dataset.profile;
          el("perfProfileLabel").textContent = state.perfProfile;
          document.querySelectorAll(".perf-btn").forEach((b) => {
            const act = b.dataset.profile === state.perfProfile;
            b.className = "perf-btn px-2.5 py-1 rounded-lg text-xs font-semibold cursor-pointer " +
              (act ? "bg-[var(--primary)] text-[var(--primary-foreground)]" : "");
          });
          showToast("Performance profile: " + state.perfProfile);
        });
      });

      // Game filters
      document.querySelectorAll(".filter-btn").forEach((btn) => {
        btn.addEventListener("click", () => {
          state.gameFilter = btn.dataset.filter;
          document.querySelectorAll(".filter-btn").forEach((b) => {
            const act = b.dataset.filter === state.gameFilter;
            b.className = "filter-btn px-4 py-2 rounded-full text-xs font-semibold cursor-pointer " +
              (act ? "bg-[var(--primary)] text-[var(--primary-foreground)]" : "holo-pill");
          });
          renderGames();
        });
      });

      el("btnToggleAddGame").addEventListener("click", () => el("addGameForm").classList.toggle("hidden"));
      el("btnCancelAddGame").addEventListener("click", () => el("addGameForm").classList.add("hidden"));
      el("addGameForm").addEventListener("submit", (e) => {
        e.preventDefault();
        const title = el("newGameTitle").value.trim();
        const platform = el("newGamePlatform").value;
        const engine = el("newGameEngine").value.trim() || (platform === "play" ? "Google Play • Android" : "SteamOS • Proton");
        const cmd = el("newGameCmd").value.trim();
        if (!title || !cmd) return;
        state.games.unshift({
          id: "custom-" + Date.now(),
          title,
          platform,
          engine,
          cmd,
          badge: platform === "play" ? "PLAY" : "STEAM",
          gradient: platform === "play"
            ? "linear-gradient(135deg, #059669, #0ea5e9)"
            : "linear-gradient(135deg, #6366f1, #ec4899)"
        });
        el("addGameForm").reset();
        el("addGameForm").classList.add("hidden");
        syncUI();
        showToast("Added " + title + " to Unified Game Hub");
      });

      // DeepSeek vault
      el("btnToggleKeyVis").addEventListener("click", () => {
        const inp = el("deepseekInput");
        const show = inp.type === "password";
        inp.type = show ? "text" : "password";
        el("btnToggleKeyVis").textContent = show ? "Hide" : "Show";
      });
      el("btnSaveDeepseek").addEventListener("click", () => {
        el("deepseekStatus").textContent = "Saved to ~/.config/overpulse/deepseek.env (mode 600)";
        showToast("DeepSeek API key saved privately (chmod 600)");
      });

      // AI Autopilot
      el("btnRunAutopilot").addEventListener("click", () => {
        const cmd = el("autopilotCmdInput").value.trim() || "aicore status";
        state.logs.push(nowIso() + " [SKIP] Active workload or lock present (autopilot)");
        el("autopilotResult").textContent = "Executed under active_workload guard: overpulse autopilot " + cmd;
        syncUI();
        showToast("Autopilot wrapped command with active_workload");
      });

      // Log filter & CLI commands
      document.querySelectorAll(".log-filter-btn").forEach((btn) => {
        btn.addEventListener("click", () => {
          state.logFilter = btn.dataset.logfilter;
          document.querySelectorAll(".log-filter-btn").forEach((b) => {
            const act = b.dataset.logfilter === state.logFilter;
            b.className = "log-filter-btn px-3 py-1.5 rounded-xl text-xs font-semibold cursor-pointer " +
              (act ? "bg-[var(--primary)] text-[var(--primary-foreground)]" : "bg-[var(--secondary)]");
          });
          renderLogs();
        });
      });

      document.querySelectorAll(".cli-chip").forEach((btn) => {
        btn.addEventListener("click", () => {
          const cmd = btn.dataset.clicmd;
          const guard = getGuardState();
          let out = "";
          if (cmd === "hud") {
            out = "=== OVERPULSE OS v2.5 ===\nARCH=" + state.arch + "\nRAM_MB=" + state.totalRamMb +
              "\nWORKLOAD=" + (guard === "BUSY" ? "ACTIVE" : "IDLE") + "\n" + state.logs.slice(-3).join("\n");
          } else if (cmd === "hal-detect") {
            out = "ARCH=" + state.arch + "\nRAM_MB=" + state.totalRamMb;
          } else if (cmd === "caps-check") {
            out = "LLAMA_CPP=" + state.llamaCpp;
          } else if (cmd === "sys-guard") {
            out = nowIso() + " | FREE_RAM_MB=" + state.freeRamMb + " | GUARD=" + guard;
            el("lastSysGuard").textContent = out;
          } else if (cmd === "trim") {
            trimAndUnlock();
            out = "Trimmed logs and cleared lock.";
          }
          el("cliOutput").textContent = "$ overpulse " + cmd + "\n" + out;
        });
      });

      // 3D Parallax & Sheen Handler
      document.addEventListener("pointermove", (e) => {
        if (!state.holo3D) return;
        const card = e.target.closest("[data-tilt]");
        document.querySelectorAll("[data-tilt]").forEach((c) => {
          if (c !== card) c.style.transform = "";
        });
        if (!card) return;
        const rect = card.getBoundingClientRect();
        const x = (e.clientX - rect.left) / rect.width;
        const y = (e.clientY - rect.top) / rect.height;
        card.style.setProperty("--mx", (x * 100).toFixed(1) + "%");
        card.style.setProperty("--my", (y * 100).toFixed(1) + "%");
        const rx = ((0.5 - y) * 5).toFixed(2);
        const ry = ((x - 0.5) * 6).toFixed(2);
        card.style.transform = `perspective(1200px) rotateX(${rx}deg) rotateY(${ry}deg) translateZ(4px)`;
      });

      // Live API bridge helpers
      let lastModelKey = "";

      function renderLlmState() {
        el("opLlamaState").textContent = state.llamaRunning
          ? "RUNNING (PID " + state.llamaPid + ")"
          : "STOPPED";
        el("badgeLlama").textContent = state.llamaRunning ? "llama.cpp: running" : "llama.cpp: ready";
        el("llmValue").textContent = "LLAMA_CPP: " + state.llamaCpp;
      }

      function updateModels(models) {
        const list = Array.isArray(models) ? models : [];
        const key = list.join("\n");
        if (key === lastModelKey) return;
        lastModelKey = key;
        const sel = el("opModelSelect");
        const prev = sel.value;
        sel.innerHTML = "";
        if (list.length) {
          list.forEach((m) => {
            const opt = document.createElement("option");
            opt.value = m;
            opt.textContent = m;
            sel.appendChild(opt);
          });
          if (prev && list.includes(prev)) sel.value = prev;
        } else {
          const opt = document.createElement("option");
          opt.value = "";
          opt.textContent = "No .gguf in ~/.local/share/aicore";
          sel.appendChild(opt);
        }
      }

      window.__opApplyTelemetry = function (d) {
        if (!d || typeof d !== "object") return;
        if (typeof d.guard_state === "string") {
          state.busyFlag = d.guard_state === "BUSY";
          state.lockPresent = d.guard_state === "LOCKED";
        }
        state.llamaRunning = Boolean(d.llama_running);
        state.llamaPid = d.llama_pid || null;
        state.llamaCpp = state.llamaRunning ? "running" : "ready";
        updateModels(d.gguf_models);
        if (Array.isArray(d.recent_logs) && d.recent_logs.length) {
          state.logs = d.recent_logs.slice(-500);
        }
        state.logs = state.logs.slice(-500);
        renderLlmState();
        syncUI();
      };

      window.__opSetModels = updateModels;

      async function opPostJson(url, payload) {
        const res = await fetch(url, {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify(payload)
        });
        return res.json();
      }

      // Local GGUF model controls
      renderLlmState();
      el("opStartLlama").addEventListener("click", async () => {
        const model = el("opModelSelect").value;
        try {
          const out = await opPostJson("/api/llm", { action: "start", model });
          if (!out.ok) {
            el("opLlamaMsg").textContent = "Error: " + out.error;
            if (out.telemetry) window.__opApplyTelemetry(out.telemetry);
          } else {
            el("opLlamaMsg").textContent = "llama-server started with " + model;
            if (out.telemetry) window.__opApplyTelemetry(out.telemetry);
          }
        } catch (err) {
          el("opLlamaMsg").textContent = "Start error: " + err.message;
        }
      });
      el("opStopLlama").addEventListener("click", async () => {
        try {
          const out = await opPostJson("/api/llm", { action: "stop" });
          if (out.ok) {
            el("opLlamaMsg").textContent = "llama-server stopped.";
            if (out.telemetry) window.__opApplyTelemetry(out.telemetry);
          } else {
            el("opLlamaMsg").textContent = "Error: " + (out.error || "unknown");
          }
        } catch (err) {
          el("opLlamaMsg").textContent = "Stop error: " + err.message;
        }
      });

      // Live guard toggle to Hub API (also runs the local toggle above)
      el("tileGuard").addEventListener("click", async () => {
        try {
          const out = await opPostJson("/api/control", { action: "toggle_guard" });
          if (out && out.guard_state) window.__opApplyTelemetry(out);
        } catch (_) {}
      });

      // Live status polling and SSE log stream (falls back to demo mode offline)
      async function opFetchStatus() {
        try {
          const res = await fetch("/api/status", { cache: "no-store" });
          if (!res.ok) return;
          window.__opApplyTelemetry(await res.json());
        } catch (_) {}
      }

      function opStartSSE() {
        if (!window.EventSource) return;
        try {
          const es = new EventSource("/api/logs/stream");
          es.onmessage = (ev) => {
            try {
              const payload = JSON.parse(ev.data);
              if (Array.isArray(payload.lines)) {
                state.logs = payload.lines.slice(-500);
                if (state.activeTab === "logs") renderLogs();
                el("badgeLogLines").textContent = state.logs.length + " ln";
              }
            } catch (_) {}
          };
          es.onerror = () => {
            es.close();
            setTimeout(opStartSSE, 4000);
          };
        } catch (_) {}
      }

      // Live Clock & Worker Heartbeat Loop
      function updateClock() {
        const d = new Date();
        el("statusClock").textContent = d.toTimeString().slice(0, 5);
        if (state.activeGame) {
          state.gameSeconds += 1;
          const m = String(Math.floor(state.gameSeconds / 60)).padStart(2, "0");
          const s = String(state.gameSeconds % 60).padStart(2, "0");
          el("activeGameTimer").textContent = m + ":" + s;
        }
      }
      setInterval(updateClock, 1000);
      setInterval(() => {
        if (!state.workerRunning) return;
        const guard = getGuardState();
        const msg = guard === "CLEAR"
          ? nowIso() + " [OK] Guarded background heartbeat"
          : nowIso() + " [SKIP] Active workload or lock present";
        state.logs.push(msg);
        if (state.logs.length > 500) state.logs.shift();
        el("badgeLogLines").textContent = state.logs.length + " ln";
        if (state.activeTab === "logs") renderLogs();
      }, 6500);

      // Animated 3D Holographic Depth Particle Canvas
      const canvas = el("opCanvas");
      const ctx = canvas.getContext("2d");
      const nodes = Array.from({ length: 42 }, () => ({
        x: Math.random(),
        y: Math.random(),
        z: 0.3 + Math.random() * 0.9,
        vx: (Math.random() - 0.5) * 0.0007,
        vy: (Math.random() - 0.5) * 0.0007
      }));

      function resizeCanvas() {
        const stage = el("opStage");
        canvas.width = stage.clientWidth;
        canvas.height = stage.clientHeight;
      }
      window.addEventListener("resize", resizeCanvas);

      function drawHolo() {
        if (canvas.width === 0) resizeCanvas();
        const w = canvas.width;
        const h = canvas.height;
        ctx.clearRect(0, 0, w, h);

        const wp = WALLPAPERS[state.wallpaperIndex];
        const light = isLightTheme();
        const alphaScale = light ? 0.36 : 0.65;
        const speed = state.holo3D ? 1 : 0.2;

        nodes.forEach((n, i) => {
          n.x = (n.x + n.vx * speed + 1) % 1;
          n.y = (n.y + n.vy * speed + 1) % 1;
          const px = n.x * w;
          const py = n.y * h;
          const r = 1.6 + n.z * 2.2;

          ctx.beginPath();
          ctx.arc(px, py, r, 0, Math.PI * 2);
          ctx.fillStyle = i % 2 === 0
            ? `rgba(${wp.particleRGB}, ${(0.55 * alphaScale).toFixed(2)})`
            : `rgba(${wp.accentRGB}, ${(0.45 * alphaScale).toFixed(2)})`;
          ctx.fill();

          for (let j = i + 1; j < nodes.length; j++) {
            const m = nodes[j];
            const dx = (n.x - m.x) * w;
            const dy = (n.y - m.y) * h;
            const dist = Math.hypot(dx, dy);
            if (dist < 140) {
              ctx.beginPath();
              ctx.moveTo(px, py);
              ctx.lineTo(m.x * w, m.y * h);
              const lineAlpha = (1 - dist / 140) * 0.22 * alphaScale;
              ctx.strokeStyle = `rgba(${wp.particleRGB}, ${lineAlpha.toFixed(3)})`;
              ctx.lineWidth = 1;
              ctx.stroke();
            }
          }
        });
        requestAnimationFrame(drawHolo);
      }

      // Watch host theme class switches (light <-> dark)
      new MutationObserver(() => applyWallpaper()).observe(document.documentElement, {
        attributes: true,
        attributeFilter: ["class"]
      });

      // Boot sequence
      resizeCanvas();
      applyWallpaper();
      syncUI();
      updateClock();
      drawHolo();
      opFetchStatus();
      opStartSSE();
      setInterval(opFetchStatus, 4000);
    })();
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
  *)
    echo "Usage: overpulse {hub-ui|hud}"
    ;;
esac
RTR
else
  python3 - "$ROUTER" <<'PYEOF'
import sys
from pathlib import Path

p = Path(sys.argv[1])
text = p.read_text()
old_guard = '[ -f "$HOME/.local/state/aicore/active_workload" ] || [ -f "$HOME/overpulse.lock" ]'
new_guard = '[ -f "$HOME/.local/state/aicore/active_workload" ] || [ -f "$HOME/overpulse-check/overpulse.lock" ] || [ -f "$HOME/overpulse.lock" ]'
if old_guard in text:
    text = text.replace(old_guard, new_guard)

if "hub-ui)" not in text:
    snippet = '''    hub-ui)
      shift
      exec "$HOME/bin/overpulse-hub-ui" "$@"
      ;;
'''
    target = '    hud|status)'
    if target in text:
        text = text.replace(target, snippet + target, 1)
    else:
        idx = text.rfind("esac")
        if idx == -1:
            raise SystemExit("No esac block found in ~/bin/overpulse")
        text = text[:idx] + snippet + text[idx:]
p.write_text(text)
PYEOF
fi
bash -n "$ROUTER"
chmod +x "$ROUTER"

echo "=== [4/4] Syncing Repository (If Present) ==="
if [ -d "$REPO_DIR/.git" ]; then
  mkdir -p "$REPO_DIR/bin" "$REPO_DIR/hub-ui"
  cp "$ROUTER" "$REPO_DIR/bin/overpulse"
  cp "$BIN_DIR/overpulse-hub-ui" "$REPO_DIR/bin/overpulse-hub-ui"
  cp "$HUB_DIR/server.py" "$HUB_DIR/index.html" "$REPO_DIR/hub-ui/"
  AUTO="$HOME_DIR/overpulse-auto-repair.sh"
  if [ -f "$AUTO" ]; then
    cp "$AUTO" "$REPO_DIR/overpulse-auto-repair.sh"
  fi
  if [ -f "$ALLIN" ]; then
    cp "$ALLIN" "$REPO_DIR/overpulse-all-in.sh"
  fi
  (
    cd "$REPO_DIR"
    git add bin/overpulse bin/overpulse-hub-ui hub-ui/server.py hub-ui/index.html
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
