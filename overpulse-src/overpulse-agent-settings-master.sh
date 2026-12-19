#!/usr/bin/env bash
# ==============================================================================
# OverPulse OS - Native AI Agent Settings UI & Hybrid Ultron/NIM Sync Patch
# Target: AOSP Android 17 QPR2
# Package: com.overpulse.agentsettings (Platform-Signed Privileged Settings App)
#
# Writes:
#   - packages/apps/OverPulseAgentSettings (settings UI, network config, logic)
#   - frameworks/base/packages/SystemUI/src/com/overpulse/systemui/agent/UltronAgentBridge.kt
#   - frameworks/base/packages/SystemUI loopback-only network security config + manifest
#   - device/overpulse/common/sepolicy/system_ext/private (property context + allows)
#   - AOSP product makefile and BoardConfig.mk wiring
# ==============================================================================
set -euo pipefail

AOSP_ROOT="${AOSP_ROOT:-$(pwd)}"
APP_DIR="$AOSP_ROOT/packages/apps/OverPulseAgentSettings"
SYSUI_DIR="$AOSP_ROOT/frameworks/base/packages/SystemUI"
SYSUI_AGENT_DIR="$SYSUI_DIR/src/com/overpulse/systemui/agent"
SYSUI_MANIFEST="$SYSUI_DIR/AndroidManifest.xml"
SYSUI_RES_XML="$SYSUI_DIR/res/xml"
SYSUI_NET_CONFIG="$SYSUI_RES_XML/overpulse_network_security_config.xml"
SEPOLICY_DIR="$AOSP_ROOT/device/overpulse/common/sepolicy/system_ext/private"
SRC_DIR="$APP_DIR/src/com/overpulse/agentsettings"
RES_DIR="$APP_DIR/res"
RES_LAYOUT="$RES_DIR/layout"
RES_VALUES="$RES_DIR/values"
RES_XML="$RES_DIR/xml"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AGENT_SETTINGS_ENV="$SCRIPT_DIR/config/overpulse/agent-settings.env"
HELPER_SRC="$SCRIPT_DIR/bin/overpulse-agent-save-key"
LAUNCHER_SRC="$SCRIPT_DIR/bin/overpulse-ultron-server"
COMMON_HELPER_REL="device/overpulse/common/bin/overpulse-agent-save-key"
COMMON_HELPER="$AOSP_ROOT/$COMMON_HELPER_REL"
COMMON_LAUNCHER_REL="device/overpulse/common/bin/overpulse-ultron-server"
COMMON_LAUNCHER="$AOSP_ROOT/$COMMON_LAUNCHER_REL"
COMMON_CONFIG_REL="device/overpulse/common/etc/overpulse/agent-settings.env"
COMMON_CONFIG="$AOSP_ROOT/$COMMON_CONFIG_REL"
HELPER_STAGED=0
LAUNCHER_STAGED=0
CONFIG_STAGED=0

log() { printf '[OverPulse Agent Settings] %s\n' "$*"; }
fail() { printf '[OverPulse Agent Settings][ERROR] %s\n' "$*" >&2; exit 1; }
usage() {
  cat <<'EOF'
Usage: overpulse-agent-settings-master.sh [--help]

Stage the OverPulse AI Agent Settings app, SystemUI agent bridge, SELinux
property policy, save-key helper, and local Ultron launcher into an AOSP tree.

Environment:
  AOSP_ROOT                 AOSP source tree (default: current directory)
  OVERPULSE_REQUIRE_SYSTEMUI=1  Fail when SystemUI is not synced yet
  OVERPULSE_BOARD_CONFIG    Explicit BoardConfig.mk to wire SELinux policy
  OVERPULSE_PRODUCT_MK      Explicit product makefile to wire package/copies

Options:
  -h, --help   Show this help.
EOF
}

if [ "$#" -gt 1 ]; then
  fail "unexpected arguments: use --help for usage"
fi
case "${1:-}" in
  '') ;;
  -h|--help) usage; exit 0 ;;
  *) fail "unknown argument: $1 (use --help for usage)" ;;
esac

if [ ! -d "$AOSP_ROOT" ]; then
  fail "AOSP_ROOT does not exist: $AOSP_ROOT"
fi
if [ ! -d "$AOSP_ROOT/packages/apps" ] && [ ! -d "$AOSP_ROOT/frameworks/base" ]; then
  fail "AOSP_ROOT does not look like an AOSP tree: $AOSP_ROOT"
fi
if [ -n "${OVERPULSE_BOARD_CONFIG:-}" ] && [ ! -f "$OVERPULSE_BOARD_CONFIG" ]; then
  fail "OVERPULSE_BOARD_CONFIG does not exist: $OVERPULSE_BOARD_CONFIG"
fi
if [ -n "${OVERPULSE_PRODUCT_MK:-}" ] && [ ! -f "$OVERPULSE_PRODUCT_MK" ]; then
  fail "OVERPULSE_PRODUCT_MK does not exist: $OVERPULSE_PRODUCT_MK"
fi
if ! command -v python3 >/dev/null 2>&1; then
  fail "python3 is required to patch and validate AOSP files"
fi
if [ ! -s "$HELPER_SRC" ]; then
  fail "Missing save key helper: $HELPER_SRC"
fi
if [ ! -s "$LAUNCHER_SRC" ]; then
  fail "Missing local Ultron launcher: $LAUNCHER_SRC"
fi
if [ ! -s "$AGENT_SETTINGS_ENV" ]; then
  fail "Missing shared settings constants: $AGENT_SETTINGS_ENV"
fi
. "$AGENT_SETTINGS_ENV"
[ -n "${OVERPULSE_AGENT_PROP_API_KEY:-}" ] || fail "Missing OVERPULSE_AGENT_PROP_API_KEY in $AGENT_SETTINGS_ENV"
[ -n "${OVERPULSE_AGENT_PROP_MODEL:-}" ] || fail "Missing OVERPULSE_AGENT_PROP_MODEL in $AGENT_SETTINGS_ENV"
[ -n "${OVERPULSE_AGENT_PROP_PREFER_NVIDIA:-}" ] || fail "Missing OVERPULSE_AGENT_PROP_PREFER_NVIDIA in $AGENT_SETTINGS_ENV"
[ -n "${OVERPULSE_AGENT_PROP_DRY_RUN:-}" ] || fail "Missing OVERPULSE_AGENT_PROP_DRY_RUN in $AGENT_SETTINGS_ENV"
[ -n "${OVERPULSE_AGENT_DEFAULT_MODEL:-}" ] || fail "Missing OVERPULSE_AGENT_DEFAULT_MODEL in $AGENT_SETTINGS_ENV"
[ -n "${OVERPULSE_AGENT_DEFAULT_PREFER_NVIDIA:-}" ] || fail "Missing OVERPULSE_AGENT_DEFAULT_PREFER_NVIDIA in $AGENT_SETTINGS_ENV"
[ -n "${OVERPULSE_AGENT_DEFAULT_DRY_RUN:-}" ] || fail "Missing OVERPULSE_AGENT_DEFAULT_DRY_RUN in $AGENT_SETTINGS_ENV"
[ -n "${OVERPULSE_AGENT_NVIDIA_URL:-}" ] || fail "Missing OVERPULSE_AGENT_NVIDIA_URL in $AGENT_SETTINGS_ENV"
[ -n "${OVERPULSE_AGENT_LOCAL_URL:-}" ] || fail "Missing OVERPULSE_AGENT_LOCAL_URL in $AGENT_SETTINGS_ENV"
[ -n "${OVERPULSE_AGENT_LOCAL_FALLBACK_URL:-}" ] || fail "Missing OVERPULSE_AGENT_LOCAL_FALLBACK_URL in $AGENT_SETTINGS_ENV"
SYSTEMUI_AVAILABLE=0
if [ -f "$SYSUI_MANIFEST" ]; then
  SYSTEMUI_AVAILABLE=1
elif [ "${OVERPULSE_REQUIRE_SYSTEMUI:-0}" = "1" ]; then
  fail "SystemUI AndroidManifest.xml not found: $SYSUI_MANIFEST"
fi
# Android 17 uses platform_app_all; AOSP 14-16 only have platform_app.
SYSTEMUI_SEPOLICY_DOMAIN="platform_app_all"
if [ -d "$AOSP_ROOT/system/sepolicy" ] \
  && [ -f "$AOSP_ROOT/system/sepolicy/public/attributes" ] \
  && ! grep -qE '(^|[[:space:]])platform_app_all([[:space:]]|;|$)' "$AOSP_ROOT/system/sepolicy/public/attributes"; then
  SYSTEMUI_SEPOLICY_DOMAIN="platform_app"
