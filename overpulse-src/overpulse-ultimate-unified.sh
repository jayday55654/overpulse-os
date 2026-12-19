#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# OverPulse OS - Ultimate Unified Repair, Staging, Routing & Packaging Script
# ==============================================================================

USER_HOME="${HOME:-/data/local/tmp}"
STAGE_ROOT="${OVERPULSE_STAGE_ROOT:-$USER_HOME/overpulse-os-stage}"
BIN_DIR="${OVERPULSE_BIN_DIR:-$USER_HOME/bin}"
CFG_DIR="${OVERPULSE_CFG_DIR:-$USER_HOME/.config/overpulse}"
AICORE_CFG_DIR="${OVERPULSE_AICORE_DIR:-$USER_HOME/.config/overpulse/aicore}"
STATE_DIR="${OVERPULSE_STATE_DIR:-$USER_HOME/.local/state/overpulse}"
LOCK_FILE="${OVERPULSE_WORKLOAD_LOCK:-$USER_HOME/.local/state/aicore/active_workload}"
SLOTS_USER_FILE="${OVERPULSE_SLOTS_JSON:-$USER_HOME/.local/share/aicore/slots.json}"
OUT_DIR="${OVERPULSE_RELEASE_OUT:-$USER_HOME/overpulse-releases}"
VERSION="${OVERPULSE_VERSION:-1.0}"
case "$VERSION" in
  *[!A-Za-z0-9._-]*|'') echo "Error: version must use letters, digits, dot, dash, or underscore" >&2; exit 2 ;;
esac

TS="$(date +%Y%m%d_%H%M%S)"
BACKUP_DIR="$STATE_DIR/ultimate-backups/$TS"
TMP_FILES=()

cleanup_temps() {
  local rc="${1:-0}"
  trap - EXIT INT TERM
  local tf
  for tf in "${TMP_FILES[@]:-}"; do
    [ -n "$tf" ] && [ -e "$tf" ] && rm -f "$tf" || true
  done
  if [ "$rc" -ne 0 ]; then
    echo "[ERROR] Script exited with status $rc. Backups preserved at: $BACKUP_DIR" >&2
  fi
  exit "$rc"
}
trap 'rc=$?; cleanup_temps "$rc"' EXIT
trap 'cleanup_temps 130' INT
trap 'cleanup_temps 143' TERM

register_tmp() {
  TMP_FILES+=("$1")
}

atomic_write() {
  local target="$1"
  local mode="${2:-0644}"
  mkdir -p "$(dirname "$target")"
  local tmp="${target}.tmp.$$.${RANDOM}"
  register_tmp "$tmp"
  cat > "$tmp"
  chmod "$mode" "$tmp"
  mv -f "$tmp" "$target"
}

backup_if_exists() {
  local target="$1"
  if [ -e "$target" ] || [ -L "$target" ]; then
    local rel="${target#/}"
    mkdir -p "$BACKUP_DIR/$(dirname "$rel")"
    cp -aL "$target" "$BACKUP_DIR/$rel" 2>/dev/null || true
  fi
}

check_bash_syntax() {
  local file="$1"
  if head -n 1 "$file" 2>/dev/null | grep -qE '^#!.*\b(ba)?sh\b'; then
    bash -n "$file"
  fi
}

STAGE_BIN="$STAGE_ROOT/system/bin"
STAGE_ETC="$STAGE_ROOT/system/etc/overpulse"
STAGE_AICORE="$STAGE_ETC/aicore"
STAGE_DESKTOP="$STAGE_ETC/desktop"
STAGE_LINUX="$STAGE_ETC/linux"

mkdir -p \
  "$STAGE_BIN" "$STAGE_AICORE" "$STAGE_DESKTOP" "$STAGE_LINUX" \
  "$BIN_DIR" "$CFG_DIR" "$AICORE_CFG_DIR" "$STATE_DIR" "$(dirname "$SLOTS_USER_FILE")" "$OUT_DIR"

# 1. Tighten permissions on secret/certification files (existing & new)
for secret in \
  "$CFG_DIR/cloud-keys.env" \
  "$CFG_DIR/play-certification.json" \
  "$STAGE_ETC/cloud-keys.env" \
  "$STAGE_ETC/play-certification.json"; do
  if [ -e "$secret" ]; then
    backup_if_exists "$secret"
    chmod 0600 "$secret"
  fi
