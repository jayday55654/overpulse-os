#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# OverPulse OS - Unified Master Repair, Optimization, Launcher & AOSP Script
# Modes:
#   ./overpulse-agent-master.sh              # Apply fixes, optimize, stage, pack
#   ./overpulse-agent-master.sh --check-only # Read-only audit + syntax/checksum check
#
# Guarantees:
#   - Atomic writes + backups before mutating files
#   - phone-hud.state isolated from desktop-mode.state + data-ui-mode CSS gating
#   - slots.json per-field merge (slots + endpoint schema) and alias normalization
#   - groq -> gemini -> openrouter -> local failover chain kept in merged slots
#   - cloud-keys.env & play-certification.json kept 0600, never staged, never in SHA256SUMS
#   - active_workload deferral on AI, optimizer, Linux mode, PC compat, Filee wrapper
#   - Full AOSP wiring: system_ext/bin, system/etc/overpulse, freeform/privapp XMLs,
#     UCLAMP/SurfaceFlinger props, init.overpulse.rc, Launcher + OverPulsePlayHub APK
#   - PlayHub bundle from repo dist/, OVERPULSE_PLAYHUB_DIR, or optional npm build
# ==============================================================================

CHECK_ONLY=0
case "${1:-}" in
  --check-only) CHECK_ONLY=1 ;;
  -h|--help)
    cat <<'USAGE_EOF'
Usage: overpulse-agent-master.sh [--check-only]

  (no option)   Apply fixes, stage OS configs, optimize, wire AOSP/PlayHub, and pack.
  --check-only  Read-only audit plus syntax and checksum checks.
  -h, --help    Show this help.

Environment overrides: OVERPULSE_REPO_ROOT, OVERPULSE_STAGE_ROOT,
OVERPULSE_BIN_DIR, OVERPULSE_CFG_DIR, OVERPULSE_AICORE_DIR,
OVERPULSE_STATE_DIR, OVERPULSE_WORKLOAD_LOCK, OVERPULSE_SLOTS_JSON,
OVERPULSE_RELEASE_OUT, OVERPULSE_VERSION, AOSP_ROOT, OVERPULSE_LINUX_IMAGE,
OVERPULSE_LINUX_RUNNER, OVERPULSE_LAUNCHER_PKG, OVERPULSE_PLAYHUB_DIR,
OVERPULSE_PLAYHUB_BUILD.
USAGE_EOF
    exit 0
    ;;
  "") ;;
  *)
    echo "Usage: overpulse-agent-master.sh [--check-only]" >&2
    exit 2
    ;;
esac

USER_HOME="${HOME:-/data/local/tmp}"
CALLER_PWD="$(pwd)"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -n "${OVERPULSE_REPO_ROOT:-}" ]; then
  REPO_ROOT="$OVERPULSE_REPO_ROOT"
elif [ -f "$CALLER_PWD/overpulse-desktop-master.sh" ] || [ -d "$CALLER_PWD/hub-ui" ]; then
  REPO_ROOT="$CALLER_PWD"
elif [ -f "$SCRIPT_DIR/overpulse-desktop-master.sh" ] || [ -d "$SCRIPT_DIR/hub-ui" ]; then
  REPO_ROOT="$SCRIPT_DIR"
else
  REPO_ROOT="$CALLER_PWD"
fi
PLAYHUB_DIR="${OVERPULSE_PLAYHUB_DIR:-}"
PLAYHUB_BUILD="${OVERPULSE_PLAYHUB_BUILD:-0}"
PLAYHUB_WANT_BUILD=0
case "$PLAYHUB_BUILD" in 1|true|yes|on) PLAYHUB_WANT_BUILD=1 ;; esac
STAGE_ROOT="${OVERPULSE_STAGE_ROOT:-$USER_HOME/overpulse-os-stage}"
BIN_DIR="${OVERPULSE_BIN_DIR:-$USER_HOME/bin}"
CFG_DIR="${OVERPULSE_CFG_DIR:-$USER_HOME/.config/overpulse}"
AICORE_CFG_DIR="${OVERPULSE_AICORE_DIR:-$CFG_DIR/aicore}"
STATE_DIR="${OVERPULSE_STATE_DIR:-$USER_HOME/.local/state/overpulse}"
LOCK_FILE="${OVERPULSE_WORKLOAD_LOCK:-$USER_HOME/.local/state/aicore/active_workload}"
SLOTS_USER_FILE="${OVERPULSE_SLOTS_JSON:-${OVERPULSE_SHARE_DIR:-$USER_HOME/.local/share/aicore}/slots.json}"
OUT_DIR="${OVERPULSE_RELEASE_OUT:-$USER_HOME/overpulse-releases}"
VERSION="${OVERPULSE_VERSION:-1.0}"
LAUNCHER_PKG="${OVERPULSE_LAUNCHER_PKG:-com.overpulse.launcher}"

STAGE_BIN="$STAGE_ROOT/system/bin"
STAGE_ETC="$STAGE_ROOT/system/etc/overpulse"
STAGE_AICORE="$STAGE_ETC/aicore"
STAGE_DESKTOP="$STAGE_ETC/desktop"
STAGE_LINUX="$STAGE_ETC/linux"
STAGE_PLAYHUB="$STAGE_ETC/playhub-ui"
STAGE_PERMS="$STAGE_ROOT/system/etc/permissions"
STAGE_SYSEXT_PERMS="$STAGE_ROOT/system_ext/etc/permissions"
STAGE_INIT="$STAGE_ROOT/system/etc/init"

TS="$(date +%Y%m%d_%H%M%S)"
BACKUP_DIR="$STATE_DIR/agent-backups/$TS"
TMP_FILES=()

cleanup_temps() {
  local rc="${1:-0}"
  trap - EXIT INT TERM
  local tf
  if [ "${#TMP_FILES[@]}" -gt 0 ]; then
    for tf in "${TMP_FILES[@]}"; do
      [ -n "$tf" ] && [ -e "$tf" ] && rm -f "$tf" || true
    done
  fi
  if [ "$rc" -ne 0 ] && [ "$CHECK_ONLY" -eq 0 ]; then
    echo "[AGENT_ERR] exit=$rc backups=$BACKUP_DIR" >&2
  fi
  exit "$rc"
}
trap 'rc=$?; cleanup_temps "$rc"' EXIT
trap 'cleanup_temps 130' INT
trap 'cleanup_temps 143' TERM

register_tmp() { TMP_FILES+=("$1"); }

