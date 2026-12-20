#!/usr/bin/env bash
# OverPulse OS theme, schema, secret, and checksum audit/repair.
# Modes:
#   ./overpulse-theme-schema-fixer.sh --check   Read-only audit; exits 1 on findings
#   ./overpulse-theme-schema-fixer.sh --apply   Repair findings and re-check
#   ./overpulse-theme-schema-fixer.sh --fix     Alias for --apply
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: overpulse-theme-schema-fixer.sh [--check|--apply|--fix]

  --check  Audit slots, theme configs, secrets, checksums, and local Ultron
           proxy/workload guards. Writes nothing. Exits 1 when findings exist.
  --apply  Back up modified files, repair findings atomically, and re-check.
  --fix    Alias for --apply.
  -h, --help  Show this help.

Environment overrides: OVERPULSE_STAGE_ROOT, OVERPULSE_CFG_DIR,
OVERPULSE_AICORE_DIR, OVERPULSE_STATE_DIR, OVERPULSE_SLOTS_JSON,
OVERPULSE_REPO_ROOT, OVERPULSE_WORKLOAD_LOCK.
USAGE
}

MODE=""
case "${1:-}" in
  --check) MODE="check" ;;
  --apply|--fix) MODE="apply" ;;
  -h|--help) usage; exit 0 ;;
  "") MODE="apply" ;;
  *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
esac
if [ "$#" -gt 1 ]; then
  echo "Too many arguments" >&2
  usage >&2
  exit 2
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
USER_HOME="${HOME:-/data/local/tmp}"
if [ -n "${OVERPULSE_STAGE_ROOT:-}" ]; then
  STAGE_ROOT="$OVERPULSE_STAGE_ROOT"
elif [ -d "$PWD/overpulse-os-stage" ]; then
  STAGE_ROOT="$PWD/overpulse-os-stage"
else
  STAGE_ROOT="$USER_HOME/overpulse-os-stage"
fi
CFG_DIR="${OVERPULSE_CFG_DIR:-$USER_HOME/.config/overpulse}"
AICORE_CFG_DIR="${OVERPULSE_AICORE_DIR:-$CFG_DIR/aicore}"
STATE_DIR="${OVERPULSE_STATE_DIR:-$USER_HOME/.local/state/overpulse}"
LOCK_FILE="${OVERPULSE_WORKLOAD_LOCK:-$USER_HOME/.local/state/aicore/active_workload}"
SLOTS_USER_FILE="${OVERPULSE_SLOTS_JSON:-${OVERPULSE_SHARE_DIR:-$USER_HOME/.local/share/aicore}/slots.json}"

if [ -n "${OVERPULSE_REPO_ROOT:-}" ]; then
  REPO_ROOT="$OVERPULSE_REPO_ROOT"
elif [ -f "$SCRIPT_DIR/overpulse-agent-master.sh" ]; then
  REPO_ROOT="$SCRIPT_DIR"
elif [ -f "$SCRIPT_DIR/../overpulse-src/overpulse-agent-master.sh" ]; then
  REPO_ROOT="$(cd "$SCRIPT_DIR/../overpulse-src" && pwd)"
else
  REPO_ROOT="$SCRIPT_DIR"
fi

exec python3 - "$MODE" "$USER_HOME" "$STAGE_ROOT" "$CFG_DIR" "$AICORE_CFG_DIR" \
  "$STATE_DIR" "$LOCK_FILE" "$SLOTS_USER_FILE" "$REPO_ROOT" "$SCRIPT_DIR" <<'PYFIX'
import copy
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

(
    mode,
    user_home_raw,
    stage_raw,
    cfg_raw,
    aicore_cfg_raw,
    state_raw,
    lock_raw,
    slots_user_raw,
    repo_raw,
    script_dir_raw,
) = sys.argv[1:11]

apply_mode = mode == "apply"
user_home = Path(user_home_raw)
stage_root = Path(stage_raw)
cfg_dir = Path(cfg_raw)
aicore_cfg_dir = Path(aicore_cfg_raw)
state_dir = Path(state_raw)
lock_file = Path(lock_raw)
slots_user_file = Path(slots_user_raw)
repo_root = Path(repo_raw)
script_dir = Path(script_dir_raw)

