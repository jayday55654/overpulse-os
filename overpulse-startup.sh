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
