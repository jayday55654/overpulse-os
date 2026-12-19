#!/usr/bin/env bash
# Overpulse OS auto-repair: check core files, fix server.py, restart Hub UI, health check.
set -euo pipefail

HOME_DIR="${HOME:-/data/data/com.termux/files/home}"
BIN_DIR="$HOME_DIR/bin"
HUB_DIR="$HOME_DIR/overpulse-worker/hub-ui"
STATE_DIR="$HOME_DIR/.local/state/aicore"
MODEL_DIR="$HOME_DIR/.local/share/aicore"
CFG_DIR="$HOME_DIR/.config/overpulse"
ROUTER="$BIN_DIR/overpulse"
LAUNCHER="$BIN_DIR/overpulse-hub-ui"
SERVER="$HUB_DIR/server.py"
INDEX="$HUB_DIR/index.html"
LOG_FILE="$HOME_DIR/bgworker.log"
REPO_DIR="$HOME_DIR/overpulse-os-repo"
PORT="${OVERPULSE_HUB_PORT:-8765}"

say() { printf '%s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

command -v python3 >/dev/null 2>&1 || die "python3 is required. Run: pkg install python"

say "=== [1/6] Ensuring directories & private vault permissions ==="
mkdir -p "$BIN_DIR" "$HUB_DIR" "$STATE_DIR" "$MODEL_DIR" "$CFG_DIR"
touch "$CFG_DIR/deepseek.env" "$LOG_FILE"
chmod 600 "$CFG_DIR/deepseek.env"
export PATH="$BIN_DIR:$PATH"

say "=== [2/6] Checking required core scripts ==="
if [ ! -f "$SERVER" ] || [ ! -f "$INDEX" ] || [ ! -f "$LAUNCHER" ] || [ ! -f "$ROUTER" ]; then
  say "Core UI files missing. Running ~/overpulse-all-in.sh..."
  [ -f "$HOME_DIR/overpulse-all-in.sh" ] || die "missing $HOME_DIR/overpulse-all-in.sh; run it first"
  bash "$HOME_DIR/overpulse-all-in.sh"
fi
[ -f "$SERVER" ] && [ -f "$INDEX" ] && [ -f "$LAUNCHER" ] && [ -f "$ROUTER" ] || die "core UI files are still missing"

say "=== [3/6] Applying code fixes ==="
if [ -f "$HOME_DIR/overpulse-fix-all.sh" ]; then
  bash "$HOME_DIR/overpulse-fix-all.sh"
else
  python3 - "$SERVER" <<'PYEOF'
import sys
from pathlib import Path

p = Path(sys.argv[1])
src = p.read_text()
old = '''                    llama_log = open(STATE_DIR / "llama_server.log", "ab")
                    proc = subprocess.Popen(
                        ["llama-server", "-m", str(MODEL_DIR / model_name), "--host", "127.0.0.1", "--port", "8081"],
                        stdout=llama_log,
                        stderr=subprocess.STDOUT,
                        start_new_session=True,
                    )'''
new = '''                    with open(STATE_DIR / "llama_server.log", "ab") as llama_log:
                        proc = subprocess.Popen(
                            ["llama-server", "-m", str(MODEL_DIR / model_name), "--host", "127.0.0.1", "--port", "8081"],
                            stdout=llama_log,
                            stderr=subprocess.STDOUT,
                            start_new_session=True,
                        )'''
if old in src:
    p.write_text(src.replace(old, new, 1))
    print("Applied llama_server.log close fix.")
else:
    print("server.py fix not needed (already applied or changed).")
PYEOF
fi

if ! grep -q 'llama-fast-flags.env' "$SERVER" 2>/dev/null && [ -f "$HOME_DIR/overpulse-all-in.sh" ]; then
  python3 - "$HOME_DIR/overpulse-all-in.sh" "$SERVER" <<'PYEOF'
import sys
from pathlib import Path

master = Path(sys.argv[1]).read_text(encoding="utf-8", errors="replace")
start = "cat <<'PYEOF' > \"$HUB_DIR/server.py\"\n"
end = "\nPYEOF"
i = master.find(start)
if i != -1:
    i += len(start)
    j = master.find(end, i)
    if j != -1:
        block = master[i:j]
        if "llama-fast-flags.env" in block:
            Path(sys.argv[2]).write_text(block + "\n", encoding="utf-8")
            print("Refreshed server.py from overpulse-all-in.sh (fast AI flags).")
PYEOF
fi

say "=== [4/6] Validating syntax & permissions ==="
bash -n "$ROUTER"
bash -n "$LAUNCHER"
python3 -c 'import ast, sys; ast.parse(open(sys.argv[1], encoding="utf-8").read())' "$SERVER"
chmod +x "$ROUTER" "$LAUNCHER"

say "=== [5/6] Restarting Overpulse Hub UI cleanly ==="
python3 - "$SERVER" <<'PYEOF'
import os
import signal
import sys
from pathlib import Path

target = sys.argv[1]
me = os.getpid()
for entry in Path("/proc").iterdir():
    if not entry.name.isdigit():
        continue
    pid = int(entry.name)
    if pid == me:
        continue
    try:
        cmd = (entry / "cmdline").read_bytes().replace(b"\0", b" ").decode("utf-8", "replace")
    except OSError:
        continue
    if target in cmd and "server.py" in cmd:
        try:
            os.kill(pid, signal.SIGTERM)
        except OSError:
            pass
PYEOF
sleep 1
nohup "$BIN_DIR/overpulse" hub-ui --port "$PORT" --no-open >"$STATE_DIR/hub_ui.log" 2>&1 &

say "=== [6/6] Running health check ==="
if python3 - "$PORT" <<'PYEOF'
import json
import sys
import time
import urllib.request

url = f"http://127.0.0.1:{sys.argv[1]}/api/status"
last = "no response"
for _ in range(15):
    try:
        with urllib.request.urlopen(url, timeout=2) as res:
            data = json.loads(res.read().decode("utf-8"))
        print("PASS: /api/status responded:")
        print(json.dumps(data, indent=2))
        raise SystemExit(0)
    except Exception as error:
        last = str(error)
        time.sleep(1)
print(f"WARN: Hub UI did not respond on 127.0.0.1:{sys.argv[1]}: {last}")
raise SystemExit(1)
PYEOF
then
  :
else
  say "Recent hub_ui.log:"
  tail -n 20 "$STATE_DIR/hub_ui.log" 2>/dev/null || true
fi

if [ -d "$REPO_DIR/.git" ]; then
  say "--- Git status ---"
  ( cd "$REPO_DIR" && git status -s ) || true
fi

say "Repair check complete."
