#!/usr/bin/env bash
# Check that the AOSP product makefile only lists real Overpulse files and
# that tools/build-aosp.sh stages them. Catches typos before a long build.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
MK="$REPO/device/overpulse/arm64/overpulse_arm64.mk"
BUILD="$REPO/tools/build-aosp.sh"
HOLO="$REPO/overpulse-holo-ui-upgrade.sh"
UNIFIED="$REPO/overpulse-unified-master-upgrade.sh"
DESKTOP="$REPO/overpulse-desktop-master.sh"
PLAYER="$REPO/overpulse-player-master.sh"
AGENT_SETTINGS="$REPO/overpulse-agent-settings-master.sh"
AGENT_MASTER="$REPO/overpulse-agent-master.sh"
THEME_FIXER="$REPO/overpulse-theme-schema-fixer.sh"
MERGE_HELPER="$REPO/tools/merge-unified-mk.py"
FIRST_BOOT="$REPO/bin/overpulse-first-boot"

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
[ -f "$MK" ] || fail "missing $MK"
[ -f "$BUILD" ] || fail "missing $BUILD"
[ -f "$HOLO" ] || fail "missing $HOLO"
[ -f "$UNIFIED" ] || fail "missing $UNIFIED"
[ -f "$DESKTOP" ] || fail "missing $DESKTOP"
[ -f "$PLAYER" ] || fail "missing $PLAYER"
[ -f "$AGENT_SETTINGS" ] || fail "missing $AGENT_SETTINGS"
[ -f "$AGENT_MASTER" ] || fail "missing $AGENT_MASTER"
[ -f "$THEME_FIXER" ] || fail "missing $THEME_FIXER"
[ -f "$MERGE_HELPER" ] || fail "missing $MERGE_HELPER"
[ -s "$FIRST_BOOT" ] || fail "missing $FIRST_BOOT"
[ -f "$REPO/device/overpulse/arm64/AndroidProducts.mk" ] || fail "missing AndroidProducts.mk"
[ -f "$REPO/device/overpulse/arm64/BoardConfig.mk" ] || fail "missing BoardConfig.mk"
[ -f "$REPO/device/overpulse/arm64/overpulse.rc" ] || fail "missing overpulse.rc"

grep -q 'overpulse_arm64.mk' "$REPO/device/overpulse/arm64/AndroidProducts.mk" \
  || fail "AndroidProducts.mk does not list overpulse_arm64.mk"
grep -q '^service overpulse /system/bin/sh /system/opt/overpulse-os/boot-hook.sh$' \
  "$REPO/device/overpulse/arm64/overpulse.rc" || fail "overpulse.rc service line is wrong"
grep -q '^service overpulse-tier /system/bin/sh /system/opt/overpulse-os/overpulse-tier-early.sh$' \
  "$REPO/device/overpulse/arm64/overpulse.rc" || fail "overpulse.rc early tier service line is wrong"
grep -q '^    seclabel u:r:shell:s0$' \
  "$REPO/device/overpulse/arm64/overpulse.rc" || fail "overpulse.rc is missing explicit shell seclabel"
bash "$HERE/validate-init-rc.sh" "$REPO/device/overpulse/arm64/overpulse.rc" >/dev/null \
  || fail "overpulse.rc failed init rc validation"
grep -q 'overpulse.rc:\$(TARGET_COPY_OUT_SYSTEM)/etc/init/overpulse.rc' "$MK" \
  || fail "product mk does not install overpulse.rc into /system/etc/init"
grep -qF 'inherit-product, device/overpulse/common/overpulse_holo.mk' "$MK" \
  || fail "overpulse_arm64.mk does not inherit device/overpulse/common/overpulse_holo.mk"
grep -qF 'inherit-product, device/overpulse/common/overpulse_unified.mk' "$MK" \
  || fail "overpulse_arm64.mk does not inherit device/overpulse/common/overpulse_unified.mk"
grep -qF 'inherit-product, device/overpulse/common/overpulse_desktop.mk' "$MK" \
  || fail "overpulse_arm64.mk does not inherit device/overpulse/common/overpulse_desktop.mk"
grep -qF 'overpulse-holo-ui-upgrade.sh' "$BUILD" \
  || fail "tools/build-aosp.sh does not run overpulse-holo-ui-upgrade.sh"
grep -qF 'stage_holo_suite' "$BUILD" \
  || fail "tools/build-aosp.sh does not stage the OverPulse Holo Suite"
grep -qF 'overpulse-unified-master-upgrade.sh' "$BUILD" \
  || fail "tools/build-aosp.sh does not run overpulse-unified-master-upgrade.sh"
grep -qF 'stage_unified_upgrade' "$BUILD" \
  || fail "tools/build-aosp.sh does not stage the unified master upgrade"
grep -qF 'overpulse-desktop-master.sh' "$BUILD" \
  || fail "tools/build-aosp.sh does not run overpulse-desktop-master.sh"
