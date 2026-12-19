#!/usr/bin/env bash
# Self-test for overpulse-desktop-master.sh: generated AOSP app, shell, and wiring.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
ok() { printf 'ok    %s\n' "$*"; }

for t in bash grep python3 sha256sum find sort xargs; do
  command -v "$t" >/dev/null 2>&1 || fail "missing tool: $t"
done

DESKTOP="$REPO/overpulse-desktop-master.sh"
[ -f "$DESKTOP" ] || fail "missing $DESKTOP"
[ -x "$DESKTOP" ] || fail "$DESKTOP is not executable"
bash -n "$DESKTOP" || fail "$DESKTOP has a syntax error"

# Repository wiring checks.
REPO_MK="$REPO/device/overpulse/arm64/overpulse_arm64.mk"
grep -qF 'inherit-product, device/overpulse/common/overpulse_desktop.mk' "$REPO_MK" \
  || fail "repo overpulse_arm64.mk does not inherit overpulse_desktop.mk"
grep -qF 'overpulse-desktop-master.sh' "$REPO/tools/build-aosp.sh" \
  || fail "tools/build-aosp.sh does not run overpulse-desktop-master.sh"
grep -qF 'stage_desktop_master' "$REPO/tools/build-aosp.sh" \
  || fail "tools/build-aosp.sh does not have stage_desktop_master"
ok "repo product makefile and build-aosp.sh reference the desktop master script"

AOSP_ROOT="$TMP/aosp"
PRODUCT_MK="$AOSP_ROOT/device/overpulse/arm64/overpulse_arm64.mk"
mkdir -p "$(dirname "$PRODUCT_MK")"
printf '# fixture product makefile\n' > "$PRODUCT_MK"

AOSP_ROOT="$AOSP_ROOT" bash "$DESKTOP" apply > "$TMP/apply.out" 2> "$TMP/apply.err" \
  || fail "generator failed: $(cat "$TMP/apply.out" "$TMP/apply.err")"
[ ! -s "$TMP/apply.err" ] || fail "generator wrote to stderr: $(cat "$TMP/apply.err")"
grep -qF 'Desktop Gaming OS module generated' "$TMP/apply.out" \
  || fail "generator did not print the generated module line"
grep -qF 'overpulse_desktop.mk' "$TMP/apply.out" \
  || fail "generator did not print the inherit-product hint"

APP="$AOSP_ROOT/vendor/overpulse/packages/apps/OverPulseDesktop"
COMMON="$AOSP_ROOT/device/overpulse/common"
required=(
  "$APP/Android.bp"
  "$APP/AndroidManifest.xml"
  "$APP/src/com/overpulse/desktop/OverPulseDesktopActivity.java"
  "$APP/res/values/strings.xml"
  "$APP/res/values/styles.xml"
  "$APP/res/drawable/ic_overpulse_desktop.xml"
  "$APP/res/xml/network_security_config.xml"
  "$APP/assets/desktop-shell.html"
  "$COMMON/overpulse_desktop.mk"
)
for f in "${required[@]}"; do
  [ -s "$f" ] || fail "missing or empty generated file: ${f#$AOSP_ROOT/}"
done
ok "generator writes all OverPulseDesktop module, resource, shell, and mk files"

has() {
  local file="$1" needle="$2"
  grep -qF -- "$needle" "$file" || fail "missing '$needle' in ${file#$AOSP_ROOT/}"
}

# Android.bp per the specification.
BP="$APP/Android.bp"
for needle in \
  'name: "OverPulseDesktop"' \
  'srcs: ["src/**/*.java"]' \
  'resource_dirs: ["res"]' \
  'manifest: "AndroidManifest.xml"' \
  'platform_apis: true' \
  'certificate: "platform"' \
  'privileged: true' \
  'system_ext_specific: true' \
  'optimize: {' \
  'enabled: false,'; do
  has "$BP" "$needle"