fi

atomic_write() {
  local target="$1"
  local mode="${2:-0644}"
  mkdir -p "$(dirname "$target")"
  local tmp="${target}.tmp.$$.${RANDOM}"
  cat > "$tmp"
  chmod "$mode" "$tmp"
  if [ -f "$target" ] && cmp -s "$tmp" "$target"; then
    rm -f "$tmp"
    return 0
  fi
  mv -f "$tmp" "$target"
}

# Match only active makefile lines so commented-out entries do not count.
file_has_active_text() {
  local file="$1" text="$2" line
  while IFS= read -r line || [ -n "$line" ]; do
    if [[ "$line" =~ ^[[:space:]]*# ]]; then
      continue
    fi
    if [[ "$line" == *"$text"* ]]; then
      return 0
    fi
  done < "$file"
  return 1
}

render_agent_constants() {
  local content
  content="$(cat)"
  content="${content//__OVERPULSE_AGENT_PROP_API_KEY__/${OVERPULSE_AGENT_PROP_API_KEY}}"
  content="${content//__OVERPULSE_AGENT_PROP_MODEL__/${OVERPULSE_AGENT_PROP_MODEL}}"
  content="${content//__OVERPULSE_AGENT_PROP_PREFER_NVIDIA__/${OVERPULSE_AGENT_PROP_PREFER_NVIDIA}}"
  content="${content//__OVERPULSE_AGENT_PROP_DRY_RUN__/${OVERPULSE_AGENT_PROP_DRY_RUN}}"
  content="${content//__OVERPULSE_AGENT_DEFAULT_MODEL__/${OVERPULSE_AGENT_DEFAULT_MODEL}}"
  content="${content//__OVERPULSE_AGENT_DEFAULT_PREFER_NVIDIA__/${OVERPULSE_AGENT_DEFAULT_PREFER_NVIDIA}}"
  content="${content//__OVERPULSE_AGENT_DEFAULT_DRY_RUN__/${OVERPULSE_AGENT_DEFAULT_DRY_RUN}}"
  content="${content//__OVERPULSE_AGENT_NVIDIA_URL__/${OVERPULSE_AGENT_NVIDIA_URL}}"
  content="${content//__OVERPULSE_AGENT_LOCAL_URL__/${OVERPULSE_AGENT_LOCAL_URL}}"
  content="${content//__OVERPULSE_AGENT_LOCAL_FALLBACK_URL__/${OVERPULSE_AGENT_LOCAL_FALLBACK_URL}}"
  printf '%s\n' "$content"
}

log "Generating OverPulse AI Agent settings app and hybrid bridge"
mkdir -p "$SRC_DIR" "$RES_LAYOUT" "$RES_VALUES" "$RES_XML" "$SYSUI_AGENT_DIR" \
  "$SEPOLICY_DIR"

# ------------------------------------------------------------------------------
# 1. Android.bp (Platform-Signed so SystemProperties.set() works natively)
# ------------------------------------------------------------------------------
atomic_write "$APP_DIR/Android.bp" 0644 <<'EOF'
android_app {
    name: "OverPulseAgentSettings",
    srcs: ["src/**/*.kt"],
    resource_dirs: ["res"],
    manifest: "AndroidManifest.xml",
    platform_apis: true,
    certificate: "platform",
    privileged: true,
    optimize: {
        enabled: false,
    },
    static_libs: [
        "androidx.appcompat_appcompat",
        "com.google.android.material_material",
    ],
}
EOF

# ------------------------------------------------------------------------------
# 2. AndroidManifest.xml (Registers inside Android System Settings)
# ------------------------------------------------------------------------------
atomic_write "$APP_DIR/AndroidManifest.xml" 0644 <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    package="com.overpulse.agentsettings"
    android:sharedUserId="android.uid.system">

    <uses-permission android:name="android.permission.INTERNET" />
    <uses-permission android:name="android.permission.ACCESS_NETWORK_STATE" />

    <application
        android:label="OverPulse AI Agent"
        android:theme="@style/Theme.Material3.Dark.NoActionBar"
        android:networkSecurityConfig="@xml/network_security_config"
        android:allowBackup="false">

        <activity
            android:name=".AgentSettingsActivity"
            android:exported="true"
            android:label="OverPulse AI Screen Agent">
            <intent-filter>
                <action android:name="android.intent.action.MAIN" />
                <category android:name="android.intent.category.LAUNCHER" />
            </intent-filter>
            <!-- Appears directly inside AOSP System Settings -> System / AI -->
            <intent-filter>
                <action android:name="com.android.settings.action.IA_SETTINGS" />
            </intent-filter>
            <meta-data
                android:name="com.android.settings.category"
                android:value="com.android.settings.category.ia.system" />
            <meta-data
                android:name="com.android.settings.summary"
                android:value="Configure NVIDIA NIM key, Offline Ultron &amp; Dry-Run Reticle" />
        </activity>
    </application>
</manifest>
EOF

# ------------------------------------------------------------------------------
# 3. Network security config (HTTPS only, except loopback for local Ultron)
# ------------------------------------------------------------------------------
atomic_write "$RES_XML/network_security_config.xml" 0644 <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<network-security-config>
    <base-config cleartextTrafficPermitted="false" />
    <domain-config cleartextTrafficPermitted="true">
        <domain includeSubdomains="false">127.0.0.1</domain>
        <domain includeSubdomains="false">localhost</domain>
    </domain-config>
</network-security-config>
EOF

# ------------------------------------------------------------------------------
# 4. Holographic Dark Material3 Layout (activity_agent_settings.xml)
# ------------------------------------------------------------------------------
atomic_write "$RES_LAYOUT/activity_agent_settings.xml" 0644 <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<ScrollView xmlns:android="http://schemas.android.com/apk/res/android"
    xmlns:app="http://schemas.android.com/apk/res-auto"
    android:layout_width="match_parent"
    android:layout_height="match_parent"
    android:background="#0B0F19"
    android:padding="20dp">

    <LinearLayout
        android:layout_width="match_parent"
        android:layout_height="wrap_content"
        android:orientation="vertical">

        <TextView
            android:layout_width="wrap_content"
            android:layout_height="wrap_content"
            android:text="OverPulse AI Screen Agent"
            android:textColor="#00F5FF"
            android:textSize="24sp"
            android:textStyle="bold" />

        <TextView
            android:layout_width="wrap_content"
            android:layout_height="wrap_content"
            android:layout_marginTop="4dp"
            android:layout_marginBottom="20dp"
            android:text="Manage voice screen control, local Ultron routing, and NVIDIA NIM keys"
            android:textColor="#94A3B8"
            android:textSize="14sp" />

        <!-- Backend Routing Card -->
        <com.google.android.material.card.MaterialCardView
            android:layout_width="match_parent"
            android:layout_height="wrap_content"
            android:layout_marginBottom="16dp"
            app:cardBackgroundColor="#131B2E"
            app:cardCornerRadius="16dp"
            app:strokeColor="#1E293B"
            app:strokeWidth="1dp">

            <LinearLayout
                android:layout_width="match_parent"
                android:layout_height="wrap_content"
                android:orientation="vertical"
                android:padding="16dp">

                <com.google.android.material.materialswitch.MaterialSwitch
                    android:id="@+id/switchPreferNvidia"
                    android:layout_width="match_parent"
                    android:layout_height="wrap_content"
                    android:text="Prefer NVIDIA NIM Cloud (Fallback to Local Ultron)"
                    android:textColor="#F8FAFC"
                    android:textSize="15sp" />

                <com.google.android.material.materialswitch.MaterialSwitch
                    android:id="@+id/switchDryRun"
                    android:layout_width="match_parent"
                    android:layout_height="wrap_content"
                    android:layout_marginTop="12dp"
                    android:text="Dry-Run Preview Mode (Show Reticle Before Tapping)"
                    android:textColor="#F8FAFC"
                    android:textSize="15sp" />
            </LinearLayout>
        </com.google.android.material.card.MaterialCardView>

        <!-- API Key & Model Card -->
        <com.google.android.material.card.MaterialCardView
            android:layout_width="match_parent"
            android:layout_height="wrap_content"
            android:layout_marginBottom="16dp"
            app:cardBackgroundColor="#131B2E"
            app:cardCornerRadius="16dp"
            app:strokeColor="#1E293B"
            app:strokeWidth="1dp">

            <LinearLayout
                android:layout_width="match_parent"
                android:layout_height="wrap_content"
                android:orientation="vertical"
                android:padding="16dp">

                <TextView
                    android:layout_width="wrap_content"
                    android:layout_height="wrap_content"
                    android:text="NVIDIA NIM API Key (Free Tier)"
                    android:textColor="#00F5FF"
                    android:textSize="14sp"
                    android:textStyle="bold" />

                <com.google.android.material.textfield.TextInputLayout
                    android:id="@+id/tilNvidiaKey"
                    android:layout_width="match_parent"
                    android:layout_height="wrap_content"
                    android:layout_marginTop="8dp"
                    app:endIconMode="password_toggle">

                    <com.google.android.material.textfield.TextInputEditText
                        android:id="@+id/editNvidiaKey"
                        android:layout_width="match_parent"
                        android:layout_height="wrap_content"
                        android:hint="nvapi-..."
                        android:inputType="textPassword"
                        android:saveEnabled="false"
                        android:textColor="#F8FAFC" />
                </com.google.android.material.textfield.TextInputLayout>

                <TextView
                    android:layout_width="wrap_content"
                    android:layout_height="wrap_content"
                    android:layout_marginTop="16dp"
                    android:text="NIM Model ID"
                    android:textColor="#00F5FF"
                    android:textSize="14sp"
                    android:textStyle="bold" />

                <Spinner
                    android:id="@+id/spinnerNimModel"
                    android:layout_width="match_parent"
                    android:layout_height="48dp"
                    android:layout_marginTop="6dp"
                    android:backgroundTint="#00F5FF" />

                <LinearLayout
                    android:layout_width="match_parent"
                    android:layout_height="wrap_content"
                    android:layout_marginTop="16dp"
                    android:orientation="horizontal">

                    <Button
                        android:id="@+id/btnSaveConfig"
                        android:layout_width="0dp"
                        android:layout_height="wrap_content"
                        android:layout_marginEnd="8dp"
                        android:layout_weight="1"
                        android:backgroundTint="#00F5FF"
                        android:text="Save Settings"
                        android:textColor="#0B0F19"
                        android:textStyle="bold" />

                    <Button
                        android:id="@+id/btnTestConnection"
                        android:layout_width="0dp"
                        android:layout_height="wrap_content"
                        android:layout_marginStart="8dp"
                        android:layout_weight="1"
                        android:backgroundTint="#1E293B"
                        android:text="Test Ping"
                        android:textColor="#00F5FF" />
                </LinearLayout>

                <LinearLayout
                    android:layout_width="match_parent"
                    android:layout_height="wrap_content"
                    android:layout_marginTop="8dp"
                    android:orientation="horizontal">

                    <Button
                        android:id="@+id/btnClearKey"
                        android:layout_width="0dp"
                        android:layout_height="wrap_content"
                        android:layout_marginEnd="8dp"
                        android:layout_weight="1"
                        android:backgroundTint="#1E293B"
                        android:text="Clear Key"
                        android:textColor="#FF8A9B" />

                    <Button
                        android:id="@+id/btnResetDefaults"
                        android:layout_width="0dp"
                        android:layout_height="wrap_content"
                        android:layout_marginStart="8dp"
                        android:layout_weight="1"
                        android:backgroundTint="#1E293B"
                        android:text="Reset Defaults"
                        android:textColor="#00F5FF" />
                </LinearLayout>

                <TextView
                    android:id="@+id/txtStatusOutput"
                    android:layout_width="match_parent"
                    android:layout_height="wrap_content"
                    android:layout_marginTop="16dp"
                    android:lineSpacingExtra="3dp"
                    android:text="Ready."
                    android:textColor="#94A3B8"
                    android:textSize="13sp" />
            </LinearLayout>
        </com.google.android.material.card.MaterialCardView>
    </LinearLayout>
</ScrollView>
EOF

# ------------------------------------------------------------------------------
# 5. Settings activity: load, save, and test the NVIDIA NIM / local Ultron routes
# ------------------------------------------------------------------------------
render_agent_constants <<'EOF' | atomic_write "$SRC_DIR/AgentSettingsActivity.kt" 0644
package com.overpulse.agentsettings

import android.graphics.Color
import android.os.Bundle
import android.os.SystemClock
import android.os.SystemProperties
import android.widget.ArrayAdapter
import android.widget.Button
import android.widget.Spinner
import android.widget.TextView
import android.widget.Toast
import androidx.appcompat.app.AppCompatActivity
import com.google.android.material.materialswitch.MaterialSwitch
import com.google.android.material.textfield.TextInputEditText
import com.google.android.material.textfield.TextInputLayout
import org.json.JSONArray
import org.json.JSONObject
import java.io.OutputStreamWriter
import java.net.HttpURLConnection
import java.net.Proxy
import java.net.URL
import java.util.concurrent.Executors

class AgentSettingsActivity : AppCompatActivity() {
    companion object {
        private const val PROP_NVIDIA_API_KEY = "__OVERPULSE_AGENT_PROP_API_KEY__"
        private const val PROP_NVIDIA_MODEL = "__OVERPULSE_AGENT_PROP_MODEL__"
        private const val PROP_PREFER_NVIDIA = "__OVERPULSE_AGENT_PROP_PREFER_NVIDIA__"
        private const val PROP_DRY_RUN = "__OVERPULSE_AGENT_PROP_DRY_RUN__"
        private const val DEFAULT_NIM_MODEL = "__OVERPULSE_AGENT_DEFAULT_MODEL__"
        private const val DEFAULT_PREFER_NVIDIA = "__OVERPULSE_AGENT_DEFAULT_PREFER_NVIDIA__"
        private const val DEFAULT_DRY_RUN = "__OVERPULSE_AGENT_DEFAULT_DRY_RUN__"
        private const val NVIDIA_NIM_URL = "__OVERPULSE_AGENT_NVIDIA_URL__"
        private const val LOCAL_ULTRON_URL = "__OVERPULSE_AGENT_LOCAL_URL__"
        private const val LOCAL_ULTRON_FALLBACK_URL = "__OVERPULSE_AGENT_LOCAL_FALLBACK_URL__"
        private const val COLOR_OK = "#00F5FF"
        private const val COLOR_ERROR = "#FF8A9B"
    }

    private data class ProbeResult(val ok: Boolean, val detail: String)
    private data class PingResult(val message: String, val ok: Boolean)

    private lateinit var switchPreferNvidia: MaterialSwitch
    private lateinit var switchDryRun: MaterialSwitch
    private lateinit var tilNvidiaKey: TextInputLayout
    private lateinit var editNvidiaKey: TextInputEditText
    private lateinit var spinnerNimModel: Spinner
    private lateinit var btnSaveConfig: Button
    private lateinit var btnTestConnection: Button
    private lateinit var btnClearKey: Button
    private lateinit var btnResetDefaults: Button
    private lateinit var txtStatusOutput: TextView

    private val pingExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "agent-settings-ping").apply { isDaemon = true }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_agent_settings)

        switchPreferNvidia = findViewById(R.id.switchPreferNvidia)
        switchDryRun = findViewById(R.id.switchDryRun)
        tilNvidiaKey = findViewById(R.id.tilNvidiaKey)
        editNvidiaKey = findViewById(R.id.editNvidiaKey)
        spinnerNimModel = findViewById(R.id.spinnerNimModel)
        btnSaveConfig = findViewById(R.id.btnSaveConfig)
        btnTestConnection = findViewById(R.id.btnTestConnection)
        btnClearKey = findViewById(R.id.btnClearKey)
        btnResetDefaults = findViewById(R.id.btnResetDefaults)
        txtStatusOutput = findViewById(R.id.txtStatusOutput)

        val savedModel = SystemProperties.get(PROP_NVIDIA_MODEL, DEFAULT_NIM_MODEL)
            .trim()
            .ifBlank { DEFAULT_NIM_MODEL }
        val models = mutableListOf(DEFAULT_NIM_MODEL)
        if (savedModel != DEFAULT_NIM_MODEL) models.add(savedModel)

        val adapter = ArrayAdapter(this, android.R.layout.simple_spinner_item, models)
        adapter.setDropDownViewResource(android.R.layout.simple_spinner_dropdown_item)
        spinnerNimModel.adapter = adapter
        spinnerNimModel.setSelection(models.indexOf(savedModel).coerceAtLeast(0))

        editNvidiaKey.setText(SystemProperties.get(PROP_NVIDIA_API_KEY, "").trim())
        switchPreferNvidia.isChecked = SystemProperties.get(PROP_PREFER_NVIDIA, DEFAULT_PREFER_NVIDIA) != "0"
        switchDryRun.isChecked = SystemProperties.get(PROP_DRY_RUN, DEFAULT_DRY_RUN) != "0"

        btnSaveConfig.setOnClickListener { saveSettings() }
        btnTestConnection.setOnClickListener { startPingTest() }
        btnClearKey.setOnClickListener { clearKey() }
        btnResetDefaults.setOnClickListener { resetDefaults() }
    }

    private fun saveSettings() {
        val key = editNvidiaKey.text?.toString()?.trim().orEmpty()
        val keyError = keyFormatError(key)
        if (keyError != null) {
            tilNvidiaKey.error = keyError
            setStatus("Settings not saved. Fix the API key format.", false)
            return
        }
        tilNvidiaKey.error = null

        val model = spinnerNimModel.selectedItem?.toString()?.trim().orEmpty()
            .ifBlank { DEFAULT_NIM_MODEL }
        try {
            setProperty(PROP_NVIDIA_API_KEY, key)
            setProperty(PROP_NVIDIA_MODEL, model)
            setProperty(PROP_PREFER_NVIDIA, if (switchPreferNvidia.isChecked) "1" else "0")
            setProperty(PROP_DRY_RUN, if (switchDryRun.isChecked) "1" else "0")
            setStatus("Settings saved.", true)
            Toast.makeText(this, "Settings saved", Toast.LENGTH_SHORT).show()
        } catch (e: Exception) {
            setStatus("Could not save settings: ${cleanError(e)}", false)
        }
    }

    private fun clearKey() {
        try {
            setProperty(PROP_NVIDIA_API_KEY, "")
            editNvidiaKey.setText("")
            tilNvidiaKey.error = null
            setStatus("NVIDIA API key cleared.", true)
            Toast.makeText(this, "API key cleared", Toast.LENGTH_SHORT).show()
        } catch (e: Exception) {
            setStatus("Could not clear API key: ${cleanError(e)}", false)
        }
    }

    private fun resetDefaults() {
        try {
            setProperty(PROP_NVIDIA_MODEL, DEFAULT_NIM_MODEL)
            setProperty(PROP_PREFER_NVIDIA, DEFAULT_PREFER_NVIDIA)
            setProperty(PROP_DRY_RUN, DEFAULT_DRY_RUN)
            spinnerNimModel.setSelection(0)
            switchPreferNvidia.isChecked = DEFAULT_PREFER_NVIDIA != "0"
            switchDryRun.isChecked = DEFAULT_DRY_RUN != "0"
            setStatus("Defaults restored. API key was kept.", true)
            Toast.makeText(this, "Defaults restored", Toast.LENGTH_SHORT).show()
        } catch (e: Exception) {
            setStatus("Could not restore defaults: ${cleanError(e)}", false)
        }
    }

    private fun keyFormatError(key: String): String? {
        if (key.isEmpty()) return null
        if (!key.startsWith("nvapi-")) return "NVIDIA API keys start with nvapi-"
        if (key.length > 91) return "NVIDIA API key must be 91 characters or less"
        if (key.any { it.isWhitespace() }) return "NVIDIA API key must not contain spaces"
        val allowed = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-"
        if (key.any { it !in allowed }) return "NVIDIA API key contains unsupported characters"
        return null
    }

    private fun setProperty(key: String, value: String) {
        SystemProperties.set(key, value)
        if (SystemProperties.get(key, "") != value) {
            throw IllegalStateException("$key was rejected by the system")
        }
    }

    private fun startPingTest() {
        val key = editNvidiaKey.text?.toString()?.trim().orEmpty()
        val keyError = keyFormatError(key)
        if (keyError != null) {
            tilNvidiaKey.error = keyError
            setStatus("Test stopped. Fix the API key format first.", false)
            return
        }
        tilNvidiaKey.error = null

        val model = spinnerNimModel.selectedItem?.toString()?.trim().orEmpty()
            .ifBlank { DEFAULT_NIM_MODEL }
        val preferCloud = switchPreferNvidia.isChecked

        btnSaveConfig.isEnabled = false
        btnTestConnection.isEnabled = false
        setStatus("Testing endpoints...", true)

        pingExecutor.execute {
            val result = runPing(key, model, preferCloud)
            runOnUiThread {
                if (!isFinishing && !isDestroyed) {
                    btnSaveConfig.isEnabled = true
                    btnTestConnection.isEnabled = true
                    setStatus(result.message, result.ok)
                }
            }
        }
    }

    private fun runPing(key: String, model: String, preferCloud: Boolean): PingResult {
        val hasNvidiaKey = key.startsWith("nvapi-")
        if (preferCloud) {
            val cloudLine: String
            if (hasNvidiaKey) {
                val cloud = pingCloud(key, model)
                if (cloud.ok) {
                    return PingResult("NVIDIA NIM reachable (${cloud.detail}).", true)
                }
                cloudLine = "NVIDIA NIM failed (${cloud.detail})."
            } else {
                cloudLine = "NVIDIA NIM not tested (no API key set)."
            }
            val local = pingLocal()
            if (local.ok) {
                return PingResult("$cloudLine\nLocal Ultron reachable (${local.detail}).", true)
            }
            return PingResult("$cloudLine\nLocal Ultron offline (${local.detail}).", false)
        }

        val local = pingLocal()
        if (local.ok) {
            return PingResult("Local Ultron reachable (${local.detail}).", true)
        }
        val localLine = "Local Ultron offline (${local.detail})."
        if (!hasNvidiaKey) {
            return PingResult("$localLine\nNo NVIDIA API key set for cloud fallback.", false)
        }
        val cloud = pingCloud(key, model)
        if (cloud.ok) {
            return PingResult("$localLine\nNVIDIA NIM reachable (${cloud.detail}).", true)
        }
        return PingResult("$localLine\nNVIDIA NIM failed (${cloud.detail}).", false)
    }

    private fun pingCloud(key: String, model: String): ProbeResult =
        probe(NVIDIA_NIM_URL, key, model, 2000, 6000, allowProxy = true)

    private fun pingLocal(): ProbeResult {
        val primary = probe(
            LOCAL_ULTRON_URL, null, "ultron-local", 1200, 3000, allowProxy = false
        )
        if (primary.ok) return ProbeResult(true, "${primary.detail}, port 8080")

        val fallback = probe(
            LOCAL_ULTRON_FALLBACK_URL, null, "ultron-local", 1200, 3000, allowProxy = false
        )
        if (fallback.ok) return ProbeResult(true, "${fallback.detail}, port 8081")

        return ProbeResult(false, "8080 ${primary.detail}; 8081 ${fallback.detail}")
    }

    private fun probe(
        endpoint: String,
        bearerKey: String?,
        modelId: String,
        connectTimeoutMs: Int,
        readTimeoutMs: Int,
        allowProxy: Boolean
    ): ProbeResult {
        val started = SystemClock.elapsedRealtime()
        var conn: HttpURLConnection? = null
        return try {
            val url = URL(endpoint)
            val raw = if (allowProxy) {
                url.openConnection()
            } else {
                url.openConnection(Proxy.NO_PROXY)
            }
            conn = (raw as HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = connectTimeoutMs
                readTimeout = readTimeoutMs
                doOutput = true
                useCaches = false
                instanceFollowRedirects = false
                setRequestProperty("Content-Type", "application/json")
                setRequestProperty("Accept", "application/json")
                if (!bearerKey.isNullOrBlank()) {
                    setRequestProperty("Authorization", "Bearer $bearerKey")
                }
            }

            val payload = JSONObject().apply {
                put("model", modelId)
                put("temperature", 0.1)
                put("max_tokens", 8)
                put("stream", false)
                put(
                    "messages",
                    JSONArray().put(
                        JSONObject()
                            .put("role", "user")
                            .put("content", "Reply with OK.")
                    )
                )
            }
            OutputStreamWriter(conn.outputStream, Charsets.UTF_8).use {
                it.write(payload.toString())
            }

            val code = conn.responseCode
            val latencyMs = (SystemClock.elapsedRealtime() - started).coerceAtLeast(1L)
            if (code !in 200..299) {
                ProbeResult(false, "HTTP $code")
            } else {
                val body = conn.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() }
                val choices = JSONObject(body).optJSONArray("choices")
                if (choices == null || choices.length() == 0) {
                    ProbeResult(false, "unexpected response")
                } else {
                    ProbeResult(true, "HTTP $code, ${latencyMs} ms")
                }
            }
        } catch (e: Exception) {
            ProbeResult(false, cleanError(e))
        } finally {
            conn?.disconnect()
        }
    }

    private fun setStatus(message: String, ok: Boolean) {
        txtStatusOutput.text = message
        txtStatusOutput.setTextColor(
            Color.parseColor(if (ok) COLOR_OK else COLOR_ERROR)
        )
    }

    private fun cleanError(error: Exception): String {
        val message = error.message ?: error.javaClass.simpleName
        return message.replace('\n', ' ').replace('\r', ' ').trim().take(140)
            .ifBlank { "unreachable" }
    }

    override fun onDestroy() {
        pingExecutor.shutdownNow()
        super.onDestroy()
    }
}
EOF