stage_etc = stage_root / "system/etc/overpulse"
stage_desktop = stage_etc / "desktop"
stage_bin = stage_root / "system/bin"
STAGE_SLOT_PATHS = [stage_etc / "aicore/slots.json", stage_etc / "ai-slots.json"]
SLOT_TARGETS = [slots_user_file, aicore_cfg_dir / "slots.json", *STAGE_SLOT_PATHS]
SECRET_NAMES = ("cloud-keys.env", "play-certification.json")
REQUIRED_CHAIN = ("groq", "gemini", "openrouter")
ALIASES = {
    "command": "local",
    "groq_fast": "groq",
    "gemini_flash": "gemini",
    "openrouter_free": "openrouter",
}
FIELD_ALIASES = {"base_url": "endpoint", "url": "endpoint", "api_key_env": "env_key"}
RESERVED_TOP_KEYS = (
    "schema",
    "endpoint",
    "base_url",
    "url",
    "failover_chain",
    "fallback_chain",
    "failover",
    "active_slot",
    "slots",
    "providers",
    "api_key_env",
)
LEGACY_KEYS = ("providers", "base_url", "api_key_env", "failover")
BAD_URL_MARKERS = ("example.com", "placeholder", "TODO", "localhost:0")

DEFAULT_SLOTS = {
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
}
DEFAULT_SCHEMA = "overpulse-ai-slots-v1"
DEFAULT_ENDPOINT = "http://127.0.0.1:8081/v1"
DEFAULT_FAILOVER_CHAIN = ["groq", "gemini", "openrouter", "local"]
DEFAULT_ACTIVE_SLOT = "local"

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
THEME_CONFIGS = (
    ("hub-manifest.json", HUB_DEFAULTS),
    ("dex-parity.json", DEX_DEFAULTS),
    ("control-center.json", CONTROL_DEFAULTS),
    ("audio-eq.json", AUDIO_DEFAULTS),
)
SECRET_DEFAULTS = {
    "cloud-keys.env": (
        "# OverPulse Cloud Failover Keys (never stage or commit; do not quote values)\n"
        "GROQ_API_KEY=\n"
        "GEMINI_API_KEY=\n"
        "OPENROUTER_API_KEY=\n"
    ),
    "play-certification.json": (
        "{\n"
        "  \"profile\": \"overpulse-os\",\n"
        "  \"status\": \"staged\",\n"
        "  \"verified\": false\n"
        "}\n"
    ),
}

TOOL_RULES = {
    "overpulse-ai-route": [
        "NO_PROXY",
        "no_proxy",
        "127.0.0.1,localhost",
        "ProxyHandler({})",
        "is_local_endpoint",
        "active_workload",
    ],
    "overpulse-ultron-audit": [
        "NO_PROXY",
        "no_proxy",
        "127.0.0.1,localhost",
        "ProxyHandler({})",
        "8080",
        "8081",
        "active_workload",
    ],
    "overpulse-optimize": ["active_workload"],
    "overpulse-desktop-mode": ["active_workload"],
    "overpulse-convert": ["active_workload"],
}

backup_root = None
if apply_mode:
    backup_root = state_dir / "theme-schema-backups" / time.strftime("%Y%m%d_%H%M%S")

changes = []
removed = []


def add_change(action, path, note):
    item = {"action": action, "path": str(path), "note": note}
    if item not in changes:
        changes.append(item)


def backup_file(path):
    if backup_root is None or not path.exists() or not path.is_file():
        return
    rel = str(path).lstrip("/")
    dst = backup_root / rel
    if dst.exists():
        return
    dst.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(path, dst)


def atomic_write_text(path, text, mode_bits=0o644):
    if path.exists():
        try:
            same_content = path.read_text("utf-8") == text
            same_mode = (path.stat().st_mode & 0o777) == mode_bits
            if same_content and same_mode:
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
    add_change("write", path, f"mode {oct(mode_bits)}")
    return True


