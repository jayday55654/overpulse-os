#!/usr/bin/env bash
# Overpulse OS PC compatibility master installer.
# Installs ~/bin/overpulse-pc-compat, audits existing PC compatibility
# references, merges defaults into ~/.config/overpulse/pc-compat.json, and
# stages the default manifest only if absent.
set -euo pipefail

HOME_DIR="${HOME:-/data/data/com.termux/files/home}"
CFG_DIR="${OVERPULSE_CFG_DIR:-$HOME_DIR/.config/overpulse}"
AICORE_DIR="${OVERPULSE_AICORE_DIR:-$HOME_DIR/.local/share/aicore}"
STATE_AICORE="${OVERPULSE_STATE_DIR:-$HOME_DIR/.local/state/aicore}"
STAGE_ETC="${OVERPULSE_STAGE_ETC:-$HOME_DIR/overpulse-os-stage/system/etc/overpulse}"
BACKUP_DIR="${OVERPULSE_BACKUP_DIR:-$HOME_DIR/.local/state/overpulse/pc-compat-backups}"
BIN_DIR="${OVERPULSE_BIN_DIR:-$HOME_DIR/bin}"
COMPAT_JSON="${OVERPULSE_PC_COMPAT_JSON:-$CFG_DIR/pc-compat.json}"
HANDOFF_BIN="$BIN_DIR/overpulse-game-handoff"

command -v python3 >/dev/null 2>&1 || {
  echo "python3 is required. Run: pkg install python" >&2
  exit 1
}

mkdir -p "$CFG_DIR" "$AICORE_DIR" "$STATE_AICORE" "$STAGE_ETC" "$BACKUP_DIR" "$BIN_DIR"

TS="$(date +%Y%m%d_%H%M%S)"
for f in "$COMPAT_JSON" "$CFG_DIR/keymap-cpugpu-hub.json" "$CFG_DIR/os_modes.json" "$HANDOFF_BIN" "$BIN_DIR/overpulse-pc-compat"; do
  if [ -f "$f" ]; then
    cp "$f" "$BACKUP_DIR/$(basename "$f").${TS}.bak"
  fi
done
if [ -f "$STAGE_ETC/pc-compat.json" ]; then
  cp "$STAGE_ETC/pc-compat.json" "$BACKUP_DIR/staged-pc-compat.json.${TS}.bak"
fi

# 1. Install PC compatibility audit + merge + safe launcher CLI
cat <<'PCCOMPAT_EOF' > "$BIN_DIR/overpulse-pc-compat"
#!/usr/bin/env bash
set -euo pipefail

CFG_DIR="${OVERPULSE_CFG_DIR:-$HOME/.config/overpulse}"
BIN_DIR="${OVERPULSE_BIN_DIR:-$HOME/bin}"
LOCK_FILE="${OVERPULSE_WORKLOAD_LOCK:-${OVERPULSE_STATE_DIR:-$HOME/.local/state/aicore}/active_workload}"
COMPAT_JSON="${OVERPULSE_PC_COMPAT_JSON:-$CFG_DIR/pc-compat.json}"

