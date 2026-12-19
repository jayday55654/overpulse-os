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
