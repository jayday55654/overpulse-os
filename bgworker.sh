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
