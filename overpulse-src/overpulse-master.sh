#!/usr/bin/env bash
# ==============================================================================
# OverPulse OS Master Orchestrator, Auditor, Optimizer & Release Packer
# Modes: --all (default) | --stage-only | --audit | --optimize | --unify-pc | --pack
# ==============================================================================
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
USER_HOME="${HOME:-/data/local/tmp}"
STAGE_DIR="${OVERPULSE_STAGE_ROOT:-$USER_HOME/overpulse-os-stage}"
STAGE_BIN="$STAGE_DIR/system/bin"
STAGE_ETC="$STAGE_DIR/system/etc/overpulse"
STAGE_UI="$STAGE_ETC/ui"
BIN_DIR="${OVERPULSE_BIN_DIR:-$USER_HOME/bin}"
CFG_DIR="${OVERPULSE_CFG_DIR:-$USER_HOME/.config/overpulse}"
STATE_DIR="$USER_HOME/.local/state/overpulse"
OUT_DIR="${OVERPULSE_RELEASE_OUT:-$USER_HOME/overpulse-releases}"
BACKUP_ROOT="$STATE_DIR/master-backups"
TS="$(date +%Y%m%d_%H%M%S)"
if [ -e "$BACKUP_ROOT/$TS" ]; then
  TS="${TS}_$$"
fi
ACTION="all"
VERSION=""

CORE_TOOLS=(
  overpulse-ultron-audit
  overpulse-optimize
  overpulse-pack-release
  overpulse-gaming-hud
  overpulse-ultron-advisor
  overpulse-ultron-ask
  overpulse-mood-drawer
  overpulse-nav-circle
  overpulse-ultron
)

usage() {
  cat <<'EOF'
Usage: bash overpulse-master.sh [--all | --stage-only | --audit | --optimize | --unify-pc | --pack] [--version <tag>]

Modes:
  --all         Stage tools, unify PC compatibility, audit, optimize, and pack (default).
  --stage-only  Stage core tools into ~/overpulse-os-stage and mirror them to ~/bin.
  --audit       Run overpulse-ultron-audit and save ~/.local/state/overpulse/ultron-audit.json.
  --optimize    Run one overpulse-optimize cycle.
  --unify-pc    Run overpulse-pc-compat-master.sh and stage the PC compat CLI/config.
  --pack        Pack the stage tree with overpulse-pack-release.
  --version <tag>  Archive version tag (default: bundle).
  -h, --help    Show this help and exit without writing files.

Env overrides: OVERPULSE_STAGE_ROOT, OVERPULSE_BIN_DIR, OVERPULSE_CFG_DIR,
OVERPULSE_RELEASE_OUT.
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --all) ACTION="all"; shift ;;
    --stage-only|--stage) ACTION="stage"; shift ;;
    --audit) ACTION="audit"; shift ;;
    --optimize) ACTION="optimize"; shift ;;
    --unify-pc) ACTION="unify-pc"; shift ;;
    --pack) ACTION="pack"; shift ;;
    --version)
      [ "$#" -ge 2 ] || { echo "Error: --version requires <tag>" >&2; exit 2; }
      VERSION="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown flag: $1" >&2; exit 2 ;;
  esac
done

resolve_tool() {
  local name="$1" cand
  for cand in "$BIN_DIR/$name" "$STAGE_BIN/$name" "$HERE/bin/$name"; do
    if [ -x "$cand" ]; then
      printf '%s\n' "$cand"
      return 0
    fi
  done
  return 1
}

