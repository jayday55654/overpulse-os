#!/usr/bin/env bash
# ==============================================================================
# OverPulse OS - Unified Master Upgrade Script
# Includes:
#   1. Universal Android Hardware Auto-Probe (overpulse-ai-autoprobe + init.rc)
#   2. Free Cloud AI Failover Chain (Local Ultron -> Groq -> Gemini -> OpenRouter Free)
#   3. 4D Holographic UI, RGB Galaxy-Sparkle Diamond Launcher & Live Wallpaper
#   4. Draggable AI Companion Orb wired to Local Ultron (:8081) + Workload Lock
#   5. PC Compatibility Layer (FEX/Box64/Proton) Bridge in GAMING Section
#   6. Post-Password AI Character Setup Wizard
#   7. Google Play Store Certification & Private Release-Keys Isolation
#   8. Dual Android + PC Gaming AI HUD (CLI, config, overlay fragment)
#
# The Holo Suite base (items 2, 3, 5) comes from overpulse-holo-ui-upgrade.sh.
# This script adds the auto-probe, the Ultron/workload-lock companion bridge,
# the PC compatibility bridge in the GAMING section, and the Play readiness
# audit with private release keys kept outside the source tree.
# ==============================================================================
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AOSP_ROOT="${AOSP_ROOT:-$(pwd)}"
MODE="${1:-apply}"
HOME_DIR="${HOME:-/data/local/tmp}"
USER_BIN="${OVERPULSE_USER_BIN:-$HOME_DIR/bin}"
USER_CFG="${OVERPULSE_USER_CFG:-$HOME_DIR/.config/overpulse}"
USER_AICORE="${OVERPULSE_AICORE_DIR:-$HOME_DIR/.local/share/aicore}"
USER_STATE="${OVERPULSE_STATE_DIR:-$HOME_DIR/.local/state/aicore}"
STAGE_DIR="${OVERPULSE_STAGE_DIR:-$HOME_DIR/overpulse-os-stage}"
SKIP_USER_SPACE="${OVERPULSE_SKIP_USER_SPACE:-0}"

log()  { printf '\033[1;36m[OVERPULSE-MASTER]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[WARN]\033[0m %s\n' "$*"; }
err()  { printf '\033[1;31m[ERROR]\033[0m %s\n' "$*" >&2; exit 1; }

case "$MODE" in
  -h|--help)
    echo "Usage: $0 [apply]"
    echo "Set AOSP_ROOT to the AOSP source root (default: current directory)."
    echo "Set OVERPULSE_SKIP_USER_SPACE=1 to skip user-space copies and overpulse-os-stage."
    echo "Optional: OVERPULSE_STAGE_DIR, OVERPULSE_USER_BIN, OVERPULSE_CFG_DIR, OVERPULSE_AICORE_DIR."
    exit 0
    ;;
  apply) ;;
  *) warn "unknown mode '$MODE'; running apply" ;;
esac

command -v python3 >/dev/null 2>&1 || err "python3 is required for patches and validation."

PKG_BASE="$AOSP_ROOT/packages/apps/OverPulseHoloSuite"
DEVICE_COMMON="$AOSP_ROOT/device/overpulse/common"
HOLO_SCRIPT="${OVERPULSE_HOLO_SCRIPT:-$HERE/overpulse-holo-ui-upgrade.sh}"

create_directories() {
  log "Creating AOSP and user-space module directories..."
  mkdir -p \
    "$PKG_BASE/src/com/overpulse/holo/shaders" \
    "$PKG_BASE/src/com/overpulse/holo/sensors" \
    "$PKG_BASE/src/com/overpulse/holo/notify" \
    "$PKG_BASE/src/com/overpulse/holo/companion" \
    "$PKG_BASE/src/com/overpulse/holo/launcher" \
    "$PKG_BASE/src/com/overpulse/holo/wizard" \
    "$PKG_BASE/res/values" \
    "$PKG_BASE/res/xml" \
    "$DEVICE_COMMON/bin" \
    "$DEVICE_COMMON/config" \
    "$DEVICE_COMMON/init" \
    "$DEVICE_COMMON/permissions" \
    "$DEVICE_COMMON/overlay/frameworks/base/packages/SettingsProvider/res/values"
  if [ "$SKIP_USER_SPACE" != "1" ]; then
    mkdir -p "$USER_BIN" "$USER_CFG" "$USER_CFG/pc-games" "$USER_AICORE/models" "$USER_STATE"
  fi
}

run_holo_base() {
  [ -f "$HOLO_SCRIPT" ] || err "Missing overpulse-holo-ui-upgrade.sh next to this script: $HOLO_SCRIPT"
  log "Applying 4D Holographic UI, Diamond Launcher and AI Companion base..."
  AOSP_ROOT="$AOSP_ROOT" bash "$HOLO_SCRIPT" apply
}

write_universal_autoprobe() {
  log "Writing Universal Android Hardware Auto-Probe (for every Android device)..."

  cat <<'AUTOPROBE_EOF' > "$DEVICE_COMMON/bin/overpulse-ai-autoprobe"
#!/system/bin/sh
# Overpulse OS universal Android hardware auto-probe (POSIX sh, no root required).
# Works in AOSP system context (/data/overpulse) and user context
# ($HOME/.config/overpulse). It writes llama flags + a hardware tier manifest,
# and starts the Hub UI only if it is present, not running, and allowed.
set -u

if [ -n "${OVERPULSE_CFG_DIR:-}" ]; then
  CFG_DIR="$OVERPULSE_CFG_DIR"
elif [ -w "/data/overpulse" ] || [ "$(id -u 2>/dev/null || echo 1)" = "0" ]; then
  CFG_DIR="/data/overpulse/config"
else
  CFG_DIR="${HOME:-/data/local/tmp}/.config/overpulse"
fi

if [ -n "${OVERPULSE_STATE_DIR:-}" ]; then
  STATE_DIR="$OVERPULSE_STATE_DIR"
elif [ -w "/data/overpulse" ] || [ "$(id -u 2>/dev/null || echo 1)" = "0" ]; then
  STATE_DIR="/data/overpulse/state"
else
  STATE_DIR="${HOME:-/data/local/tmp}/.local/state/aicore"
fi

ENV_FILE="$CFG_DIR/llama-fast-flags.env"
TIER_JSON="$CFG_DIR/hw-tier.json"

LLAMA_BIN="${OVERPULSE_LLAMA_BIN:-}"
if [ -z "$LLAMA_BIN" ]; then
  LLAMA_BIN="$(command -v llama-server 2>/dev/null || true)"
fi
if [ -z "$LLAMA_BIN" ]; then
  for candidate in "/system_ext/bin/llama-server" "/system/bin/llama-server" "${HOME:-/data/local/tmp}/bin/llama-server"; do
    if [ -x "$candidate" ]; then
      LLAMA_BIN="$candidate"
      break
    fi
  done
fi

SRV_PY="${OVERPULSE_SERVER_PY:-${HOME:-/data/local/tmp}/overpulse-worker/hub-ui/server.py}"
if [ ! -f "$SRV_PY" ] && [ -f "/data/overpulse/overpulse-worker/hub-ui/server.py" ]; then
  SRV_PY="/data/overpulse/overpulse-worker/hub-ui/server.py"
fi

mkdir -p "$CFG_DIR" "$STATE_DIR" 2>/dev/null || true

# 1. Universal Android hardware inspection.
SOC="${OVERPULSE_SOC:-}"
if [ -z "$SOC" ] && command -v getprop >/dev/null 2>&1; then
  SOC="$(getprop ro.board.platform 2>/dev/null || true)"
  [ -n "$SOC" ] || SOC="$(getprop ro.hardware 2>/dev/null || true)"
fi
if [ -z "$SOC" ]; then
  SOC="$(uname -m 2>/dev/null || echo unknown)"
fi
SOC="$(printf '%s' "$SOC" | tr -cd 'A-Za-z0-9_.:-')"
[ -n "$SOC" ] || SOC="unknown"

TOTAL_CPUS="${OVERPULSE_TOTAL_CPUS:-$(nproc 2>/dev/null || echo 4)}"
case "$TOTAL_CPUS" in ''|*[!0-9]*) TOTAL_CPUS=4 ;; esac
[ "$TOTAL_CPUS" -ge 1 ] 2>/dev/null || TOTAL_CPUS=4
if [ "$TOTAL_CPUS" -gt 4 ]; then
  PERF_THREADS=$((TOTAL_CPUS - 2))
elif [ "$TOTAL_CPUS" -gt 2 ]; then
  PERF_THREADS=$((TOTAL_CPUS - 1))
else
  PERF_THREADS=2
fi

MEMINFO_PATH="${OVERPULSE_MEMINFO:-/proc/meminfo}"
FREE_RAM_MB="$(awk '/MemAvailable/ {printf "%d", $2/1024; found=1} END {if (!found) exit 1}' "$MEMINFO_PATH" 2>/dev/null || true)"
case "$FREE_RAM_MB" in ''|*[!0-9]*) FREE_RAM_MB=4096 ;; esac

HAS_VULKAN=0
case "${OVERPULSE_VULKAN:-auto}" in
  1) HAS_VULKAN=1 ;;
  0) HAS_VULKAN=0 ;;
  *)
    for vk in /vendor/lib64/hw/vulkan.*.so /system/lib64/hw/vulkan.*.so /system/lib64/libvulkan.so; do
      [ -e "$vk" ] || continue
      HAS_VULKAN=1
      break
    done
    ;;
esac

HELP_TEXT=""
if [ -n "$LLAMA_BIN" ] && [ -x "$LLAMA_BIN" ]; then
  HELP_TEXT="$("$LLAMA_BIN" --help 2>&1 || true)"
fi
HAS_FLASH=0
HAS_CACHE_TYPE=0
HAS_NGL=0
case "$HELP_TEXT" in *--flash-attn*) HAS_FLASH=1 ;; esac
case "$HELP_TEXT" in *--cache-type-k*) HAS_CACHE_TYPE=1 ;; esac
case "$HELP_TEXT" in *-ngl*) HAS_NGL=1 ;; esac

# 2. Automatic tier selection across Android phones.
EXTRA_FLAGS=""
TIER="SAFE-STOCK-DEFAULT"
ENABLE_HEAVY_BLUR="true"