backup_if_exists() {
  local target="$1"
  if [ -e "$target" ] || [ -L "$target" ]; then
    local rel="${target#/}"
    mkdir -p "$BACKUP_DIR/$(dirname "$rel")"
    cp -aL "$target" "$BACKUP_DIR/$rel" 2>/dev/null \
      || cp -RL "$target" "$BACKUP_DIR/$rel" 2>/dev/null \
      || cp -r "$target" "$BACKUP_DIR/$rel" 2>/dev/null \
      || true
  fi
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

overpulse_audit_and_merge_slots() {
  local mode="${1:-apply}"
  local slots_file="${2:-${OVERPULSE_SHARE_DIR:-${HOME:-/data/local/tmp}/.local/share/aicore}/slots.json}"
  local cfg_dir="${3:-${OVERPULSE_CFG_DIR:-${HOME:-/data/local/tmp}/.config/overpulse}}"
  local stage_root="${4:-${OVERPULSE_STAGE_ROOT:-${HOME:-/data/local/tmp}/overpulse-os-stage}}"
  local backup_dir="${5:-${OVERPULSE_BACKUP_DIR:-${OVERPULSE_STATE_DIR:-${HOME:-/data/local/tmp}/.local/state/overpulse}/theme-schema-backups/$(date +%Y%m%d_%H%M%S)}}"
  local aicore_dir="${OVERPULSE_AICORE_DIR:-$cfg_dir/aicore}"

  if [ "$mode" = "apply" ]; then
    mkdir -p "$(dirname "$slots_file")" "$cfg_dir"
  fi

  python3 - "$mode" "$slots_file" "$stage_root" "$backup_dir" "$aicore_dir" <<'PY'
import json, os, shutil, sys, tempfile
from pathlib import Path

mode, slots_s, stage_s, backup_s, aicore_s = sys.argv[1:6]
apply = mode != "check"
slots_path, stage_root, backup_root = Path(slots_s), Path(stage_s), Path(backup_s)
stage_etc = stage_root / "system/etc/overpulse"
targets = [
    slots_path,
    Path(aicore_s) / "slots.json",
    stage_etc / "aicore/slots.json",
    stage_etc / "ai-slots.json",
]

canonical_slots = ("groq", "gemini", "openrouter")
aliases = {
    "command": "local",
    "groq_fast": "groq",
    "gemini_flash": "gemini",
    "openrouter_free": "openrouter",
}
defaults = {
    "schema": "overpulse-ai-slots-v1",
    "endpoint": "http://127.0.0.1:8081/v1",
    "failover_chain": ["groq", "gemini", "openrouter", "local"],
    "active_slot": "local",
    "slots": {
        "local": {
            "label": "Local Ultron",
            "provider": "local",
            "endpoint": "http://127.0.0.1:8081/v1",
            "model": "ultron-local",
            "env_key": "",
        },
        "groq": {
            "label": "Groq Cloud",
            "provider": "groq",
            "endpoint": "https://api.groq.com/openai/v1",
            "model": "llama-3.3-70b-versatile",
            "env_key": "GROQ_API_KEY",
        },
        "gemini": {
            "label": "Gemini Cloud",
            "provider": "gemini",
            "endpoint": "https://generativelanguage.googleapis.com/v1beta/openai",
            "model": "gemini-2.5-flash",
            "env_key": "GEMINI_API_KEY",
        },
        "openrouter": {
            "label": "OpenRouter Free",
            "provider": "openrouter",
            "endpoint": "https://openrouter.ai/api/v1",
            "model": "openrouter/free",
            "env_key": "OPENROUTER_API_KEY",
        },
    },
}
field_aliases = {"base_url": "endpoint", "url": "endpoint", "api_key_env": "env_key"}
reserved_keys = (
    "schema", "endpoint", "base_url", "url", "api_key_env",
    "failover_chain", "fallback_chain", "failover", "active_slot", "slots", "providers",
)

def bad_url(value):
    return (
        (not isinstance(value, str))
        or (not value.strip())
        or any(marker in value for marker in ("example.com", "placeholder", "TODO", "localhost:0"))
    )

def backup_file(path):
    if not apply or not path.exists() or path.is_symlink() or not path.is_file():
        return
    rel = str(path).lstrip("/")
    dst = backup_root / rel
    if dst.exists():
        return
    dst.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(path, dst)

def atomic_write(path, text, mode_bits=0o644):
    if path.exists() and not path.is_symlink():
        try:
            if path.read_text("utf-8") == text and (path.stat().st_mode & 0o777) == mode_bits:
                return False
        except OSError:
            pass
        backup_file(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=f".{path.name}.", suffix=".tmp", dir=str(path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(text)
        os.chmod(tmp, mode_bits)
        os.replace(tmp, path)
    except Exception:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise
    return True

def normalize_slot(raw_key, raw):
    if not isinstance(raw, dict):
        return None, None
    raw_name = str(raw_key).strip()
    k = aliases.get(raw_name, raw_name)
    if not k:
        return None, None
    cur = {}
    for fk, fv in raw.items():
        if fv in (None, ""):
            continue
        canonical = field_aliases.get(fk, fk)
        if fk in field_aliases and canonical in raw and raw[canonical] not in (None, ""):
            continue
        cur[canonical] = fv
    if "provider" not in cur and k in ("local", "groq", "gemini", "openrouter"):
        cur["provider"] = k
    return k, cur

def legacy_provider_slots(doc):
    result = {}
    raw = doc.get("providers")
    if isinstance(raw, dict):
        for raw_key, raw_value in raw.items():
            name, entry = normalize_slot(raw_key, raw_value)
            if name:
                result[name] = entry
    elif isinstance(raw, list):
        for idx, item in enumerate(raw):
            if not isinstance(item, dict):
                continue
            name = (
                item.get("slot") or item.get("name") or item.get("id")
                or item.get("provider") or item.get("type") or f"provider{idx + 1}"
            )
            name, entry = normalize_slot(name, item)
            if name:
                result[name] = entry
    return result

merged, top_extras = {}, {}
active_slot, chain, schema, top_endpoint = None, None, None, None
for target in reversed(targets):
    if not target.exists():
        continue
    try:
        doc = json.loads(target.read_text("utf-8"))
        if not isinstance(doc, dict):
            raise ValueError("top-level JSON must be an object")
    except Exception:
        if apply and target == slots_path:
            quarantine = slots_path.with_suffix(f".corrupt.{os.getpid()}")
            try:
                if not quarantine.exists():
                    shutil.copy2(target, quarantine)
            except OSError:
                pass
        continue
    if isinstance(doc.get("schema"), str) and doc["schema"].strip():
        schema = doc["schema"].strip()
    candidate = doc.get("endpoint") if isinstance(doc.get("endpoint"), str) else None
    if not candidate:
        for legacy_name in ("base_url", "url"):
            if isinstance(doc.get(legacy_name), str):
                candidate = doc[legacy_name]
                break
    if isinstance(candidate, str) and not bad_url(candidate):
        top_endpoint = candidate.strip()
    if isinstance(doc.get("active_slot"), str) and doc["active_slot"].strip():
        a = doc["active_slot"].strip()
        active_slot = aliases.get(a, a)
    raw_chain = None
    for chain_key in ("failover_chain", "fallback_chain", "failover"):
        if isinstance(doc.get(chain_key), list):
            raw_chain = doc[chain_key]
            break
    if raw_chain:
        mapped = []
        for item in raw_chain:
            if isinstance(item, str) and item.strip():
                name = aliases.get(item.strip(), item.strip())
                if name not in mapped:
                    mapped.append(name)
        if mapped:
            chain = mapped
    slot_sources = [legacy_provider_slots(doc)]
    if isinstance(doc.get("slots"), dict):
        parsed_slots = {}
        for raw_key, raw_value in doc["slots"].items():
            name, entry = normalize_slot(raw_key, raw_value)
            if name:
                parsed_slots[name] = entry
        slot_sources.append(parsed_slots)
    for source in slot_sources:
        for name, entry in source.items():
            current = dict(merged.get(name, {}))
            for field, value in entry.items():
                if value in (None, ""):
                    continue
                current[field] = value
            merged[name] = current
    for key, value in doc.items():
        if key not in reserved_keys:
            top_extras[key] = value

final_slots = {}
for name, slot_defaults in defaults["slots"].items():
    current = dict(merged.get(name, {}))
    for field, default_value in slot_defaults.items():
        if field == "endpoint":
            if bad_url(current.get(field, "")):
                current[field] = default_value
        elif field not in current:
            current[field] = default_value
    final_slots[name] = {key: current[key] for key in sorted(current)}
for name, entry in merged.items():
    final_slots.setdefault(name, entry)

final_chain = list(chain) if chain else list(defaults["failover_chain"])
if chain and all(name in final_chain for name in canonical_slots):
    slots_in_chain = [idx for idx, name in enumerate(final_chain) if name in canonical_slots]
    reordered = list(final_chain)
    for idx, name in zip(slots_in_chain, canonical_slots):
        reordered[idx] = name
    final_chain = reordered

final_active = active_slot if active_slot in final_slots else defaults["active_slot"]
out = {
    "schema": schema or defaults["schema"],
    "endpoint": top_endpoint or (final_slots.get("local") or {}).get("endpoint") or defaults["endpoint"],
    "failover_chain": final_chain,
    "active_slot": final_active,
    "slots": final_slots,
}
for key, value in top_extras.items():
    out.setdefault(key, value)

payload = json.dumps(out, indent=2) + "\n"
if not apply:
    stale = [str(t) for t in targets if not t.is_file() or t.read_text("utf-8", "replace") != payload]
    print("ISSUES=" + (",".join(f"SLOTS_OUT_OF_DATE:{p}" for p in stale) if stale else "NONE"))
    sys.exit(1 if stale else 0)
for target in targets:
    atomic_write(target, payload, 0o644)
print("ISSUES=NONE")
PY
}

check_bash_syntax() {
  local file="$1"
  if head -n 1 "$file" 2>/dev/null | grep -qE '^#!.*\b(ba)?sh\b'; then
    bash -n "$file"
  fi
}

run_audit() {
  python3 - "$USER_HOME" "$STAGE_ROOT" "$CFG_DIR" "$SLOTS_USER_FILE" "$LOCK_FILE" "$STATE_DIR" "$REPO_ROOT" <<'PY'
import json, os, re, sys, urllib.request
from pathlib import Path

home, stage, cfg, slots_user, lock, state_dir, repo_root = map(Path, sys.argv[1:8])
env_file = cfg / "cloud-keys.env"
cert_file = cfg / "play-certification.json"
SECRET_NAMES = ("cloud-keys.env", "play-certification.json")
REQUIRED_CHAIN = ("groq", "gemini", "openrouter")

def bad_endpoint(value):
    text = str(value or "")
    return (not text.strip()) or any(x in text for x in ("example.com", "placeholder", "TODO", "localhost:0"))

report = {
    "stage_exists": stage.exists(),
    "workload_lock_active": lock.exists() or Path("/data/local/overpulse/state/active_workload").exists(),
    "secrets_excluded_from_checksums": True,
    "secrets_ok": True,
    "secrets_staged": {},
    "quoted_env_warnings": [],
    "secret_modes": {},
    "slot_files": {},
    "slots_ok": False,
    "failover_chain_ok": False,
    "endpoints_ok": False,
    "endpoint_schema": False,
    "canonical_schema": False,
    "theme_configs_ok": False,
    "launcher_and_permissions_ok": False,
    "perf_configs_ok": False,
    "local_proxy_bypass": False,
    "health_proxy_bypass": False,
    "workload_deferral": {},
    "state_isolation": False,
    "css_surface_gating": False,
    "script_syntax": {},
    "ultron_8080": "unreachable",
    "ultron_8081": "unreachable",
    "ultron_health": "unreachable",
}

for p in (env_file, cert_file):
    if p.exists():
        mode = oct(p.stat().st_mode & 0o777)
        report["secret_modes"][p.name] = mode
        if mode != "0o600":
            report["secrets_ok"] = False

if env_file.exists():
    for i, line in enumerate(env_file.read_text("utf-8", "replace").splitlines(), 1):
        s = line.strip()
        if not s or s.startswith("#") or "=" not in s:
            continue
        k, v = s.split("=", 1)
        if re.match(r'^["\'].*["\']$', v.strip()):
            report["quoted_env_warnings"].append({"line": i, "key": k.strip()})

for name in SECRET_NAMES:
    staged = sorted(str(p) for p in stage.rglob(name)) if stage.exists() else []
    report["secrets_staged"][name] = staged
    if staged:
        report["secrets_ok"] = False

for checksums in (stage / "SHA256SUMS", repo_root / "SHA256SUMS"):
    if checksums.exists():
        txt = checksums.read_text("utf-8", "replace")
        if any(name in txt for name in SECRET_NAMES):
            report["secrets_excluded_from_checksums"] = False
            report["secrets_ok"] = False

def legacy_keys(value, prefix=""):
    found = []
    if isinstance(value, dict):
        for k, v in value.items():
            path = f"{prefix}.{k}" if prefix else str(k)
            if k in ("providers", "base_url", "api_key_env", "failover"):
                found.append(path)
            found.extend(legacy_keys(v, path))
    elif isinstance(value, list):
        for idx, item in enumerate(value):
            found.extend(legacy_keys(item, f"{prefix}[{idx}]"))
    return found

slot_paths = (
    slots_user,
    cfg / "aicore/slots.json",
    stage / "system/etc/overpulse/aicore/slots.json",
    stage / "system/etc/overpulse/ai-slots.json",
)
canonical_schema = True
for sf in slot_paths:
    if not sf.exists():
        report["slot_files"][str(sf)] = "missing"
        canonical_schema = False
        continue
    try:
        d = json.loads(sf.read_text("utf-8"))
        if not isinstance(d, dict):
            raise ValueError("slots root is not an object")
        slots = d.get("slots") if isinstance(d.get("slots"), dict) else {}
        bad = [
            k for k, v in slots.items()
            if not isinstance(v, dict) or not v.get("endpoint") or bad_endpoint(v.get("endpoint"))
        ]
        legacy = legacy_keys(d)
        if legacy:
            canonical_schema = False
        report["slot_files"][str(sf)] = {
            "chain": d.get("failover_chain"),
            "active": d.get("active_slot"),
            "bad_endpoints": bad,
            "schema": d.get("schema"),
            "endpoint": d.get("endpoint"),
            "legacy_keys": legacy,
        }
    except Exception as e:
        canonical_schema = False
        report["slot_files"][str(sf)] = f"invalid_json:{type(e).__name__}"
report["canonical_schema"] = canonical_schema

primary = next((sf for sf in slot_paths if sf.exists()), None)
if primary is not None and isinstance(report["slot_files"].get(str(primary)), dict):
    try:
        d = json.loads(primary.read_text("utf-8"))
        slots = d.get("slots") if isinstance(d.get("slots"), dict) else {}
        chain = d.get("failover_chain")
        if isinstance(chain, list) and all(isinstance(x, str) for x in chain):
            indices = [chain.index(name) if name in chain else -1 for name in REQUIRED_CHAIN]
            report["failover_chain_ok"] = all(i >= 0 for i in indices) and indices == sorted(indices)
        schema_ok = (
            isinstance(d.get("failover_chain"), list)
            and isinstance(d.get("active_slot"), str)
            and bool(d.get("active_slot"))
            and isinstance(d.get("slots"), dict)
        )
        endpoints_ok = all(
            isinstance(slots.get(name), dict)
            and isinstance(slots[name].get("endpoint"), str)
            and slots[name]["endpoint"].startswith("https://")
            and not bad_endpoint(slots[name].get("endpoint"))
            and bool(slots[name].get("env_key"))
            for name in REQUIRED_CHAIN
        )
        report["endpoints_ok"] = endpoints_ok
        report["endpoint_schema"] = isinstance(d.get("endpoint"), str) and "://" in d["endpoint"] and bool(d.get("schema"))
        report["slots_ok"] = schema_ok and report["failover_chain_ok"] and endpoints_ok
    except Exception:
        pass

etc = stage / "system/etc/overpulse"
try:
    hub = json.loads((etc / "hub-manifest.json").read_text("utf-8"))
    dex = json.loads((etc / "dex-parity.json").read_text("utf-8"))
    dex_desktop = json.loads((etc / "desktop/dex-parity.json").read_text("utf-8"))
    ctrl = json.loads((etc / "control-center.json").read_text("utf-8"))
    audio = json.loads((etc / "audio-eq.json").read_text("utf-8"))
    launcher = json.loads((etc / "launcher-config.json").read_text("utf-8"))
    pc_compat = json.loads((etc / "pc_compat.json").read_text("utf-8"))
    audio_entries = audio.get("presets") if isinstance(audio.get("presets"), dict) and audio.get("presets") else audio.get("profiles")
    report["theme_configs_ok"] = bool(
        hub.get("separate_hud_state") is True
        and dex.get("respect_samsung_dex") is True
        and dex.get("auto_enter_on_external_display") is False
        and dex == dex_desktop
        and isinstance(ctrl.get("profiles"), dict)
        and all(isinstance(ctrl["profiles"].get(p), dict) for p in ("relaxed", "music", "gaming", "performance"))
        and isinstance(audio_entries, dict)
        and bool(audio_entries)
        and isinstance(launcher.get("home_package"), str)
        and isinstance(launcher.get("home_activity"), str)
        and isinstance(pc_compat.get("compat"), str)
    )
except Exception:
    report["theme_configs_ok"] = False

report["launcher_and_permissions_ok"] = (
    (stage / "system/etc/permissions/android.software.freeform_window_management.xml").is_file()
    and (stage / "system_ext/etc/permissions/privapp-permissions-overpulse.xml").is_file()
    and (etc / "launcher-config.json").is_file()
)
report["perf_configs_ok"] = (
    (stage / "system/etc/init/init.overpulse.rc").is_file()
    and (etc / "overpulse-system.prop").is_file()
)

tools = [
    "overpulse-desktop-mode", "overpulse-ai-route", "overpulse-ai-slot",
    "overpulse-pc-compat", "overpulse-convert", "overpulse-ultron-audit",
    "overpulse-optimize", "overpulse-first-boot", "overpulse-pack-release",
]
for t in tools:
    p = stage / "system/bin" / t
    report["script_syntax"][t] = "present" if p.exists() else "missing"

def tool_text(name):
    p = stage / "system/bin" / name
    try:
        return p.read_text("utf-8", "replace") if p.exists() else ""
    except OSError:
        return ""

route_txt = tool_text("overpulse-ai-route")
report["local_proxy_bypass"] = (
    "ProxyHandler({})" in route_txt
    and "is_local_endpoint" in route_txt
    and "NO_PROXY" in route_txt
    and "no_proxy" in route_txt
    and "127.0.0.1" in route_txt
    and "localhost" in route_txt
)
ultron_audit_txt = tool_text("overpulse-ultron-audit")
report["health_proxy_bypass"] = (
    "ProxyHandler({})" in ultron_audit_txt
    and "NO_PROXY" in ultron_audit_txt
    and "no_proxy" in ultron_audit_txt
    and "127.0.0.1" in ultron_audit_txt
    and "localhost" in ultron_audit_txt
    and "8080" in ultron_audit_txt
    and "8081" in ultron_audit_txt
)
for t in ("overpulse-ai-route", "overpulse-optimize", "overpulse-desktop-mode", "overpulse-convert"):
    report["workload_deferral"][t] = "active_workload_lock" in tool_text(t)

desktop_txt = tool_text("overpulse-desktop-mode")
report["state_isolation"] = (
    "desktop-mode.state" in desktop_txt
    and "phone-hud.state" in desktop_txt
    and "samsung_dex_target" in desktop_txt
    and "--force" in desktop_txt
)

hub_html = repo_root / "hub-ui/index.html"
gating_css = etc / "desktop/surface-gating.css"
if hub_html.exists():
    ht = hub_html.read_text("utf-8", "replace")
    report["css_surface_gating"] = (
        'data-ui-mode="phone-hud"' in ht
        and 'data-ui-mode="desktop-hub"' in ht
        and 'body[data-ui-mode="phone-hud"] .op-desktop-shell' in ht
    )
elif gating_css.is_file():
    gt = gating_css.read_text("utf-8", "replace")
    report["css_surface_gating"] = (
        'body[data-ui-mode="phone-hud"] .op-desktop-shell' in gt
        and 'body[data-ui-mode="desktop-hub"]' in gt
    )

for var in ("NO_PROXY", "no_proxy"):
    parts = [p.strip() for p in os.environ.get(var, "").split(",") if p.strip()]
    for host in ("127.0.0.1", "localhost"):
        if host not in parts:
            parts.append(host)
    os.environ[var] = ",".join(parts)
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
for port in (8080, 8081):
    for path in ("/v1/models", "/health"):
        try:
            with opener.open(f"http://127.0.0.1:{port}{path}", timeout=1.5) as r:
                report[f"ultron_{port}"] = f"http_{r.status}"
                report["ultron_health"] = f"http_{port}"
                break
        except Exception:
            pass
    if report["ultron_health"] != "unreachable":
        break

report["audit_ok"] = bool(
    report["secrets_ok"]
    and report["secrets_excluded_from_checksums"]
    and report["slots_ok"]
    and report["endpoint_schema"]
    and report["canonical_schema"]
    and report["theme_configs_ok"]
    and report["launcher_and_permissions_ok"]
    and report["perf_configs_ok"]
    and report["local_proxy_bypass"]
    and report["health_proxy_bypass"]
    and report["state_isolation"]
    and report["css_surface_gating"]
    and all(report["workload_deferral"].values())
    and all(v == "present" for v in report["script_syntax"].values())
)
print(json.dumps(report, indent=2))
PY
}

if [ "$CHECK_ONLY" -eq 1 ]; then
  for f in "$STAGE_BIN"/overpulse-*; do
    [ -f "$f" ] && check_bash_syntax "$f"
  done
  if [ -f "$STAGE_ROOT/SHA256SUMS" ]; then
    (cd "$STAGE_ROOT" && sha256sum -c SHA256SUMS >/dev/null)
  fi
  run_audit
  exit 0
fi

case "$VERSION" in
  *[!A-Za-z0-9._-]*|'') echo "Error: version must use letters, digits, dot, dash, or underscore" >&2; exit 2 ;;
esac

# Resolve and build PlayHub before any writes, so failures leave no partial release.
PLAYHUB_DIST=""
if [ "$PLAYHUB_WANT_BUILD" -eq 1 ]; then
  [ -n "$PLAYHUB_DIR" ] || { echo "[AGENT_ERR] OVERPULSE_PLAYHUB_BUILD=1 requires OVERPULSE_PLAYHUB_DIR" >&2; exit 2; }
  [ -d "$PLAYHUB_DIR" ] || { echo "[AGENT_ERR] OVERPULSE_PLAYHUB_DIR not found: $PLAYHUB_DIR" >&2; exit 2; }
  [ -f "$PLAYHUB_DIR/package.json" ] || { echo "[AGENT_ERR] PlayHub package.json not found in $PLAYHUB_DIR" >&2; exit 2; }
  command -v npm >/dev/null 2>&1 || { echo "[AGENT_ERR] npm not found for PlayHub build" >&2; exit 2; }
elif [ -n "$PLAYHUB_DIR" ] && [ ! -d "$PLAYHUB_DIR" ]; then
  echo "[AGENT_ERR] OVERPULSE_PLAYHUB_DIR not found: $PLAYHUB_DIR" >&2
  exit 2
fi
if [ -n "$PLAYHUB_DIR" ]; then
  if [ "$PLAYHUB_WANT_BUILD" -eq 1 ]; then
    if ! (cd "$PLAYHUB_DIR" && npm run build >/dev/null 2>&1); then
      echo "[AGENT_ERR] PlayHub build failed in $PLAYHUB_DIR" >&2
      exit 1
    fi
  fi
  if [ ! -d "$PLAYHUB_DIR/dist" ]; then
    if [ "$PLAYHUB_WANT_BUILD" -eq 1 ]; then
      echo "[AGENT_ERR] PlayHub build finished without dist/: $PLAYHUB_DIR" >&2
    else
      echo "[AGENT_ERR] PlayHub dist/ not found in $PLAYHUB_DIR" >&2
    fi
    exit 1
  fi
  PLAYHUB_DIST="$PLAYHUB_DIR/dist"
fi
if [ -z "$PLAYHUB_DIST" ] && [ -f "$REPO_ROOT/package.json" ] && [ ! -d "$REPO_ROOT/dist" ] && command -v npm >/dev/null 2>&1; then
  (cd "$REPO_ROOT" && npm run build >/dev/null 2>&1) || true
fi
if [ -z "$PLAYHUB_DIST" ]; then
  for candidate in "$REPO_ROOT/dist" "$CALLER_PWD/dist" "$SCRIPT_DIR/dist" "$SCRIPT_DIR/../dist"; do
    if [ -d "$candidate" ]; then
      PLAYHUB_DIST="$candidate"
      break
    fi
  done
fi

mkdir -p \
  "$STAGE_BIN" "$STAGE_AICORE" "$STAGE_DESKTOP" "$STAGE_LINUX/addons/filee" \
  "$STAGE_PLAYHUB" "$STAGE_PERMS" "$STAGE_SYSEXT_PERMS" "$STAGE_INIT" \
  "$BIN_DIR" "$CFG_DIR" "$AICORE_CFG_DIR" "$STATE_DIR" \
  "$(dirname "$SLOTS_USER_FILE")" "$OUT_DIR" "$BACKUP_DIR" \
  "$USER_HOME/pc-games" "$USER_HOME/models"

# 1. Tighten secret permissions (0600) & never stage secrets
for secret in "$CFG_DIR/cloud-keys.env" "$CFG_DIR/play-certification.json"; do
  if [ -L "$secret" ]; then
    echo "[AGENT_WARN] refusing symlink secret: $secret" >&2
  elif [ -e "$secret" ]; then
    backup_if_exists "$secret"
    chmod 0600 "$secret"
  fi
done
if [ ! -f "$CFG_DIR/cloud-keys.env" ]; then
  atomic_write "$CFG_DIR/cloud-keys.env" 0600 <<'EOF'
# OverPulse Cloud Failover Keys (never stage or commit; do not quote values)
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
find "$STAGE_ROOT" -type f \( -name 'cloud-keys.env' -o -name 'play-certification.json' \) -exec rm -f {} + 2>/dev/null || true

# 2. Canonicalize & per-field merge slots.json across user + dual stage paths
OVERPULSE_BACKUP_DIR="$BACKUP_DIR" overpulse_audit_and_merge_slots apply "$SLOTS_USER_FILE" "$CFG_DIR" "$STAGE_ROOT"

# 3. Stage DeX parity, hub manifest, control center, audio EQ, launcher, and pc_compat
python3 - "$STAGE_ETC" "$STAGE_DESKTOP" "$BACKUP_DIR" "$LAUNCHER_PKG" <<'PY'
import copy, json, os, shutil, sys, tempfile
from pathlib import Path

etc, desktop, backup_root, launcher_pkg = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3]), sys.argv[4]