# ------------------------------------------------------------------------------
# 6. Fixed hybrid Ultron/NIM bridge for the native screen agent
# ------------------------------------------------------------------------------
BRIDGE_FILE="$SYSUI_AGENT_DIR/UltronAgentBridge.kt"
if [ -f "$BRIDGE_FILE" ] && [ ! -f "${BRIDGE_FILE}.bak" ]; then
  cp -p "$BRIDGE_FILE" "${BRIDGE_FILE}.bak"
fi
render_agent_constants <<'EOF' | atomic_write "$BRIDGE_FILE" 0644
package com.overpulse.systemui.agent

import android.os.SystemProperties
import org.json.JSONArray
import org.json.JSONObject
import java.io.OutputStreamWriter
import java.net.HttpURLConnection
import java.net.Proxy
import java.net.URL
import java.util.concurrent.atomic.AtomicBoolean

object UltronAgentBridge {
    const val PROP_NVIDIA_API_KEY = "__OVERPULSE_AGENT_PROP_API_KEY__"
    const val PROP_NVIDIA_MODEL = "__OVERPULSE_AGENT_PROP_MODEL__"
    const val PROP_PREFER_NVIDIA = "__OVERPULSE_AGENT_PROP_PREFER_NVIDIA__"
    const val PROP_DRY_RUN = "__OVERPULSE_AGENT_PROP_DRY_RUN__"

