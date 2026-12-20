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
#   AOSP_VARIANT (userdebug), JOBS, OUT_DIR,
#   IMAGE_NAME (overpulse-os-2.6-a18-arm64), OVERPULSE_MIN_DISK_GB,
#   OVERPULSE_SKIP_DISK_CHECK=1, OVERPULSE_SKIP_JAVA_CHECK=1,
#   OVERPULSE_SKIP_PACK=1 (leave system.img for the workflow repack step).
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
IMAGE_NAME="${IMAGE_NAME:-overpulse-os-2.6-a18-arm64}"

STAGING_HOME="$(mktemp -d "${TMPDIR:-/tmp}/overpulse-aosp-stage.XXXXXX")"
cleanup_staging() { [ -n "${STAGING_HOME:-}" ] && rm -rf "$STAGING_HOME"; }
trap cleanup_staging EXIT

die() { printf 'build-aosp: %s\n' "$*" >&2; exit 1; }
note() { printf 'build-aosp: %s\n' "$*"; }

run_with_overpulse_env() {
  (
    export HOME="$STAGING_HOME"
    export OVERPULSE_STAGE_ROOT="$STAGING_HOME/overpulse-os-stage"
    export OVERPULSE_BIN_DIR="$STAGING_HOME/bin"
    export OVERPULSE_CFG_DIR="$STAGING_HOME/.config/overpulse"
    export OVERPULSE_AICORE_DIR="$STAGING_HOME/.config/overpulse/aicore"
    export OVERPULSE_STATE_DIR="$STAGING_HOME/.local/state/overpulse"
    export OVERPULSE_WORKLOAD_LOCK="$STAGING_HOME/.local/state/aicore/active_workload"
    export OVERPULSE_SLOTS_JSON="$STAGING_HOME/.local/share/aicore/slots.json"
    export OVERPULSE_RELEASE_OUT="$STAGING_HOME/overpulse-releases"
    export OVERPULSE_REPO_ROOT="$REPO"
    export OVERPULSE_VERSION="${OVERPULSE_VERSION:-2.6}"
    export AOSP_ROOT="$AOSP_DIR"
    "$@"
  )
}