HUB_DEFAULTS = {
    "schema": "overpulse-hub-manifest-v1",
    "separate_hud_state": True,
    "phone_hud_state_file": "phone-hud.state",
    "desktop_mode_state_file": "desktop-mode.state",
    "external_display_state_file": "external-display.state",
    "control_mode_state_file": "control-mode.state",
    "audio_eq_state_file": "audio-eq.state",
    "ui_modes": ["phone-hud", "desktop-hub"],
    "playhub_package": "com.overpulse.playhub",
    "playhub_activity": "com.overpulse.playhub/.MainActivity",
    "respect_active_workload": True,
}
DEX_DEFAULTS = {
    "mode_parity": "samsung-dex-hybrid",
    "respect_samsung_dex": True,
    "auto_enter_on_external_display": False,
    "auto_exit_on_disconnect": True,
    "secondary_home_package": "com.overpulse.desktop",
    "secondary_home_activity": "com.overpulse.desktop/.ui.OverPulseDesktopActivity",
    "freeform_windows": True,
    "taskbar_dock": "bottom-centered",
    "respect_active_workload": True,
}
CONTROL_DEFAULTS = {
    "schema": "overpulse-control-center-v1",
    "active_profile": "relaxed",
    "profiles": {
        "relaxed": {"label": "Relaxed", "effects": "minimal", "workload_guard": "respect"},
        "music": {"label": "Music", "effects": "paused", "audio_preset": "music"},
        "gaming": {"label": "Gaming", "effects": "off", "performance": True},
        "performance": {"label": "Performance", "effects": "off", "performance": True},
    },
    "respect_active_workload": True,
}
AUDIO_DEFAULTS = {
    "schema": "overpulse-audio-eq-v1",
    "active_preset": "balanced",
    "presets": {
        "balanced": {"label": "Balanced", "bands_db": [0, 0, 0, 0, 0]},
        "music": {"label": "Music", "bands_db": [2, 1, 0, 2, 3]},
        "cinema": {"label": "Cinema", "bands_db": [3, 2, 0, 1, 2]},
        "gaming": {"label": "Gaming", "bands_db": [1, 0, 2, 3, 1]},
        "bass": {"label": "Bass Boost", "bands_db": [5, 3, 0, 0, 1]},
    },
    "respect_active_workload": True,
}
LAUNCHER_DEFAULTS = {
    "schema": "overpulse-launcher-v1",
    "home_package": launcher_pkg,
    "home_activity": f"{launcher_pkg}/.MainActivity",
    "playhub_package": "com.overpulse.playhub",
    "playhub_activity": "com.overpulse.playhub/.MainActivity",
    "desktop_package": "com.overpulse.desktop",
    "desktop_activity": "com.overpulse.desktop/.ui.OverPulseDesktopActivity",
    "dock_apps": ["com.overpulse.playhub", "com.android.dialer", "com.android.settings"],
    "gestures": {
        "swipe_up_drawer": True,
        "swipe_down_control_center": True,
        "predictive_back": True,
        "high_refresh_animations": True,
    },
    "respect_active_workload": True,
}
PC_COMPAT_DEFAULTS = {
    "schema": "overpulse-pc-compat-v1",
    "compat": "unified",
    "status": "ready",
    "layers": ["wine-11", "box64", "fex-emu", "dxvk-2.5", "vkd3d-proton"],
    "gpu_driver_priority": ["turnip-adreno", "panfrost-mali", "mesa-zink", "system"],
    "respect_active_workload": True,
}

def read_dict(path):
    if not path.exists():
        return {}
    try:
        data = json.loads(path.read_text("utf-8"))
    except Exception:
        return {}
    return data if isinstance(data, dict) else {}

def backup(path):
    rel = str(path).lstrip("/")
    dst = backup_root / rel
    dst.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(path, dst)