if [ -z "$LLAMA_BIN" ] || [ ! -x "$LLAMA_BIN" ]; then
  TIER="NO-BINARY-DEFAULT"
  if [ "$FREE_RAM_MB" -lt 3000 ]; then
    ENABLE_HEAVY_BLUR="false"
  fi
elif [ "$FREE_RAM_MB" -ge 5500 ] && [ "$HAS_VULKAN" -eq 1 ] && [ "$HAS_FLASH" -eq 1 ] && [ "$HAS_CACHE_TYPE" -eq 1 ] && [ "$HAS_NGL" -eq 1 ]; then
  EXTRA_FLAGS="--flash-attn on --cache-type-k q8_0 --cache-type-v q8_0 --cont-batching --mlock --no-mmap -ngl 99 -t $PERF_THREADS"
  TIER="FLAGSHIP-GPU-TURBO"
  ENABLE_HEAVY_BLUR="true"
elif [ "$FREE_RAM_MB" -ge 3000 ] && [ "$HAS_CACHE_TYPE" -eq 1 ]; then
  EXTRA_FLAGS="--cache-type-k q8_0 --cache-type-v q8_0 --cont-batching -ngl 0 -t $PERF_THREADS"
  TIER="MIDRANGE-CPU-OPTIMIZED"
  ENABLE_HEAVY_BLUR="true"
else
  # Constrained or incompatible devices keep safe stock defaults.
  EXTRA_FLAGS=""
  TIER="SAFE-STOCK-DEFAULT"
  ENABLE_HEAVY_BLUR="false"
fi

# 3. Write the safe key-value env file.
ENV_TMP="$ENV_FILE.tmp.$$"
if cat > "$ENV_TMP" <<EOF
# Auto-configured for Android SoC: $SOC | CPUs: $TOTAL_CPUS | Free RAM: ${FREE_RAM_MB}MB | Tier: $TIER
LLAMA_HOST=127.0.0.1
LLAMA_PORT=8081
LLAMA_EXTRA_FLAGS="$EXTRA_FLAGS"
EOF
then
  mv "$ENV_TMP" "$ENV_FILE" 2>/dev/null || rm -f "$ENV_TMP" 2>/dev/null || true
else
  rm -f "$ENV_TMP" 2>/dev/null || true
fi

# 4. Write the hardware tier manifest for OverPulseHoloSuite UI scaling.
TIER_TMP="$TIER_JSON.tmp.$$"
if cat > "$TIER_TMP" <<EOF
{
  "soc": "$SOC",
  "total_cpus": $TOTAL_CPUS,
  "perf_threads": $PERF_THREADS,
  "free_ram_mb": $FREE_RAM_MB,
  "has_vulkan": $HAS_VULKAN,
  "tier": "$TIER",
  "enable_heavy_blur": $ENABLE_HEAVY_BLUR
}
EOF
then
  mv "$TIER_TMP" "$TIER_JSON" 2>/dev/null || rm -f "$TIER_TMP" 2>/dev/null || true
else
  rm -f "$TIER_TMP" 2>/dev/null || true
fi

echo "[OVERPULSE-UNIVERSAL] Device SoC=$SOC | RAM=${FREE_RAM_MB}MB | Vulkan=$HAS_VULKAN -> Tier: $TIER"

# 5. Start the Hub UI only when present and not already running.
# Never kill unrelated processes: a PID guard protects an existing server.
if [ -f "$SRV_PY" ] && command -v python3 >/dev/null 2>&1; then
  if [ "${OVERPULSE_AUTOPROBE_START_HUB:-1}" = "1" ]; then
    HUB_PID_FILE="$STATE_DIR/overpulse-hub.pid"
    HUB_RUNNING=0
    OLD_PID=""
    if [ -f "$HUB_PID_FILE" ]; then
      OLD_PID="$(cat "$HUB_PID_FILE" 2>/dev/null || true)"
      case "$OLD_PID" in
        ''|*[!0-9]*) ;;
        *) if kill -0 "$OLD_PID" 2>/dev/null; then HUB_RUNNING=1; fi ;;
      esac
    fi
    if [ "$HUB_RUNNING" = "0" ]; then
      HUB_LOG="$STATE_DIR/overpulse-hub.log"
      if command -v nohup >/dev/null 2>&1; then
        nohup python3 "$SRV_PY" >> "$HUB_LOG" 2>&1 &
      else
        python3 "$SRV_PY" >> "$HUB_LOG" 2>&1 &
      fi
      echo "$!" > "$HUB_PID_FILE" 2>/dev/null || true
      echo "[OVERPULSE-UNIVERSAL] Hub UI started on http://127.0.0.1:8765 (Ultron endpoint http://127.0.0.1:8081/v1)."
    else
      echo "[OVERPULSE-UNIVERSAL] Hub UI already running (PID $OLD_PID)."
    fi
  fi
fi

exit 0
AUTOPROBE_EOF
  chmod 755 "$DEVICE_COMMON/bin/overpulse-ai-autoprobe"
  sh -n "$DEVICE_COMMON/bin/overpulse-ai-autoprobe"

  cat <<'INITRC_EOF' > "$DEVICE_COMMON/init/init.overpulse.holo.rc"
# Overpulse OS universal hardware auto-probe init service.
# Installed as /system/etc/init/init.overpulse.holo.rc by overpulse_holo.mk /
# overpulse_unified.mk. The script runs with /system/bin/sh, so it needs no bash.
on property:sys.boot_completed=1
    mkdir /data/overpulse 0775 system system
    mkdir /data/overpulse/config 0775 system system
    mkdir /data/overpulse/state 0775 system system
    mkdir /data/overpulse/pc-games 0775 system system
    start overpulse_ai_autoprobe

service overpulse_ai_autoprobe /system/bin/sh /system_ext/bin/overpulse-ai-autoprobe
    class late_start
    user system
    group system
    oneshot
    disabled
    seclabel u:r:shell:s0
INITRC_EOF
  chmod 644 "$DEVICE_COMMON/init/init.overpulse.holo.rc"

  if [ "$SKIP_USER_SPACE" != "1" ]; then
    cp "$DEVICE_COMMON/bin/overpulse-ai-autoprobe" "$USER_BIN/overpulse-ai-autoprobe"
    chmod 755 "$USER_BIN/overpulse-ai-autoprobe"
    sh -n "$USER_BIN/overpulse-ai-autoprobe"
  fi
}

write_ultron_bridge() {
  log "Writing Local Ultron (:8081) + Workload Lock companion bridge..."

  cat <<'ULTRONBRIDGE_EOF' > "$PKG_BASE/src/com/overpulse/holo/companion/UltronOrbBridge.kt"
package com.overpulse.holo.companion

import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL

object UltronOrbBridge {
    const val ENDPOINT = "http://127.0.0.1:8081/v1"
    private val lockPaths = listOf(
        "/data/overpulse/state/active_workload",
        "/data/local/tmp/.local/state/aicore/active_workload",
        "/data/data/com.termux/files/home/.local/state/aicore/active_workload"
    )

    fun initialStatus(): String = "ULTRON :8081"

    fun workloadLocked(): Boolean {
        for (path in lockPaths) {
            if (File(path).exists()) return true
        }
        return false
    }

    fun probe(): String {
        if (workloadLocked()) return "PAUSED • WORKLOAD LOCK"
        return try {
            val connection = URL("$ENDPOINT/models").openConnection() as HttpURLConnection
            connection.requestMethod = "GET"
            connection.connectTimeout = 1500
            connection.readTimeout = 1500
            val code = connection.responseCode
            connection.disconnect()
            if (code in 200..299) "ULTRON ONLINE" else "ULTRON OFFLINE"
        } catch (_: Exception) {
            "ULTRON OFFLINE"
        }
    }

    fun askUltron(prompt: String): String {
        if (workloadLocked()) return "PAUSED • WORKLOAD LOCK"
        val clean = prompt.trim()
        if (clean.isEmpty()) return "Empty prompt"
        return try {
            val connection = URL("$ENDPOINT/chat/completions").openConnection() as HttpURLConnection
            connection.requestMethod = "POST"
            connection.connectTimeout = 3000
            connection.readTimeout = 15000
            connection.doOutput = true
            connection.setRequestProperty("Content-Type", "application/json")
            val messages = JSONArray().put(JSONObject().apply {
                put("role", "user")
                put("content", clean)
            })
            val body = JSONObject().apply {
                put("model", "command")
                put("max_tokens", 256)
                put("messages", messages)
            }
            connection.outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) }
            val code = connection.responseCode
            val stream = if (code in 200..299) connection.inputStream else connection.errorStream
            val text = stream?.bufferedReader()?.use { it.readText() } ?: ""
            connection.disconnect()
            if (code !in 200..299) {
                "Ultron HTTP $code"
            } else {
                val reply = JSONObject(text)
                    .optJSONArray("choices")
                    ?.optJSONObject(0)
                    ?.optJSONObject("message")
                    ?.optString("content", "")
                    ?.trim()
                reply?.takeIf { it.isNotEmpty() } ?: "Ultron returned no text"
            }
        } catch (_: Exception) {
            "Ultron offline at :8081"
        }
    }
}
ULTRONBRIDGE_EOF

  python3 - "$PKG_BASE/src/com/overpulse/holo/companion/DraggableAiCompanionOrb.kt" <<'PY'
import sys
from pathlib import Path

path = Path(sys.argv[1])
text = path.read_text(encoding="utf-8")
if "UltronOrbBridge" not in text:
    old = "import androidx.compose.foundation.border\n"
    if old not in text:
        raise SystemExit("orb import anchor missing")
    text = text.replace(old, old + "import androidx.compose.foundation.clickable\n", 1)

    old = "import kotlinx.coroutines.launch\n"
    if old not in text:
        raise SystemExit("orb coroutine import anchor missing")
    text = text.replace(
        old,
        "import kotlinx.coroutines.Dispatchers\nimport kotlinx.coroutines.launch\nimport kotlinx.coroutines.withContext\n",
        1,
    )

    old = "    val scope = rememberCoroutineScope()\n"
    if old not in text:
        raise SystemExit("orb scope anchor missing")
    text = text.replace(
        old,
        old
        + '    var ultronStatus by remember { mutableStateOf(UltronOrbBridge.initialStatus()) }\n'
        + "    LaunchedEffect(Unit) {\n"
        + "        ultronStatus = withContext(Dispatchers.IO) { UltronOrbBridge.probe() }\n"
        + "    }\n",
        1,
    )

    old = "                .size(84.dp)\n                .shadow("
    if old not in text:
        raise SystemExit("orb size anchor missing")
    text = text.replace(
        old,
        "                .size(84.dp)\n"
        + "                .clickable {\n"
        + "                    scope.launch {\n"
        + "                        ultronStatus = withContext(Dispatchers.IO) { UltronOrbBridge.probe() }\n"
        + "                    }\n"
        + "                }\n"
        + "                .shadow(",
        1,
    )

    old = 'text = "${companionName.uppercase()} • ACTIVE",'
    if old not in text:
        raise SystemExit("orb status pill anchor missing")
    text = text.replace(old, 'text = "${companionName.uppercase()} • $ultronStatus",', 1)
