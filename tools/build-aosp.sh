#!/usr/bin/env bash
# Build the Overpulse OS ARM64 system image from AOSP source.
#
# This script syncs AOSP (Android 14 by default), copies the Overpulse product
# tree into device/overpulse/arm64, runs lunch and "m systemimage", then packs
# the result with tools/make-android-image.sh.
#
# Needs a big Linux x86_64 machine: about 250 GB free disk (400 GB is better),
# 32 GB RAM (16 GB works but is slow), JDK 17, git, repo, curl, python3.
# Read docs/AOSP-BUILD.md first. Env overrides:
#   AOSP_DIR (default $HOME/aosp), AOSP_TAG (android-14.0.0_r1),
#   AOSP_MANIFEST_URL, PRODUCT (overpulse_arm64), AOSP_RELEASE (trunk_staging),
#   AOSP_VARIANT (userdebug), JOBS, OUT_DIR, IMAGE_NAME, OVERPULSE_MIN_DISK_GB,
#   OVERPULSE_SKIP_DISK_CHECK=1, OVERPULSE_SKIP_JAVA_CHECK=1.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"

AOSP_DIR="${AOSP_DIR:-$HOME/aosp}"
AOSP_TAG="${AOSP_TAG:-android-14.0.0_r1}"
AOSP_MANIFEST_URL="${AOSP_MANIFEST_URL:-https://android.googlesource.com/platform/manifest}"
PRODUCT="${PRODUCT:-overpulse_arm64}"
AOSP_RELEASE="${AOSP_RELEASE:-trunk_staging}"
AOSP_VARIANT="${AOSP_VARIANT:-userdebug}"
JOBS="${JOBS:-$(nproc 2>/dev/null || echo 4)}"
OUT_DIR="${OUT_DIR:-$REPO/dist/aosp}"
MIN_DISK_GB="${OVERPULSE_MIN_DISK_GB:-250}"
IMAGE_NAME="${IMAGE_NAME:-overpulse-os-2.5-aosp-arm64}"

die() { printf 'build-aosp: %s\n' "$*" >&2; exit 1; }
note() { printf 'build-aosp: %s\n' "$*"; }

usage() {
  cat <<'EOF'
Usage: tools/build-aosp.sh [--stage-only]

Without options: sync AOSP, stage the device tree, build systemimage and pack
the image set into dist/aosp (or OUT_DIR).

  --stage-only   Only copy the Overpulse product tree and payload files into
                 $AOSP_DIR/device/overpulse/arm64 and exit. Useful to check
                 paths before a long build.
  -h, --help     Show this help.

Read docs/AOSP-BUILD.md for requirements and environment variables.
EOF
}

STAGE_ONLY=0
case "${1:-}" in
  "") ;;
  --stage-only) STAGE_ONLY=1 ;;
  -h|--help) usage; exit 0 ;;
  *) die "unknown option: $1 (try --help)" ;;
esac

for t in git python3 curl tar; do
  command -v "$t" >/dev/null 2>&1 || die "missing tool: $t"
done
REPO_BIN="$(command -v repo 2>/dev/null || true)"
if [ -z "$REPO_BIN" ] && [ -x "$HOME/bin/repo" ]; then REPO_BIN="$HOME/bin/repo"; fi
if [ "$STAGE_ONLY" = 0 ] && [ -z "$REPO_BIN" ]; then
  die "repo not found. Install it: mkdir -p ~/bin && curl https://storage.googleapis.com/git-repo-downloads/repo > ~/bin/repo && chmod +x ~/bin/repo && export PATH=\"\$HOME/bin:\$PATH\""
fi

PARENT="$AOSP_DIR"
while [ ! -d "$PARENT" ]; do
  NEXT="$(dirname "$PARENT")"
  [ "$NEXT" != "$PARENT" ] || break
  PARENT="$NEXT"
done
AVAIL_GB="$(df -Pk "$PARENT" 2>/dev/null | awk 'NR==2 {print int($4/1024/1024)}')"
AVAIL_GB="${AVAIL_GB:-0}"

if [ "$STAGE_ONLY" = 0 ]; then
  if [ "${OVERPULSE_SKIP_DISK_CHECK:-0}" != 1 ] && [ "$AVAIL_GB" -lt "$MIN_DISK_GB" ]; then
    die "only ${AVAIL_GB} GB free under $PARENT; AOSP needs about ${MIN_DISK_GB} GB. Set AOSP_DIR to a larger disk or OVERPULSE_SKIP_DISK_CHECK=1 to bypass."
  fi
  command -v java >/dev/null 2>&1 || die "java not found. Install openjdk-17-jdk."
  case "$AOSP_TAG" in
    android-14*)
      JAVA_VER="$(java -version 2>&1 | awk -F'"' '/version/ {print $2; exit}')"
      JAVA_MAJOR="${JAVA_VER%%.*}"
      if [ "$JAVA_MAJOR" != 17 ] && [ "${OVERPULSE_SKIP_JAVA_CHECK:-0}" != 1 ]; then
        die "AOSP 14 needs JDK 17 (found '${JAVA_VER:-unknown}'). Install openjdk-17-jdk and set JAVA_HOME, or set OVERPULSE_SKIP_JAVA_CHECK=1."
      fi
      ;;
  esac
