#!/usr/bin/env bash
# Overpulse OS Optimizer + Release Packer installer.
# Installs overpulse-optimize and overpulse-pack-release into user bin and the
# staged AOSP bundle, updates the staged first-boot seeder with rollback safety,
# and can pack a verified release archive. It never needs root.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOME_DIR="${HOME:-/data/local/tmp}"
STAGE_DIR="${OVERPULSE_STAGE_ROOT:-$HOME_DIR/overpulse-os-stage}"
STAGE_BIN="$STAGE_DIR/system/bin"
BIN_DIR="${OVERPULSE_BIN_DIR:-$HOME_DIR/bin}"
OUT_DIR="${OVERPULSE_RELEASE_OUT:-$HOME_DIR/overpulse-releases}"
BACKUP_ROOT="${OVERPULSE_BACKUP_ROOT:-$HOME_DIR/.local/state/overpulse/suite-backups}"
TS="$(date +%Y%m%d_%H%M%S)"
if [ -e "$BACKUP_ROOT/$TS" ]; then
  TS="${TS}_$$"
fi
ACTION="all"
VERSION=""

usage() {
  cat <<'EOF'
Usage: bash overpulse-suite-master.sh [--stage-only | --pack | --all] [--version <tag>]

Installs into user bin and the stage bundle:
  ~/bin/overpulse-optimize
  ~/bin/overpulse-pack-release
  ~/overpulse-os-stage/system/bin/overpulse-optimize
  ~/overpulse-os-stage/system/bin/overpulse-pack-release
Patches (or seeds) ~/overpulse-os-stage/system/bin/overpulse-first-boot so it
also seeds those tools. Old files are backed up under
~/.local/state/overpulse/suite-backups/<timestamp>.

Options:
  --stage-only    Install and validate tools only.
  --pack          Pack the stage tree without reinstalling tools.
  --all           Install tools and pack a release (default).
  --version <tag> Archive version tag (default: bundle).
  -h, --help      Show this help and exit without writing files.

Env overrides: OVERPULSE_STAGE_ROOT, OVERPULSE_BIN_DIR, OVERPULSE_RELEASE_OUT,
OVERPULSE_BACKUP_ROOT.
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --stage-only|--stage) ACTION="stage"; shift ;;
    --pack) ACTION="pack"; shift ;;
    --all) ACTION="all"; shift ;;
    --version)
      [ "$#" -ge 2 ] || { echo "Error: --version requires <tag>" >&2; exit 2; }
      VERSION="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown flag: $1" >&2; exit 2 ;;
  esac
done

