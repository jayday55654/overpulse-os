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