def atomic_write_json(path, data):
    payload = json.dumps(data, indent=2, ensure_ascii=False) + "\n"
    return atomic_write_text(path, payload, 0o644)


def read_json_dict(path):
    if not path.exists():
        return None
    try:
        data = json.loads(path.read_text("utf-8"))
    except Exception:
        return None
    return data if isinstance(data, dict) else None


def bad_url(value):
    if not isinstance(value, str):
        return True
    text = value.strip()
    return (not text) or any(marker in text for marker in BAD_URL_MARKERS)


def legacy_key_paths(value, prefix=""):
    found = []
    if isinstance(value, dict):
        for key, child in value.items():
            here = f"{prefix}.{key}" if prefix else str(key)
            if key in LEGACY_KEYS:
                found.append(here)
            found.extend(legacy_key_paths(child, here))
    elif isinstance(value, list):
        for idx, child in enumerate(value):
            found.extend(legacy_key_paths(child, f"{prefix}[{idx}]"))
    return found


def normalized_slot(raw_key, raw):
    if not isinstance(raw, dict):
        return None, None
    raw_name = str(raw_key).strip()
    name = ALIASES.get(raw_name, raw_name)
    if not name:
        return None, None
    entry = {}
    for key, value in raw.items():
        if value in (None, ""):
            continue
        canonical = FIELD_ALIASES.get(key, key)
        if key in FIELD_ALIASES and canonical in raw and raw[canonical] not in (None, ""):
            continue
        entry[canonical] = copy.deepcopy(value)
    if "provider" not in entry and name in ("local", "groq", "gemini", "openrouter"):
        entry["provider"] = name
    return name, entry


def legacy_provider_slots(doc):
    result = {}
    raw = doc.get("providers")
    if isinstance(raw, dict):
        for raw_key, raw_value in raw.items():
            name, entry = normalized_slot(raw_key, raw_value)
            if name:
                result[name] = entry
    elif isinstance(raw, list):
        for idx, item in enumerate(raw):
            if not isinstance(item, dict):
                continue
            name = (
                item.get("slot")
                or item.get("name")
                or item.get("id")
                or item.get("provider")
                or item.get("type")
                or f"provider{idx + 1}"
            )
            name, entry = normalized_slot(name, item)
            if name:
                result[name] = entry
    return result


def named_chain(raw):
    mapped = []
    if isinstance(raw, list):
        for item in raw:
            if isinstance(item, str) and item.strip():
                name = ALIASES.get(item.strip(), item.strip())
                if name not in mapped:
                    mapped.append(name)
    return mapped


def canonical_chain(raw):
    chain = named_chain(raw)
    extras = [name for name in chain if name not in REQUIRED_CHAIN]
    return list(REQUIRED_CHAIN) + extras


def build_canonical_slots():
    merged = {}
    top_extras = {}
    active_slot = None
    chain = None
    schema = None
    top_endpoint = None
    for target in reversed(SLOT_TARGETS):
        if not target.exists():
            continue
        doc = read_json_dict(target)
        if doc is None:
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
            active_slot = ALIASES.get(doc["active_slot"].strip(), doc["active_slot"].strip())
        raw_chain = doc.get("failover_chain") if isinstance(doc.get("failover_chain"), list) else (
            doc.get("fallback_chain") if isinstance(doc.get("fallback_chain"), list) else doc.get("failover")
        )
        mapped = named_chain(raw_chain)
        if mapped:
            chain = mapped
        slot_sources = [legacy_provider_slots(doc)]
        if isinstance(doc.get("slots"), dict):
            canonical_slots = {}
            for raw_key, raw_value in doc["slots"].items():
                name, entry = normalized_slot(raw_key, raw_value)
                if name:
                    canonical_slots[name] = entry
            slot_sources.append(canonical_slots)
        for source in slot_sources:
            for name, entry in source.items():
                current = dict(merged.get(name, {}))
                for field, value in entry.items():
                    if value in (None, ""):
                        continue
                    current[field] = copy.deepcopy(value)
                merged[name] = current
        for key, value in doc.items():
            if key not in RESERVED_TOP_KEYS:
                top_extras[key] = copy.deepcopy(value)

    final_slots = {}
    for name, defaults in DEFAULT_SLOTS.items():
        current = dict(merged.get(name, {}))
        for field, default_value in defaults.items():
            if field == "endpoint":
                if bad_url(current.get(field, "")):
                    current[field] = default_value
            else:
                current.setdefault(field, default_value)
        final_slots[name] = current
    for name, entry in merged.items():
        final_slots.setdefault(name, entry)

    final_chain = canonical_chain(chain or DEFAULT_FAILOVER_CHAIN)
    if active_slot not in final_slots:
        active_slot = DEFAULT_ACTIVE_SLOT if DEFAULT_ACTIVE_SLOT in final_slots else next(iter(final_slots))
    if bad_url(top_endpoint):
        top_endpoint = (final_slots.get("local") or {}).get("endpoint") or DEFAULT_ENDPOINT

    out = {
        "schema": schema or DEFAULT_SCHEMA,
        "endpoint": top_endpoint,
        "failover_chain": final_chain,
        "active_slot": active_slot,
        "slots": final_slots,
    }
    for key, value in top_extras.items():
        out.setdefault(key, value)
    return out