install_tools() {
  command -v python3 >/dev/null 2>&1 || {
    echo "python3 is required for first-boot patch safety." >&2
    exit 1
  }
  local src_opt="$HERE/bin/overpulse-optimize"
  local src_pack="$HERE/bin/overpulse-pack-release"
  local src_fb="$HERE/bin/overpulse-first-boot"
  for src in "$src_opt" "$src_pack" "$src_fb"; do
    [ -s "$src" ] || { echo "Missing repo file: $src" >&2; exit 1; }
  done

  local backup_dir="$BACKUP_ROOT/$TS"
  mkdir -p "$STAGE_BIN" "$BIN_DIR" "$backup_dir"

  local f
  for f in \
    "$BIN_DIR/overpulse-optimize" \
    "$BIN_DIR/overpulse-pack-release" \
    "$STAGE_BIN/overpulse-optimize" \
    "$STAGE_BIN/overpulse-pack-release" \
    "$STAGE_BIN/overpulse-first-boot"; do
    if [ -f "$f" ]; then
      cp "$f" "$backup_dir/$(basename "$f").bak"
    fi
  done

  cp "$src_opt" "$STAGE_BIN/overpulse-optimize"
  cp "$src_pack" "$STAGE_BIN/overpulse-pack-release"
  chmod 0755 "$STAGE_BIN/overpulse-optimize" "$STAGE_BIN/overpulse-pack-release"
  cp "$STAGE_BIN/overpulse-optimize" "$BIN_DIR/overpulse-optimize"
  cp "$STAGE_BIN/overpulse-pack-release" "$BIN_DIR/overpulse-pack-release"
  chmod 0755 "$BIN_DIR/overpulse-optimize" "$BIN_DIR/overpulse-pack-release"
  bash -n "$STAGE_BIN/overpulse-optimize"
  bash -n "$STAGE_BIN/overpulse-pack-release"
  bash -n "$BIN_DIR/overpulse-optimize"
  bash -n "$BIN_DIR/overpulse-pack-release"

  local first_boot="$STAGE_BIN/overpulse-first-boot"
  local fb_backup="$backup_dir/overpulse-first-boot.bak"
  local fb_had_file=0
  if [ -f "$first_boot" ]; then
    fb_had_file=1
    if [ ! -f "$fb_backup" ]; then
      cp "$first_boot" "$fb_backup"
    fi
    python3 - "$first_boot" <<'PY'
import re
import sys
from pathlib import Path

path = Path(sys.argv[1])
src = path.read_text(encoding="utf-8")
names = ("overpulse-optimize", "overpulse-pack-release")
missing = [name for name in names if name not in src]

if missing:
    pattern = re.compile(r'(for\s+b\s+in\s+)([\s\S]*?)(\s*;\s*do|\s*\n\s*do)', re.MULTILINE)
    match = pattern.search(src)
    if match:
        prefix, items, suffix = match.groups()
        if "\\" in items:
            addition = "".join(f" \\\n  {name}" for name in missing)
        else:
            addition = "".join(f" {name}" for name in missing)
        src = src[:match.start()] + prefix + items + addition + suffix + src[match.end():]
    else:
        for name in missing:
            src += (
                f'\nif [ -f "$BIN_SRC/{name}" ] && [ ! -f "$BIN/{name}" ]; then\n'
                f'  cp "$BIN_SRC/{name}" "$BIN/{name}"\n'
                f'  chmod +x "$BIN/{name}"\n'
                'fi\n'
            )
    path.write_text(src, encoding="utf-8")
PY
    if ! bash -n "$first_boot"; then
      if [ "$fb_had_file" = 1 ] && [ -f "$fb_backup" ]; then
        cp "$fb_backup" "$first_boot"
      else
        rm -f "$first_boot"
      fi
      echo "Error: bash -n failed on overpulse-first-boot; restored backup." >&2
      exit 1
    fi
  else
    cp "$src_fb" "$first_boot"
    chmod 0755 "$first_boot"
    bash -n "$first_boot"
  fi

  echo "Installed: $BIN_DIR/overpulse-optimize"
  echo "Installed: $BIN_DIR/overpulse-pack-release"
  echo "Staged and verified: $STAGE_BIN/overpulse-optimize"
  echo "Staged and verified: $STAGE_BIN/overpulse-pack-release"
  echo "First-boot: $first_boot (backup: $backup_dir)"
}

pack_release() {
  local packer=""
  if [ -x "$STAGE_BIN/overpulse-pack-release" ]; then
    packer="$STAGE_BIN/overpulse-pack-release"
  elif [ -x "$HERE/bin/overpulse-pack-release" ]; then
    packer="$HERE/bin/overpulse-pack-release"
  else
    echo "Missing overpulse-pack-release. Run with --stage-only first." >&2
    exit 1
  fi
  if [ -n "$VERSION" ]; then
    OVERPULSE_STAGE_ROOT="$STAGE_DIR" OVERPULSE_RELEASE_OUT="$OUT_DIR" "$packer" "$VERSION"
  else
    OVERPULSE_STAGE_ROOT="$STAGE_DIR" OVERPULSE_RELEASE_OUT="$OUT_DIR" "$packer"
  fi
}

case "$ACTION" in
  stage) install_tools ;;
  pack)  pack_release ;;
  all)   install_tools; pack_release ;;
esac
