#!/usr/bin/env bash
# Overpulse OS Gaming AI HUD installer (Android + PC).
# Installs the overpulse-gaming-hud CLI, Ultron advisor/ask CLIs, default
# config, and overlay fragment into user space, backs up old files, and stages
# the bundle (including overpulse-first-boot) for AOSP.
# It never needs root and writes only under HOME (or the env overrides below).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOME_DIR="${HOME:-/data/data/com.termux/files/home}"
CFG_DIR="${OVERPULSE_CFG_DIR:-$HOME_DIR/.config/overpulse}"
STATE_AICORE="${OVERPULSE_STATE_DIR:-$HOME_DIR/.local/state/aicore}"
STAGE_DIR="${OVERPULSE_STAGE_DIR:-$HOME_DIR/overpulse-os-stage}"
STAGE_ETC="${OVERPULSE_STAGE_ETC:-$STAGE_DIR/system/etc/overpulse}"
STAGE_UI="${OVERPULSE_STAGE_UI:-$STAGE_ETC/ui}"
STAGE_BIN="${OVERPULSE_STAGE_BIN:-$STAGE_DIR/system/bin}"
BIN_DIR="${OVERPULSE_BIN_DIR:-$HOME_DIR/bin}"
TS="$(date +%Y%m%d_%H%M%S)"
BACKUP_DIR="${OVERPULSE_BACKUP_DIR:-$HOME_DIR/.local/state/overpulse/gaming-hud-backups/$TS}"
if [ -e "$BACKUP_DIR" ]; then
  BACKUP_DIR="${BACKUP_DIR}_$$"
fi

SRC_CLI="$HERE/bin/overpulse-gaming-hud"
SRC_CFG="$HERE/config/overpulse/gaming-hud.json"
SRC_UI="$HERE/hub-ui/gaming-hud-overlay.html"
SRC_ADVISOR="$HERE/bin/overpulse-ultron-advisor"
SRC_ASK="$HERE/bin/overpulse-ultron-ask"
SRC_AUDIT="$HERE/bin/overpulse-ultron-audit"
SRC_OPTIMIZE="$HERE/bin/overpulse-optimize"
SRC_PACK="$HERE/bin/overpulse-pack-release"
SRC_FIRST_BOOT="$HERE/bin/overpulse-first-boot"

usage() {
  cat <<'EOF'
Usage: bash overpulse-gaming-hud-master.sh

Installs the Overpulse Gaming AI HUD without root:
  ~/bin/overpulse-gaming-hud
  ~/bin/overpulse-ultron-advisor
  ~/bin/overpulse-ultron-ask
  ~/bin/overpulse-ultron-audit
  ~/bin/overpulse-optimize
  ~/bin/overpulse-pack-release
  ~/.config/overpulse/gaming-hud.json
  ~/.config/overpulse/gaming-hud-overlay.html
  ~/overpulse-os-stage/system/bin/overpulse-gaming-hud
  ~/overpulse-os-stage/system/bin/overpulse-ultron-advisor
  ~/overpulse-os-stage/system/bin/overpulse-ultron-ask
  ~/overpulse-os-stage/system/bin/overpulse-ultron-audit
  ~/overpulse-os-stage/system/bin/overpulse-optimize
  ~/overpulse-os-stage/system/bin/overpulse-pack-release
  ~/overpulse-os-stage/system/bin/overpulse-first-boot
  ~/overpulse-os-stage/system/etc/overpulse/gaming-hud.json
  ~/overpulse-os-stage/system/etc/overpulse/ui/gaming-hud-overlay.html

Old files are backed up under
~/\.local/state/overpulse/gaming-hud-backups/<timestamp>.
Existing user config, existing staged edits, and foreign workload locks are kept.

CLI commands:
  overpulse-gaming-hud status
  overpulse-gaming-hud json
  overpulse-gaming-hud set <key> <value>

Env overrides: OVERPULSE_CFG_DIR, OVERPULSE_STATE_DIR, OVERPULSE_STAGE_DIR,
OVERPULSE_BIN_DIR, OVERPULSE_BACKUP_DIR.

Options:
  -h, --help   Show this help and exit without writing files.
EOF
}