    private const val LOCAL_ULTRON_URL = "__OVERPULSE_AGENT_LOCAL_URL__"
    private const val LOCAL_ULTRON_FALLBACK_URL = "__OVERPULSE_AGENT_LOCAL_FALLBACK_URL__"
    private const val NVIDIA_NIM_URL = "__OVERPULSE_AGENT_NVIDIA_URL__"
    private const val DEFAULT_NIM_MODEL = "__OVERPULSE_AGENT_DEFAULT_MODEL__"
    private const val DEFAULT_PREFER_NVIDIA = "__OVERPULSE_AGENT_DEFAULT_PREFER_NVIDIA__"
    private const val DEFAULT_DRY_RUN = "__OVERPULSE_AGENT_DEFAULT_DRY_RUN__"

    private val isBusy = AtomicBoolean(false)
    private val ALLOWED_ACTIONS = setOf("tap", "type", "swipe_up", "done")

    data class PlannedAction(
        val action: String,      // "tap", "type", "swipe_up", "done", "error"
        val x: Float = 0f,
        val y: Float = 0f,
        val text: String = "",
        val label: String = "",
        val requiresConfirm: Boolean = false
    )

    fun isDryRunEnabled(): Boolean =
        SystemProperties.get(PROP_DRY_RUN, DEFAULT_DRY_RUN) != "0"