grep -qF 'stage_desktop_master' "$BUILD" \
  || fail "tools/build-aosp.sh does not stage the OverPulse Desktop Gaming Edition"
grep -qF 'overpulse-player-master.sh' "$BUILD" \
  || fail "tools/build-aosp.sh does not run overpulse-player-master.sh"
grep -qF 'stage_player_master' "$BUILD" \
  || fail "tools/build-aosp.sh does not stage the OverPulse Mobile Player"
grep -qF 'overpulse-agent-settings-master.sh' "$BUILD" \
  || fail "tools/build-aosp.sh does not run overpulse-agent-settings-master.sh"
grep -qF 'stage_agent_settings' "$BUILD" \
  || fail "tools/build-aosp.sh does not stage OverPulse Agent Settings"
grep -qF 'overpulse-agent-master.sh' "$BUILD" \
  || fail "tools/build-aosp.sh does not run overpulse-agent-master.sh"
grep -qF 'stage_agent_master' "$BUILD" \
  || fail "tools/build-aosp.sh does not stage the agent master (PlayHub/UpdateCache.kt)"
grep -qF 'UpdateCache.kt' "$BUILD" \
  || fail "tools/build-aosp.sh does not verify UpdateCache.kt"
grep -qF 'overpulse-theme-schema-fixer.sh' "$BUILD" \
  || fail "tools/build-aosp.sh does not run overpulse-theme-schema-fixer.sh"
grep -qF 'stage_theme_schema_fixer' "$BUILD" \
  || fail "tools/build-aosp.sh does not stage the theme/schema fixer"
grep -qF 'stage_all 0' "$BUILD" || fail "tools/build-aosp.sh does not run stage_all in stage-only mode"
grep -qF 'stage_all 1' "$BUILD" || fail "tools/build-aosp.sh does not run stage_all before the build"
grep -qF -- '--no-inject --no-vbmeta --xz' "$BUILD" \
  || fail "tools/build-aosp.sh does not pack AndVM .img.xz with --no-inject --no-vbmeta --xz"
grep -qF 'IMAGE_NAME="${IMAGE_NAME:-overpulse-os-2.6-a18-arm64}"' "$BUILD" \
  || fail "tools/build-aosp.sh default IMAGE_NAME is not overpulse-os-2.6-a18-arm64"
# Staging order: agent master + theme fixer must run after the unified base and
# before the build stage call.
agent_line="$(grep -n '^  stage_agent_master$' "$BUILD" | head -n 1 | cut -d: -f1)"
theme_line="$(grep -n '^  stage_theme_schema_fixer$' "$BUILD" | head -n 1 | cut -d: -f1)"
unified_line="$(grep -n '^  stage_unified_upgrade$' "$BUILD" | head -n 1 | cut -d: -f1)"
[ -n "$agent_line" ] && [ -n "$theme_line" ] && [ -n "$unified_line" ] \
  || fail "tools/build-aosp.sh stage_all order is incomplete"
[ "$unified_line" -lt "$agent_line" ] && [ "$agent_line" -lt "$theme_line" ] \
  || fail "tools/build-aosp.sh must run unified, then agent master, then theme fixer"
# Neither writer may overwrite overpulse_unified.mk wholesale; both must merge.
grep -qF 'tools/merge-unified-mk.py' "$AGENT_MASTER" \
  || fail "overpulse-agent-master.sh does not merge overpulse_unified.mk"
grep -qF 'merge-unified-mk.py' "$UNIFIED" \
  || fail "overpulse-unified-master-upgrade.sh does not merge overpulse_unified.mk"
if grep -qF '> "$DEVICE_COMMON/overpulse_unified.mk"' "$AGENT_MASTER" "$UNIFIED"; then
  fail "an OverPulse master still overwrites overpulse_unified.mk wholesale"
fi
grep -qF 'copy_canonical_bin "overpulse-first-boot"' "$AGENT_MASTER" \
  || fail "overpulse-agent-master.sh does not copy the canonical first-boot seeder"
grep -qF 'copy_canonical_bin "overpulse-set-home"' "$AGENT_MASTER" \
  || fail "overpulse-agent-master.sh does not copy canonical overpulse-set-home"
grep -qF 'copy_canonical_bin "overpulse-fetch-models.sh"' "$AGENT_MASTER" \
  || fail "overpulse-agent-master.sh does not copy canonical overpulse-fetch-models.sh"
grep -qF 'overpulse-fetch-models.sh' "$FIRST_BOOT" \
  || fail "overpulse-first-boot does not seed canonical overpulse-fetch-models.sh"
grep -qF 'overpulse-set-home' "$FIRST_BOOT" \
  || fail "overpulse-first-boot does not seed canonical overpulse-set-home"
if grep -qF '> "$DEVICE_COMMON/config/play-certification.json"' "$UNIFIED"; then
  fail "overpulse-unified-master-upgrade.sh still stages play-certification.json into the image"
fi