def check_slots():
    findings = []
    for target in SLOT_TARGETS:
        if not target.exists():
            findings.append({"code": "slots_missing", "path": str(target), "message": "slots file is missing"})
            continue
        try:
            if (target.stat().st_mode & 0o777) != 0o644:
                findings.append(
                    {
                        "code": "slots_mode",
                        "path": str(target),
                        "message": f"mode is {oct(target.stat().st_mode & 0o777)}, expected 0o644",
                    }
                )
        except OSError as exc:
            findings.append({"code": "slots_unreadable", "path": str(target), "message": str(exc)})
            continue
        try:
            doc = json.loads(target.read_text("utf-8"))
        except Exception as exc:
            findings.append({"code": "slots_invalid_json", "path": str(target), "message": str(exc)})
            continue
        if not isinstance(doc, dict):
            findings.append({"code": "slots_invalid_root", "path": str(target), "message": "root is not a JSON object"})
            continue
        legacy = legacy_key_paths(doc)
        if legacy:
            findings.append(
                {
                    "code": "slots_legacy_schema",
                    "path": str(target),
                    "message": "legacy keys must be normalized: " + ", ".join(legacy),
                }
            )
        if not isinstance(doc.get("schema"), str) or not doc["schema"].strip():
            findings.append({"code": "slots_schema_missing", "path": str(target), "message": "schema is missing"})
        if not isinstance(doc.get("endpoint"), str) or "://" not in doc["endpoint"] or bad_url(doc["endpoint"]):
            findings.append({"code": "slots_endpoint_invalid", "path": str(target), "message": "top-level endpoint is invalid"})
        chain = doc.get("failover_chain")
        if not isinstance(chain, list):
            findings.append({"code": "slots_chain_missing", "path": str(target), "message": "failover_chain is missing"})
            chain = []
        else:
            if canonical_chain(chain) != chain:
                findings.append(
                    {
                        "code": "slots_chain_order",
                        "path": str(target),
                        "message": "failover_chain must put groq -> gemini -> openrouter first in that order",
                    }
                )
        slots = doc.get("slots")
        if not isinstance(slots, dict) or not slots:
            findings.append({"code": "slots_missing_entries", "path": str(target), "message": "slots must be a non-empty object"})
            slots = {}
        for name in REQUIRED_CHAIN:
            entry = slots.get(name)
            if not isinstance(entry, dict):
                findings.append(
                    {"code": "slots_required_missing", "path": str(target), "message": f"required slot is missing: {name}"}
                )
                continue
            if not isinstance(entry.get("endpoint"), str) or bad_url(entry.get("endpoint")):
                findings.append(
                    {
                        "code": "slots_endpoint_invalid",
                        "path": str(target),
                        "message": f"slot {name} has an invalid endpoint",
                    }
                )
            if not isinstance(entry.get("env_key"), str) or not entry.get("env_key").strip():
                findings.append(
                    {
                        "code": "slots_env_key_missing",
                        "path": str(target),
                        "message": f"slot {name} has no env_key",
                    }
                )
        if isinstance(doc.get("active_slot"), str) and doc["active_slot"] not in slots:
            findings.append(
                {
                    "code": "slots_active_invalid",
                    "path": str(target),
                    "message": f"active_slot does not exist: {doc['active_slot']}",
                }
            )
    return findings


