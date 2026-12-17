#!/bin/sh
# Overpulse OS boot hook for standalone images. User-space only: writes under $HOME.
# Installed as /opt/overpulse-os/boot-hook.sh and run by systemd, SysV/OpenRC init,
# or Android init. It installs the guarded worker and runs the startup entrypoint.
set -u

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

# HOME may be unset under an init system. Pick a writable user-space folder.
if [ -z "${HOME:-}" ] || [ ! -d "$HOME" ]; then
  if [ -d /data/local/tmp ]; then HOME=/data/local/tmp
  elif [ -d /root ]; then HOME=/root
  else HOME=/tmp
  fi
fi
export HOME

LOG="${OVERPULSE_BOOT_LOG:-$HOME/overpulse-boot.log}"
if ! ( : >> "$LOG" ) 2>/dev/null; then LOG=/tmp/overpulse-boot.log; fi

BASH_BIN=""
for b in bash /system/bin/bash "${PREFIX:-/nonexistent}/bin/bash" /bin/bash /usr/bin/bash; do
  if command -v "$b" >/dev/null 2>&1; then BASH_BIN="$b"; break; fi
done

say_log() {
  printf '%s %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || echo boot)" "$*" >> "$LOG" 2>/dev/null || true
}

if [ -z "$BASH_BIN" ]; then
  say_log "bash not found; cannot start Overpulse OS runtime"
  exit 0
fi

# Install the guarded worker into $HOME/overpulse-worker and start the "bgworker"
# tmux session. On Termux, start.sh also registers the Termux:Boot hook.
if [ -f "$HERE/start.sh" ]; then
  "$BASH_BIN" "$HERE/start.sh" >> "$LOG" 2>&1 || say_log "start.sh failed; see log above"
fi

# Run the startup entrypoint. With no terminal at boot, the first-run prompt is
# skipped and marked, and an installed worker is checked silently.
if [ -f "$HERE/overpulse-startup.sh" ]; then
  "$BASH_BIN" "$HERE/overpulse-startup.sh" </dev/null >> "$LOG" 2>&1 || say_log "startup entrypoint failed; see log above"
fi

say_log "boot hook finished"
exit 0