stage_tools() {
  local src name f
  for name in "${CORE_TOOLS[@]}"; do
    src="$HERE/bin/$name"
    [ -s "$src" ] || { echo "Missing repo file: $src" >&2; exit 1; }
    bash -n "$src" || { echo "Syntax error in $src" >&2; exit 1; }
  done
  local fb_src="$HERE/bin/overpulse-first-boot"
  [ -s "$fb_src" ] || { echo "Missing repo file: $fb_src" >&2; exit 1; }
  bash -n "$fb_src"

  local backup_dir="$BACKUP_ROOT/$TS"
  mkdir -p "$STAGE_BIN" "$BIN_DIR" "$CFG_DIR" "$STATE_DIR" "$OUT_DIR" \
    "$STAGE_ETC/aicore" "$STAGE_UI" "$backup_dir"

  for name in "${CORE_TOOLS[@]}"; do
    if [ -f "$STAGE_BIN/$name" ]; then
      cp "$STAGE_BIN/$name" "$backup_dir/stage-$name.bak"
    fi
    if [ -f "$BIN_DIR/$name" ]; then
      cp "$BIN_DIR/$name" "$backup_dir/bin-$name.bak"
    fi
  done
  if [ -f "$STAGE_BIN/overpulse-first-boot" ]; then
    cp "$STAGE_BIN/overpulse-first-boot" "$backup_dir/stage-overpulse-first-boot.bak"
  fi

  for name in "${CORE_TOOLS[@]}"; do
    src="$HERE/bin/$name"
    cp "$src" "$STAGE_BIN/$name"
    chmod 0755 "$STAGE_BIN/$name"
    cp "$src" "$BIN_DIR/$name"
    chmod 0755 "$BIN_DIR/$name"
    bash -n "$STAGE_BIN/$name"
    bash -n "$BIN_DIR/$name"
  done
  cp "$fb_src" "$STAGE_BIN/overpulse-first-boot"
  chmod 0755 "$STAGE_BIN/overpulse-first-boot"
  bash -n "$STAGE_BIN/overpulse-first-boot"

  # Preserve generated PC compat and AI route CLIs when they already exist.
  for name in overpulse-pc-compat overpulse-ai-route; do
    if [ -x "$BIN_DIR/$name" ]; then
      cp "$BIN_DIR/$name" "$STAGE_BIN/$name"
      chmod 0755 "$STAGE_BIN/$name"
      bash -n "$STAGE_BIN/$name"
    elif [ -x "$STAGE_BIN/$name" ]; then
      cp "$STAGE_BIN/$name" "$BIN_DIR/$name"
      chmod 0755 "$BIN_DIR/$name"
    fi
  done

  # Seed missing core configs, UI fragments, and AI slots. Never overwrite.
  for cfg in mood-lockscreen.json nav-circle.json command-center.json gaming-hud.json desktop.json first-boot.json; do
    src="$HERE/config/overpulse/$cfg"
    [ -f "$src" ] || continue
    [ -f "$CFG_DIR/$cfg" ] || cp "$src" "$CFG_DIR/$cfg"
    [ -f "$STAGE_ETC/$cfg" ] || cp "$src" "$STAGE_ETC/$cfg"
  done
  for ui in lockscreen-mood-drawer.html nav-circle-overlay.html gaming-hud-overlay.html; do
    src="$HERE/hub-ui/$ui"
    [ -f "$src" ] || continue
    [ -f "$CFG_DIR/$ui" ] || cp "$src" "$CFG_DIR/$ui"
    [ -f "$STAGE_UI/$ui" ] || cp "$src" "$STAGE_UI/$ui"
  done
  if [ -f "$HERE/config/overpulse/ai-slots.json" ]; then
    mkdir -p "$USER_HOME/.local/share/aicore"
    if [ ! -f "$USER_HOME/.local/share/aicore/slots.json" ]; then
      cp "$HERE/config/overpulse/ai-slots.json" "$USER_HOME/.local/share/aicore/slots.json"
    fi
    [ -f "$STAGE_ETC/aicore/slots.json" ] || \
      cp "$HERE/config/overpulse/ai-slots.json" "$STAGE_ETC/aicore/slots.json"
  fi

  echo "Staged ${#CORE_TOOLS[@]} core tools and first-boot seeder in $STAGE_DIR"
  echo "Mirrored CLI tools to $BIN_DIR"
  echo "Backups: $backup_dir"
}

run_audit() {
  local tool
  tool="$(resolve_tool overpulse-ultron-audit)" || {
    echo "Missing overpulse-ultron-audit. Run --stage-only first." >&2
    exit 1
  }
  mkdir -p "$STATE_DIR"
  local out="$STATE_DIR/.ultron-audit.json.tmp.$$"
  local rc=0
  set +e
  HOME="$USER_HOME" OVERPULSE_STAGE_ROOT="$STAGE_DIR" "$tool" > "$out"
  rc=$?
  set -e
  cat "$out"
  if [ "$rc" -eq 0 ]; then
    mv -f "$out" "$STATE_DIR/ultron-audit.json"
  else
    rm -f "$out"
  fi
  return "$rc"
}

run_optimize() {
  local tool
  tool="$(resolve_tool overpulse-optimize)" || {
    echo "Missing overpulse-optimize. Run --stage-only first." >&2
    exit 1
  }
  HOME="$USER_HOME" OVERPULSE_STAGE_ROOT="$STAGE_DIR" "$tool" --once
}

run_unify_pc() {
  local pc_master="$HERE/overpulse-pc-compat-master.sh"
  [ -s "$pc_master" ] || { echo "Missing repo file: $pc_master" >&2; exit 1; }
  mkdir -p "$STATE_DIR" "$STAGE_ETC" "$CFG_DIR" "$BIN_DIR"
  HOME="$USER_HOME" \
    OVERPULSE_CFG_DIR="$CFG_DIR" \
    OVERPULSE_BIN_DIR="$BIN_DIR" \
    OVERPULSE_STAGE_ETC="$STAGE_ETC" \
    OVERPULSE_STATE_DIR="$USER_HOME/.local/state/aicore" \
    OVERPULSE_AICORE_DIR="$USER_HOME/.local/share/aicore" \
    OVERPULSE_BACKUP_DIR="$STATE_DIR/pc-compat-backups" \
    bash "$pc_master"
  if [ -x "$BIN_DIR/overpulse-pc-compat" ]; then
    cp "$BIN_DIR/overpulse-pc-compat" "$STAGE_BIN/overpulse-pc-compat"
    chmod 0755 "$STAGE_BIN/overpulse-pc-compat"
    bash -n "$STAGE_BIN/overpulse-pc-compat"
  fi
}

run_pack() {
  local tool
  tool="$(resolve_tool overpulse-pack-release)" || {
    echo "Missing overpulse-pack-release. Run --stage-only first." >&2
    exit 1
  }
  if [ -n "$VERSION" ]; then
    HOME="$USER_HOME" OVERPULSE_STAGE_ROOT="$STAGE_DIR" \
      OVERPULSE_RELEASE_OUT="$OUT_DIR" "$tool" "$VERSION"
  else
    HOME="$USER_HOME" OVERPULSE_STAGE_ROOT="$STAGE_DIR" \
      OVERPULSE_RELEASE_OUT="$OUT_DIR" "$tool"
  fi
}

case "$ACTION" in
  stage) stage_tools ;;
  audit) run_audit ;;
  optimize) run_optimize ;;
  unify-pc) run_unify_pc ;;
  pack) run_pack ;;
  all)
    stage_tools
    run_unify_pc
    run_audit
    run_optimize
    run_pack
    ;;
esac