def merge_theme_doc(existing, defaults, name):
    doc = dict(existing) if isinstance(existing, dict) else {}
    if name == "hub-manifest.json":
        for key, value in defaults.items():
            doc.setdefault(key, copy.deepcopy(value))
        doc["separate_hud_state"] = True
        if not isinstance(doc.get("ui_modes"), list) or not doc["ui_modes"]:
            doc["ui_modes"] = list(defaults["ui_modes"])
        return doc
    if name == "dex-parity.json":
        for key, value in defaults.items():
            doc.setdefault(key, copy.deepcopy(value))
        doc["respect_samsung_dex"] = True
        doc["auto_enter_on_external_display"] = False
        return doc
    if name == "control-center.json":
        for key, value in defaults.items():
            if key != "profiles":
                doc.setdefault(key, copy.deepcopy(value))
        profiles = doc.get("profiles") if isinstance(doc.get("profiles"), dict) else {}
        for profile_name, profile_default in defaults["profiles"].items():
            current = profiles.get(profile_name)
            if not isinstance(current, dict):
                profiles[profile_name] = copy.deepcopy(profile_default)
            else:
                merged_profile = dict(profile_default)
                merged_profile.update(current)
                profiles[profile_name] = merged_profile
        doc["profiles"] = profiles
        if not isinstance(doc.get("active_profile"), str) or doc["active_profile"] not in profiles:
            doc["active_profile"] = "relaxed"
        doc["respect_active_workload"] = True
        return doc
    # audio-eq.json
    for key, value in defaults.items():
        if key != "presets":
            doc.setdefault(key, copy.deepcopy(value))
    presets = doc.get("presets") if isinstance(doc.get("presets"), dict) else None
    if not presets:
        profiles = doc.get("profiles") if isinstance(doc.get("profiles"), dict) else None
        presets = copy.deepcopy(profiles) if profiles else copy.deepcopy(defaults["presets"])
    doc["presets"] = presets
    if "profiles" in doc and (not isinstance(doc.get("profiles"), dict) or not doc.get("profiles")):
        doc["profiles"] = copy.deepcopy(presets)
    if not isinstance(doc.get("active_preset"), str) or doc["active_preset"] not in presets:
        doc["active_preset"] = "balanced" if "balanced" in presets else next(iter(presets))
    doc["respect_active_workload"] = True
    return doc


