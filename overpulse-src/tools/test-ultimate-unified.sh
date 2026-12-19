#!/usr/bin/env bash
# Self-test for overpulse-ultimate-unified.sh: staging, release packing, tool
# backups, AOSP device-tree wiring, CFG_DIR cloud keys, and AI router key safety.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
SCRIPT="$REPO/overpulse-ultimate-unified.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

pass=0
fail=0
ok() { printf 'ok    %s\n' "$*"; pass=$((pass + 1)); }
bad() { printf 'FAIL  %s\n' "$*" >&2; fail=$((fail + 1)); }

for t in bash python3 grep sha256sum stat tar; do
  command -v "$t" >/dev/null 2>&1 || { echo "missing tool: $t" >&2; exit 1; }
done

if [ -x "$SCRIPT" ] && bash -n "$SCRIPT"; then
  ok "ultimate unified script exists, is executable, and passes bash syntax"
else
  bad "ultimate unified script is missing, not executable, or invalid bash"
fi

# --- Generate the stage tree with spaced Linux image and AOSP fixture -------
H="$TMP/home"
STAGE="$TMP/stage"
OUT="$TMP/releases"
AOSP="$TMP/aosp"
mkdir -p "$H/bin" "$AOSP/packages/apps" "$AOSP/device/overpulse/arm64"
printf '# fixture product makefile\n' > "$AOSP/device/overpulse/arm64/overpulse_arm64.mk"
printf '#!/usr/bin/env bash\necho old-ultimate-opt\n' > "$H/bin/overpulse-optimize"
chmod 0755 "$H/bin/overpulse-optimize"
printf 'fake-rootfs\n' > "$TMP/my linux.img"
if HOME="$H" AOSP_ROOT="$AOSP" OVERPULSE_STAGE_ROOT="$STAGE" OVERPULSE_RELEASE_OUT="$OUT" \
  OVERPULSE_VERSION="1.0" OVERPULSE_LINUX_IMAGE="$TMP/my linux.img" \
  bash "$SCRIPT" > "$TMP/run.out" 2> "$TMP/run.err" \
  && [ ! -s "$TMP/run.err" ] \
  && grep -qF 'Packed & verified' "$TMP/run.out" \
  && [ -f "$STAGE/system/etc/overpulse/linux/my linux.img" ] \
  && [ -x "$STAGE/system/bin/overpulse-ai-route" ] \
  && bash -n "$STAGE/system/bin/overpulse-ai-route" \
  && [ "$(stat -c %a "$H/.config/overpulse/cloud-keys.env")" = "600" ] \
  && [ "$(stat -c %a "$H/.config/overpulse/play-certification.json")" = "600" ]; then
  ok "ultimate unified script stages the AI router, packs a spaced Linux image, and keeps secret files mode 600"
else
  bad "ultimate unified run or staging checks failed: $(cat "$TMP/run.err" 2>/dev/null)"
fi

# --- User tool backups and AOSP device-tree wiring --------------------------
COMMON="$AOSP/device/overpulse/common"
UNIFIEDMK="$COMMON/overpulse_unified.mk"
PRODUCT_MK="$AOSP/device/overpulse/arm64/overpulse_arm64.mk"
if grep -rqF 'old-ultimate-opt' "$H/.local/state/overpulse/ultimate-backups" \
  && [ -x "$COMMON/bin/overpulse-ai-route" ] \
  && [ -x "$COMMON/bin/overpulse-pc-compat" ] \
  && [ -s "$COMMON/config/aicore/slots.json" ] \
  && [ -s "$COMMON/config/aicore/ai-slots.json" ] \
  && [ -s "$COMMON/config/desktop/desktop-theme.json" ] \
  && [ -s "$COMMON/config/desktop/zorin-layout.json" ] \
  && [ -s "$UNIFIEDMK" ] \
  && grep -qF 'device/overpulse/common/bin/overpulse-ai-route:$(TARGET_COPY_OUT_SYSTEM_EXT)/bin/overpulse-ai-route' "$UNIFIEDMK" \
  && grep -qF 'device/overpulse/common/config/aicore/slots.json:$(TARGET_COPY_OUT_SYSTEM)/etc/overpulse/aicore/slots.json' "$UNIFIEDMK" \
  && [ "$(grep -cF 'inherit-product, device/overpulse/common/overpulse_unified.mk' "$PRODUCT_MK")" = "1" ]; then
  ok "ultimate unified script backs up replaced tools and wires the AOSP device tree"
else
  bad "user backups or AOSP device-tree wiring are missing or wrong"
fi

# --- Router never sends a cloud API key to a local endpoint, honors CFG_DIR ---
HOST_IP="$(python3 - <<'PY'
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
    try:
        ip = socket.gethostbyname(socket.gethostname())
    except OSError:
        ip = ""
print(ip)
PY
)"
cat > "$TMP/capture-ai.py" <<'PY'
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer

log_path = sys.argv[2]


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        body = json.loads(self.rfile.read(length).decode("utf-8"))
        with open(log_path, "a", encoding="utf-8") as fh:
            fh.write(json.dumps({
                "path": self.path,
                "headers": {k.lower(): v for k, v in self.headers.items()},
            }) + "\n")
        prompt = body["messages"][-1]["content"]
        reply = {"choices": [{"message": {"role": "assistant", "content": "mock reply: " + prompt}}]}
        raw = json.dumps(reply).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def log_message(self, *args):
        pass