def atomic_json(path, data):
    payload = json.dumps(data, indent=2) + "\n"
    if path.exists():
        try:
            if path.read_text("utf-8") == payload and (path.stat().st_mode & 0o777) == 0o644:
                return
        except OSError:
            pass
        backup(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=f".{path.name}.", dir=str(path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(payload)
        os.chmod(tmp, 0o644)
        os.replace(tmp, path)
    except Exception:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise

hub = read_dict(etc / "hub-manifest.json")
for k, v in HUB_DEFAULTS.items():
    hub.setdefault(k, copy.deepcopy(v))
hub["separate_hud_state"] = True
if not isinstance(hub.get("ui_modes"), list) or not hub["ui_modes"]:
    hub["ui_modes"] = list(HUB_DEFAULTS["ui_modes"])
atomic_json(etc / "hub-manifest.json", hub)

dex_root = read_dict(etc / "dex-parity.json")
dex_desktop = read_dict(desktop / "dex-parity.json")
dex = dict(dex_root or dex_desktop)
for k, v in dex_desktop.items():
    dex.setdefault(k, copy.deepcopy(v))
for k, v in DEX_DEFAULTS.items():
    dex.setdefault(k, copy.deepcopy(v))
dex["respect_samsung_dex"] = True
dex["auto_enter_on_external_display"] = False
atomic_json(etc / "dex-parity.json", dex)
atomic_json(desktop / "dex-parity.json", dex)

ctrl = read_dict(etc / "control-center.json")
for k, v in CONTROL_DEFAULTS.items():
    if k != "profiles":
        ctrl.setdefault(k, copy.deepcopy(v))
profiles = ctrl.get("profiles")
if not isinstance(profiles, dict):
    profiles = {}
for name, profile in CONTROL_DEFAULTS["profiles"].items():
    if not isinstance(profiles.get(name), dict):
        profiles[name] = copy.deepcopy(profile)
    else:
        merged_profile = dict(profile)
        merged_profile.update(profiles[name])
        profiles[name] = merged_profile
ctrl["profiles"] = profiles
if not isinstance(ctrl.get("active_profile"), str) or ctrl["active_profile"] not in profiles:
    ctrl["active_profile"] = "relaxed"
ctrl["respect_active_workload"] = True
atomic_json(etc / "control-center.json", ctrl)

audio = read_dict(etc / "audio-eq.json")
for k, v in AUDIO_DEFAULTS.items():
    if k != "presets":
        audio.setdefault(k, copy.deepcopy(v))
presets = audio.get("presets")
if not isinstance(presets, dict) or not presets:
    p_alt = audio.get("profiles")
    presets = copy.deepcopy(p_alt) if isinstance(p_alt, dict) and p_alt else copy.deepcopy(AUDIO_DEFAULTS["presets"])
audio["presets"] = presets
if "profiles" in audio and (not isinstance(audio.get("profiles"), dict) or not audio.get("profiles")):
    audio["profiles"] = copy.deepcopy(presets)
if not isinstance(audio.get("active_preset"), str) or audio["active_preset"] not in presets:
    audio["active_preset"] = "balanced" if "balanced" in presets else next(iter(presets))
audio["respect_active_workload"] = True
atomic_json(etc / "audio-eq.json", audio)

launcher = read_dict(etc / "launcher-config.json")
for k, v in LAUNCHER_DEFAULTS.items():
    launcher.setdefault(k, copy.deepcopy(v))
atomic_json(etc / "launcher-config.json", launcher)

pc_compat = read_dict(etc / "pc_compat.json")
for k, v in PC_COMPAT_DEFAULTS.items():
    pc_compat.setdefault(k, copy.deepcopy(v))
atomic_json(etc / "pc_compat.json", pc_compat)
PY

atomic_write "$STAGE_DESKTOP/desktop-theme.json" 0644 <<'EOF'
{
  "name": "OverPulse Desktop",
  "preset": "pxs-holo-clay",
  "mode": "dark",
  "available_modes": ["dark", "light", "zorin-hybrid"],
  "top_bar": { "enabled": true, "height_px": 30, "show_brand": true, "brand_text": "OVERPULSE", "show_clock": true },
  "dock": { "enabled": true, "position": "bottom", "centered": true, "floating": true, "blur_px": 18 },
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

atomic_write "$STAGE_DESKTOP/surface-gating.css" 0644 <<'EOF'
/* OverPulse OS Surface Mode Isolation (Phone HUD vs Desktop Hub) */
body[data-ui-mode="phone-hud"] .op-desktop-shell {
  display: none !important;
}
body[data-ui-mode="desktop-hub"] .op-phone-hud {
  display: none !important;
}
@media (min-width: 981px) {
  body[data-ui-mode="desktop-hub"],
  body[data-mode="desktop"] {
    height: 100dvh;
    overscroll-behavior: none;
  }
}
.op-notice-list,
.op-desktop-rail,
.op-schedule-list {
  overscroll-behavior: contain;
}
EOF

atomic_write "$STAGE_LINUX/addons/filee/manifest.json" 0644 <<'EOF'
{
  "id": "filee",
  "name": "Filee Offline Converter",
  "target_runtime": "linux-desktop",
  "wrapper": "overpulse-convert",
  "defer_on_workload_lock": true
}
EOF

if [ -n "${OVERPULSE_LINUX_IMAGE:-}" ] && [ -f "$OVERPULSE_LINUX_IMAGE" ]; then
  cp -f "$OVERPULSE_LINUX_IMAGE" "$STAGE_LINUX/$(basename "$OVERPULSE_LINUX_IMAGE")"
elif [ ! -e "$STAGE_LINUX/README.slot" ]; then
  printf 'overpulse-linux-rootfs-slot=ready\n' > "$STAGE_LINUX/README.slot"
fi

# 4. Android OS Smoothness, Frame Pacing, Audio, Freeform & Init Configs
atomic_write "$STAGE_ETC/overpulse-system.prop" 0644 <<'EOF'
# OverPulse OS Performance, Smoothness & Desktop Windowing Properties
debug.hwui.renderer=skiavk
ro.surface_flinger.use_content_detection_for_refresh_rate=true
ro.surface_flinger.set_idle_timer_ms=80
ro.surface_flinger.set_touch_timer_ms=200
debug.sf.latch_unsignaled=1
debug.sf.auto_latch_unsignaled=true

# Freeform / DeX-parity Desktop & Launcher responsiveness
persist.wm.debug.freeform_windows=true
persist.wm.debug.desktop_mode=true
persist.wm.debug.non_resizable_multi_window=1
persist.sys.overpulse.launcher.preload=1
persist.sys.overpulse.playhub.hw_accel=1

# Low-latency AAudio for games & emulators
aaudio.mmap_policy=2
aaudio.mmap_exclusive_policy=2
aaudio.hw_burst_min_usec=2000

# ART & Memory smoothness
dalvik.vm.dex2oat-threads=6
ro.lmk.use_psi=true
persist.sys.zram_enabled=1
EOF

atomic_write "$STAGE_INIT/init.overpulse.rc" 0644 <<'EOF'
# OverPulse OS Boot & Workload Initialization (Android 14-16 UCLAMP)
on post-fs-data
    mkdir /data/vendor/overpulse 0771 system system
    mkdir /data/local/overpulse 0771 system system
    mkdir /data/local/overpulse/config 0771 system system
    mkdir /data/local/overpulse/state 0771 system system
    mkdir /data/local/overpulse/tmp 0771 system system

on boot
    setenv HOME /data/local/overpulse
    setenv TMPDIR /data/local/overpulse/tmp
    setenv OVERPULSE_CFG_DIR /data/local/overpulse/config
    setenv OVERPULSE_STATE_DIR /data/local/overpulse/state
    setenv OVERPULSE_WORKLOAD_LOCK /data/local/overpulse/state/active_workload
    exec - system system -- /system_ext/bin/overpulse-first-boot

on property:sys.boot_completed=1
    exec_background - system system -- /system/bin/sh /system_ext/bin/overpulse-set-home
    exec_background - system system -- /system_ext/bin/overpulse-optimize

on property:persist.sys.overpulse.gaming=1
    write /dev/cpuctl/top-app/cpu.uclamp.min 25

on property:persist.sys.overpulse.gaming=0
    write /dev/cpuctl/top-app/cpu.uclamp.min 0
EOF

atomic_write "$STAGE_PERMS/android.software.freeform_window_management.xml" 0644 <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<permissions>
    <feature name="android.software.freeform_window_management" />
    <feature name="android.hardware.gamepad" />
</permissions>
EOF

atomic_write "$STAGE_SYSEXT_PERMS/privapp-permissions-overpulse.xml" 0644 <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<permissions>
    <privapp-permissions package="com.overpulse.desktop">
        <permission name="android.permission.REAL_GET_TASKS"/>
        <permission name="android.permission.MANAGE_ACTIVITY_TASKS"/>
        <permission name="android.permission.START_ACTIVITIES_FROM_BACKGROUND"/>
    </privapp-permissions>
    <privapp-permissions package="com.overpulse.launcher">
        <permission name="android.permission.REAL_GET_TASKS"/>
        <permission name="android.permission.BIND_APPWIDGET"/>
        <permission name="android.permission.STATUS_BAR"/>
        <permission name="android.permission.EXPAND_STATUS_BAR"/>
        <permission name="android.permission.SET_WALLPAPER"/>
    </privapp-permissions>
</permissions>
EOF

for f in dex-parity.json desktop-theme.json zorin-layout.json; do
  [ -f "$CFG_DIR/$f" ] || cp -f "$STAGE_DESKTOP/$f" "$CFG_DIR/$f"
done
for f in hub-manifest.json control-center.json audio-eq.json launcher-config.json pc_compat.json; do
  [ -f "$CFG_DIR/$f" ] || cp -f "$STAGE_ETC/$f" "$CFG_DIR/$f"
done

# 5. CLIs (consistent shared workload lock detection across ADB, user shell, and APK bridge)
atomic_write "$STAGE_BIN/overpulse-desktop-mode" 0755 <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
HOME_DIR="${HOME:-/data/local/tmp}"
STATE_DIR="${OVERPULSE_STATE_DIR:-$HOME_DIR/.local/state/overpulse}"
STATE_FILE="$STATE_DIR/desktop-mode.state"
PHONE_HUD_FILE="$STATE_DIR/phone-hud.state"
DISPLAY_FILE="$STATE_DIR/external-display.state"
LINUX_DIR="/system/etc/overpulse/linux"
[ -d "$LINUX_DIR" ] || LINUX_DIR="${OVERPULSE_STAGE_ROOT:-$HOME_DIR/overpulse-os-stage}/system/etc/overpulse/linux"
mkdir -p "$(dirname "$STATE_FILE")"
USAGE='Usage: overpulse-desktop-mode [--force] {status|phone|desktop|linux|playhub|dock-connect|dock-disconnect}'

has_active_workload_lock() {
  if [ -n "${OVERPULSE_WORKLOAD_LOCK:-}" ]; then
    [ -e "$OVERPULSE_WORKLOAD_LOCK" ] && return 0 || return 1
  fi
  [ -e "$HOME_DIR/.local/state/aicore/active_workload" ] \
    || [ -e "/data/local/overpulse/state/active_workload" ]
}

FORCE=0
cmd=""
for arg in "$@"; do
  case "$arg" in
    --force) FORCE=1 ;;
    -h|--help) echo "$USAGE"; exit 0 ;;
    -*) echo "$USAGE" >&2; exit 2 ;;
    *)
      if [ -n "$cmd" ]; then echo "$USAGE" >&2; exit 2; fi
      cmd="$arg"
      ;;
  esac
done
cmd="${cmd:-status}"

launch_desktop_ui() {
  if command -v cmd >/dev/null 2>&1; then
    cmd activity start-activity --user 0 --windowingMode 5 -n com.overpulse.desktop/.ui.OverPulseDesktopActivity >/dev/null 2>&1 \
      || cmd activity start-activity --windowingMode 5 -n com.overpulse.desktop/.ui.OverPulseDesktopActivity >/dev/null 2>&1 || true
  fi
  if command -v am >/dev/null 2>&1; then
    am start --user 0 --windowingMode 5 -n com.overpulse.desktop/.ui.OverPulseDesktopActivity >/dev/null 2>&1 \
      || am start -n com.overpulse.desktop/.ui.OverPulseDesktopActivity >/dev/null 2>&1 || true
  fi
}

launch_phone_home() {
  if command -v am >/dev/null 2>&1; then
    am start --user 0 -a android.intent.action.MAIN -c android.intent.category.HOME >/dev/null 2>&1 \
      || am start -a android.intent.action.MAIN -c android.intent.category.HOME >/dev/null 2>&1 || true
  fi
}

launch_playhub_ui() {
  if command -v am >/dev/null 2>&1; then
    am start --user 0 -n com.overpulse.playhub/.MainActivity >/dev/null 2>&1 \
      || am start -n com.overpulse.playhub/.MainActivity >/dev/null 2>&1 || true
  fi
}

is_samsung_dex() {
  case "${OVERPULSE_DEX_TARGET:-0}" in 1|true|yes|on) return 0 ;; esac
  if command -v getprop >/dev/null 2>&1; then
    local mfr
    mfr="$(getprop ro.product.manufacturer 2>/dev/null | tr '[:upper:]' '[:lower:]')"
    case "$mfr" in samsung*) return 0 ;; esac
  fi
  return 1
}

set_desktop_mode() {
  printf '%s\n' "$1" > "$STATE_FILE"
  case "$1" in
    phone) printf 'active\n' > "$PHONE_HUD_FILE" ;;
    *) printf 'suspended\n' > "$PHONE_HUD_FILE" ;;
  esac
}

case "$cmd" in
  status)
    cur="$(cat "$STATE_FILE" 2>/dev/null || echo "phone")"
    ext="$(cat "$DISPLAY_FILE" 2>/dev/null || echo "disconnected")"
    hud="$(cat "$PHONE_HUD_FILE" 2>/dev/null || { [ "$cur" = "phone" ] && echo "active" || echo "suspended"; })"
    locked="false"; has_active_workload_lock && locked="true"
    if [ "$hud" = "active" ]; then ui="phone-hud"; else ui="desktop-hub"; fi
    printf '{"mode":"%s","external_display":"%s","workload_lock":%s,"linux_dir":"%s","phone_hud":"%s","ui_mode":"%s"}\n' "$cur" "$ext" "$locked" "$LINUX_DIR" "$hud" "$ui"
    ;;
  dock-connect)
    printf 'connected\n' > "$DISPLAY_FILE"
    if has_active_workload_lock; then printf '{"status":"deferred","reason":"active_workload_lock"}\n'; exit 0; fi
    if is_samsung_dex && [ "$FORCE" -ne 1 ]; then printf '{"status":"deferred","reason":"samsung_dex_target","force_hint":"use --force"}\n'; exit 0; fi
    set_desktop_mode desktop; launch_desktop_ui
    printf '{"status":"ok","mode":"desktop","trigger":"dock-connect"}\n'
    ;;
  dock-disconnect)
    printf 'disconnected\n' > "$DISPLAY_FILE"; set_desktop_mode phone; launch_phone_home
    printf '{"status":"ok","mode":"phone","trigger":"dock-disconnect"}\n'
    ;;
  playhub)
    launch_playhub_ui
    printf '{"status":"ok","launched":"com.overpulse.playhub"}\n'
    ;;
  phone|desktop|linux)
    if [ "$cmd" = "linux" ] && has_active_workload_lock; then
      printf '{"status":"deferred","reason":"active_workload_lock"}\n'; exit 0
    fi
    if [ "$cmd" = "desktop" ] && is_samsung_dex && [ "$FORCE" -ne 1 ]; then
      printf '{"status":"deferred","reason":"samsung_dex_target","force_hint":"use --force"}\n'; exit 0
    fi
    set_desktop_mode "$cmd"
    [ "$cmd" = "phone" ] && launch_phone_home
    [ "$cmd" = "desktop" ] && launch_desktop_ui
    if [ "$cmd" = "linux" ] && [ -n "${OVERPULSE_LINUX_RUNNER:-}" ] && [ -x "$OVERPULSE_LINUX_RUNNER" ]; then
      "$OVERPULSE_LINUX_RUNNER" "$LINUX_DIR"
    fi
    printf '{"status":"ok","mode":"%s"}\n' "$cmd"
    ;;
  *) echo "$USAGE" >&2; exit 2 ;;