path.write_text(text, encoding="utf-8")
PY
}

write_pc_compat_bridge() {
  log "Writing PC Compatibility Layer (FEX/Box64/Proton) bridge in the GAMING section..."

  cat <<'PCCOMPATCFG_EOF' > "$DEVICE_COMMON/config/pc-compat.json"
{
  "schema": "overpulse-pc-compat-v1",
  "hub_integration": "pc-game-hub",
  "workload_lock_file": "/data/overpulse/state/active_workload",
  "pause_background_ai_on_launch": true,
  "layers": {
    "fex": {
      "enabled": true,
      "profile": "FEX-2612.1",
      "arm64ec_avx": true,
      "binary": null
    },
    "box64": {
      "enabled": true,
      "profile": "v0.4.4-dynacache",
      "binary": null
    },
    "proton": {
      "enabled": true,
      "preferred": ["proton10.0-x64-1", "proton9.0-x64-3"],
      "binary": null
    },
    "dinput": {
      "enabled": true,
      "mode": "auto",
      "override_dll": "dinput8"
    }
  }
}
PCCOMPATCFG_EOF

  cat <<'PCBRIDGE_EOF' > "$PKG_BASE/src/com/overpulse/holo/launcher/PcCompatBridge.kt"
package com.overpulse.holo.launcher

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import org.json.JSONObject
import java.io.File

data class PcCompatLayerStatus(
    val name: String,
    val enabled: Boolean,
    val detail: String
)

object PcCompatBridge {
    const val CONFIG_PATH = "/system/etc/overpulse/pc-compat.json"
    const val HUB_INTEGRATION = "pc-game-hub"
    private val lockPaths = listOf(
        "/data/overpulse/state/active_workload",
        "/data/local/tmp/.local/state/aicore/active_workload",
        "/data/data/com.termux/files/home/.local/state/aicore/active_workload"
    )

    fun workloadLocked(): Boolean = lockPaths.any { File(it).exists() }

    fun loadLayers(): List<PcCompatLayerStatus> {
        val defaults = listOf(
            PcCompatLayerStatus("FEX", true, "FEX-2612.1"),
            PcCompatLayerStatus("Box64", true, "v0.4.4"),
            PcCompatLayerStatus("Proton", true, "proton10-x64-1"),
            PcCompatLayerStatus("DInput", true, "auto")
        )
        val file = File(CONFIG_PATH)
        if (!file.exists()) return defaults
        return try {
            val layers = JSONObject(file.readText()).optJSONObject("layers") ?: return defaults
            defaults.map { fallback ->
                val raw = layers.optJSONObject(fallback.name.lowercase())
                if (raw == null) {
                    fallback
                } else {
                    val detail = raw.optString("profile", "").ifBlank {
                        raw.optString("mode", fallback.detail)
                    }
                    PcCompatLayerStatus(
                        name = fallback.name,
                        enabled = raw.optBoolean("enabled", true),
                        detail = detail
                    )
                }
            }
        } catch (_: Exception) {
            defaults
        }
    }
}

@Composable
fun PcCompatBridgeCard(tiltX: Float, tiltY: Float) {
    val layers = remember { PcCompatBridge.loadLayers() }
    val locked = remember { PcCompatBridge.workloadLocked() }
    val shape = RoundedCornerShape(18.dp)
    Column(
        verticalArrangement = Arrangement.spacedBy(6.dp),
        modifier = Modifier
            .fillMaxWidth()
            .graphicsLayer {
                translationX = tiltX * 6f
                translationY = tiltY * 6f
            }
            .background(
                Brush.horizontalGradient(
                    listOf(Color(0xCC2B1B12), Color(0xCC1B1230), Color(0xCC0B1021))
                ),
                shape
            )
            .border(1.dp, Color(0xAAFFB86B), shape)
            .padding(horizontal = 12.dp, vertical = 10.dp)
    ) {
        Text(
            text = "PC COMPATIBILITY BRIDGE",
            color = Color(0xFFFFD9A8),
            fontSize = 11.sp,
            fontWeight = FontWeight.Bold,
            letterSpacing = 1.2.sp
        )
        Text(
            text = if (locked) {
                "PAUSED • WORKLOAD LOCK • FEX / Box64 / Proton standby"
            } else {
                "GAMING SECTION • FEX / Box64 / Proton ready"
            },
            color = Color.White.copy(alpha = 0.84f),
            fontSize = 10.sp
        )
        Row(
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            modifier = Modifier.fillMaxWidth()
        ) {
            layers.forEach { layer ->
                Column(
                    horizontalAlignment = Alignment.CenterHorizontally,
                    modifier = Modifier
                        .weight(1f)
                        .background(Color(0x55000000), RoundedCornerShape(10.dp))
                        .border(
                            1.dp,
                            if (layer.enabled) Color(0xAAFFB86B) else Color(0x559D4EDD),
                            RoundedCornerShape(10.dp)
                        )
                        .padding(vertical = 5.dp, horizontal = 3.dp)
                ) {
                    Text(
                        text = layer.name,
                        color = Color.White,
                        fontSize = 10.sp,
                        fontWeight = FontWeight.Bold
                    )
                    Text(
                        text = if (layer.enabled) layer.detail.take(12) else "off",
                        color = Color.White.copy(alpha = 0.68f),
                        fontSize = 8.sp,
                        maxLines = 1
                    )
                }
            }
        }
    }
}
PCBRIDGE_EOF

  if [ "$SKIP_USER_SPACE" != "1" ]; then
    mkdir -p "$USER_CFG"
    if [ ! -f "$USER_CFG/pc-compat.json" ]; then
      cp "$DEVICE_COMMON/config/pc-compat.json" "$USER_CFG/pc-compat.json"
    fi
  fi

  python3 - "$PKG_BASE/src/com/overpulse/holo/launcher/OverPulseHoloLauncherActivity.kt" <<'PY'
import sys
from pathlib import Path

path = Path(sys.argv[1])
text = path.read_text(encoding="utf-8")
if "PcCompatBridgeCard" not in text:
    anchor = "                ) {\n                    filteredApps.forEachIndexed { idx, app ->"
    if anchor not in text:
        raise SystemExit("launcher GAMING pager anchor missing")
    insert = (
        "                ) {\n"
        "                    if (sectionName == \"GAMING\") {\n"
        "                        PcCompatBridgeCard(tiltX = tiltX, tiltY = tiltY)\n"
        "                    }\n"
        "                    filteredApps.forEachIndexed { idx, app ->"
    )
    text = text.replace(anchor, insert, 1)
path.write_text(text, encoding="utf-8")
PY
}

write_play_certification() {
  log "Writing Google Play certification audit and private release-key isolation..."

  # Runtime-only user template. It is never staged into the system image,
  # device tree, ZIPs, or SHA256SUMS.
  if [ "$SKIP_USER_SPACE" != "1" ] && [ ! -f "$USER_CFG/play-certification.json" ]; then
    mkdir -p "$USER_CFG"
    (
      umask 077
      cat <<'PLAYCFG_EOF' > "$USER_CFG/play-certification.json"
{
  "schema": "overpulse-play-certification-v1",
  "package_name": "com.overpulse.holo",
  "release_track": "production",
  "signing": {
    "mode": "play-app-signing",
    "private_key_dir": "~/.config/overpulse/release-keys",
    "keys_in_repo": false,
    "store_passwords_in_repo": false
  },
  "requirements": {
    "target_sdk_min": 35,
    "abis": ["arm64-v8a"],
    "app_bundle_required": true,
    "debuggable_release": false,
    "cleartext_localhost_only": true
  },
  "checks": {
    "data_safety": "manual",
    "content_rating": "manual",
    "privacy_policy": "manual",
    "play_app_signing": "manual"
  }
}
PLAYCFG_EOF
    )
  fi

  cat <<'PLAYCERT_EOF' > "$DEVICE_COMMON/bin/overpulse-play-certify"
#!/usr/bin/env bash
set -euo pipefail

# Overpulse OS Google Play readiness and private release-key isolation audit.
# It never creates, reads, or prints private key material.

CFG_PATH="${OVERPULSE_PLAY_JSON:-$HOME/.config/overpulse/play-certification.json}"
KEY_DIR="${OVERPULSE_RELEASE_KEYS_DIR:-$HOME/.config/overpulse/release-keys}"
ROOT_DIR="${OVERPULSE_PLAY_ROOT:-$(pwd)}"
CMD="${1:-status}"
ARG="${2:-}"

command -v python3 >/dev/null 2>&1 || { echo "python3 is required" >&2; exit 1; }

python3 - "$CFG_PATH" "$KEY_DIR" "$ROOT_DIR" "$CMD" "$ARG" <<'PY'
import json
import os
import stat
import sys
import tempfile
from pathlib import Path

cfg_path = Path(os.path.expanduser(sys.argv[1]))
key_dir = Path(os.path.expanduser(sys.argv[2]))
root_dir = Path(os.path.expanduser(sys.argv[3]))
cmd = sys.argv[4].strip().lower()
arg = sys.argv[5]

DEFAULT_CFG = {
    "schema": "overpulse-play-certification-v1",
    "package_name": "com.overpulse.holo",
    "release_track": "production",
    "signing": {
        "mode": "play-app-signing",
        "private_key_dir": "~/.config/overpulse/release-keys",
        "keys_in_repo": False,
        "store_passwords_in_repo": False,
    },
    "requirements": {
        "target_sdk_min": 35,
        "abis": ["arm64-v8a"],
        "app_bundle_required": True,
        "debuggable_release": False,
        "cleartext_localhost_only": True,
    },
    "checks": {
        "data_safety": "manual",
        "content_rating": "manual",
        "privacy_policy": "manual",
        "play_app_signing": "manual",
    },
}

KEY_EXTS = {".jks", ".keystore", ".p12", ".pfx", ".pk8", ".key", ".pem", ".env"}
KEY_NAMES = {"key.properties", "keystore.properties", "signing.properties"}
# Shipped non-secret runtime defaults; every other .env file is treated as key material.
SAFE_ENV_NAMES = {"llama-fast-flags.env", "agent-settings.env"}
SKIP_DIRS = {".git", "node_modules", ".gradle", "__pycache__"}


def write_private(dest: Path, payload: dict) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=dest.parent, prefix=".tmp_", suffix=".json")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(payload, handle, indent=2)
            handle.write("\n")
        os.chmod(tmp, 0o600)
        os.replace(tmp, dest)
    except Exception:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise


def ensure_key_dir() -> None:
    key_dir.mkdir(parents=True, exist_ok=True)
    os.chmod(key_dir, 0o700)


def ensure_config() -> None:
    if cfg_path.exists():
        return
    write_private(cfg_path, DEFAULT_CFG)


def load_config() -> dict:
    if not cfg_path.exists():
        return {}
    try:
        data = json.loads(cfg_path.read_text(encoding="utf-8"))
        return data if isinstance(data, dict) else {}
    except Exception:
        return {}


def mode_octal(path: Path) -> str:
    try:
        return oct(stat.S_IMODE(path.stat().st_mode))
    except OSError:
        return "missing"


def is_inside(child: Path, parent: Path) -> bool:
    try:
        child_r = child.resolve()
        parent_r = parent.resolve()
        return child_r == parent_r or parent_r in child_r.parents
    except OSError:
        return False


def is_key_file(path: Path) -> bool:
    name = path.name
    if name in KEY_NAMES:
        return True
    if name in SAFE_ENV_NAMES:
        return False
    if name == ".env" or name.startswith(".env."):
        return True
    return path.suffix.lower() in KEY_EXTS


def scan_leaks(base: Path, excludes=()) -> list:
    leaks = []
    if not base.exists():
        return leaks
    exclude_list = [path for path in excludes if path is not None]
    if any(is_inside(base, path) for path in exclude_list):
        return leaks
    for dirpath, dirnames, filenames in os.walk(base):
        current = Path(dirpath)
        dirnames[:] = sorted(d for d in dirnames if d not in SKIP_DIRS)
        keep = []
        for d in dirnames:
            child = current / d
            if any(is_inside(child, path) for path in exclude_list):
                continue
            if d in ("release-keys", "keystore"):
                leaks.append(str(child))
                continue
            keep.append(d)
        dirnames[:] = keep
        for name in sorted(filenames):
            path = current / name
            if any(is_inside(path, path_ex) for path_ex in exclude_list):
                continue
            if is_key_file(path):
                leaks.append(str(path))
    return leaks


def build_report(scan_root: Path, exclude_paths=()) -> dict:
    cfg = load_config()
    checks = []
    exclude_list = [path for path in exclude_paths if path is not None]
    exclude_key_dir = any(is_inside(key_dir, path) for path in exclude_list)

    def add(level: str, name: str, detail: str) -> None:
        checks.append({"level": level, "name": name, "detail": detail})

    if cfg:
        add("PASS", "config", f"{cfg_path} ({cfg.get('schema', 'unknown')})")
    else:
        add("FAIL", "config", f"missing or invalid: {cfg_path}")

    signing = cfg.get("signing", {}) if isinstance(cfg.get("signing"), dict) else {}
    if signing.get("keys_in_repo") is False and signing.get("store_passwords_in_repo") is False:
        add("PASS", "key-policy", "release keys and passwords stay outside the repo")
    else:
        add("FAIL", "key-policy", "signing.keys_in_repo and store_passwords_in_repo must be false")

    if key_dir.exists() and key_dir.is_dir():
        mode = stat.S_IMODE(key_dir.stat().st_mode)
        if mode & 0o077 == 0:
            add("PASS", "key-dir", f"{key_dir} mode {oct(mode)}")
        else:
            add("FAIL", "key-dir", f"{key_dir} is not private (mode {oct(mode)}; expected 700)")
    else:
        add("FAIL", "key-dir", f"missing: {key_dir} (run overpulse-play-certify init)")

    if is_inside(key_dir, scan_root):
        if exclude_key_dir:
            add("PASS", "key-isolation", f"key dir {key_dir} is excluded from default scan root")
        else:
            add("FAIL", "key-isolation", f"key dir {key_dir} is inside {scan_root}")
    else:
        add("PASS", "key-isolation", f"key dir {key_dir} is outside {scan_root}")

    key_files = []
    if key_dir.exists():
        for child in sorted(key_dir.rglob("*")):
            if child.is_file():
                key_files.append(child.name)
                if child.stat().st_mode & 0o077:
                    add("FAIL", "key-file-perms", f"{child.name} is not mode 600")
    if key_files:
        add("PASS", "key-files", f"{len(key_files)} private key file(s) present")
    else:
        add("WARN", "key-files", "no keystore provisioned yet; keep the key dir private")

    leaks = scan_leaks(scan_root, exclude_list)
    if leaks:
        for leak in leaks[:12]:
            add("FAIL", "key-leak", f"private key material inside tree: {leak}")
        if len(leaks) > 12:
            add("FAIL", "key-leak", f"{len(leaks) - 12} more key file(s) inside tree")
    elif exclude_key_dir:
        add("PASS", "key-leak", f"no private key files inside {scan_root} (private key dir excluded)")
    else:
        add("PASS", "key-leak", f"no private key files inside {scan_root}")

    req = cfg.get("requirements", {}) if isinstance(cfg.get("requirements"), dict) else {}
    if isinstance(req.get("target_sdk_min"), int) and req["target_sdk_min"] >= 35:
        add("PASS", "target-sdk", f"minimum targetSdk {req['target_sdk_min']} (Play requirement)")
    else:
        add("FAIL", "target-sdk", "requirements.target_sdk_min must be at least 35")
    abis = req.get("abis") if isinstance(req.get("abis"), list) else []
    if "arm64-v8a" in abis:
        add("PASS", "abis", "64-bit arm64-v8a listed")
    else:
        add("FAIL", "abis", "64-bit arm64-v8a is required")
    if req.get("app_bundle_required") is True:
        add("PASS", "app-bundle", "Android App Bundle required for Play uploads")
    else:
        add("FAIL", "app-bundle", "requirements.app_bundle_required must be true")
    if req.get("debuggable_release") is False:
        add("PASS", "release-build", "release builds must not be debuggable")
    else:
        add("FAIL", "release-build", "requirements.debuggable_release must be false")

    manual = cfg.get("checks", {}) if isinstance(cfg.get("checks"), dict) else {}
    if manual:
        pending = [k for k, v in sorted(manual.items()) if str(v).lower() in ("manual", "pending", "todo")]
        if pending:
            add("WARN", "play-console", "manual Play Console items: " + ", ".join(pending))
        else:
            add("PASS", "play-console", "Play Console checklist recorded")

    ok = all(item["level"] != "FAIL" for item in checks)
    return {
        "ok": ok,
        "schema": "overpulse-play-audit-v1",
        "scan_root": str(scan_root),
        "key_dir": str(key_dir),
        "key_dir_mode": mode_octal(key_dir),
        "excluded": [str(path) for path in exclude_list],
        "leaks": leaks,
        "checks": checks,
    }


if cmd in ("init", "keys-dir", "key-dir"):
    ensure_key_dir()
    ensure_config()
    print(f"release-keys: {key_dir} (mode 700)")
    print(f"play-certification config: {cfg_path}")
    raise SystemExit(0)

if cmd in ("-h", "--help", "help"):
    print("Usage: overpulse-play-certify [status|json|audit [root]|init|keys-dir]")
    raise SystemExit(0)

explicit_root = (cmd == "audit" and bool(arg)) or bool(os.environ.get("OVERPULSE_PLAY_ROOT"))
scan_root = Path(arg).expanduser() if arg and cmd == "audit" else root_dir
exclude_paths = []
if not explicit_root:
    for candidate in (cfg_path.parent, key_dir):
        if not is_inside(candidate, scan_root):
            continue
        if any(is_inside(candidate, existing) for existing in exclude_paths):
            continue
        exclude_paths = [existing for existing in exclude_paths if not is_inside(existing, candidate)]
        exclude_paths.append(candidate)

if cmd == "status":
    report = build_report(scan_root, exclude_paths)
    state = "READY" if report["ok"] else "NEEDS-FIX"
    print(f"play-certify: {state} | key_dir={report['key_dir']} ({report['key_dir_mode']}) | leaks={len(report['leaks'])}")
    raise SystemExit(0 if report["ok"] else 1)

if cmd == "json":
    report = build_report(scan_root, exclude_paths)
    print(json.dumps(report, indent=2))
    raise SystemExit(0 if report["ok"] else 1)

if cmd == "audit":
    report = build_report(scan_root, exclude_paths)
    for item in report["checks"]:
        print(f"{item['level']:4s}  {item['name']}: {item['detail']}")
    print("result: READY" if report["ok"] else "result: NEEDS-FIX")
    raise SystemExit(0 if report["ok"] else 1)

raise SystemExit("Usage: overpulse-play-certify [status|json|audit [root]|init|keys-dir]")
PY
PLAYCERT_EOF
  chmod 755 "$DEVICE_COMMON/bin/overpulse-play-certify"
  bash -n "$DEVICE_COMMON/bin/overpulse-play-certify"

  cat <<'PLAYKEYS_EOF' > "$DEVICE_COMMON/config/release-keys.env.example"
# Keep private release keys outside the source tree (never commit keystores,
# passwords, or key.properties). Store them in a mode 700 directory:
#   ~/.config/overpulse/release-keys
# Run: overpulse-play-certify init
OVERPULSE_RELEASE_KEYS_DIR="$HOME/.config/overpulse/release-keys"
PLAY_CERT_JSON="$HOME/.config/overpulse/play-certification.json"
PLAYKEYS_EOF

  if [ "$SKIP_USER_SPACE" != "1" ]; then
    mkdir -p "$USER_BIN" "$USER_CFG"
    cp "$DEVICE_COMMON/bin/overpulse-play-certify" "$USER_BIN/overpulse-play-certify"
    chmod 755 "$USER_BIN/overpulse-play-certify"
    bash -n "$USER_BIN/overpulse-play-certify"
    mkdir -p "$USER_CFG/release-keys"
    chmod 700 "$USER_CFG/release-keys"
    if [ -f "$USER_CFG/play-certification.json" ]; then
      chmod 600 "$USER_CFG/play-certification.json"
    fi
  fi
}