    fun planNextStep(
        command: String,
        uiNodes: JSONArray,
        preferNvidiaCloud: Boolean = SystemProperties.get(PROP_PREFER_NVIDIA, DEFAULT_PREFER_NVIDIA) != "0"
    ): PlannedAction {
        if (!isBusy.compareAndSet(false, true)) {
            return PlannedAction("error", label = "Agent busy with active step")
        }
        try {
            val nimKey = SystemProperties.get(PROP_NVIDIA_API_KEY, "").trim()
            val nimModel = SystemProperties.get(PROP_NVIDIA_MODEL, DEFAULT_NIM_MODEL)
                .trim()
                .ifBlank { DEFAULT_NIM_MODEL }

            if (preferNvidiaCloud && nimKey.startsWith("nvapi-")) {
                val cloudResult = queryEndpoint(NVIDIA_NIM_URL, nimKey, nimModel, command, uiNodes, 6000)
                if (cloudResult.action != "error") return cloudResult
            }

            val localResult = queryLocalUltron(command, uiNodes)
            if (localResult.action != "error") return localResult

            if (!preferNvidiaCloud && nimKey.startsWith("nvapi-")) {
                return queryEndpoint(NVIDIA_NIM_URL, nimKey, nimModel, command, uiNodes, 6000)
            }

            return localResult
        } finally {
            isBusy.set(false)
        }
    }

    private fun queryLocalUltron(command: String, uiNodes: JSONArray): PlannedAction {
        val primary = queryEndpoint(LOCAL_ULTRON_URL, null, "ultron-local", command, uiNodes, 3500)
        if (primary.action != "error") return primary
        return queryEndpoint(LOCAL_ULTRON_FALLBACK_URL, null, "ultron-local", command, uiNodes, 3500)
    }

    private fun queryEndpoint(
        endpoint: String,
        bearerKey: String?,
        modelId: String,
        command: String,
        uiNodes: JSONArray,
        readTimeoutMs: Int
    ): PlannedAction {
        return try {
            val url = URL(endpoint)
            val rawConnection = if (url.host == "127.0.0.1" || url.host == "localhost") {
                url.openConnection(Proxy.NO_PROXY)
            } else {
                url.openConnection()
            }
            val conn = (rawConnection as HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = 2000
                readTimeout = readTimeoutMs
                doOutput = true
                useCaches = false
                instanceFollowRedirects = false
                setRequestProperty("Content-Type", "application/json")
                setRequestProperty("Accept", "application/json")
                if (!bearerKey.isNullOrBlank()) {
                    setRequestProperty("Authorization", "Bearer $bearerKey")
                }
            }

            try {
                val sysPrompt = """
                    You are the OverPulse OS native screen agent. Given a user command and visible UI nodes,
                    output ONLY a single valid JSON object with no markdown fences:
                    {"action":"tap|type|swipe_up|done","x":0,"y":0,"text":"","label":"short description","requiresConfirm":false}
                    Set requiresConfirm=true for purchases, deletions, uninstalls, or sending messages.
                """.trimIndent()

                val payload = JSONObject().apply {
                    put("model", modelId)
                    put("temperature", 0.1)
                    put("max_tokens", 160)
                    put("messages", JSONArray().apply {
                        put(JSONObject().put("role", "system").put("content", sysPrompt))
                        put(JSONObject().put("role", "user").put("content", "Command: $command\nNodes: $uiNodes"))
                    })
                }

                OutputStreamWriter(conn.outputStream, Charsets.UTF_8).use { it.write(payload.toString()) }

                if (conn.responseCode !in 200..299) {
                    return PlannedAction("error", label = "HTTP ${conn.responseCode}")
                }

                val raw = conn.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() }
                val content = JSONObject(raw)
                    .getJSONArray("choices")
                    .getJSONObject(0)
                    .getJSONObject("message")
                    .getString("content")
                    .trim()
                    .removePrefix("```json")
                    .removePrefix("```")
                    .removeSuffix("```")
                    .trim()

                val parsed = JSONObject(content)
                val action = parsed.optString("action", "done").trim().lowercase()
                if (action !in ALLOWED_ACTIONS) {
                    return PlannedAction("error", label = "Unsupported action: ${action.take(40)}")
                }
                PlannedAction(
                    action = action,
                    x = parsed.optDouble("x", 0.0).toFloat().let { if (it.isFinite() && it >= 0f) it else 0f },
                    y = parsed.optDouble("y", 0.0).toFloat().let { if (it.isFinite() && it >= 0f) it else 0f },
                    text = parsed.optString("text", "").take(500),
                    label = parsed.optString("label", "Action").take(120),
                    requiresConfirm = parsed.optBoolean("requiresConfirm", false)
                )
            } finally {
                conn.disconnect()
            }
        } catch (e: Exception) {
            PlannedAction("error", label = e.message ?: "Endpoint unreachable")
        }
    }
}
EOF