done
if [ ! -f "$CFG_DIR/cloud-keys.env" ]; then
  atomic_write "$CFG_DIR/cloud-keys.env" 0600 <<'EOF'
# OverPulse Cloud Failover Keys (never commit or print values)
GROQ_API_KEY=
GEMINI_API_KEY=
OPENROUTER_API_KEY=
EOF
fi
if [ ! -f "$CFG_DIR/play-certification.json" ]; then
  atomic_write "$CFG_DIR/play-certification.json" 0600 <<'EOF'
{
  "profile": "overpulse-os",
  "status": "staged",
  "verified": false
}
EOF
fi

# 2. Repair & merge slots.json (preserving custom labels/slots/active_slot)
for sfile in "$SLOTS_USER_FILE" "$AICORE_CFG_DIR/slots.json" "$STAGE_AICORE/slots.json" "$STAGE_ETC/ai-slots.json"; do
  backup_if_exists "$sfile"
done

# Read stage defaults first and the user file last so user edits win.
python3 - "$STAGE_ETC/ai-slots.json" "$STAGE_AICORE/slots.json" "$AICORE_CFG_DIR/slots.json" "$SLOTS_USER_FILE" <<'PY'
import json, os, sys, tempfile
from pathlib import Path

targets = [Path(p) for p in sys.argv[1:]]
defaults = {
    "failover_chain": ["groq", "gemini", "openrouter", "local"],
    "active_slot": "local",
    "slots": {
        "local": {
            "label": "Local Ultron",
            "provider": "local",
            "endpoint": "http://127.0.0.1:8081/v1",
            "model": "ultron-local",
            "env_key": ""
        },
        "groq": {
            "label": "Groq Cloud",
            "provider": "groq",
            "endpoint": "https://api.groq.com/openai/v1",
            "model": "llama-3.3-70b-versatile",
            "env_key": "GROQ_API_KEY"
        },
        "gemini": {
            "label": "Gemini Cloud",
            "provider": "gemini",
            "endpoint": "https://generativelanguage.googleapis.com/v1beta/openai",
            "model": "gemini-2.5-flash",
            "env_key": "GEMINI_API_KEY"
        },
        "openrouter": {
            "label": "OpenRouter Free",
            "provider": "openrouter",
            "endpoint": "https://openrouter.ai/api/v1",
            "model": "openrouter/free",
            "env_key": "OPENROUTER_API_KEY"
        }
    }
}

def is_broken_url(url: str) -> bool:
    if not isinstance(url, str) or not url.strip():
        return True
    u = url.strip()
    return ("example.com" in u) or ("placeholder" in u) or ("TODO" in u) or ("localhost:0" in u)

merged_slots = {}
active_slot = None
failover_chain = None

for t in targets:
    if t.exists():
        try:
            data = json.loads(t.read_text("utf-8"))
        except Exception:
            continue
        if isinstance(data, dict):
            if isinstance(data.get("active_slot"), str) and data["active_slot"].strip():
                active_slot = data["active_slot"].strip()
            if isinstance(data.get("failover_chain"), list) and data["failover_chain"]:
                failover_chain = data["failover_chain"]
            raw_slots = data.get("slots")
            if isinstance(raw_slots, dict):
                for k, v in raw_slots.items():
                    if not isinstance(v, dict):
                        continue
                    cur = dict(merged_slots.get(k, {}))
                    for fk, fv in v.items():
                        if fv not in (None, ""):
                            cur[fk] = fv
                    merged_slots[k] = cur

final_slots = {}
for k, d in defaults["slots"].items():
    cur = dict(merged_slots.get(k, {}))
    for fk, fv in d.items():
        if fk == "endpoint":
            if is_broken_url(cur.get(fk, "")):
                cur[fk] = fv
        else:
            cur.setdefault(fk, fv)
    final_slots[k] = cur

for k, v in merged_slots.items():
    if k not in final_slots:
        final_slots[k] = v

out = {
    "failover_chain": failover_chain or defaults["failover_chain"],
    "active_slot": active_slot if active_slot in final_slots else defaults["active_slot"],
    "slots": final_slots,
}

