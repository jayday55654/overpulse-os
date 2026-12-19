#!/system/bin/sh
# Overpulse OS Android background worker (POSIX sh only, no bash, no tmux).
# Used by boot-hook.sh on stock Android images and old phones.
HOME="${HOME:-/data/local/tmp}"
BASE="$HOME/overpulse-check"
LOCK="$BASE/overpulse.lock"
BUSY="$HOME/.local/state/aicore/active_workload"
LOG="$HOME/bgworker.log"
PIDFILE="$BASE/android-worker.pid"

mkdir -p "$BASE" "$HOME/.local/state/aicore" 2>/dev/null || true

if [ -f "$PIDFILE" ]; then
  OLD="$(cat "$PIDFILE" 2>/dev/null || true)"
  if [ -n "$OLD" ] && kill -0 "$OLD" 2>/dev/null; then
    exit 0
  fi
fi
echo "$$" > "$PIDFILE" 2>/dev/null || true

while true; do
  NOW="$(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || date)"
  if [ -f "$LOCK" ] || [ -f "$BUSY" ]; then
    echo "$NOW [SKIP] Active workload or lock present" >> "$LOG"
  else
    : > "$LOCK" 2>/dev/null || true
    echo "$NOW [OK] Guarded background heartbeat" >> "$LOG"
    rm -f "$LOCK" 2>/dev/null || true
  fi

  LINES="$(wc -l < "$LOG" 2>/dev/null | tr -d ' ' || echo 0)"
  case "$LINES" in ''|*[!0-9]*) LINES=0 ;; esac
  if [ "$LINES" -gt 500 ]; then
    tail -n 500 "$LOG" > "$LOG.tmp" 2>/dev/null && mv "$LOG.tmp" "$LOG" 2>/dev/null || true
  fi
  sleep 60
done