def check_theme_configs():
    findings = []
    root_dex = None
    for name, _defaults in THEME_CONFIGS:
        path = stage_etc / name
        if not path.exists():
            findings.append({"code": "theme_config_missing", "path": str(path), "message": "config is missing"})
            continue
        try:
            if (path.stat().st_mode & 0o777) != 0o644:
                findings.append(
                    {
                        "code": "theme_config_mode",
                        "path": str(path),
                        "message": f"mode is {oct(path.stat().st_mode & 0o777)}, expected 0o644",
                    }
                )
        except OSError as exc:
            findings.append({"code": "theme_config_unreadable", "path": str(path), "message": str(exc)})
            continue
        doc = read_json_dict(path)
        if doc is None:
            findings.append({"code": "theme_config_invalid_json", "path": str(path), "message": "invalid JSON object"})
            continue
        if name == "hub-manifest.json":
            if doc.get("separate_hud_state") is not True:
                findings.append(
                    {
                        "code": "hub_separate_hud_state",
                        "path": str(path),
                        "message": "separate_hud_state must be true",
                    }
                )
        elif name == "dex-parity.json":
            root_dex = doc
            if doc.get("respect_samsung_dex") is not True:
                findings.append(
                    {
                        "code": "dex_respect_samsung_dex",
                        "path": str(path),
                        "message": "respect_samsung_dex must be true",
                    }
                )
            if doc.get("auto_enter_on_external_display") is not False:
                findings.append(
                    {
                        "code": "dex_auto_enter",
                        "path": str(path),
                        "message": "auto_enter_on_external_display must be false",
                    }
                )
        elif name == "control-center.json":
            profiles = doc.get("profiles")
            missing = [
                p
                for p in ("relaxed", "music", "gaming", "performance")
                if not isinstance(profiles, dict) or not isinstance(profiles.get(p), dict)
            ]
            if missing:
                findings.append(
                    {
                        "code": "control_profiles_missing",
                        "path": str(path),
                        "message": "missing profiles: " + ", ".join(missing),
                    }
                )
        elif name == "audio-eq.json":
            presets = doc.get("presets")
            profiles = doc.get("profiles")
            presets_ok = isinstance(presets, dict) and bool(presets)
            profiles_ok = isinstance(profiles, dict) and bool(profiles)
            if not presets_ok and not profiles_ok:
                findings.append(
                    {
                        "code": "audio_presets_missing",
                        "path": str(path),
                        "message": "presets or profiles must be a non-empty object",
                    }
                )
            elif not presets_ok:
                findings.append(
                    {
                        "code": "audio_presets_empty",
                        "path": str(path),
                        "message": "presets must be a non-empty object",
                    }
                )
    desktop_dex = stage_desktop / "dex-parity.json"
    if desktop_dex.exists():
        doc = read_json_dict(desktop_dex)
        if doc is None:
            findings.append(
                {"code": "theme_config_invalid_json", "path": str(desktop_dex), "message": "invalid JSON object"}
            )
        else:
            if doc.get("respect_samsung_dex") is not True or doc.get("auto_enter_on_external_display") is not False:
                findings.append(
                    {
                        "code": "dex_desktop_flags",
                        "path": str(desktop_dex),
                        "message": "desktop dex-parity must respect Samsung DeX and not auto-enter",
                    }
                )
            if root_dex is not None and doc != root_dex:
                findings.append(
                    {
                        "code": "dex_parity_mismatch",
                        "path": str(desktop_dex),
                        "message": "desktop dex-parity differs from root dex-parity",
                    }
                )
            try:
                if (desktop_dex.stat().st_mode & 0o777) != 0o644:
                    findings.append(
                        {
                            "code": "theme_config_mode",
                            "path": str(desktop_dex),
                            "message": f"mode is {oct(desktop_dex.stat().st_mode & 0o777)}, expected 0o644",
                        }
                    )
            except OSError:
                pass
    return findings


def stage_secret_files():
    if not stage_root.exists():
        return []
    found = []
    for name in SECRET_NAMES:
        for path in sorted(stage_root.rglob(name)):
            if path.is_file():
                found.append(path)
    return found


def checksum_secret_lines(path):
    if not path.exists() or not path.is_file():
        return []
    try:
        lines = path.read_text("utf-8", "replace").splitlines()
    except OSError:
        return []
    return [
        {"line": idx, "text": line}
        for idx, line in enumerate(lines, 1)
        if any(name in line for name in SECRET_NAMES)
    ]


def check_secrets_and_checksums():
    findings = []
    for name in SECRET_NAMES:
        path = cfg_dir / name
        if path.is_symlink():
            findings.append({"code": "secret_symlink", "path": str(path), "message": "secret path must not be a symlink"})
            continue
        if not path.exists():
            findings.append({"code": "secret_missing", "path": str(path), "message": "secret file is missing outside staging"})
            continue
        try:
            mode_bits = path.stat().st_mode & 0o777
        except OSError as exc:
            findings.append({"code": "secret_unreadable", "path": str(path), "message": str(exc)})
            continue
        if mode_bits != 0o600:
            findings.append(
                {
                    "code": "secret_mode",
                    "path": str(path),
                    "message": f"mode is {oct(mode_bits)}, expected 0o600",
                }
            )
    for path in stage_secret_files():
        findings.append({"code": "secret_staged", "path": str(path), "message": "secret file must not exist in staging"})
    for sums in (stage_root / "SHA256SUMS", repo_root / "SHA256SUMS"):
        bad_lines = checksum_secret_lines(sums)
        if bad_lines:
            findings.append(
                {
                    "code": "checksum_secret_line",
                    "path": str(sums),
                    "message": f"{len(bad_lines)} secret line(s) must be removed",
                }
            )
    return findings