payload = json.dumps(out, indent=2) + "\n"
for t in targets:
    t.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=".slots.", dir=str(t.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(payload)
        os.replace(tmp_name, t)
    except Exception:
        if os.path.exists(tmp_name):
            os.unlink(tmp_name)
        raise
PY

# 3. Stage desktop & Zorin presets + Linux rootfs slot
atomic_write "$STAGE_DESKTOP/desktop-theme.json" 0644 <<'EOF'
{
  "name": "OverPulse Desktop",
  "preset": "pxs-holo-clay",
  "mode": "dark",
  "available_modes": ["dark", "light", "zorin-hybrid"],
  "top_bar": { "enabled": true, "height_px": 30, "show_brand": true, "brand_text": "OVERPULSE", "show_clock": true },
  "dock": { "enabled": true, "position": "bottom", "floating": true, "blur_px": 18 },
  "widgets": { "enabled": true, "position": "right", "cards": ["clock", "calendar", "weather", "media", "sticky_checklist"] }
}
EOF

atomic_write "$STAGE_DESKTOP/zorin-layout.json" 0644 <<'EOF'
{
  "preset_id": "zorin-hybrid",
  "label": "Zorin-Style Desktop",
  "base_compat": "overpulse-desktop",
  "panel": { "position": "bottom", "start_menu": true, "show_window_list": true, "show_tray_status": true },
  "bridge": { "clipboard_sync": true, "notifications_mirror": true, "pc_compat_manifest": "pc_compat.json" },
  "workload_guard": { "respect_active_workload": true, "defer_optimizer_during_gaming": true }
}
EOF

if [ -n "${OVERPULSE_LINUX_IMAGE:-}" ] && [ -f "$OVERPULSE_LINUX_IMAGE" ]; then
  cp -f "$OVERPULSE_LINUX_IMAGE" "$STAGE_LINUX/$(basename "$OVERPULSE_LINUX_IMAGE")"
elif [ -z "$(find "$STAGE_LINUX" -type f 2>/dev/null | head -n 1)" ]; then
  printf 'overpulse-linux-rootfs-slot=ready\n' > "$STAGE_LINUX/README.slot"
fi

for f in desktop-theme.json zorin-layout.json; do
  [ -f "$CFG_DIR/$f" ] || cp -f "$STAGE_DESKTOP/$f" "$CFG_DIR/$f"
done

# 4. CLIs: overpulse-ai-slot, overpulse-ai-route, overpulse-desktop-mode, audit, optimize, first-boot, pack
atomic_write "$STAGE_BIN/overpulse-ai-slot" 0755 <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
SLOTS="${OVERPULSE_SLOTS_JSON:-$HOME/.local/share/aicore/slots.json}"
if [ ! -f "$SLOTS" ]; then
  STAGE_ROOT="${OVERPULSE_STAGE_ROOT:-$HOME/overpulse-os-stage}"
  if [ -f "$STAGE_ROOT/system/etc/overpulse/aicore/slots.json" ]; then
    SLOTS="$STAGE_ROOT/system/etc/overpulse/aicore/slots.json"
  elif [ -f "/system/etc/overpulse/aicore/slots.json" ]; then
    SLOTS="/system/etc/overpulse/aicore/slots.json"
  fi
fi
python3 - "$SLOTS" "${1:-list}" "${2:-}" <<'PY'
import json, os, sys, tempfile
from pathlib import Path
p, cmd, arg = Path(sys.argv[1]), sys.argv[2], sys.argv[3]
data = json.loads(p.read_text("utf-8")) if p.exists() else {"active_slot": "local", "slots": {}}
slots = data.get("slots", {})
if cmd == "use" and arg in slots:
    data["active_slot"] = arg
    p.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".slots.", dir=str(p.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(json.dumps(data, indent=2) + "\n")
        os.replace(tmp, p)
    except Exception:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise
    print(f"active_slot={arg}")
else:
    active = data.get("active_slot")
    for k, v in slots.items():
        mark = "*" if k == active else " "
        print(f"{mark} {k:10s} provider={v.get('provider','')} model={v.get('model','')} endpoint={v.get('endpoint','')}")
PY
EOF

atomic_write "$STAGE_BIN/overpulse-ai-route" 0755 <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

HOME_DIR="${HOME:-/data/local/tmp}"
LOCK_FILE="${OVERPULSE_WORKLOAD_LOCK:-$HOME_DIR/.local/state/aicore/active_workload}"
SLOTS_FILE="${OVERPULSE_SLOTS_JSON:-$HOME_DIR/.local/share/aicore/slots.json}"
[ -f "$SLOTS_FILE" ] || SLOTS_FILE="/system/etc/overpulse/aicore/slots.json"
ENV_FILE="${OVERPULSE_CLOUD_KEYS:-${OVERPULSE_CFG_DIR:-$HOME_DIR/.config/overpulse}/cloud-keys.env}"

load_env_safely() {
  [ -f "$ENV_FILE" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      ''|\#*) continue ;;
      *=*)
        line="${line#export }"
        key="${line%%=*}"
        val="${line#*=}"
        key="${key//[[:space:]]/}"
        case "$val" in
          \"*\") val="${val#\"}"; val="${val%\"}" ;;
          \'*\') val="${val#\'}"; val="${val%\'}" ;;
        esac
        case "$key" in
          GROQ_API_KEY|GEMINI_API_KEY|OPENROUTER_API_KEY)
            export "$key=$val"
            ;;
        esac
        ;;
    esac
  done < "$ENV_FILE"
}

cmd="${1:-status}"
case "$cmd" in
  status)
    locked="false"; [ -e "$LOCK_FILE" ] && locked="true"
    printf '{"workload_lock":%s,"slots_file":"%s"}\n' "$locked" "$SLOTS_FILE"
    ;;
  chain)
    python3 - "$SLOTS_FILE" <<'PY'