fi

stage_device_tree() {
  local dst="$AOSP_DIR/device/overpulse/arm64"
  local pre="$dst/prebuilt"
  local f
  mkdir -p "$AOSP_DIR/device/overpulse"
  rm -rf "$dst"
  cp -R "$REPO/device/overpulse/arm64" "$dst" || die "cannot copy device tree to $dst"
  rm -rf "$pre"
  mkdir -p "$pre/overpulse-os/hub-ui"
  cp "$REPO/device/overpulse/arm64/overpulse.rc" "$pre/overpulse.rc" || die "cannot stage overpulse.rc"
  for f in aicore-android.sh aicore-pc.sh android-worker.sh apply-overpulse-tier.sh \
           bgworker.sh boot-hook.sh install.sh overpulse-all-in.sh overpulse-auto-repair.sh \
           overpulse-autocheck.sh overpulse-startup.sh overpulse-tier-early.sh \
           PROBLEMS-AND-FIXES.md README.md setup.sh SHA256SUMS start.sh uninstall.sh; do
    [ -f "$REPO/$f" ] || die "missing repo file: $f"
    cp "$REPO/$f" "$pre/overpulse-os/$f" || die "cannot stage $f"
  done
  cp "$REPO/bin/overpulse-hub-ui" "$pre/overpulse-os/overpulse-hub-ui" || die "cannot stage hub launcher"
  cp "$REPO/bin/overpulse-hub-scan" "$pre/overpulse-os/overpulse-hub-scan" || die "cannot stage hub scanner"
  cp "$REPO/bin/overpulse-supervisor" "$pre/overpulse-os/overpulse-supervisor" || die "cannot stage crash supervisor"
  cp "$REPO/hub-ui/server.py" "$REPO/hub-ui/index.html" "$pre/overpulse-os/hub-ui/" || die "cannot stage hub-ui"
  note "staged device tree and payload in $dst"
}

stage_device_tree

if [ "$STAGE_ONLY" = 1 ]; then
  note "stage-only done; nothing was synced or built"
  exit 0
fi

mkdir -p "$AOSP_DIR"
if [ ! -d "$AOSP_DIR/.repo" ]; then
  note "repo init ($AOSP_TAG)"
  ( cd "$AOSP_DIR" && "$REPO_BIN" init -u "$AOSP_MANIFEST_URL" -b "$AOSP_TAG" ) || die "repo init failed"
fi
note "repo sync -c -j$JOBS (downloads about 80-100 GB; can take hours)"
( cd "$AOSP_DIR" && "$REPO_BIN" sync -c -j"$JOBS" --force-sync --no-clone-bundle ) || die "repo sync failed"
stage_device_tree

note "lunch ${PRODUCT}-${AOSP_RELEASE}-${AOSP_VARIANT}"
cd "$AOSP_DIR"
set +u
# shellcheck disable=SC1091
source build/envsetup.sh || die "could not source build/envsetup.sh"
lunch "${PRODUCT}-${AOSP_RELEASE}-${AOSP_VARIANT}" || die "lunch failed"
set -u

note "building systemimage with $JOBS jobs"
m -j"$JOBS" systemimage || die "AOSP build failed"

SYS="$AOSP_DIR/out/target/product/$PRODUCT/system.img"
[ -f "$SYS" ] || die "AOSP finished but $SYS is missing"

AVBTOOL="${AVBTOOL:-$AOSP_DIR/external/avb/avbtool.py}"
if [ ! -f "$AVBTOOL" ]; then
  die "avbtool.py not found at $AVBTOOL; set AVBTOOL or use --no-vbmeta path in docs"
fi
note "packing AOSP system image into $OUT_DIR"
AVBTOOL="$AVBTOOL" bash "$HERE/make-android-image.sh" --no-inject --zip \
  --out-dir "$OUT_DIR" --name "$IMAGE_NAME" "$SYS" || die "packing failed"

note "done: $OUT_DIR/$IMAGE_NAME-system.img"
note "flash steps: docs/FLASHING.md; hardware tests: docs/TESTING.md"
