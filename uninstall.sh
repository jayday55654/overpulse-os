#!/usr/bin/env bash
# Removes Overpulse OS. Never touches Android itself. Your cloud photos/saves/files are asked about first.
set -u
H="${AICORE_HOME:-$HOME/.aicore}"
for b in "${PREFIX:-/nonexistent}/bin" "$HOME/.local/bin"; do rm -f "$b/aicore" "$b/overpulse" "$b"/aicore-*; done
rm -f "$HOME/aicore-android.sh" "$HOME/aicore-pc.sh"
# Stop and remove the optional background worker, its boot hook, and its prompt flag.
if command -v tmux >/dev/null 2>&1; then tmux kill-session -t bgworker 2>/dev/null || true; fi
if command -v termux-wake-unlock >/dev/null 2>&1; then termux-wake-unlock >/dev/null 2>&1 || true; fi
rm -rf "$HOME/overpulse-worker"
rm -f "$HOME/.termux/boot/overpulse.sh" "$HOME/.termux/boot/overpulse-boot.sh" "$HOME/.local/state/overpulse/worker_prompted" "$HOME/bgworker.log"
rmdir "$HOME/.termux/boot" 2>/dev/null || true
if [ -d "$H/cloud" ] && [ -n "$(ls -A "$H/cloud"/* 2>/dev/null)" ]; then
  printf 'Delete your cloud files (photos, saves, files) too? Type YES to delete, anything else keeps them: '; read -r a
  if [ "$a" = YES ]; then rm -rf "$H"; echo "removed everything"; else find "$H" -mindepth 1 -maxdepth 1 ! -name cloud -exec rm -rf {} + ; echo "removed AICore, kept $H/cloud"; fi
else rm -rf "$H"; echo "removed everything"; fi