import json, sys
from pathlib import Path
d = json.loads(Path(sys.argv[1]).read_text("utf-8"))
print(" -> ".join(d.get("failover_chain", [])))
PY
    ;;
  ask)
    shift
    prompt="${*:-}"
    [ -n "$prompt" ] || { echo "Usage: overpulse-ai-route ask <prompt>" >&2; exit 2; }
    if [ -e "$LOCK_FILE" ]; then
      printf '{"status":"deferred","reason":"active_workload_lock"}\n'
      exit 0
    fi
    load_env_safely
    python3 - "$SLOTS_FILE" "$prompt" <<'PY'
import json, os, sys, urllib.parse, urllib.request
from pathlib import Path

slots_doc = json.loads(Path(sys.argv[1]).read_text("utf-8"))
prompt = sys.argv[2]
chain = slots_doc.get("failover_chain", ["groq", "gemini", "openrouter", "local"])
slots = slots_doc.get("slots", {})


def is_local_endpoint(endpoint):
    raw = str(endpoint or "").strip()
    if not raw:
        return False
    try:
        parsed = urllib.parse.urlparse(raw if "://" in raw else "//" + raw)
        host = (parsed.hostname or "").lower()
    except ValueError:
        return False
    return host in ("localhost", "127.0.0.1", "::1", "0.0.0.0") or host.startswith("127.")


def post_json(request, local):
    if local:
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        with opener.open(request, timeout=8) as resp:
            return json.loads(resp.read().decode("utf-8", "replace"))
    with urllib.request.urlopen(request, timeout=8) as resp:
        return json.loads(resp.read().decode("utf-8", "replace"))


for name in chain:
    cfg = slots.get(name)
    if not isinstance(cfg, dict):
        continue
    endpoint = str(cfg.get("endpoint", "") or "").rstrip("/")
    model = cfg.get("model", "")
    if not endpoint or not model:
        continue
    provider = str(cfg.get("provider", "") or "").strip().lower()
    local_provider = provider == "local"
    local_endpoint = local_provider or is_local_endpoint(endpoint)
    api_key = ""
    if not local_provider:
        env_key = cfg.get("env_key", "")
        api_key = os.environ.get(env_key, "") if env_key else ""
        if env_key and not api_key:
            continue
    url = f"{endpoint}/chat/completions"
    headers = {"Content-Type": "application/json"}
    if api_key and not local_endpoint:
        headers["Authorization"] = f"Bearer {api_key}"
    body = json.dumps({
        "model": model,
        "messages": [{"role": "user", "content": prompt}],
        "max_tokens": 256
    }).encode("utf-8")
    try:
        req = urllib.request.Request(url, data=body, headers=headers, method="POST")
        payload = post_json(req, local_endpoint)
        content = payload.get("choices", [{}])[0].get("message", {}).get("content", "")
        print(json.dumps({"slot": name, "model": model, "response": content}))
        sys.exit(0)
    except Exception:
        continue

print(json.dumps({"status": "unavailable", "tried": chain}))
sys.exit(1)
PY
    ;;
  *)
    echo "Usage: overpulse-ai-route {status|chain|ask <prompt>}" >&2
    exit 2
    ;;
esac
EOF