# ------------------------------------------------------------------------------
# 7. SELinux property policy for persist.overpulse.* on enforcing builds
# ------------------------------------------------------------------------------
write_selinux_policy() {
  atomic_write "$SEPOLICY_DIR/property.te" 0644 <<'EOF'
# OverPulse AI agent settings properties. Used only by /system components.
system_internal_prop(overpulse_prop)
EOF

  atomic_write "$SEPOLICY_DIR/property_contexts" 0644 <<'EOF'
# OverPulse AI agent settings properties.
persist.overpulse.    u:object_r:overpulse_prop:s0
EOF

  atomic_write "$SEPOLICY_DIR/overpulse.te" 0644 <<EOF
# OverPulseAgentSettings runs as system_app (android.uid.system) and saves settings.
set_prop(system_app, overpulse_prop)
get_prop(system_app, overpulse_prop)

# SystemUI runs as platform_app/platform_app_xx; UltronAgentBridge reads settings.
get_prop(${SYSTEMUI_SEPOLICY_DOMAIN}, overpulse_prop)

# Allow adb shell getprop/setprop for setup and troubleshooting.
set_prop(shell, overpulse_prop)
get_prop(shell, overpulse_prop)
EOF
  log "wrote SELinux property policy in ${SEPOLICY_DIR#$AOSP_ROOT/} (SystemUI domain: $SYSTEMUI_SEPOLICY_DOMAIN)"
}

find_board_configs() {
  if [ -n "${OVERPULSE_BOARD_CONFIG:-}" ] && [ -f "$OVERPULSE_BOARD_CONFIG" ]; then
    printf '%s\n' "$OVERPULSE_BOARD_CONFIG"
    return 0
  fi
  if [ -d "$AOSP_ROOT/device/overpulse" ]; then
    find "$AOSP_ROOT/device/overpulse" -maxdepth 4 -type f -name 'BoardConfig.mk' \
      ! -name '*.bak' 2>/dev/null | LC_ALL=C sort
  fi
}

wire_selinux_policy() {
  write_selinux_policy
  local wired=0 bc
  while IFS= read -r bc; do
    [ -n "$bc" ] || continue
    if file_has_active_text "$bc" 'device/overpulse/common/sepolicy/system_ext/private'; then
      log "SELinux policy already wired in ${bc#$AOSP_ROOT/}"
      wired=$((wired + 1))
      continue
    fi
    [ -f "$bc.bak" ] || cp -p "$bc" "$bc.bak"
    printf '\n# Added by overpulse-agent-settings-master.sh\nSYSTEM_EXT_PRIVATE_SEPOLICY_DIRS += device/overpulse/common/sepolicy/system_ext/private\n' >> "$bc"
    log "wired SELinux property policy in ${bc#$AOSP_ROOT/}"
    wired=$((wired + 1))
  done < <(find_board_configs)
  if [ "$wired" -eq 0 ]; then
    fail "No BoardConfig.mk found under device/overpulse; cannot wire SELinux property policy"
  fi
}

# ------------------------------------------------------------------------------
# 8. SystemUI loopback-only cleartext network config
# ------------------------------------------------------------------------------
patch_systemui_network() {
  if [ "$SYSTEMUI_AVAILABLE" -ne 1 ]; then
    log "SystemUI manifest not found; skipped loopback network config (run again after AOSP sync)"
    return 0
  fi
  mkdir -p "$SYSUI_RES_XML"
  log "Wiring SystemUI loopback-only cleartext network config"
  atomic_write "$SYSUI_NET_CONFIG" 0644 <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<network-security-config>
    <base-config cleartextTrafficPermitted="false" />
    <domain-config cleartextTrafficPermitted="true">
        <domain includeSubdomains="false">127.0.0.1</domain>
        <domain includeSubdomains="false">localhost</domain>
    </domain-config>
</network-security-config>
EOF

  local tmp="$SYSUI_MANIFEST.tmp.$$.${RANDOM}"
  if ! python3 - "$SYSUI_MANIFEST" > "$tmp" <<'PY'
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

manifest = Path(sys.argv[1])
text = manifest.read_text(encoding="utf-8")
attr = 'android:networkSecurityConfig="@xml/overpulse_network_security_config"'
app_match = re.search(r'<application\b[^>]*>', text, re.S)
if not app_match:
    raise SystemExit("SystemUI manifest has no <application> opening tag")
app_tag = app_match.group(0)
existing = re.search(r'android:networkSecurityConfig="([^"]*)"', app_tag)
if existing and existing.group(1) != "@xml/overpulse_network_security_config":
    raise SystemExit(
        "SystemUI manifest already sets android:networkSecurityConfig="
        f"{existing.group(1)}; refusing to replace it"
    )
if not existing:
    if app_tag.endswith("/>"):
        new_app_tag = app_tag[:-2].rstrip() + "\n        " + attr + " />"
    else:
        new_app_tag = app_tag[:-1] + "\n        " + attr + ">"
    text = text[:app_match.start()] + new_app_tag + text[app_match.end():]
if 'android.permission.INTERNET' not in text:
    manifest_match = re.search(r'<manifest\b[^>]*>', text, re.S)
    if not manifest_match:
        raise SystemExit("SystemUI manifest has no <manifest> opening tag")
    internet = '\n    <uses-permission android:name="android.permission.INTERNET" />'
    text = text[:manifest_match.end()] + internet + text[manifest_match.end():]
try:
    ET.fromstring(text)
except ET.ParseError as exc:
    raise SystemExit(f"Patched SystemUI manifest is not valid XML: {exc}")
sys.stdout.write(text)
PY
  then
    rm -f "$tmp"
    fail "Could not safely patch SystemUI AndroidManifest.xml (existing networkSecurityConfig or invalid XML)"
  fi
  if cmp -s "$tmp" "$SYSUI_MANIFEST"; then
    rm -f "$tmp"
    log "SystemUI network security config already wired in ${SYSUI_MANIFEST#$AOSP_ROOT/}"
    return 0
  fi
  [ -f "${SYSUI_MANIFEST}.bak" ] || cp -p "$SYSUI_MANIFEST" "${SYSUI_MANIFEST}.bak"
  chmod --reference="$SYSUI_MANIFEST" "$tmp" 2>/dev/null || chmod 0644 "$tmp"
  mv -f "$tmp" "$SYSUI_MANIFEST"
  log "wired loopback-only cleartext config in ${SYSUI_MANIFEST#$AOSP_ROOT/}"
}

# ------------------------------------------------------------------------------
# 9. AOSP product wiring
# ------------------------------------------------------------------------------
find_product_makefiles() {
  if [ -n "${OVERPULSE_PRODUCT_MK:-}" ] && [ -f "$OVERPULSE_PRODUCT_MK" ]; then
    printf '%s\n' "$OVERPULSE_PRODUCT_MK"
    return 0
  fi

  local found=0 f
  if [ -d "$AOSP_ROOT/device" ]; then
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      if grep -qE '^[[:space:]]*PRODUCT_NAME[[:space:]]*:?=' "$f"; then
        printf '%s\n' "$f"
        found=1
      fi
    done < <(find "$AOSP_ROOT/device" -maxdepth 4 -type f -name 'overpulse*.mk' \
      ! -name '*_unified.mk' ! -name '*_holo.mk' ! -name '*_desktop.mk' \
      ! -name '*_player.mk' ! -name '*_agent_settings.mk' ! -name '*.bak' \
      2>/dev/null | LC_ALL=C sort)
  fi

  if [ "$found" -eq 0 ] && [ -f "$AOSP_ROOT/vendor/overpulse/config/common.mk" ]; then
    printf '%s\n' "$AOSP_ROOT/vendor/overpulse/config/common.mk"
    found=1
  fi

  if [ "$found" -eq 0 ] && [ -d "$AOSP_ROOT/device" ]; then
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      if grep -qF 'PRODUCT_PACKAGES' "$f"; then
        printf '%s\n' "$f"
        found=1
      fi
    done < <(find "$AOSP_ROOT/device" -maxdepth 4 -type f -name 'overpulse*.mk' \
      ! -name '*_unified.mk' ! -name '*_holo.mk' ! -name '*_desktop.mk' \
      ! -name '*_player.mk' ! -name '*_agent_settings.mk' ! -name '*.bak' \
      2>/dev/null | LC_ALL=C sort)
  fi
  return 0
}

