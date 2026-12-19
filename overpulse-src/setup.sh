#!/usr/bin/env bash
# Overpulse OS v2.5 — Readable, Error-Safe User-Space Runtime Setup
# Runs strictly in $HOME / $PREFIX: no root, no sudo, no system partition changes.
# Installs the canonical worker and startup scripts in ~/overpulse-worker, adds the
# user-space command router at ~/bin/overpulse, registers the Termux:Boot hook,
# adds Termux:Widget shortcuts, prepares ~/.config/overpulse/deepseek.env (mode 600),
# and starts the detached "bgworker" tmux session.
set -Eeuo pipefail
umask 022

log() { printf '[overpulse] %s\n' "$*"; }
fail() { printf '[overpulse] ERROR: %s\n' "$*" >&2; exit 1; }
on_err() { printf '[overpulse] ERROR: command failed at line %s: %s\n' "$LINENO" "$BASH_COMMAND" >&2; }
trap on_err ERR

[ -n "${HOME:-}" ] && [ -d "$HOME" ] || fail "HOME is missing or not a directory"

# Canonical user-space paths. Do not override these: the boot hook, shortcuts,
# command router, and guard files use the same fixed paths.
OVERPULSE_DIR="$HOME/overpulse-worker"
BIN_DIR="$HOME/bin"
STATE_DIR="$HOME/.local/state/overpulse"
AICORE_DIR="$HOME/.local/state/aicore"
AI_DATA_DIR="$HOME/.local/share/aicore"
CONFIG_DIR="$HOME/.config/overpulse"
ENV_FILE="$CONFIG_DIR/deepseek.env"
BOOT_DIR="$HOME/.termux/boot"
SHORTCUT_DIR="$HOME/.shortcuts"
LOG_FILE="$HOME/bgworker.log"
PROMPT_FLAG="$STATE_DIR/worker_prompted"

IS_TERMUX=0
if [ -n "${TERMUX_VERSION:-}" ] || [ -d /data/data/com.termux ] || [ -d "$HOME/.termux" ]; then
  IS_TERMUX=1
fi

ensure_dirs() {
  mkdir -p "$OVERPULSE_DIR" "$HOME/overpulse-check" "$BIN_DIR" "$STATE_DIR" \
    "$AICORE_DIR" "$AI_DATA_DIR" "$CONFIG_DIR" \
    || fail "cannot create user-space folders under $HOME"
  if [ "$IS_TERMUX" = 1 ]; then
    mkdir -p "$BOOT_DIR" "$SHORTCUT_DIR" || fail "cannot create Termux user-space folders under $HOME"
  fi
}

ensure_tmux() {
  command -v bash >/dev/null 2>&1 || fail "bash is required"
  if command -v tmux >/dev/null 2>&1; then
    return 0
  fi
  if command -v pkg >/dev/null 2>&1; then
    log "installing tmux with pkg"
    pkg install -y tmux || fail "pkg could not install tmux"
  else
    fail "tmux is not installed. Install tmux, then run this setup again."
  fi
  command -v tmux >/dev/null 2>&1 || fail "tmux is still not available"
}

ensure_credentials() {
  if [ ! -f "$ENV_FILE" ]; then
    ( umask 077; printf '# Overpulse local credentials. Keep this file private (mode 600).\n# DEEPSEEK_API_KEY=\n' > "$ENV_FILE" ) \
      || fail "cannot create $ENV_FILE"
  fi
  chmod 600 "$ENV_FILE" || fail "cannot set mode 600 on $ENV_FILE"
}