usage() {
  cat <<'EOF'
Usage: tools/build-aosp.sh [--stage-only]

Without options: sync AOSP, stage the device tree, build systemimage and pack
the image set into dist/aosp (or OUT_DIR).

  --stage-only   Only copy the Overpulse product tree and payload files into
                 $AOSP_DIR/device/overpulse/arm64, generate the OverPulse Holo
                 Suite, unified upgrade, Desktop Gaming Edition, Mobile Player,
                 Agent Settings, agent master (PlayHub + UpdateCache.kt), and run
                 the theme/schema fixer, then exit.
                 Useful to check paths before a long build.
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
  cp "$REPO/bin/overpulse-pc-launch" "$pre/overpulse-os/overpulse-pc-launch" || die "cannot stage pc launcher"
  cp "$REPO/bin/overpulse-upgrade-manager" "$pre/overpulse-os/overpulse-upgrade-manager" || die "cannot stage upgrade manager"
  cp "$REPO/bin/overpulse-dev-doctor" "$pre/overpulse-os/overpulse-dev-doctor" || die "cannot stage dev doctor"
  cp "$REPO/bin/overpulse-dev-profile" "$pre/overpulse-os/overpulse-dev-profile" || die "cannot stage dev profile"
  cp "$REPO/bin/overpulse-os-package" "$pre/overpulse-os/overpulse-os-package" || die "cannot stage os packager"
  cp "$REPO/bin/overpulse-os-patch" "$pre/overpulse-os/overpulse-os-patch" || die "cannot stage os patch tool"
  cp "$REPO/bin/overpulse-super-optimize" "$pre/overpulse-os/overpulse-super-optimize" || die "cannot stage super optimize tool"
  cp "$REPO/bin/overpulse-layout-patch" "$pre/overpulse-os/overpulse-layout-patch" || die "cannot stage layout patch tool"
  cp "$REPO/bin/overpulse-hub-tune" "$pre/overpulse-os/overpulse-hub-tune" || die "cannot stage overpulse-hub-tune"
  cp "$REPO/bin/overpulse-su-gate" "$pre/overpulse-os/overpulse-su-gate" || die "cannot stage overpulse-su-gate"
  cp "$REPO/bin/overpulse-map-helper" "$pre/overpulse-os/overpulse-map-helper" || die "cannot stage overpulse-map-helper"
  cp "$REPO/bin/overpulse-camera-helper" "$pre/overpulse-os/overpulse-camera-helper" || die "cannot stage overpulse-camera-helper"
  cp "$REPO/bin/overpulse-device-care" "$pre/overpulse-os/overpulse-device-care" || die "cannot stage overpulse-device-care"
  cp "$REPO/bin/overpulse-opencode" "$pre/overpulse-os/overpulse-opencode" || die "cannot stage overpulse-opencode"
  cp "$REPO/bin/overpulse-agent-save-key" "$pre/overpulse-os/overpulse-agent-save-key" || die "cannot stage agent key helper"
  chmod 0755 "$pre/overpulse-os/overpulse-agent-save-key" || die "cannot make agent key helper executable"
  cp "$REPO/bin/overpulse-ultron-server" "$pre/overpulse-os/overpulse-ultron-server" || die "cannot stage Ultron server launcher"
  chmod 0755 "$pre/overpulse-os/overpulse-ultron-server" || die "cannot make Ultron server launcher executable"
  cp "$REPO/bin/overpulse-bg-ai" "$pre/overpulse-os/overpulse-bg-ai" || die "cannot stage overpulse-bg-ai"
  cp "$REPO/bin/overpulse-ai-fast" "$pre/overpulse-os/overpulse-ai-fast" || die "cannot stage overpulse-ai-fast"
  cp "$REPO/bin/overpulse-ai-slot" "$pre/overpulse-os/overpulse-ai-slot" || die "cannot stage overpulse-ai-slot"
  cp "$REPO/bin/overpulse-mood-drawer" "$pre/overpulse-os/overpulse-mood-drawer" || die "cannot stage overpulse-mood-drawer"
  cp "$REPO/bin/overpulse-nav-circle" "$pre/overpulse-os/overpulse-nav-circle" || die "cannot stage overpulse-nav-circle"
  cp "$REPO/bin/overpulse-ultron" "$pre/overpulse-os/overpulse-ultron" || die "cannot stage overpulse-ultron"
  cp "$REPO/bin/overpulse-profile-pack" "$pre/overpulse-os/overpulse-profile-pack" || die "cannot stage overpulse-profile-pack"
  cp "$REPO/bin/overpulse-game-handoff" "$pre/overpulse-os/overpulse-game-handoff" || die "cannot stage overpulse-game-handoff"
  cp "$REPO/bin/overpulse-snapshot" "$pre/overpulse-os/overpulse-snapshot" || die "cannot stage overpulse-snapshot"
  cp "$REPO/bin/overpulse-self-heal" "$pre/overpulse-os/overpulse-self-heal" || die "cannot stage overpulse-self-heal"
  cp "$REPO/bin/overpulse-bench-loop" "$pre/overpulse-os/overpulse-bench-loop" || die "cannot stage overpulse-bench-loop"
  cp "$REPO/bin/overpulse-recipe" "$pre/overpulse-os/overpulse-recipe" || die "cannot stage overpulse-recipe"
  cp "$REPO/bin/overpulse-plugin" "$pre/overpulse-os/overpulse-plugin" || die "cannot stage overpulse-plugin"
  cp "$REPO/bin/overpulse-sandbox" "$pre/overpulse-os/overpulse-sandbox" || die "cannot stage overpulse-sandbox"
  mkdir -p "$pre/overpulse-os/config/overpulse"
  cp "$REPO/config/overpulse/stack-versions.json" "$pre/overpulse-os/config/overpulse/stack-versions.json" || die "cannot stage stack-versions.json"
  cp "$REPO/config/overpulse/agent-settings.env" "$pre/overpulse-os/config/overpulse/agent-settings.env" || die "cannot stage agent-settings.env"
  cp "$REPO/config/overpulse/obtainium-apps.json" "$pre/overpulse-os/config/overpulse/obtainium-apps.json" || die "cannot stage obtainium-apps.json"
  cp "$REPO/config/overpulse/privacy-net.conf" "$pre/overpulse-os/config/overpulse/privacy-net.conf" || die "cannot stage privacy-net.conf"
  cp "$REPO/config/overpulse/gaming-profiles.json" "$pre/overpulse-os/config/overpulse/gaming-profiles.json" || die "cannot stage gaming-profiles.json"
  cp "$REPO/config/overpulse/layout-modes.json" "$pre/overpulse-os/config/overpulse/layout-modes.json" || die "cannot stage layout-modes.json"
  cp "$REPO/config/overpulse/keymap-cpugpu-hub.json" "$pre/overpulse-os/config/overpulse/keymap-cpugpu-hub.json" || die "cannot stage keymap-cpugpu-hub.json"
  cp "$REPO/config/overpulse/device-care.json" "$pre/overpulse-os/config/overpulse/device-care.json" || die "cannot stage device-care.json"
  cp "$REPO/config/overpulse/maps-sources.json" "$pre/overpulse-os/config/overpulse/maps-sources.json" || die "cannot stage maps-sources.json"
  cp "$REPO/config/overpulse/camera-ai.json" "$pre/overpulse-os/config/overpulse/camera-ai.json" || die "cannot stage camera-ai.json"
  cp "$REPO/config/overpulse/os_modes.json" "$pre/overpulse-os/config/overpulse/os_modes.json" || die "cannot stage os_modes.json"
  cp "$REPO/config/overpulse/modes.json" "$pre/overpulse-os/config/overpulse/modes.json" || die "cannot stage modes.json"
  mkdir -p "$pre/overpulse-os/config/overpulse/opencode"
  cp "$REPO/config/overpulse/background-ai-roles.json" "$pre/overpulse-os/config/overpulse/background-ai-roles.json" || die "cannot stage background-ai-roles.json"
  cp "$REPO/config/overpulse/first-boot.json" "$pre/overpulse-os/config/overpulse/first-boot.json" || die "cannot stage first-boot.json"
  cp "$REPO/config/overpulse/ai-slots.json" "$pre/overpulse-os/config/overpulse/ai-slots.json" || die "cannot stage ai-slots.json"
  cp "$REPO/config/overpulse/lockscreen-assistant.json" "$pre/overpulse-os/config/overpulse/lockscreen-assistant.json" || die "cannot stage lockscreen-assistant.json"
  cp "$REPO/config/overpulse/mood-lockscreen.json" "$pre/overpulse-os/config/overpulse/mood-lockscreen.json" || die "cannot stage mood-lockscreen.json"
  cp "$REPO/config/overpulse/nav-circle.json" "$pre/overpulse-os/config/overpulse/nav-circle.json" || die "cannot stage nav-circle.json"
  cp "$REPO/config/overpulse/command-center.json" "$pre/overpulse-os/config/overpulse/command-center.json" || die "cannot stage command-center.json"
  cp "$REPO/config/overpulse/desktop.json" "$pre/overpulse-os/config/overpulse/desktop.json" || die "cannot stage desktop.json"
  cp "$REPO/config/overpulse/stack-versions-2026.json" "$pre/overpulse-os/config/overpulse/stack-versions-2026.json" || die "cannot stage stack-versions-2026.json"
  cp "$REPO/config/overpulse/llama-fast-flags.env" "$pre/overpulse-os/config/overpulse/llama-fast-flags.env" || die "cannot stage llama-fast-flags.env"
  cp "$REPO/config/overpulse/opencode/opencode.json" "$pre/overpulse-os/config/overpulse/opencode/opencode.json" || die "cannot stage opencode.json"
  cp "$REPO/hub-ui/server.py" "$REPO/hub-ui/index.html" "$REPO/hub-ui/mood_state.py" "$pre/overpulse-os/hub-ui/" || die "cannot stage hub-ui"
  note "staged device tree and payload in $dst"
}