CMD="${1:-audit}"
ARG1="${2:-}"
ARG2="${3:-}"
shift $(( $# > 3 ? 3 : $# )) || true

python3 - "$CFG_DIR" "$BIN_DIR" "$LOCK_FILE" "$COMPAT_JSON" "$CMD" "$ARG1" "$ARG2" "$@" <<'PY'
import json, os, re, shutil, subprocess, sys, tempfile
from pathlib import Path

cfg_dir = Path(sys.argv[1])
bin_dir = Path(sys.argv[2])
lock_path = Path(sys.argv[3])
compat_path = Path(sys.argv[4])
cmd = sys.argv[5]
arg1 = sys.argv[6]
arg2 = sys.argv[7]
extra_args = sys.argv[8:]

def atomic_write(dest: Path, payload: dict) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=dest.parent, prefix=".tmp_", suffix=".json")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(payload, f, indent=2)
            f.write("\n")
        os.replace(tmp, dest)
    except Exception:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise

def scan_existing() -> dict:
    found = {"fex": [], "box64": [], "proton": [], "wine": [], "dinput": [], "files": []}
    pattern = re.compile(r"(fex|box64|proton|wine|dinput|game-handoff)", re.IGNORECASE)
    self_paths = {(bin_dir / "overpulse-pc-compat").resolve(), compat_path.resolve()}
    for root in (cfg_dir, bin_dir):
        if not root.exists():
            continue
        for p in sorted(root.rglob("*")):
            if not p.is_file() or p.name.endswith(".bak"):
                continue
            try:
                if p.resolve() in self_paths:
                    continue
                if p.stat().st_size > 512_000:
                    continue
                text = p.read_text(encoding="utf-8", errors="ignore")
            except OSError:
                continue
            hits = sorted({m.group(1).lower() for m in pattern.finditer(text)})
            if hits:
                found["files"].append({"path": str(p), "tags": hits})
                for h in hits:
                    key = "wine" if h == "game-handoff" else h
                    if key in found and str(p) not in found[key]:
                        found[key].append(str(p))
    return found

def detect_binaries() -> dict:
    names = ["FEXLoader", "fexbox64", "box64", "wine", "wine64", "proton"]
    return {name: shutil.which(name) for name in names}

def load_existing_compat() -> dict:
    if compat_path.exists():
        try:
            data = json.loads(compat_path.read_text(encoding="utf-8"))
            if isinstance(data, dict):
                return data
        except Exception:
            pass
    return {}

def normalize(existing: dict, scan: dict, bins: dict) -> dict:
    out = dict(existing)
    out["schema"] = "overpulse-pc-compat-v1"
    out.setdefault("hub_integration", "pc-game-hub")
    out.setdefault("workload_lock_file", str(lock_path))
    out.setdefault("pause_background_ai_on_launch", True)

    defaults = {
        "fex": {"enabled": True, "profile": "FEX-2612.1", "arm64ec_avx": True, "binary": bins.get("FEXLoader") or bins.get("fexbox64")},
        "box64": {"enabled": True, "profile": "v0.4.4-dynacache", "binary": bins.get("box64")},
        "proton": {"enabled": True, "preferred": ["proton10.0-x64-1", "proton9.0-x64-3"], "binary": bins.get("proton") or bins.get("wine64") or bins.get("wine")},
        "dinput": {"enabled": True, "mode": "auto", "override_dll": "dinput8"},
    }
    raw_layers = out.get("layers") if isinstance(out.get("layers"), dict) else {}
    layers = {}
    for name, default_layer in defaults.items():
        current = raw_layers.get(name)
        merged = dict(default_layer)
        if isinstance(current, dict):
            merged.update(current)
        layers[name] = merged
    for name, current in raw_layers.items():
        if name not in layers and isinstance(current, dict):
            layers[name] = current
    out["layers"] = layers

    # Preserve any pre-existing references found elsewhere in config/bin
    detected = out.get("detected_existing") if isinstance(out.get("detected_existing"), dict) else {}
    normalized_detected = {}
    for k in ("fex", "box64", "proton", "wine", "dinput"):
        prev = detected.get(k, [])
        if not isinstance(prev, list):
            prev = []
        refs = {str(item) for item in prev if isinstance(item, (str, int, float))}
        refs.update(scan.get(k, []))
        normalized_detected[k] = sorted(refs)
    out["detected_existing"] = normalized_detected
    out["detected_binaries"] = bins
    out["scanned_files"] = scan["files"]
    return out

scan = scan_existing()
bins = detect_binaries()
data = normalize(load_existing_compat(), scan, bins)

if not compat_path.exists():
    atomic_write(compat_path, data)

if cmd == "audit":
    atomic_write(compat_path, data)
    print(f"Manifest: {compat_path}")
    print(f"Workload lock: {lock_path} ({'BUSY' if lock_path.exists() else 'CLEAR'})")
    for k in ("fex", "box64", "proton", "dinput"):
        layer = data["layers"][k]
        refs = len(data["detected_existing"].get(k, []))
        print(f"  {k}: enabled={layer.get('enabled')} refs={refs} bin={layer.get('binary') or 'not-in-PATH'}")
    missing = [k for k, v in bins.items() if not v]
    if missing:
        print("  missing_in_PATH:", ", ".join(missing))
elif cmd == "json":
    data["workload_busy"] = lock_path.exists()
    print(json.dumps(data, indent=2))
elif cmd == "status":
    busy = "BUSY" if lock_path.exists() else "CLEAR"
    print(f"lock={busy} fex={data['layers']['fex']['enabled']} box64={data['layers']['box64']['enabled']} proton={data['layers']['proton']['enabled']}")
elif cmd == "set-runtime":
    if arg1 not in ("fex", "box64", "proton", "dinput") or not arg2:
        raise SystemExit("Usage: overpulse-pc-compat set-runtime <fex|box64|proton|dinput> <path-or-profile>")
    data["layers"][arg1]["binary"] = arg2
    atomic_write(compat_path, data)
    print(f"Updated {arg1}.binary -> {arg2}")
elif cmd == "launch":
    launch_cmd = [a for a in ([arg1, arg2] + extra_args) if a]
    if not launch_cmd:
        raise SystemExit("Usage: overpulse-pc-compat launch <command> [args...]")
    lock_path.parent.mkdir(parents=True, exist_ok=True)
    lock_token = f"pc-game-hub:{Path(launch_cmd[0]).name}:{os.getpid()}"
    wrote_lock = False
    if not lock_path.exists():
        lock_path.write_text(lock_token + "\n", encoding="utf-8")
        wrote_lock = True
    try:
        try:
            result = subprocess.run(launch_cmd)
        except FileNotFoundError:
            raise SystemExit(f"Command not found: {launch_cmd[0]}")
        except OSError as exc:
            raise SystemExit(f"Cannot launch {launch_cmd[0]}: {exc}")
        raise SystemExit(result.returncode)
    finally:
        if wrote_lock and lock_path.exists():
            try:
                if lock_path.read_text(encoding="utf-8", errors="replace").strip() == lock_token:
                    lock_path.unlink()
            except OSError:
                pass
else:
    raise SystemExit("Usage: overpulse-pc-compat audit|status|json|set-runtime <layer> <val>|launch <cmd...>")
PY
PCCOMPAT_EOF
chmod +x "$BIN_DIR/overpulse-pc-compat"
bash -n "$BIN_DIR/overpulse-pc-compat"

# 2. Run initial audit/merge and stage default only if absent
"$BIN_DIR/overpulse-pc-compat" audit
[ -f "$STAGE_ETC/pc-compat.json" ] || cp "$COMPAT_JSON" "$STAGE_ETC/pc-compat.json"

echo "PC compatibility master install complete."
