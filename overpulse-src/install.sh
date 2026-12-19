#!/usr/bin/env bash
# Overpulse OS 2.4.0 installer. User-space only: copies files into your home folder. No root, no flashing.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
say(){ printf '%s\n' "$*"; }
die(){ printf 'install: %s\n' "$*" >&2; exit 1; }
[ -n "${BASH_VERSION:-}" ] || die "run this with bash:  bash install.sh"
[ "$(id -u)" = 0 ] && say "note: you are root; this is never needed, files go to $HOME"
if grep -q "$(printf '\r')" "$HERE/aicore-android.sh" "$HERE/aicore-pc.sh" 2>/dev/null; then die "Windows line endings found; re-download or run: sed -i 's/\\r\$//' *.sh"; fi

say "[1/4] checking file integrity"
if [ -f "$HERE/SHA256SUMS" ] && command -v sha256sum >/dev/null 2>&1; then
  ( cd "$HERE" && sha256sum -c SHA256SUMS >/dev/null 2>&1 ) || die "checksum mismatch: files are damaged or were changed. Re-download."
  say "      ok"
else say "      skipped (no sha256sum or no SHA256SUMS)"; fi

if [ -n "${TERMUX_VERSION:-}" ] || [ -d /data/data/com.termux ]; then ED=android; SRC="$HERE/aicore-android.sh"; DEST="$HOME/aicore-android.sh"
else ED=pc; SRC="$HERE/aicore-pc.sh"; DEST="$HOME/aicore-pc.sh"; fi
say "[2/4] installing the $ED edition to $DEST"
cp "$SRC" "$DEST" && chmod 755 "$DEST" || die "could not copy to $HOME"
bash "$DEST" install-bins || die "install-bins failed"

say "[3/4] running the built-in self-test"
if bash "$DEST" selftest; then say "      self-test passed"; else die "self-test FAILED; please send me the output above"; fi

say "[4/4] your device"
bash "$DEST" caps-check
say ""
say "Done. Next: 'overpulse favs add mygame /path/to/game' then 'overpulse autopilot mygame'. Front page: 'overpulse hub-ui show'."
say "(If 'overpulse' is not found, open a new Termux/terminal session or add the PATH line printed above.)"