count=0
while IFS= read -r rel; do
  [ -n "$rel" ] || continue
  case "$rel" in
    overpulse.rc) src="$REPO/device/overpulse/arm64/overpulse.rc" ;;
    overpulse-os/overpulse-hub-ui) src="$REPO/bin/overpulse-hub-ui" ;;
    overpulse-os/overpulse-hub-scan) src="$REPO/bin/overpulse-hub-scan" ;;
    overpulse-os/overpulse-supervisor) src="$REPO/bin/overpulse-supervisor" ;;
    overpulse-os/overpulse-pc-launch) src="$REPO/bin/overpulse-pc-launch" ;;
    overpulse-os/overpulse-upgrade-manager) src="$REPO/bin/overpulse-upgrade-manager" ;;
    overpulse-os/overpulse-dev-doctor) src="$REPO/bin/overpulse-dev-doctor" ;;
    overpulse-os/overpulse-dev-profile) src="$REPO/bin/overpulse-dev-profile" ;;
    overpulse-os/overpulse-os-package) src="$REPO/bin/overpulse-os-package" ;;
    overpulse-os/overpulse-os-patch) src="$REPO/bin/overpulse-os-patch" ;;
    overpulse-os/overpulse-super-optimize) src="$REPO/bin/overpulse-super-optimize" ;;
    overpulse-os/overpulse-layout-patch) src="$REPO/bin/overpulse-layout-patch" ;;
    overpulse-os/overpulse-hub-tune) src="$REPO/bin/overpulse-hub-tune" ;;
    overpulse-os/overpulse-su-gate) src="$REPO/bin/overpulse-su-gate" ;;
    overpulse-os/overpulse-map-helper) src="$REPO/bin/overpulse-map-helper" ;;
    overpulse-os/overpulse-camera-helper) src="$REPO/bin/overpulse-camera-helper" ;;
    overpulse-os/overpulse-device-care) src="$REPO/bin/overpulse-device-care" ;;
    overpulse-os/overpulse-opencode) src="$REPO/bin/overpulse-opencode" ;;
    overpulse-os/overpulse-agent-save-key) src="$REPO/bin/overpulse-agent-save-key" ;;
    overpulse-os/overpulse-ultron-server) src="$REPO/bin/overpulse-ultron-server" ;;
    overpulse-os/overpulse-bg-ai) src="$REPO/bin/overpulse-bg-ai" ;;
    overpulse-os/overpulse-ai-fast) src="$REPO/bin/overpulse-ai-fast" ;;
    overpulse-os/overpulse-ai-slot) src="$REPO/bin/overpulse-ai-slot" ;;
    overpulse-os/overpulse-mood-drawer) src="$REPO/bin/overpulse-mood-drawer" ;;
    overpulse-os/overpulse-nav-circle) src="$REPO/bin/overpulse-nav-circle" ;;
    overpulse-os/overpulse-ultron) src="$REPO/bin/overpulse-ultron" ;;
    overpulse-os/overpulse-profile-pack) src="$REPO/bin/overpulse-profile-pack" ;;
    overpulse-os/overpulse-game-handoff) src="$REPO/bin/overpulse-game-handoff" ;;
    overpulse-os/overpulse-snapshot) src="$REPO/bin/overpulse-snapshot" ;;
    overpulse-os/overpulse-self-heal) src="$REPO/bin/overpulse-self-heal" ;;
    overpulse-os/overpulse-bench-loop) src="$REPO/bin/overpulse-bench-loop" ;;
    overpulse-os/overpulse-recipe) src="$REPO/bin/overpulse-recipe" ;;
    overpulse-os/overpulse-plugin) src="$REPO/bin/overpulse-plugin" ;;
    overpulse-os/overpulse-sandbox) src="$REPO/bin/overpulse-sandbox" ;;
    overpulse-os/hub-ui/*) src="$REPO/hub-ui/${rel#overpulse-os/hub-ui/}" ;;
    overpulse-os/config/overpulse/*) src="$REPO/config/overpulse/${rel#overpulse-os/config/overpulse/}" ;;
    overpulse-os/*) src="$REPO/${rel#overpulse-os/}" ;;
    *) fail "unknown prebuilt path in product mk: $rel" ;;
  esac
  [ -f "$src" ] || fail "product mk needs missing repo file: $rel -> $src"
  if [ "$rel" != "overpulse.rc" ]; then
    base="${src#"$REPO"/}"
    grep -qF "$base" "$BUILD" || fail "tools/build-aosp.sh does not stage $base (needed for $rel)"
  else
    grep -qF 'overpulse.rc' "$BUILD" || fail "tools/build-aosp.sh does not stage overpulse.rc"
  fi
  count=$((count + 1))
done < <(grep -o '\$(LOCAL_PATH)/prebuilt/[^:]*' "$MK" | sed 's#\$(LOCAL_PATH)/prebuilt/##' | sort -u)

[ "$count" -ge 20 ] || fail "only $count prebuilt files listed in product mk; expected at least 20"
echo "ok    AOSP product tree references $count real files and stages them"