done
ok "Android.bp matches the specification fields"

# Java activity per the specification plus the WebView shell bridge.
JAVA="$APP/src/com/overpulse/desktop/OverPulseDesktopActivity.java"
for needle in \
  'package com.overpulse.desktop;' \
  'public class OverPulseDesktopActivity extends Activity' \
  'private boolean mGamingHudEnabled = false;' \
  'private boolean mUltronActive = true;' \
  'private int mDisplayRefreshRateHz = 120;' \
  'private String mActiveWorkspaceTheme = "CYBERPUNK_TOKYO";' \
  'getWindow().addFlags(WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED);' \
  'View.SYSTEM_UI_FLAG_LAYOUT_STABLE' \
  'View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION' \
  'View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN' \
  'View.SYSTEM_UI_FLAG_HIDE_NAVIGATION' \
  'View.SYSTEM_UI_FLAG_FULLSCREEN' \
  'View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY' \
  'initPcCompatBridge();' \
  'initUltronAiDaemon();' \
  'private void initPcCompatBridge()' \
  'Initializes FEX-Emu ARM64EC, Box64, Proton/Wine 11.22, and DXVK Vulkan shader cache' \
  'System.setProperty("overpulse.pc.fex_arm64ec", "1");' \
  'System.setProperty("overpulse.pc.dxvk_async", "1");' \
  'System.setProperty("overpulse.gpu.adreno_vulkan_bridge", "active");' \
  'private void initUltronAiDaemon()' \
  '127.0.0.1:8080' \
  '127.0.0.1:8081' \
  'public void toggleWorkspaceMode(String mode)' \
  'this.mActiveWorkspaceTheme = mode; // CYBERPUNK_TOKYO or RGB_GALAXY_DRAWER' \
  'CYBERPUNK_TOKYO' \
  'RGB_GALAXY_DRAWER' \
  'public void launchFreeformApp(String packageName)' \
  'getPackageManager().getLaunchIntentForPackage(packageName);' \
  'intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_LAUNCH_ADJACENT);' \
  'startActivity(intent);' \
  'file:///android_asset/desktop-shell.html' \
  'OverPulseBridge' \
  'setUiMode' \
  'setGamingHudEnabled' \
  'setDisplayRefreshRateHz' \
  'setUltronActive' \
  'setWorkspaceMode' \
  'launchApp'; do
  has "$JAVA" "$needle"
done
ok "OverPulseDesktopActivity has all specified fields, flags, bridge hooks, and shell loading"

MANIFEST="$APP/AndroidManifest.xml"
for needle in \
  'package="com.overpulse.desktop"' \
  'android.permission.INTERNET' \
  'android:name=".OverPulseDesktopActivity"' \
  'android:name=".ui.OverPulseDesktopActivity"' \
  'android.intent.action.MAIN' \
  'android.intent.category.HOME' \
  'android.intent.category.DEFAULT' \
  'android.intent.category.LAUNCHER' \
  '@drawable/ic_overpulse_desktop' \
  '@string/app_name' \
  '@style/Theme.OverPulseDesktop' \
  '@xml/network_security_config'; do
  has "$MANIFEST" "$needle"
done
for needle in \
  'Theme.OverPulseDesktop' \
  'android:windowFullscreen' \
  'android:windowLightStatusBar'; do
  has "$APP/res/values/styles.xml" "$needle"
done
for needle in \
  'app_name' \
  'OVERPULSE DESKTOP' \
  'Synthwave Mix' \
  '98% AC' \
  'NET ONLINE'; do
  has "$APP/res/values/strings.xml" "$needle"
done
has "$APP/res/xml/network_security_config.xml" '127.0.0.1'
has "$APP/res/xml/network_security_config.xml" 'localhost'
python3 - "$MANIFEST" "$APP/res/values/strings.xml" "$APP/res/values/styles.xml" \
  "$APP/res/drawable/ic_overpulse_desktop.xml" "$APP/res/xml/network_security_config.xml" <<'PY'
