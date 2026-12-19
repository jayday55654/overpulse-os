#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# OverPulse OS - Final Unified Master Script (Fix + Stage + Audit + Smoke + Pack)
# Usage:
#   ./overpulse-master-all.sh              # Apply all fixes, verify, smoke test, pack
#   ./overpulse-master-all.sh --check-only # Read-only audit + syntax/checksum check
#   ./overpulse-master-all.sh --help       # Print usage & exit 0
# ==============================================================================

CHECK_ONLY=0
case "${1:-}" in
  --help|-h)
    cat <<'USAGE_EOF'
Usage: overpulse-master-all.sh [--check-only|--help]

  (no option)   Apply all fixes through overpulse-agent-master.sh, verify,
                smoke test the staged CLIs, and pack a release.
  --check-only  Read-only syntax, checksum, and gate audit. Prints GATE_PASS
                only when every required file, binary, secret, and slot passes.
  -h, --help    Show this help and exit 0.
USAGE_EOF
    exit 0
    ;;
  --check-only) CHECK_ONLY=1 ;;
  "") CHECK_ONLY=0 ;;
  *)
    echo "Usage: $0 [--check-only|--help]" >&2
    exit 2
    ;;
esac

USER_HOME="${HOME:-/data/local/tmp}"
REPO_ROOT="${OVERPULSE_REPO_ROOT:-$(pwd)}"
STAGE_ROOT="${OVERPULSE_STAGE_ROOT:-$USER_HOME/overpulse-os-stage}"
BIN_DIR="${OVERPULSE_BIN_DIR:-$USER_HOME/bin}"
CFG_DIR="${OVERPULSE_CFG_DIR:-$USER_HOME/.config/overpulse}"
STATE_DIR="${OVERPULSE_STATE_DIR:-$USER_HOME/.local/state/overpulse}"
LOCK_FILE="${OVERPULSE_WORKLOAD_LOCK:-$USER_HOME/.local/state/aicore/active_workload}"
SLOTS_USER_FILE="${OVERPULSE_SLOTS_JSON:-$USER_HOME/.local/share/aicore/slots.json}"
OUT_DIR="${OVERPULSE_RELEASE_OUT:-$USER_HOME/overpulse-releases}"
VERSION="${OVERPULSE_VERSION:-1.0}"
AGENT_SCRIPT="${OVERPULSE_AGENT_SCRIPT:-$REPO_ROOT/overpulse-agent-master.sh}"

STAGE_BIN="$STAGE_ROOT/system/bin"
TMP_DIR=""

cleanup_temps() {
  local rc="${1:-0}"
  trap - EXIT INT TERM
  [ -n "$TMP_DIR" ] && [ -e "$TMP_DIR" ] && rm -rf "$TMP_DIR"
  if [ "$rc" -ne 0 ] && [ "$CHECK_ONLY" -eq 0 ]; then
    echo "[ERROR] overpulse-master-all exit=$rc" >&2
  fi
  exit "$rc"
}
trap 'rc=$?; cleanup_temps "$rc"' EXIT
trap 'cleanup_temps 130' INT
trap 'cleanup_temps 143' TERM

check_bash_syntax() {
  local file="$1"
  if head -n 1 "$file" 2>/dev/null | grep -qE '^#!.*\b(ba)?sh\b'; then
    bash -n "$file"
  fi
}