atomic_write "$STAGE_BIN/overpulse-desktop-mode" 0755 <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
HOME_DIR="${HOME:-/data/local/tmp}"
LOCK_FILE="${OVERPULSE_WORKLOAD_LOCK:-$HOME_DIR/.local/state/aicore/active_workload}"
STATE_FILE="${OVERPULSE_STATE_DIR:-$HOME_DIR/.local/state/overpulse}/desktop-mode.state"
LINUX_DIR="/system/etc/overpulse/linux"
[ -d "$LINUX_DIR" ] || LINUX_DIR="${OVERPULSE_STAGE_ROOT:-$HOME_DIR/overpulse-os-stage}/system/etc/overpulse/linux"
mkdir -p "$(dirname "$STATE_FILE")"
mode="${1:-status}"
case "$mode" in
  status)
    cur="$(cat "$STATE_FILE" 2>/dev/null || echo "phone")"
    locked="no"; [ -e "$LOCK_FILE" ] && locked="yes"
    printf '{"mode":"%s","workload_lock":"%s","linux_dir":"%s"}\n' "$cur" "$locked" "$LINUX_DIR"
    ;;
  phone|desktop|linux)
    if [ "$mode" = "linux" ] && [ -e "$LOCK_FILE" ]; then
      printf '{"status":"deferred","reason":"active_workload_lock"}\n'
      exit 0
    fi
    printf '%s\n' "$mode" > "$STATE_FILE"
    if [ "$mode" = "desktop" ] && command -v am >/dev/null 2>&1; then
      am start -n com.overpulse.desktop/.ui.OverPulseDesktopActivity >/dev/null 2>&1 || true
    fi
    if [ "$mode" = "linux" ] && [ -x "${OVERPULSE_LINUX_RUNNER:-}" ]; then
      "$OVERPULSE_LINUX_RUNNER" "$LINUX_DIR"
    fi
    printf '{"status":"ok","mode":"%s"}\n' "$mode"
    ;;
  *)
    echo "Usage: overpulse-desktop-mode {status|phone|desktop|linux}" >&2
    exit 2
    ;;
esac
EOF

atomic_write "$STAGE_BIN/overpulse-ultron-audit" 0755 <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
USER_HOME="${HOME:-/data/local/tmp}"
LOCK_FILE="${OVERPULSE_WORKLOAD_LOCK:-$USER_HOME/.local/state/aicore/active_workload}"
STAGE_ROOT="${OVERPULSE_STAGE_ROOT:-$USER_HOME/overpulse-os-stage}"
python3 - "$USER_HOME" "$LOCK_FILE" "$STAGE_ROOT" <<'PY'
import json, os, sys, urllib.request
from pathlib import Path
home, lock_path, stage_root = map(Path, sys.argv[1:4])
tools = [
    "overpulse-ai-route", "overpulse-ai-slot", "overpulse-desktop-mode",
    "overpulse-ultron-audit", "overpulse-optimize", "overpulse-pack-release", "overpulse-first-boot"
]
status = {
    t: {
        "in_bin": (home / "bin" / t).exists(),
        "in_stage": (stage_root / "system/bin" / t).exists(),
        "executable": os.access(stage_root / "system/bin" / t, os.X_OK) if (stage_root / "system/bin" / t).exists() else False
    }
    for t in tools
}
for var in ("NO_PROXY", "no_proxy"):
    parts = [p.strip() for p in os.environ.get(var, "").split(",") if p.strip()]
    for host in "127.0.0.1,localhost".split(","):
        if host not in parts:
            parts.append(host)
    os.environ[var] = ",".join(parts)
reachable = False
try:
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    for port in (8080, 8081):
        for path in ("/v1/models", "/health"):
            try:
                with opener.open(f"http://127.0.0.1:{port}{path}", timeout=1.5) as r:
                    if 200 <= r.status < 300:
                        reachable = True
                        break
            except Exception:
                pass
        if reachable:
            break
except Exception:
    reachable = False
print(json.dumps({
    "workload_lock_active": lock_path.exists(),
    "dual_slots_staged": (stage_root / "system/etc/overpulse/aicore/slots.json").exists() and (stage_root / "system/etc/overpulse/ai-slots.json").exists(),
    "ultron_reachable": reachable,
    "tools": status,
}, indent=2))
PY
EOF

