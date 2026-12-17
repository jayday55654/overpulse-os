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
  <title>Overpulse OS v2.5 • Control Center & Game Hub</title>
  <style>
    :root {
      --bg1: #071326; --bg2: #123c52; --accent: #38f2ff; --accent2: #34d399;
      --glass: rgba(13, 25, 46, 0.68); --border: rgba(125, 249, 255, 0.28);
      --text: #f4f9ff; --muted: #9db4d2; --tx: 0deg; --ty: 0deg;
    }
    body[data-wp="nebula"] { --bg1: #130926; --bg2: #34145c; --accent: #e879f9; --accent2: #38bdf8; }
    body[data-wp="solar"]  { --bg1: #1d1108; --bg2: #4a2511; --accent: #fbbf24; --accent2: #fb7185; }
    body[data-wp="mint"]   { --bg1: #061b1a; --bg2: #0f3d38; --accent: #2dd4bf; --accent2: #60a5fa; }
    body.lite-mode * { animation: none !important; transition: none !important; }
    * { box-sizing: border-box; }
    body {
      margin: 0; min-height: 100vh; padding: 16px; color: var(--text);
      font-family: system-ui, -apple-system, sans-serif;
      background:
        radial-gradient(circle at 18% 15%, color-mix(in srgb, var(--accent) 26%, transparent), transparent 45%),
        radial-gradient(circle at 85% 22%, color-mix(in srgb, var(--accent2) 24%, transparent), transparent 50%),
        linear-gradient(160deg, var(--bg1), var(--bg2));
    }
    .stage { max-width: 580px; margin: 0 auto; perspective: 1100px; }
    .panel {
      background: var(--glass); backdrop-filter: blur(16px);
      border: 1px solid var(--border); border-radius: 24px; padding: 18px;
      transform: rotateX(var(--tx)) rotateY(var(--ty));
      box-shadow: 0 20px 45px rgba(0, 0, 0, 0.45);
    }
    body.lite-mode .panel { backdrop-filter: none; transform: none; }
    .row { display: flex; flex-wrap: wrap; gap: 8px; align-items: center; justify-content: space-between; }
    .pill {
      font-size: 11px; font-weight: 700; padding: 5px 11px; border-radius: 999px;
      color: var(--accent); border: 1px solid var(--border);
      background: color-mix(in srgb, var(--accent) 16%, transparent);
    }
    h1 { margin: 10px 0 4px; font-size: 22px; }
    .sub { margin: 0 0 14px; color: var(--muted); font-size: 13px; }
    .tabs { display: grid; grid-template-columns: repeat(3, 1fr); gap: 8px; margin-bottom: 14px; }
    .grid2 { display: grid; grid-template-columns: repeat(2, 1fr); gap: 10px; }
    .card {
      background: rgba(6, 13, 26, 0.56); border: 1px solid rgba(255,255,255,0.12);
      border-radius: 16px; padding: 12px;
    }
    .label { font-size: 11px; color: var(--muted); text-transform: uppercase; letter-spacing: 0.06em; }
    .val { font-size: 16px; font-weight: 700; color: var(--accent); margin-top: 4px; }
    button, select {
      border-radius: 14px; border: 1px solid var(--border);
      background: rgba(255,255,255,0.07); color: var(--text); padding: 10px 12px;
      font-size: 13px; font-weight: 600;
    }
    button { cursor: pointer; }
    button.active { background: color-mix(in srgb, var(--accent) 25%, transparent); border-color: var(--accent); }
    .view { display: none; }
    .view.active { display: block; }
    pre.logstream {
      margin: 8px 0 0; padding: 10px; border-radius: 12px; max-height: 170px;
      overflow-y: auto; background: rgba(3, 7, 15, 0.82); font-size: 11px; color: #b8cde8;
      white-space: pre-wrap; word-break: break-word;
    }
    .status-note {
      margin-top: 12px; padding: 9px 12px; border-radius: 12px;
      background: rgba(3, 7, 15, 0.72); font-size: 12px; color: var(--muted);
    }
  </style>
</head>
<body data-wp="aurora">
  <div class="stage">
    <div class="panel" id="panel">
      <div class="row">
        <span class="pill">ANDROID 18 • HOLO 3D</span>
        <span class="pill" id="guardPill">GUARD: LOADING</span>
      </div>
      <h1>Overpulse OS v2.5</h1>
      <p class="sub">Control Center • Unified Google Play &amp; SteamOS Game Hub • Live Logs &amp; GGUF Runtime</p>

      <div class="tabs">
        <button type="button" class="tab-btn active" data-view="cc">Control Center</button>
        <button type="button" class="tab-btn" data-view="games">Game Hub</button>
        <button type="button" class="tab-btn" data-view="ai">AI &amp; Models</button>
      </div>

      <div class="view active" id="view-cc">
        <div class="label" style="margin-bottom:8px;">Wallpapers &amp; Backgrounds</div>
        <div class="grid2" style="margin-bottom:12px;">
          <button type="button" class="wp-btn active" data-wp="aurora">Aurora Cyan</button>
          <button type="button" class="wp-btn" data-wp="nebula">Cosmic Nebula</button>
          <button type="button" class="wp-btn" data-wp="solar">Solar Glass</button>
          <button type="button" class="wp-btn" data-wp="mint">Holo Mint</button>
        </div>

        <div class="grid2" style="margin-bottom:12px;">
          <button type="button" id="liteBtn">3D Holo / 0% Lite</button>
          <button type="button" id="guardToggleBtn">Toggle Workload Guard</button>
          <button type="button" id="bootToggleBtn">Toggle Boot Hub Auto-Start</button>
          <button type="button" id="refreshBtn">Refresh Now</button>
        </div>

        <div class="grid2">
          <div class="card"><div class="label">Guard State</div><div class="val" id="guardVal">—</div></div>
          <div class="card"><div class="label">Boot Hub Auto-Start</div><div class="val" id="bootVal">—</div></div>
        </div>

        <div class="card" style="margin-top:10px;">
          <div class="label">Thermal Sensors</div>
          <div id="thermalList" style="margin-top:6px;font-size:12px;color:var(--muted);">Reading...</div>
        </div>

        <div class="card" style="margin-top:10px;">
          <div class="label">Streaming Worker Log (SSE)</div>
          <pre class="logstream" id="logStream">Connecting to /api/logs/stream...</pre>
        </div>
      </div>

      <div class="view" id="view-games">
        <div class="grid2">
          <div class="card">
            <div class="label">Google Play Lane</div>
            <div class="val">Android Games</div>
            <p class="sub" style="margin-top:6px;">Launch package IDs via <code>monkey</code> / Shizuku <code>rish</code> under <code>active_workload</code> guard.</p>
          </div>
          <div class="card">
            <div class="label">SteamOS / Deck Lane</div>
            <div class="val">PC Compatibility</div>
            <p class="sub" style="margin-top:6px;">Run <code>winlator</code>, <code>box64</code>, or <code>steam</code> through <code>overpulse game-launcher</code>.</p>
          </div>
        </div>
      </div>

      <div class="view" id="view-ai">
        <div class="card" style="margin-bottom:10px;">
          <div class="label">Local GGUF Model (~/.local/share/aicore)</div>
          <div style="display:flex;gap:8px;margin-top:8px;flex-wrap:wrap;">
            <select id="modelSelect" style="flex:1;min-width:180px;">
              <option value="">Scanning .gguf models...</option>
            </select>
            <button type="button" id="startLlamaBtn">Start llama-server</button>
            <button type="button" id="stopLlamaBtn">Stop</button>
          </div>
          <div class="status-note" id="llamaStatus">llama-server: STOPPED</div>
        </div>
        <div class="card">
          <div class="label">Credentials File (Mode 600)</div>
          <div class="val" style="font-size:13px;">~/.config/overpulse/deepseek.env</div>
        </div>
      </div>

      <div class="status-note" id="statusNote">Connected to http://127.0.0.1:8765</div>
    </div>
  </div>

  <script>
    const panel = document.getElementById("panel");
    const statusNote = document.getElementById("statusNote");
    const logEl = document.getElementById("logStream");
    let lite = false;
    let lastModelsKey = null;

    function storageGet(key, fallback) {
      try { return localStorage.getItem(key) || fallback; } catch (_) { return fallback; }
    }
    function storageSet(key, value) {
      try { localStorage.setItem(key, value); } catch (_) {}
    }

    const savedWp = storageGet("op_wp", "aurora");
    function setWp(name) {
      document.body.setAttribute("data-wp", name);
      storageSet("op_wp", name);
      document.querySelectorAll(".wp-btn").forEach(b => b.classList.toggle("active", b.dataset.wp === name));
      statusNote.textContent = "Wallpaper set to: " + name;
    }
    setWp(savedWp);

    document.querySelectorAll(".wp-btn").forEach(b => b.addEventListener("click", () => setWp(b.dataset.wp)));
    document.querySelectorAll(".tab-btn").forEach(b => b.addEventListener("click", () => {
      document.querySelectorAll(".tab-btn").forEach(x => x.classList.remove("active"));
      document.querySelectorAll(".view").forEach(x => x.classList.remove("active"));
      b.classList.add("active");
      document.getElementById("view-" + b.dataset.view).classList.add("active");
    }));

    document.getElementById("liteBtn").addEventListener("click", () => {
      lite = !lite;
      document.body.classList.toggle("lite-mode", lite);
      panel.style.setProperty("--tx", "0deg");
      panel.style.setProperty("--ty", "0deg");
      statusNote.textContent = lite ? "0% Lite mode enabled." : "3D Holographic mode enabled.";
    });

    panel.addEventListener("pointermove", (e) => {
      if (lite) return;
      const r = panel.getBoundingClientRect();
      const nx = ((e.clientX - r.left) / r.width - 0.5) * 2;
      const ny = ((e.clientY - r.top) / r.height - 0.5) * 2;
      panel.style.setProperty("--ty", (nx * 6).toFixed(2) + "deg");
      panel.style.setProperty("--tx", (-ny * 6).toFixed(2) + "deg");
    });
    panel.addEventListener("pointerleave", () => {
      panel.style.setProperty("--tx", "0deg");
      panel.style.setProperty("--ty", "0deg");
    });

    function showLogLines(lines) {
      if (lines && lines.length) {
        logEl.textContent = lines.join("\n");
      } else {
        logEl.textContent = "(no log lines yet)";
      }
      logEl.scrollTop = logEl.scrollHeight;
    }

    function updateModels(models) {
      const list = Array.isArray(models) ? models : [];
      const key = list.join("\n");
      if (key === lastModelsKey) return;
      lastModelsKey = key;

      const sel = document.getElementById("modelSelect");
      const prev = sel.value;
      sel.innerHTML = "";
      if (list.length) {
        list.forEach(m => {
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

    function applyTelemetry(d) {
      document.getElementById("guardVal").textContent = d.guard_state;
      document.getElementById("guardPill").textContent = "GUARD: " + d.guard_state;
      document.getElementById("bootVal").textContent = d.boot_hub_enabled ? "ENABLED" : "OFF";
      document.getElementById("thermalList").textContent = d.thermals && d.thermals.length
        ? d.thermals.map(t => `${t.type}: ${t.temp_c}°C`).join(" • ")
        : "No thermal zones readable";

      updateModels(d.gguf_models);

      document.getElementById("llamaStatus").textContent = d.llama_running
        ? `llama-server: RUNNING (PID ${d.llama_pid}) on 127.0.0.1:8081`
        : "llama-server: STOPPED";

      if (d.recent_logs && d.recent_logs.length) {
        showLogLines(d.recent_logs);
      }
    }

    async function postJson(url, payload) {
      const res = await fetch(url, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(payload)
      });
      return res.json();
    }

    async function fetchStatus() {
      try {
        const res = await fetch("/api/status", { cache: "no-store" });
        if (!res.ok) throw new Error("HTTP " + res.status);
        applyTelemetry(await res.json());
      } catch (err) {
        statusNote.textContent = "Status error: " + err.message;
      }
    }

    async function postControl(action) {
      try {
        const out = await postJson("/api/control", { action });
        applyTelemetry(out);
        statusNote.textContent = "Control updated: " + action;
      } catch (err) {
        statusNote.textContent = "Control error: " + err.message;
      }
    }

    document.getElementById("guardToggleBtn").addEventListener("click", () => postControl("toggle_guard"));
    document.getElementById("bootToggleBtn").addEventListener("click", () => postControl("toggle_boot_hub"));
    document.getElementById("refreshBtn").addEventListener("click", fetchStatus);

    document.getElementById("startLlamaBtn").addEventListener("click", async () => {
      const model = document.getElementById("modelSelect").value;
      try {
        const out = await postJson("/api/llm", { action: "start", model });
        if (!out.ok) {
          document.getElementById("llamaStatus").textContent = "Error: " + out.error;
          if (out.telemetry) applyTelemetry(out.telemetry);
        } else if (out.telemetry) {
          applyTelemetry(out.telemetry);
        }
      } catch (err) {
        document.getElementById("llamaStatus").textContent = "Error: " + err.message;
      }
    });

    document.getElementById("stopLlamaBtn").addEventListener("click", async () => {
      try {
        const out = await postJson("/api/llm", { action: "stop" });
        if (out.ok && out.telemetry) applyTelemetry(out.telemetry);
        else if (!out.ok) document.getElementById("llamaStatus").textContent = "Error: " + out.error;
      } catch (err) {
        document.getElementById("llamaStatus").textContent = "Error: " + err.message;
      }
    });

    let sseRetry = null;
    function startSSE() {
      if (!window.EventSource) return;
      const es = new EventSource("/api/logs/stream");
      es.onopen = () => { statusNote.textContent = "Live log stream connected."; };
      es.onmessage = (ev) => {
        try {
          const payload = JSON.parse(ev.data);
          if (Array.isArray(payload.lines)) showLogLines(payload.lines);
        } catch (_) {}
      };
      es.onerror = () => {
        es.close();
        if (sseRetry) clearTimeout(sseRetry);
        sseRetry = setTimeout(startSSE, 4000);
      };
    }

    fetchStatus();
    startSSE();
    setInterval(fetchStatus, 4000);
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
  if [ -f "$ALLIN" ]; then
    cp "$ALLIN" "$REPO_DIR/overpulse-all-in.sh"
  fi
  (
    cd "$REPO_DIR"
    git add bin/overpulse bin/overpulse-hub-ui hub-ui/server.py hub-ui/index.html
    if [ -f overpulse-all-in.sh ]; then git add overpulse-all-in.sh; fi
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