write_bgworker() {
  # Guarded background worker: canonical paths and guard files:
  #   $HOME/overpulse-check/overpulse.lock and ~/.local/state/aicore/active_workload
cat > "$OVERPULSE_DIR/bgworker.sh" <<'__OP_BGWORKER__'
#!/usr/bin/env bash
# Termux Always-On Background Worker for Overpulse OS / AICore (v2.4.0-android)
# User-space only: uses tmux + termux-wake-lock + lock guard + capped log.
# Zero root, zero main-OS modification, backs off during active AI/NPU/game workloads.

set -u

SESSION_NAME="${1:-bgworker}"
TARGET_CMD="${2:-}"
BASE_DIR="$HOME/overpulse-check"
LOCK_FILE="$BASE_DIR/overpulse.lock"
BUSY_FLAG="$HOME/.local/state/aicore/active_workload"
LOG_FILE="$HOME/bgworker.log"

mkdir -p "$BASE_DIR" "$(dirname "$BUSY_FLAG")"

# 1. Ensure tmux is installed (Termux)
if ! command -v tmux >/dev/null 2>&1; then
  if command -v pkg >/dev/null 2>&1; then
    pkg install tmux -y
  else
    echo "tmux not found and pkg is unavailable. Install tmux manually." >&2
    exit 1
  fi
fi

# 2. Acquire wake-lock if termux-api is present
if command -v termux-wake-lock >/dev/null 2>&1; then
  termux-wake-lock
fi

# 3. Default guarded worker loop if no custom command is passed
if [ -z "$TARGET_CMD" ]; then
  WORKER_CMD="while true; do
    if [ -f '$LOCK_FILE' ] || [ -f '$BUSY_FLAG' ]; then
      echo \"\$(date -u +'%Y-%m-%dT%H:%M:%SZ') [SKIP] Active workload or lock present\" >> '$LOG_FILE'
    else
      touch '$LOCK_FILE'
      echo \"\$(date -u +'%Y-%m-%dT%H:%M:%SZ') [OK] Guarded background heartbeat\" >> '$LOG_FILE'
      rm -f '$LOCK_FILE'
    fi
    if [ -f '$LOG_FILE' ] && [ \"\$(wc -l < '$LOG_FILE')\" -gt 500 ]; then
      tail -n 500 '$LOG_FILE' > '${LOG_FILE}.tmp' && mv '${LOG_FILE}.tmp' '$LOG_FILE'
    fi
    sleep 60
  done"
else
  WORKER_CMD="if [ -f '$LOCK_FILE' ] || [ -f '$BUSY_FLAG' ]; then
    echo \"\$(date -u +'%Y-%m-%dT%H:%M:%SZ') [SKIP] Active workload or lock present\" >> '$LOG_FILE'
  else
    touch '$LOCK_FILE'
    trap 'rm -f \"$LOCK_FILE\"' EXIT
    $TARGET_CMD >> '$LOG_FILE' 2>&1
  fi"
fi

# 4. Launch detached tmux session if not already running
if tmux has-session -t "$SESSION_NAME" 2>/dev/null; then
  echo "Session '$SESSION_NAME' is already running."
else
  tmux new-session -d -s "$SESSION_NAME" "$WORKER_CMD"
  echo "Started detached tmux session '$SESSION_NAME'. Logging to $LOG_FILE"
fi
__OP_BGWORKER__
}

write_start() {
cat > "$OVERPULSE_DIR/start.sh" <<'__OP_START__'
#!/usr/bin/env bash
# Overpulse OS worker starter: copies bgworker.sh into ~/overpulse-worker, starts it,
# and on Termux registers a ~/.termux/boot hook for device boot.
# User-space only: no root, no system files. bgworker.sh honors the overpulse.lock and
# active_workload guards, so no work starts while a game or AI job is active.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORKER_DIR="$HOME/overpulse-worker"
SRC="$HERE/bgworker.sh"
DEST="$WORKER_DIR/bgworker.sh"
BOOT_DIR="$HOME/.termux/boot"
BOOT_HOOK="$BOOT_DIR/overpulse.sh"

say() { printf '%s\n' "$*"; }
die() { printf 'start: %s\n' "$*" >&2; exit 1; }

[ -f "$SRC" ] || die "bgworker.sh not found next to start.sh ($HERE)"
[ "$(id -u)" = 0 ] && say "note: running as root is never needed; files go to $HOME"
mkdir -p "$WORKER_DIR" || die "cannot create $WORKER_DIR"
if [ "$SRC" != "$DEST" ]; then
  cp "$SRC" "$DEST" || die "cannot copy bgworker.sh to $DEST"
fi
chmod 755 "$DEST" || die "cannot make $DEST executable"

if ! command -v tmux >/dev/null 2>&1; then
  if command -v pkg >/dev/null 2>&1; then
    pkg install tmux -y || die "could not install tmux; install it by hand, then run start.sh again"
  else
    die "tmux is not installed; install tmux, then run start.sh again (worker copied to $DEST)"
  fi
fi

# Keep the device awake for the worker. No root; needs termux-api tools to work.
if command -v termux-wake-lock >/dev/null 2>&1; then
  termux-wake-lock >/dev/null 2>&1 || true
fi

# On Termux, register a Termux:Boot hook in user space so the worker starts at boot.
if [ -n "${TERMUX_VERSION:-}" ] || [ -d /data/data/com.termux ] || [ -d "$HOME/.termux" ]; then
  BASH_PATH="/usr/bin/env bash"
  if [ -n "${PREFIX:-}" ] && [ -x "$PREFIX/bin/bash" ]; then
    BASH_PATH="$PREFIX/bin/bash"
  fi
  mkdir -p "$BOOT_DIR" || die "cannot create $BOOT_DIR"
  cat > "$BOOT_HOOK" <<EOF || die "cannot write $BOOT_HOOK"
#!$BASH_PATH
# Overpulse OS boot hook (Termux:Boot). User-space only; no root.
termux-wake-lock >/dev/null 2>&1 || true
if [ -x "\$HOME/overpulse-worker/bgworker.sh" ]; then
  bash "\$HOME/overpulse-worker/bgworker.sh" >> "\$HOME/bgworker.log" 2>&1 || true
fi
EOF
  chmod 755 "$BOOT_HOOK" || die "cannot make $BOOT_HOOK executable"
  say "Registered boot hook: $BOOT_HOOK (runs at boot only if the Termux:Boot app is installed)."
fi

if tmux has-session -t bgworker 2>/dev/null; then
  say "Background worker session 'bgworker' is already running."
else
  bash "$DEST" || die "could not start the background worker"
fi
__OP_START__
}

write_autocheck() {
cat > "$OVERPULSE_DIR/overpulse-autocheck.sh" <<'__OP_AUTOCHECK__'
#!/usr/bin/env bash
# Overpulse OS startup check. User-space only: no root, no OS changes.
# Prompts once to set up the guarded background worker, then keeps it running silently.

overpulse_autocheck() {
  local worker_dir="$HOME/overpulse-worker"
  local state_flag="$HOME/.local/state/overpulse/worker_prompted"
  mkdir -p "$(dirname "$state_flag")"

  # Already installed: ensure it's running silently
  if [ -x "$worker_dir/bgworker.sh" ]; then
    if command -v tmux >/dev/null 2>&1 && ! tmux has-session -t bgworker 2>/dev/null; then
      bash "$worker_dir/bgworker.sh" >/dev/null 2>&1 || true
    fi
    return 0
  fi

  # Not installed yet: prompt once, and only in an interactive terminal.
  if [ ! -f "$state_flag" ] && [ -t 0 ]; then
    local reply=""
    printf "Background worker is not set up. Install guarded always-on mode now? [y/N]: "
    read -r reply || reply=""
    case "$reply" in
      [Yy]*)
        local here=""
        here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
        if [ -f "$here/start.sh" ]; then
          bash "$here/start.sh"
        else
          echo "start.sh not found next to overpulse-autocheck.sh."
        fi
        ;;
      *)
        echo "Skipped. You can enable it later from the OS menu."
        ;;
    esac
    touch "$state_flag"
  fi
  return 0
}