wire_product_makefiles() {
  local wired=0 mk helper_needed=0 config_needed=0 launcher_needed=0 need_common_mk=0
  local helper_pattern_system='overpulse-agent-save-key:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-agent-save-key'
  local helper_pattern_legacy='overpulse-agent-save-key:system/bin/overpulse-agent-save-key'
  local config_pattern_system='agent-settings.env:$(TARGET_COPY_OUT_SYSTEM)/etc/overpulse/agent-settings.env'
  local config_pattern_legacy='agent-settings.env:system/etc/overpulse/agent-settings.env'
  local launcher_pattern_system='overpulse-ultron-server:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-ultron-server'
  local launcher_pattern_legacy='overpulse-ultron-server:system/bin/overpulse-ultron-server'
  local inherit_pattern='inherit-product, device/overpulse/common/overpulse_agent_settings.mk'
  while IFS= read -r mk; do
    [ -n "$mk" ] || continue
    if file_has_active_text "$mk" "$inherit_pattern"; then
      log "already inherits device/overpulse/common/overpulse_agent_settings.mk in ${mk#$AOSP_ROOT/}"
      need_common_mk=1
      helper_needed=1
      config_needed=1
      launcher_needed=1
      wired=$((wired + 1))
      continue
    fi
    if file_has_active_text "$mk" 'OverPulseAgentSettings'; then
      log "OverPulseAgentSettings already listed in ${mk#$AOSP_ROOT/}"
    else
      [ -f "$mk.bak" ] || cp -p "$mk" "$mk.bak"
      printf '\n# Added by overpulse-agent-settings-master.sh\nPRODUCT_PACKAGES += OverPulseAgentSettings\n' >> "$mk"
      log "added OverPulseAgentSettings to ${mk#$AOSP_ROOT/}"
    fi
    if file_has_active_text "$mk" "$helper_pattern_system" || file_has_active_text "$mk" "$helper_pattern_legacy"; then
      log "save key helper already wired in ${mk#$AOSP_ROOT/}"
      if file_has_active_text "$mk" "$helper_pattern_system"; then helper_needed=1; fi
    else
      helper_needed=1
      [ -f "$mk.bak" ] || cp -p "$mk" "$mk.bak"
      printf '\n# Added by overpulse-agent-settings-master.sh\nPRODUCT_COPY_FILES += %s:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-agent-save-key\n' "$COMMON_HELPER_REL" >> "$mk"
      log "wired save key helper in ${mk#$AOSP_ROOT/}"
    fi
    if file_has_active_text "$mk" "$config_pattern_system" || file_has_active_text "$mk" "$config_pattern_legacy"; then
      log "shared settings constants already wired in ${mk#$AOSP_ROOT/}"
      if file_has_active_text "$mk" "$config_pattern_system"; then config_needed=1; fi
    else
      config_needed=1
      [ -f "$mk.bak" ] || cp -p "$mk" "$mk.bak"
      printf '\n# Added by overpulse-agent-settings-master.sh\nPRODUCT_COPY_FILES += %s:$(TARGET_COPY_OUT_SYSTEM)/etc/overpulse/agent-settings.env\n' "$COMMON_CONFIG_REL" >> "$mk"
      log "wired shared settings constants in ${mk#$AOSP_ROOT/}"
    fi
    if file_has_active_text "$mk" "$launcher_pattern_system" || file_has_active_text "$mk" "$launcher_pattern_legacy"; then
      log "local Ultron launcher already wired in ${mk#$AOSP_ROOT/}"
      if file_has_active_text "$mk" "$launcher_pattern_system"; then launcher_needed=1; fi
    else
      launcher_needed=1
      [ -f "$mk.bak" ] || cp -p "$mk" "$mk.bak"
      printf '\n# Added by overpulse-agent-settings-master.sh\nPRODUCT_COPY_FILES += %s:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-ultron-server\n' "$COMMON_LAUNCHER_REL" >> "$mk"
      log "wired local Ultron launcher in ${mk#$AOSP_ROOT/}"
    fi
    wired=$((wired + 1))
  done < <(find_product_makefiles)

  if [ "$wired" -eq 0 ]; then
    need_common_mk=1
    helper_needed=1
    config_needed=1
    launcher_needed=1
  fi
  if [ "$helper_needed" -eq 1 ]; then
    mkdir -p "$(dirname "$COMMON_HELPER")"
    atomic_write "$COMMON_HELPER" 0755 < "$HELPER_SRC"
    chmod 0755 "$COMMON_HELPER"
    HELPER_STAGED=1
    log "staged save key helper at $COMMON_HELPER_REL"
  fi
  if [ "$config_needed" -eq 1 ]; then
    mkdir -p "$(dirname "$COMMON_CONFIG")"
    atomic_write "$COMMON_CONFIG" 0644 < "$AGENT_SETTINGS_ENV"
    CONFIG_STAGED=1
    log "staged shared settings constants at $COMMON_CONFIG_REL"
  fi
  if [ "$launcher_needed" -eq 1 ]; then
    mkdir -p "$(dirname "$COMMON_LAUNCHER")"
    atomic_write "$COMMON_LAUNCHER" 0755 < "$LAUNCHER_SRC"
    chmod 0755 "$COMMON_LAUNCHER"
    LAUNCHER_STAGED=1
    log "staged local Ultron launcher at $COMMON_LAUNCHER_REL"
  fi
  if [ "$need_common_mk" -eq 1 ]; then
    local common_mk="$AOSP_ROOT/device/overpulse/common/overpulse_agent_settings.mk"
    atomic_write "$common_mk" 0644 <<'MK_EOF'
# Generated by overpulse-agent-settings-master.sh.
PRODUCT_PACKAGES += OverPulseAgentSettings
PRODUCT_COPY_FILES += \
    device/overpulse/common/bin/overpulse-agent-save-key:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-agent-save-key \
    device/overpulse/common/etc/overpulse/agent-settings.env:$(TARGET_COPY_OUT_SYSTEM)/etc/overpulse/agent-settings.env \
    device/overpulse/common/bin/overpulse-ultron-server:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-ultron-server
MK_EOF
    if [ "$wired" -eq 0 ]; then
      local arm64_mk="$AOSP_ROOT/device/overpulse/arm64/overpulse_arm64.mk"
      if [ -f "$arm64_mk" ] && ! file_has_active_text "$arm64_mk" "$inherit_pattern"; then
        [ -f "$arm64_mk.bak" ] || cp -p "$arm64_mk" "$arm64_mk.bak"
        printf '\n# Added by overpulse-agent-settings-master.sh\n$(call inherit-product, device/overpulse/common/overpulse_agent_settings.mk)\n' >> "$arm64_mk"
        log "inherited device/overpulse/common/overpulse_agent_settings.mk from device/overpulse/arm64/overpulse_arm64.mk"
      fi
      log "created device/overpulse/common/overpulse_agent_settings.mk"
    else
      log "refreshed device/overpulse/common/overpulse_agent_settings.mk"
    fi
  fi
}