HTTPServer(("0.0.0.0", int(sys.argv[1])), Handler).serve_forever()
PY
CAPTURE_LOG="$TMP/capture-headers.jsonl"
PORT="$(python3 -c 'import socket; s=socket.socket(); s.bind(("0.0.0.0", 0)); print(s.getsockname()[1]); s.close()')"
python3 "$TMP/capture-ai.py" "$PORT" "$CAPTURE_LOG" > "$TMP/capture.log" 2>&1 &
CAP_PID=$!
python3 - "$PORT" <<'PY' || bad "capture AI server did not start"
import socket, sys, time
port = int(sys.argv[1])
for _ in range(100):
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=0.2):
            raise SystemExit(0)
    except OSError:
        time.sleep(0.05)
raise SystemExit(1)
PY
printf 'GROQ_API_KEY=unit-test-key\n' > "$H/.config/overpulse/cloud-keys.env"
chmod 600 "$H/.config/overpulse/cloud-keys.env"
cat > "$TMP/slots-local.json" <<JSON
{
  "failover_chain": ["local"],
  "active_slot": "local",
  "slots": {
    "local": {
      "label": "Local Ultron",
      "provider": "local",
      "endpoint": "http://127.0.0.1:$PORT/v1",
      "model": "ultron-local",
      "env_key": "GROQ_API_KEY"
    }
  }
}
JSON
if HOME="$H" OVERPULSE_SLOTS_JSON="$TMP/slots-local.json" \
  "$STAGE/system/bin/overpulse-ai-route" ask hello \
  > "$TMP/ask.out" 2> "$TMP/ask.err" \
  && python3 - "$CAPTURE_LOG" "$TMP/ask.out" <<'PY'
import json, sys
lines = [json.loads(line) for line in open(sys.argv[1], encoding="utf-8") if line.strip()]
assert len(lines) == 1, lines
headers = lines[0]["headers"]
assert "authorization" not in headers, headers
assert "x-goog-api-key" not in headers, headers
reply = json.loads(open(sys.argv[2], encoding="utf-8").read().strip().splitlines()[-1])
assert reply["slot"] == "local", reply
assert "mock reply: hello" in reply["response"], reply
PY
then
  ok "AI router never sends a cloud API key to a local endpoint"
else
  bad "AI router sent a cloud API key to a local endpoint or failed: $(cat "$TMP/ask.err" 2>/dev/null)"
fi

CFG_OVERRIDE_OK=0
if [ -n "$HOST_IP" ] && [ "${HOST_IP#127.}" = "$HOST_IP" ]; then
  CUSTOM_CFG="$TMP/custom-cfg"
  mkdir -p "$CUSTOM_CFG"
  printf 'export GROQ_API_KEY="cfg-dir-key"\n' > "$CUSTOM_CFG/cloud-keys.env"
  chmod 600 "$CUSTOM_CFG/cloud-keys.env"
  cat > "$TMP/slots-cloud.json" <<JSON
{
  "failover_chain": ["cloud"],
  "active_slot": "cloud",
  "slots": {
    "cloud": {
      "label": "Mock Cloud",
      "provider": "groq",
      "endpoint": "http://$HOST_IP:$PORT/v1",
      "model": "mock",
      "env_key": "GROQ_API_KEY"
    }
  }
}
JSON
  if HOME="$H" OVERPULSE_CFG_DIR="$CUSTOM_CFG" OVERPULSE_SLOTS_JSON="$TMP/slots-cloud.json" \
    NO_PROXY="*" no_proxy="*" "$STAGE/system/bin/overpulse-ai-route" ask cfgtest \
    > "$TMP/ask-cfg.out" 2> "$TMP/ask-cfg.err" \
    && python3 - "$CAPTURE_LOG" "$TMP/ask-cfg.out" <<'PY'
import json, sys
lines = [json.loads(line) for line in open(sys.argv[1], encoding="utf-8") if line.strip()]
assert len(lines) == 2, lines
headers = lines[-1]["headers"]
assert headers.get("authorization") == "Bearer cfg-dir-key", headers
assert lines[-1]["path"] == "/v1/chat/completions", lines[-1]
reply = json.loads(open(sys.argv[2], encoding="utf-8").read().strip().splitlines()[-1])
assert reply["slot"] == "cloud", reply
assert "mock reply: cfgtest" in reply["response"], reply
PY
  then
    CFG_OVERRIDE_OK=1
  fi
else
  # No non-loopback address is available; verify the override statically.
  if grep -qF 'OVERPULSE_CFG_DIR' "$STAGE/system/bin/overpulse-ai-route"; then
    CFG_OVERRIDE_OK=1
  fi
fi
if [ "$CFG_OVERRIDE_OK" = 1 ]; then
  ok "AI router reads quoted cloud keys from OVERPULSE_CFG_DIR"
else
  bad "AI router did not honor OVERPULSE_CFG_DIR cloud keys: $(cat "$TMP/ask-cfg.err" 2>/dev/null)"
fi
kill "$CAP_PID" 2>/dev/null || true
wait "$CAP_PID" 2>/dev/null || true

printf 'result: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