# Run directly when executed (not when sourced by the startup entrypoint).
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  overpulse_autocheck "$@"
fi
__OP_AUTOCHECK__
}

write_startup() {
cat > "$OVERPULSE_DIR/overpulse-startup.sh" <<'__OP_STARTUP__'
#!/usr/bin/env bash
# Overpulse OS main startup entrypoint. User-space only: no root, no OS changes.
# Hook it from an interactive shell startup file (for example ~/.bashrc) or Termux:Boot:
#   . "$HOME/overpulse-os/overpulse-startup.sh"
OP_STARTUP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -f "$HOME/.config/overpulse/deepseek.env" ]; then
  . "$HOME/.config/overpulse/deepseek.env"
fi
. "$OP_STARTUP_DIR/overpulse-autocheck.sh"
overpulse_autocheck
__OP_STARTUP__
}

write_cli() {
cat > "$BIN_DIR/overpulse" <<'__OP_CLI__'
#!/usr/bin/env bash
# Overpulse OS v2.5 user-space command router
set -u

WORK_DIR="$HOME/overpulse-worker"
LOCK_FILE="$HOME/overpulse-check/overpulse.lock"
AI_STATE_DIR="$HOME/.local/state/aicore"
AI_DATA_DIR="$HOME/.local/share/aicore"
BUSY_FILE="$AI_STATE_DIR/active_workload"
LOG_FILE="$HOME/bgworker.log"
ENV_FILE="$HOME/.config/overpulse/deepseek.env"

mkdir -p "$WORK_DIR" "$AI_STATE_DIR" "$AI_DATA_DIR" "$(dirname "$BUSY_FILE")" "$(dirname "$LOG_FILE")" \
  || { echo "overpulse: cannot create user-space folders under $HOME" >&2; exit 1; }

cmd="${1:-hud}"
shift 2>/dev/null || true

case "$cmd" in
  hal-detect)
    arch="$(uname -m 2>/dev/null || echo unknown)"
    ram_kb="$(awk '/MemTotal:/ {print $2}' /proc/meminfo 2>/dev/null || echo 0)"
    printf 'ARCH=%s\nRAM_MB=%s\n' "$arch" "$(( ${ram_kb:-0} / 1024 ))" > "$AI_STATE_DIR/hal.env"
    cat "$AI_STATE_DIR/hal.env"
    ;;
  caps-check)
    llm="no"
    if command -v llama-cli >/dev/null 2>&1 || command -v llama-server >/dev/null 2>&1; then
      llm="yes"
    fi
    printf 'LLAMA_CPP=%s\n' "$llm" > "$AI_STATE_DIR/caps.env"
    cat "$AI_STATE_DIR/caps.env"
    ;;
  sys-guard)
    avail_kb="$(awk '/MemAvailable:/ {print $2}' /proc/meminfo 2>/dev/null || echo 0)"
    state="CLEAR"
    [ -f "$LOCK_FILE" ] && state="LOCKED"
    [ -f "$BUSY_FILE" ] && state="BUSY"
    printf '%s | FREE_RAM_MB=%s | GUARD=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
      "$(( ${avail_kb:-0} / 1024 ))" "$state" | tee -a "$AI_STATE_DIR/sys-guard.log"
    ;;
  game-launcher|autopilot)
    if [ "$#" -eq 0 ]; then
      echo "usage: overpulse $cmd <command> [args...]" >&2
      exit 1
    fi
    : > "$BUSY_FILE"
    trap 'rm -f "$BUSY_FILE"' EXIT INT TERM
    "$@"
    ;;
  trim)
    if [ -f "$LOG_FILE" ] && [ "$(wc -l < "$LOG_FILE")" -gt 500 ]; then
      tail -n 500 "$LOG_FILE" > "${LOG_FILE}.tmp" && mv "${LOG_FILE}.tmp" "$LOG_FILE"
    fi
    rm -f "$LOCK_FILE" 2>/dev/null || true
    echo "Trimmed logs and cleared lock."
    ;;
  shell)
    [ -f "$ENV_FILE" ] && . "$ENV_FILE"
    [ -f "$AI_STATE_DIR/hal.env" ] && . "$AI_STATE_DIR/hal.env"
    [ -f "$AI_STATE_DIR/caps.env" ] && . "$AI_STATE_DIR/caps.env"
    exec "${SHELL:-bash}" -l
    ;;
  hud)
    echo "=== OVERPULSE OS v2.5 ==="
    if [ -f "$AI_STATE_DIR/hal.env" ]; then cat "$AI_STATE_DIR/hal.env"; else echo "ARCH=$(uname -m)"; fi
    if [ -f "$BUSY_FILE" ]; then echo "WORKLOAD=ACTIVE"; else echo "WORKLOAD=IDLE"; fi
    [ -f "$LOG_FILE" ] && tail -n 5 "$LOG_FILE" || true
    ;;
  hub-ui)
    if [ -x "$HOME/bin/overpulse-hub-ui" ]; then
      exec "$HOME/bin/overpulse-hub-ui" "$@"
    fi
    echo "overpulse: hub-ui launcher missing (run overpulse-all-in.sh first)" >&2
    exit 1
    ;;
  pc-launch)
    if [ -x "$HOME/bin/overpulse-pc-launch" ]; then
      exec "$HOME/bin/overpulse-pc-launch" "$@"
    fi
    echo "overpulse: pc-launch missing (run overpulse-all-in.sh first)" >&2
    exit 1
    ;;
  pc-compat)
    if [ -x "$HOME/bin/overpulse-pc-compat" ]; then
      exec "$HOME/bin/overpulse-pc-compat" "$@"
    fi
    echo "overpulse: pc-compat missing (run overpulse-pc-compat-master.sh first)" >&2
    exit 1
    ;;
  upgrade)
    if [ -x "$HOME/bin/overpulse-upgrade-manager" ]; then
      exec "$HOME/bin/overpulse-upgrade-manager" "$@"
    fi
    echo "overpulse: upgrade-manager missing (run overpulse-all-in.sh first)" >&2
    exit 1
    ;;
  os-patch)
    if [ -x "$HOME/bin/overpulse-os-patch" ]; then
      exec "$HOME/bin/overpulse-os-patch" "$@"
    fi
    echo "overpulse: os-patch missing (run overpulse-all-in.sh first)" >&2
    exit 1
    ;;
  os-package)
    if [ -x "$HOME/bin/overpulse-os-package" ]; then
      exec "$HOME/bin/overpulse-os-package" "$@"
    fi
    echo "overpulse: os-package missing (run overpulse-all-in.sh first)" >&2
    exit 1
    ;;
  dev-profile)
    if [ -x "$HOME/bin/overpulse-dev-profile" ]; then
      exec "$HOME/bin/overpulse-dev-profile" "$@"
    fi
    echo "overpulse: dev-profile missing (run overpulse-all-in.sh first)" >&2
    exit 1
    ;;
  dev-doctor)
    if [ -x "$HOME/bin/overpulse-dev-doctor" ]; then
      exec "$HOME/bin/overpulse-dev-doctor" "$@"
    fi
    echo "overpulse: dev-doctor missing (run overpulse-all-in.sh first)" >&2
    exit 1
    ;;
  super-optimize)
    if [ -x "$HOME/bin/overpulse-super-optimize" ]; then
      exec "$HOME/bin/overpulse-super-optimize" "$@"
    fi
    echo "overpulse: super-optimize missing (run overpulse-all-in.sh first)" >&2
    exit 1
    ;;
  layout-patch)
    if [ -x "$HOME/bin/overpulse-layout-patch" ]; then
      exec "$HOME/bin/overpulse-layout-patch" "$@"
    fi
    echo "overpulse: layout-patch missing (run overpulse-all-in.sh first)" >&2
    exit 1
    ;;
  hub-tune)
    if [ -x "$HOME/bin/overpulse-hub-tune" ]; then
      exec "$HOME/bin/overpulse-hub-tune" "$@"
    fi
    echo "overpulse: hub-tune missing (run overpulse-all-in.sh first)" >&2
    exit 1
    ;;
  su-gate)
    if [ -x "$HOME/bin/overpulse-su-gate" ]; then
      exec "$HOME/bin/overpulse-su-gate" "$@"
    fi
    echo "overpulse: su-gate missing (run overpulse-all-in.sh first)" >&2
    exit 1
    ;;
  map-helper)
    if [ -x "$HOME/bin/overpulse-map-helper" ]; then
      exec "$HOME/bin/overpulse-map-helper" "$@"
    fi
    echo "overpulse: map-helper missing (run overpulse-all-in.sh first)" >&2
    exit 1
    ;;
  camera-helper)
    if [ -x "$HOME/bin/overpulse-camera-helper" ]; then
      exec "$HOME/bin/overpulse-camera-helper" "$@"
    fi
    echo "overpulse: camera-helper missing (run overpulse-all-in.sh first)" >&2
    exit 1
    ;;
  device-care)
    if [ -x "$HOME/bin/overpulse-device-care" ]; then
      exec "$HOME/bin/overpulse-device-care" "$@"
    fi
    echo "overpulse: device-care missing (run overpulse-all-in.sh first)" >&2
    exit 1
    ;;
  bg-ai)
    if [ -x "$HOME/bin/overpulse-bg-ai" ]; then
      exec "$HOME/bin/overpulse-bg-ai" "$@"
    fi
    echo "overpulse: bg-ai missing (run overpulse-all-in.sh first)" >&2
    exit 1
    ;;
  ai-fast)
    if [ -x "$HOME/bin/overpulse-ai-fast" ]; then
      exec "$HOME/bin/overpulse-ai-fast" "$@"
    fi
    echo "overpulse: ai-fast missing (run overpulse-all-in.sh first)" >&2
    exit 1
    ;;
  ai-slot)
    if [ -x "$HOME/bin/overpulse-ai-slot" ]; then
      exec "$HOME/bin/overpulse-ai-slot" "$@"
    fi
    echo "overpulse: ai-slot missing (run overpulse-all-in.sh first)" >&2
    exit 1
    ;;
  mood-drawer)
    if [ -x "$HOME/bin/overpulse-mood-drawer" ]; then
      exec "$HOME/bin/overpulse-mood-drawer" "$@"
    fi
    echo "overpulse: mood-drawer missing (run overpulse-all-in.sh first)" >&2
    exit 1
    ;;
  nav-circle)
    if [ -x "$HOME/bin/overpulse-nav-circle" ]; then
      exec "$HOME/bin/overpulse-nav-circle" "$@"
    fi
    echo "overpulse: nav-circle missing (run overpulse-all-in.sh first)" >&2
    exit 1
    ;;
  ultron)
    if [ -x "$HOME/bin/overpulse-ultron" ]; then
      exec "$HOME/bin/overpulse-ultron" "$@"
    fi
    echo "overpulse: ultron missing (run install-overpulse-all-in-one.sh or overpulse-all-in.sh first)" >&2
    exit 1
    ;;
  profile-pack)
    if [ -x "$HOME/bin/overpulse-profile-pack" ]; then
      exec "$HOME/bin/overpulse-profile-pack" "$@"
    fi
    echo "overpulse: profile-pack missing (run overpulse-all-in.sh first)" >&2
    exit 1
    ;;
  game-handoff)
    if [ -x "$HOME/bin/overpulse-game-handoff" ]; then
      exec "$HOME/bin/overpulse-game-handoff" "$@"
    fi
    echo "overpulse: game-handoff missing (run overpulse-all-in.sh first)" >&2
    exit 1
    ;;
  snapshot)
    if [ -x "$HOME/bin/overpulse-snapshot" ]; then
      exec "$HOME/bin/overpulse-snapshot" "$@"
    fi
    echo "overpulse: snapshot missing (run overpulse-all-in.sh first)" >&2
    exit 1
    ;;
  self-heal)
    if [ -x "$HOME/bin/overpulse-self-heal" ]; then
      exec "$HOME/bin/overpulse-self-heal" "$@"
    fi
    echo "overpulse: self-heal missing (run overpulse-all-in.sh first)" >&2
    exit 1
    ;;
  bench-loop)
    if [ -x "$HOME/bin/overpulse-bench-loop" ]; then
      exec "$HOME/bin/overpulse-bench-loop" "$@"
    fi
    echo "overpulse: bench-loop missing (run overpulse-all-in.sh first)" >&2
    exit 1
    ;;
  recipe)
    if [ -x "$HOME/bin/overpulse-recipe" ]; then
      exec "$HOME/bin/overpulse-recipe" "$@"
    fi
    echo "overpulse: recipe missing (run overpulse-all-in.sh first)" >&2
    exit 1
    ;;
  plugin)
    if [ -x "$HOME/bin/overpulse-plugin" ]; then
      exec "$HOME/bin/overpulse-plugin" "$@"
    fi
    echo "overpulse: plugin missing (run overpulse-all-in.sh first)" >&2
    exit 1
    ;;
  sandbox)
    if [ -x "$HOME/bin/overpulse-sandbox" ]; then
      exec "$HOME/bin/overpulse-sandbox" "$@"
    fi
    echo "overpulse: sandbox missing (run overpulse-all-in.sh first)" >&2
    exit 1
    ;;
  help|-h|--help)
    echo "Usage: overpulse {hud|hub-ui|pc-launch|pc-compat|upgrade|os-patch|os-package|dev-profile|dev-doctor|super-optimize|layout-patch|hub-tune|su-gate|map-helper|camera-helper|device-care|bg-ai|ai-fast|ai-slot|mood-drawer|nav-circle|ultron|profile-pack|game-handoff|snapshot|self-heal|bench-loop|recipe|plugin|sandbox|hal-detect|caps-check|sys-guard|game-launcher|autopilot|decoder|profile|games|supervise|trim|shell}"
    ;;
  *)
    # Keep the full AICore command set available from the existing engine.
    if [ -n "${PREFIX:-}" ] && [ -x "$PREFIX/bin/aicore" ]; then
      exec "$PREFIX/bin/aicore" "$cmd" "$@"
    fi
    if [ -x "$HOME/.local/bin/aicore" ]; then
      exec "$HOME/.local/bin/aicore" "$cmd" "$@"
    fi
    echo "Usage: overpulse {hud|hub-ui|pc-launch|pc-compat|upgrade|os-patch|os-package|dev-profile|dev-doctor|super-optimize|layout-patch|hub-tune|su-gate|map-helper|camera-helper|device-care|bg-ai|ai-fast|ai-slot|mood-drawer|nav-circle|ultron|profile-pack|game-handoff|snapshot|self-heal|bench-loop|recipe|plugin|sandbox|hal-detect|caps-check|sys-guard|game-launcher|autopilot|decoder|profile|games|supervise|trim|shell}" >&2
    exit 1
    ;;