validate_installation() {
  local f bc board_wired=0
  local -a xml_files=(
    "$APP_DIR/AndroidManifest.xml"
    "$RES_LAYOUT/activity_agent_settings.xml"
    "$RES_XML/network_security_config.xml"
  )
  for f in \
    "$APP_DIR/Android.bp" \
    "$APP_DIR/AndroidManifest.xml" \
    "$SRC_DIR/AgentSettingsActivity.kt" \
    "$RES_LAYOUT/activity_agent_settings.xml" \
    "$RES_XML/network_security_config.xml" \
    "$SEPOLICY_DIR/property.te" \
    "$SEPOLICY_DIR/property_contexts" \
    "$SEPOLICY_DIR/overpulse.te" \
    "$BRIDGE_FILE"; do
    [ -s "$f" ] || fail "Missing or empty generated file: $f"
  done
  if [ "$HELPER_STAGED" -eq 1 ]; then
    [ -x "$COMMON_HELPER" ] || fail "Missing executable save key helper: $COMMON_HELPER"
    cmp -s "$HELPER_SRC" "$COMMON_HELPER" || fail "Staged save key helper does not match source"
  fi
  if [ "$CONFIG_STAGED" -eq 1 ]; then
    [ -f "$COMMON_CONFIG" ] || fail "Missing shared settings constants: $COMMON_CONFIG"
    cmp -s "$AGENT_SETTINGS_ENV" "$COMMON_CONFIG" || fail "Staged shared settings constants do not match source"
  fi
  if [ "$LAUNCHER_STAGED" -eq 1 ]; then
    [ -x "$COMMON_LAUNCHER" ] || fail "Missing executable local Ultron launcher: $COMMON_LAUNCHER"
    cmp -s "$LAUNCHER_SRC" "$COMMON_LAUNCHER" || fail "Staged local Ultron launcher does not match source"
    sh "$COMMON_LAUNCHER" --self-test >/dev/null || fail "Staged local Ultron launcher self-test failed"
  fi
  if [ "$SYSTEMUI_AVAILABLE" -eq 1 ]; then
    for f in "$SYSUI_NET_CONFIG" "$SYSUI_MANIFEST"; do
      [ -s "$f" ] || fail "Missing or empty generated file: $f"
    done
    xml_files+=("$SYSUI_NET_CONFIG" "$SYSUI_MANIFEST")
  fi
  if grep -qF '__OVERPULSE_AGENT_' "$SRC_DIR/AgentSettingsActivity.kt" "$BRIDGE_FILE"; then
    fail "Generated Kotlin still has unresolved shared settings placeholders"
  fi
  grep -qF 'android.permission.INTERNET' "$APP_DIR/AndroidManifest.xml" \
    || fail "AndroidManifest.xml is missing INTERNET permission"
  grep -qF 'http://schemas.android.com/apk/res/android' "$APP_DIR/AndroidManifest.xml" \
    || fail "AndroidManifest.xml has the wrong Android namespace"
  grep -qF 'http://schemas.android.com/apk/res-auto' "$RES_LAYOUT/activity_agent_settings.xml" \
    || fail "activity_agent_settings.xml has the wrong app namespace"

  grep -qF 'system_internal_prop(overpulse_prop)' "$SEPOLICY_DIR/property.te" \
    || fail "SELinux property type is missing"
  grep -qF 'persist.overpulse.' "$SEPOLICY_DIR/property_contexts" \
    || fail "SELinux property_contexts is missing persist.overpulse."
  grep -qF 'u:object_r:overpulse_prop:s0' "$SEPOLICY_DIR/property_contexts" \
    || fail "SELinux property_contexts does not map to overpulse_prop"
  grep -qF 'set_prop(system_app, overpulse_prop)' "$SEPOLICY_DIR/overpulse.te" \
    || fail "SELinux policy is missing system_app property write rule"
  grep -qF 'get_prop(system_app, overpulse_prop)' "$SEPOLICY_DIR/overpulse.te" \
    || fail "SELinux policy is missing system_app property read rule"
  grep -qF "get_prop(${SYSTEMUI_SEPOLICY_DOMAIN}, overpulse_prop)" "$SEPOLICY_DIR/overpulse.te" \
    || fail "SELinux policy is missing SystemUI property read rule"
  grep -qF 'set_prop(shell, overpulse_prop)' "$SEPOLICY_DIR/overpulse.te" \
    || fail "SELinux policy is missing shell property write rule"
  grep -qF 'get_prop(shell, overpulse_prop)' "$SEPOLICY_DIR/overpulse.te" \
    || fail "SELinux policy is missing shell property read rule"
  while IFS= read -r bc; do
    [ -n "$bc" ] || continue
    if file_has_active_text "$bc" 'SYSTEM_EXT_PRIVATE_SEPOLICY_DIRS += device/overpulse/common/sepolicy/system_ext/private'; then
      board_wired=1
    fi
  done < <(find_board_configs)
  [ "$board_wired" -eq 1 ] \
    || fail "No OverPulse BoardConfig.mk includes the SELinux policy directory"

  local product_pkg=0 product_helper=0 product_config=0 product_launcher=0 pm
  local common_mk="$AOSP_ROOT/device/overpulse/common/overpulse_agent_settings.mk"
  local inherit_pattern='inherit-product, device/overpulse/common/overpulse_agent_settings.mk'
  while IFS= read -r pm; do
    [ -n "$pm" ] || continue
    if file_has_active_text "$pm" 'OverPulseAgentSettings'; then
      product_pkg=1
    fi
    if file_has_active_text "$pm" 'overpulse-agent-save-key:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-agent-save-key' || \
      file_has_active_text "$pm" 'overpulse-agent-save-key:system/bin/overpulse-agent-save-key'; then
      product_helper=1
    fi
    if file_has_active_text "$pm" 'agent-settings.env:$(TARGET_COPY_OUT_SYSTEM)/etc/overpulse/agent-settings.env' || \
      file_has_active_text "$pm" 'agent-settings.env:system/etc/overpulse/agent-settings.env'; then
      product_config=1
    fi
    if file_has_active_text "$pm" 'overpulse-ultron-server:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-ultron-server' || \
      file_has_active_text "$pm" 'overpulse-ultron-server:system/bin/overpulse-ultron-server'; then
      product_launcher=1
    fi
    if [ -f "$common_mk" ] && file_has_active_text "$pm" "$inherit_pattern"; then
      file_has_active_text "$common_mk" 'PRODUCT_PACKAGES += OverPulseAgentSettings' && product_pkg=1 || true
      file_has_active_text "$common_mk" 'device/overpulse/common/bin/overpulse-agent-save-key:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-agent-save-key' && product_helper=1 || true
      file_has_active_text "$common_mk" 'device/overpulse/common/etc/overpulse/agent-settings.env:$(TARGET_COPY_OUT_SYSTEM)/etc/overpulse/agent-settings.env' && product_config=1 || true
      file_has_active_text "$common_mk" 'device/overpulse/common/bin/overpulse-ultron-server:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-ultron-server' && product_launcher=1 || true
    fi
  done < <(find_product_makefiles)
  if [ -f "$common_mk" ] && grep -RqF --include='*.mk' "$inherit_pattern" "$AOSP_ROOT/device/overpulse" 2>/dev/null; then
    file_has_active_text "$common_mk" 'PRODUCT_PACKAGES += OverPulseAgentSettings' && product_pkg=1 || true
    file_has_active_text "$common_mk" 'device/overpulse/common/bin/overpulse-agent-save-key:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-agent-save-key' && product_helper=1 || true
    file_has_active_text "$common_mk" 'device/overpulse/common/etc/overpulse/agent-settings.env:$(TARGET_COPY_OUT_SYSTEM)/etc/overpulse/agent-settings.env' && product_config=1 || true
    file_has_active_text "$common_mk" 'device/overpulse/common/bin/overpulse-ultron-server:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-ultron-server' && product_launcher=1 || true
  fi
  [ "$product_pkg" -eq 1 ] || fail "No product makefile wires OverPulseAgentSettings"
  [ "$product_helper" -eq 1 ] || fail "No product makefile wires overpulse-agent-save-key"
  [ "$product_config" -eq 1 ] || fail "No product makefile wires agent-settings.env"
  [ "$product_launcher" -eq 1 ] || fail "No product makefile wires overpulse-ultron-server"

  if [ "$SYSTEMUI_AVAILABLE" -eq 1 ]; then
    grep -qF 'android:networkSecurityConfig="@xml/overpulse_network_security_config"' "$SYSUI_MANIFEST" \
      || fail "SystemUI AndroidManifest.xml is missing the loopback network security config"
    grep -qF 'android.permission.INTERNET' "$SYSUI_MANIFEST" \
      || fail "SystemUI AndroidManifest.xml is missing INTERNET permission"
    grep -qF '<base-config cleartextTrafficPermitted="false" />' "$SYSUI_NET_CONFIG" \
      || fail "SystemUI network config must disable blanket cleartext"
    grep -qF '<domain-config cleartextTrafficPermitted="true">' "$SYSUI_NET_CONFIG" \
      || fail "SystemUI network config is missing the loopback domain-config"
    grep -qF '<domain includeSubdomains="false">127.0.0.1</domain>' "$SYSUI_NET_CONFIG" \
      || fail "SystemUI network config is missing 127.0.0.1"
    grep -qF '<domain includeSubdomains="false">localhost</domain>' "$SYSUI_NET_CONFIG" \
      || fail "SystemUI network config is missing localhost"
  fi

  python3 - "${xml_files[@]}" <<'PY'
import sys
import xml.etree.ElementTree as ET

for path in sys.argv[1:]:
    ET.parse(path)
PY
  if [ "$SYSTEMUI_AVAILABLE" -eq 1 ]; then
    log "Generated files, SELinux policy, SystemUI network config, and XML validation passed"
  else
    log "Generated files, SELinux policy, and XML validation passed (SystemUI manifest not present; network config skipped)"
  fi
}

wire_selinux_policy
patch_systemui_network
wire_product_makefiles
validate_installation

log "Done. Build OverPulseAgentSettings, SystemUI, and the local Ultron launcher with your OverPulse product."
log "Local Ultron launcher is installed at /system/bin/overpulse-ultron-server."
log "SELinux allows system_app and shell to read/write persist.overpulse.* and $SYSTEMUI_SEPOLICY_DOMAIN (SystemUI) to read them."
if [ "$SYSTEMUI_AVAILABLE" -eq 1 ]; then
  log "SystemUI uses @xml/overpulse_network_security_config: cleartext only for 127.0.0.1 and localhost."
else
  log "SystemUI manifest was not present; run this script again after AOSP sync to wire loopback cleartext."
fi