atomic_write "$STAGE_BIN/overpulse-optimize" 0755 <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
USER_HOME="${HOME:-/data/local/tmp}"
CFG_DIR="${OVERPULSE_CFG_DIR:-$USER_HOME/.config/overpulse}"
STATE_DIR="${OVERPULSE_STATE_DIR:-$USER_HOME/.local/state/overpulse}"
LOCK_FILE="${OVERPULSE_WORKLOAD_LOCK:-$USER_HOME/.local/state/aicore/active_workload}"
OPT_STATE="$STATE_DIR/optimizer-state.json"
mkdir -p "$CFG_DIR" "$STATE_DIR"
[ -e "$LOCK_FILE" ] && { printf '{"status":"deferred","reason":"active_workload_lock"}\n'; exit 0; }
python3 - "$CFG_DIR" "$OPT_STATE" <<'PY'
import hashlib, json, os, sys, tempfile, time
from pathlib import Path
cfg_dir, state_path = map(Path, sys.argv[1:3])
actions = []
mood = cfg_dir / "mood-lockscreen.json"
if mood.exists():
    try:
        data = json.loads(mood.read_text("utf-8"))
        if isinstance(data, dict) and "ok" in data:
            data.pop("ok", None)
            fd, tmp = tempfile.mkstemp(prefix=".mood.", dir=str(cfg_dir))
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                fh.write(json.dumps(data, indent=2) + "\n")
            os.replace(tmp, mood)
            actions.append("stripped_stray_ok")
    except Exception:
        pass
digest = hashlib.sha256(str(sorted(p.name for p in cfg_dir.glob("*"))).encode()).hexdigest()
prev = {}
if state_path.exists():
    try: prev = json.loads(state_path.read_text("utf-8"))
    except Exception: prev = {}
payload = {
    "updated_at": int(time.time()),
    "digest": digest,
    "actions": actions,
    "status": "noop_optimal" if (prev.get("digest") == digest and not actions) else "optimized"
}
fd, tmp = tempfile.mkstemp(prefix=".opt.", dir=str(state_path.parent))
with os.fdopen(fd, "w", encoding="utf-8") as fh:
    fh.write(json.dumps(payload, indent=2) + "\n")
os.replace(tmp, state_path)
print(json.dumps(payload, indent=2))
PY
EOF

FIRST_BOOT="$STAGE_BIN/overpulse-first-boot"
backup_if_exists "$FIRST_BOOT"
atomic_write "$FIRST_BOOT" 0755 <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
HOME_DIR="${HOME:-/data/local/tmp}"
STAGE_ROOT="${OVERPULSE_STAGE_ROOT:-$HOME_DIR/overpulse-os-stage}"
CFG_DIR="${OVERPULSE_CFG_DIR:-$HOME_DIR/.config/overpulse}"
AICORE_CFG_DIR="${OVERPULSE_AICORE_DIR:-$CFG_DIR/aicore}"
BIN_DIR="${OVERPULSE_BIN_DIR:-$HOME_DIR/bin}"
SLOTS_DEST="${OVERPULSE_SLOTS_JSON:-$HOME_DIR/.local/share/aicore/slots.json}"
if [ -n "${OVERPULSE_SYSTEM_ETC:-}" ]; then
  ETC="$OVERPULSE_SYSTEM_ETC"
elif [ -d "/system/etc/overpulse/desktop" ] || [ -f "/system/etc/overpulse/aicore/slots.json" ]; then
  ETC="/system/etc/overpulse"
else
  ETC="$STAGE_ROOT/system/etc/overpulse"
fi
if [ -n "${OVERPULSE_SYSTEM_BIN:-}" ]; then
  BIN_SRC="$OVERPULSE_SYSTEM_BIN"
elif [ -f "/system/bin/overpulse-desktop-mode" ]; then
  BIN_SRC="/system/bin"
else
  BIN_SRC="$STAGE_ROOT/system/bin"
fi
mkdir -p "$CFG_DIR" "$AICORE_CFG_DIR" "$(dirname "$SLOTS_DEST")" "$BIN_DIR"
if [ -f "$ETC/aicore/slots.json" ] && [ ! -f "$SLOTS_DEST" ]; then
  cp -f "$ETC/aicore/slots.json" "$SLOTS_DEST"
fi
for f in desktop-theme.json zorin-layout.json desktop-shell.html; do
  if [ -f "$ETC/desktop/$f" ] && [ ! -f "$CFG_DIR/$f" ]; then
    cp -f "$ETC/desktop/$f" "$CFG_DIR/$f"
  fi
