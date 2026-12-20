#!/usr/bin/env bash
# Build OverPulse OS v2.6 full ARM64 system image from AOSP source.
#
# Thin entry point around overpulse-src/tools/build-aosp.sh. All staging
# (OverPulse Holo Suite, unified upgrade, Desktop Gaming Edition, Mobile Player,
# Agent Settings, agent master with OverPulsePlayHub/UpdateCache.kt, theme
# fixer and unified makefile merge) lives in one place: tools/build-aosp.sh.
#
# Usage:
#   bash build-overpulse-v2.6.sh [--install-deps] [--stage-only] [--help]
#
# Run this on a Linux x86_64 build machine with about 250 GB free disk
# (400 GB recommended), 32 GB RAM recommended (16 GB works, slow), and JDK 17.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="${OVERPULSE_SRC_DIR:-$ROOT/overpulse-src}"
INSTALL_DEPS=0
STAGE_ONLY=0

fail() { printf 'build-overpulse-v2.6: %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Usage: bash build-overpulse-v2.6.sh [options]

Options:
  --install-deps  Install Ubuntu build packages, JDK 17, repo, and sparse tools.
  --stage-only    Stage the full OverPulse product tree into AOSP_DIR and exit.
                  This includes PlayHub, UpdateCache.kt, and theme/schema fixes.
                  It does not sync or build AOSP.
  -h, --help      Show this help.

Environment:
  AOSP_DIR      AOSP tree folder (default: $HOME/aosp). Use a disk with 250 GB+ free.
  OUT_DIR       Output folder (default: ./dist/aosp-v2.6/andvm).
  IMAGE_NAME    Output name prefix (default: overpulse-os-2.6-a18-arm64).
  AOSP_TAG      AOSP manifest tag (default: android-14.0.0_r1).
  PRODUCT       AOSP product name (default: overpulse_arm64).
  AOSP_RELEASE  AOSP release config (default: trunk_staging).
  AOSP_VARIANT  Build variant: userdebug or user (default: userdebug).
  JOBS          Parallel build jobs (default: nproc).
  OVERPULSE_SKIP_DISK_CHECK=1  Skip the 250 GB disk check.
  OVERPULSE_SKIP_JAVA_CHECK=1  Skip the JDK 17 check for android-14 tags.

Output:
  OUT_DIR/IMAGE_NAME-system.img.xz
  OUT_DIR/IMAGE_NAME-SHA256SUMS

The AndVM image is system-only and has no vbmeta.img. Staging, build and
packing are implemented once in overpulse-src/tools/build-aosp.sh.
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --install-deps) INSTALL_DEPS=1; shift ;;
    --stage-only) STAGE_ONLY=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

[ -d "$SRC" ] || fail "missing source folder: $SRC"
[ -f "$SRC/tools/build-aosp.sh" ] || fail "missing $SRC/tools/build-aosp.sh"

export AOSP_DIR="${AOSP_DIR:-$HOME/aosp}"
export OUT_DIR="${OUT_DIR:-$ROOT/dist/aosp-v2.6/andvm}"
export IMAGE_NAME="${IMAGE_NAME:-overpulse-os-2.6-a18-arm64}"
export AOSP_TAG="${AOSP_TAG:-android-14.0.0_r1}"
export AOSP_MANIFEST_URL="${AOSP_MANIFEST_URL:-https://android.googlesource.com/platform/manifest}"
export PRODUCT="${PRODUCT:-overpulse_arm64}"
export AOSP_RELEASE="${AOSP_RELEASE:-trunk_staging}"
export AOSP_VARIANT="${AOSP_VARIANT:-userdebug}"
export JOBS="${JOBS:-$(nproc 2>/dev/null || echo 4)}"

if [ "$INSTALL_DEPS" = 1 ]; then
  if [ "$(id -u)" = 0 ]; then SUDO=""; else SUDO="sudo"; fi
  $SUDO apt-get update
  $SUDO apt-get install -y git-core gnupg flex bison build-essential zip curl \
    zlib1g-dev libc6-dev-i386 libncurses6 lib32ncurses-dev x11proto-core-dev \
    libx11-dev lib32z1-dev libgl1-mesa-dev libxml2-utils xsltproc unzip fontconfig \
    openjdk-17-jdk python3 xz-utils e2fsprogs util-linux android-sdk-libsparse-utils
  mkdir -p "$HOME/bin"
  if [ ! -x "$HOME/bin/repo" ]; then
    curl -fsSL https://storage.googleapis.com/git-repo-downloads/repo > "$HOME/bin/repo"
    chmod +x "$HOME/bin/repo"
  fi
fi

export PATH="$HOME/bin:$PATH"

if [ "$STAGE_ONLY" = 1 ]; then
  exec bash "$SRC/tools/build-aosp.sh" --stage-only
fi
exec bash "$SRC/tools/build-aosp.sh"
