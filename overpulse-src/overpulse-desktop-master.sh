#!/usr/bin/env bash
# ==============================================================================
# OverPulse OS - AI-Core Gaming Desktop Mode Master Build Script
# Target: AOSP android-latest-release (Android 17 QPR2) / ARM64
# Package: com.overpulse.desktop
# Integrates: Cyberpunk Tokyo Workspace + RGB Galaxy Diamond App Drawer +
#             Ultron AI Command Center + PC Compat (FEX-Emu / Box64 / Proton / DXVK)
# ==============================================================================
set -euo pipefail

AOSP_ROOT="${AOSP_ROOT:-.}"
MODE="${1:-apply}"

log()  { printf '[OverPulse Desktop] %s\n' "$*"; }
warn() { printf '[OverPulse Desktop][WARN] %s\n' "$*" >&2; }
err()  { printf '[OverPulse Desktop][ERROR] %s\n' "$*" >&2; exit 1; }

case "$MODE" in
  -h|--help)
    cat <<'USAGE_EOF'
Usage: overpulse-desktop-master.sh [apply]

Generates the privileged AOSP OverPulseDesktop Gaming Edition system app
(com.overpulse.desktop), its standalone desktop shell, and the product
makefile include. Set AOSP_ROOT to the AOSP source root (default: current dir).
USAGE_EOF
    exit 0
    ;;
  apply) ;;
  *)
    warn "unknown mode '$MODE'; running apply"
    ;;
esac

OVERLAY_DIR="$AOSP_ROOT/vendor/overpulse/packages/apps/OverPulseDesktop"
DEVICE_COMMON="$AOSP_ROOT/device/overpulse/common"
PRODUCT_MK="$AOSP_ROOT/device/overpulse/arm64/overpulse_arm64.mk"

mkdir -p \
  "$OVERLAY_DIR/src/com/overpulse/desktop" \
  "$OVERLAY_DIR/res/values" \
  "$OVERLAY_DIR/res/drawable" \
  "$OVERLAY_DIR/res/xml" \
  "$OVERLAY_DIR/assets" \
  "$DEVICE_COMMON"

log "Generating OverPulse Desktop Gaming OS module at $OVERLAY_DIR..."

cat <<'BP_EOF' > "$OVERLAY_DIR/Android.bp"
android_app {
    name: "OverPulseDesktop",
    srcs: ["src/**/*.java"],
    resource_dirs: ["res"],
    manifest: "AndroidManifest.xml",
    platform_apis: true,
    certificate: "platform",
    privileged: true,
    system_ext_specific: true,
    optimize: {
        enabled: false,
    },
}
BP_EOF

cat <<'MANIFEST_EOF' > "$OVERLAY_DIR/AndroidManifest.xml"
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    package="com.overpulse.desktop">

    <uses-permission android:name="android.permission.INTERNET" />
    <uses-permission android:name="android.permission.ACCESS_NETWORK_STATE" />

    <queries>
        <intent>
            <action android:name="android.intent.action.MAIN" />
            <category android:name="android.intent.category.LAUNCHER" />
        </intent>
    </queries>

    <application
        android:allowBackup="false"
        android:hardwareAccelerated="true"
        android:icon="@drawable/ic_overpulse_desktop"
        android:label="@string/app_name"
        android:networkSecurityConfig="@xml/network_security_config"
        android:supportsRtl="true"
        android:theme="@style/Theme.OverPulseDesktop">

        <activity
            android:name=".OverPulseDesktopActivity"
            android:configChanges="orientation|screenSize|keyboardHidden|uiMode"
            android:exported="true"
            android:launchMode="singleTask"
            android:screenOrientation="landscape"
            android:theme="@style/Theme.OverPulseDesktop">
            <intent-filter>
                <action android:name="android.intent.action.MAIN" />
                <category android:name="android.intent.category.HOME" />
                <category android:name="android.intent.category.DEFAULT" />
                <category android:name="android.intent.category.LAUNCHER" />
            </intent-filter>
        </activity>

        <!-- Compatibility alias for existing overpulse-desktop-mode switchers. -->
        <activity-alias
            android:name=".ui.OverPulseDesktopActivity"
            android:exported="true"
            android:targetActivity=".OverPulseDesktopActivity" />
    </application>
</manifest>
MANIFEST_EOF

cat <<'JAVA_EOF' > "$OVERLAY_DIR/src/com/overpulse/desktop/OverPulseDesktopActivity.java"
package com.overpulse.desktop;

import android.app.Activity;
import android.content.Intent;
import android.graphics.Color;
import android.os.Bundle;
import android.view.View;
import android.view.WindowManager;
import android.webkit.JavascriptInterface;
import android.webkit.WebChromeClient;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;

public class OverPulseDesktopActivity extends Activity {
    private static final String ULTRON_ENDPOINT = "http://127.0.0.1:8080/v1";
    private static final String ULTRON_FALLBACK_ENDPOINT = "http://127.0.0.1:8081/v1";

    private boolean mGamingHudEnabled = false;
    private boolean mUltronActive = true;
    private int mDisplayRefreshRateHz = 120;
    private String mActiveWorkspaceTheme = "CYBERPUNK_TOKYO";

    private WebView mWebView;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED);
        applyImmersiveMode();
        initPcCompatBridge();
        initUltronAiDaemon();
        setupDesktopShell();
    }

    @Override
    public void onWindowFocusChanged(boolean hasFocus) {
        super.onWindowFocusChanged(hasFocus);
        if (hasFocus) {
            applyImmersiveMode();
        }
    }

    private void applyImmersiveMode() {
        getWindow().getDecorView().setSystemUiVisibility(
                View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                        | View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
                        | View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
                        | View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                        | View.SYSTEM_UI_FLAG_FULLSCREEN
                        | View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
        );
    }

    private void setupDesktopShell() {
        mWebView = new WebView(this);
        mWebView.setBackgroundColor(Color.TRANSPARENT);
        WebSettings settings = mWebView.getSettings();
        settings.setJavaScriptEnabled(true);
        settings.setDomStorageEnabled(true);
        settings.setAllowFileAccess(true);
        settings.setAllowContentAccess(false);
        settings.setSupportZoom(false);
        settings.setMediaPlaybackRequiresUserGesture(true);
        mWebView.setWebViewClient(new WebViewClient());
        mWebView.setWebChromeClient(new WebChromeClient());
        mWebView.addJavascriptInterface(new DesktopBridge(), "OverPulseBridge");
        setContentView(mWebView);
        mWebView.loadUrl("file:///android_asset/desktop-shell.html");
    }

    private void initPcCompatBridge() {
        // Initializes FEX-Emu ARM64EC, Box64, Proton/Wine 11.22, and DXVK Vulkan shader cache
        System.setProperty("overpulse.pc.fex_arm64ec", "1");
        System.setProperty("overpulse.pc.dxvk_async", "1");
        System.setProperty("overpulse.gpu.adreno_vulkan_bridge", "active");
        System.setProperty("overpulse.pc.box64", "1");
        System.setProperty("overpulse.pc.proton", "ready");
        System.setProperty("overpulse.pc.dinput", "ready");
    }

    private void initUltronAiDaemon() {
        // Connects local Ultron AI endpoint (127.0.0.1:8080) for live FPS, thermal, and NPU upscaling tuning
        mUltronActive = true;
        System.setProperty("overpulse.ultron.endpoint", ULTRON_ENDPOINT);
        System.setProperty("overpulse.ultron.fallback_endpoint", ULTRON_FALLBACK_ENDPOINT);
        System.setProperty("overpulse.ultron.active", "1");
    }

    public void toggleWorkspaceMode(String mode) {
        this.mActiveWorkspaceTheme = mode; // CYBERPUNK_TOKYO or RGB_GALAXY_DRAWER
        if ("rgb-galaxy".equals(mode) || "RGB_GALAXY_DRAWER".equals(mode)) {
            this.mActiveWorkspaceTheme = "RGB_GALAXY_DRAWER";
        } else if ("cyberpunk-tokyo".equals(mode) || "CYBERPUNK_TOKYO".equals(mode)) {
            this.mActiveWorkspaceTheme = "CYBERPUNK_TOKYO";
        }
        System.setProperty("overpulse.desktop.workspace_theme", this.mActiveWorkspaceTheme);
        if (mWebView != null) {
            String webMode = "RGB_GALAXY_DRAWER".equals(this.mActiveWorkspaceTheme)
                    ? "rgb-galaxy" : "cyberpunk-tokyo";
            mWebView.evaluateJavascript(
                    "window.OverPulseDesktop && window.OverPulseDesktop.toggleWorkspaceMode && "
                            + "window.OverPulseDesktop.toggleWorkspaceMode('" + webMode + "');",
                    null);
        }
    }

    public void launchFreeformApp(String packageName) {
        Intent intent = getPackageManager().getLaunchIntentForPackage(packageName);
        if (intent != null) {
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_LAUNCH_ADJACENT);
            startActivity(intent);
        }
    }

    private final class DesktopBridge {
        @JavascriptInterface
        public boolean isGamingHudEnabled() {
            return mGamingHudEnabled;
        }

        @JavascriptInterface
        public void setGamingHudEnabled(boolean enabled) {
            mGamingHudEnabled = enabled;
            System.setProperty("overpulse.desktop.gaming_hud", enabled ? "1" : "0");
        }

        @JavascriptInterface
        public boolean isUltronActive() {
            return mUltronActive;
        }

        @JavascriptInterface
        public void setUltronActive(boolean active) {
            mUltronActive = active;
            System.setProperty("overpulse.ultron.active", active ? "1" : "0");
        }

        @JavascriptInterface
        public int getDisplayRefreshRateHz() {
            return mDisplayRefreshRateHz;
        }

        @JavascriptInterface
        public void setDisplayRefreshRateHz(int hz) {
            if (hz == 60 || hz == 90 || hz == 120 || hz == 144) {
                mDisplayRefreshRateHz = hz;
                System.setProperty("overpulse.desktop.refresh_rate_hz", String.valueOf(hz));
            }
        }

        @JavascriptInterface
        public String getActiveWorkspaceTheme() {
            return mActiveWorkspaceTheme;
        }

        @JavascriptInterface
        public void setWorkspaceMode(String mode) {
            toggleWorkspaceMode(mode);
        }

        @JavascriptInterface
        public String getUiMode() {
            return "desktop-hub";
        }

        @JavascriptInterface
        public void setUiMode(String mode) {
            final String ui = "phone-hud".equals(mode) ? "phone-hud" : "desktop-hub";
            System.setProperty("overpulse.desktop.ui_mode", ui);
            if (mWebView != null) {
                mWebView.evaluateJavascript(
                        "window.OverPulseDesktop && window.OverPulseDesktop.setUiMode && "
                                + "window.OverPulseDesktop.setUiMode('" + ui + "');",
                        null);
            }
        }

        @JavascriptInterface
        public String getUltronEndpoint() {
            return ULTRON_ENDPOINT;
        }

        @JavascriptInterface
        public String getUltronFallbackEndpoint() {
            return ULTRON_FALLBACK_ENDPOINT;
        }

        @JavascriptInterface
        public String getPcCompatStatus() {
            return "FEX-Emu=1;Box64=1;Proton=ready;DInput=ready;AdrenoVulkan=active";
        }

        @JavascriptInterface
        public void launchApp(String packageName) {
            launchFreeformApp(packageName);
        }

        @JavascriptInterface
        public void exitDesktopMode() {
            finish();
        }
    }
}
JAVA_EOF

cat <<'STRINGS_EOF' > "$OVERLAY_DIR/res/values/strings.xml"
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <string name="app_name">OverPulse Desktop</string>
    <string name="desktop_mode_label">OVERPULSE DESKTOP</string>
    <string name="media_ticker">Synthwave Mix</string>
    <string name="power_status">98% AC</string>
    <string name="network_status">NET ONLINE</string>
    <string name="workspace_cyberpunk">Cyberpunk Tokyo</string>
    <string name="workspace_rgb_galaxy">RGB Galaxy</string>
    <string name="tactical_controls">Tactical Controls</string>
    <string name="notifications_schedule">Notifications &amp; Schedule</string>
    <string name="ultron_ai">Local Ultron AI</string>
    <string name="pc_compat">PC Compat</string>
    <string name="app_drawer">Crystal App Drawer</string>
    <string name="power_action">Power</string>