done
for b in overpulse-ai-route overpulse-ai-slot overpulse-desktop-mode overpulse-ultron-audit overpulse-optimize overpulse-pack-release; do
  if [ -f "$BIN_SRC/$b" ] && [ ! -f "$BIN_DIR/$b" ]; then
    cp -f "$BIN_SRC/$b" "$BIN_DIR/$b"
    chmod 0755 "$BIN_DIR/$b"
  fi
done
EOF

atomic_write "$STAGE_BIN/overpulse-pack-release" 0755 <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
STAGE_ROOT="${OVERPULSE_STAGE_ROOT:-$HOME/overpulse-os-stage}"
OUT_DIR="${OVERPULSE_RELEASE_OUT:-$HOME/overpulse-releases}"
VERSION="${1:-1.0}"
case "$VERSION" in
  *[!A-Za-z0-9._-]*|'') echo "Error: version must use letters, digits, dot, dash, or underscore" >&2; exit 2 ;;
esac
mkdir -p "$OUT_DIR"
while IFS= read -r -d '' f; do
  if head -n 1 "$f" 2>/dev/null | grep -qE '^#!.*\b(ba)?sh\b'; then
    bash -n "$f"
  fi
done < <(find "$STAGE_ROOT/system/bin" -type f -name 'overpulse-*' -print0 2>/dev/null || true)
(
  cd "$STAGE_ROOT"
  rm -f SHA256SUMS
  find . -type f ! -name 'SHA256SUMS' -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum > SHA256SUMS
  sha256sum -c SHA256SUMS >/dev/null
)
STAMP="$(date +%Y%m%d)"
ARCHIVE="$OUT_DIR/overpulse-os-${VERSION}-${STAMP}.tar.gz"
tar --sort=name -czf "$ARCHIVE" -C "$(dirname "$STAGE_ROOT")" "$(basename "$STAGE_ROOT")"
sha256sum "$ARCHIVE" > "${ARCHIVE}.sha256"
echo "Packed & verified: $ARCHIVE"
EOF

# 5. Preserve valid existing overpulse-pc-compat or add safe fallback
PC_COMPAT_USER="$BIN_DIR/overpulse-pc-compat"
if [ -f "$PC_COMPAT_USER" ] && bash -n "$PC_COMPAT_USER" 2>/dev/null; then
  cp -f "$PC_COMPAT_USER" "$STAGE_BIN/overpulse-pc-compat"
  chmod 0755 "$STAGE_BIN/overpulse-pc-compat"
else
  backup_if_exists "$PC_COMPAT_USER"
  atomic_write "$STAGE_BIN/overpulse-pc-compat" 0755 <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
CFG="${HOME:-/data/local/tmp}/.config/overpulse/pc_compat.json"
[ -f "$CFG" ] && cat "$CFG" || echo '{"compat":"unified","status":"fallback"}'
EOF
  cp -f "$STAGE_BIN/overpulse-pc-compat" "$PC_COMPAT_USER"
fi

# 6. Mirror binaries & validate bash syntax
for tool in overpulse-ai-route overpulse-ai-slot overpulse-desktop-mode overpulse-ultron-audit overpulse-optimize overpulse-pack-release overpulse-first-boot overpulse-pc-compat; do
  check_bash_syntax "$STAGE_BIN/$tool"
  backup_if_exists "$BIN_DIR/$tool"
  cp -f "$STAGE_BIN/$tool" "$BIN_DIR/$tool"
  chmod 0755 "$BIN_DIR/$tool"
done

