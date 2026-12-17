#!/usr/bin/env bash
# Overpulse OS worker starter: copies bgworker.sh into ~/overpulse-worker and starts it.
# User-space only: no root, no system files. bgworker.sh honors the overpulse.lock and
# active_workload guards, so no work starts while a game or AI job is active.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORKER_DIR="$HOME/overpulse-worker"
SRC="$HERE/bgworker.sh"
DEST="$WORKER_DIR/bgworker.sh"

say() { printf '%s\n' "$*"; }
die() { printf 'start: %s\n' "$*" >&2; exit 1; }

[ -f "$SRC" ] || die "bgworker.sh not found next to start.sh ($HERE)"
[ "$(id -u)" = 0 ] && say "note: running as root is never needed; files go to $HOME"
mkdir -p "$WORKER_DIR" || die "cannot create $WORKER_DIR"
cp "$SRC" "$DEST" || die "cannot copy bgworker.sh to $DEST"
chmod 755 "$DEST" || die "cannot make $DEST executable"

if ! command -v tmux >/dev/null 2>&1; then
  if command -v pkg >/dev/null 2>&1; then
    pkg install tmux -y || die "could not install tmux; install it by hand, then run start.sh again"
  else
    die "tmux is not installed; install tmux, then run start.sh again (worker copied to $DEST)"
  fi
fi

if tmux has-session -t bgworker 2>/dev/null; then
  say "Background worker session 'bgworker' is already running."
else
  bash "$DEST" || die "could not start the background worker"
fi