esac
__OP_CLI__
}

finalize_scripts() {
  for f in bgworker.sh start.sh overpulse-autocheck.sh overpulse-startup.sh; do
    tr -d '\r' < "$OVERPULSE_DIR/$f" > "$OVERPULSE_DIR/$f.tmp" || fail "cannot normalize line endings for $f"
    mv "$OVERPULSE_DIR/$f.tmp" "$OVERPULSE_DIR/$f" || fail "cannot replace $OVERPULSE_DIR/$f"
    chmod 755 "$OVERPULSE_DIR/$f" || fail "cannot set +x on $OVERPULSE_DIR/$f"
    bash -n "$OVERPULSE_DIR/$f" || fail "syntax check failed for $f"
  done
  tr -d '\r' < "$BIN_DIR/overpulse" > "$BIN_DIR/overpulse.tmp" || fail "cannot normalize line endings for overpulse"
  mv "$BIN_DIR/overpulse.tmp" "$BIN_DIR/overpulse" || fail "cannot replace $BIN_DIR/overpulse"
  chmod 755 "$BIN_DIR/overpulse" || fail "cannot set +x on $BIN_DIR/overpulse"
  bash -n "$BIN_DIR/overpulse" || fail "syntax check failed for overpulse"
}

write_shortcuts() {
  if [ "$IS_TERMUX" = 1 ]; then
    cat > "$SHORTCUT_DIR/overpulse-start.sh" <<'EOF'
#!/usr/bin/env bash
exec bash "$HOME/overpulse-worker/start.sh"
EOF
    cat > "$SHORTCUT_DIR/overpulse-status.sh" <<'EOF'
#!/usr/bin/env bash
if command -v tmux >/dev/null 2>&1 && tmux has-session -t bgworker 2>/dev/null; then
  printf '%s\n' "bgworker: running"
else
  printf '%s\n' "bgworker: stopped"
fi
if [ -f "$HOME/bgworker.log" ]; then
  tail -n 10 "$HOME/bgworker.log"
fi
EOF
    chmod 755 "$SHORTCUT_DIR/overpulse-start.sh" "$SHORTCUT_DIR/overpulse-status.sh" || fail "cannot set +x on shortcuts"
  fi
}