import sys
import xml.etree.ElementTree as ET
for path in sys.argv[1:]:
    ET.parse(path)
PY
ok "manifest, resources, icon, and localhost network policy are valid XML"

# Standalone desktop shell static surfaces and safety.
HTML="$APP/assets/desktop-shell.html"
required_html=(
  'OVERPULSE DESKTOP'
  'AI DESKTOP GAMING EDITION 2.5'
  'Synthwave Mix'
  '98% AC'
  'NET ONLINE'
  'LOCK CLEAR'
  'ULTRON'
  'Web'
  'Files'
  'PC Compat'
  'FEX-Emu'
  'Box64'
  'Proton'
  'DInput'
  'Gaming HUD'
  'Terminal'
  'VM Containers'
  'Cyberpunk Tokyo'
  'RGB Galaxy'
  'GPU 62% LIVE | 120 FPS'
  '62%'
  '120 FPS'
  'CRYSTAL APP DRAWER'
  'Search apps, games, Linux tools...'
  'All'
  'Desktop'
  'Gaming'
  'Linux / VM'
  'Media'
  'System'
  'Browser'
  'Steam'
  'Lutris'
  'VS Code'
  'Blender'
  'Discord'
  'Spotify'
  'Sys Monitor'
  'Wine/Proton'
  'Settings'
  'Tactical Controls'
  'Volume'
  'Brightness'
  'Wi-Fi'
  'Bluetooth'
  'Display Mode'
  '120Hz'
  'Dolby Audio'
  'Local Ultron AI'
  'Workload'
  'Clear'
  'Balanced'
  'Notifications &amp; Schedule'
  'PC Compatibility'
  'Adreno / Vulkan Linux Bridge'
  'Calendar'
  'Team Standup'
  'Game Night'
  'Apps'
  'Store'
  'Trash'
  'Power'
  'rotate(45deg)'
  'rotate(-45deg)'
  'grid-template-columns: 78px minmax(0, 1fr) 340px'
  'border: 1.5px solid rgba(56, 242, 255, 0.68);'
  'id="app-drawer"'
  'id="crystal-grid"'
  'id="drawer-search"'
  'id="volume"'
  'id="brightness"'
  'id="ultron-panel"'
  'id="telemetry-text"'
  'renderDrawer'
  'renderQuick'
  'launchApp'
  'openTerminal'
  'replyFor'
  'OverPulseBridge'
  'OverPulseDesktop'
  'toggleWorkspaceMode'
  'data-ui-mode="desktop-hub"'
  'data-ui-mode="phone-hud"'
  'body[data-ui-mode="phone-hud"] .desktop'
  'setUiMode'
)
for needle in "${required_html[@]}"; do
  grep -qF -- "$needle" "$HTML" || fail "desktop-shell.html missing: $needle"
done
for banned in "eval(" "new Function" "javascript:" "document.write" "innerHTML" "onclick="; do
  if grep -qF -- "$banned" "$HTML"; then
    fail "desktop-shell.html has unsafe pattern: $banned"
  fi
done
cleaned="$(sed 's#http://127\.0\.0\.1##g' "$HTML")"
if printf '%s' "$cleaned" | grep -qE 'https?://'; then
  fail "desktop-shell.html contains a non-local URL"
fi
scripts="$(grep -c '<script' "$HTML" || true)"
[ "$scripts" = "1" ] || fail "desktop-shell.html should have one inline script, found $scripts"
python3 - "$HTML" "$TMP/shell.js" <<'PY'
import re, sys
from pathlib import Path
html = Path(sys.argv[1]).read_text(encoding="utf-8")
scripts = re.findall(r"<script[^>]*>(.*?)</script>", html, re.S)
assert len(scripts) == 1, len(scripts)
Path(sys.argv[2]).write_text(scripts[0], encoding="utf-8")
PY
if command -v node >/dev/null 2>&1; then
  node --check "$TMP/shell.js" >/dev/null 2> "$TMP/node.err" \
    || fail "desktop-shell.html script has a syntax error: $(cat "$TMP/node.err")"
