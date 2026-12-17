#!/bin/sh
# Overpulse OS boot hook for standalone images. User-space only: writes under $HOME.
# Installed as /opt/overpulse-os/boot-hook.sh and run by systemd, SysV/OpenRC init,
# or Android init. On Android without bash/tmux it starts a plain sh worker.
set -u

HERE=$(CDPATH= cd -- "${0%/*}" 2>/dev/null && pwd) || HERE=.

PATH="${PATH:-/usr/bin:/bin}"
export PATH

dir_of() {
  case "$1" in
    */*) printf '%s\n' "${1%/*}" ;;
    *) printf '.\n' ;;
  esac
}

add_path() {
  case ":$PATH:" in
    *":$1:"*) ;;
    *) PATH="$PATH:$1" ;;
  esac
  export PATH
}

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

say_log() {
  printf '%s %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || echo boot)" "$*" >> "$LOG" 2>/dev/null || true
}

# Android fallback: stock Android images have /system/bin/sh but no bash or tmux.
# This starts android-worker.sh in the background so old and new phones can boot.
android_fallback() {
  if [ ! -f "$HERE/android-worker.sh" ]; then
    say_log "ERROR: android-worker.sh not found next to boot-hook.sh ($HERE)."
    exit 1
  fi
  ANDROID_SH="/system/bin/sh"
  [ -x "$ANDROID_SH" ] || ANDROID_SH="/bin/sh"
  export HOME
  if command -v nohup >/dev/null 2>&1; then
    nohup "$ANDROID_SH" "$HERE/android-worker.sh" </dev/null >> "$LOG" 2>&1 &
  else
    "$ANDROID_SH" "$HERE/android-worker.sh" </dev/null >> "$LOG" 2>&1 &
  fi
  say_log "boot hook finished (Android sh fallback; no bash or tmux needed)"
  exit 0
}

# Android mode: set by the init rc file or detected from the image layout.
ANDROID_MODE=0
if [ "${OVERPULSE_ANDROID:-0}" = "1" ] || [ "${OVERPULSE_FORCE_ANDROID:-0}" = "1" ]; then
  ANDROID_MODE=1
fi
if [ -x /system/bin/sh ] && { [ -f /system/build.prop ] || [ -f /system/etc/init/overpulse.rc ] || [ -f /etc/init/overpulse.rc ]; }; then
  ANDROID_MODE=1
fi

# Find bash. Init systems may start with a PATH that lacks /usr/bin or /bin.
BASH_BIN=""
for b in bash /usr/bin/bash /bin/bash /usr/local/bin/bash /system/bin/bash; do
  if command -v "$b" >/dev/null 2>&1; then BASH_BIN="$(command -v "$b")"; break; fi
done

# Find tmux. Without tmux, start.sh cannot create the bgworker session.
TMUX_BIN=""
for t in tmux /usr/bin/tmux /usr/local/bin/tmux /bin/tmux /system/bin/tmux /system/usr/bin/tmux; do
  if command -v "$t" >/dev/null 2>&1; then TMUX_BIN="$(command -v "$t")"; break; fi
done

if [ "${OVERPULSE_FORCE_ANDROID:-0}" = "1" ] || [ -z "$BASH_BIN" ] || [ -z "$TMUX_BIN" ]; then
  if [ "$ANDROID_MODE" = "1" ]; then
    android_fallback
  fi
  if [ -z "$BASH_BIN" ]; then
    say_log "ERROR: bash not found. Overpulse OS cannot start. Install bash in the base image."
    exit 1
  fi
  say_log "ERROR: tmux not found. Overpulse OS cannot start the background worker. Install tmux in the base image."
  exit 1
fi

add_path "$(dir_of "$BASH_BIN")"
add_path "$(dir_of "$TMUX_BIN")"

# Install the guarded worker into $HOME/overpulse-worker and start the "bgworker"
# tmux session. On Termux, start.sh also registers the Termux:Boot hook.
if [ ! -f "$HERE/start.sh" ]; then
  say_log "ERROR: start.sh not found next to boot-hook.sh ($HERE)."
  exit 1
fi
if ! "$BASH_BIN" "$HERE/start.sh" >> "$LOG" 2>&1; then
  say_log "ERROR: start.sh failed; Overpulse OS worker did not start. See log lines above."
  exit 1
fi

# Run the startup entrypoint. With no terminal at boot, the first-run prompt is
# skipped and marked, and an installed worker is checked silently.
if [ -f "$HERE/overpulse-startup.sh" ]; then
  if ! "$BASH_BIN" "$HERE/overpulse-startup.sh" </dev/null >> "$LOG" 2>&1; then
    say_log "ERROR: startup entrypoint failed. See log lines above."
    exit 1
  fi
fi

say_log "boot hook finished"
exit 0
