#!/usr/bin/env bash
# Removes Overpulse OS. Never touches Android itself. Your cloud photos/saves/files are asked about first.
set -u
H="${AICORE_HOME:-$HOME/.aicore}"
for b in "${PREFIX:-/nonexistent}/bin" "$HOME/.local/bin"; do rm -f "$b/aicore" "$b/overpulse" "$b"/aicore-*; done
rm -f "$HOME/aicore-android.sh" "$HOME/aicore-pc.sh"
if [ -d "$H/cloud" ] && [ -n "$(ls -A "$H/cloud"/* 2>/dev/null)" ]; then
  printf 'Delete your cloud files (photos, saves, files) too? Type YES to delete, anything else keeps them: '; read -r a
  if [ "$a" = YES ]; then rm -rf "$H"; echo "removed everything"; else find "$H" -mindepth 1 -maxdepth 1 ! -name cloud -exec rm -rf {} + ; echo "removed AICore, kept $H/cloud"; fi
else rm -rf "$H"; echo "removed everything"; fi