fi
ok "desktop-shell.html includes every specified surface and valid local-only JS"

# Product makefile include and wiring.
DESKTOP_MK="$COMMON/overpulse_desktop.mk"
has "$DESKTOP_MK" 'PRODUCT_PACKAGES +='
has "$DESKTOP_MK" 'OverPulseDesktop'
inherit_count="$(grep -cF 'inherit-product, device/overpulse/common/overpulse_desktop.mk' "$PRODUCT_MK" || true)"
[ "$inherit_count" = "1" ] || fail "product makefile inherit count is $inherit_count, expected 1"
[ -f "$PRODUCT_MK.bak" ] || fail "product makefile backup was not created"
[ "$(cat "$PRODUCT_MK.bak")" = '# fixture product makefile' ] \
  || fail "product makefile backup does not match the original fixture"
ok "overpulse_desktop.mk and product makefile inheritance are generated with a backup"

# Idempotency.
before="$(find "$APP" "$DESKTOP_MK" -type f -print0 | sort -z | xargs -0 sha256sum; sha256sum "$PRODUCT_MK" "$PRODUCT_MK.bak")"
AOSP_ROOT="$AOSP_ROOT" bash "$DESKTOP" apply > "$TMP/apply2.out" 2> "$TMP/apply2.err" \
  || fail "second generator run failed: $(cat "$TMP/apply2.out" "$TMP/apply2.err")"
[ ! -s "$TMP/apply2.err" ] || fail "second generator run wrote to stderr: $(cat "$TMP/apply2.err")"
after="$(find "$APP" "$DESKTOP_MK" -type f -print0 | sort -z | xargs -0 sha256sum; sha256sum "$PRODUCT_MK" "$PRODUCT_MK.bak")"
[ "$before" = "$after" ] || fail "generator is not idempotent"
inherit_count="$(grep -cF 'inherit-product, device/overpulse/common/overpulse_desktop.mk' "$PRODUCT_MK" || true)"
[ "$inherit_count" = "1" ] || fail "second run duplicated the product makefile inherit line"
ok "second run is idempotent and keeps the product makefile backup stable"

# Works without a product makefile and --help writes nothing.
NO_MK_ROOT="$TMP/aosp-no-mk"
mkdir -p "$NO_MK_ROOT"
AOSP_ROOT="$NO_MK_ROOT" bash "$DESKTOP" apply > "$TMP/nomk.out" 2> "$TMP/nomk.err" \
  || fail "generator failed without a product makefile: $(cat "$TMP/nomk.out" "$TMP/nomk.err")"
[ -s "$NO_MK_ROOT/vendor/overpulse/packages/apps/OverPulseDesktop/Android.bp" ] \
  || fail "generator did not create the app without a product makefile"
[ ! -e "$NO_MK_ROOT/device/overpulse/arm64/overpulse_arm64.mk.bak" ] \
  || fail "generator created a backup without a product makefile"
HELP_ROOT="$TMP/help-aosp"
mkdir -p "$HELP_ROOT"
AOSP_ROOT="$HELP_ROOT" bash "$DESKTOP" --help > "$TMP/help.out" 2> "$TMP/help.err" \
  || fail "--help failed"
[ ! -s "$TMP/help.err" ] || fail "--help wrote to stderr: $(cat "$TMP/help.err")"
grep -qF 'Usage:' "$TMP/help.out" || fail "--help did not print usage"
[ ! -e "$HELP_ROOT/vendor" ] || fail "--help wrote generated files"
ok "generator handles a missing product makefile and --help writes nothing"

echo "result: 11 passed, 0 failed"