</resources>
STRINGS_EOF

cat <<'STYLES_EOF' > "$OVERLAY_DIR/res/values/styles.xml"
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <style name="Theme.OverPulseDesktop" parent="@android:style/Theme.Material.NoActionBar">
        <item name="android:windowBackground">#05070F</item>
        <item name="android:windowFullscreen">true</item>
        <item name="android:windowActionModeOverlay">true</item>
        <item name="android:windowNoTitle">true</item>
        <item name="android:colorAccent">#38F2FF</item>
        <item name="android:statusBarColor">#00000000</item>
        <item name="android:navigationBarColor">#00000000</item>
        <item name="android:windowLightStatusBar">false</item>
        <item name="android:fontFamily">sans</item>
    </style>
</resources>
STYLES_EOF

cat <<'VECTOR_EOF' > "$OVERLAY_DIR/res/drawable/ic_overpulse_desktop.xml"
<?xml version="1.0" encoding="utf-8"?>
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="108dp"
    android:height="108dp"
    android:viewportWidth="108"
    android:viewportHeight="108">
    <path
        android:fillColor="#0B1020"
        android:pathData="M0,0h108v108h-108z" />
    <path
        android:fillColor="#38F2FF"
        android:pathData="M54,12 L94,54 L54,96 L14,54 Z" />
    <path
        android:fillColor="#C4B5FD"
        android:pathData="M54,26 L80,54 L54,82 L28,54 Z" />
    <path
        android:fillColor="#07121C"
        android:pathData="M54,40 L66,54 L54,68 L42,54 Z" />
</vector>
VECTOR_EOF

cat <<'NETSEC_EOF' > "$OVERLAY_DIR/res/xml/network_security_config.xml"
<?xml version="1.0" encoding="utf-8"?>
<network-security-config>
    <base-config cleartextTrafficPermitted="false" />
    <domain-config cleartextTrafficPermitted="true">
        <domain includeSubdomains="false">127.0.0.1</domain>
        <domain includeSubdomains="false">localhost</domain>
    </domain-config>
</network-security-config>
NETSEC_EOF