case "${1:-}" in
  -h|--help|help)
    usage
    exit 0
    ;;
esac

command -v python3 >/dev/null 2>&1 || {
  echo "python3 is required. Run: pkg install python" >&2
  exit 1
}

for src in "$SRC_CLI" "$SRC_CFG" "$SRC_UI" "$SRC_ADVISOR" "$SRC_ASK" "$SRC_AUDIT" \
  "$SRC_OPTIMIZE" "$SRC_PACK" "$SRC_FIRST_BOOT"; do
  if [ ! -s "$src" ]; then
    echo "Missing repo file: $src" >&2
    echo "Run this installer from the overpulse-src folder." >&2
    exit 1
  fi
done
python3 - "$SRC_CFG" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
if data.get("schema") != "overpulse-gaming-hud-v2":
    raise SystemExit("gaming-hud.json has an unknown schema")
PY

mkdir -p "$CFG_DIR" "$STATE_AICORE" "$STAGE_ETC" "$STAGE_UI" "$STAGE_BIN" "$BIN_DIR" "$BACKUP_DIR"

# 1. Backup existing user and staged files before touching anything.
for f in \
  "$CFG_DIR/gaming-hud.json" \
  "$CFG_DIR/gaming-hud-overlay.html" \
  "$BIN_DIR/overpulse-gaming-hud" \
  "$BIN_DIR/overpulse-ultron-advisor" \
  "$BIN_DIR/overpulse-ultron-ask" \
  "$BIN_DIR/overpulse-ultron-audit" \
  "$BIN_DIR/overpulse-optimize" \
  "$BIN_DIR/overpulse-pack-release"; do
  [ -f "$f" ] && cp "$f" "$BACKUP_DIR/$(basename "$f").bak"
done
for f in \
  "$STAGE_BIN/overpulse-gaming-hud" \
  "$STAGE_BIN/overpulse-ultron-advisor" \
  "$STAGE_BIN/overpulse-ultron-ask" \
  "$STAGE_BIN/overpulse-ultron-audit" \
  "$STAGE_BIN/overpulse-optimize" \
  "$STAGE_BIN/overpulse-pack-release" \
  "$STAGE_BIN/overpulse-first-boot" \
  "$STAGE_ETC/gaming-hud.json" \
  "$STAGE_UI/gaming-hud-overlay.html"; do
  [ -f "$f" ] && cp "$f" "$BACKUP_DIR/staged-$(basename "$f").bak"
done

# 2. Install CLI, config, and frosted-glass overlay fragment. Keep existing
# user config so custom HUD settings survive a reinstall.
cp "$SRC_CLI" "$BIN_DIR/overpulse-gaming-hud"
chmod 755 "$BIN_DIR/overpulse-gaming-hud"
cp "$SRC_ADVISOR" "$BIN_DIR/overpulse-ultron-advisor"
cp "$SRC_ASK" "$BIN_DIR/overpulse-ultron-ask"
cp "$SRC_AUDIT" "$BIN_DIR/overpulse-ultron-audit"
cp "$SRC_OPTIMIZE" "$BIN_DIR/overpulse-optimize"
cp "$SRC_PACK" "$BIN_DIR/overpulse-pack-release"
chmod 755 "$BIN_DIR/overpulse-ultron-advisor" "$BIN_DIR/overpulse-ultron-ask" \
  "$BIN_DIR/overpulse-ultron-audit" "$BIN_DIR/overpulse-optimize" \
  "$BIN_DIR/overpulse-pack-release"
if [ ! -f "$CFG_DIR/gaming-hud.json" ]; then
  cp "$SRC_CFG" "$CFG_DIR/gaming-hud.json"
fi
cp "$SRC_UI" "$CFG_DIR/gaming-hud-overlay.html"
chmod 644 "$CFG_DIR/gaming-hud.json" "$CFG_DIR/gaming-hud-overlay.html"