stage_holo_suite() {
  [ -f "$REPO/overpulse-holo-ui-upgrade.sh" ] || die "missing repo file: overpulse-holo-ui-upgrade.sh"
  AOSP_ROOT="$AOSP_DIR" bash "$REPO/overpulse-holo-ui-upgrade.sh" apply \
    || die "cannot stage OverPulse Holo Suite"
  note "staged OverPulse Holo Suite in $AOSP_DIR/packages/apps/OverPulseHoloSuite and $AOSP_DIR/device/overpulse/common"
}

stage_unified_upgrade() {
  [ -f "$REPO/overpulse-unified-master-upgrade.sh" ] || die "missing repo file: overpulse-unified-master-upgrade.sh"
  OVERPULSE_SKIP_USER_SPACE=1 AOSP_ROOT="$AOSP_DIR" bash "$REPO/overpulse-unified-master-upgrade.sh" apply \
    || die "cannot stage unified master upgrade"
  note "staged unified master upgrade (auto-probe, Ultron orb, PC compat bridge) in $AOSP_DIR/device/overpulse/common"
}

stage_desktop_master() {
  [ -f "$REPO/overpulse-desktop-master.sh" ] || die "missing repo file: overpulse-desktop-master.sh"
  AOSP_ROOT="$AOSP_DIR" bash "$REPO/overpulse-desktop-master.sh" apply \
    || die "cannot stage OverPulse Desktop Gaming Edition"
  note "staged OverPulse Desktop Gaming Edition in $AOSP_DIR/vendor/overpulse/packages/apps/OverPulseDesktop and $AOSP_DIR/device/overpulse/common/overpulse_desktop.mk"
}