run_gate_audit() {
  python3 - "$STAGE_ROOT" "$CFG_DIR" "$SLOTS_USER_FILE" "$LOCK_FILE" <<'PY'
import json, os, re, sys, urllib.request
from pathlib import Path

stage, cfg, slots_user, lock = map(Path, sys.argv[1:5])
req_files = [
    stage / "system/etc/overpulse/desktop/dex-parity.json",
    stage / "system/etc/overpulse/desktop/desktop-theme.json",
    stage / "system/etc/overpulse/desktop/zorin-layout.json",
    stage / "system/etc/overpulse/aicore/slots.json",
    stage / "system/etc/overpulse/ai-slots.json",
    stage / "system/etc/overpulse/linux/addons/filee/manifest.json",
    stage / "SHA256SUMS",
]
req_bins = [
    "overpulse-desktop-mode", "overpulse-ai-route", "overpulse-ai-slot",
    "overpulse-pc-compat", "overpulse-convert", "overpulse-ultron-audit",
    "overpulse-optimize", "overpulse-first-boot", "overpulse-pack-release",
]
missing_files = [str(p) for p in req_files if not p.exists()]
missing_bins = [b for b in req_bins if not os.access(stage / "system/bin" / b, os.X_OK)]

secrets_ok, secret_notes = True, []
for name in ("cloud-keys.env", "play-certification.json"):
    p = cfg / name
    if p.exists() and (p.stat().st_mode & 0o777) != 0o600:
        secrets_ok = False
        secret_notes.append(f"{name}:mode={oct(p.stat().st_mode & 0o777)}")
    if (stage / "system/etc/overpulse" / name).exists():
        secrets_ok = False
        secret_notes.append(f"{name}:staged")

sums = stage / "SHA256SUMS"
if sums.exists():
    txt = sums.read_text("utf-8", "replace")
    if "cloud-keys.env" in txt or "play-certification.json" in txt:
        secrets_ok = False
        secret_notes.append("SHA256SUMS:contains_secret")

quoted_env = []
env_file = cfg / "cloud-keys.env"
if env_file.exists():
    for i, raw in enumerate(env_file.read_text("utf-8", "replace").splitlines(), 1):
        s = raw.strip()
        if s and not s.startswith("#") and "=" in s:
            k, v = s.split("=", 1)
            if re.match(r'^["\'].*["\']$', v.strip()):
                quoted_env.append({"line": i, "key": k.strip()})

slots_ok, chain = False, []
if slots_user.exists():
    try:
        d = json.loads(slots_user.read_text("utf-8"))
    except Exception:
        d = {}
    if isinstance(d, dict):
        chain = d.get("failover_chain") or []
        slots = d.get("slots") or {}
        bad = [
            k for k, v in slots.items()
            if not isinstance(v, dict) or not v.get("endpoint")
            or any(x in str(v.get("endpoint")) for x in ("example.com", "placeholder", "TODO", "localhost:0"))
        ]
        slots_ok = bool(chain) and not bad

for var in ("NO_PROXY", "no_proxy"):
    parts = [p.strip() for p in os.environ.get(var, "").split(",") if p.strip()]
    for host in "127.0.0.1,localhost".split(","):
        if host not in parts:
            parts.append(host)
    os.environ[var] = ",".join(parts)
ultron = "unreachable"
ultron_endpoint = None
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
for port in (8080, 8081):
    for path in ("/v1/models", "/health"):
        url = f"http://127.0.0.1:{port}{path}"
        try:
            with opener.open(url, timeout=1.5) as r:
                ultron = f"http_{r.status}"
                ultron_endpoint = f"http_{port}"
                break
        except Exception:
            pass
    if ultron != "unreachable":
        break

report = {
    "missing_files": missing_files,
    "missing_bins": missing_bins,
    "secrets_ok": secrets_ok,
    "secret_notes": secret_notes,
    "quoted_env_warnings": quoted_env,
    "slots_ok": slots_ok,
    "failover_chain": chain,
    "workload_lock_active": lock.exists(),
    "ultron_8081": ultron,
    "ultron_health": ultron_endpoint or "unreachable",
}
print(json.dumps(report, indent=2))
if missing_files or missing_bins or not secrets_ok or not slots_ok:
    sys.exit(1)
PY
}

if [ "$CHECK_ONLY" -eq 1 ]; then
  for f in "$STAGE_BIN"/overpulse-*; do
    [ -f "$f" ] && check_bash_syntax "$f"
  done
  [ -f "$STAGE_ROOT/SHA256SUMS" ] && (cd "$STAGE_ROOT" && sha256sum -c SHA256SUMS >/dev/null)
  run_gate_audit
  echo "GATE_PASS"
  exit 0
fi

# Apply mode delegates to the fixed agent master script (backups, secret modes,
# user-first slot merge, safe packer, synced Hub UI polish, AOSP wiring).
[ -f "$AGENT_SCRIPT" ] || { echo "Missing agent master script: $AGENT_SCRIPT" >&2; exit 1; }
bash "$AGENT_SCRIPT"

# Smoke test the staged CLIs in an isolated HOME/state/lock tree so real user
# state and an active workload lock are never touched.
TMP_DIR="$(mktemp -d)"
SMOKE_HOME="$TMP_DIR/home"
SMOKE_STATE="$TMP_DIR/state"
SMOKE_LOCK="$TMP_DIR/run/active_workload"
mkdir -p "$SMOKE_HOME" "$SMOKE_STATE" "$(dirname "$SMOKE_LOCK")"
SMOKE_ENV=(env HOME="$SMOKE_HOME" OVERPULSE_WORKLOAD_LOCK="$SMOKE_LOCK" \
  OVERPULSE_STATE_DIR="$SMOKE_STATE" OVERPULSE_STAGE_ROOT="$STAGE_ROOT" \
  OVERPULSE_SLOTS_JSON="$SLOTS_USER_FILE" OVERPULSE_CFG_DIR="$CFG_DIR")

"${SMOKE_ENV[@]}" "$BIN_DIR/overpulse-desktop-mode" dock-connect | grep -q '"mode":"desktop"'
"${SMOKE_ENV[@]}" "$BIN_DIR/overpulse-desktop-mode" dock-disconnect | grep -q '"mode":"phone"'
"${SMOKE_ENV[@]}" "$BIN_DIR/overpulse-pc-compat" status >/dev/null
"${SMOKE_ENV[@]}" "$BIN_DIR/overpulse-ai-route" chain >/dev/null

touch "$SMOKE_LOCK"
"${SMOKE_ENV[@]}" "$BIN_DIR/overpulse-ai-route" ask "ping" | grep -q 'deferred'
"${SMOKE_ENV[@]}" "$BIN_DIR/overpulse-optimize" | grep -q 'deferred'
rm -f "$SMOKE_LOCK"

run_gate_audit
echo "MASTER_OK"