def check_tools():
    findings = []
    for tool, needles in TOOL_RULES.items():
        path = stage_bin / tool
        if not path.exists():
            findings.append({"code": "tool_missing", "path": str(path), "message": "required staged tool is missing"})
            continue
        if not os.access(path, os.X_OK):
            findings.append({"code": "tool_not_executable", "path": str(path), "message": "tool is not executable"})
        try:
            text = path.read_text("utf-8", "replace")
        except OSError as exc:
            findings.append({"code": "tool_unreadable", "path": str(path), "message": str(exc)})
            continue
        missing = [needle for needle in needles if needle not in text]
        if missing:
            findings.append(
                {
                    "code": "tool_guard_missing",
                    "path": str(path),
                    "message": "missing guard token(s): " + ", ".join(missing),
                }
            )
        if tool == "overpulse-ultron-audit" and "8080" in text and "8081" in text:
            ordered_probe = "for port in (8080, 8081)" in text
            if not ordered_probe and text.find("8080") > text.find("8081"):
                findings.append(
                    {
                        "code": "health_fallback_order",
                        "path": str(path),
                        "message": "8080 health check must come before 8081 fallback",
                    }
                )
    return findings


def run_all_checks():
    return check_slots() + check_theme_configs() + check_secrets_and_checksums() + check_tools()


def apply_slots():
    canonical = build_canonical_slots()
    payload = json.dumps(canonical, indent=2, ensure_ascii=False) + "\n"
    for target in SLOT_TARGETS:
        atomic_write_text(target, payload, 0o644)


def apply_theme_configs():
    for name, defaults in THEME_CONFIGS:
        path = stage_etc / name
        if name == "dex-parity.json":
            root_doc = read_json_dict(path)
            desktop_doc = read_json_dict(stage_desktop / name)
            base = dict(root_doc or desktop_doc or {})
            if isinstance(desktop_doc, dict):
                for key, value in desktop_doc.items():
                    base.setdefault(key, copy.deepcopy(value))
            doc = merge_theme_doc(base, defaults, name)
            atomic_write_json(path, doc)
            atomic_write_json(stage_desktop / name, doc)
        else:
            doc = merge_theme_doc(read_json_dict(path), defaults, name)
            atomic_write_json(path, doc)


def apply_secrets_and_checksums():
    for name in SECRET_NAMES:
        path = cfg_dir / name
        if path.is_symlink():
            add_change("skip", path, "symlink secret left untouched")
        elif not path.exists():
            atomic_write_text(path, SECRET_DEFAULTS[name], 0o600)
        else:
            mode_bits = path.stat().st_mode & 0o777
            if mode_bits != 0o600:
                backup_file(path)
                os.chmod(path, 0o600)
                add_change("chmod", path, "0600")
    for path in stage_secret_files():
        try:
            path.unlink()
            removed.append({"action": "remove", "path": str(path), "note": "secret removed from staging"})
        except OSError:
            pass
    repo_sums = repo_root / "SHA256SUMS"
    if repo_sums.exists():
        try:
            lines = repo_sums.read_text("utf-8", "replace").splitlines(keepends=True)
        except OSError:
            lines = []
        kept = [line for line in lines if not any(name in line for name in SECRET_NAMES)]
        if len(kept) != len(lines):
            atomic_write_text(repo_sums, "".join(kept), 0o644)
    if stage_root.exists():
        entries = []
        for path in stage_root.rglob("*"):
            if not path.is_file() or path.is_symlink():
                continue
            if path.name in SECRET_NAMES or path.name == "SHA256SUMS":
                continue
            rel = "./" + path.relative_to(stage_root).as_posix()
            digest = hashlib.sha256()
            with path.open("rb") as fh:
                for chunk in iter(lambda: fh.read(1024 * 1024), b""):
                    digest.update(chunk)
            entries.append((rel, digest.hexdigest()))
        entries.sort(key=lambda item: item[0])
        payload = "".join(f"{digest}  {rel}\n" for rel, digest in entries)
        atomic_write_text(stage_root / "SHA256SUMS", payload, 0o644)