stage_player_master() {
  [ -f "$REPO/overpulse-player-master.sh" ] || die "missing repo file: overpulse-player-master.sh"
  AOSP_ROOT="$AOSP_DIR" bash "$REPO/overpulse-player-master.sh" apply \
    || die "cannot stage OverPulse Mobile Player"
  note "staged OverPulse Mobile Player in $AOSP_DIR/packages/apps/OverPulsePlayer"
}

stage_agent_settings() {
  local require_systemui="${1:-0}"
  [ -f "$REPO/overpulse-agent-settings-master.sh" ] || die "missing repo file: overpulse-agent-settings-master.sh"
  OVERPULSE_REQUIRE_SYSTEMUI="$require_systemui" AOSP_ROOT="$AOSP_DIR" \
    bash "$REPO/overpulse-agent-settings-master.sh" \
    || die "cannot stage OverPulse Agent Settings"
  note "staged OverPulse Agent Settings in $AOSP_DIR/packages/apps/OverPulseAgentSettings, device/overpulse/common/sepolicy, and SystemUI loopback config"
}

stage_agent_master() {
  [ -f "$REPO/overpulse-agent-master.sh" ] || die "missing repo file: overpulse-agent-master.sh"
  [ -f "$REPO/tools/merge-unified-mk.py" ] || die "missing repo file: tools/merge-unified-mk.py"
  run_with_overpulse_env bash "$REPO/overpulse-agent-master.sh" \
    || die "cannot stage OverPulse agent master (PlayHub/UpdateCache.kt)"
  local playhub="$AOSP_DIR/vendor/overpulse/packages/apps/OverPulsePlayHub"
  local common="$AOSP_DIR/device/overpulse/common"
  [ -s "$playhub/src/com/overpulse/playhub/MainActivity.kt" ] || die "agent master did not generate PlayHub MainActivity.kt"
  [ -s "$playhub/src/com/overpulse/playhub/UpdateCache.kt" ] || die "agent master did not generate PlayHub UpdateCache.kt"
  [ -x "$common/bin/overpulse-first-boot" ] || die "agent master did not stage overpulse-first-boot"
  cmp -s "$REPO/bin/overpulse-first-boot" "$common/bin/overpulse-first-boot" \
    || die "staged overpulse-first-boot differs from canonical repo copy"
  cmp -s "$REPO/bin/overpulse-set-home" "$common/bin/overpulse-set-home" \
    || die "staged overpulse-set-home differs from canonical repo copy"
  cmp -s "$REPO/bin/overpulse-fetch-models.sh" "$common/bin/overpulse-fetch-models.sh" \
    || die "staged overpulse-fetch-models.sh differs from canonical repo copy"
  local prebuilt="$AOSP_DIR/device/overpulse/arm64/prebuilt/overpulse-os"
  if [ -f "$REPO/hub-ui/index.html" ] && [ -f "$prebuilt/hub-ui/index.html" ]; then
    install -m 0644 "$REPO/hub-ui/index.html" "$prebuilt/hub-ui/index.html"
  fi
  if [ -f "$REPO/overpulse-all-in.sh" ] && [ -f "$prebuilt/overpulse-all-in.sh" ]; then
    install -m 0755 "$REPO/overpulse-all-in.sh" "$prebuilt/overpulse-all-in.sh"
  fi
  note "staged agent master (OverPulsePlayHub, UpdateCache.kt, canonical tools) and merged overpulse_unified.mk"
}