esac
EOF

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
        os.chmod(tmp, 0o644)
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
STAGE_ROOT="${OVERPULSE_STAGE_ROOT:-$HOME_DIR/overpulse-os-stage}"
SLOTS_FILE="${OVERPULSE_SLOTS_JSON:-$HOME_DIR/.local/share/aicore/slots.json}"
if [ ! -f "$SLOTS_FILE" ]; then
  if [ -f "/system/etc/overpulse/aicore/slots.json" ]; then
    SLOTS_FILE="/system/etc/overpulse/aicore/slots.json"
  elif [ -f "$STAGE_ROOT/system/etc/overpulse/aicore/slots.json" ]; then
    SLOTS_FILE="$STAGE_ROOT/system/etc/overpulse/aicore/slots.json"
  fi
fi
ENV_FILE="${OVERPULSE_CLOUD_KEYS:-${OVERPULSE_CFG_DIR:-$HOME_DIR/.config/overpulse}/cloud-keys.env}"

has_active_workload_lock() {
  if [ -n "${OVERPULSE_WORKLOAD_LOCK:-}" ]; then
    [ -e "$OVERPULSE_WORKLOAD_LOCK" ] && return 0 || return 1
  fi
  [ -e "$HOME_DIR/.local/state/aicore/active_workload" ] \
    || [ -e "/data/local/overpulse/state/active_workload" ]
}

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

case "${1:-status}" in
  status)
    locked="false"; has_active_workload_lock && locked="true"
    printf '{"workload_lock":%s,"slots_file":"%s"}\n' "$locked" "$SLOTS_FILE"
    ;;
  chain)
    python3 - "$SLOTS_FILE" <<'PY'
import json, sys
from pathlib import Path
print(" -> ".join(json.loads(Path(sys.argv[1]).read_text("utf-8")).get("failover_chain", [])))
PY
    ;;
  ask)
    shift; prompt="${*:-}"
    [ -n "$prompt" ] || { echo "Usage: overpulse-ai-route ask <prompt>" >&2; exit 2; }
    has_active_workload_lock && { printf '{"status":"deferred","reason":"active_workload_lock"}\n'; exit 0; }
    load_env_safely
    python3 - "$SLOTS_FILE" "$prompt" <<'PY'
import json, os, sys, urllib.error, urllib.parse, urllib.request
from pathlib import Path

slots_path = Path(sys.argv[1])
prompt = sys.argv[2]
doc = json.loads(slots_path.read_text("utf-8"))
chain = doc.get("failover_chain", ["groq", "gemini", "openrouter", "local"])
slots = doc.get("slots", {})
errors = []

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

def ensure_local_no_proxy():
    for var in ("NO_PROXY", "no_proxy"):
        parts = [p.strip() for p in os.environ.get(var, "").split(",") if p.strip()]
        for host in ("127.0.0.1", "localhost"):
            if host not in parts:
                parts.append(host)
        os.environ[var] = ",".join(parts)

for name in chain:
    cfg = slots.get(name)
    if not isinstance(cfg, dict):
        errors.append({"slot": name, "error": "missing_slot"}); continue
    provider = str(cfg.get("provider", "") or "").strip().lower()
    ep_raw = str(cfg.get("endpoint", "") or "").strip()
    if not ep_raw and provider == "local":
        ep_raw = str(doc.get("endpoint", "") or "").strip()
    ep, model = ep_raw.rstrip("/"), str(cfg.get("model", "") or "")
    if not ep or not model:
        errors.append({"slot": name, "error": "incomplete_config"}); continue
    local_provider = provider == "local"
    local_endpoint = local_provider or is_local_endpoint(ep)
    ek = "" if local_endpoint else cfg.get("env_key", "")
    key = os.environ.get(ek, "") if ek else ""
    if ek and not key:
        errors.append({"slot": name, "error": "missing_key"}); continue
    headers = {"Content-Type": "application/json"}
    if key and not local_endpoint:
        headers["Authorization"] = f"Bearer {key}"
    body = json.dumps({"model": model, "messages": [{"role": "user", "content": prompt}], "max_tokens": 256}).encode("utf-8")
    try:
        req = urllib.request.Request(f"{ep}/chat/completions", data=body, headers=headers, method="POST")
        if local_endpoint:
            ensure_local_no_proxy()
            opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
            resp = opener.open(req, timeout=8)
        else:
            resp = urllib.request.urlopen(req, timeout=8)
        with resp as r:
            ans = json.loads(r.read().decode("utf-8", "replace")).get("choices", [{}])[0].get("message", {}).get("content", "")
            print(json.dumps({"slot": name, "model": model, "response": ans})); sys.exit(0)
    except urllib.error.HTTPError as e:
        errors.append({"slot": name, "error": f"http_{e.code}"})
    except Exception as e:
        errors.append({"slot": name, "error": type(e).__name__})
print(json.dumps({"status": "unavailable", "errors": errors})); sys.exit(1)
PY
    ;;
  *) echo "Usage: overpulse-ai-route {status|chain|ask <prompt>}" >&2; exit 2 ;;
esac
EOF

atomic_write "$STAGE_BIN/overpulse-convert" 0755 <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
HOME_DIR="${HOME:-/data/local/tmp}"
if [ -n "${OVERPULSE_WORKLOAD_LOCK:-}" ]; then
  [ -e "$OVERPULSE_WORKLOAD_LOCK" ] && { echo '{"status":"deferred","reason":"active_workload_lock"}'; exit 0; }
elif [ -e "$HOME_DIR/.local/state/aicore/active_workload" ] || [ -e "/data/local/overpulse/state/active_workload" ]; then
  echo '{"status":"deferred","reason":"active_workload_lock"}'; exit 0
fi
[ "$#" -ge 2 ] || { echo "Usage: overpulse-convert <file> <target_ext>" >&2; exit 2; }
if command -v filee >/dev/null 2>&1; then
  filee convert "$1" --to "$2"
else
  echo "Filee CLI not installed in this runtime yet." >&2; exit 1
fi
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
    "overpulse-desktop-mode", "overpulse-ai-route", "overpulse-ai-slot",
    "overpulse-pc-compat", "overpulse-convert", "overpulse-ultron-audit",
    "overpulse-optimize", "overpulse-first-boot", "overpulse-pack-release"
]
for var in ("NO_PROXY", "no_proxy"):
    parts = [p.strip() for p in os.environ.get(var, "").split(",") if p.strip()]
    for host in ("127.0.0.1", "localhost"):
        if host not in parts:
            parts.append(host)
    os.environ[var] = ",".join(parts)
reachable = False
endpoint = ""
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
for port in (8080, 8081):
    for url in (f"http://127.0.0.1:{port}/v1/models", f"http://127.0.0.1:{port}/health"):
        try:
            with opener.open(url, timeout=1.5) as r:
                if 200 <= r.status < 300:
                    reachable = True
                    endpoint = f"127.0.0.1:{port}"
                    break
        except Exception:
            pass
    if reachable:
        break
print(json.dumps({
    "workload_lock_active": lock_path.exists() or Path("/data/local/overpulse/state/active_workload").exists(),
    "dex_parity_staged": (stage_root / "system/etc/overpulse/desktop/dex-parity.json").exists(),
    "dual_slots_staged": (stage_root / "system/etc/overpulse/aicore/slots.json").exists() and (stage_root / "system/etc/overpulse/ai-slots.json").exists(),
    "filee_addon_staged": (stage_root / "system/etc/overpulse/linux/addons/filee/manifest.json").exists(),
    "playhub_staged": (stage_root / "system/etc/overpulse/playhub-ui").exists(),
    "ultron_reachable": reachable,
    "ultron_endpoint": endpoint,
    "tools": {t: {"in_bin": (home / "bin" / t).exists(), "in_stage": (stage_root / "system/bin" / t).exists(), "executable": os.access(stage_root / "system/bin" / t, os.X_OK)} for t in tools}
}, indent=2))
PY
EOF

atomic_write "$STAGE_BIN/overpulse-optimize" 0755 <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
USER_HOME="${HOME:-/data/local/tmp}"
CFG_DIR="${OVERPULSE_CFG_DIR:-$USER_HOME/.config/overpulse}"
STATE_DIR="${OVERPULSE_STATE_DIR:-$USER_HOME/.local/state/overpulse}"
mkdir -p "$CFG_DIR" "$STATE_DIR"

if [ -n "${OVERPULSE_WORKLOAD_LOCK:-}" ]; then
  [ -e "$OVERPULSE_WORKLOAD_LOCK" ] && { printf '{"status":"deferred","reason":"active_workload_lock"}\n'; exit 0; }
elif [ -e "$USER_HOME/.local/state/aicore/active_workload" ] || [ -e "/data/local/overpulse/state/active_workload" ]; then
  printf '{"status":"deferred","reason":"active_workload_lock"}\n'; exit 0
fi

ANDROID_ACTIONS=()
if command -v cmd >/dev/null 2>&1; then
  for pkg in com.overpulse.launcher com.overpulse.desktop com.overpulse.playhub; do
    if cmd package path "$pkg" >/dev/null 2>&1; then
      cmd package compile -m speed-profile -f "$pkg" >/dev/null 2>&1 || true
      ANDROID_ACTIONS+=("dexopt:$pkg")
    fi
  done
  cmd package trim-caches 256M >/dev/null 2>&1 && ANDROID_ACTIONS+=("trim-caches:256M") || true
fi
if command -v settings >/dev/null 2>&1; then
  settings put global window_animation_scale 0.75 >/dev/null 2>&1 || true
  settings put global transition_animation_scale 0.75 >/dev/null 2>&1 || true
  settings put global animator_duration_scale 0.75 >/dev/null 2>&1 || true
  ANDROID_ACTIONS+=("anim-scale:0.75")
fi

if [ "${#ANDROID_ACTIONS[@]}" -gt 0 ]; then
  ACTIONS_STR="$(IFS=,; echo "${ANDROID_ACTIONS[*]}")"
else
  ACTIONS_STR="host-config-verify"
fi

python3 - "$CFG_DIR" "$STATE_DIR/optimizer-state.json" "$ACTIONS_STR" <<'PY'
import hashlib, json, os, sys, tempfile, time
from pathlib import Path
cfg_dir, state_path, actions_raw = map(str, sys.argv[1:4])
cfg_p, state_p = Path(cfg_dir), Path(state_path)
digest = hashlib.sha256(str(sorted(p.name for p in cfg_p.glob("*"))).encode()).hexdigest()
prev = json.loads(state_p.read_text("utf-8")) if state_p.exists() else {}
payload = {
    "updated_at": int(time.time()),
    "digest": digest,
    "actions": [a for a in actions_raw.split(",") if a],
    "status": "noop_optimal" if prev.get("digest") == digest and actions_raw == "host-config-verify" else "optimized",
}
fd, tmp = tempfile.mkstemp(prefix=".opt.", dir=str(state_p.parent))
with os.fdopen(fd, "w", encoding="utf-8") as fh:
    fh.write(json.dumps(payload, indent=2) + "\n")
os.replace(tmp, state_p)
print(json.dumps(payload, indent=2))
PY
EOF

backup_if_exists "$STAGE_BIN/overpulse-first-boot"
atomic_write "$STAGE_BIN/overpulse-first-boot" 0755 <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
HOME_DIR="${HOME:-/data/local/tmp}"
STAGE_ROOT="${OVERPULSE_STAGE_ROOT:-$HOME_DIR/overpulse-os-stage}"
CFG_DIR="${OVERPULSE_CFG_DIR:-$HOME_DIR/.config/overpulse}"
AICORE_CFG_DIR="${OVERPULSE_AICORE_DIR:-$CFG_DIR/aicore}"
BIN_DIR="${OVERPULSE_BIN_DIR:-$HOME_DIR/bin}"
SLOTS_DEST="${OVERPULSE_SLOTS_JSON:-$HOME_DIR/.local/share/aicore/slots.json}"
STATE_DIR="${OVERPULSE_STATE_DIR:-$HOME_DIR/.local/state/overpulse}"

if [ -n "${OVERPULSE_SYSTEM_ETC:-}" ]; then
  ETC="$OVERPULSE_SYSTEM_ETC"
elif [ -d "/system/etc/overpulse/desktop" ] || [ -f "/system/etc/overpulse/aicore/slots.json" ]; then
  ETC="/system/etc/overpulse"
else
  ETC="$STAGE_ROOT/system/etc/overpulse"
fi

if [ -n "${OVERPULSE_SYSTEM_BIN:-}" ]; then
  BIN_SRC="$OVERPULSE_SYSTEM_BIN"
elif [ -f "/system_ext/bin/overpulse-desktop-mode" ]; then
  BIN_SRC="/system_ext/bin"
elif [ -f "/system/bin/overpulse-desktop-mode" ]; then
  BIN_SRC="/system/bin"
else
  BIN_SRC="$STAGE_ROOT/system/bin"
fi

mkdir -p "$CFG_DIR" "$AICORE_CFG_DIR" "$(dirname "$SLOTS_DEST")" "$BIN_DIR" "$STATE_DIR"
[ -f "$STATE_DIR/desktop-mode.state" ] || printf 'phone\n' > "$STATE_DIR/desktop-mode.state"
[ -f "$STATE_DIR/phone-hud.state" ] || printf 'active\n' > "$STATE_DIR/phone-hud.state"
[ -f "$STATE_DIR/external-display.state" ] || printf 'disconnected\n' > "$STATE_DIR/external-display.state"
[ -f "$STATE_DIR/control-mode.state" ] || printf 'auto\n' > "$STATE_DIR/control-mode.state"
[ -f "$STATE_DIR/audio-eq.state" ] || printf 'balanced\n' > "$STATE_DIR/audio-eq.state"

if [ -f "$ETC/aicore/slots.json" ] && [ ! -f "$SLOTS_DEST" ]; then
  cp -f "$ETC/aicore/slots.json" "$SLOTS_DEST"