start_worker() {
  log "starting guarded worker"
  bash "$OVERPULSE_DIR/start.sh" || fail "worker start failed"

  if ! tmux has-session -t bgworker 2>/dev/null; then
    fail "tmux session 'bgworker' did not start"
  fi
  : > "$PROMPT_FLAG" || fail "cannot write $PROMPT_FLAG"
  bash "$OVERPULSE_DIR/overpulse-startup.sh" </dev/null >/dev/null 2>&1 || true
}

main() {
  if [ "$(id -u)" = 0 ]; then
    log "note: running as root is not needed; files go to $HOME"
  fi
  ensure_dirs
  ensure_tmux
  write_bgworker
  write_start
  write_autocheck
  write_startup
  write_cli
  ensure_credentials
  finalize_scripts
  write_shortcuts
  start_worker

  log "Ready in $OVERPULSE_DIR"
  log "  CLI: $BIN_DIR/overpulse"
  log "  config: $ENV_FILE (mode 600)"
  log "  guards: $HOME/overpulse-check/overpulse.lock and $AICORE_DIR/active_workload"
  log "  log: $LOG_FILE (capped at 500 lines)"
  if [ -f "$BOOT_DIR/overpulse.sh" ]; then
    log "  boot hook: $BOOT_DIR/overpulse.sh (needs the Termux:Boot app)"
  fi
  if [ "$IS_TERMUX" = 1 ]; then
    log "  shortcuts: $SHORTCUT_DIR/overpulse-start.sh and overpulse-status.sh (Termux:Widget)"
  fi
  log "  add PATH if needed: export PATH=\"$BIN_DIR:\$PATH\""
}

main "$@"