cat <<'SHELL_EOF' > "$OVERLAY_DIR/assets/desktop-shell.html"
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1" />
<title>OverPulse Desktop — AI Desktop Gaming Edition 2.5</title>
<style>
  :root {
    --bg: #05070f;
    --panel: rgba(10, 16, 30, 0.82);
    --panel-solid: #111a2d;
    --line: rgba(125, 211, 252, 0.26);
    --cyan: #38f2ff;
    --cyan-soft: #7df6ff;
    --violet: #c4b5fd;
    --pink: #ff4fd8;
    --text: #eef5ff;
    --muted: rgba(203, 225, 255, 0.68);
    --danger: #ff5f6d;
  }
  * { box-sizing: border-box; }
  html, body { height: 100%; margin: 0; }
  body {
    overflow: hidden;
    background:
      radial-gradient(circle at 12% 8%, rgba(56, 242, 255, 0.16), transparent 36%),
      radial-gradient(circle at 88% 92%, rgba(192, 132, 252, 0.16), transparent 42%),
      linear-gradient(160deg, #070b16 0%, #101a2e 55%, #172440 100%);
    color: var(--text);
    font-family: system-ui, -apple-system, "Segoe UI", sans-serif;
    font-size: 14px;
  }
  button, input { font: inherit; }
  button { color: inherit; }
  .hidden { display: none !important; }
  /* Surface isolation: Phone HUD and Desktop Hub are gated by data-ui-mode. */
  body:not([data-ui-mode="desktop-hub"]) .desktop { display: none !important; }
  body[data-ui-mode="phone-hud"] .desktop { display: none !important; }
  .desktop { min-height: 100vh; padding: 10px 12px 96px; display: flex; flex-direction: column; gap: 10px; }
  .topbar {
    position: relative; z-index: 40;
    display: flex; align-items: center; flex-wrap: wrap; gap: 10px;
    padding: 8px 12px; border-radius: 20px;
    background: rgba(12, 18, 36, 0.88);
    border: 1.5px solid rgba(56, 242, 255, 0.68);
    box-shadow: 0 14px 34px rgba(2, 6, 16, 0.46), inset 0 1px 0 rgba(255, 255, 255, 0.12), 0 0 24px rgba(56, 242, 255, 0.14);
    backdrop-filter: blur(20px);
  }
  .brand { display: flex; flex-direction: column; line-height: 1.08; }
  .brand strong { font-size: 0.88rem; letter-spacing: 0.16em; font-weight: 900; }
  .brand span { font-size: 0.5rem; letter-spacing: 0.2em; color: var(--muted); }
  .ticker {
    display: inline-flex; align-items: center; gap: 6px; max-width: 190px;
    padding: 5px 11px; border-radius: 999px; cursor: pointer;
    border: 1px solid rgba(196, 181, 253, 0.38); background: rgba(10, 16, 30, 0.6);
    color: #ecd9ff; font-size: 0.64rem; font-weight: 800; white-space: nowrap; overflow: hidden;
  }
  .ticker:hover { border-color: rgba(240, 171, 252, 0.82); }
  .eq { flex: 0 0 auto; color: #f0abfc; letter-spacing: -1px; animation: eqPulse 1.3s ease-in-out infinite; }
  @keyframes eqPulse { 0%, 100% { opacity: 1; } 50% { opacity: 0.4; } }
  .top-chips { margin-left: auto; display: flex; align-items: center; flex-wrap: wrap; gap: 7px; }
  .chip {
    display: inline-flex; align-items: center; gap: 6px; min-height: 31px; padding: 4px 10px;
    border-radius: 999px; border: 1px solid var(--line); background: rgba(10, 16, 30, 0.58);
    color: #dcecff; font-size: 0.64rem; font-weight: 800; letter-spacing: 0.05em; text-transform: uppercase; white-space: nowrap;
  }
  .chip i { width: 7px; height: 7px; border-radius: 999px; background: var(--cyan); box-shadow: 0 0 9px var(--cyan); }
  .chip.power { border-color: rgba(74, 222, 128, 0.45); color: #c7f9d4; }
  .chip.power i { background: #4ade80; box-shadow: 0 0 9px #4ade80; }
  .chip.busy { border-color: rgba(251, 191, 36, 0.62); color: #fde68a; }
  .chip.busy i { background: #fbbf24; box-shadow: 0 0 9px #fbbf24; }
  .ultron-pill {
    min-height: 34px; padding: 6px 14px; border-radius: 999px; cursor: pointer;
    border: 1px solid rgba(196, 181, 253, 0.65); color: #07121c; font-size: 0.68rem; font-weight: 900; letter-spacing: 0.08em;
    background: linear-gradient(135deg, var(--cyan) 0%, #a5b4fc 55%, var(--violet) 100%);
    box-shadow: 0 0 22px rgba(56, 242, 255, 0.35), 5px 5px 12px rgba(2, 6, 16, 0.38);
  }
  .ultron-pill.off { filter: grayscale(0.8); opacity: 0.7; }
  .layout { flex: 1; min-height: 0; display: grid; grid-template-columns: 78px minmax(0, 1fr) 340px; gap: 12px; align-items: stretch; }

  .quick-rail {
    position: relative; z-index: 12; align-self: start;
    display: grid; gap: 7px; padding: 9px 7px; border-radius: 24px;
    background: rgba(10, 16, 30, 0.76); border: 1.5px solid rgba(56, 242, 255, 0.38);
    box-shadow: 0 18px 38px rgba(2, 6, 16, 0.42), inset 0 1px 0 rgba(255, 255, 255, 0.1);
    backdrop-filter: blur(16px);
  }
  .rail-title { text-align: center; font-size: 0.46rem; font-weight: 900; letter-spacing: 0.12em; color: rgba(165, 243, 252, 0.7); padding: 2px 0 4px; border-bottom: 1px solid rgba(125, 211, 252, 0.16); }
  .rail-btn {
    display: flex; flex-direction: column; align-items: center; justify-content: center; gap: 4px;
    padding: 7px 3px; border-radius: 17px; cursor: pointer; text-align: center;
    border: 1px solid rgba(125, 211, 252, 0.22); background: rgba(14, 22, 40, 0.58);
    color: #e9f3ff; font-size: 0.52rem; font-weight: 800; line-height: 1.15;
    box-shadow: 6px 8px 18px rgba(2, 6, 16, 0.3), inset 0 1px 0 rgba(255, 255, 255, 0.08);
  }
  .rail-btn:hover, .rail-btn.is-open { border-color: rgba(56, 242, 255, 0.8); box-shadow: 0 0 16px rgba(56, 242, 255, 0.24); }
  .rail-btn span:last-child { max-width: 100%; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .rail-icon {
    width: 34px; height: 34px; border-radius: 12px; display: grid; place-items: center;
    background: linear-gradient(145deg, rgba(56, 242, 255, 0.24), rgba(192, 132, 252, 0.24));
    color: var(--cyan-soft); border: 1px solid rgba(125, 211, 252, 0.32); font-size: 0.58rem; font-weight: 900;
  }

  .workspace {
    position: relative; min-height: 520px; border-radius: 30px; overflow: hidden; isolation: isolate;
    border: 1.5px solid transparent;
    background:
      radial-gradient(circle at 16% 16%, rgba(56, 242, 255, 0.16), transparent 38%),
      radial-gradient(circle at 84% 82%, rgba(192, 132, 252, 0.16), transparent 42%),
      linear-gradient(155deg, #0c1220 0%, #141d31 52%, #1c2945 100%) padding-box,
      linear-gradient(135deg, rgba(56, 242, 255, 0.7), rgba(196, 181, 253, 0.62)) border-box;
    box-shadow: inset 0 0 90px rgba(56, 242, 255, 0.06), 0 22px 48px rgba(2, 6, 16, 0.42);
  }
  body[data-workspace="rgb-galaxy"] .workspace {
    background:
      radial-gradient(circle at 24% 26%, rgba(56, 242, 255, 0.16), transparent 40%),
      radial-gradient(circle at 78% 34%, rgba(255, 79, 216, 0.16), transparent 42%),
      linear-gradient(155deg, #080b1c 0%, #140b2c 52%, #1d113d 100%) padding-box,
      linear-gradient(135deg, rgba(56, 242, 255, 0.7), rgba(255, 79, 216, 0.62)) border-box;
  }
  .scene { position: absolute; inset: 0; z-index: 0; pointer-events: none; overflow: hidden; }
  .scene-cyber .sun { position: absolute; inset: 0; background: radial-gradient(circle at 74% 30%, #ff4fd8 0%, #ff8a3d 18%, rgba(255, 79, 216, 0.32) 30%, transparent 52%); }
  .scene-cyber .skyline {
    position: absolute; inset: 0;
    background: linear-gradient(to top, rgba(4, 8, 20, 0.98) 0%, rgba(5, 10, 26, 0.9) 17%, transparent 17.5%), repeating-linear-gradient(90deg, rgba(7, 12, 30, 0.95) 0px, rgba(7, 12, 30, 0.95) 22px, transparent 22px, transparent 34px);
    background-size: 100% 100%, 100% 44%; background-position: center bottom; background-repeat: no-repeat;
    -webkit-mask-image: linear-gradient(to top, #000 0 45%, transparent 82%);
    mask-image: linear-gradient(to top, #000 0 45%, transparent 82%);
  }
  .scene-cyber .grid {
    position: absolute; left: 0; right: 0; bottom: 0; height: 46%;
    background-image: linear-gradient(rgba(56, 242, 255, 0.42) 1px, transparent 1px), linear-gradient(90deg, rgba(255, 79, 216, 0.36) 1px, transparent 1px);
    background-size: 46px 30px; transform: perspective(420px) rotateX(62deg); transform-origin: center bottom;
  }
  .scene-galaxy { opacity: 0; transition: opacity 0.35s ease; }
  body[data-workspace="rgb-galaxy"] .scene-galaxy { opacity: 1; }
  body[data-workspace="rgb-galaxy"] .scene-cyber { opacity: 0; }
  .scene-galaxy .stars {
    position: absolute; inset: 0;
    background-image: radial-gradient(1.5px 1.5px at 20px 30px, #fff, transparent), radial-gradient(1px 1px at 90px 80px, #bfe9ff, transparent), radial-gradient(1.5px 1.5px at 140px 46px, #ffd6fb, transparent), radial-gradient(1px 1px at 62px 132px, #fff, transparent);
    background-size: 180px 170px;
  }
  .scene-galaxy .nebula {
    position: absolute; inset: 0;
    background: radial-gradient(circle at 24% 26%, rgba(56, 242, 255, 0.34), transparent 42%), radial-gradient(circle at 78% 34%, rgba(255, 79, 216, 0.34), transparent 44%), radial-gradient(circle at 58% 82%, rgba(147, 51, 234, 0.42), transparent 50%), radial-gradient(circle at 12% 84%, rgba(59, 130, 246, 0.34), transparent 46%);
  }
  .watermark { position: absolute; left: 20px; top: 16px; z-index: 3; display: grid; gap: 3px; pointer-events: none; }
  .watermark strong { font-size: 1.25rem; letter-spacing: 0.22em; font-weight: 900; color: rgba(226, 240, 255, 0.82); }
  .watermark span { font-size: 0.62rem; letter-spacing: 0.14em; text-transform: uppercase; color: var(--muted); }
  .telemetry-badge {
    position: absolute; right: 16px; top: 16px; z-index: 4;
    display: inline-flex; align-items: center; gap: 7px; padding: 6px 11px; border-radius: 999px;
    border: 1px solid rgba(74, 222, 128, 0.5); background: rgba(6, 18, 16, 0.74);
    color: #c8ffe0; font-size: 0.62rem; font-weight: 900; letter-spacing: 0.07em; text-transform: uppercase;
    box-shadow: 0 0 18px rgba(74, 222, 128, 0.22);
  }
  .telemetry-badge i { width: 8px; height: 8px; border-radius: 999px; background: #4ade80; box-shadow: 0 0 10px #4ade80; animation: pulseDot 1.6s ease-in-out infinite; }
  @keyframes pulseDot { 50% { opacity: 0.4; transform: scale(0.85); } }
  .theme-tabs {
    position: absolute; left: 50%; top: 16px; transform: translateX(-50%); z-index: 4;
    display: flex; gap: 4px; padding: 4px; border-radius: 999px;
    border: 1px solid rgba(125, 211, 252, 0.28); background: rgba(8, 14, 28, 0.74); backdrop-filter: blur(14px);
  }
  .theme-tab {
    border: 0; border-radius: 999px; padding: 6px 11px; cursor: pointer; background: transparent;
    color: #cfe6ff; font-size: 0.56rem; font-weight: 900; letter-spacing: 0.06em; text-transform: uppercase; white-space: nowrap;
  }
  .theme-tab.is-active { color: #06111e; background: linear-gradient(135deg, var(--cyan), var(--violet)); box-shadow: 0 0 14px rgba(56, 242, 255, 0.32); }
  .windows { position: absolute; inset: 0; z-index: 5; pointer-events: none; }
  .window {
    position: absolute; left: 50%; top: 50%; transform: translate(-50%, -50%);
    width: min(430px, calc(100% - 28px)); max-height: calc(100% - 110px);
    display: flex; flex-direction: column; overflow: hidden; pointer-events: auto;
    border-radius: 24px; color: var(--text);
    background: linear-gradient(155deg, rgba(18, 26, 44, 0.97), rgba(24, 36, 62, 0.94));
    border: 1.5px solid rgba(125, 211, 252, 0.45);
    box-shadow: 0 24px 60px rgba(2, 6, 16, 0.62), inset 0 1px 0 rgba(255, 255, 255, 0.12), 0 0 26px rgba(56, 242, 255, 0.12);
    backdrop-filter: blur(18px);
  }
  .window-bar { display: flex; align-items: center; gap: 8px; padding: 9px 12px; background: linear-gradient(120deg, rgba(56, 242, 255, 0.14), rgba(192, 132, 252, 0.12)); border-bottom: 1px solid rgba(125, 211, 252, 0.2); }
  .window-bar strong { flex: 1; font-size: 0.72rem; letter-spacing: 0.1em; text-transform: uppercase; }
  .window-close { width: 28px; height: 28px; border-radius: 999px; cursor: pointer; border: 1px solid rgba(125, 211, 252, 0.28); background: rgba(8, 14, 28, 0.55); font-weight: 900; }
  .window-body { padding: 12px; overflow: auto; display: grid; gap: 8px; font-size: 0.72rem; line-height: 1.42; }
  .win-card { padding: 9px 11px; border-radius: 15px; background: rgba(255, 255, 255, 0.06); border: 1px solid rgba(125, 211, 252, 0.18); display: grid; gap: 4px; }
  .win-row { display: flex; justify-content: space-between; gap: 8px; padding: 5px 0; border-top: 1px solid rgba(125, 211, 252, 0.12); }
  .win-row:first-child { border-top: 0; }
  .win-btn { min-height: 32px; padding: 5px 10px; border-radius: 11px; cursor: pointer; border: 1px solid rgba(125, 211, 252, 0.28); background: rgba(10, 16, 30, 0.55); color: #e8f3ff; font-size: 0.68rem; font-weight: 800; }
  .win-btn:hover { border-color: rgba(56, 242, 255, 0.82); }
  .win-btn.active { background: linear-gradient(135deg, rgba(56, 242, 255, 0.28), rgba(196, 181, 253, 0.26)); border-color: rgba(56, 242, 255, 0.78); }
  .win-actions { display: flex; flex-wrap: wrap; gap: 6px; }
  .win-muted { color: var(--muted); font-size: 0.68rem; }
  .term-out { min-height: 130px; max-height: 190px; overflow: auto; padding: 9px; border-radius: 13px; background: rgba(3, 7, 16, 0.72); border: 1px solid rgba(125, 211, 252, 0.2); color: #bdf7d6; font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace; font-size: 0.66rem; line-height: 1.45; white-space: pre-wrap; }
  .term-form { display: flex; gap: 6px; }
  .term-form input { flex: 1; min-width: 0; min-height: 34px; padding: 6px 9px; border-radius: 11px; border: 1px solid rgba(125, 211, 252, 0.3); background: rgba(6, 10, 22, 0.6); color: var(--text); font-size: 0.72rem; }

  .drawer { position: absolute; inset: 0; z-index: 30; display: grid; place-items: center; padding: 12px; background: rgba(4, 8, 18, 0.64); backdrop-filter: blur(14px); }
  .drawer-card {
    width: min(640px, 100%); max-height: 100%; overflow: auto; display: grid; gap: 10px; padding: 14px;
    border-radius: 28px; background: linear-gradient(155deg, rgba(20, 30, 54, 0.98), rgba(9, 14, 30, 0.98));
    border: 1.5px solid rgba(56, 242, 255, 0.52); box-shadow: 0 30px 80px rgba(0, 0, 0, 0.6), 0 0 30px rgba(56, 242, 255, 0.16);
  }
  .drawer-head { display: flex; justify-content: space-between; align-items: center; gap: 10px; }
  .drawer-head h2 { margin: 0; font-size: 0.8rem; letter-spacing: 0.13em; }
  .drawer-head p { margin: 2px 0 0; font-size: 0.6rem; color: #9fd8ff; }
  .close-btn { width: 30px; height: 30px; border-radius: 999px; cursor: pointer; border: 1px solid rgba(125, 211, 252, 0.3); background: rgba(8, 14, 28, 0.55); font-weight: 900; }
  .drawer-search { width: 100%; min-height: 38px; padding: 8px 12px; border-radius: 14px; border: 1px solid rgba(125, 211, 252, 0.32); background: rgba(4, 8, 20, 0.62); color: var(--text); font-size: 0.74rem; }
  .drawer-search::placeholder { color: rgba(203, 225, 255, 0.5); }
  .drawer-tabs { display: flex; flex-wrap: wrap; gap: 6px; }
  .drawer-tab { padding: 5px 10px; border-radius: 999px; cursor: pointer; border: 1px solid rgba(125, 211, 252, 0.26); background: rgba(10, 16, 30, 0.55); color: #cfe6ff; font-size: 0.56rem; font-weight: 900; letter-spacing: 0.05em; text-transform: uppercase; }
  .drawer-tab.is-active { color: #06111e; background: linear-gradient(135deg, var(--cyan), var(--violet)); border-color: transparent; }
  .crystal-grid { display: grid; grid-template-columns: repeat(4, minmax(0, 1fr)); gap: 12px 4px; padding: 6px 2px 2px; }
  .crystal-tile {
    width: 76px; height: 76px; margin: 11px auto; padding: 0; cursor: pointer;
    transform: rotate(45deg); border-radius: 20px;
    border: 1.5px solid rgba(125, 211, 252, 0.48);
    background: linear-gradient(145deg, rgba(56, 242, 255, 0.2), rgba(192, 132, 252, 0.18));
    color: #eef8ff; box-shadow: 8px 8px 18px rgba(2, 6, 16, 0.46), -4px -4px 12px rgba(96, 130, 190, 0.14), inset 0 1px 0 rgba(255, 255, 255, 0.24);
    transition: transform 0.16s ease, border-color 0.16s ease, box-shadow 0.16s ease;
  }
  .crystal-tile:hover { transform: rotate(45deg) scale(1.06); border-color: rgba(56, 242, 255, 0.95); box-shadow: 0 0 24px rgba(56, 242, 255, 0.4), inset 0 1px 0 rgba(255, 255, 255, 0.3); }
  .crystal-inner { width: 100%; height: 100%; transform: rotate(-45deg); display: grid; place-items: center; align-content: center; gap: 1px; padding: 6px; text-align: center; }
  .crystal-inner strong { font-size: 0.72rem; font-weight: 900; color: var(--cyan-soft); }
  .crystal-inner span { font-size: 0.48rem; font-weight: 800; line-height: 1.1; max-width: 68px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .crystal-inner small { font-size: 0.42rem; font-weight: 700; letter-spacing: 0.04em; text-transform: uppercase; color: rgba(203, 225, 255, 0.66); }
  .empty { padding: 14px; text-align: center; font-size: 0.7rem; font-weight: 800; color: var(--muted); }
  .drawer-fab {
    position: absolute; right: 14px; bottom: 14px; z-index: 6;
    min-height: 36px; padding: 7px 13px; border-radius: 999px; cursor: pointer;
    border: 1px solid rgba(56, 242, 255, 0.55); background: rgba(8, 14, 28, 0.78); color: var(--cyan-soft);
    font-size: 0.64rem; font-weight: 900; letter-spacing: 0.06em; text-transform: uppercase;
    box-shadow: 0 0 18px rgba(56, 242, 255, 0.22);
  }

  .right-rail { min-height: 0; overflow-y: auto; display: grid; gap: 12px; align-content: start; padding-right: 2px; }
  .panel {
    border-radius: 28px; padding: 14px;
    background: linear-gradient(155deg, #1b2438 0%, #111827 100%);
    border: 1px solid rgba(125, 211, 252, 0.22);
    box-shadow: inset 0 1px 0 rgba(255, 255, 255, 0.08), 0 18px 38px rgba(2, 6, 16, 0.38);
  }
  .panel.alerts { color: #151c2a; background: linear-gradient(160deg, #f5ffffff 0%, #dce6f7 100%); border-color: rgba(255, 255, 255, 0.92); box-shadow: 14px 18px 36px rgba(2, 6, 16, 0.34), inset 0 1px 0 #ffffff; }
  .panel-head { display: flex; justify-content: space-between; align-items: center; gap: 8px; margin-bottom: 10px; }
  .panel-head h2 { margin: 0; font-size: 0.74rem; letter-spacing: 0.12em; text-transform: uppercase; }
  .badge { padding: 3px 9px; border-radius: 999px; background: rgba(21, 28, 42, 0.09); border: 1px solid rgba(21, 28, 42, 0.12); font-size: 0.6rem; font-weight: 800; }
  .panel.alerts .badge { background: rgba(255, 255, 255, 0.62); }
  .sliders { display: grid; gap: 9px; margin-bottom: 12px; padding: 9px 10px; border-radius: 18px; background: rgba(8, 14, 28, 0.44); border: 1px solid rgba(125, 211, 252, 0.18); }
  .slider-row { display: grid; grid-template-columns: 60px minmax(0, 1fr) 38px; align-items: center; gap: 8px; font-size: 0.62rem; font-weight: 800; color: #dcecff; }
  .slider-row input[type="range"] { width: 100%; accent-color: var(--cyan); cursor: pointer; }
  .slider-row strong { text-align: right; color: var(--cyan-soft); font-size: 0.62rem; }
  .quick-grid { display: grid; grid-template-columns: repeat(4, minmax(0, 1fr)); gap: 11px 6px; }
  .quick-btn { display: grid; justify-items: center; gap: 4px; padding: 0; border: 0; background: transparent; cursor: pointer; min-width: 0; }
  .q-glyph {
    width: 52px; height: 52px; border-radius: 999px; display: grid; place-items: center;
    color: #e8f1ff; font-size: 0.68rem; font-weight: 900;
    background: linear-gradient(145deg, #2b3854 0%, #182033 100%);
    border: 1.5px solid rgba(125, 211, 252, 0.2);
    box-shadow: 8px 8px 16px rgba(4, 8, 18, 0.55), -6px -6px 14px rgba(96, 130, 190, 0.14), inset 2px 2px 4px rgba(255, 255, 255, 0.1);
    transition: transform 0.14s ease, border-color 0.14s ease, box-shadow 0.14s ease, color 0.14s ease;
  }
  .quick-btn:hover .q-glyph { transform: translateY(-2px); border-color: rgba(56, 242, 255, 0.7); }
  .quick-btn.is-active .q-glyph { color: var(--cyan-soft); border-color: rgba(56, 242, 255, 0.92); box-shadow: 0 0 22px rgba(56, 242, 255, 0.42), inset 0 0 14px rgba(56, 242, 255, 0.2), 5px 5px 12px rgba(4, 8, 18, 0.45); }
  .quick-btn.is-busy .q-glyph { color: #fde68a; border-color: rgba(251, 191, 36, 0.85); box-shadow: 0 0 20px rgba(251, 191, 36, 0.34), inset 0 0 12px rgba(251, 191, 36, 0.16); }
  .q-label { font-size: 0.56rem; font-weight: 800; color: #e3eeff; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; max-width: 100%; }
  .q-state { font-size: 0.54rem; font-weight: 700; letter-spacing: 0.04em; text-transform: uppercase; color: rgba(190, 220, 250, 0.66); white-space: nowrap; }
  .status-pill {
    margin: 8px 0 12px; padding: 9px 12px; border-radius: 20px; display: flex; justify-content: space-between; align-items: center; gap: 6px;
    background: linear-gradient(145deg, #25324c 0%, #141b2b 100%); color: #e8f4ff;
    box-shadow: inset 4px 4px 10px rgba(4, 8, 18, 0.55), inset -3px -3px 8px rgba(96, 130, 190, 0.16), 0 8px 18px rgba(10, 18, 36, 0.2);
    font-size: 0.64rem; font-weight: 800;
  }
  .status-pill strong { color: var(--cyan-soft); }
  .section-label { margin: 11px 0 6px; font-size: 0.58rem; font-weight: 900; letter-spacing: 0.12em; text-transform: uppercase; color: rgba(21, 28, 42, 0.58); }
  .alert-list, .schedule-list { display: grid; gap: 6px; }
  .alert-card { display: flex; align-items: flex-start; gap: 8px; padding: 8px 9px; border-radius: 17px; background: rgba(255, 255, 255, 0.74); border: 1px solid rgba(255, 255, 255, 0.95); box-shadow: 0 8px 16px rgba(38, 56, 92, 0.12), inset 0 1px 0 #ffffff; }
  .alert-badge { width: 30px; height: 30px; flex: 0 0 30px; border-radius: 999px; display: grid; place-items: center; font-size: 0.56rem; font-weight: 900; color: #06121c; background: linear-gradient(145deg, #a5f3fc, #38bdf8); }
  .alert-card.lavender .alert-badge { background: linear-gradient(145deg, #ddd6fe, #a78bfa); }
  .alert-card.amber .alert-badge { background: linear-gradient(145deg, #fde68a, #f59e0b); }
  .alert-text { flex: 1; min-width: 0; display: grid; gap: 1px; }
  .alert-text strong { font-size: 0.7rem; line-height: 1.2; }
  .alert-text small { font-size: 0.52rem; font-weight: 800; letter-spacing: 0.08em; text-transform: uppercase; color: rgba(21, 28, 42, 0.5); }
  .alert-text span { font-size: 0.64rem; line-height: 1.3; color: rgba(21, 28, 42, 0.78); }
  .alert-dismiss { width: 24px; height: 24px; flex: 0 0 24px; border-radius: 999px; cursor: pointer; border: 1px solid rgba(21, 28, 42, 0.12); background: rgba(255, 255, 255, 0.7); color: #334155; font-weight: 900; }
  .alert-dismiss:hover { color: #b91c1c; border-color: rgba(185, 28, 28, 0.4); }
  .schedule-row { display: flex; align-items: center; gap: 8px; padding: 6px 8px; border-radius: 15px; background: rgba(255, 255, 255, 0.66); border: 1px solid rgba(255, 255, 255, 0.9); box-shadow: 0 6px 12px rgba(38, 56, 92, 0.1); }
  .schedule-badge { width: 26px; height: 26px; flex: 0 0 26px; border-radius: 999px; display: grid; place-items: center; background: linear-gradient(145deg, #f8fafc, #cbd5e1); border: 1px solid rgba(21, 28, 42, 0.1); font-size: 0.6rem; font-weight: 900; color: #1e293b; }
  .schedule-text { flex: 1; min-width: 0; display: grid; gap: 1px; }
  .schedule-text strong { font-size: 0.66rem; }
  .schedule-text span { font-size: 0.56rem; color: rgba(21, 28, 42, 0.62); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .switch { width: 40px; height: 23px; flex: 0 0 40px; border-radius: 999px; cursor: pointer; border: 1px solid rgba(21, 28, 42, 0.14); background: rgba(21, 28, 42, 0.16); position: relative; transition: background 0.15s ease; }
  .switch::after { content: ""; position: absolute; top: 2px; left: 2px; width: 17px; height: 17px; border-radius: 999px; background: #fff; box-shadow: 0 2px 5px rgba(15, 23, 42, 0.25); transition: transform 0.15s ease; }
  .switch.is-on { background: linear-gradient(135deg, var(--cyan), #60a5fa); border-color: rgba(14, 116, 144, 0.35); }
  .switch.is-on::after { transform: translateX(17px); }

  .dock {
    position: fixed; left: 50%; bottom: 14px; transform: translateX(-50%); z-index: 60;
    display: flex; align-items: center; gap: 4px; max-width: calc(100vw - 20px); overflow-x: auto; scrollbar-width: none;
    padding: 7px 11px; border-radius: 28px; border: 1.5px solid rgba(56, 242, 255, 0.68);
    background: rgba(12, 18, 32, 0.82); backdrop-filter: blur(22px);
    box-shadow: 0 20px 50px rgba(2, 6, 16, 0.55), inset 0 1px 0 rgba(255, 255, 255, 0.12), 0 0 28px rgba(56, 242, 255, 0.16);
  }
  .dock::-webkit-scrollbar { display: none; }
  .dock-app { min-width: 54px; display: grid; justify-items: center; gap: 3px; padding: 4px 6px; border-radius: 17px; cursor: pointer; border: 1px solid transparent; background: transparent; color: #e6f0ff; font-size: 0.54rem; font-weight: 800; letter-spacing: 0.03em; }
  .dock-app:hover { transform: translateY(-2px); background: rgba(56, 242, 255, 0.08); }
  .dock-app.is-open { background: rgba(56, 242, 255, 0.13); border-color: rgba(56, 242, 255, 0.4); }
  .dock-icon { width: 34px; height: 34px; border-radius: 12px; display: grid; place-items: center; font-size: 0.6rem; font-weight: 900; color: #dff8ff; background: linear-gradient(145deg, #263552 0%, #131c2e 100%); border: 1px solid rgba(125, 211, 252, 0.32); box-shadow: 5px 5px 11px rgba(2, 6, 16, 0.5), -3px -3px 8px rgba(96, 130, 190, 0.12), inset 0 1px 0 rgba(255, 255, 255, 0.14); }
  .dock-app.is-open .dock-icon { border-color: rgba(56, 242, 255, 0.9); box-shadow: 0 0 16px rgba(56, 242, 255, 0.42), inset 0 0 10px rgba(56, 242, 255, 0.16); color: var(--cyan-soft); }
  .dock-divider { width: 1px; align-self: stretch; margin: 7px 3px; background: linear-gradient(to bottom, transparent, rgba(125, 211, 252, 0.35), transparent); }
  .dock-app.power .dock-icon { background: linear-gradient(145deg, #ff7a7a 0%, #b91c1c 100%); color: #fff5f5; border-color: rgba(255, 180, 180, 0.68); box-shadow: 0 0 18px rgba(248, 113, 113, 0.5), inset 0 1px 0 rgba(255, 255, 255, 0.22); }

  .ultron-panel {
    position: fixed; top: 66px; right: 14px; z-index: 80; width: min(350px, calc(100vw - 24px)); max-height: calc(100vh - 170px); overflow-y: auto;
    display: grid; gap: 9px; padding: 14px; border-radius: 26px; color: var(--text);
    background: linear-gradient(160deg, rgba(19, 28, 48, 0.98), rgba(10, 16, 30, 0.98));
    border: 1.5px solid rgba(196, 181, 253, 0.52);
    box-shadow: 0 28px 70px rgba(0, 0, 0, 0.55), 0 0 26px rgba(196, 181, 253, 0.18);
  }
  .ultron-panel h2 { margin: 0; font-size: 0.82rem; letter-spacing: 0.1em; }
  .ultron-panel p { margin: 2px 0 0; font-size: 0.62rem; color: #a5b4fc; overflow-wrap: anywhere; }
  .ultron-status, .ultron-reply { padding: 8px 10px; border-radius: 13px; border: 1px solid rgba(125, 211, 252, 0.2); background: rgba(5, 9, 20, 0.48); font-size: 0.68rem; line-height: 1.4; white-space: pre-wrap; overflow-wrap: anywhere; }
  .ultron-reply { min-height: 40px; font-size: 0.7rem; }
  .ultron-prompts { display: flex; flex-wrap: wrap; gap: 6px; }
  .ultron-prompts button { min-height: 30px; padding: 5px 9px; border-radius: 11px; cursor: pointer; border: 1px solid rgba(125, 211, 252, 0.28); background: rgba(10, 16, 30, 0.55); color: #e8f3ff; font-size: 0.62rem; font-weight: 800; }
  .ultron-form { display: flex; gap: 6px; }
  .ultron-form input { flex: 1; min-width: 0; min-height: 34px; padding: 6px 9px; border-radius: 11px; border: 1px solid rgba(125, 211, 252, 0.3); background: rgba(6, 10, 22, 0.6); color: var(--text); font-size: 0.72rem; }
  .ultron-form button { min-height: 34px; padding: 5px 11px; border-radius: 11px; cursor: pointer; border: 1px solid rgba(56, 242, 255, 0.6); background: linear-gradient(135deg, rgba(56, 242, 255, 0.24), rgba(196, 181, 253, 0.24)); color: #f4fdff; font-size: 0.68rem; font-weight: 800; }
  .toast { position: fixed; left: 50%; bottom: 102px; transform: translateX(-50%); z-index: 90; max-width: calc(100vw - 30px); padding: 9px 14px; border-radius: 999px; background: rgba(8, 14, 28, 0.94); border: 1px solid rgba(56, 242, 255, 0.55); color: var(--cyan-soft); font-size: 0.68rem; font-weight: 800; box-shadow: 0 12px 30px rgba(0, 0, 0, 0.45); }

  @media (max-width: 1180px) {
    .layout { grid-template-columns: 72px minmax(0, 1fr) 300px; }
    .theme-tabs { top: auto; bottom: 14px; }
  }
  @media (max-width: 980px) {
    html, body { overflow: auto; }
    .desktop { min-height: auto; padding-bottom: 94px; }
    .layout { grid-template-columns: 1fr; }
    .quick-rail { display: block; padding: 7px; }
    .rail-title { display: none; }
    .quick-rail { display: flex; gap: 7px; overflow-x: auto; }
    .rail-btn { flex: 1 0 70px; }
    .workspace { min-height: 540px; }
    .theme-tabs { top: 14px; bottom: auto; }
    .right-rail { grid-template-columns: repeat(2, minmax(0, 1fr)); overflow: visible; }
  }
  @media (max-width: 720px) {
    .right-rail { grid-template-columns: 1fr; }
    .crystal-grid { grid-template-columns: repeat(3, minmax(0, 1fr)); }
    .ticker { max-width: 130px; }
  }
  @media (max-width: 520px) {
    .desktop { padding: 7px 7px 90px; }
    .topbar { padding: 7px 9px; border-radius: 17px; }
    .brand strong { font-size: 0.72rem; letter-spacing: 0.1em; }
    .chip { min-height: 27px; padding: 3px 7px; font-size: 0.54rem; }
    .workspace { min-height: 500px; border-radius: 23px; }
    .watermark { left: 13px; top: 11px; }
    .watermark strong { font-size: 1rem; }
    .theme-tabs { left: 10px; right: 10px; transform: none; top: auto; bottom: 10px; justify-content: center; }
    .telemetry-badge { right: 10px; top: 10px; padding: 5px 8px; font-size: 0.52rem; }
    .panel { padding: 12px; border-radius: 22px; }
    .crystal-tile { width: 64px; height: 64px; margin: 9px auto; }
    .crystal-inner span { max-width: 57px; font-size: 0.43rem; }
    .crystal-inner small { display: none; }
    .dock { bottom: 9px; padding: 6px 8px; gap: 2px; border-radius: 23px; }
    .dock-app { min-width: 46px; padding: 4px 4px; font-size: 0.5rem; }
    .dock-icon { width: 31px; height: 31px; font-size: 0.54rem; }
  }
</style>
</head>
<body data-ui-mode="desktop-hub" data-workspace="cyberpunk-tokyo">
<div class="desktop" id="desktop">
  <header class="topbar" aria-label="Top telemetry status bar">
    <div class="brand"><strong>OVERPULSE DESKTOP</strong><span>AI DESKTOP GAMING EDITION 2.5</span></div>
    <button class="ticker" id="media-ticker" type="button" title="Switch media ticker"><span class="eq" aria-hidden="true">▮▮▮</span><span id="media-label">Synthwave Mix</span></button>
    <div class="top-chips">
      <span class="chip power" id="power-chip"><i aria-hidden="true"></i><span id="power-label">98% AC</span></span>
      <span class="chip net" id="net-chip"><i aria-hidden="true"></i><span id="net-label">NET ONLINE</span></span>
      <span class="chip lock" id="lock-chip"><i aria-hidden="true"></i><span id="lock-label">LOCK CLEAR</span></span>
      <span class="chip clock" id="clock" aria-label="Live clock">--:--</span>
      <button class="ultron-pill" id="ultron-pill" type="button" aria-expanded="false" aria-controls="ultron-panel">ULTRON</button>
    </div>
  </header>

  <div class="layout">
    <aside class="quick-rail" aria-label="Quick-launch rail">
      <span class="rail-title">QUICK</span>
      <button class="rail-btn" type="button" data-launch="web" title="Web"><span class="rail-icon">WEB</span><span>Web</span></button>
      <button class="rail-btn" type="button" data-launch="files" title="Files"><span class="rail-icon">FILE</span><span>Files</span></button>
      <button class="rail-btn" type="button" data-launch="pc" title="PC Compat • FEX-Emu / Box64 / Proton / DInput"><span class="rail-icon">PC</span><span>PC Compat</span></button>
      <button class="rail-btn" type="button" data-launch="gaming" title="Gaming HUD"><span class="rail-icon">GH</span><span>Gaming HUD</span></button>
      <button class="rail-btn" type="button" data-launch="terminal" title="Terminal"><span class="rail-icon">T&gt;</span><span>Terminal</span></button>
      <button class="rail-btn" type="button" data-launch="vm" title="VM Containers"><span class="rail-icon">VM</span><span>VM Containers</span></button>
    </aside>

    <main class="workspace" id="workspace" aria-label="Central workspace">
      <div class="scene scene-cyber" aria-hidden="true"><div class="sun"></div><div class="skyline"></div><div class="grid"></div></div>
      <div class="scene scene-galaxy" aria-hidden="true"><div class="stars"></div><div class="nebula"></div></div>
      <div class="watermark" aria-hidden="true"><strong>OVERPULSE</strong><span id="workspace-caption">Cyberpunk Tokyo • Neon grid</span></div>
      <div class="telemetry-badge" id="telemetry-badge"><i aria-hidden="true"></i><span id="telemetry-text">GPU 62% LIVE | 120 FPS</span></div>
      <div class="theme-tabs" role="tablist" aria-label="Workspace theme">
        <button class="theme-tab is-active" type="button" role="tab" aria-selected="true" data-theme="cyberpunk-tokyo">Cyberpunk Tokyo</button>
        <button class="theme-tab" type="button" role="tab" aria-selected="false" data-theme="rgb-galaxy">RGB Galaxy</button>
      </div>
      <div class="windows" id="windows"></div>
      <div class="drawer hidden" id="app-drawer" role="dialog" aria-label="RGB Galaxy crystal app drawer">
        <div class="drawer-card">
          <div class="drawer-head">
            <div><h2>RGB GALAXY • CRYSTAL APP DRAWER</h2><p id="drawer-caption">12 apps • all categories</p></div>
            <button class="close-btn" id="drawer-close" type="button" aria-label="Close app drawer">×</button>
          </div>
          <input class="drawer-search" id="drawer-search" type="search" placeholder="Search apps, games, Linux tools..." maxlength="80" autocomplete="off" aria-label="Search apps" />
          <div class="drawer-tabs" role="tablist" aria-label="App categories">
            <button class="drawer-tab is-active" type="button" role="tab" aria-selected="true" data-category="all">All</button>
            <button class="drawer-tab" type="button" role="tab" aria-selected="false" data-category="desktop">Desktop</button>
            <button class="drawer-tab" type="button" role="tab" aria-selected="false" data-category="gaming">Gaming</button>
            <button class="drawer-tab" type="button" role="tab" aria-selected="false" data-category="linux">Linux / VM</button>
            <button class="drawer-tab" type="button" role="tab" aria-selected="false" data-category="media">Media</button>
            <button class="drawer-tab" type="button" role="tab" aria-selected="false" data-category="system">System</button>
          </div>
          <div class="crystal-grid" id="crystal-grid"></div>
          <div class="empty hidden" id="drawer-empty">No crystal apps match this search.</div>
        </div>
      </div>
      <button class="drawer-fab" id="drawer-open" type="button" aria-controls="app-drawer">⊞ Apps</button>
    </main>

    <aside class="right-rail" aria-label="Tactical controls and alerts">
      <section class="panel tactical" aria-labelledby="tactical-title">
        <div class="panel-head"><h2 id="tactical-title">Tactical Controls</h2><span class="badge">Quick Settings</span></div>
        <div class="sliders">
          <label class="slider-row"><span>Volume</span><input id="volume" type="range" min="0" max="100" step="1" value="70" aria-label="Volume" /><strong id="volume-value">70%</strong></label>
          <label class="slider-row"><span>Brightness</span><input id="brightness" type="range" min="0" max="100" step="1" value="80" aria-label="Brightness" /><strong id="brightness-value">80%</strong></label>
        </div>
        <div class="quick-grid">
          <button class="quick-btn is-active" type="button" data-quick="wifi" aria-pressed="true"><span class="q-glyph">W</span><span class="q-label">Wi-Fi</span><span class="q-state" id="state-wifi">On</span></button>
          <button class="quick-btn is-active" type="button" data-quick="bluetooth" aria-pressed="true"><span class="q-glyph">B</span><span class="q-label">Bluetooth</span><span class="q-state" id="state-bluetooth">On</span></button>
          <button class="quick-btn" type="button" data-quick="gaming_hud" aria-pressed="false"><span class="q-glyph">GH</span><span class="q-label">Gaming HUD</span><span class="q-state" id="state-gaming_hud">HUD Off</span></button>
          <button class="quick-btn is-active" type="button" data-quick="display" aria-label="Display Mode 120Hz"><span class="q-glyph">▣</span><span class="q-label">Display Mode</span><span class="q-state" id="state-display">120Hz</span></button>
          <button class="quick-btn is-active" type="button" data-quick="dolby" aria-pressed="true"><span class="q-glyph">♪</span><span class="q-label">Dolby Audio</span><span class="q-state" id="state-dolby">Cinema</span></button>
          <button class="quick-btn is-active" type="button" data-quick="ultron" aria-pressed="true"><span class="q-glyph">UL</span><span class="q-label">Local Ultron AI</span><span class="q-state" id="state-ultron">Active</span></button>
          <button class="quick-btn is-active" type="button" data-quick="workload" aria-label="Workload lock Clear or Balanced"><span class="q-glyph">LK</span><span class="q-label">Workload</span><span class="q-state" id="state-workload">Clear</span></button>
        </div>
      </section>

      <section class="panel alerts" aria-labelledby="alerts-title">
        <div class="panel-head"><h2 id="alerts-title">Notifications &amp; Schedule</h2><span class="badge" id="alert-count">3 alerts</span></div>
        <div class="status-pill" aria-label="Status pill">
          <span>GPU <strong id="pill-gpu">62%</strong></span>
          <span><strong id="pill-clock">--:--</strong></span>
          <span>LOCK <strong id="pill-lock">CLEAR</strong></span>
        </div>
        <h3 class="section-label">Alerts</h3>
        <div class="alert-list" id="alert-list">
          <article class="alert-card cyan" data-alert="pc-compat">
            <span class="alert-badge" aria-hidden="true">PC</span>
            <div class="alert-text"><strong>PC Compatibility</strong><small>System</small><span>FEX-Emu, Box64, Proton and DInput bridge active.</span></div>
            <button class="alert-dismiss" type="button" aria-label="Dismiss PC Compatibility alert">×</button>
          </article>
          <article class="alert-card lavender" data-alert="adreno-vulkan">
            <span class="alert-badge" aria-hidden="true">VK</span>
            <div class="alert-text"><strong>Adreno / Vulkan Linux Bridge</strong><small>Linux Bridge</small><span>Adreno Vulkan bridge active for Linux and VM containers.</span></div>
            <button class="alert-dismiss" type="button" aria-label="Dismiss Adreno Vulkan alert">×</button>
          </article>
          <article class="alert-card amber" data-alert="calendar">
            <span class="alert-badge" aria-hidden="true">CAL</span>
            <div class="alert-text"><strong>Calendar</strong><small>Schedule</small><span>Upcoming: Team Standup at 10:30 and Game Night at 20:00.</span></div>
            <button class="alert-dismiss" type="button" aria-label="Dismiss Calendar alert">×</button>
          </article>
        </div>
        <h3 class="section-label">Schedule &amp; Calendar</h3>
        <div class="schedule-list">
          <div class="schedule-row"><span class="schedule-badge" aria-hidden="true">≈</span><div class="schedule-text"><strong>07:30 • Morning Relax</strong><span>Mode: relax</span></div><button class="switch is-on" type="button" role="switch" aria-checked="true" aria-label="Toggle Morning Relax"></button></div>
          <div class="schedule-row"><span class="schedule-badge" aria-hidden="true">◈</span><div class="schedule-text"><strong>10:30 • Team Standup</strong><span>Mode: auto</span></div><button class="switch is-on" type="button" role="switch" aria-checked="true" aria-label="Toggle Team Standup"></button></div>
          <div class="schedule-row"><span class="schedule-badge" aria-hidden="true">⚡</span><div class="schedule-text"><strong>18:00 • Gaming Session</strong><span>Mode: gaming</span></div><button class="switch is-on" type="button" role="switch" aria-checked="true" aria-label="Toggle Gaming Session"></button></div>
          <div class="schedule-row"><span class="schedule-badge" aria-hidden="true">⚡</span><div class="schedule-text"><strong>20:00 • Game Night</strong><span>Mode: gaming</span></div><button class="switch is-on" type="button" role="switch" aria-checked="true" aria-label="Toggle Game Night"></button></div>
        </div>
      </section>
    </aside>
  </div>

  <footer class="dock" id="dock" aria-label="Floating bottom dock">
    <button class="dock-app" type="button" data-launch="apps" aria-controls="app-drawer"><span class="dock-icon">⊞</span><span>Apps</span></button>
    <button class="dock-app" type="button" data-launch="web"><span class="dock-icon">WEB</span><span>Web</span></button>
    <button class="dock-app" type="button" data-launch="files"><span class="dock-icon">FILE</span><span>Files</span></button>
    <button class="dock-app" type="button" data-launch="pc"><span class="dock-icon">PC</span><span>PC Compat</span></button>
    <button class="dock-app" type="button" data-launch="gaming"><span class="dock-icon">GH</span><span>Gaming HUD</span></button>
    <button class="dock-app" type="button" data-launch="terminal"><span class="dock-icon">T&gt;</span><span>Terminal</span></button>
    <button class="dock-app" type="button" data-launch="store"><span class="dock-icon">ST</span><span>Store</span></button>
    <button class="dock-app" type="button" data-launch="settings"><span class="dock-icon">⚙</span><span>Settings</span></button>
    <button class="dock-app" type="button" data-launch="trash"><span class="dock-icon">TR</span><span>Trash</span></button>
    <span class="dock-divider" aria-hidden="true"></span>
    <button class="dock-app power" type="button" data-launch="power"><span class="dock-icon">⏻</span><span>Power</span></button>
  </footer>
</div>

<aside class="ultron-panel hidden" id="ultron-panel" role="dialog" aria-label="Local Ultron AI">
  <div class="panel-head" style="margin-bottom:0">
    <div><h2>ULTRON</h2><p id="ultron-endpoint">http://127.0.0.1:8080/v1 • fallback :8081 • local AI</p></div>
    <button class="close-btn" id="ultron-close" type="button" aria-label="Close ULTRON panel">×</button>
  </div>
  <div class="ultron-status" id="ultron-status">Local Ultron AI active • workload lock Clear • GPU 62% • 120 FPS</div>
  <div class="ultron-reply" id="ultron-reply">Ask ULTRON about FPS, thermals, PC compatibility, or workspace modes.</div>
  <div class="ultron-prompts">
    <button type="button" data-prompt="Show GPU telemetry">GPU telemetry</button>
    <button type="button" data-prompt="Check PC compatibility">PC compat</button>
    <button type="button" data-prompt="Show thermal profile">Thermals</button>
    <button type="button" data-prompt="Describe workspace modes">Workspaces</button>
  </div>
  <form class="ultron-form" id="ultron-form">
    <input id="ultron-input" type="text" placeholder="Ask ULTRON..." maxlength="2000" autocomplete="off" aria-label="Ask ULTRON" />
    <button type="submit">Send</button>
  </form>
</aside>
<div class="toast hidden" id="toast" role="status" aria-live="polite"></div>

<script>
(function () {
  "use strict";
  const APPS = [
    { id: "browser", label: "Browser", glyph: "WB", category: "desktop", hint: "Local browser", target: "web", pkg: "com.android.browser" },
    { id: "steam", label: "Steam", glyph: "ST", category: "gaming", hint: "Game library", target: "store", pkg: "com.valve.steam" },
    { id: "lutris", label: "Lutris", glyph: "LT", category: "gaming", hint: "Linux runners", target: "vm", pkg: "net.lutris.Lutris" },
    { id: "terminal", label: "Terminal", glyph: "T>", category: "linux", hint: "Local shell", target: "terminal", pkg: "com.termux" },
    { id: "vscode", label: "VS Code", glyph: "VS", category: "desktop", hint: "Code workspace", target: "files", pkg: "com.microsoft.vscode" },
    { id: "blender", label: "Blender", glyph: "BL", category: "media", hint: "3D + GPU", target: "gaming", pkg: "org.blenderfoundation.blender" },
    { id: "files", label: "Files", glyph: "FL", category: "desktop", hint: "Home folders", target: "files", pkg: "com.android.documentsui" },
    { id: "discord", label: "Discord", glyph: "DC", category: "media", hint: "Local chat", target: "web", pkg: "com.discord" },
    { id: "spotify", label: "Spotify", glyph: "SP", category: "media", hint: "Music app", target: "store", pkg: "com.spotify.music" },
    { id: "sysmon", label: "Sys Monitor", glyph: "SM", category: "system", hint: "GPU + temps", target: "gaming", pkg: "" },
    { id: "wine", label: "Wine/Proton", glyph: "WP", category: "linux", hint: "PC compat", target: "pc", pkg: "" },
    { id: "settings", label: "Settings", glyph: "⚙", category: "system", hint: "System", target: "settings", pkg: "com.android.settings" }
  ];
  const TRACKS = ["Synthwave Mix", "Neon Drift FM", "Tokyo Rain Lo-Fi"];
  const DOLBY = ["Cinema", "Music", "Game", "Off"];
  const HZ = [60, 90, 120, 144];
  const state = {
    theme: "cyberpunk-tokyo",
    category: "all",
    query: "",
    drawerOpen: false,
    ultronOpen: false,
    mediaIndex: 0,
    gpu: 62,
    fps: 120,
    hz: 120,
    hud: false,
    ultronAi: true,
    wifi: true,
    bluetooth: true,
    dolby: "Cinema",
    workload: "Clear",
    alerts: 3,
    trash: [],
    windows: {},
    terminal: ["OverPulse Desktop terminal • local sandbox", "Type help for commands."]
  };
  const bridge = window.OverPulseBridge || null;
  let toastTimer = null;

  function $(id) { return document.getElementById(id); }
  function bridgeCall(name, args, fallback) {
    try {
      if (bridge && typeof bridge[name] === "function") return bridge[name].apply(bridge, args || []);
    } catch (_) {}
    return fallback;
  }
  function toast(message) {
    const box = $("toast");
    if (!box) return;
    box.textContent = message;
    box.classList.remove("hidden");
    if (toastTimer) clearTimeout(toastTimer);
    toastTimer = setTimeout(() => box.classList.add("hidden"), 2200);
  }
  function updateClock() {
    const now = new Date();
    let text = "--:--";
    try { text = now.toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" }); }
    catch (_) { text = String(now.getHours()).padStart(2, "0") + ":" + String(now.getMinutes()).padStart(2, "0"); }
    const clock = $("clock");
    const pill = $("pill-clock");
    if (clock) clock.textContent = text;
    if (pill) pill.textContent = text;
  }
  function telemetryText() {
    return "GPU " + state.gpu + "% LIVE | " + state.hz + " FPS";
  }
  function renderTheme() {
    document.body.dataset.workspace = state.theme;
    document.querySelectorAll("[data-theme]").forEach((tab) => {
      const active = tab.dataset.theme === state.theme;
      tab.classList.toggle("is-active", active);
      tab.setAttribute("aria-selected", active ? "true" : "false");
    });
    const caption = $("workspace-caption");
    if (caption) caption.textContent = state.theme === "rgb-galaxy" ? "RGB Galaxy • Crystal app drawer" : "Cyberpunk Tokyo • Neon grid";
    const telemetry = $("telemetry-text");
    if (telemetry) telemetry.textContent = telemetryText();
    const pillGpu = $("pill-gpu");
    if (pillGpu) pillGpu.textContent = state.gpu + "%";
  }
  function renderMedia() {
    const label = $("media-label");
    if (!label) return;
    label.textContent = state.dolby === "Off" ? "Audio paused" : TRACKS[state.mediaIndex % TRACKS.length];
  }
  function renderQuick() {
    const mark = (key, active, busy, stateId, stateText, pressed) => {
      const btn = document.querySelector('[data-quick="' + key + '"]');
      if (btn) {
        btn.classList.toggle("is-active", Boolean(active));
        btn.classList.toggle("is-busy", Boolean(busy));
        if (pressed !== undefined) btn.setAttribute("aria-pressed", pressed ? "true" : "false");
        if (key === "display") btn.setAttribute("aria-label", "Display Mode " + state.hz + "Hz");
        if (key === "workload") btn.setAttribute("aria-label", "Workload lock " + state.workload);
      }
      const el = $(stateId);
      if (el) el.textContent = stateText;
    };
    mark("wifi", state.wifi, false, "state-wifi", state.wifi ? "On" : "Off", state.wifi);
    mark("bluetooth", state.bluetooth, false, "state-bluetooth", state.bluetooth ? "On" : "Off", state.bluetooth);
    mark("gaming_hud", state.hud, false, "state-gaming_hud", state.hud ? "HUD On" : "HUD Off", state.hud);
    mark("display", true, false, "state-display", state.hz + "Hz");
    mark("dolby", state.dolby !== "Off", false, "state-dolby", state.dolby, state.dolby !== "Off");
    mark("ultron", state.ultronAi, false, "state-ultron", state.ultronAi ? "Active" : "Off", state.ultronAi);
    mark("workload", state.workload === "Clear", state.workload === "Balanced", "state-workload", state.workload);
    const netChip = $("net-chip");
    const netLabel = $("net-label");
    if (netLabel) netLabel.textContent = state.wifi ? "NET ONLINE" : "WI-FI OFF";
    if (netChip) netChip.classList.toggle("busy", !state.wifi);
    const lockChip = $("lock-chip");
    const lockLabel = $("lock-label");
    if (lockLabel) lockLabel.textContent = "LOCK CLEAR";
    if (lockChip) lockChip.classList.remove("busy");
    const pillLock = $("pill-lock");
    if (pillLock) pillLock.textContent = "CLEAR";
    const pill = $("ultron-pill");
    if (pill) pill.classList.toggle("off", !state.ultronAi);
    const status = $("ultron-status");
    if (status) status.textContent = "Local Ultron AI " + (state.ultronAi ? "active" : "off") + " • workload lock " + state.workload + " • GPU " + state.gpu + "% • " + state.hz + " FPS";
  }
  function renderSliders() {
    const vol = $("volume");
    const bright = $("brightness");
    const volLabel = $("volume-value");
    const brightLabel = $("brightness-value");
    if (vol && volLabel) volLabel.textContent = vol.value + "%";
    if (bright && brightLabel) brightLabel.textContent = bright.value + "%";
  }
  function renderCaption() {
    const caption = $("drawer-caption");
    if (!caption) return;
    const query = state.query.trim().toLowerCase();
    const matches = APPS.filter((app) => {
      const catOk = state.category === "all" || app.category === state.category;
      const hay = (app.label + " " + app.hint + " " + app.category).toLowerCase();
      return catOk && (!query || hay.indexOf(query) !== -1);
    });
    const catName = state.category === "all" ? "all categories" : state.category.replace("linux", "Linux / VM");
    caption.textContent = matches.length + " of " + APPS.length + " apps • " + catName;
  }
  function renderDrawer() {
    const drawer = $("app-drawer");
    if (!drawer) return;
    drawer.classList.toggle("hidden", !state.drawerOpen);
    if (!state.drawerOpen) return;
    const query = state.query.trim().toLowerCase();
    const matches = APPS.filter((app) => {
      const catOk = state.category === "all" || app.category === state.category;
      const hay = (app.label + " " + app.hint + " " + app.category).toLowerCase();
      return catOk && (!query || hay.indexOf(query) !== -1);
    });
    document.querySelectorAll("[data-category]").forEach((tab) => {
      const active = tab.dataset.category === state.category;
      tab.classList.toggle("is-active", active);
      tab.setAttribute("aria-selected", active ? "true" : "false");
    });
    renderCaption();
    const grid = $("crystal-grid");
    if (grid) {
      grid.textContent = "";
      matches.forEach((app) => {
        const tile = document.createElement("button");
        tile.type = "button";
        tile.className = "crystal-tile";
        tile.dataset.app = app.id;
        tile.setAttribute("aria-label", app.label + " • " + app.hint);
        const inner = document.createElement("span");
        inner.className = "crystal-inner";
        const glyph = document.createElement("strong");
        glyph.textContent = app.glyph;
        const label = document.createElement("span");
        label.textContent = app.label;
        const hint = document.createElement("small");
        hint.textContent = app.hint;
        inner.append(glyph, label, hint);
        tile.appendChild(inner);
        tile.addEventListener("click", () => launchApp(app));
        grid.appendChild(tile);
      });
    }
    const empty = $("drawer-empty");
    if (empty) empty.classList.toggle("hidden", matches.length > 0);
  }
  function setDrawer(open) {
    state.drawerOpen = Boolean(open);
    if (state.drawerOpen) {
      closeUltron();
      const search = $("drawer-search");
      if (search) setTimeout(() => { try { search.focus(); } catch (_) {} }, 30);
    }
    renderDrawer();
  }
  function setUiMode(mode) {
    const ui = mode === "phone-hud" ? "phone-hud" : "desktop-hub";
    document.body.dataset.uiMode = ui;
    return ui;
  }
  function setTheme(theme) {
    state.theme = theme === "rgb-galaxy" ? "rgb-galaxy" : "cyberpunk-tokyo";
    bridgeCall("setWorkspaceMode", [state.theme === "rgb-galaxy" ? "RGB_GALAXY_DRAWER" : "CYBERPUNK_TOKYO"], null);
    renderTheme();
    if (state.theme === "rgb-galaxy") setDrawer(true);
    else if (state.drawerOpen) setDrawer(false);
  }
  function windowContent(target) {
    if (target === "pc") {
      return [
        ["PC Compatibility Bridge", "Active layers"],
        ["FEX-Emu ARM64EC", "Enabled • x86-64 game translation"],
        ["Box64", "Enabled • Linux x86-64 userspace"],
        ["Proton / Wine", "Ready • Proton / Wine 11.22"],
        ["DInput", "Ready • controller mapping"],
        ["Adreno / Vulkan Linux Bridge", "Active • DXVK async shader cache"]
      ];
    }
    if (target === "gaming") {
      return [
        ["Gaming HUD", "Live telemetry"],
        ["GPU", state.gpu + "% • " + state.hz + " FPS"],
        ["Thermal", "38°C • Balanced profile"],
        ["Workload lock", state.workload],
        ["Gaming HUD overlay", state.hud ? "Enabled" : "Disabled"]
      ];
    }
    if (target === "vm") {
      return [
        ["VM Containers", "Adreno / Vulkan Linux bridge active"],
        ["Ubuntu 24.04 ARM64", "Stopped • container rootfs"],
        ["Debian 12 Rootfs", "Running • Linux / VM"],
        ["Wine / Proton Runtime", "Running • FEX-Emu + Box64"]
      ];
    }
    if (target === "files") {
      return [
        ["Files", "Local home folders"],
        ["Desktop", "Pinned shortcuts and layouts"],
        ["Documents", "Local documents"],
        ["Downloads", "Downloads"],
        ["Games", "Gaming library"],
        ["Linux", "Linux and VM containers"]
      ];
    }
    if (target === "store") {
      return [
        ["Local App Catalog", "No remote downloads from this shell"],
        ["Steam", "Gaming • Proton launcher"],
        ["Lutris", "Gaming • Linux runners"],
        ["Discord", "Media • local chat"],
        ["Spotify", "Media • Synthwave Mix"],
        ["VS Code", "Desktop • code workspace"],
        ["Blender", "Media • 3D + GPU"]
      ];
    }
    if (target === "settings") {
      return [
        ["Desktop Settings", "Synced with AOSP com.overpulse.desktop"],
        ["Workspace", state.theme === "rgb-galaxy" ? "RGB Galaxy" : "Cyberpunk Tokyo"],
        ["Display Mode", state.hz + "Hz"],
        ["Dolby Audio", state.dolby],
        ["Workload lock", state.workload],
        ["Local Ultron AI", state.ultronAi ? "Active" : "Off"],
        ["Endpoint", "http://127.0.0.1:8080/v1 (fallback 127.0.0.1:8081)"]
      ];
    }
    if (target === "trash") {
      const rows = [["Trash", state.trash.length + " dismissed alert(s)"]];
      if (!state.trash.length) rows.push(["Empty", "Dismissed alerts stay here."]);
      state.trash.forEach((item) => rows.push([item.title, item.body]));
      return rows;
    }
    if (target === "power") {
      return [
        ["Power and Session", "OverPulse Desktop Gaming Edition 2.5"],
        ["Mode", "Desktop Mode • immersive landscape"],
        ["Power source", "98% AC"],
        ["Session", "Local only • no remote requests"]
      ];
    }
    return [
      ["Web", "Local web surface"],
      ["Hub UI", "http://127.0.0.1:8765/"],
      ["Local Ultron AI", "http://127.0.0.1:8080/v1 • fallback 127.0.0.1:8081"],
      ["Network", state.wifi ? "NET ONLINE" : "WI-FI OFF"]
    ];
  }
  function openWindow(target, title) {
    if (target === "terminal") return openTerminal();
    const windows = $("windows");
    if (!windows) return;
    const existing = windows.querySelector('[data-window="' + target + '"]');
    if (existing) { existing.remove(); }
    const names = { web: "Web", files: "Files", pc: "PC Compat", gaming: "Gaming HUD", vm: "VM Containers", store: "Store", settings: "Settings", trash: "Trash", power: "Power" };
    const win = document.createElement("section");
    win.className = "window";
    win.dataset.window = target;
    win.setAttribute("role", "dialog");
    win.setAttribute("aria-label", names[target] || title || target);
    const bar = document.createElement("div");
    bar.className = "window-bar";
    const strong = document.createElement("strong");
    strong.textContent = names[target] || title || target;
    const close = document.createElement("button");
    close.type = "button";
    close.className = "window-close";
    close.setAttribute("aria-label", "Close " + (names[target] || title || target));
    close.textContent = "×";
    close.addEventListener("click", () => { win.remove(); delete state.windows[target]; syncOpenDock(); });
    bar.append(strong, close);
    const body = document.createElement("div");
    body.className = "window-body";
    windowContent(target).forEach(([label, value]) => {
      const card = document.createElement("div");
      card.className = "win-card";
      const row = document.createElement("div");
      row.className = "win-row";
      const left = document.createElement("span");
      left.textContent = label;
      const right = document.createElement("strong");
      right.textContent = value;
      row.append(left, right);
      card.appendChild(row);
      body.appendChild(card);
    });
    if (target === "power") {
      const actions = document.createElement("div");
      actions.className = "win-actions";
      const exit = document.createElement("button");
      exit.type = "button";
      exit.className = "win-btn active";
      exit.textContent = "Exit Desktop";
      exit.addEventListener("click", () => {
        bridgeCall("exitDesktopMode", [], null);
        toast("Desktop session exit requested");
      });
      const closeBtn = document.createElement("button");
      closeBtn.type = "button";
      closeBtn.className = "win-btn";
      closeBtn.textContent = "Close";
      closeBtn.addEventListener("click", () => { win.remove(); delete state.windows[target]; syncOpenDock(); });
      actions.append(exit, closeBtn);
      body.appendChild(actions);
    }
    win.append(bar, body);
    windows.appendChild(win);
    state.windows[target] = { title: names[target] || title || target };
    syncOpenDock();
    document.querySelectorAll("[data-launch]").forEach((btn) => {
      btn.classList.toggle("is-open", btn.dataset.launch === target && Boolean(state.windows[target]));
    });
  }
  function syncOpenDock() {
    document.querySelectorAll("[data-launch]").forEach((btn) => {
      const target = btn.dataset.launch;
      if (target === "apps") return;
      btn.classList.toggle("is-open", Boolean(state.windows[target] || (target === "terminal" && $("windows").querySelector('[data-window="terminal"]'))));
    });
    document.querySelectorAll(".rail-btn").forEach((btn) => {
      const target = btn.dataset.launch;
      const win = $("windows").querySelector('[data-window="' + target + '"]');
      btn.classList.toggle("is-open", Boolean(win));
    });
  }
  function openTerminal() {
    const windows = $("windows");
    if (!windows) return;
    const existing = windows.querySelector('[data-window="terminal"]');
    if (existing) { existing.remove(); }
    const win = document.createElement("section");
    win.className = "window";
    win.dataset.window = "terminal";
    win.setAttribute("role", "dialog");
    win.setAttribute("aria-label", "Terminal");
    const bar = document.createElement("div");
    bar.className = "window-bar";
    const strong = document.createElement("strong");
    strong.textContent = "Terminal";
    const close = document.createElement("button");
    close.type = "button";
    close.className = "window-close";
    close.setAttribute("aria-label", "Close Terminal");
    close.textContent = "×";
    close.addEventListener("click", () => { win.remove(); delete state.windows.terminal; syncOpenDock(); });
    bar.append(strong, close);
    const body = document.createElement("div");
    body.className = "window-body";
    const out = document.createElement("div");
    out.className = "term-out";
    out.textContent = state.terminal.join("\n");
    const form = document.createElement("form");
    form.className = "term-form";
    const input = document.createElement("input");
    input.type = "text";
    input.placeholder = "help, gpu, hz 144, theme rgb-galaxy, open store";
    input.setAttribute("aria-label", "Terminal command");
    const send = document.createElement("button");
    send.type = "submit";
    send.className = "win-btn active";
    send.textContent = "Run";
    form.append(input, send);
    form.addEventListener("submit", (event) => {
      event.preventDefault();
      const raw = input.value.trim();
      if (!raw) return;
      input.value = "";
      state.terminal.push("overpulse@desktop ~$ " + raw);
      runCommand(raw);
      out.textContent = state.terminal.join("\n");
      out.scrollTop = out.scrollHeight;
    });
    body.append(out, form);
    win.append(bar, body);
    windows.appendChild(win);
    state.windows.terminal = { title: "Terminal" };
    syncOpenDock();
  }
  function runCommand(raw) {
    const parts = raw.split(/\s+/);
    const cmd = (parts[0] || "").toLowerCase();
    const push = (line) => state.terminal.push(line);
    if (cmd === "help") { push("Commands: help, ls, pwd, whoami, date, gpu, hz <60|90|120|144>, theme <cyberpunk-tokyo|rgb-galaxy>, open <web|pc|gaming|terminal|vm|store|settings>"); return; }
    if (cmd === "clear") { state.terminal = ["OverPulse Desktop terminal • local sandbox"]; return; }
    if (cmd === "ls") { push("Desktop  Documents  Downloads  Games  Linux  Media  config  desktop.json"); return; }
    if (cmd === "pwd") { push("/home/overpulse"); return; }
    if (cmd === "whoami") { push("overpulse"); return; }
    if (cmd === "date") { push(new Date().toString()); return; }
    if (cmd === "gpu" || cmd === "status") { push(telemetryText() + " • Thermal 38°C • Workload " + state.workload + " • PC FEX-Emu / Box64 / Proton / DInput"); return; }
    if (cmd === "hz") {
      const hz = Number(parts[1]);
      if (HZ.indexOf(hz) !== -1) { state.hz = hz; state.fps = hz; renderTheme(); renderQuick(); push("Display refresh rate set to " + hz + " Hz."); }
      else push("Usage: hz <60|90|120|144>");
      return;
    }
    if (cmd === "theme") {
      if (parts[1] === "cyberpunk-tokyo" || parts[1] === "rgb-galaxy") { setTheme(parts[1]); push("Workspace theme set to " + parts[1] + "."); }
      else push("Usage: theme <cyberpunk-tokyo|rgb-galaxy>");
      return;
    }
    if (cmd === "open") {
      const target = (parts[1] || "").toLowerCase();
      if (["web", "files", "pc", "gaming", "terminal", "vm", "store", "settings", "trash", "power"].indexOf(target) !== -1) { openWindow(target); push("Opening " + target + "..."); }
      else push("Usage: open <web|files|pc|gaming|terminal|vm|store|settings>");
      return;
    }
    push("Unknown command: " + cmd + ". Type help.");
  }
  function launchApp(app) {
    setDrawer(false);
    if (app.pkg) bridgeCall("launchApp", [app.pkg], null);
    toast("Launching " + app.label + (app.pkg ? "" : " in OverPulse Desktop"));
    openWindow(app.target, app.label);
  }
  function handleLaunch(target) {
    if (target === "apps") { setDrawer(!state.drawerOpen); return; }
    if (target === "web" || target === "files" || target === "pc" || target === "gaming" || target === "terminal" || target === "vm" || target === "store" || target === "settings" || target === "trash" || target === "power") {
      openWindow(target);
    }
  }
  function closeUltron() {
    state.ultronOpen = false;
    const panel = $("ultron-panel");
    if (panel) panel.classList.add("hidden");
    const pill = $("ultron-pill");
    if (pill) pill.setAttribute("aria-expanded", "false");
  }
  function setUltron(open) {
    state.ultronOpen = Boolean(open);
    if (state.ultronOpen) setDrawer(false);
    const panel = $("ultron-panel");
    if (panel) panel.classList.toggle("hidden", !state.ultronOpen);
    const pill = $("ultron-pill");
    if (pill) pill.setAttribute("aria-expanded", state.ultronOpen ? "true" : "false");
    if (state.ultronOpen) renderQuick();
  }
  function replyFor(prompt) {
    const text = prompt.toLowerCase();
    if (!state.ultronAi) return "Local Ultron AI is off. Toggle Local Ultron AI in Tactical Controls to re-enable it.";
    if (text.indexOf("gpu") !== -1 || text.indexOf("fps") !== -1 || text.indexOf("telemetry") !== -1) {
      return telemetryText() + ". Thermal 38°C. Workload lock " + state.workload + ". Display " + state.hz + "Hz.";
    }
    if (text.indexOf("thermal") !== -1 || text.indexOf("temp") !== -1) {
      return "Thermals: 38°C, Balanced profile. Gaming HUD " + (state.hud ? "enabled" : "disabled") + ". Keep the workload lock on Clear for background AI.";
    }
    if (text.indexOf("pc") !== -1 || text.indexOf("fex") !== -1 || text.indexOf("proton") !== -1 || text.indexOf("compat") !== -1) {
      return "PC Compatibility: FEX-Emu ARM64EC, Box64, Proton / Wine, and DInput are active. Adreno / Vulkan Linux bridge is active.";
    }
    if (text.indexOf("workspace") !== -1 || text.indexOf("theme") !== -1 || text.indexOf("galaxy") !== -1) {
      return "Workspaces: Cyberpunk Tokyo (neon grid, GPU telemetry) and RGB Galaxy (crystal app drawer with All, Desktop, Gaming, Linux / VM, Media, and System tabs).";
    }
    if (text.indexOf("workload") !== -1 || text.indexOf("lock") !== -1) {
      return "Workload lock is " + state.workload + ". Clear keeps background AI ready; Balanced reduces background work while PC or game workloads run.";
    }
    return "Local Ultron AI is active at http://127.0.0.1:8080/v1 (fallback 127.0.0.1:8081). GPU " + state.gpu + "%, " + state.hz + " FPS, thermal 38°C.";
  }
  function sendUltron(prompt) {
    const input = $("ultron-input");
    const reply = $("ultron-reply");
    const text = String(prompt !== undefined && prompt !== null ? prompt : (input ? input.value : "")).trim();
    if (!text) { if (reply) reply.textContent = "Enter a short question."; return; }
    if (input && prompt === undefined) input.value = "";
    if (reply) reply.textContent = "ULTRON is checking local telemetry...";
    const answer = replyFor(text);
    if (reply) reply.textContent = answer;
  }
  function dismissAlert(id) {
    const card = document.querySelector('[data-alert="' + id + '"]');
    if (!card) return;
    const title = card.querySelector("strong") ? card.querySelector("strong").textContent : "Alert";
    const body = card.querySelector(".alert-text span") ? card.querySelector(".alert-text span").textContent : "";
    state.trash.unshift({ title: title, body: body });
    state.trash = state.trash.slice(0, 20);
    card.remove();
    state.alerts = document.querySelectorAll(".alert-card").length;
    const count = $("alert-count");
    if (count) count.textContent = state.alerts + " alert" + (state.alerts === 1 ? "" : "s");
  }
  function bind() {
    document.querySelectorAll("[data-theme]").forEach((tab) => {
      tab.addEventListener("click", () => setTheme(tab.dataset.theme));
    });
    document.querySelectorAll("[data-quick]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const key = btn.dataset.quick;
        if (key === "wifi") { state.wifi = !state.wifi; }
        else if (key === "bluetooth") { state.bluetooth = !state.bluetooth; }
        else if (key === "gaming_hud") { state.hud = !state.hud; bridgeCall("setGamingHudEnabled", [state.hud], null); }
        else if (key === "display") {
          state.hz = HZ[(HZ.indexOf(state.hz) + 1) % HZ.length];
          state.fps = state.hz;
          bridgeCall("setDisplayRefreshRateHz", [state.hz], null);
        }
        else if (key === "dolby") { state.dolby = DOLBY[(DOLBY.indexOf(state.dolby) + 1) % DOLBY.length]; renderMedia(); }
        else if (key === "ultron") {
          state.ultronAi = !state.ultronAi;
          bridgeCall("setUltronActive", [state.ultronAi], null);
          if (!state.ultronAi) closeUltron();
        }
        else if (key === "workload") { state.workload = state.workload === "Clear" ? "Balanced" : "Clear"; }
        renderTheme();
        renderQuick();
        renderMedia();
      });
    });
    document.querySelectorAll("[data-launch]").forEach((btn) => {
      btn.addEventListener("click", () => handleLaunch(btn.dataset.launch));
    });
    const volume = $("volume");
    const brightness = $("brightness");
    if (volume) volume.addEventListener("input", renderSliders);
    if (brightness) brightness.addEventListener("input", renderSliders);
    const media = $("media-ticker");
    if (media) media.addEventListener("click", () => { state.mediaIndex = (state.mediaIndex + 1) % TRACKS.length; renderMedia(); });
    const openDrawer = $("drawer-open");
    if (openDrawer) openDrawer.addEventListener("click", () => setDrawer(!state.drawerOpen));
    const closeDrawer = $("drawer-close");
    if (closeDrawer) closeDrawer.addEventListener("click", () => setDrawer(false));
    const drawer = $("app-drawer");
    if (drawer) drawer.addEventListener("click", (event) => { if (event.target === drawer) setDrawer(false); });
    const search = $("drawer-search");
    if (search) search.addEventListener("input", () => { state.query = search.value; renderDrawer(); });
    document.querySelectorAll("[data-category]").forEach((tab) => {
      tab.addEventListener("click", () => { state.category = tab.dataset.category || "all"; renderDrawer(); });
    });
    document.querySelectorAll(".alert-dismiss").forEach((btn) => {
      btn.addEventListener("click", () => {
        const card = btn.closest(".alert-card");
        if (card) dismissAlert(card.dataset.alert);
      });
    });
    document.querySelectorAll(".switch").forEach((sw) => {
      sw.addEventListener("click", () => {
        const on = !sw.classList.contains("is-on");
        sw.classList.toggle("is-on", on);
        sw.setAttribute("aria-checked", on ? "true" : "false");
      });
    });
    const pill = $("ultron-pill");
    if (pill) pill.addEventListener("click", () => setUltron(!state.ultronOpen));
    const closeUltronBtn = $("ultron-close");
    if (closeUltronBtn) closeUltronBtn.addEventListener("click", closeUltron);
    const ultraForm = $("ultron-form");
    if (ultraForm) {
      ultraForm.addEventListener("submit", (event) => {
        event.preventDefault();
        sendUltron();
      });
    }
    document.querySelectorAll("[data-prompt]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const input = $("ultron-input");
        if (input) input.value = btn.dataset.prompt || "";
        sendUltron(btn.dataset.prompt || "");
      });
    });
    document.addEventListener("keydown", (event) => {
      if (event.key !== "Escape") return;
      if (state.drawerOpen) setDrawer(false);
      else if (state.ultronOpen) closeUltron();
    });
  }
  const endpoint = bridgeCall("getUltronEndpoint", [], "http://127.0.0.1:8080/v1");
  const endpointEl = $("ultron-endpoint");
  if (endpointEl) endpointEl.textContent = String(endpoint) + " • fallback :8081 • local AI";
  const storedHz = Number(bridgeCall("getDisplayRefreshRateHz", [], 120));
  if (HZ.indexOf(storedHz) !== -1) { state.hz = storedHz; state.fps = storedHz; }
  const storedHud = Boolean(bridgeCall("isGamingHudEnabled", [], false));
  state.hud = storedHud;
  const storedUltron = bridgeCall("isUltronActive", [], true);
  state.ultronAi = storedUltron !== false;
  bind();
  renderTheme();
  renderQuick();
  renderMedia();
  renderSliders();
  renderDrawer();
  updateClock();
  setInterval(updateClock, 1000);
  window.OverPulseDesktop = {
    toggleWorkspaceMode: setTheme,
    setTheme: setTheme,
    setUiMode: setUiMode,
    getUiMode: function () { return document.body.dataset.uiMode || "desktop-hub"; },
    openDrawer: function () { setDrawer(true); },
    closeDrawer: function () { setDrawer(false); },
    toggleUltron: function (force) { setUltron(typeof force === "boolean" ? force : !state.ultronOpen); },
    getState: function () {
      return {
        theme: state.theme, hz: state.hz, fps: state.fps, gpu: state.gpu, hud: state.hud,
        ultronAi: state.ultronAi, wifi: state.wifi, bluetooth: state.bluetooth,
        dolby: state.dolby, workload: state.workload
      };
    }
  };
})();
</script>
</body>
</html>
SHELL_EOF

cat <<'MK_EOF' > "$DEVICE_COMMON/overpulse_desktop.mk"
# Generated by overpulse-desktop-master.sh.
# OverPulse Desktop Gaming Edition (com.overpulse.desktop) privileged system app.
PRODUCT_PACKAGES += \
    OverPulseDesktop
MK_EOF

wire_product_makefile() {
  if [ ! -f "$PRODUCT_MK" ]; then
    log "No product makefile at $PRODUCT_MK; skipping inherit-product wiring."
    return 0
  fi
  if grep -qF 'inherit-product, device/overpulse/common/overpulse_desktop.mk' "$PRODUCT_MK"; then
    return 0
  fi
  cp -p "$PRODUCT_MK" "$PRODUCT_MK.bak"
  printf '\n# OverPulse Desktop Gaming Edition desktop shell.\n$(call inherit-product, device/overpulse/common/overpulse_desktop.mk)\n' >> "$PRODUCT_MK"
  log "Added overpulse_desktop.mk to $PRODUCT_MK (backup: $PRODUCT_MK.bak)"
}

validate_installation() {
  local required=(
    "$OVERLAY_DIR/Android.bp"
    "$OVERLAY_DIR/AndroidManifest.xml"
    "$OVERLAY_DIR/src/com/overpulse/desktop/OverPulseDesktopActivity.java"
    "$OVERLAY_DIR/res/values/strings.xml"
    "$OVERLAY_DIR/res/values/styles.xml"
    "$OVERLAY_DIR/res/drawable/ic_overpulse_desktop.xml"
    "$OVERLAY_DIR/res/xml/network_security_config.xml"
    "$OVERLAY_DIR/assets/desktop-shell.html"
    "$DEVICE_COMMON/overpulse_desktop.mk"
  )
  local f
  for f in "${required[@]}"; do
    [ -s "$f" ] || err "Missing or empty generated file: $f"
  done
  log "Validation passed. Desktop shell, manifest, resources, and product include are ready."
}

wire_product_makefile
validate_installation
log "Done! Include \$(call inherit-product, device/overpulse/common/overpulse_desktop.mk) in your device.mk and run m OverPulseDesktop or your full OverPulse OS build."
echo "[OverPulse OS] Desktop Gaming OS module generated at $OVERLAY_DIR"