fi

for f in dex-parity.json desktop-theme.json zorin-layout.json hub-manifest.json control-center.json audio-eq.json launcher-config.json pc_compat.json; do
  src="$ETC/desktop/$f"
  [ -f "$src" ] || src="$ETC/$f"
  if [ -f "$src" ] && [ ! -f "$CFG_DIR/$f" ]; then
    cp -f "$src" "$CFG_DIR/$f"
  fi
done

for b in overpulse-desktop-mode overpulse-ai-route overpulse-ai-slot overpulse-pc-compat overpulse-convert overpulse-ultron-audit overpulse-optimize overpulse-pack-release overpulse-fetch-models overpulse-set-home; do
  if [ -f "$BIN_SRC/$b" ] && [ ! -f "$BIN_DIR/$b" ]; then
    cp -f "$BIN_SRC/$b" "$BIN_DIR/$b"
    chmod 0755 "$BIN_DIR/$b"
  fi
done

# First-boot local AI model directory (user data only, no baked model weights).
MODEL_DIR="${OVERPULSE_MODEL_DIR:-$HOME_DIR/.local/share/aicore/models}"
mkdir -p "$MODEL_DIR"
printf 'model_dir=%s\n' "$MODEL_DIR" > "$STATE_DIR/models-setup.state" 2>/dev/null || true
if [ -f "$ETC/models-manifest.json" ] && [ ! -f "$CFG_DIR/models-manifest.json" ]; then
  cp -f "$ETC/models-manifest.json" "$CFG_DIR/models-manifest.json"
fi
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
  find . -type f ! -name 'SHA256SUMS' ! -name 'cloud-keys.env' ! -name 'play-certification.json' -print0 \
    | LC_ALL=C sort -z | xargs -0 -r sha256sum > SHA256SUMS
  sha256sum -c SHA256SUMS >/dev/null
)
ARCHIVE="$OUT_DIR/overpulse-os-${VERSION}-$(date +%Y%m%d).tar.gz"
TAR_SORT=()
if tar --version 2>/dev/null | grep -qi 'gnu tar'; then
  TAR_SORT=(--sort=name)
fi
tar ${TAR_SORT[@]+"${TAR_SORT[@]}"} --exclude='*cloud-keys.env*' --exclude='*play-certification.json*' \
  -czf "$ARCHIVE" -C "$(dirname "$STAGE_ROOT")" "$(basename "$STAGE_ROOT")"
sha256sum "$ARCHIVE" > "${ARCHIVE}.sha256"
echo "Packed & verified: $ARCHIVE"
EOF

# 6. Preserve valid existing overpulse-pc-compat or write workload-aware default
PC_COMPAT_USER="$BIN_DIR/overpulse-pc-compat"
if [ -f "$PC_COMPAT_USER" ] && bash -n "$PC_COMPAT_USER" 2>/dev/null; then
  backup_if_exists "$STAGE_BIN/overpulse-pc-compat"
  cp -f "$PC_COMPAT_USER" "$STAGE_BIN/overpulse-pc-compat"
  chmod 0755 "$STAGE_BIN/overpulse-pc-compat"
else
  backup_if_exists "$PC_COMPAT_USER"
  atomic_write "$STAGE_BIN/overpulse-pc-compat" 0755 <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
HOME_DIR="${HOME:-/data/local/tmp}"
CFG="$HOME_DIR/.config/overpulse/pc_compat.json"
[ -f "$CFG" ] || CFG="/system/etc/overpulse/pc_compat.json"
case "${1:-status}" in
  status) [ -f "$CFG" ] && cat "$CFG" || echo '{"compat":"unified","status":"ready"}' ;;
  launch)
    if [ -n "${OVERPULSE_WORKLOAD_LOCK:-}" ]; then
      [ -e "$OVERPULSE_WORKLOAD_LOCK" ] && { echo '{"status":"deferred","reason":"active_workload_lock"}'; exit 0; }
    elif [ -e "$HOME_DIR/.local/state/aicore/active_workload" ] || [ -e "/data/local/overpulse/state/active_workload" ]; then
      echo '{"status":"deferred","reason":"active_workload_lock"}'; exit 0
    fi
    echo '{"status":"ready","action":"launch"}'
    ;;
  *) echo "Usage: overpulse-pc-compat {status|launch}" >&2; exit 2 ;;
esac
EOF
fi

# 7. Mirror & syntax-check all CLIs
for tool in overpulse-desktop-mode overpulse-ai-route overpulse-ai-slot overpulse-pc-compat overpulse-convert overpulse-ultron-audit overpulse-optimize overpulse-first-boot overpulse-pack-release; do
  check_bash_syntax "$STAGE_BIN/$tool"
  backup_if_exists "$BIN_DIR/$tool"
  cp -f "$STAGE_BIN/$tool" "$BIN_DIR/$tool"
  chmod 0755 "$BIN_DIR/$tool"
done
# First-boot model downloader, manifest, and default-HOME selector.
if [ -f "$SCRIPT_DIR/bin/overpulse-fetch-models.sh" ]; then
  backup_if_exists "$STAGE_BIN/overpulse-fetch-models"
  cp -f "$SCRIPT_DIR/bin/overpulse-fetch-models.sh" "$STAGE_BIN/overpulse-fetch-models"
  chmod 0755 "$STAGE_BIN/overpulse-fetch-models"
  check_bash_syntax "$STAGE_BIN/overpulse-fetch-models"
  backup_if_exists "$BIN_DIR/overpulse-fetch-models"
  cp -f "$STAGE_BIN/overpulse-fetch-models" "$BIN_DIR/overpulse-fetch-models"
  chmod 0755 "$BIN_DIR/overpulse-fetch-models"
fi
if [ -f "$SCRIPT_DIR/config/overpulse/models-manifest.json" ]; then
  backup_if_exists "$STAGE_ETC/models-manifest.json"
  cp -f "$SCRIPT_DIR/config/overpulse/models-manifest.json" "$STAGE_ETC/models-manifest.json"
  chmod 0644 "$STAGE_ETC/models-manifest.json"
fi
if [ -f "$SCRIPT_DIR/bin/overpulse-set-home" ]; then
  backup_if_exists "$STAGE_BIN/overpulse-set-home"
  cp -f "$SCRIPT_DIR/bin/overpulse-set-home" "$STAGE_BIN/overpulse-set-home"
  chmod 0755 "$STAGE_BIN/overpulse-set-home"
  backup_if_exists "$BIN_DIR/overpulse-set-home"
  cp -f "$STAGE_BIN/overpulse-set-home" "$BIN_DIR/overpulse-set-home"
  chmod 0755 "$BIN_DIR/overpulse-set-home"
fi

# 8. Stage OverPulse PlayHub built-in web bundle (resolved before writes)
if [ -n "$PLAYHUB_DIST" ]; then
  rm -rf "$STAGE_PLAYHUB"
  mkdir -p "$STAGE_PLAYHUB"
  cp -R "$PLAYHUB_DIST/." "$STAGE_PLAYHUB/"
fi

# 9. Hub UI surface-gating polish (syncs canonical + embedded copy if present)
if [ -f "$REPO_ROOT/hub-ui/index.html" ]; then
  backup_if_exists "$REPO_ROOT/hub-ui/index.html"
  [ -f "$REPO_ROOT/overpulse-all-in.sh" ] && backup_if_exists "$REPO_ROOT/overpulse-all-in.sh"
  python3 - "$REPO_ROOT/hub-ui/index.html" "$REPO_ROOT/overpulse-all-in.sh" <<'PY'
import sys
from pathlib import Path

index_path, master_path = Path(sys.argv[1]), Path(sys.argv[2])
html = index_path.read_text("utf-8")
marker = "/* overpulse-desktop-polish-v2 */"
if marker in html or "</style>" not in html:
    sys.exit(0)
css = (
    "\n" + marker + "\n"
    "body[data-ui-mode=\"phone-hud\"] .op-desktop-shell{display:none !important;}\n"
    "body[data-ui-mode=\"desktop-hub\"] .op-phone-hud{display:none !important;}\n"
    "@media (min-width:981px){body[data-ui-mode=\"desktop-hub\"],body[data-mode=\"desktop\"]{height:100dvh;overscroll-behavior:none;}}\n"
    ".op-notice-list,.op-desktop-rail,.op-schedule-list{overscroll-behavior:contain;}\n"
)
new_html = html.replace("</style>", css + "</style>", 1)
index_path.write_text(new_html, "utf-8")
if master_path.exists():
    text = master_path.read_text("utf-8")
    start = "cat <<'HTMLEOF' > \"$HUB_DIR/index.html\"\n"
    end = "\nHTMLEOF\n"
    i = text.find(start)
    if i != -1:
        j = text.find(end, i + len(start))
        if j != -1:
            body = new_html[:-1] if new_html.endswith("\n") else new_html
            text = text[: i + len(start)] + body + text[j:]
            master_path.write_text(text, "utf-8")
PY
fi

# 10. AOSP full integration (bins, ALL etc configs, permissions, init, PlayHub APK + Desktop)
if [ -n "${AOSP_ROOT:-}" ] && [ -d "$AOSP_ROOT/packages/apps" ]; then
  DEVICE_COMMON="$AOSP_ROOT/device/overpulse/common"
  DEVICE_BIN="$DEVICE_COMMON/bin"
  DEVICE_CFG="$DEVICE_COMMON/config"
  DEVICE_PERMS="$DEVICE_COMMON/permissions"
  DEVICE_INIT="$DEVICE_COMMON/init"
  mkdir -p "$DEVICE_BIN" "$DEVICE_CFG/aicore" "$DEVICE_CFG/desktop" "$DEVICE_CFG/linux/addons/filee" "$DEVICE_PERMS" "$DEVICE_INIT"

  AOSP_TOOLS="overpulse-ai-route overpulse-ai-slot overpulse-desktop-mode overpulse-pc-compat overpulse-convert overpulse-ultron-audit overpulse-optimize overpulse-pack-release overpulse-first-boot overpulse-fetch-models overpulse-set-home"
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

  copy_dev_config() {
    local src="$1" dst="$2"
    [ -f "$src" ] || return 0
    mkdir -p "$(dirname "$dst")"
    backup_if_exists "$dst"
    cp -f "$src" "$dst"
  }

  copy_dev_config "$STAGE_AICORE/slots.json" "$DEVICE_CFG/aicore/slots.json"
  copy_dev_config "$STAGE_ETC/ai-slots.json" "$DEVICE_CFG/aicore/ai-slots.json"
  for f in dex-parity.json hub-manifest.json control-center.json audio-eq.json launcher-config.json pc_compat.json overpulse-system.prop models-manifest.json; do
    copy_dev_config "$STAGE_ETC/$f" "$DEVICE_CFG/$f"
  done
  for f in dex-parity.json desktop-theme.json zorin-layout.json surface-gating.css; do
    copy_dev_config "$STAGE_DESKTOP/$f" "$DEVICE_CFG/desktop/$f"
  done
  copy_dev_config "$STAGE_LINUX/addons/filee/manifest.json" "$DEVICE_CFG/linux/addons/filee/manifest.json"
  copy_dev_config "$STAGE_PERMS/android.software.freeform_window_management.xml" "$DEVICE_PERMS/android.software.freeform_window_management.xml"
  copy_dev_config "$STAGE_SYSEXT_PERMS/privapp-permissions-overpulse.xml" "$DEVICE_PERMS/privapp-permissions-overpulse.xml"
  copy_dev_config "$STAGE_INIT/init.overpulse.rc" "$DEVICE_INIT/init.overpulse.rc"
  cp -f "$STAGE_ETC/overpulse-system.prop" "$DEVICE_COMMON/overpulse-system.prop"

  # Generate OverPulsePlayHub built-in AOSP app (virtual HTTPS origin + isolated OS bridge)
  PLAYHUB_APP_DIR="$AOSP_ROOT/vendor/overpulse/packages/apps/OverPulsePlayHub"
  mkdir -p "$PLAYHUB_APP_DIR/src/com/overpulse/playhub" "$PLAYHUB_APP_DIR/assets" "$PLAYHUB_APP_DIR/res/xml"
  if [ -d "$STAGE_PLAYHUB" ]; then
    rm -rf "$PLAYHUB_APP_DIR/assets/www"
    mkdir -p "$PLAYHUB_APP_DIR/assets/www"
    cp -R "$STAGE_PLAYHUB/." "$PLAYHUB_APP_DIR/assets/www/"
  fi

  atomic_write "$PLAYHUB_APP_DIR/res/xml/network_security_config.xml" 0644 <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<network-security-config>
    <base-config cleartextTrafficPermitted="false" />
    <domain-config cleartextTrafficPermitted="true">
        <domain includeSubdomains="false">127.0.0.1</domain>
        <domain includeSubdomains="false">localhost</domain>
    </domain-config>
</network-security-config>
EOF

  atomic_write "$PLAYHUB_APP_DIR/Android.bp" 0644 <<'EOF'