# 7. Optional AOSP wiring (device tree tools/configs, overpulse_unified.mk, Android.bp)
if [ -n "${AOSP_ROOT:-}" ] && [ -d "$AOSP_ROOT/packages/apps" ]; then
  DEVICE_COMMON="$AOSP_ROOT/device/overpulse/common"
  DEVICE_BIN="$DEVICE_COMMON/bin"
  DEVICE_CFG="$DEVICE_COMMON/config"
  mkdir -p "$DEVICE_BIN" "$DEVICE_CFG/aicore" "$DEVICE_CFG/desktop"
  AOSP_TOOLS="overpulse-ai-route overpulse-ai-slot overpulse-desktop-mode overpulse-ultron-audit overpulse-optimize overpulse-pack-release overpulse-first-boot overpulse-pc-compat"
  SYS_EXT_BIN="$STAGE_ROOT/system_ext/bin"
  mkdir -p "$SYS_EXT_BIN"
  for tool in $AOSP_TOOLS; do
    [ -f "$STAGE_BIN/$tool" ] || continue
    backup_if_exists "$DEVICE_BIN/$tool"
    cp -f "$STAGE_BIN/$tool" "$DEVICE_BIN/$tool"
    chmod 0755 "$DEVICE_BIN/$tool"
    cp -f "$STAGE_BIN/$tool" "$SYS_EXT_BIN/$tool"
    chmod 0755 "$SYS_EXT_BIN/$tool"
  done
  if [ -f "$STAGE_AICORE/slots.json" ]; then
    backup_if_exists "$DEVICE_CFG/aicore/slots.json"
    cp -f "$STAGE_AICORE/slots.json" "$DEVICE_CFG/aicore/slots.json"
  fi
  if [ -f "$STAGE_ETC/ai-slots.json" ]; then
    backup_if_exists "$DEVICE_CFG/aicore/ai-slots.json"
    cp -f "$STAGE_ETC/ai-slots.json" "$DEVICE_CFG/aicore/ai-slots.json"
  fi
  for f in desktop-theme.json zorin-layout.json; do
    if [ -f "$STAGE_DESKTOP/$f" ]; then
      backup_if_exists "$DEVICE_CFG/desktop/$f"
      cp -f "$STAGE_DESKTOP/$f" "$DEVICE_CFG/desktop/$f"
    fi
  done
  entries=()
  for tool in $AOSP_TOOLS; do
    if [ -f "$DEVICE_BIN/$tool" ]; then
      entries+=("device/overpulse/common/bin/$tool:\$(TARGET_COPY_OUT_SYSTEM_EXT)/bin/$tool")
    fi
  done
  for pair in "aicore/slots.json:etc/overpulse/aicore/slots.json" \
    "aicore/ai-slots.json:etc/overpulse/ai-slots.json" \
    "desktop/desktop-theme.json:etc/overpulse/desktop/desktop-theme.json" \
    "desktop/zorin-layout.json:etc/overpulse/desktop/zorin-layout.json"; do
    src="${pair%%:*}"
    dst="${pair#*:}"
    if [ -f "$DEVICE_CFG/$src" ]; then
      entries+=("device/overpulse/common/config/$src:\$(TARGET_COPY_OUT_SYSTEM)/$dst")
    fi
  done
  {
    echo "# Generated by overpulse-ultimate-unified.sh."
    if [ "${#entries[@]}" -gt 0 ]; then
      echo "PRODUCT_COPY_FILES += \\"
      last=$(( ${#entries[@]} - 1 ))
      for i in "${!entries[@]}"; do
        if [ "$i" -eq "$last" ]; then
          printf '    %s\n' "${entries[$i]}"
        else
          printf '    %s \\\n' "${entries[$i]}"
        fi
      done
    fi
  } > "$DEVICE_COMMON/overpulse_unified.mk"
  PRODUCT_MK="$AOSP_ROOT/device/overpulse/arm64/overpulse_arm64.mk"
  if [ -f "$PRODUCT_MK" ] && ! grep -qF 'inherit-product, device/overpulse/common/overpulse_unified.mk' "$PRODUCT_MK"; then
    backup_if_exists "$PRODUCT_MK"
    printf '\n# Added by overpulse-ultimate-unified.sh\n$(call inherit-product, device/overpulse/common/overpulse_unified.mk)\n' >> "$PRODUCT_MK"
  fi
  APP_DIR="$AOSP_ROOT/packages/apps/OverPulseDesktop"
  if [ -d "$APP_DIR" ]; then
    backup_if_exists "$APP_DIR/Android.bp"
    atomic_write "$APP_DIR/Android.bp" 0644 <<'EOF'
android_app {
    name: "OverPulseDesktop",
    srcs: ["src/**/*.kt"],
    resource_dirs: ["res"],
    manifest: "AndroidManifest.xml",
    platform_apis: true,
    certificate: "platform",
    privileged: true,
    static_libs: [
        "kotlin-stdlib",
        "androidx.annotation_annotation",
    ],
}
EOF
  fi
fi

# 8. Execute optimization, audit, route chain check, and release pack
"$BIN_DIR/overpulse-optimize"
"$BIN_DIR/overpulse-ultron-audit"
"$BIN_DIR/overpulse-ai-route" chain
"$BIN_DIR/overpulse-pack-release" "$VERSION"