stage_system_payload() {
  if [ "$SKIP_USER_SPACE" = "1" ]; then
    return 0
  fi
  log "Staging CLI wrappers, configs, UI fragments, and AI slots into overpulse-os-stage..."

  mkdir -p \
    "$STAGE_DIR/system/bin" \
    "$STAGE_DIR/system/etc/overpulse/ui" \
    "$STAGE_DIR/system/etc/overpulse/aicore"

  local name src f staged=0
  for name in \
    overpulse-mood-drawer \
    overpulse-nav-circle \
    overpulse-pc-compat \
    overpulse-ultron \
    overpulse-ai-route \
    overpulse-gaming-hud \
    overpulse-ultron-advisor \
    overpulse-ultron-ask \
    overpulse-ultron-audit \
    overpulse-optimize \
    overpulse-pack-release \
    overpulse-first-boot; do
    case "$name" in
      overpulse-gaming-hud|overpulse-ultron-advisor|overpulse-ultron-ask|overpulse-ultron-audit|overpulse-optimize|overpulse-pack-release|overpulse-first-boot|overpulse-fetch-models|overpulse-fetch-models.sh|overpulse-set-home|overpulse-ai-slot)
        src="$HERE/bin/$name"
        [ -f "$src" ] || src="$USER_BIN/$name"
        ;;
      *)
        src="$USER_BIN/$name"
        [ -f "$src" ] || src="$HERE/bin/$name"
        ;;
    esac
    if [ -f "$src" ]; then
      cp "$src" "$STAGE_DIR/system/bin/$name"
      chmod 755 "$STAGE_DIR/system/bin/$name"
      staged=$((staged + 1))
    else
      warn "Stage skipped missing CLI wrapper: $name"
    fi
  done

  for f in "$USER_CFG"/*.json; do
    [ -f "$f" ] || continue
    case "$(basename "$f")" in
      play-certification.json|cloud-keys.env) continue ;;
    esac
    cp "$f" "$STAGE_DIR/system/etc/overpulse/$(basename "$f")"
    staged=$((staged + 1))
  done
  rm -f "$STAGE_DIR/system/etc/overpulse/play-certification.json" \
    "$STAGE_DIR/system/etc/overpulse/cloud-keys.env"

  for f in "$USER_CFG"/*.html; do
    [ -f "$f" ] || continue
    cp "$f" "$STAGE_DIR/system/etc/overpulse/ui/$(basename "$f")"
    staged=$((staged + 1))
  done
  for f in "$HERE/hub-ui"/*.html; do
    [ -f "$f" ] || continue
    local ui_dest="$STAGE_DIR/system/etc/overpulse/ui/$(basename "$f")"
    [ -f "$ui_dest" ] && continue
    cp "$f" "$ui_dest"
    staged=$((staged + 1))
  done

  local slots_src=""
  if [ -f "$USER_AICORE/slots.json" ]; then
    slots_src="$USER_AICORE/slots.json"
  elif [ -f "$HERE/config/overpulse/ai-slots.json" ]; then
    slots_src="$HERE/config/overpulse/ai-slots.json"
  fi
  if [ -n "$slots_src" ]; then
    cp "$slots_src" "$STAGE_DIR/system/etc/overpulse/aicore/slots.json"
    cp "$slots_src" "$STAGE_DIR/system/etc/overpulse/ai-slots.json"
    staged=$((staged + 2))
  else
    warn "Stage skipped missing AI slots file: $USER_AICORE/slots.json"
  fi

  chmod +x "$STAGE_DIR/system/bin/overpulse-"* 2>/dev/null || true
  log "Staged $staged item(s) under $STAGE_DIR."
}

write_free_cloud_slots_and_keys() {
  if [ "$SKIP_USER_SPACE" = "1" ]; then
    return 0
  fi
  log "Writing free cloud AI failover slots (Local Ultron -> Groq -> Gemini -> OpenRouter Free)..."
  mkdir -p "$USER_CFG" "$USER_AICORE"

  if [ ! -f "$USER_CFG/cloud-keys.env" ]; then
    (
      umask 077
      cat <<'CLOUDKEYS_EOF' > "$USER_CFG/cloud-keys.env"
# Free Frontier Cloud API Keys for OverPulse OS (Optional - Local Ultron works 100% offline without these)
# 1. Groq (Free tier: https://console.groq.com/keys)
GROQ_API_KEY=""
# 2. Google AI Studio Gemini (Free tier: https://aistudio.google.com/app/apikey)
GEMINI_API_KEY=""
# 3. OpenRouter Free Router (Free tier: https://openrouter.ai/keys)
OPENROUTER_API_KEY=""
CLOUDKEYS_EOF
    )
  fi
  chmod 600 "$USER_CFG/cloud-keys.env"

  python3 - "$USER_AICORE/slots.json" <<'PY'
import json, os, sys, tempfile
from pathlib import Path

p = Path(sys.argv[1])
data = {}
if p.exists():
    try:
        data = json.loads(p.read_text(encoding="utf-8"))
    except Exception:
        data = {}
if not isinstance(data, dict):
    data = {}

BROKEN_ENDPOINTS = {
    "http://127.0.0": "http://127.0.0.1:8081/v1",
    "https://groq.com": "https://api.groq.com/openai/v1",
    "https://googleapis.com": "https://generativelanguage.googleapis.com/v1beta",
    "https://openrouter.ai": "https://openrouter.ai/api/v1",
}

data.setdefault("schema", "overpulse-ai-slots-v2")
data.setdefault("endpoint", "http://127.0.0.1:8081/v1")
if data.get("endpoint") in BROKEN_ENDPOINTS:
    data["endpoint"] = BROKEN_ENDPOINTS[data["endpoint"]]
data.setdefault("active_slot", "command")
data["failover_chain"] = ["command", "groq_fast", "gemini_flash", "openrouter_free"]

slots = data.setdefault("slots", {})
if not isinstance(slots, dict):
    slots = {}
    data["slots"] = slots


def merge_slot(name, defaults):
    existing = slots.get(name)
    if not isinstance(existing, dict):
        slots[name] = dict(defaults)
        return
    for key, value in defaults.items():
        if key == "endpoint" and existing.get(key) in BROKEN_ENDPOINTS:
            existing[key] = BROKEN_ENDPOINTS[existing[key]]
            continue
        existing.setdefault(key, value)


merge_slot("command", {
    "label": "Ultron Local (Offline On-Device)",
    "provider": "local",
    "endpoint": "http://127.0.0.1:8081/v1",
    "model_file": "qwen3.5-4b-q4_k_m.gguf",
    "ctx_size": 8192,
    "threads": 4
})
merge_slot("groq_fast", {
    "label": "Groq Cloud Free (Instant HUD & Voice)",
    "provider": "groq",
    "endpoint": "https://api.groq.com/openai/v1",
    "model": "openai/gpt-oss-120b",
    "env_key": "GROQ_API_KEY"
})
merge_slot("gemini_flash", {
    "label": "Google Gemini 2.5 Flash Free (Vision & 1M Context)",
    "provider": "gemini",
    "endpoint": "https://generativelanguage.googleapis.com/v1beta",
    "model": "gemini-2.5-flash",
    "env_key": "GEMINI_API_KEY"
})
merge_slot("openrouter_free", {
    "label": "OpenRouter Free Auto-Router (Coding & Backup)",
    "provider": "openrouter",
    "endpoint": "https://openrouter.ai/api/v1",
    "model": "openrouter/free",
    "env_key": "OPENROUTER_API_KEY"
})

p.parent.mkdir(parents=True, exist_ok=True)
fd, tmp = tempfile.mkstemp(dir=p.parent, prefix=".tmp_", suffix=".json")
try:
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2)
        f.write("\n")
    os.replace(tmp, p)
except Exception:
    if os.path.exists(tmp):
        os.unlink(tmp)
    raise
PY
}

write_pc_compat_cli() {
  cat <<'PCCOMPATCLI_EOF'
#!/usr/bin/env bash
set -euo pipefail

CFG_DIR="${OVERPULSE_CFG_DIR:-$HOME/.config/overpulse}"
LOCK_FILE="${OVERPULSE_WORKLOAD_LOCK:-${OVERPULSE_STATE_DIR:-$HOME/.local/state/aicore}/active_workload}"
CMD="${1:-status}"
shift || true

mkdir -p "$CFG_DIR" "$(dirname "$LOCK_FILE")"

case "$CMD" in
  status)
    if [ -f "$LOCK_FILE" ]; then echo "lock=BUSY"; else echo "lock=CLEAR"; fi
    ;;
  launch)
    if [ "$#" -eq 0 ]; then
      echo "Usage: overpulse-pc-compat launch <cmd...>" >&2
      exit 1
    fi
    WROTE_LOCK=0
    if [ ! -f "$LOCK_FILE" ]; then
      printf 'pc-game-hub\n' > "$LOCK_FILE"
      WROTE_LOCK=1
    fi
    trap 'if [ "$WROTE_LOCK" = "1" ]; then rm -f "$LOCK_FILE"; fi' EXIT
    "$@"
    ;;
  *)
    echo "Usage: overpulse-pc-compat status|launch <cmd...>" >&2
    exit 1
    ;;
esac
PCCOMPATCLI_EOF
}

write_ai_route_cli() {
  cat <<'AIROUTE_EOF'
#!/usr/bin/env bash
# Loopback bypass hosts: 127.0.0.1,localhost (NO_PROXY/no_proxy; ProxyHandler({}))
set -euo pipefail

SLOTS_FILE="${OVERPULSE_SLOTS_FILE:-${OVERPULSE_AICORE_DIR:-$HOME/.local/share/aicore}/slots.json}"
KEYS_FILE="${OVERPULSE_CLOUD_KEYS:-${OVERPULSE_CFG_DIR:-$HOME/.config/overpulse}/cloud-keys.env}"
LOCK_FILE="${OVERPULSE_WORKLOAD_LOCK:-${OVERPULSE_STATE_DIR:-$HOME/.local/state/aicore}/active_workload}"
CMD="${1:-status}"
shift || true
PROMPT="${*:-}"

command -v python3 >/dev/null 2>&1 || { echo "python3 is required" >&2; exit 1; }

python3 - "$SLOTS_FILE" "$KEYS_FILE" "$LOCK_FILE" "$CMD" "$PROMPT" <<'PY'
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

slots_path = Path(os.path.expanduser(sys.argv[1]))
keys_path = Path(os.path.expanduser(sys.argv[2]))
lock_path = Path(os.path.expanduser(sys.argv[3]))
cmd = sys.argv[4].strip().lower()
prompt = sys.argv[5].strip()

DEFAULT_CHAIN = ["command", "groq_fast", "gemini_flash", "openrouter_free"]
DEFAULT_ENDPOINTS = {
    "command": "http://127.0.0.1:8081/v1",
    "groq_fast": "https://api.groq.com/openai/v1",
    "gemini_flash": "https://generativelanguage.googleapis.com/v1beta",
    "openrouter_free": "https://openrouter.ai/api/v1",
}
DEFAULT_MODELS = {
    "command": "command",
    "groq_fast": "openai/gpt-oss-120b",
    "gemini_flash": "gemini-2.5-flash",
    "openrouter_free": "openrouter/free",
}
DEFAULT_ENV_KEYS = {
    "groq_fast": "GROQ_API_KEY",
    "gemini_flash": "GEMINI_API_KEY",
    "openrouter_free": "OPENROUTER_API_KEY",
}


def load_slots():
    if not slots_path.exists():
        raise SystemExit(f"ERROR: slots file not found: {slots_path}")
    try:
        data = json.loads(slots_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        raise SystemExit(f"ERROR: cannot read slots file: {error}")
    if not isinstance(data, dict) or not isinstance(data.get("slots"), dict):
        raise SystemExit("ERROR: slots file has no slots")
    return data


def load_keys():
    keys = {}
    if not keys_path.exists():
        return keys
    try:
        lines = keys_path.read_text(encoding="utf-8").splitlines()
    except OSError:
        return keys
    for raw in lines:
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("export "):
            line = line[len("export "):].strip()
        if "=" not in line:
            continue
        name, value = line.split("=", 1)
        name = name.strip()
        value = value.strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in ("'", '"'):
            value = value[1:-1]
        if name and all(ch.isalnum() or ch == "_" for ch in name):
            keys[name] = value
    return keys


def chain_for(data):
    raw = data.get("failover_chain")
    chain = [str(item) for item in raw] if isinstance(raw, list) else []
    if not chain:
        chain = list(DEFAULT_CHAIN)
    slots = data["slots"]
    return [name for name in chain if isinstance(slots.get(name), dict)]


def slot_info(data, name):
    info = data["slots"].get(name)
    return info if isinstance(info, dict) else {}


def provider_for(name, info):
    provider = str(info.get("provider", "")).strip().lower()
    if provider:
        return provider
    if name == "command":
        return "local"
    if name.startswith("groq"):
        return "groq"
    if name.startswith("gemini"):
        return "gemini"
    if name.startswith("openrouter"):
        return "openrouter"
    return "local"


def env_key_for(name, info):
    return str(info.get("env_key") or DEFAULT_ENV_KEYS.get(name, "")).strip()


def endpoint_for(name, data, info):
    endpoint = str(info.get("endpoint") or data.get("endpoint") or DEFAULT_ENDPOINTS.get(name, "")).strip()
    return endpoint.rstrip("/")


def model_for(name, info):
    return str(info.get("model") or DEFAULT_MODELS.get(name, name)).strip()


def is_local_endpoint(endpoint):
    raw = str(endpoint or "").strip()
    if not raw:
        return False
    try:
        parsed = urllib.parse.urlparse(raw if "://" in raw else "//" + raw)
        host = (parsed.hostname or "").lower()
    except ValueError:
        return False
    return host in ("localhost", "127.0.0.1", "::1", "0.0.0.0") or host.startswith("127.")


def chat_url(endpoint):
    if endpoint.endswith("/chat/completions"):
        return endpoint
    return endpoint + "/chat/completions"


def post_json(url, payload, headers, timeout, local=False):
    body = json.dumps(payload).encode("utf-8")
    request = urllib.request.Request(url, data=body, headers=headers, method="POST")
    if local:
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        with opener.open(request, timeout=timeout) as response:
            raw = response.read().decode("utf-8", errors="replace")
    else:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            raw = response.read().decode("utf-8", errors="replace")
    return json.loads(raw)


def extract_openai(data):
    choices = data.get("choices") if isinstance(data, dict) else None
    if not isinstance(choices, list) or not choices:
        return ""
    message = choices[0].get("message") if isinstance(choices[0], dict) else None
    content = message.get("content") if isinstance(message, dict) else ""
    if isinstance(content, list):
        parts = []
        for item in content:
            if isinstance(item, dict) and isinstance(item.get("text"), str):
                parts.append(item["text"])
        content = "".join(parts)
    return content.strip() if isinstance(content, str) else ""


def extract_gemini(data):
    candidates = data.get("candidates") if isinstance(data, dict) else None
    if not isinstance(candidates, list) or not candidates:
        return ""
    content = candidates[0].get("content") if isinstance(candidates[0], dict) else None
    parts = content.get("parts") if isinstance(content, dict) else None
    if not isinstance(parts, list):
        return ""
    texts = [part.get("text", "") for part in parts if isinstance(part, dict)]
    return "".join(text for text in texts if isinstance(text, str)).strip()


def ask_slot(name, data, keys):
    info = slot_info(data, name)
    provider = provider_for(name, info)
    endpoint = endpoint_for(name, data, info)
    model = model_for(name, info)
    local_provider = provider == "local"
    local_endpoint = local_provider or is_local_endpoint(endpoint)
    timeout = 60 if local_endpoint else 30
    if provider == "gemini":
        url = f"{endpoint}/models/{model}:generateContent"
        payload = {"contents": [{"parts": [{"text": prompt}]}]}
        headers = {"Content-Type": "application/json"}
        if not local_provider:
            key_name = env_key_for(name, info)
            key = keys.get(key_name, "")
            if not key:
                raise RuntimeError(f"missing {key_name or 'API key'}")
            if not local_endpoint:
                headers["x-goog-api-key"] = key
        reply = extract_gemini(post_json(url, payload, headers, timeout, local=local_endpoint))
    else:
        headers = {"Content-Type": "application/json"}
        if not local_provider:
            key_name = env_key_for(name, info)
            key = keys.get(key_name, "")
            if not key:
                raise RuntimeError(f"missing {key_name or 'API key'}")
            if not local_endpoint:
                headers["Authorization"] = f"Bearer {key}"
        url = chat_url(endpoint)
        payload = {
            "model": model,
            "max_tokens": 512,
            "messages": [{"role": "user", "content": prompt}],
        }
        reply = extract_openai(post_json(url, payload, headers, timeout, local=local_endpoint))
    if not reply:
        raise RuntimeError("empty response")
    return reply


data = load_slots()
keys = load_keys()
chain = chain_for(data)

if cmd in ("-h", "--help", "help"):
    print("Usage: overpulse-ai-route {status|chain|ask <prompt>}")
    print("Failover order comes from failover_chain in slots.json.")
    raise SystemExit(0)

if cmd in ("status", "chain"):
    locked = lock_path.exists()
    order = " -> ".join(chain) if chain else "none"
    print(f"ai-route: chain={order} | workload_lock={'BUSY' if locked else 'CLEAR'}")
    for name in chain:
        info = slot_info(data, name)
        provider = provider_for(name, info)
        if provider == "local":
            print(f"  {name}: ready (local {endpoint_for(name, data, info)})")
        else:
            key_name = env_key_for(name, info)
            state = "ready" if keys.get(key_name) else f"skipped (missing {key_name or 'API key'})"
            print(f"  {name}: {state} ({provider} {endpoint_for(name, data, info)})")
    raise SystemExit(0)

if cmd in ("ask", "route"):
    if lock_path.exists():
        print("[PAUSED] workload guard active")
        raise SystemExit(0)
    if not prompt:
        raise SystemExit("Usage: overpulse-ai-route ask <prompt>")
    if not chain:
        raise SystemExit("ERROR: no usable slots in failover chain")
    errors = []
    for name in chain:
        try:
            reply = ask_slot(name, data, keys)
        except urllib.error.HTTPError as error:
            errors.append(f"{name}: HTTP {error.code}")
            continue
        except (urllib.error.URLError, TimeoutError, OSError, ValueError, RuntimeError, json.JSONDecodeError) as error:
            errors.append(f"{name}: {error}")
            continue
        print(reply)
        raise SystemExit(0)
    for item in errors:
        print(f"ai-route: {item}", file=sys.stderr)
    raise SystemExit("ai-route: all slots failed")

raise SystemExit("Usage: overpulse-ai-route {status|chain|ask <prompt>}")
PY
AIROUTE_EOF
}

write_gaming_hud() {
  log "Installing Gaming AI HUD CLI, config, and overlay fragment..."
  [ -s "$HERE/bin/overpulse-gaming-hud" ] || err "Missing repo file: bin/overpulse-gaming-hud"
  [ -s "$HERE/config/overpulse/gaming-hud.json" ] || err "Missing repo file: config/overpulse/gaming-hud.json"
  [ -s "$HERE/config/overpulse/desktop.json" ] || err "Missing repo file: config/overpulse/desktop.json"
  [ -s "$HERE/hub-ui/gaming-hud-overlay.html" ] || err "Missing repo file: hub-ui/gaming-hud-overlay.html"

  mkdir -p "$DEVICE_COMMON/bin" "$DEVICE_COMMON/config" "$DEVICE_COMMON/ui"
  cp "$HERE/bin/overpulse-gaming-hud" "$DEVICE_COMMON/bin/overpulse-gaming-hud"
  chmod 755 "$DEVICE_COMMON/bin/overpulse-gaming-hud"
  cp "$HERE/config/overpulse/gaming-hud.json" "$DEVICE_COMMON/config/gaming-hud.json"
  cp "$HERE/config/overpulse/desktop.json" "$DEVICE_COMMON/config/desktop.json"
  cp "$HERE/hub-ui/gaming-hud-overlay.html" "$DEVICE_COMMON/ui/gaming-hud-overlay.html"
  chmod 644 "$DEVICE_COMMON/config/gaming-hud.json" "$DEVICE_COMMON/config/desktop.json" "$DEVICE_COMMON/ui/gaming-hud-overlay.html"
  bash -n "$DEVICE_COMMON/bin/overpulse-gaming-hud"

  local name
  for name in overpulse-ultron-advisor overpulse-ultron-ask overpulse-ultron-audit overpulse-optimize overpulse-pack-release overpulse-first-boot; do
    [ -s "$HERE/bin/$name" ] || err "Missing repo file: bin/$name"
    cp "$HERE/bin/$name" "$DEVICE_COMMON/bin/$name"
    chmod 755 "$DEVICE_COMMON/bin/$name"
    bash -n "$DEVICE_COMMON/bin/$name"
  done

  if [ "$SKIP_USER_SPACE" != "1" ]; then
    mkdir -p "$USER_BIN" "$USER_CFG"
    cp "$HERE/bin/overpulse-gaming-hud" "$USER_BIN/overpulse-gaming-hud"
    chmod 755 "$USER_BIN/overpulse-gaming-hud"
    for name in overpulse-ultron-advisor overpulse-ultron-ask overpulse-ultron-audit overpulse-optimize overpulse-pack-release; do
      cp "$HERE/bin/$name" "$USER_BIN/$name"
      chmod 755 "$USER_BIN/$name"
    done
    if [ ! -f "$USER_CFG/gaming-hud.json" ]; then
      cp "$HERE/config/overpulse/gaming-hud.json" "$USER_CFG/gaming-hud.json"
    fi
    if [ ! -f "$USER_CFG/desktop.json" ]; then
      cp "$HERE/config/overpulse/desktop.json" "$USER_CFG/desktop.json"
    fi
    cp "$HERE/hub-ui/gaming-hud-overlay.html" "$USER_CFG/gaming-hud-overlay.html"
  fi
}

write_userspace_clis() {
  log "Writing PC-compat workload lock CLI and AI failover router CLI..."
  local name writer user_cli device_cli backup_dir tmp_cli
  backup_dir="$USER_STATE/upgrade-backups"
  for spec in "overpulse-pc-compat:write_pc_compat_cli" "overpulse-ai-route:write_ai_route_cli"; do
    name="${spec%%:*}"
    writer="${spec#*:}"
    user_cli="$USER_BIN/$name"
    device_cli="$DEVICE_COMMON/bin/$name"

    if [ "$SKIP_USER_SPACE" != "1" ]; then
      if [ "$name" = "overpulse-ai-route" ]; then
        # Always regenerate the router so security fixes reach existing users.
        tmp_cli="$(mktemp)"
        "$writer" > "$tmp_cli"
        if [ -f "$user_cli" ] && ! cmp -s "$tmp_cli" "$user_cli"; then
          mkdir -p "$backup_dir"
          cp "$user_cli" "$backup_dir/overpulse-ai-route.bak"
        fi
        mv -f "$tmp_cli" "$user_cli"
      elif [ ! -f "$user_cli" ]; then
        "$writer" > "$user_cli"
      fi
      chmod 755 "$user_cli"
      if bash -n "$user_cli" 2>/dev/null; then
        cp "$user_cli" "$device_cli"
      else
        warn "Existing $user_cli is not valid bash; writing fallback device CLI."
        "$writer" > "$device_cli"
      fi
    else
      "$writer" > "$device_cli"
    fi
    chmod 755 "$device_cli"
    bash -n "$device_cli"
  done
}

patch_manifest_and_network() {
  log "Adding localhost-only cleartext policy and INTERNET permission for Ultron..."

  cat <<'NETSEC_EOF' > "$PKG_BASE/res/xml/network_security_config.xml"
<?xml version="1.0" encoding="utf-8"?>
<network-security-config>
    <domain-config cleartextTrafficPermitted="true">
        <domain includeSubdomains="false">127.0.0.1</domain>
        <domain includeSubdomains="false">localhost</domain>
    </domain-config>
</network-security-config>
NETSEC_EOF

  python3 - "$PKG_BASE/AndroidManifest.xml" "$PKG_BASE/src/com/overpulse/holo/shaders/HoloShaders.kt" <<'PY'
import sys
from pathlib import Path

manifest = Path(sys.argv[1])
text = manifest.read_text(encoding="utf-8")
if 'android.permission.INTERNET' not in text:
    anchor = '    <uses-permission android:name="android.permission.WRITE_SECURE_SETTINGS" />\n'
    if anchor not in text:
        raise SystemExit("manifest permission anchor missing")
    text = text.replace(anchor, anchor + '    <uses-permission android:name="android.permission.INTERNET" />\n', 1)
if 'android.permission.BLUR_WINDOWS' not in text:
    anchor = '    <uses-permission android:name="android.permission.WRITE_SECURE_SETTINGS" />\n'
    if anchor not in text:
        raise SystemExit("manifest permission anchor missing")
    text = text.replace(anchor, '    <uses-permission android:name="android.permission.BLUR_WINDOWS" />\n' + anchor, 1)
if 'android:networkSecurityConfig="@xml/network_security_config"' not in text:
    anchor = '        android:hardwareAccelerated="true">'
    if anchor not in text:
        raise SystemExit("manifest application anchor missing")
    text = text.replace(
        anchor,
        '        android:hardwareAccelerated="true"\n'
        '        android:networkSecurityConfig="@xml/network_security_config">',
        1,
    )
manifest.write_text(text, encoding="utf-8")

shaders = Path(sys.argv[2])
shader_text = shaders.read_text(encoding="utf-8")
if "androidx.annotation.RequiresApi" not in shader_text:
    shader_text = shader_text.replace(
        "import android.graphics.RuntimeShader\n",
        "import android.graphics.RuntimeShader\nimport android.os.Build\nimport androidx.annotation.RequiresApi\n",
        1,
    )
if "@RequiresApi(Build.VERSION_CODES.TIRAMISU)" not in shader_text:
    shader_text = shader_text.replace(
        "object HoloShaders {",
        "@RequiresApi(Build.VERSION_CODES.TIRAMISU)\nobject HoloShaders {",
        1,
    )
shaders.write_text(shader_text, encoding="utf-8")
PY
}

write_unified_mk() {
  log "Merging device/overpulse/common/overpulse_unified.mk..."
  local merge_helper="$HERE/tools/merge-unified-mk.py"
  [ -s "$merge_helper" ] || err "Missing repo file: tools/merge-unified-mk.py"
  local fragment
  fragment="$(mktemp)"
  cat <<'UNIFIEDMK_EOF' > "$fragment"
# Generated by overpulse-unified-master-upgrade.sh.
# Universal hardware auto-probe, PC compatibility config, and Play certification.
PRODUCT_COPY_FILES += \
    device/overpulse/common/bin/overpulse-ai-autoprobe:$(TARGET_COPY_OUT_SYSTEM_EXT)/bin/overpulse-ai-autoprobe \
    device/overpulse/common/bin/overpulse-ai-route:$(TARGET_COPY_OUT_SYSTEM_EXT)/bin/overpulse-ai-route \
    device/overpulse/common/bin/overpulse-pc-compat:$(TARGET_COPY_OUT_SYSTEM_EXT)/bin/overpulse-pc-compat \
    device/overpulse/common/bin/overpulse-play-certify:$(TARGET_COPY_OUT_SYSTEM_EXT)/bin/overpulse-play-certify \
    device/overpulse/common/init/init.overpulse.holo.rc:$(TARGET_COPY_OUT_SYSTEM)/etc/init/init.overpulse.holo.rc \
    device/overpulse/common/config/pc-compat.json:$(TARGET_COPY_OUT_SYSTEM)/etc/overpulse/pc-compat.json \
    device/overpulse/common/bin/overpulse-gaming-hud:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-gaming-hud \
    device/overpulse/common/bin/overpulse-ultron-advisor:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-ultron-advisor \
    device/overpulse/common/bin/overpulse-ultron-ask:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-ultron-ask \
    device/overpulse/common/bin/overpulse-ultron-audit:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-ultron-audit \
    device/overpulse/common/bin/overpulse-optimize:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-optimize \
    device/overpulse/common/bin/overpulse-pack-release:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-pack-release \
    device/overpulse/common/bin/overpulse-first-boot:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-first-boot \
    device/overpulse/common/config/gaming-hud.json:$(TARGET_COPY_OUT_SYSTEM)/etc/overpulse/gaming-hud.json \
    device/overpulse/common/config/desktop.json:$(TARGET_COPY_OUT_SYSTEM)/etc/overpulse/desktop.json \
    device/overpulse/common/ui/gaming-hud-overlay.html:$(TARGET_COPY_OUT_SYSTEM)/etc/overpulse/ui/gaming-hud-overlay.html
UNIFIEDMK_EOF
  python3 "$merge_helper" "$DEVICE_COMMON/overpulse_unified.mk" "$fragment"
  rm -f "$fragment"
  chmod 644 "$DEVICE_COMMON/overpulse_unified.mk"
}

wire_into_master_script() {
  local master="$AOSP_ROOT/overpulse-ai-gaming-master.sh"
  if [ -f "$master" ] && ! grep -q "Auto-injected by overpulse-unified-master-upgrade.sh" "$master"; then
    log "Hooking unified upgrade into existing overpulse-ai-gaming-master.sh..."
    cat <<'MASTERHOOK_EOF' >> "$master"
# --- Auto-injected by overpulse-unified-master-upgrade.sh ---
if [ -f "device/overpulse/common/overpulse_unified.mk" ]; then
    export OVERPULSE_UNIFIED_MASTER=1
fi
MASTERHOOK_EOF
  fi
}

validate_installation() {
  log "Validating generated unified master upgrade files..."
  local required=(
    "$PKG_BASE/Android.bp"
    "$PKG_BASE/AndroidManifest.xml"
    "$PKG_BASE/res/values/styles.xml"
    "$PKG_BASE/res/xml/network_security_config.xml"
    "$PKG_BASE/src/com/overpulse/holo/shaders/HoloShaders.kt"
    "$PKG_BASE/src/com/overpulse/holo/sensors/GyroParallaxController.kt"
    "$PKG_BASE/src/com/overpulse/holo/notify/HoloNotificationService.kt"
    "$PKG_BASE/src/com/overpulse/holo/companion/DraggableAiCompanionOrb.kt"
    "$PKG_BASE/src/com/overpulse/holo/companion/UltronOrbBridge.kt"
    "$PKG_BASE/src/com/overpulse/holo/launcher/OverPulseHoloLauncherActivity.kt"
    "$PKG_BASE/src/com/overpulse/holo/launcher/PcCompatBridge.kt"
    "$PKG_BASE/src/com/overpulse/holo/wizard/AiCharacterSetupActivity.kt"
    "$DEVICE_COMMON/bin/overpulse-ai-autoprobe"
    "$DEVICE_COMMON/bin/overpulse-ai-route"
    "$DEVICE_COMMON/bin/overpulse-pc-compat"
    "$DEVICE_COMMON/bin/overpulse-play-certify"
    "$DEVICE_COMMON/init/init.overpulse.holo.rc"
    "$DEVICE_COMMON/config/pc-compat.json"
    "$DEVICE_COMMON/config/release-keys.env.example"
    "$DEVICE_COMMON/bin/overpulse-gaming-hud"
    "$DEVICE_COMMON/bin/overpulse-ultron-advisor"
    "$DEVICE_COMMON/bin/overpulse-ultron-ask"
    "$DEVICE_COMMON/bin/overpulse-ultron-audit"
    "$DEVICE_COMMON/bin/overpulse-optimize"
    "$DEVICE_COMMON/bin/overpulse-pack-release"
    "$DEVICE_COMMON/bin/overpulse-first-boot"
    "$DEVICE_COMMON/config/gaming-hud.json"
    "$DEVICE_COMMON/config/desktop.json"
    "$DEVICE_COMMON/ui/gaming-hud-overlay.html"
    "$DEVICE_COMMON/overpulse_holo.mk"
    "$DEVICE_COMMON/overpulse_unified.mk"
    "$DEVICE_COMMON/permissions/privapp-permissions-overpulse-holo.xml"
    "$DEVICE_COMMON/overlay/frameworks/base/packages/SettingsProvider/res/values/defaults.xml"
  )
  local f
  for f in "${required[@]}"; do
    [ -s "$f" ] || err "Missing or empty file: $f"
  done

  sh -n "$DEVICE_COMMON/bin/overpulse-ai-autoprobe"
  bash -n "$DEVICE_COMMON/bin/overpulse-ai-route"
  bash -n "$DEVICE_COMMON/bin/overpulse-pc-compat"
  bash -n "$DEVICE_COMMON/bin/overpulse-play-certify"
  bash -n "$DEVICE_COMMON/bin/overpulse-gaming-hud"
  bash -n "$DEVICE_COMMON/bin/overpulse-ultron-advisor"
  bash -n "$DEVICE_COMMON/bin/overpulse-ultron-ask"
  bash -n "$DEVICE_COMMON/bin/overpulse-ultron-audit"
  bash -n "$DEVICE_COMMON/bin/overpulse-optimize"
  bash -n "$DEVICE_COMMON/bin/overpulse-pack-release"
  bash -n "$DEVICE_COMMON/bin/overpulse-first-boot"
  python3 - "$DEVICE_COMMON/config/gaming-hud.json" <<'PY'
import json, sys
hud = json.load(open(sys.argv[1], encoding="utf-8"))
if hud.get("schema") != "overpulse-gaming-hud-v2":
    raise SystemExit("invalid gaming-hud.json schema")
for key in ("android", "pc", "telemetry"):
    if not isinstance(hud.get(key), dict):
        raise SystemExit(f"missing gaming-hud.json section: {key}")
PY
  python3 - "$DEVICE_COMMON/config/desktop.json" <<'PY'
import json, sys
desktop = json.load(open(sys.argv[1], encoding="utf-8"))
if desktop.get("schema") != "overpulse-desktop-v1":
    raise SystemExit("invalid desktop.json schema")
for key in ("toggles", "notifications", "schedule", "windows"):
    if not isinstance(desktop.get(key), (dict, list)):
        raise SystemExit(f"missing desktop.json section: {key}")
PY
  if grep -q 'pkill' "$DEVICE_COMMON/bin/overpulse-ai-autoprobe"; then
    err "Auto-probe must not use pkill."
  fi

  if [ "$SKIP_USER_SPACE" != "1" ]; then
    local user_files=(
      "$USER_BIN/overpulse-ai-autoprobe"
      "$USER_BIN/overpulse-ai-route"
      "$USER_BIN/overpulse-pc-compat"
      "$USER_BIN/overpulse-play-certify"
      "$USER_CFG/cloud-keys.env"
      "$USER_AICORE/slots.json"
      "$USER_CFG/pc-compat.json"
      "$USER_CFG/play-certification.json"
      "$USER_BIN/overpulse-gaming-hud"
      "$USER_BIN/overpulse-ultron-advisor"
      "$USER_BIN/overpulse-ultron-ask"
      "$USER_BIN/overpulse-ultron-audit"
      "$USER_BIN/overpulse-optimize"
      "$USER_BIN/overpulse-pack-release"
      "$USER_CFG/gaming-hud.json"
      "$USER_CFG/desktop.json"
      "$USER_CFG/gaming-hud-overlay.html"
    )
    for f in "${user_files[@]}"; do
      [ -s "$f" ] || err "Missing or empty user-space file: $f"
    done
    bash -n "$USER_BIN/overpulse-ai-route"
    bash -n "$USER_BIN/overpulse-pc-compat"
    bash -n "$USER_BIN/overpulse-gaming-hud"
    bash -n "$USER_BIN/overpulse-ultron-advisor"
    bash -n "$USER_BIN/overpulse-ultron-ask"
    bash -n "$USER_BIN/overpulse-ultron-audit"
    bash -n "$USER_BIN/overpulse-optimize"
    bash -n "$USER_BIN/overpulse-pack-release"
  fi

  python3 - \
    "$DEVICE_COMMON/config/pc-compat.json" \
    "$PKG_BASE/AndroidManifest.xml" \
    "$PKG_BASE/res/values/styles.xml" \
    "$PKG_BASE/res/xml/network_security_config.xml" \
    "$USER_AICORE/slots.json" \
    "$USER_CFG/cloud-keys.env" "$SKIP_USER_SPACE" <<'PY'
import json
import stat
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

data = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
if not isinstance(data, dict):
    raise SystemExit(f"invalid JSON object: {sys.argv[1]}")
for path in sys.argv[2:5]:
    ET.parse(path)
slots_path = Path(sys.argv[5])
keys_path = Path(sys.argv[6])
skip_user = sys.argv[7] == "1"
if not skip_user:
    slots = json.loads(slots_path.read_text(encoding="utf-8"))
    chain = slots.get("failover_chain")
    expected = ["command", "groq_fast", "gemini_flash", "openrouter_free"]
    if chain != expected:
        raise SystemExit(f"invalid failover_chain: {chain!r}")
    for name in expected:
        if not isinstance(slots.get("slots", {}).get(name), dict):
            raise SystemExit(f"missing AI slot: {name}")
    mode = stat.S_IMODE(keys_path.stat().st_mode)
    if mode & 0o077:
        raise SystemExit(f"cloud-keys.env mode {oct(mode)} is not private")
PY
  grep -qF 'overpulse-ai-route' "$DEVICE_COMMON/overpulse_unified.mk" || err "overpulse_unified.mk misses overpulse-ai-route."
  grep -qF 'overpulse-gaming-hud' "$DEVICE_COMMON/overpulse_unified.mk" || err "overpulse_unified.mk misses overpulse-gaming-hud."
  grep -qF 'gaming-hud-overlay.html' "$DEVICE_COMMON/overpulse_unified.mk" || err "overpulse_unified.mk misses gaming-hud-overlay.html."
  grep -qF 'overpulse-first-boot' "$DEVICE_COMMON/overpulse_unified.mk" || err "overpulse_unified.mk misses overpulse-first-boot."
  grep -qF 'overpulse-ultron-audit' "$DEVICE_COMMON/overpulse_unified.mk" || err "overpulse_unified.mk misses overpulse-ultron-audit."
  grep -qF 'overpulse-optimize' "$DEVICE_COMMON/overpulse_unified.mk" || err "overpulse_unified.mk misses overpulse-optimize."
  grep -qF 'overpulse-pack-release' "$DEVICE_COMMON/overpulse_unified.mk" || err "overpulse_unified.mk misses overpulse-pack-release."
  if find "$DEVICE_COMMON" -name 'play-certification.json' -o -name 'cloud-keys.env' | grep -q .; then
    err "secret-named file staged in AOSP device tree."
  fi
  if grep -qF 'play-certification.json:' "$DEVICE_COMMON/overpulse_unified.mk"; then
    err "overpulse_unified.mk must not stage play-certification.json."
  fi
  grep -qF 'android.permission.BLUR_WINDOWS' "$PKG_BASE/AndroidManifest.xml" || err "AndroidManifest.xml misses BLUR_WINDOWS."
  grep -qF 'android.permission.BLUR_WINDOWS' "$DEVICE_COMMON/permissions/privapp-permissions-overpulse-holo.xml" || err "privapp permissions miss BLUR_WINDOWS."
  grep -qF 'enabled_notification_listeners' "$PKG_BASE/src/com/overpulse/holo/wizard/AiCharacterSetupActivity.kt" || err "setup wizard misses notification listener enabling."
  grep -qF 'Intent.CATEGORY_HOME' "$PKG_BASE/src/com/overpulse/holo/wizard/AiCharacterSetupActivity.kt" || err "setup wizard misses HOME launch."

  log "Validation passed! Auto-probe, Ultron orb, AI failover router, PC compat bridge, Gaming HUD, and Play keys audit are ready."
}

main() {
  run_holo_base
  create_directories
  write_universal_autoprobe
  write_free_cloud_slots_and_keys
  write_ultron_bridge
  write_pc_compat_bridge
  write_play_certification
  write_gaming_hud
  write_userspace_clis
  stage_system_payload
  patch_manifest_and_network
  write_unified_mk
  wire_into_master_script
  validate_installation
  log 'Done! Inherit device/overpulse/common/overpulse_holo.mk and device/overpulse/common/overpulse_unified.mk in your device.mk.'
}

main "$@"