android_app {
    name: "OverPulsePlayHub",
    srcs: ["src/**/*.kt"],
    resource_dirs: ["res"],
    asset_dirs: ["assets"],
    manifest: "AndroidManifest.xml",
    platform_apis: true,
    system_ext_specific: true,
    certificate: "platform",
    optimize: { enabled: true },
    dex_preopt: { enabled: true },
}
EOF

  atomic_write "$PLAYHUB_APP_DIR/AndroidManifest.xml" 0644 <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    package="com.overpulse.playhub">
    <uses-permission android:name="android.permission.INTERNET" />
    <uses-permission android:name="android.permission.ACCESS_NETWORK_STATE" />
    <uses-permission android:name="android.permission.BLUETOOTH_CONNECT" />
    <uses-permission android:name="android.permission.VIBRATE" />

    <application
        android:label="OverPulse PlayHub"
        android:hardwareAccelerated="true"
        android:enableOnBackInvokedCallback="true"
        android:networkSecurityConfig="@xml/network_security_config">
        <activity
            android:name=".MainActivity"
            android:exported="true"
            android:resizeableActivity="true"
            android:configChanges="orientation|screenSize|smallestScreenSize|screenLayout|keyboard|keyboardHidden|navigation">
            <intent-filter>
                <action android:name="android.intent.action.MAIN" />
                <category android:name="android.intent.category.LAUNCHER" />
            </intent-filter>
        </activity>
    </application>
</manifest>
EOF

  atomic_write "$PLAYHUB_APP_DIR/src/com/overpulse/playhub/UpdateCache.kt" 0644 <<'EOF'
package com.overpulse.playhub

internal const val UPDATE_CACHE_TTL_MS = 15 * 60 * 1000L
internal const val UPDATE_FAILURE_TTL_MS = 60 * 1000L
internal const val UPDATE_FORCE_COOLDOWN_MS = 30 * 1000L
internal const val UPDATE_FETCH_BUDGET_MS = 9000L

internal data class UpdateCachePayload<T>(
    val payload: T,
    val ttlMs: Long
)

internal data class UpdateCacheResult<T>(
    val payload: T,
    val cached: Boolean
)

internal fun updateTtlMs(remoteReachable: Boolean): Long =
    if (remoteReachable) UPDATE_CACHE_TTL_MS else UPDATE_FAILURE_TTL_MS

internal class UpdateCache<T> {
    private data class Entry<T>(
        val fetchedAtMs: Long,
        val ttlMs: Long,
        val payload: T
    )

    private val lock = Any()
    private var entry: Entry<T>? = null

    fun get(
        nowMs: Long,
        force: Boolean,
        fetch: () -> UpdateCachePayload<T>
    ): UpdateCacheResult<T> = synchronized(lock) {
        val current = entry
        if (current != null) {
            val ageMs = (nowMs - current.fetchedAtMs).coerceAtLeast(0L)
            if (ageMs < current.ttlMs && (!force || ageMs < UPDATE_FORCE_COOLDOWN_MS)) {
                return@synchronized UpdateCacheResult(current.payload, true)
            }
        }
        val result = fetch()
        entry = Entry(nowMs, result.ttlMs, result.payload)
        UpdateCacheResult(result.payload, false)
    }
}
EOF

  atomic_write "$PLAYHUB_APP_DIR/src/com/overpulse/playhub/MainActivity.kt" 0644 <<'EOF'
package com.overpulse.playhub

import android.annotation.SuppressLint
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.webkit.JavascriptInterface
import android.webkit.MimeTypeMap
import android.webkit.ValueCallback
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.window.OnBackInvokedDispatcher
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayInputStream
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLConnection
import java.time.Instant
import java.util.concurrent.Callable
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.util.concurrent.TimeUnit

private data class UpdateTarget(
    val id: String,
    val name: String,
    val repo: String,
    val category: String,
    val platformLabel: String,
    val currentVersion: String
)

private data class UpdateFetch(
    val ok: Boolean,
    val status: Int,
    val latencyMs: Int,
    val body: String?
)

private val UPDATE_TARGETS = listOf(
    UpdateTarget("core-retroarch", "Libretro / RetroArch Core Pack", "libretro/RetroArch", "cores", "Multi-System", "v1.19.1"),
    UpdateTarget("core-pcsx2", "PCSX2 / NetherSX2 Database", "PCSX2/pcsx2", "cores", "PS2", "v2.2.0"),
    UpdateTarget("core-ppsspp", "PPSSPP Core & Compatibility DB", "hrydgard/ppsspp", "cores", "PSP", "v1.18.1"),
    UpdateTarget("core-dolphin", "Dolphin GC / Wii GameDB", "dolphin-emu/dolphin", "cores", "GC / Wii", "2412"),
    UpdateTarget("core-rpcs3", "RPCS3 Compatibility List", "RPCS3/rpcs3", "cores", "PS3", "v0.0.34"),
    UpdateTarget("core-shadps4", "shadPS4 Runtime Builds", "shadps4-emu/shadPS4", "cores", "PS4", "v0.5.0")
)

private val UPDATE_TAG_PATTERN = Regex("""^(\d{4}[a-z]?$|v?\d+\.\d+)""", RegexOption.IGNORE_CASE)

class MainActivity : Activity() {
    private lateinit var webView: WebView
    private val localHost = "playhub.overpulse.local"
    private var fileChooserCallback: ValueCallback<Array<Uri>>? = null
    private val updateCache = UpdateCache<JSONObject>()

    companion object {
        private const val FILE_CHOOSER_REQUEST_CODE = 4107
    }

    private fun guessMime(path: String): String = when {
        path.endsWith(".html") -> "text/html"
        path.endsWith(".js") || path.endsWith(".mjs") -> "application/javascript"
        path.endsWith(".css") -> "text/css"
        path.endsWith(".json") || path.endsWith(".webmanifest") -> "application/json"
        path.endsWith(".svg") -> "image/svg+xml"
        path.endsWith(".png") -> "image/png"
        path.endsWith(".jpg") || path.endsWith(".jpeg") -> "image/jpeg"
        path.endsWith(".webp") -> "image/webp"
        else -> URLConnection.guessContentTypeFromName(path) ?: "application/octet-stream"
    }

    private fun safeHttpsUrl(raw: String?): String? {
        if (raw.isNullOrBlank()) return null
        return try {
            val parsed = URL(raw)
            if (parsed.protocol == "https") parsed.toString() else null
        } catch (_: Exception) {
            null
        }
    }

