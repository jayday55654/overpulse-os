#!/usr/bin/env bash
# Overpulse OS — Safe, Error-Resilient User-Space Setup
# Runs strictly in $HOME / $PREFIX: no root, no sudo, no system partition changes.
# Installs the guarded worker and startup scripts under ~/overpulse-worker,
# registers the Termux:Boot hook, adds Termux:Widget shortcuts, and starts the
# detached "bgworker" tmux session.
set -Eeuo pipefail
umask 022

log() { printf '[setup] %s\n' "$*"; }
die() { printf '[setup] ERROR: %s\n' "$*" >&2; exit 1; }
on_err() { printf '[setup] ERROR: command failed at line %s: %s\n' "$LINENO" "$BASH_COMMAND" >&2; }
trap on_err ERR

[ -n "${HOME:-}" ] && [ -d "$HOME" ] || die "HOME is not set or does not exist"
[ "$(id -u)" = 0 ] && log "note: running as root is not needed; files go to $HOME"

OVERPULSE_DIR="$HOME/overpulse-worker"
STATE_DIR="$HOME/.local/state/overpulse"
AICORE_DIR="$HOME/.local/state/aicore"
BOOT_DIR="$HOME/.termux/boot"
SHORTCUT_DIR="$HOME/.shortcuts"
LOG_FILE="$HOME/bgworker.log"
PROMPT_FLAG="$STATE_DIR/worker_prompted"

IS_TERMUX=0
if [ -n "${TERMUX_VERSION:-}" ] || [ -d /data/data/com.termux ] || [ -d "$HOME/.termux" ]; then
  IS_TERMUX=1
fi

mkdir -p "$OVERPULSE_DIR" "$STATE_DIR" "$AICORE_DIR" || die "cannot create user-space folders under $HOME"
if [ "$IS_TERMUX" = 1 ]; then
  mkdir -p "$BOOT_DIR" "$SHORTCUT_DIR" || die "cannot create Termux user-space folders under $HOME"
fi

# Install tmux without root. On Termux, pkg writes only inside $PREFIX.
if ! command -v tmux >/dev/null 2>&1; then
  if command -v pkg >/dev/null 2>&1; then
    log "installing tmux with pkg"
    pkg install -y tmux || die "pkg could not install tmux"
  else
    die "tmux is not installed. Install tmux, then run this setup again."
  fi
fi
command -v bash >/dev/null 2>&1 || die "bash is required"
command -v tmux >/dev/null 2>&1 || die "tmux is still not available"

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

cat > "$OVERPULSE_DIR/overpulse-startup.sh" <<'__OP_STARTUP__'
#!/usr/bin/env bash
# Overpulse OS main startup entrypoint. User-space only: no root, no OS changes.
# Hook it from an interactive shell startup file (for example ~/.bashrc) or Termux:Boot:
#   . "$HOME/overpulse-os/overpulse-startup.sh"
OP_STARTUP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$OP_STARTUP_DIR/overpulse-autocheck.sh"
overpulse_autocheck
__OP_STARTUP__

for f in bgworker.sh start.sh overpulse-autocheck.sh overpulse-startup.sh; do
  tr -d '\r' < "$OVERPULSE_DIR/$f" > "$OVERPULSE_DIR/$f.tmp" || die "cannot normalize line endings for $f"
  mv "$OVERPULSE_DIR/$f.tmp" "$OVERPULSE_DIR/$f" || die "cannot replace $OVERPULSE_DIR/$f"
  chmod 755 "$OVERPULSE_DIR/$f" || die "cannot set +x on $OVERPULSE_DIR/$f"
  bash -n "$OVERPULSE_DIR/$f" || die "syntax check failed for $f"
done

# Termux:Widget one-tap launchers (user space only).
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
  chmod 755 "$SHORTCUT_DIR/overpulse-start.sh" "$SHORTCUT_DIR/overpulse-status.sh" || die "cannot set +x on shortcuts"
fi

log "starting guarded worker"
bash "$OVERPULSE_DIR/start.sh" || die "worker start failed"

if ! tmux has-session -t bgworker 2>/dev/null; then
  die "tmux session 'bgworker' did not start"
fi
touch "$PROMPT_FLAG" || die "cannot write $PROMPT_FLAG"
bash "$OVERPULSE_DIR/overpulse-startup.sh" </dev/null >/dev/null 2>&1 || true

log "done"
log "  worker: $OVERPULSE_DIR"
log "  guards: $HOME/overpulse-check/overpulse.lock and $AICORE_DIR/active_workload"
log "  log: $LOG_FILE (capped at 500 lines)"
if [ -f "$BOOT_DIR/overpulse.sh" ]; then
  log "  boot hook: $BOOT_DIR/overpulse.sh (needs the Termux:Boot app)"
fi
if [ "$IS_TERMUX" = 1 ]; then
  log "  shortcuts: $SHORTCUT_DIR/overpulse-start.sh and overpulse-status.sh (Termux:Widget)"
fi
