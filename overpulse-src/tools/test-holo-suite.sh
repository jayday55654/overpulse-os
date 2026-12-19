#!/usr/bin/env bash
# Test overpulse-holo-ui-upgrade.sh in a temporary AOSP tree.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
ok() { printf 'ok    %s\n' "$*"; }

for t in bash grep python3 sha256sum find sort; do
  command -v "$t" >/dev/null 2>&1 || fail "missing tool: $t"
done

HOLO="$REPO/overpulse-holo-ui-upgrade.sh"
[ -f "$HOLO" ] || fail "missing $HOLO"
[ -x "$HOLO" ] || fail "$HOLO is not executable"
bash -n "$HOLO" || fail "$HOLO has a syntax error"

AOSP_ROOT="$TMP/aosp"
mkdir -p "$AOSP_ROOT"
MASTER="$AOSP_ROOT/overpulse-ai-gaming-master.sh"
printf '#!/usr/bin/env bash\necho master\n' > "$MASTER"

AOSP_ROOT="$AOSP_ROOT" bash "$HOLO" apply > "$TMP/apply.out" 2> "$TMP/apply.err" \
  || fail "generator failed: $(cat "$TMP/apply.out" "$TMP/apply.err")"
[ ! -s "$TMP/apply.err" ] || fail "generator wrote to stderr: $(cat "$TMP/apply.err")"
grep -qF 'Include $(call inherit-product, device/overpulse/common/overpulse_holo.mk)' "$TMP/apply.out" \
  || fail "generator did not print the inherit-product hint"

PKG="$AOSP_ROOT/packages/apps/OverPulseHoloSuite"
COMMON="$AOSP_ROOT/device/overpulse/common"

required=(
  "$PKG/Android.bp"
  "$PKG/AndroidManifest.xml"
  "$PKG/res/values/styles.xml"
  "$PKG/src/com/overpulse/holo/shaders/HoloShaders.kt"
  "$PKG/src/com/overpulse/holo/sensors/GyroParallaxController.kt"
  "$PKG/src/com/overpulse/holo/notify/HoloNotificationService.kt"
  "$PKG/src/com/overpulse/holo/companion/DraggableAiCompanionOrb.kt"
  "$PKG/src/com/overpulse/holo/launcher/OverPulseHoloLauncherActivity.kt"
  "$PKG/src/com/overpulse/holo/wizard/AiCharacterSetupActivity.kt"
  "$COMMON/overpulse_holo.mk"
  "$COMMON/permissions/privapp-permissions-overpulse-holo.xml"
  "$COMMON/overlay/frameworks/base/packages/SettingsProvider/res/values/defaults.xml"
)
for f in "${required[@]}"; do
  [ -s "$f" ] || fail "missing or empty generated file: ${f#$AOSP_ROOT/}"
done
ok "generator writes all Holo Suite files"

has() {
  local file="$1" needle="$2"
  grep -qF -- "$needle" "$file" || fail "missing '$needle' in ${file#$AOSP_ROOT/}"
}

# AGSL shaders and gyro parallax.
SHADERS="$PKG/src/com/overpulse/holo/shaders/HoloShaders.kt"
for needle in \
  "HOLO_BUBBLE_AGSL" \
  "DIAMOND_GALAXY_AGSL" \
  "SECTION_WAVE_AGSL" \
  "RuntimeShader" \
  "createBubbleShader" \
  "createDiamondGalaxyShader" \
  "createSectionWaveShader"; do
  has "$SHADERS" "$needle"
done
GYRO="$PKG/src/com/overpulse/holo/sensors/GyroParallaxController.kt"
for needle in "TYPE_ROTATION_VECTOR" "StateFlow" "TiltVector"; do
  has "$GYRO" "$needle"
done
ok "AGSL shaders and gyroscope parallax controller are generated"

# Notification listener and companion orb.
NOTIFY="$PKG/src/com/overpulse/holo/notify/HoloNotificationService.kt"
for needle in \
  "NotificationListenerService" \
  "onNotificationPosted" \
  "onNotificationRemoved" \
  "HoloAlert"; do
  has "$NOTIFY" "$needle"
done
ORB="$PKG/src/com/overpulse/holo/companion/DraggableAiCompanionOrb.kt"
for needle in \
  "detectDragGestures" \
  "DraggableAiCompanionOrb" \
  '"AURA"' \
  '"NEURAL"' \
  '"CHRONO"'; do
  has "$ORB" "$needle"
done
ok "notification cascade service and draggable AI orb are generated"

# Diamond launcher, dock, search, and saved AI settings.
LAUNCHER="$PKG/src/com/overpulse/holo/launcher/OverPulseHoloLauncherActivity.kt"
for needle in \
  "HorizontalPager" \
  "PagerDefaults.flingBehavior" \
  "DiamondCrystalTile" \
  "FuturisticBottomPrismDock" \
  "HoloNotificationCascade" \
  "onSectionSelected" \
  "SEARCH APPS..." \
  "overpulse_ai_name" \
  "overpulse_ai_style" \
  "overpulse_ai_tint" \
  "CATEGORY_LAUNCHER" \
  "RenderEffect" \
  "HoloShaders"; do
  has "$LAUNCHER" "$needle"
done
ok "diamond app drawer, prism dock, search, and AI orb wiring are generated"