    private fun fetchJson(urlText: String, accept: String = "application/json"): UpdateFetch {
        val start = SystemClock.elapsedRealtime()
        var connection: HttpURLConnection? = null
        return try {
            val url = URL(urlText)
            if (url.protocol != "https" || (url.host != "api.github.com" && url.host != "en.wikipedia.org")) {
                UpdateFetch(false, 400, 0, null)
            } else {
                val conn = (url.openConnection() as HttpURLConnection).apply {
                    requestMethod = "GET"
                    connectTimeout = 3500
                    readTimeout = 3500
                    instanceFollowRedirects = true
                    setRequestProperty("User-Agent", "OverPulsePlayHub/1.0")
                    setRequestProperty("Accept", accept)
                }
                connection = conn
                val status = conn.responseCode
                val latency = maxOf(1L, SystemClock.elapsedRealtime() - start).toInt()
                if (status in 200..299) {
                    val body = conn.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() }
                    UpdateFetch(true, status, latency, body)
                } else {
                    UpdateFetch(false, status, latency, null)
                }
            }
        } catch (_: Exception) {
            UpdateFetch(false, 0, maxOf(1L, SystemClock.elapsedRealtime() - start).toInt(), null)
        } finally {
            connection?.disconnect()
        }
    }

    private fun <T> awaitOr(future: Future<T>, deadlineMs: Long, fallback: T): T {
        val remainingMs = deadlineMs - SystemClock.elapsedRealtime()
        if (remainingMs <= 0) {
            future.cancel(true)
            return fallback
        }
        return try {
            future.get(remainingMs, TimeUnit.MILLISECONDS)
        } catch (_: Exception) {
            future.cancel(true)
            fallback
        }
    }

    private fun mimeForAccept(raw: String): String? {
        val value = raw.trim().lowercase()
        if (value.isEmpty() || value == "*/*") return null
        if (value.contains("/")) return value
        val extension = value.trimStart('.')
        if (extension.isEmpty()) return null
        return MimeTypeMap.getSingleton().getMimeTypeFromExtension(extension)
    }

    private fun buildUpdateItem(
        id: String,
        name: String,
        category: String,
        platformLabel: String,
        currentVersion: String,
        latestVersion: String,
        status: String,
        latencyMs: Int,
        publishedAt: String?,
        sourceUrl: String?,
        detail: String,
        updateAvailable: Boolean
    ): JSONObject = JSONObject().apply {
        put("id", id)
        put("name", name)
        put("category", category)
        put("platformLabel", platformLabel)
        put("currentVersion", currentVersion)
        put("latestVersion", latestVersion)
        put("status", status)
        put("latencyMs", latencyMs)
        put("publishedAt", publishedAt ?: JSONObject.NULL)
        put("sourceUrl", sourceUrl ?: JSONObject.NULL)
        put("detail", detail)
        put("updateAvailable", updateAvailable)
    }

    private fun buildUpdatesPayload(): UpdateCachePayload<JSONObject> {
        val now = Instant.now().toString()
        val deadlineMs = SystemClock.elapsedRealtime() + UPDATE_FETCH_BUDGET_MS
        val pool = Executors.newFixedThreadPool(UPDATE_TARGETS.size + 1) { runnable ->
            Thread(runnable, "playhub-updates").apply { isDaemon = true }
        }
        try {
            val wikiFuture = pool.submit(Callable<UpdateFetch> {
                fetchJson("https://en.wikipedia.org/api/rest_v1/page/summary/RetroArch")
            })
            val releaseFutures = UPDATE_TARGETS.map { target ->
                pool.submit(Callable<Pair<UpdateFetch, Boolean>> {
                    val latest = fetchJson(
                        "https://api.github.com/repos/${target.repo}/releases/latest",
                        "application/vnd.github+json"
                    )
                    if (latest.ok || latest.status != 404) {
                        Pair(latest, false)
                    } else {
                        val tags = fetchJson(
                            "https://api.github.com/repos/${target.repo}/tags?per_page=30",
                            "application/vnd.github+json"
                        )
                        Pair(tags, true)
                    }
                })
            }

            val wiki = awaitOr(wikiFuture, deadlineMs, UpdateFetch(false, 0, 1, null))
            val releases = releaseFutures.map { future ->
                awaitOr(future, deadlineMs, Pair(UpdateFetch(false, 0, 1, null), false))
            }

            val roomsItem = buildUpdateItem(
                id = "db-live-rooms",
                name = "OverPulse Retro & Netplay Rooms",
                category = "rooms",
                platformLabel = "Embedded",
                currentVersion = "Local mode",
                latestVersion = "Local rooms",
                status = "up-to-date",
                latencyMs = 1,
                publishedAt = now,
                sourceUrl = null,
                detail = "Embedded PlayHub has no relay server. Local rooms stay on this device.",
                updateAvailable = false
            )

            val romItem = buildUpdateItem(
                id = "db-rom-catalog",
                name = "Online ROM & Cover Metadata DB",
                category = "roms",
                platformLabel = "52,000 ROMs",
                currentVersion = "Index v2026.12",
                latestVersion = if (wiki.ok) "Metadata Online" else "Local Index Active",
                status = if (wiki.ok) "updated" else "offline",
                latencyMs = wiki.latencyMs,
                publishedAt = now,
                sourceUrl = "https://en.wikipedia.org/wiki/List_of_video_game_emulators",
                detail = if (wiki.ok) {
                    "Live Wikipedia/Wikimedia metadata endpoint reachable. Built-in ROMs and user-attached files stay intact."
                } else {
                    "Metadata endpoint temporarily unreachable; local ROM index remains active."
                },
                updateAvailable = wiki.ok
            )

            val shaderItem = buildUpdateItem(
                id = "db-shaders-recompa",
                name = "Shaders, Recompa & Stream Profiles",
                category = "shaders",
                platformLabel = "Vulkan / DX12 / RT",
                currentVersion = "Preset Rev 4.2",
                latestVersion = "Preset Rev 4.3",
                status = "updated",
                latencyMs = 2,
                publishedAt = now,
                sourceUrl = null,
                detail = "Refreshed Save / Medium / Fast gaming mode tuning definitions, shader cache flags, and cloud streaming service links.",
                updateAvailable = true
            )

            val cores = JSONArray()
            UPDATE_TARGETS.forEachIndexed { index, target ->
                val (result, isTagFallback) = releases[index]
                var latestTag: String? = null
                var publishedAt: String? = null
                var sourceUrl: String? = null
                val body = result.body
                if (result.ok && body != null) {
                    if (!isTagFallback) {
                        try {
                            val obj = JSONObject(body)
                            val tag = obj.optString("tag_name", "").trim()
                            if (tag.isNotEmpty()) {
                                latestTag = tag.take(48)
                                publishedAt = obj.optString("published_at", "").ifBlank { now }
                                sourceUrl = safeHttpsUrl(obj.optString("html_url", ""))
                            }
                        } catch (_: Exception) {
                            // Keep offline fallback below.
                        }
                    } else {
                        try {
                            val tags = JSONArray(body)
                            for (i in 0 until tags.length()) {
                                val entry = tags.optJSONObject(i) ?: continue
                                val name = entry.optString("name", "").trim()
                                if (name.isNotEmpty() && UPDATE_TAG_PATTERN.containsMatchIn(name)) {
                                    latestTag = name.take(48)
                                    publishedAt = now
                                    sourceUrl = safeHttpsUrl(
                                        "https://github.com/${target.repo}/releases/tag/" + Uri.encode(name)
                                    )
                                    break
                                }
                            }
                        } catch (_: Exception) {
                            // Keep offline fallback below.
                        }
                    }
                }

                val resolvedTag = latestTag
                if (resolvedTag != null) {
                    val hasUpdate = resolvedTag != target.currentVersion
                    cores.put(
                        buildUpdateItem(
                            id = target.id,
                            name = target.name,
                            category = target.category,
                            platformLabel = target.platformLabel,
                            currentVersion = target.currentVersion,
                            latestVersion = resolvedTag,
                            status = if (hasUpdate) "updated" else "up-to-date",
                            latencyMs = result.latencyMs,
                            publishedAt = publishedAt ?: now,
                            sourceUrl = sourceUrl,
                            detail = if (hasUpdate) {
                                "New upstream release $resolvedTag detected on ${target.repo}."
                            } else {
                                "Already aligned with latest $resolvedTag release on ${target.repo}."
                            },
                            updateAvailable = hasUpdate
                        )
                    )
                } else {
                    val isRateLimited = result.status == 403 || result.status == 429
                    cores.put(
                        buildUpdateItem(
                            id = target.id,
                            name = target.name,
                            category = target.category,
                            platformLabel = target.platformLabel,
                            currentVersion = target.currentVersion,
                            latestVersion = if (isRateLimited) "Rate-limited" else "Unavailable",
                            status = if (isRateLimited) "rate-limited" else "offline",
                            latencyMs = result.latencyMs,
                            publishedAt = null,
                            sourceUrl = safeHttpsUrl("https://github.com/${target.repo}/releases"),
                            detail = if (isRateLimited) {
                                "GitHub API rate limit reached for ${target.repo}. Try again shortly."
                            } else {
                                "Could not reach ${target.repo} right now. Local core info stays active."
                            },
                            updateAvailable = false
                        )
                    )
                }
            }

            val items = JSONArray()
            items.put(roomsItem)
            items.put(romItem)
            items.put(shaderItem)
            for (i in 0 until cores.length()) items.put(cores.get(i))

            var sourcesReachable = 0
            for (i in 0 until items.length()) {
                val status = items.optJSONObject(i)?.optString("status", "") ?: ""
                if (status == "updated" || status == "up-to-date") sourcesReachable += 1
            }

            val payload = JSONObject().apply {
                put("checkedAt", now)
                put("cached", false)
                put("sourcesReachable", sourcesReachable)
                put("sourcesTotal", items.length())
                put("items", items)
                put("serverRooms", JSONArray())
                put("coverCacheCount", 0)
            }
            val remoteReachable = releases.any { (result, _) ->
                result.ok || result.status == 403 || result.status == 429
            }
            return UpdateCachePayload(payload, updateTtlMs(remoteReachable))
        } finally {
            pool.shutdownNow()
        }
    }

    private fun jsonResponse(payload: JSONObject): WebResourceResponse {
        val body = payload.toString().toByteArray(Charsets.UTF_8)
        return WebResourceResponse(
            "application/json",
            "UTF-8",
            200,
            "OK",
            mapOf(
                "Cache-Control" to "no-store",
                "Access-Control-Allow-Origin" to "*"
            ),
            ByteArrayInputStream(body)
        )
    }

    private fun handleUpdatesCheck(url: Uri): WebResourceResponse {
        val force = url.getQueryParameter("force") == "1"
        return try {
            val result = updateCache.get(SystemClock.elapsedRealtime(), force) {
                buildUpdatesPayload()
            }
            if (result.cached) {
                val cachedPayload = JSONObject(result.payload.toString())
                cachedPayload.put("cached", true)
                jsonResponse(cachedPayload)
            } else {
                jsonResponse(result.payload)
            }
        } catch (_: Exception) {
            val fallback = JSONObject().apply {
                put("checkedAt", "")
                put("cached", false)
                put("sourcesReachable", 0)
                put("sourcesTotal", 0)
                put("items", JSONArray())
                put("serverRooms", JSONArray())
                put("coverCacheCount", 0)
            }
            jsonResponse(fallback)
        }
    }

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        webView = WebView(this)
        val settings: WebSettings = webView.settings
        settings.javaScriptEnabled = true
        settings.domStorageEnabled = true
        settings.databaseEnabled = true
        settings.allowFileAccess = false
        settings.mediaPlaybackRequiresUserGesture = false

        webView.webViewClient = object : WebViewClient() {
            override fun shouldInterceptRequest(
                view: WebView?,
                request: WebResourceRequest?
            ): WebResourceResponse? {
                val url = request?.url ?: return null
                if (url.host != localHost) return null
                val rawPath = (url.path ?: "/").trimStart('/').ifEmpty { "index.html" }
                if (rawPath.trimEnd('/') == "api/updates/check") {
                    return handleUpdatesCheck(url)
                }
                val safePath = rawPath.split("/").filter { it != ".." && it != "." }.joinToString("/")
                return try {
                    val stream = assets.open("www/$safePath")
                    WebResourceResponse(guessMime(safePath), "UTF-8", stream)
                } catch (_: Exception) {
                    null
                }
            }

            override fun shouldOverrideUrlLoading(view: WebView?, request: WebResourceRequest?): Boolean {
                val uri: Uri = request?.url ?: return false
                if (uri.host == localHost) return false
                return try {
                    startActivity(Intent(Intent.ACTION_VIEW, uri))
                    true
                } catch (_: Exception) {
                    true
                }
            }
        }

        webView.webChromeClient = object : WebChromeClient() {
            override fun onShowFileChooser(
                webView: WebView?,
                filePathCallback: ValueCallback<Array<Uri>>?,
                fileChooserParams: WebChromeClient.FileChooserParams?
            ): Boolean {
                this@MainActivity.fileChooserCallback?.onReceiveValue(null)
                this@MainActivity.fileChooserCallback = filePathCallback
                val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE)
                    type = "*/*"
                    val mimeTypes = fileChooserParams?.acceptTypes
                        ?.mapNotNull { this@MainActivity.mimeForAccept(it) }
                        ?.distinct()
                        ?.toTypedArray()
                        ?: emptyArray()
                    if (mimeTypes.isNotEmpty()) {
                        putExtra(Intent.EXTRA_MIME_TYPES, mimeTypes)
                        if (mimeTypes.size == 1) type = mimeTypes[0]
                    }
                    if (fileChooserParams?.mode == WebChromeClient.FileChooserParams.MODE_OPEN_MULTIPLE) {
                        putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                    }
                }
                return try {
                    startActivityForResult(intent, FILE_CHOOSER_REQUEST_CODE)
                    true
                } catch (_: ActivityNotFoundException) {
                    this@MainActivity.fileChooserCallback = null
                    filePathCallback?.onReceiveValue(null)
                    false
                } catch (_: Exception) {
                    this@MainActivity.fileChooserCallback = null
                    filePathCallback?.onReceiveValue(null)
                    false
                }
            }
        }
        webView.addJavascriptInterface(OverPulseOsBridge(), "OverPulseOS")
        setContentView(webView)
        webView.loadUrl("https://$localHost/index.html")

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            onBackInvokedDispatcher.registerOnBackInvokedCallback(
                OnBackInvokedDispatcher.PRIORITY_DEFAULT
            ) {
                if (webView.canGoBack()) webView.goBack() else finish()
            }
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == FILE_CHOOSER_REQUEST_CODE) {
            val callback = fileChooserCallback
            fileChooserCallback = null
            val results: Array<Uri>? = if (resultCode == RESULT_OK && data != null) {
                val clip = data.clipData
                if (clip != null && clip.itemCount > 0) {
                    Array(clip.itemCount) { index -> clip.getItemAt(index).uri }
                } else {
                    data.data?.let { uri -> arrayOf(uri) }
                }
            } else {
                null
            }
            callback?.onReceiveValue(results)
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    @Deprecated("Handled by OnBackInvokedDispatcher on API 33+")
    override fun onBackPressed() {
        if (this::webView.isInitialized && webView.canGoBack()) {
            webView.goBack()
        } else {
            super.onBackPressed()
        }
    }

    inner class OverPulseOsBridge {
        @JavascriptInterface
        fun setWorkloadLock(active: Boolean): Boolean {
            return try {
                val lockDir = File("/data/local/overpulse/state")
                if (!lockDir.exists()) lockDir.mkdirs()
                val lock = File(lockDir, "active_workload")
                if (active) {
                    lock.writeText("playhub_session\n")
                } else if (lock.exists()) {
                    lock.delete()
                }
                true
            } catch (_: Exception) {
                false
            }
        }

        @JavascriptInterface
        fun runCli(cmd: String, arg: String): String {
            val allowed = setOf(
                "/system_ext/bin/overpulse-desktop-mode",
                "/system_ext/bin/overpulse-optimize",
                "/system_ext/bin/overpulse-ai-route",
                "/system_ext/bin/overpulse-pc-compat",
                "/system_ext/bin/overpulse-ultron-audit"
            )
            if (!allowed.contains(cmd)) return "{\"error\":\"denied\"}"
            return try {
                val args = if (arg.isNotBlank()) listOf(cmd, arg) else listOf(cmd)
                val pb = ProcessBuilder(args).redirectErrorStream(true)
                val env = pb.environment()
                env["HOME"] = "/data/local/overpulse"
                env["OVERPULSE_CFG_DIR"] = "/data/local/overpulse/config"
                env["OVERPULSE_STATE_DIR"] = "/data/local/overpulse/state"
                env["OVERPULSE_WORKLOAD_LOCK"] = "/data/local/overpulse/state/active_workload"
                pb.start().inputStream.bufferedReader().readText()
            } catch (e: Exception) {
                val safeMsg = (e.message ?: "exec_failed").replace("\"", "'")
                "{\"error\":\"$safeMsg\"}"
            }
        }
    }
}
EOF

  entries=()
  for tool in $AOSP_TOOLS; do
    if [ -f "$DEVICE_BIN/$tool" ]; then
      entries+=("device/overpulse/common/bin/$tool:\$(TARGET_COPY_OUT_SYSTEM_EXT)/bin/$tool")
    fi
  done
  for pair in \
    "aicore/slots.json:etc/overpulse/aicore/slots.json" \
    "aicore/ai-slots.json:etc/overpulse/ai-slots.json" \
    "dex-parity.json:etc/overpulse/dex-parity.json" \
    "hub-manifest.json:etc/overpulse/hub-manifest.json" \
    "control-center.json:etc/overpulse/control-center.json" \
    "audio-eq.json:etc/overpulse/audio-eq.json" \
    "launcher-config.json:etc/overpulse/launcher-config.json" \
    "pc_compat.json:etc/overpulse/pc_compat.json" \
    "models-manifest.json:etc/overpulse/models-manifest.json" \
    "overpulse-system.prop:etc/overpulse/overpulse-system.prop" \
    "desktop/dex-parity.json:etc/overpulse/desktop/dex-parity.json" \
    "desktop/desktop-theme.json:etc/overpulse/desktop/desktop-theme.json" \
    "desktop/zorin-layout.json:etc/overpulse/desktop/zorin-layout.json" \
    "desktop/surface-gating.css:etc/overpulse/desktop/surface-gating.css" \
    "linux/addons/filee/manifest.json:etc/overpulse/linux/addons/filee/manifest.json"; do
    src="${pair%%:*}"
    dst="${pair#*:}"
    if [ -f "$DEVICE_CFG/$src" ]; then
      entries+=("device/overpulse/common/config/$src:\$(TARGET_COPY_OUT_SYSTEM)/$dst")
    fi
  done
  if [ -f "$DEVICE_PERMS/android.software.freeform_window_management.xml" ]; then
    entries+=("device/overpulse/common/permissions/android.software.freeform_window_management.xml:\$(TARGET_COPY_OUT_SYSTEM)/etc/permissions/android.software.freeform_window_management.xml")
  fi
  if [ -f "$DEVICE_PERMS/privapp-permissions-overpulse.xml" ]; then
    entries+=("device/overpulse/common/permissions/privapp-permissions-overpulse.xml:\$(TARGET_COPY_OUT_SYSTEM_EXT)/etc/permissions/privapp-permissions-overpulse.xml")
  fi
  if [ -f "$DEVICE_INIT/init.overpulse.rc" ]; then
    entries+=("device/overpulse/common/init/init.overpulse.rc:\$(TARGET_COPY_OUT_SYSTEM)/etc/init/init.overpulse.rc")
  fi

  {
    echo "# Generated by overpulse-agent-master.sh."
    echo "PRODUCT_PACKAGES += OverPulsePlayHub"
    echo ""
    if [ -f "$DEVICE_COMMON/overpulse-system.prop" ]; then
      echo "PRODUCT_SYSTEM_PROPERTIES += \\"
      grep -vE '^\s*(#|$)' "$DEVICE_COMMON/overpulse-system.prop" | sed 's/^/    /; $!s/$/ \\/'
      echo ""
    fi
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
    printf '\n# Added by overpulse-agent-master.sh\n$(call inherit-product, device/overpulse/common/overpulse_unified.mk)\n' >> "$PRODUCT_MK"
  fi

  DESKTOP_MASTER="$REPO_ROOT/overpulse-desktop-master.sh"
  if [ -f "$DESKTOP_MASTER" ]; then
    backup_if_exists "$AOSP_ROOT/vendor/overpulse/packages/apps/OverPulseDesktop/Android.bp"
    AOSP_ROOT="$AOSP_ROOT" bash "$DESKTOP_MASTER" apply
  else
    echo "[AGENT_WARN] overpulse-desktop-master.sh not found; skipped OverPulseDesktop package generation" >&2
  fi
fi

# 11. Execute optimize, pack, and JSON audit
"$BIN_DIR/overpulse-optimize"
"$BIN_DIR/overpulse-pack-release" "$VERSION"
run_audit