# 3. Seed the CLI state (fills new fields and detects the platform safely).
"$BIN_DIR/overpulse-gaming-hud" status >/dev/null
"$BIN_DIR/overpulse-gaming-hud" json | python3 -c 'import json, sys; d = json.load(sys.stdin); assert d["schema"] == "overpulse-gaming-hud-v2"'

# 4. Stage for the AOSP bundle. Never overwrite existing staged edits.
cp "$BIN_DIR/overpulse-gaming-hud" "$STAGE_BIN/overpulse-gaming-hud"
cp "$BIN_DIR/overpulse-ultron-advisor" "$STAGE_BIN/overpulse-ultron-advisor"
cp "$BIN_DIR/overpulse-ultron-ask" "$STAGE_BIN/overpulse-ultron-ask"
cp "$BIN_DIR/overpulse-ultron-audit" "$STAGE_BIN/overpulse-ultron-audit"
cp "$BIN_DIR/overpulse-optimize" "$STAGE_BIN/overpulse-optimize"
cp "$BIN_DIR/overpulse-pack-release" "$STAGE_BIN/overpulse-pack-release"
cp "$SRC_FIRST_BOOT" "$STAGE_BIN/overpulse-first-boot"
chmod 755 "$STAGE_BIN/overpulse-gaming-hud" "$STAGE_BIN/overpulse-ultron-advisor" \
  "$STAGE_BIN/overpulse-ultron-ask" "$STAGE_BIN/overpulse-ultron-audit" \
  "$STAGE_BIN/overpulse-optimize" "$STAGE_BIN/overpulse-pack-release" \
  "$STAGE_BIN/overpulse-first-boot"
if [ ! -f "$STAGE_ETC/gaming-hud.json" ]; then
  cp "$CFG_DIR/gaming-hud.json" "$STAGE_ETC/gaming-hud.json"
fi
if [ ! -f "$STAGE_UI/gaming-hud-overlay.html" ]; then
  cp "$CFG_DIR/gaming-hud-overlay.html" "$STAGE_UI/gaming-hud-overlay.html"
fi
chmod 644 "$STAGE_ETC/gaming-hud.json" "$STAGE_UI/gaming-hud-overlay.html"

# 5. Validate installed and staged files.
bash -n "$BIN_DIR/overpulse-gaming-hud"
bash -n "$BIN_DIR/overpulse-ultron-advisor"
bash -n "$BIN_DIR/overpulse-ultron-ask"
bash -n "$BIN_DIR/overpulse-ultron-audit"
bash -n "$BIN_DIR/overpulse-optimize"
bash -n "$BIN_DIR/overpulse-pack-release"
bash -n "$STAGE_BIN/overpulse-gaming-hud"
bash -n "$STAGE_BIN/overpulse-ultron-advisor"
bash -n "$STAGE_BIN/overpulse-ultron-ask"
bash -n "$STAGE_BIN/overpulse-ultron-audit"
bash -n "$STAGE_BIN/overpulse-optimize"
bash -n "$STAGE_BIN/overpulse-pack-release"
bash -n "$STAGE_BIN/overpulse-first-boot"
cmp -s "$SRC_UI" "$CFG_DIR/gaming-hud-overlay.html" || {
  echo "Overlay copy failed: $CFG_DIR/gaming-hud-overlay.html" >&2
  exit 1
}

echo "Gaming AI HUD installed."
echo "CLI: $BIN_DIR/overpulse-gaming-hud"
echo "Advisor: $BIN_DIR/overpulse-ultron-advisor"
echo "Ask: $BIN_DIR/overpulse-ultron-ask"
echo "Audit: $BIN_DIR/overpulse-ultron-audit"
echo "Optimize: $BIN_DIR/overpulse-optimize"
echo "Pack: $BIN_DIR/overpulse-pack-release"
echo "Config: $CFG_DIR/gaming-hud.json"
echo "Overlay: $CFG_DIR/gaming-hud-overlay.html"
echo "Stage: $STAGE_DIR"
echo "Backups: $BACKUP_DIR"