# Setup wizard.
WIZARD="$PKG/src/com/overpulse/holo/wizard/AiCharacterSetupActivity.kt"
for needle in \
  "overpulse_ai_name" \
  "overpulse_ai_style" \
  "overpulse_ai_tint" \
  "COMPONENT_ENABLED_STATE_DISABLED" \
  "enableNotificationListener" \
  "enabled_notification_listeners" \
  "HoloNotificationService" \
  "Intent.CATEGORY_HOME" \
  "startActivity" \
  "flattenToString" \
  '"CYBER"' \
  '"AURA"' \
  '"NEURAL"' \
  '"CHRONO"' \
  '"#00F5FF"' \
  '"#9D4EDD"' \
  '"#FFD700"' \
  '"#00FF88"'; do
  has "$WIZARD" "$needle"
done
ok "post-password AI setup wizard saves name, style, and tint, enables the notification listener, and launches HOME"

# Manifest, styles, Android.bp, permissions, overlay, product mk.
MANIFEST="$PKG/AndroidManifest.xml"
for needle in \
  "SETUP_WIZARD" \
  "NotificationListenerService" \
  "android.intent.category.HOME" \
  "android.intent.category.LAUNCHER" \
  "BIND_NOTIFICATION_LISTENER_SERVICE" \
  "Theme.OverPulseHolo" \
  "<queries>" \
  "android.permission.BLUR_WINDOWS" \
  "WRITE_SECURE_SETTINGS" \
  "SYSTEM_ALERT_WINDOW" \
  "INTERNAL_SYSTEM_WINDOW" \
  "STATUS_BAR_SERVICE"; do
  has "$MANIFEST" "$needle"
done
STYLES="$PKG/res/values/styles.xml"
for needle in \
  "Theme.OverPulseHolo" \
  "android:windowShowWallpaper" \
  "android:windowLightStatusBar" \
  "android:windowLightNavigationBar"; do
  has "$STYLES" "$needle"
done
for needle in \
  "OverPulseHoloSuite" \
  "platform_apis: true" \
  "privileged: true" \
  "system_ext_specific: true" \
  'min_sdk_version: "33"' \
  "androidx.core_core-ktx" \
  "androidx.activity_activity-compose" \
  "androidx.compose.runtime_runtime" \
  "androidx.compose.foundation_foundation" \
  "androidx.compose.material3_material3" \
  "androidx.compose.ui_ui" \
  "kotlinx_coroutines_android"; do
  has "$PKG/Android.bp" "$needle"
done
for needle in \
  "PRODUCT_PACKAGES +=" \
  "OverPulseHoloSuite" \
  "PRODUCT_COPY_FILES +=" \
  "privapp-permissions-overpulse-holo.xml" \
  "DEVICE_PACKAGE_OVERLAYS +=" \
  "device/overpulse/common/overlay"; do
  has "$COMMON/overpulse_holo.mk" "$needle"
done
PERMS="$COMMON/permissions/privapp-permissions-overpulse-holo.xml"
for needle in \
  'package="com.overpulse.holo"' \
  "android.permission.BLUR_WINDOWS" \
  "INTERNAL_SYSTEM_WINDOW" \
  "STATUS_BAR_SERVICE" \
  "WRITE_SECURE_SETTINGS" \
  "BIND_NOTIFICATION_LISTENER_SERVICE"; do
  has "$PERMS" "$needle"
done
OVERLAY="$COMMON/overlay/frameworks/base/packages/SettingsProvider/res/values/defaults.xml"
has "$OVERLAY" '<integer name="def_heads_up_enabled">0</integer>'
ok "manifest, styles, Android.bp, permissions, overlay, and product mk are generated"

# XML files parse.
python3 - "$MANIFEST" "$STYLES" "$PERMS" "$OVERLAY" <<'PY'
import sys
import xml.etree.ElementTree as ET
for path in sys.argv[1:]:
    ET.parse(path)
PY
ok "generated XML files are well formed"

# Master-script hook and idempotency.
has "$MASTER" "overpulse_holo.mk"
has "$MASTER" "OVERPULSE_HOLO_UI_ENABLED=1"
hook_count="$(grep -cF 'Auto-injected by overpulse-holo-ui-upgrade.sh' "$MASTER" || true)"
[ "$hook_count" = 1 ] || fail "master script hook was not injected exactly once"
before="$(find "$PKG" "$COMMON" -type f -print0 | sort -z | xargs -0 sha256sum)"
AOSP_ROOT="$AOSP_ROOT" bash "$HOLO" apply > "$TMP/apply2.out" 2> "$TMP/apply2.err" \
  || fail "second generator run failed: $(cat "$TMP/apply2.out" "$TMP/apply2.err")"
[ ! -s "$TMP/apply2.err" ] || fail "second generator run wrote to stderr: $(cat "$TMP/apply2.err")"
after="$(find "$PKG" "$COMMON" -type f -print0 | sort -z | xargs -0 sha256sum)"
[ "$before" = "$after" ] || fail "generator is not idempotent"
hook_count="$(grep -cF 'Auto-injected by overpulse-holo-ui-upgrade.sh' "$MASTER" || true)"
[ "$hook_count" = 1 ] || fail "second run duplicated the master script hook"
ok "master-script hook is idempotent and generated files are stable"

# Help mode does not write files.
HELP_ROOT="$TMP/help-aosp"
mkdir -p "$HELP_ROOT"
AOSP_ROOT="$HELP_ROOT" bash "$HOLO" --help > "$TMP/help.out" 2> "$TMP/help.err" \
  || fail "--help failed"
[ ! -s "$TMP/help.err" ] || fail "--help wrote to stderr: $(cat "$TMP/help.err")"
grep -qF 'Usage:' "$TMP/help.out" || fail "--help did not print usage"
[ ! -e "$HELP_ROOT/packages" ] || fail "--help wrote generated files"
ok "--help prints usage without writing files"

echo "result: 9 passed, 0 failed"