def backup_existing_targets():
    candidates = list(SLOT_TARGETS)
    candidates += [stage_etc / name for name, _ in THEME_CONFIGS]
    candidates += [stage_desktop / "dex-parity.json"]
    candidates += [cfg_dir / name for name in SECRET_NAMES]
    candidates += [stage_root / "SHA256SUMS", repo_root / "SHA256SUMS"]
    candidates += [stage_bin / tool for tool in TOOL_RULES]
    for path in candidates:
        if path.exists():
            backup_file(path)


def repair_tools_with_master():
    master = repo_root / "overpulse-agent-master.sh"
    if not master.is_file():
        alt = script_dir / "overpulse-agent-master.sh"
        if alt.is_file():
            master = alt
    if not master.is_file():
        return {"ran": False, "reason": "overpulse-agent-master.sh not found"}
    env = os.environ.copy()
    env["HOME"] = str(user_home)
    env["OVERPULSE_STAGE_ROOT"] = str(stage_root)
    env["OVERPULSE_CFG_DIR"] = str(cfg_dir)
    env["OVERPULSE_AICORE_DIR"] = str(aicore_cfg_dir)
    env["OVERPULSE_STATE_DIR"] = str(state_dir)
    env["OVERPULSE_WORKLOAD_LOCK"] = str(lock_file)
    env["OVERPULSE_SLOTS_JSON"] = str(slots_user_file)
    isolated_repo = backup_root / "repo-isolated"
    isolated_repo.mkdir(parents=True, exist_ok=True)
    env["OVERPULSE_REPO_ROOT"] = str(isolated_repo)
    env["OVERPULSE_RELEASE_OUT"] = str(backup_root / "releases")
    env["OVERPULSE_VERSION"] = "fixer"
    env.pop("AOSP_ROOT", None)
    proc = subprocess.run(
        ["bash", str(master)],
        env=env,
        cwd=str(repo_root),
        capture_output=True,
        text=True,
    )
    result = {"ran": True, "path": str(master), "returncode": proc.returncode}
    if proc.returncode != 0:
        result["stderr_tail"] = proc.stderr[-1200:]
    return result


def emit(result, findings, extra=None):
    payload = {
        "schema": "overpulse-theme-schema-fixer-v1",
        "mode": mode,
        "stage_root": str(stage_root),
        "config_dir": str(cfg_dir),
        "repo_root": str(repo_root),
        "workload_lock": str(lock_file),
        "workload_lock_active": lock_file.exists(),
        "result": result,
        "finding_count": len(findings),
        "findings": findings,
        "changed": changes,
        "removed": removed,
        "backup_dir": str(backup_root) if backup_root is not None and backup_root.exists() else None,
    }
    if extra:
        payload.update(extra)
    print(json.dumps(payload, indent=2))


if mode == "check":
    findings = run_all_checks()
    emit("PASS" if not findings else "FAIL", findings)
    sys.exit(0 if not findings else 1)

tool_findings = check_tools()
initial_findings = check_slots() + check_theme_configs() + check_secrets_and_checksums() + tool_findings
if backup_root is not None and not backup_root.exists():
    backup_root.mkdir(parents=True, exist_ok=True)

master_result = {"ran": False, "reason": "staged tools already satisfy guards"}
if tool_findings:
    backup_existing_targets()
    master_result = repair_tools_with_master()

apply_slots()
apply_theme_configs()
apply_secrets_and_checksums()
final_findings = run_all_checks()

extra = {
    "initial_finding_count": len(initial_findings),
    "initial_codes": sorted({item["code"] for item in initial_findings}),
    "master_repair": master_result,
}
emit("PASS" if not final_findings else "FAIL", final_findings, extra)
sys.exit(0 if not final_findings else 1)
PYFIX