stage_theme_schema_fixer() {
  [ -f "$REPO/overpulse-theme-schema-fixer.sh" ] || die "missing repo file: overpulse-theme-schema-fixer.sh"
  local report="$STAGING_HOME/theme-fixer.json"
  run_with_overpulse_env bash "$REPO/overpulse-theme-schema-fixer.sh" --apply > "$report" \
    || { [ -f "$report" ] && sed -n '1,120p' "$report" >&2; die "theme/schema fixer failed"; }
  python3 - "$report" <<'PY' || die "theme/schema fixer did not pass"
import json, sys
result = json.load(open(sys.argv[1], encoding="utf-8"))
if result.get("result") != "PASS" or result.get("finding_count") != 0:
    raise SystemExit("theme/schema fixer did not pass: " + json.dumps(result)[:1200])
print("build-aosp: theme/schema fixer: PASS")
PY
  local stage="$STAGING_HOME/overpulse-os-stage"
  local cfg="$AOSP_DIR/device/overpulse/common/config"
  local common="$AOSP_DIR/device/overpulse/common"
  mkdir -p "$cfg/aicore" "$cfg/desktop" "$common/bin"
  local rel
  for rel in \
    hub-manifest.json \
    dex-parity.json \
    control-center.json \
    audio-eq.json \
    desktop/dex-parity.json \
    aicore/slots.json \
    ai-slots.json; do
    [ -f "$stage/system/etc/overpulse/$rel" ] || die "theme fixer stage missing: $rel"
  done
  install -m 0644 "$stage/system/etc/overpulse/hub-manifest.json" "$cfg/hub-manifest.json"
  install -m 0644 "$stage/system/etc/overpulse/dex-parity.json" "$cfg/dex-parity.json"
  install -m 0644 "$stage/system/etc/overpulse/control-center.json" "$cfg/control-center.json"
  install -m 0644 "$stage/system/etc/overpulse/audio-eq.json" "$cfg/audio-eq.json"
  install -m 0644 "$stage/system/etc/overpulse/desktop/dex-parity.json" "$cfg/desktop/dex-parity.json"
  install -m 0644 "$stage/system/etc/overpulse/aicore/slots.json" "$cfg/aicore/slots.json"
  install -m 0644 "$stage/system/etc/overpulse/ai-slots.json" "$cfg/aicore/ai-slots.json"
  local tool base
  for tool in "$stage/system/bin"/overpulse-*; do
    [ -f "$tool" ] || continue
    base="$(basename "$tool")"
    case "$base" in
      cloud-keys.env|play-certification.json) continue ;;
    esac
    install -m 0755 "$tool" "$common/bin/$base"
  done
  if find "$common" \( -name 'cloud-keys.env' -o -name 'play-certification.json' \) -print -quit | grep -q .; then
    die "secret-named file staged into AOSP device tree"
  fi
  if grep -qF 'play-certification.json:' "$common/overpulse_unified.mk"; then
    die "overpulse_unified.mk must not copy play-certification.json"
  fi
  cmp -s "$REPO/bin/overpulse-first-boot" "$common/bin/overpulse-first-boot" \
    || die "theme/schema fixer altered canonical overpulse-first-boot"
  note "theme/schema fixer PASS; copied repaired configs and tools into $common"
}

stage_all() {
  local require_systemui="${1:-0}"
  stage_device_tree
  stage_holo_suite
  stage_unified_upgrade
  stage_desktop_master
  stage_player_master
  stage_agent_settings "$require_systemui"
  stage_agent_master
  stage_theme_schema_fixer
}

stage_all 0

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
stage_all 1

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

if [ "${OVERPULSE_SKIP_PACK:-0}" = "1" ]; then
  note "OVERPULSE_SKIP_PACK=1: leaving $SYS for the workflow final repack step"
  exit 0
fi

AVBTOOL="${AVBTOOL:-$AOSP_DIR/external/avb/avbtool.py}"
if [ ! -f "$AVBTOOL" ]; then
  die "avbtool.py not found at $AVBTOOL; set AVBTOOL or use --no-vbmeta path in docs"
fi
note "packing AOSP system image into $OUT_DIR (AndVM .img.xz, no vbmeta)"
AVBTOOL="$AVBTOOL" bash "$HERE/make-android-image.sh" --no-inject --no-vbmeta --xz \
  --out-dir "$OUT_DIR" --name "$IMAGE_NAME" "$SYS" || die "packing failed"

note "done: $OUT_DIR/$IMAGE_NAME-system.img.xz"
note "flash steps: docs/FLASHING.md; hardware tests: docs/TESTING.md"
