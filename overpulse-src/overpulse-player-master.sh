#!/usr/bin/env bash
# ==============================================================================
# OverPulse OS - OverPulsePlayer Master AOSP Injection & Validation Script
# Target: AOSP android-latest-release (Android 17 QPR2) / OverPulse OS Mobile
# Package: com.overpulse.player (OverPulsePlayer)
# Modes:
#   ./overpulse-player-master.sh                 # Write module, wire, validate
#   ./overpulse-player-master.sh --patch-only    # Write module + wire, validate
#   ./overpulse-player-master.sh --ci-validate   # Read-only validation only
# ==============================================================================
set -euo pipefail

AOSP_ROOT="${AOSP_ROOT:-.}"
PATCH_ONLY=0
CI_VALIDATE=0

usage() {
  cat <<'USAGE_EOF'
Usage: overpulse-player-master.sh [apply|--patch-only|--ci-validate|--help]

  (no option)   Generate packages/apps/OverPulsePlayer, add OverPulsePlayer
                to the active OverPulse product makefile, and validate XML,
                Android.bp, and Kotlin sources.
  --patch-only  Write module files and wire the product makefile only; does
                not run any extra product build step. Validation still runs.
  --ci-validate Read-only validation of an existing module and product wiring.
  -h, --help    Show this help.
Environment: AOSP_ROOT (default .), OVERPULSE_PRODUCT_MK, OVERPULSE_PLAYER_FFMPEG
  (auto|1|0, default auto).
USAGE_EOF
}

for arg in "$@"; do
  case "$arg" in
    apply) ;;
    --patch-only) PATCH_ONLY=1 ;;
    --ci-validate) CI_VALIDATE=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $arg" >&2; usage >&2; exit 2 ;;
  esac
done

log() { printf '[OverPulse Player] %s\n' "$*"; }
warn() { printf '[OverPulse Player][WARN] %s\n' "$*" >&2; }
err() { printf '[OverPulse Player][ERROR] %s\n' "$*" >&2; exit 1; }

[ -d "$AOSP_ROOT" ] || err "AOSP_ROOT does not exist: $AOSP_ROOT"
MODULE_DIR="$AOSP_ROOT/packages/apps/OverPulsePlayer"
SRC_DIR="$MODULE_DIR/src/com/overpulse/player"
RES_VALUES="$MODULE_DIR/res/values"
RES_DRAWABLE="$MODULE_DIR/res/drawable"

atomic_write() {
  local target="$1" mode="${2:-0644}"
  mkdir -p "$(dirname "$target")"
  local tmp="${target}.tmp.$$.${RANDOM}"
  cat > "$tmp"
  chmod "$mode" "$tmp"
  if [ -f "$target" ] && cmp -s "$tmp" "$target"; then
    rm -f "$tmp"
    chmod "$mode" "$target" 2>/dev/null || true
  else
    mv -f "$tmp" "$target"
  fi
}

detect_ffmpeg_decoder() {
  local setting="${OVERPULSE_PLAYER_FFMPEG:-auto}"
  case "$setting" in
    1|true|yes|on) echo "androidx.media3_media3-decoder-ffmpeg"; return 0 ;;
    0|false|no|off) return 0 ;;
  esac
  local d
  for d in \
    "$AOSP_ROOT/packages/modules/Media3" \
    "$AOSP_ROOT/packages/modules/Media" \
    "$AOSP_ROOT/external/media3" \
    "$AOSP_ROOT/external/androidx/media3" \
    "$AOSP_ROOT/packages/apps/Media3"; do
    if [ -d "$d" ] && grep -R -qF 'name: "androidx.media3_media3-decoder-ffmpeg"' "$d" --include=Android.bp 2>/dev/null; then
      echo "androidx.media3_media3-decoder-ffmpeg"
      return 0
    fi
  done
  return 0
}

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
      ! -name '*_player.mk' ! -name '*.bak' 2>/dev/null | LC_ALL=C sort)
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
      ! -name '*_player.mk' ! -name '*.bak' 2>/dev/null | LC_ALL=C sort)
  fi
  return 0
}

wire_product_makefiles() {
  local wired=0 mk
  while IFS= read -r mk; do
    [ -n "$mk" ] || continue
    if grep -qE '(^|[[:space:]])OverPulsePlayer([[:space:]\\]|$)' "$mk"; then
      log "OverPulsePlayer already listed in ${mk#$AOSP_ROOT/}"
      wired=$((wired + 1))
      continue
    fi
    [ -f "$mk.bak" ] || cp -p "$mk" "$mk.bak"
    printf '\n# Added by overpulse-player-master.sh\nPRODUCT_PACKAGES += OverPulsePlayer\n' >> "$mk"
    log "added OverPulsePlayer to ${mk#$AOSP_ROOT/}"
    wired=$((wired + 1))
  done < <(find_product_makefiles)
  if [ "$wired" -eq 0 ]; then
    local common_mk="$AOSP_ROOT/device/overpulse/common/overpulse_player.mk"
    atomic_write "$common_mk" 0644 <<'PLAYER_MK_EOF'
# Generated by overpulse-player-master.sh.
PRODUCT_PACKAGES += OverPulsePlayer
PLAYER_MK_EOF
    local arm64_mk="$AOSP_ROOT/device/overpulse/arm64/overpulse_arm64.mk"
    if [ -f "$arm64_mk" ] && ! grep -qF 'inherit-product, device/overpulse/common/overpulse_player.mk' "$arm64_mk"; then
      [ -f "$arm64_mk.bak" ] || cp -p "$arm64_mk" "$arm64_mk.bak"
      printf '\n# Added by overpulse-player-master.sh\n$(call inherit-product, device/overpulse/common/overpulse_player.mk)\n' >> "$arm64_mk"
      log "inherited device/overpulse/common/overpulse_player.mk from device/overpulse/arm64/overpulse_arm64.mk"
    fi
    log "created device/overpulse/common/overpulse_player.mk"
  fi
}

write_module_files() {
  log "writing OverPulsePlayer module at $MODULE_DIR"

  {
    cat <<'BP_EOF'
android_app {
    name: "OverPulsePlayer",
    package_name: "com.overpulse.player",
    srcs: ["src/**/*.kt"],
    resource_dirs: ["res"],
    manifest: "AndroidManifest.xml",
    platform_apis: true,
    privileged: true,
    certificate: "platform",
    optimize: {
        enabled: false,
    },
    static_libs: [
        "kotlin-stdlib",
        "androidx.core_core-ktx",
        "androidx.activity_activity-ktx",
        "androidx.activity_activity-compose",
        "androidx.lifecycle_lifecycle-runtime-ktx",
        "androidx.compose.runtime_runtime",
        "androidx.compose.ui_ui",
        "androidx.compose.ui_ui-graphics",
        "androidx.compose.foundation_foundation",
        "androidx.compose.material3_material3",
        "androidx.media3_media3-common",
        "androidx.media3_media3-exoplayer",
        "androidx.media3_media3-ui",
        "androidx.media3_media3-ui-compose",
        "androidx.media3_media3-session",
        "androidx.media3_media3-datasource",
        "androidx.datastore_datastore-preferences",
BP_EOF
    if [ -n "$FFMPEG_LIB" ]; then
      printf '        "%s",\n' "$FFMPEG_LIB"
    fi
    cat <<'BP_EOF'
    ],
    // media3-decoder-ffmpeg is added only when the AOSP tree provides it.
    // ExoPlayer falls back to platform MediaCodec and software audio decoders.
}
BP_EOF
  } | atomic_write "$MODULE_DIR/Android.bp" 0644

  atomic_write "$MODULE_DIR/AndroidManifest.xml" 0644 <<'MANIFEST_EOF'
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    package="com.overpulse.player">

    <uses-permission android:name="android.permission.READ_MEDIA_VIDEO" />
    <uses-permission
        android:name="android.permission.READ_EXTERNAL_STORAGE"
        android:maxSdkVersion="32" />
    <uses-permission android:name="android.permission.FOREGROUND_SERVICE" />
    <uses-permission android:name="android.permission.FOREGROUND_SERVICE_MEDIA_PLAYBACK" />
    <uses-permission android:name="android.permission.POST_NOTIFICATIONS" />

    <uses-feature
        android:name="android.software.picture_in_picture"
        android:required="false" />

    <application
        android:allowBackup="false"
        android:hardwareAccelerated="true"
        android:icon="@drawable/ic_overpulse_player"
        android:label="@string/app_name"
        android:largeHeap="true"
        android:supportsRtl="true"
        android:theme="@style/Theme.OverPulsePlayer"
        android:usesCleartextTraffic="true">

        <activity
            android:name=".MainActivity"
            android:configChanges="screenSize|smallestScreenSize|screenLayout|orientation|keyboardHidden|uiMode"
            android:exported="true"
            android:launchMode="singleTask"
            android:resizeableActivity="true"
            android:screenOrientation="unspecified"
            android:supportsPictureInPicture="true"
            android:theme="@style/Theme.OverPulsePlayer"
            android:windowSoftInputMode="adjustResize">

            <intent-filter>
                <action android:name="android.intent.action.MAIN" />
                <category android:name="android.intent.category.LAUNCHER" />
            </intent-filter>

            <intent-filter android:priority="1000">
                <action android:name="android.intent.action.VIEW" />
                <category android:name="android.intent.category.DEFAULT" />
                <category android:name="android.intent.category.BROWSABLE" />
                <data android:scheme="file" />
                <data android:scheme="content" />
                <data android:scheme="http" />
                <data android:scheme="https" />
                <data android:mimeType="video/*" />
                <data android:mimeType="application/x-mpegURL" />
                <data android:mimeType="application/vnd.apple.mpegurl" />
                <data android:mimeType="application/dash+xml" />
                <data android:mimeType="application/vnd.ms-sstr+xml" />
            </intent-filter>

            <intent-filter android:priority="900">
                <action android:name="android.intent.action.VIEW" />
                <category android:name="android.intent.category.DEFAULT" />
                <category android:name="android.intent.category.BROWSABLE" />
                <data android:scheme="file" />
                <data android:scheme="content" />
                <data android:scheme="http" />
                <data android:scheme="https" />
                <data android:pathPattern=".*\\.mp4" />
                <data android:pathPattern=".*\\.mkv" />
                <data android:pathPattern=".*\\.webm" />
                <data android:pathPattern=".*\\.mov" />
                <data android:pathPattern=".*\\.avi" />
                <data android:pathPattern=".*\\.ts" />
                <data android:pathPattern=".*\\.m3u8" />
                <data android:pathPattern=".*\\.mpd" />
            </intent-filter>
        </activity>

        <receiver
            android:name=".MediaActionReceiver"
            android:exported="false">
            <intent-filter>
                <action android:name="com.overpulse.player.action.TOGGLE_PLAY" />
                <action android:name="com.overpulse.player.action.SEEK_BACK" />
                <action android:name="com.overpulse.player.action.SEEK_FORWARD" />
            </intent-filter>
        </receiver>
    </application>
</manifest>
MANIFEST_EOF

  atomic_write "$RES_VALUES/strings.xml" 0644 <<'STRINGS_EOF'
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <string name="app_name">OverPulse Player</string>
    <string name="media_hub_subtitle">Holographic Media Hub</string>
    <string name="continue_watching">Continue Watching</string>
    <string name="library_title">OVERPULSE PLAYER</string>
</resources>
STRINGS_EOF

  atomic_write "$RES_VALUES/colors.xml" 0644 <<'COLORS_EOF'
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <color name="op_obsidian">#000000</color>
    <color name="op_glass">#0A0E17</color>
    <color name="op_cyan">#00F0FF</color>
    <color name="op_violet">#9D4EDD</color>
    <color name="op_ice">#E8F7FF</color>
</resources>
COLORS_EOF

  atomic_write "$RES_VALUES/themes.xml" 0644 <<'THEMES_EOF'
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <style name="Theme.OverPulsePlayer" parent="@android:style/Theme.Material.NoActionBar">
        <item name="android:windowBackground">@android:color/black</item>
        <item name="android:colorBackground">@android:color/black</item>
        <item name="android:windowNoTitle">true</item>
        <item name="android:windowDisablePreview">true</item>
        <item name="android:windowLayoutInDisplayCutoutMode">shortEdges</item>
        <item name="android:statusBarColor">@android:color/black</item>
        <item name="android:navigationBarColor">@android:color/black</item>
        <item name="android:windowLightStatusBar">false</item>
        <item name="android:windowActionModeOverlay">true</item>
    </style>
</resources>
THEMES_EOF

  atomic_write "$RES_DRAWABLE/ic_overpulse_player.xml" 0644 <<'ICON_EOF'
<?xml version="1.0" encoding="utf-8"?>
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="108dp"
    android:height="108dp"
    android:viewportWidth="108"
    android:viewportHeight="108">
    <path
        android:fillColor="#000000"
        android:pathData="M0,0h108v108h-108z" />
    <path
        android:fillColor="#0A0E17"
        android:pathData="M54,8a46,46 0,1 0,0 92a46,46 0,1 0,0 -92z" />
    <path
        android:fillColor="#00000000"
        android:strokeColor="#00F0FF"
        android:strokeWidth="3"
        android:pathData="M54,10a44,44 0,1 0,0 88a44,44 0,1 0,0 -88z" />
    <path
        android:fillColor="#9D4EDD"
        android:pathData="M44,34L78,54L44,74Z" />
    <path
        android:fillColor="#00F0FF"
        android:pathData="M44,34L78,54L44,58Z" />
</vector>
ICON_EOF

  atomic_write "$SRC_DIR/Theme.kt" 0644 <<'THEME_KT'
package com.overpulse.player

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp

object OverPulseColors {
    val Obsidian = Color(0xFF000000)
    val Glass = Color(0xFF0A0E17)
    val GlassScrim = Color(0xAD0A0E17)
    val Cyan = Color(0xFF00F0FF)
    val Violet = Color(0xFF9D4EDD)
    val Ice = Color(0xFFE8F7FF)
    val Dim = Color(0xFF8BA0B8)
    val Danger = Color(0xFFFF5C8A)
    val GlassAlpha = 0.68f
    val AccentGradient = listOf(Cyan, Violet)
}

private val OverPulseColorScheme = darkColorScheme(
    primary = OverPulseColors.Cyan,
    onPrimary = OverPulseColors.Obsidian,
    primaryContainer = OverPulseColors.Violet,
    onPrimaryContainer = OverPulseColors.Ice,
    secondary = OverPulseColors.Violet,
    onSecondary = OverPulseColors.Ice,
    background = OverPulseColors.Obsidian,
    onBackground = OverPulseColors.Ice,
    surface = OverPulseColors.Glass,
    onSurface = OverPulseColors.Ice,
    surfaceVariant = Color(0xFF131A2A),
    onSurfaceVariant = OverPulseColors.Dim,
    error = OverPulseColors.Danger,
    onError = OverPulseColors.Ice,
)

private val OverPulseTypography = Typography(
    headlineSmall = TextStyle(fontWeight = FontWeight.Black, fontSize = 22.sp, letterSpacing = 0.5.sp),
    titleMedium = TextStyle(fontWeight = FontWeight.ExtraBold, fontSize = 15.sp, letterSpacing = 0.4.sp),
    titleSmall = TextStyle(fontWeight = FontWeight.Bold, fontSize = 13.sp),
    bodyMedium = TextStyle(fontWeight = FontWeight.Medium, fontSize = 13.sp, lineHeight = 18.sp),
    bodySmall = TextStyle(fontWeight = FontWeight.Medium, fontSize = 11.sp, lineHeight = 15.sp),
    labelSmall = TextStyle(fontWeight = FontWeight.ExtraBold, fontSize = 10.sp, letterSpacing = 0.8.sp),
)

@Composable
fun OverPulsePlayerTheme(content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme = OverPulseColorScheme,
        typography = OverPulseTypography,
        content = content,
    )
}
THEME_KT
  atomic_write "$SRC_DIR/OverPulsePlayerEngine.kt" 0644 <<'ENGINE_KT'
package com.overpulse.player

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.ActivityInfo
import android.media.AudioManager
import android.media.MediaCodecList
import android.media.audiofx.DynamicsProcessing
import android.net.Uri
import android.os.Build
import android.view.Display
import android.view.WindowManager
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.geometry.Offset
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.common.VideoSize
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.session.MediaSession
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import java.util.Locale
import kotlin.math.abs
import kotlin.math.roundToInt

data class SocProfile(
    val vendor: String,
    val gpu: String,
    val hardwareMimeTypes: Set<String>,
    val supportsHdr10: Boolean,
    val supportsHdr10Plus: Boolean,
    val supportsDolbyVision: Boolean,
)

data class ResumeEntry(
    val uri: String,
    val title: String,
    val positionMs: Long,
    val durationMs: Long,
    val updatedAt: Long,
)

data class AudioTrackChoice(val index: Int, val label: String, val selected: Boolean)
data class SubtitleTrackChoice(val index: Int, val label: String, val selected: Boolean)

enum class VideoResizeMode(val label: String) {
    FIT("FIT"),
    FILL("FILL/CROP"),
    FREE("FREE ZOOM"),
}

enum class OrientationMode(val label: String) {
    AUTO("AUTO"),
    LANDSCAPE("LANDSCAPE"),
    PORTRAIT("PORTRAIT"),
}

private val Context.playerResumeStore: DataStore<Preferences> by preferencesDataStore(name = "overpulse_player_resume")
private val RESUME_KEY = stringPreferencesKey("resume_entries_v1")

const val ACTION_MEDIA_METADATA_UPDATE = "com.overpulse.action.MEDIA_METADATA_UPDATE"

class OverPulsePlayerEngine(context: Context) {
    private val appContext = context.applicationContext
    private val mainScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val resumeStore: DataStore<Preferences> = appContext.playerResumeStore
    private var tickerJob: Job? = null
    private var released = false
    private var preBoostSpeed = 1.0f
    private var nightModeEffect: DynamicsProcessing? = null

    val socProfile: SocProfile = probeSocProfile(appContext)
    val audioManager: AudioManager? = appContext.getSystemService(Context.AUDIO_SERVICE) as? AudioManager

    var playbackState by mutableStateOf(Player.STATE_IDLE); private set
    var isPlaying by mutableStateOf(false); private set
    var durationMs by mutableStateOf(0L); private set
    var positionMs by mutableStateOf(0L); private set
    var bufferedMs by mutableStateOf(0L); private set
    var videoWidth by mutableStateOf(0); private set
    var videoHeight by mutableStateOf(0); private set
    var videoFrameRate by mutableStateOf(30f); private set
    var activeVideoCodec by mutableStateOf("H.264 / HEVC"); private set
    var activeAudioCodec by mutableStateOf("AAC"); private set
    var isHdr by mutableStateOf(false); private set
    var hdrType by mutableStateOf("SDR"); private set
    var bitrateBps by mutableStateOf(0L); private set
    var errorMessage by mutableStateOf<String?>(null); private set
    var currentUri by mutableStateOf<Uri?>(null); private set
    var currentTitle by mutableStateOf("OverPulse Player"); private set
    var currentSpeed by mutableStateOf(1.0f); private set
    var boostActive by mutableStateOf(false); private set
    var resizeMode by mutableStateOf(VideoResizeMode.FIT); private set
    var orientationMode by mutableStateOf(OrientationMode.AUTO); private set
    var zoomScale by mutableStateOf(1f); private set
    var panX by mutableStateOf(0f); private set
    var panY by mutableStateOf(0f); private set
    var nightMode by mutableStateOf(false); private set
    var timeDelta by mutableStateOf(false); private set
    var externalSubtitleUri by mutableStateOf<Uri?>(null); private set
    private var externalSubtitleMime: String? = null
    var audioTracks by mutableStateOf<List<AudioTrackChoice>>(emptyList()); private set
    var subtitleTracks by mutableStateOf<List<SubtitleTrackChoice>>(emptyList()); private set

    var hudVisible by mutableStateOf(true); private set
    var hudInteractionNonce by mutableStateOf(0L); private set
    var touchLocked by mutableStateOf(false); private set
    var scrubTargetMs by mutableStateOf<Long?>(null); private set
    var brightnessIndicator by mutableStateOf<Float?>(null); private set
    var volumeIndicator by mutableStateOf<Float?>(null); private set
    var seekRippleDirection by mutableStateOf(0); private set
    var seekRippleNonce by mutableStateOf(0L); private set
    private var scrubBaseMs = 0L

    val player: ExoPlayer = ExoPlayer.Builder(appContext)
        .setRenderersFactory(
            DefaultRenderersFactory(appContext)
                .setExtensionRendererMode(DefaultRenderersFactory.EXTENSION_RENDERER_MODE_ON)
                .setEnableDecoderFallback(true),
        )
        .setAudioAttributes(
            AudioAttributes.Builder()
                .setUsage(C.USAGE_MEDIA)
                .setContentType(C.AUDIO_CONTENT_TYPE_MOVIE)
                .build(),
            true,
        )
        .setHandleAudioBecomingNoisy(true)
        .setWakeMode(C.WAKE_MODE_LOCAL)
        .build()

    val mediaSession: MediaSession = MediaSession.Builder(appContext, player)
        .setId("OverPulsePlayer")
        .build()

    private val playerListener = object : Player.Listener {
        override fun onPlaybackStateChanged(state: Int) {
            playbackState = state
            if (state == Player.STATE_READY) {
                val d = player.duration
                if (d > 0L) durationMs = d
            }
            if (state == Player.STATE_ENDED) {
                isPlaying = false
                persistPositionAsync()
            }
            broadcastMetadata()
        }

        override fun onIsPlayingChanged(playing: Boolean) {
            isPlaying = playing
            if (playing) {
                showHud()
            } else {
                persistPositionAsync()
            }
            broadcastMetadata()
        }

        override fun onPlayerError(error: PlaybackException) {
            errorMessage = "${error.errorCodeName}: ${error.message ?: "Playback error"}"
            isPlaying = false
            broadcastMetadata()
        }

        override fun onVideoSizeChanged(videoSize: VideoSize) {
            if (videoSize.width > 0) videoWidth = videoSize.width
            if (videoSize.height > 0) videoHeight = videoSize.height
            broadcastMetadata()
        }

        override fun onTracksChanged(tracks: Tracks) {
            updateFromTracks(tracks)
        }
    }

    init {
        player.addListener(playerListener)
        tickerJob = mainScope.launch {
            var lastPersist = 0L
            while (isActive) {
                val current = player.currentPosition.coerceAtLeast(0L)
                positionMs = current
                bufferedMs = player.bufferedPosition.coerceAtLeast(0L)
                val total = player.duration
                if (total > 0L) durationMs = total
                if (player.isPlaying && current - lastPersist >= 10_000L) {
                    lastPersist = current
                    persistPositionAsync()
                }
                delay(200L)
            }
        }
    }

ENGINE_KT

  cat <<'ENGINE_KT2' >> "$SRC_DIR/OverPulsePlayerEngine.kt"
    private fun updateFromTracks(tracks: Tracks) {
        val videoGroup = tracks.groups.firstOrNull { it.type == C.TRACK_TYPE_VIDEO && it.length > 0 }
        if (videoGroup != null) {
            val selected = (0 until videoGroup.length).firstOrNull { videoGroup.isTrackSelected(it) } ?: 0
            val format = videoGroup.getTrackFormat(selected)
            activeVideoCodec = codecLabel(format)
            if (format.width > 0) videoWidth = format.width
            if (format.height > 0) videoHeight = format.height
            if (format.frameRate > 0f) videoFrameRate = format.frameRate
            if (format.bitrate > 0) bitrateBps = format.bitrate.toLong()
            hdrType = hdrLabel(format)
            isHdr = hdrType != "SDR"
        }
        val audioGroup = tracks.groups.firstOrNull { it.type == C.TRACK_TYPE_AUDIO && it.length > 0 }
        if (audioGroup != null) {
            val selected = (0 until audioGroup.length).firstOrNull { audioGroup.isTrackSelected(it) } ?: 0
            val format = audioGroup.getTrackFormat(selected)
            activeAudioCodec = codecLabel(format)
            if (format.bitrate > 0 && bitrateBps == 0L) bitrateBps = format.bitrate.toLong()
        }
        refreshTrackChoices(tracks)
        broadcastMetadata()
    }

    private fun refreshTrackChoices(tracks: Tracks) {
        val audio = mutableListOf<AudioTrackChoice>()
        val subtitles = mutableListOf<SubtitleTrackChoice>()
        var audioIndex = 0
        var subtitleIndex = 0
        for (group in tracks.groups) {
            if (group.type == C.TRACK_TYPE_AUDIO) {
                for (i in 0 until group.length) {
                    val format = group.getTrackFormat(i)
                    val label = format.label ?: format.language ?: format.sampleMimeType ?: "Audio ${audioIndex + 1}"
                    audio.add(AudioTrackChoice(audioIndex, label, group.isTrackSelected(i)))
                    audioIndex++
                }
            } else if (group.type == C.TRACK_TYPE_TEXT) {
                for (i in 0 until group.length) {
                    val format = group.getTrackFormat(i)
                    val label = format.label ?: format.language ?: format.sampleMimeType ?: "Subtitle ${subtitleIndex + 1}"
                    subtitles.add(SubtitleTrackChoice(subtitleIndex, label, group.isTrackSelected(i)))
                    subtitleIndex++
                }
            }
        }
        audioTracks = audio
        subtitleTracks = subtitles
    }

    fun selectAudioTrack(index: Int) {
        val groups = player.currentTracks.groups.filter { it.type == C.TRACK_TYPE_AUDIO && it.length > 0 }
        var remaining = index
        for (group in groups) {
            if (remaining < group.length) {
                player.trackSelectionParameters = player.trackSelectionParameters.buildUpon()
                    .clearOverridesOfType(C.TRACK_TYPE_AUDIO)
                    .setOverrideForType(TrackSelectionOverride(group.mediaTrackGroup, remaining))
                    .build()
                refreshTrackChoices(player.currentTracks)
                showHud()
                return
            }
            remaining -= group.length
        }
    }

    fun selectSubtitleTrack(index: Int) {
        val groups = player.currentTracks.groups.filter { it.type == C.TRACK_TYPE_TEXT && it.length > 0 }
        var remaining = index
        for (group in groups) {
            if (remaining < group.length) {
                player.trackSelectionParameters = player.trackSelectionParameters.buildUpon()
                    .clearOverridesOfType(C.TRACK_TYPE_TEXT)
                    .setOverrideForType(TrackSelectionOverride(group.mediaTrackGroup, remaining))
                    .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
                    .build()
                refreshTrackChoices(player.currentTracks)
                showHud()
                return
            }
            remaining -= group.length
        }
    }

    fun disableSubtitles() {
        player.trackSelectionParameters = player.trackSelectionParameters.buildUpon()
            .clearOverridesOfType(C.TRACK_TYPE_TEXT)
            .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true)
            .build()
        refreshTrackChoices(player.currentTracks)
        showHud()
    }

    fun setExternalSubtitle(uri: Uri) {
        runCatching {
            appContext.contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        externalSubtitleUri = uri
        externalSubtitleMime = subtitleMime(uri)
        reloadWithSubtitle(uri)
        showHud()
    }

    fun clearExternalSubtitle() {
        externalSubtitleUri = null
        externalSubtitleMime = null
        reloadWithSubtitle(null)
        showHud()
    }

    private fun reloadWithSubtitle(subtitle: Uri?) {
        val source = currentUri ?: return
        val resumeAt = player.currentPosition.coerceAtLeast(0L)
        val wasPlaying = player.playWhenReady || player.isPlaying
        player.setMediaItem(buildMediaItem(source, currentTitle, subtitle))
        player.seekTo(resumeAt)
        player.prepare()
        player.playWhenReady = wasPlaying
    }

    private fun buildMediaItem(uri: Uri, title: String, subtitle: Uri?): MediaItem {
        val builder = MediaItem.Builder()
            .setUri(uri)
            .setMediaMetadata(MediaMetadata.Builder().setTitle(title).build())
        if (subtitle != null) {
            val mime = externalSubtitleMime ?: subtitleMime(subtitle)
            val config = MediaItem.SubtitleConfiguration.Builder(subtitle)
                .setMimeType(mime)
                .setLanguage("und")
                .build()
            builder.setSubtitleConfigurations(listOf(config))
        }
        return builder.build()
    }

    private fun subtitleMime(uri: Uri): String {
        val name = (uri.lastPathSegment ?: uri.toString()).lowercase(Locale.US)
        return when {
            name.endsWith(".vtt") -> "text/vtt"
            name.endsWith(".ass") || name.endsWith(".ssa") -> "text/x-ssa"
            else -> "application/x-subrip"
        }
    }

    fun prepare(
        uri: Uri,
        title: String?,
        playWhenReady: Boolean = true,
        startPositionMs: Long? = null,
    ) {
        errorMessage = null
        externalSubtitleUri = null
        externalSubtitleMime = null
        currentUri = uri
        currentTitle = title?.takeIf { it.isNotBlank() }
            ?: uri.lastPathSegment?.substringAfterLast('/')?.takeIf { it.isNotBlank() }
            ?: "OverPulse Player"
        val item = buildMediaItem(uri, currentTitle, null)
        player.setMediaItem(item)
        mainScope.launch {
            val resumeAt = if (startPositionMs != null && startPositionMs > 0L) {
                startPositionMs
            } else {
                loadResumePosition(uri)
            }
            if (resumeAt > 0L) player.seekTo(resumeAt)
            player.prepare()
            player.playWhenReady = playWhenReady
            positionMs = resumeAt.coerceAtLeast(0L)
            matchDisplayRefreshRateOnPrepare()
        }
    }

    private fun matchDisplayRefreshRateOnPrepare() {
        broadcastMetadata()
    }

    fun togglePlayPause() {
        if (player.isPlaying) {
            player.pause()
        } else {
            if (player.playbackState == Player.STATE_ENDED) player.seekTo(0L)
            player.play()
        }
        showHud()
    }

    fun seekBy(deltaMs: Long) {
        val total = player.duration.takeIf { it > 0L } ?: durationMs
        val target = (player.currentPosition.coerceAtLeast(0L) + deltaMs)
            .coerceIn(0L, if (total > 0L) total else Long.MAX_VALUE)
        player.seekTo(target)
        positionMs = target
        showHud()
    }

    fun seekTo(targetMs: Long) {
        val total = player.duration.takeIf { it > 0L } ?: durationMs
        val target = targetMs.coerceIn(0L, if (total > 0L) total else Long.MAX_VALUE)
        player.seekTo(target)
        positionMs = target
        scrubTargetMs = null
        showHud()
    }

    fun setSpeed(speed: Float) {
        val clamped = ((speed.coerceIn(0.5f, 2.5f) * 10f).roundToInt() / 10f)
        currentSpeed = clamped
        if (!boostActive) player.setPlaybackSpeed(clamped)
        showHud()
    }

    fun beginTemporaryBoost() {
        if (boostActive) return
        preBoostSpeed = currentSpeed
        boostActive = true
        player.setPlaybackSpeed(2.0f)
        showHud()
    }

    fun endTemporaryBoost() {
        if (!boostActive) return
        boostActive = false
        player.setPlaybackSpeed(preBoostSpeed)
        showHud()
    }

    fun setNightMode(enabled: Boolean) {
        nightMode = enabled
        applyNightModeEffect(enabled)
        showHud()
    }

    private fun applyNightModeEffect(enabled: Boolean) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return
        runCatching {
            nightModeEffect?.release()
            nightModeEffect = null
            if (enabled) {
                val sessionId = player.audioSessionId
                if (sessionId != 0) {
                    val config = DynamicsProcessing.Config.Builder(
                        DynamicsProcessing.VARIANT_FAVOR_TIME_RESOLUTION,
                        2,
                        false, 0,
                        true, 1,
                        false, 0,
                        true,
                    ).build()
                    val effect = DynamicsProcessing(0, sessionId, config)
                    effect.enabled = true
                    nightModeEffect = effect
                }
            }
        }.onFailure {
            nightModeEffect = null
        }
    }

    fun cycleResizeMode() {
        resizeMode = when (resizeMode) {
            VideoResizeMode.FIT -> VideoResizeMode.FILL
            VideoResizeMode.FILL -> VideoResizeMode.FREE
            VideoResizeMode.FREE -> VideoResizeMode.FIT
        }
        if (resizeMode != VideoResizeMode.FREE) {
            zoomScale = 1f
            panX = 0f
            panY = 0f
        } else {
            zoomScale = zoomScale.coerceAtLeast(1.15f)
        }
        showHud()
    }

    fun applyPinch(zoomFactor: Float, panDelta: Offset, viewWidth: Float, viewHeight: Float) {
        val nextScale = (zoomScale * zoomFactor).coerceIn(1f, 4f)
        if (nextScale <= 1.001f) {
            zoomScale = 1f
            panX = 0f
            panY = 0f
            if (resizeMode == VideoResizeMode.FREE) resizeMode = VideoResizeMode.FIT
            return
        }
        val maxX = ((nextScale - 1f) * viewWidth) / 2f
        val maxY = ((nextScale - 1f) * viewHeight) / 2f
        zoomScale = nextScale
        panX = (panX + panDelta.x).coerceIn(-maxX, maxX)
        panY = (panY + panDelta.y).coerceIn(-maxY, maxY)
        resizeMode = VideoResizeMode.FREE
    }

    fun cycleOrientation(activity: Activity) {
        orientationMode = when (orientationMode) {
            OrientationMode.AUTO -> OrientationMode.LANDSCAPE
            OrientationMode.LANDSCAPE -> OrientationMode.PORTRAIT
            OrientationMode.PORTRAIT -> OrientationMode.AUTO
        }
        activity.requestedOrientation = when (orientationMode) {
            OrientationMode.AUTO -> ActivityInfo.SCREEN_ORIENTATION_SENSOR
            OrientationMode.LANDSCAPE -> ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
            OrientationMode.PORTRAIT -> ActivityInfo.SCREEN_ORIENTATION_SENSOR_PORTRAIT
        }
        showHud()
    }

    fun toggleHud() {
        hudVisible = !hudVisible
        if (hudVisible) hudInteractionNonce += 1L
    }

    fun showHud() {
        hudVisible = true
        hudInteractionNonce += 1L
    }

    fun hideHud() {
        hudVisible = false
    }

    fun setTouchLocked(locked: Boolean) {
        touchLocked = locked
        showHud()
    }

    fun beginScrub() {
        scrubBaseMs = player.currentPosition.coerceAtLeast(0L)
        scrubTargetMs = scrubBaseMs
        showHud()
    }

    fun beginScrubAt(targetMs: Long) {
        val total = player.duration.takeIf { it > 0L } ?: durationMs
        scrubTargetMs = targetMs.coerceIn(0L, if (total > 0L) total else Long.MAX_VALUE)
        showHud()
    }

    fun previewScrubBy(deltaMs: Long) {
        val total = player.duration.takeIf { it > 0L } ?: durationMs
        val base = scrubTargetMs ?: scrubBaseMs
        scrubTargetMs = (base + deltaMs).coerceIn(0L, if (total > 0L) total else Long.MAX_VALUE)
        showHud()
    }

    fun commitScrubPreview() {
        val target = scrubTargetMs ?: return
        val total = player.duration.takeIf { it > 0L } ?: durationMs
        val bounded = target.coerceIn(0L, if (total > 0L) total else Long.MAX_VALUE)
        player.seekTo(bounded)
        positionMs = bounded
        scrubTargetMs = null
        showHud()
    }

    fun cancelScrubPreview() {
        scrubTargetMs = null
    }

    fun setBrightnessIndicator(level: Float) {
        brightnessIndicator = level.coerceIn(0f, 1f)
    }

    fun setVolumeIndicator(level: Float) {
        volumeIndicator = level.coerceIn(0f, 1f)
    }

    fun clearGestureIndicators() {
        brightnessIndicator = null
        volumeIndicator = null
    }

    fun triggerSeekRipple(direction: Int) {
        seekRippleDirection = direction
        seekRippleNonce += 1L
        showHud()
    }

    fun clearSeekRipple() {
        seekRippleDirection = 0
    }

    private fun broadcastMetadata() {
        val intent = Intent(ACTION_MEDIA_METADATA_UPDATE).apply {
            putExtra("uri", currentUri?.toString() ?: "")
            putExtra("title", currentTitle)
            putExtra("codec", activeVideoCodec)
            putExtra("audio_codec", activeAudioCodec)
            putExtra("width", videoWidth)
            putExtra("height", videoHeight)
            putExtra("hdr", hdrType)
            putExtra("fps", videoFrameRate)
            putExtra("bitrate", bitrateBps)
            putExtra("playing", isPlaying)
            putExtra("position_ms", positionMs)
            putExtra("duration_ms", durationMs)
        }
        appContext.sendBroadcast(intent)
    }

    fun recommendedDisplayFps(): Int {
        val fps = videoFrameRate
        return when {
            fps >= 100f -> 120
            fps >= 48f -> 60
            fps >= 27f -> 30
            fps >= 23f -> 24
            else -> 30
        }
    }

    fun matchDisplayRefreshRate(activity: Activity) {
        val target = recommendedDisplayFps()
        @Suppress("DEPRECATION")
        val display = activity.windowManager.defaultDisplay ?: return
        val modes = display.supportedModes
        if (modes.isEmpty()) return
        val best = modes.minByOrNull { abs(it.refreshRate - target.toFloat()) } ?: return
        val params = activity.window.attributes
        if (params.preferredDisplayModeId != best.modeId) {
            params.preferredDisplayModeId = best.modeId
            params.preferredRefreshRate = best.refreshRate
            activity.window.attributes = params
        }
    }

    suspend fun loadResumeEntries(): List<ResumeEntry> {
        val prefs = resumeStore.data.first()
        return parseResumeEntries(prefs[RESUME_KEY])
    }

    suspend fun clearResumeEntry(uriText: String) {
        resumeStore.edit { prefs ->
            val remaining = parseResumeEntries(prefs[RESUME_KEY]).filterNot { it.uri == uriText }
            prefs[RESUME_KEY] = encodeResumeEntries(remaining)
        }
    }

    private suspend fun loadResumePosition(uri: Uri): Long {
        return loadResumeEntries().firstOrNull { it.uri == uri.toString() }?.positionMs ?: 0L
    }

    private suspend fun saveResumeEntry(uri: Uri, title: String, posMs: Long, totalMs: Long) {
        val existing = loadResumeEntries()
        val now = System.currentTimeMillis()
        val valid = posMs >= 3_000L && (totalMs <= 0L || posMs < totalMs - 5_000L)
        val entry = ResumeEntry(uri.toString(), title, posMs, totalMs.coerceAtLeast(0L), now)
        val updated = (if (valid) listOf(entry) + existing.filterNot { it.uri == entry.uri } else existing.filterNot { it.uri == entry.uri })
            .sortedByDescending { it.updatedAt }
            .take(30)
        resumeStore.edit { prefs -> prefs[RESUME_KEY] = encodeResumeEntries(updated) }
    }

    private fun persistPositionAsync() {
        if (released) return
        val uri = currentUri ?: return
        val title = currentTitle
        val pos = player.currentPosition.coerceAtLeast(0L)
        val total = player.duration.takeIf { it > 0L } ?: durationMs
        mainScope.launch {
            runCatching { saveResumeEntry(uri, title, pos, total) }
        }
    }

    private fun persistPositionBlocking() {
        val uri = currentUri ?: return
        val title = currentTitle
        val pos = player.currentPosition.coerceAtLeast(0L)
        val total = player.duration.takeIf { it > 0L } ?: durationMs
        if (pos <= 0L) return
        runBlocking {
            runCatching { saveResumeEntry(uri, title, pos, total) }
        }
    }

    fun release() {
        if (released) return
        released = true
        persistPositionBlocking()
        tickerJob?.cancel()
        runCatching { nightModeEffect?.release() }
        nightModeEffect = null
        mediaSession.release()
        player.removeListener(playerListener)
        player.release()
        mainScope.cancel()
        isPlaying = false
        playbackState = Player.STATE_IDLE
        broadcastMetadata()
    }
}

private fun probeSocProfile(context: Context): SocProfile {
    val soc = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
        "${Build.SOC_MANUFACTURER} ${Build.SOC_MODEL}"
    } else {
        ""
    }
    val hardware = "${Build.MANUFACTURER} ${Build.BOARD} ${Build.HARDWARE} $soc".lowercase(Locale.US)
    val vendor = when {
        hardware.contains("qcom") || hardware.contains("qualcomm") || hardware.contains("snapdragon") || hardware.contains("adreno") -> "Snapdragon / Adreno"
        hardware.contains("mediatek") || hardware.contains("dimensity") || hardware.contains("mali") -> "MediaTek Dimensity / Mali"
        hardware.contains("google") || hardware.contains("tensor") -> "Google Tensor"
        hardware.contains("samsung") || hardware.contains("exynos") -> "Samsung Exynos"
        else -> "Generic ARM64"
    }
    val gpu = when {
        vendor.startsWith("Snapdragon") -> "Adreno"
        vendor.startsWith("MediaTek") -> "Mali"
        vendor.startsWith("Google") -> "Mali-G5 / Tensor GPU"
        vendor.startsWith("Samsung") -> "Xclipse / Mali"
        else -> "Generic GPU"
    }
    val mimes = runCatching {
        MediaCodecList(MediaCodecList.ALL_CODECS).codecInfos
            .filter { !it.isEncoder }
            .flatMap { it.supportedTypes.toList() }
            .toSet()
    }.getOrDefault(emptySet())
    val hdrTypes = runCatching {
        val wm = context.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        @Suppress("DEPRECATION")
        val display = wm.defaultDisplay
        display.hdrCapabilities.supportedHdrTypes.toSet()
    }.getOrDefault(emptySet())
    return SocProfile(
        vendor = vendor,
        gpu = gpu,
        hardwareMimeTypes = mimes,
        supportsHdr10 = hdrTypes.contains(Display.HdrCapabilities.HDR_TYPE_HDR10),
        supportsHdr10Plus = hdrTypes.contains(Display.HdrCapabilities.HDR_TYPE_HDR10_PLUS),
        supportsDolbyVision = hdrTypes.contains(Display.HdrCapabilities.HDR_TYPE_DOLBY_VISION) || mimes.contains("video/dolby-vision"),
    )
}

private fun codecLabel(format: Format): String {
    val mime = format.sampleMimeType ?: ""
    return when {
        mime.equals("video/avc", ignoreCase = true) -> "H.264"
        mime.equals("video/hevc", ignoreCase = true) -> "HEVC"
        mime.startsWith("video/hevc", ignoreCase = true) -> "HEVC"
        mime.equals("video/av01", ignoreCase = true) -> "AV1"
        mime.equals("video/x-vnd.on2.vp9", ignoreCase = true) -> "VP9"
        mime.equals("video/dolby-vision", ignoreCase = true) -> "Dolby Vision"
        mime.equals("audio/mp4a-latm", ignoreCase = true) -> "AAC"
        mime.equals("audio/ac3", ignoreCase = true) -> "AC-3"
        mime.equals("audio/eac3", ignoreCase = true) -> "E-AC-3"
        mime.equals("audio/true-hd", ignoreCase = true) -> "TrueHD"
        mime.equals("audio/vnd.dts", ignoreCase = true) -> "DTS"
        mime.equals("audio/flac", ignoreCase = true) -> "FLAC"
        format.codecs != null && format.codecs!!.isNotBlank() -> format.codecs!!
        mime.isNotBlank() -> mime.substringAfter('/').uppercase(Locale.US)
        else -> "UNKNOWN"
    }
}

private fun hdrLabel(format: Format): String {
    val codecs = format.codecs?.lowercase(Locale.US) ?: ""
    if (codecs.contains("dvh") || codecs.contains("dav1") || format.sampleMimeType?.contains("dolby-vision", ignoreCase = true) == true) {
        return "DOLBY VISION"
    }
    val info = format.colorInfo
    val transfer = info?.colorTransfer ?: C.COLOR_TRANSFER_SDR
    val space = info?.colorSpace ?: -1
    return when {
        transfer == C.COLOR_TRANSFER_ST2084 && codecs.contains("hdr10+") -> "HDR10+"
        transfer == C.COLOR_TRANSFER_ST2084 -> "HDR10"
        transfer == C.COLOR_TRANSFER_HLG -> "HLG"
        space == C.COLOR_SPACE_BT2020 && transfer != C.COLOR_TRANSFER_SDR -> "HDR"
        else -> "SDR"
    }
}

private fun parseResumeEntries(raw: String?): List<ResumeEntry> {
    if (raw.isNullOrBlank()) return emptyList()
    return runCatching {
        val array = JSONArray(raw)
        val result = mutableListOf<ResumeEntry>()
        for (i in 0 until array.length()) {
            val obj = array.optJSONObject(i) ?: continue
            val uri = obj.optString("uri")
            if (uri.isBlank()) continue
            result.add(
                ResumeEntry(
                    uri = uri,
                    title = obj.optString("title", "Video"),
                    positionMs = obj.optLong("positionMs", 0L),
                    durationMs = obj.optLong("durationMs", 0L),
                    updatedAt = obj.optLong("updatedAt", 0L),
                ),
            )
        }
        result
    }.getOrDefault(emptyList())
}

private fun encodeResumeEntries(entries: List<ResumeEntry>): String {
    val array = JSONArray()
    for (entry in entries) {
        val obj = JSONObject()
        obj.put("uri", entry.uri)
        obj.put("title", entry.title)
        obj.put("positionMs", entry.positionMs)
        obj.put("durationMs", entry.durationMs)
        obj.put("updatedAt", entry.updatedAt)
        array.put(obj)
    }
    return array.toString()
}
ENGINE_KT2
  atomic_write "$SRC_DIR/MobileGestureLayer.kt" 0644 <<'GESTURE_KT'
package com.overpulse.player

import android.app.Activity
import android.content.Context
import android.media.AudioManager
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.pointer.pointerInput
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlin.math.sqrt

@Composable
fun MobileGestureLayer(
    engine: OverPulsePlayerEngine,
    activity: Activity,
    modifier: Modifier = Modifier,
) {
    val scope = rememberCoroutineScope()
    val audioManager = remember(activity) {
        activity.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
    }
    Box(
        modifier = modifier
            .fillMaxSize()
            .pointerInput(engine.touchLocked) {
                if (engine.touchLocked) return@pointerInput
                detectTapGestures(
                    onTap = { engine.toggleHud() },
                    onDoubleTap = { offset ->
                        val width = size.width.toFloat().coerceAtLeast(1f)
                        when {
                            offset.x <= width * 0.35f -> {
                                engine.seekBy(-10_000L)
                                engine.triggerSeekRipple(-1)
                            }
                            offset.x >= width * 0.65f -> {
                                engine.seekBy(10_000L)
                                engine.triggerSeekRipple(1)
                            }
                            else -> engine.toggleHud()
                        }
                    },
                    onLongPress = { },
                    onPress = {
                        var boostStarted = false
                        val timer = scope.launch {
                            delay(380L)
                            if (!engine.boostActive) {
                                boostStarted = true
                                engine.beginTemporaryBoost()
                            }
                        }
                        tryAwaitRelease()
                        timer.cancel()
                        if (boostStarted) engine.endTemporaryBoost()
                    },
                )
            }
            .pointerInput(engine.touchLocked) {
                if (engine.touchLocked) return@pointerInput
                val width = size.width.toFloat().coerceAtLeast(1f)
                val height = size.height.toFloat().coerceAtLeast(1f)
                val slop = viewConfiguration.touchSlop
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false)
                    val start = down.position
                    val startX = start.x
                    var mode = 0
                    var last = start
                    var lastSpan = 0f
                    var lastCentroid = start
                    while (true) {
                        val event = awaitPointerEvent()
                        val pressed = event.changes.filter { it.pressed }
                        if (pressed.isEmpty()) break
                        if (pressed.size >= 2) {
                            val p0 = pressed[0].position
                            val p1 = pressed[1].position
                            val dx = p0.x - p1.x
                            val dy = p0.y - p1.y
                            val span = sqrt(dx * dx + dy * dy).coerceAtLeast(1f)
                            val centroid = Offset((p0.x + p1.x) / 2f, (p0.y + p1.y) / 2f)
                            if (mode != 3) {
                                mode = 3
                                lastSpan = span
                                lastCentroid = centroid
                                engine.showHud()
                            } else {
                                val zoomFactor = span / lastSpan
                                val panDelta = Offset(centroid.x - lastCentroid.x, centroid.y - lastCentroid.y)
                                engine.applyPinch(zoomFactor, panDelta, width, height)
                                lastSpan = span
                                lastCentroid = centroid
                            }
                            pressed.forEach { it.consume() }
                        } else {
                            val change = pressed[0]
                            val pos = change.position
                            if (mode == 0) {
                                val dx = pos.x - start.x
                                val dy = pos.y - start.y
                                if (abs(dx) + abs(dy) > slop) {
                                    mode = if (abs(dx) > abs(dy)) 1 else 2
                                    last = pos
                                    engine.showHud()
                                    if (mode == 1) engine.beginScrub()
                                }
                            } else if (mode == 1) {
                                val moveX = pos.x - last.x
                                last = pos
                                engine.previewScrubBy((moveX / width * 120_000f).toLong())
                                change.consume()
                            } else if (mode == 2) {
                                val moveY = pos.y - last.y
                                last = pos
                                handleVerticalDrag(engine, activity, audioManager, startX < width / 2f, moveY, height)
                                change.consume()
                            }
                        }
                    }
                    when (mode) {
                        1 -> engine.commitScrubPreview()
                        2 -> scheduleIndicatorClear(engine, scope)
                        else -> Unit
                    }
                }
            },
    )
}

private fun handleVerticalDrag(
    engine: OverPulsePlayerEngine,
    activity: Activity,
    audioManager: AudioManager?,
    leftSide: Boolean,
    deltaY: Float,
    height: Float,
) {
    if (leftSide) {
        val current = activity.window.attributes.screenBrightness.let { if (it in 0f..1f) it else 0.5f }
        val next = (current - deltaY / height).coerceIn(0.01f, 1f)
        activity.window.attributes = activity.window.attributes.apply { screenBrightness = next }
        engine.setBrightnessIndicator(next)
    } else {
        val manager = audioManager ?: return
        val streamMax = manager.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
        val current = manager.getStreamVolume(AudioManager.STREAM_MUSIC)
        val next = (current - (deltaY / height) * streamMax).roundToInt().coerceIn(0, streamMax)
        if (next != current) {
            manager.setStreamVolume(AudioManager.STREAM_MUSIC, next, 0)
        }
        engine.setVolumeIndicator(next.toFloat() / streamMax.toFloat())
    }
}

private fun scheduleIndicatorClear(
    engine: OverPulsePlayerEngine,
    scope: kotlinx.coroutines.CoroutineScope,
) {
    scope.launch {
        delay(900L)
        engine.clearGestureIndicators()
    }
}
GESTURE_KT
  atomic_write "$SRC_DIR/HolographicHud.kt" 0644 <<'HUD_KT'
package com.overpulse.player

import android.app.Activity
import android.widget.FrameLayout
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.util.Locale
import kotlin.math.abs

fun formatTimeMs(ms: Long): String {
    val totalSeconds = ms.coerceAtLeast(0L) / 1000L
    val hours = totalSeconds / 3600L
    val minutes = (totalSeconds % 3600L) / 60L
    val seconds = totalSeconds % 60L
    return if (hours > 0L) {
        String.format(Locale.US, "%02d:%02d:%02d", hours, minutes, seconds)
    } else {
        String.format(Locale.US, "%02d:%02d", minutes, seconds)
    }
}

@Composable
fun PlayerScreen(
    activity: Activity,
    engine: OverPulsePlayerEngine,
    onOpenLibrary: () -> Unit,
    onExit: () -> Unit,
) {
    LaunchedEffect(engine.videoFrameRate, engine.currentUri) {
        engine.matchDisplayRefreshRate(activity)
    }
    BackHandler {
        if (engine.touchLocked) {
            engine.setTouchLocked(false)
        } else {
            onOpenLibrary()
        }
    }
    Box(Modifier.fillMaxSize().background(OverPulseColors.Obsidian)) {
        AndroidView(
            factory = { context ->
                PlayerView(context).apply {
                    useController = false
                    setShutterBackgroundColor(android.graphics.Color.BLACK)
                    layoutParams = FrameLayout.LayoutParams(
                        FrameLayout.LayoutParams.MATCH_PARENT,
                        FrameLayout.LayoutParams.MATCH_PARENT,
                    )
                }
            },
            update = { view ->
                view.player = engine.player
                view.resizeMode = when (engine.resizeMode) {
                    VideoResizeMode.FILL -> AspectRatioFrameLayout.RESIZE_MODE_ZOOM
                    else -> AspectRatioFrameLayout.RESIZE_MODE_FIT
                }
            },
            modifier = Modifier
                .fillMaxSize()
                .graphicsLayer {
                    scaleX = engine.zoomScale
                    scaleY = engine.zoomScale
                    translationX = engine.panX
                    translationY = engine.panY
                },
        )
        MobileGestureLayer(
            engine = engine,
            activity = activity,
            modifier = Modifier.matchParentSize(),
        )
        HolographicHud(
            engine = engine,
            activity = activity,
            onOpenLibrary = onOpenLibrary,
            onExit = onExit,
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun HolographicHud(
    engine: OverPulsePlayerEngine,
    activity: Activity,
    onOpenLibrary: () -> Unit,
    onExit: () -> Unit,
) {
    var showSheet by remember { mutableStateOf(false) }
    val subtitleLauncher = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) {
            engine.setExternalSubtitle(uri)
            engine.showHud()
        }
    }
    LaunchedEffect(
        engine.hudVisible,
        engine.hudInteractionNonce,
        engine.isPlaying,
        engine.touchLocked,
        showSheet,
    ) {
        if (engine.hudVisible && engine.isPlaying && !engine.touchLocked && !showSheet) {
            delay(3000L)
            if (engine.hudVisible && engine.isPlaying && !engine.touchLocked && !showSheet) {
                engine.hideHud()
            }
        }
    }

    Box(Modifier.fillMaxSize()) {
        engine.brightnessIndicator?.let { level ->
            VerticalLevelIndicator(
                label = "BRI",
                level = level,
                modifier = Modifier.align(Alignment.CenterStart).padding(start = 18.dp),
            )
        }
        engine.volumeIndicator?.let { level ->
            VerticalLevelIndicator(
                label = "VOL",
                level = level,
                modifier = Modifier.align(Alignment.CenterEnd).padding(end = 18.dp),
            )
        }
        if (engine.boostActive) {
            Box(
                modifier = Modifier
                    .align(Alignment.TopCenter)
                    .padding(top = 44.dp)
                    .clip(RoundedCornerShape(999.dp))
                    .background(OverPulseColors.GlassScrim)
                    .border(1.dp, Brush.horizontalGradient(OverPulseColors.AccentGradient), RoundedCornerShape(999.dp))
                    .padding(horizontal = 20.dp, vertical = 9.dp),
            ) {
                Text(
                    text = "2.0x >>",
                    color = OverPulseColors.Cyan,
                    fontWeight = FontWeight.Black,
                    fontSize = 16.sp,
                    letterSpacing = 1.sp,
                )
            }
        }
        SeekRippleBadge(
            engine = engine,
            modifier = Modifier.align(
                if (engine.seekRippleDirection < 0) Alignment.CenterStart else Alignment.CenterEnd,
            ).padding(horizontal = 40.dp),
        )
        engine.scrubTargetMs?.let { target ->
            ScrubPreviewCard(
                targetMs = target,
                engine = engine,
                modifier = Modifier.align(Alignment.TopCenter).padding(top = 96.dp),
            )
        }

        AnimatedVisibility(
            visible = engine.hudVisible || engine.touchLocked,
            enter = fadeIn(tween(180)) + scaleIn(initialScale = 0.96f, animationSpec = tween(180)),
            exit = fadeOut(tween(160)) + scaleOut(targetScale = 0.96f, animationSpec = tween(160)),
            modifier = Modifier.fillMaxSize(),
        ) {
            Column(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(horizontal = 18.dp, vertical = 16.dp),
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    GlassButton(onClick = {
                        engine.showHud()
                        onOpenLibrary()
                    }) {
                        Text("LIBRARY", style = MaterialTheme.typography.labelSmall, color = OverPulseColors.Ice)
                    }
                    Spacer(Modifier.width(10.dp))
                    Column(Modifier.weight(1f)) {
                        Text(
                            text = engine.currentTitle,
                            style = MaterialTheme.typography.titleMedium,
                            color = OverPulseColors.Ice,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Text(
                            text = "${engine.activeVideoCodec} • ${engine.videoWidth}x${engine.videoHeight} • ${engine.hdrType} • ${engine.videoFrameRate.toInt()} FPS • ${formatBitrate(engine.bitrateBps)}",
                            style = MaterialTheme.typography.labelSmall,
                            color = OverPulseColors.Dim,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    Spacer(Modifier.width(10.dp))
                    GlassButton(onClick = {
                        engine.showHud()
                        onExit()
                    }) {
                        Text("EXIT", style = MaterialTheme.typography.labelSmall, color = OverPulseColors.Ice)
                    }
                }

                Spacer(Modifier.weight(1f))

                if (engine.errorMessage != null) {
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(bottom = 12.dp)
                            .clip(RoundedCornerShape(18.dp))
                            .background(Color(0xE61A1020))
                            .border(1.dp, OverPulseColors.Danger, RoundedCornerShape(18.dp))
                            .padding(14.dp),
                    ) {
                        Text(
                            text = engine.errorMessage ?: "Playback error",
                            color = OverPulseColors.Ice,
                            style = MaterialTheme.typography.bodySmall,
                        )
                    }
                }

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.Center,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    GlassButton(onClick = {
                        engine.showHud()
                        engine.seekBy(-10_000L)
                        engine.triggerSeekRipple(-1)
                    }) {
                        Text("-10s", style = MaterialTheme.typography.titleSmall, color = OverPulseColors.Ice)
                    }
                    Spacer(Modifier.width(18.dp))
                    GlassButton(
                        modifier = Modifier.size(64.dp),
                        onClick = {
                            engine.showHud()
                            engine.togglePlayPause()
                        },
                    ) {
                        Text(
                            text = if (engine.isPlaying) "PAUSE" else "PLAY",
                            style = MaterialTheme.typography.labelSmall,
                            color = OverPulseColors.Cyan,
                        )
                    }
                    Spacer(Modifier.width(18.dp))
                    GlassButton(onClick = {
                        engine.showHud()
                        engine.seekBy(10_000L)
                        engine.triggerSeekRipple(1)
                    }) {
                        Text("+10s", style = MaterialTheme.typography.titleSmall, color = OverPulseColors.Ice)
                    }
                }

                Spacer(Modifier.height(14.dp))
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(24.dp))
                        .background(OverPulseColors.GlassScrim)
                        .border(1.dp, Brush.horizontalGradient(OverPulseColors.AccentGradient), RoundedCornerShape(24.dp))
                        .padding(horizontal = 14.dp, vertical = 10.dp),
                ) {
                    Column {
                        CrystalScrubBar(engine = engine)
                        Row(
                            modifier = Modifier.fillMaxWidth().padding(top = 2.dp),
                            horizontalArrangement = Arrangement.SpaceBetween,
                        ) {
                            Text(
                                text = "${formatTimeMs(engine.scrubTargetMs ?: engine.positionMs)} / ${formatTimeMs(engine.durationMs)}",
                                style = MaterialTheme.typography.labelSmall,
                                color = OverPulseColors.Ice,
                            )
                            Text(
                                text = "${engine.currentSpeed}x${if (engine.boostActive) " BOOST" else ""}",
                                style = MaterialTheme.typography.labelSmall,
                                color = OverPulseColors.Violet,
                            )
                        }
                    }
                }

                Spacer(Modifier.height(10.dp))
                Row(
                    modifier = Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    GlassButton(
                        active = engine.touchLocked,
                        onClick = {
                            engine.showHud()
                            engine.setTouchLocked(!engine.touchLocked)
                        },
                    ) {
                        Text(if (engine.touchLocked) "LOCKED" else "TOUCH LOCK", style = MaterialTheme.typography.labelSmall, color = OverPulseColors.Ice)
                    }
                    GlassButton(onClick = {
                        engine.showHud()
                        engine.cycleOrientation(activity)
                    }) {
                        Text("ROTATE ${engine.orientationMode.label}", style = MaterialTheme.typography.labelSmall, color = OverPulseColors.Ice)
                    }
                    GlassButton(onClick = {
                        engine.showHud()
                        engine.cycleResizeMode()
                    }) {
                        Text(engine.resizeMode.label, style = MaterialTheme.typography.labelSmall, color = OverPulseColors.Ice)
                    }
                    GlassButton(onClick = {
                        engine.showHud()
                        showSheet = true
                    }) {
                        Text("TRACKS & SPEED", style = MaterialTheme.typography.labelSmall, color = OverPulseColors.Ice)
                    }
                }
            }
        }

        if (showSheet) {
            ModalBottomSheet(
                onDismissRequest = {
                    showSheet = false
                    engine.showHud()
                },
                sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
                containerColor = Color(0xF20A0E17),
                contentColor = OverPulseColors.Ice,
            ) {
                TrackSpeedSheet(
                    engine = engine,
                    onLoadSubtitle = { subtitleLauncher.launch(arrayOf("*/*")) },
                )
            }
        }
    }
}

@Composable
private fun VerticalLevelIndicator(
    label: String,
    level: Float,
    modifier: Modifier = Modifier,
) {
    Column(
        modifier = modifier,
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text(
            text = "$label ${(level.coerceIn(0f, 1f) * 100f).toInt()}%",
            style = MaterialTheme.typography.labelSmall,
            color = OverPulseColors.Ice,
        )
        Spacer(Modifier.height(8.dp))
        Box(
            modifier = Modifier
                .width(16.dp)
                .height(180.dp)
                .clip(RoundedCornerShape(999.dp))
                .background(OverPulseColors.GlassScrim)
                .border(1.dp, Brush.verticalGradient(OverPulseColors.AccentGradient), RoundedCornerShape(999.dp)),
            contentAlignment = Alignment.BottomCenter,
        ) {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .fillMaxHeight(level.coerceIn(0.01f, 1f))
                    .background(Brush.verticalGradient(listOf(OverPulseColors.Cyan, OverPulseColors.Violet))),
            )
        }
    }
}

@Composable
private fun SeekRippleBadge(
    engine: OverPulsePlayerEngine,
    modifier: Modifier = Modifier,
) {
    if (engine.seekRippleDirection == 0) return
    val alpha = remember { Animatable(0f) }
    val scale = remember { Animatable(0.8f) }
    LaunchedEffect(engine.seekRippleNonce) {
        if (engine.seekRippleNonce == 0L) return@LaunchedEffect
        alpha.snapTo(1f)
        scale.snapTo(0.8f)
        launch { alpha.animateTo(0f, tween(650)) }
        scale.animateTo(1.22f, tween(420))
    }
    Box(
        modifier = modifier
            .graphicsLayer {
                this.alpha = alpha.value
                scaleX = scale.value
                scaleY = scale.value
            }
            .clip(CircleShape)
            .background(OverPulseColors.GlassScrim)
            .border(1.dp, Brush.horizontalGradient(OverPulseColors.AccentGradient), CircleShape)
            .padding(horizontal = 22.dp, vertical = 14.dp),
    ) {
        Text(
            text = if (engine.seekRippleDirection < 0) "-10s" else "+10s",
            color = OverPulseColors.Cyan,
            fontWeight = FontWeight.Black,
            fontSize = 18.sp,
        )
    }
}

@Composable
private fun ScrubPreviewCard(
    targetMs: Long,
    engine: OverPulsePlayerEngine,
    modifier: Modifier = Modifier,
) {
    val delta = targetMs - engine.positionMs
    val sign = if (delta >= 0L) "+" else "-"
    Box(
        modifier = modifier
            .clip(RoundedCornerShape(18.dp))
            .background(OverPulseColors.GlassScrim)
            .border(1.dp, Brush.horizontalGradient(OverPulseColors.AccentGradient), RoundedCornerShape(18.dp))
            .padding(horizontal = 16.dp, vertical = 8.dp),
    ) {
        Text(
            text = "${formatTimeMs(targetMs)} [$sign${formatTimeMs(abs(delta))}] / ${formatTimeMs(engine.durationMs)}",
            style = MaterialTheme.typography.titleSmall,
            color = OverPulseColors.Ice,
        )
    }
}

private fun formatBitrate(bps: Long): String {
    if (bps <= 0L) return "BITRATE --"
    val mbps = bps / 1_000_000.0
    return if (mbps >= 1.0) String.format(Locale.US, "%.1f Mbps", mbps) else String.format(Locale.US, "%d kbps", bps / 1000L)
}

HUD_KT

  cat <<'HUD_KT2' >> "$SRC_DIR/HolographicHud.kt"
@Composable
fun CrystalScrubBar(engine: OverPulsePlayerEngine) {
    val duration = engine.durationMs.coerceAtLeast(1L)
    val displayPosition = (engine.scrubTargetMs ?: engine.positionMs).coerceIn(0L, duration)
    val progress = (displayPosition.toFloat() / duration.toFloat()).coerceIn(0f, 1f)
    val buffered = (engine.bufferedMs.coerceIn(0L, duration).toFloat() / duration.toFloat()).coerceIn(0f, 1f)
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .height(42.dp)
            .pointerInput(duration) {
                detectTapGestures { offset ->
                    val width = size.width.toFloat().coerceAtLeast(1f)
                    val target = ((offset.x / width) * duration.toFloat()).toLong()
                    engine.seekTo(target)
                }
            }
            .pointerInput(duration) {
                detectDragGestures(
                    onDragStart = { offset ->
                        val width = size.width.toFloat().coerceAtLeast(1f)
                        val target = ((offset.x / width) * duration.toFloat()).toLong()
                        engine.beginScrubAt(target)
                    },
                    onDrag = { change, dragAmount ->
                        change.consume()
                        val width = size.width.toFloat().coerceAtLeast(1f)
                        val deltaMs = ((dragAmount.x / width) * duration.toFloat()).toLong()
                        engine.previewScrubBy(deltaMs)
                    },
                    onDragEnd = { engine.commitScrubPreview() },
                    onDragCancel = { engine.cancelScrubPreview() },
                )
            },
    ) {
        Canvas(Modifier.fillMaxSize()) {
            val centerY = size.height / 2f
            val trackHeight = 6.dp.toPx()
            val radius = CornerRadius(trackHeight / 2f, trackHeight / 2f)
            drawRoundRect(
                color = Color.White.copy(alpha = 0.14f),
                topLeft = Offset(0f, centerY - trackHeight / 2f),
                size = Size(size.width, trackHeight),
                cornerRadius = radius,
            )
            drawRoundRect(
                color = OverPulseColors.Cyan.copy(alpha = 0.35f),
                topLeft = Offset(0f, centerY - trackHeight / 2f),
                size = Size(size.width * buffered, trackHeight),
                cornerRadius = radius,
            )
            drawRoundRect(
                brush = Brush.horizontalGradient(
                    colors = OverPulseColors.AccentGradient,
                    startX = 0f,
                    endX = size.width,
                ),
                topLeft = Offset(0f, centerY - trackHeight / 2f),
                size = Size(size.width * progress, trackHeight),
                cornerRadius = radius,
            )
            val thumbX = size.width * progress
            drawCircle(
                color = OverPulseColors.Cyan,
                radius = 8.dp.toPx(),
                center = Offset(thumbX, centerY),
            )
            drawCircle(
                color = OverPulseColors.Violet.copy(alpha = 0.55f),
                radius = 13.dp.toPx(),
                center = Offset(thumbX, centerY),
                style = Stroke(width = 2.dp.toPx()),
            )
        }
    }
}

@Composable
private fun TrackSpeedSheet(
    engine: OverPulsePlayerEngine,
    onLoadSubtitle: () -> Unit,
) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 20.dp, vertical = 10.dp),
    ) {
        Text(
            text = "TRACKS & SPEED",
            style = MaterialTheme.typography.titleMedium,
            color = OverPulseColors.Cyan,
        )
        Spacer(Modifier.height(12.dp))
        Text("AUDIO TRACKS", style = MaterialTheme.typography.labelSmall, color = OverPulseColors.Violet)
        Spacer(Modifier.height(6.dp))
        if (engine.audioTracks.isEmpty()) {
            Text("No embedded audio tracks reported yet", style = MaterialTheme.typography.bodySmall, color = OverPulseColors.Dim)
        } else {
            engine.audioTracks.forEach { track ->
                SelectRow(
                    label = track.label,
                    selected = track.selected,
                    onClick = { engine.selectAudioTrack(track.index) },
                )
            }
        }

        Spacer(Modifier.height(14.dp))
        Text("SUBTITLES", style = MaterialTheme.typography.labelSmall, color = OverPulseColors.Violet)
        Spacer(Modifier.height(6.dp))
        engine.subtitleTracks.forEach { track ->
            SelectRow(
                label = track.label,
                selected = track.selected,
                onClick = { engine.selectSubtitleTrack(track.index) },
            )
        }
        SelectRow(
            label = "Subtitles off",
            selected = engine.subtitleTracks.none { it.selected } && engine.externalSubtitleUri == null,
            onClick = { engine.disableSubtitles() },
        )
        GlassButton(
            modifier = Modifier.fillMaxWidth().padding(top = 8.dp),
            onClick = onLoadSubtitle,
        ) {
            Text(
                text = if (engine.externalSubtitleUri != null) "EXTERNAL SUBTITLE LOADED • CHANGE FILE" else "LOAD EXTERNAL .SRT / .ASS / .VTT",
                style = MaterialTheme.typography.labelSmall,
                color = OverPulseColors.Ice,
                textAlign = TextAlign.Center,
            )
        }
        if (engine.externalSubtitleUri != null) {
            GlassButton(
                modifier = Modifier.fillMaxWidth().padding(top = 6.dp),
                onClick = { engine.clearExternalSubtitle() },
            ) {
                Text("REMOVE EXTERNAL SUBTITLE", style = MaterialTheme.typography.labelSmall, color = OverPulseColors.Dim)
            }
        }

        Spacer(Modifier.height(16.dp))
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(Modifier.weight(1f)) {
                Text("NIGHT MODE", style = MaterialTheme.typography.labelSmall, color = OverPulseColors.Violet)
                Text("Audio dynamic range compression", style = MaterialTheme.typography.bodySmall, color = OverPulseColors.Dim)
            }
            Switch(
                checked = engine.nightMode,
                onCheckedChange = { engine.setNightMode(it) },
                colors = SwitchDefaults.colors(
                    checkedThumbColor = OverPulseColors.Obsidian,
                    checkedTrackColor = OverPulseColors.Cyan,
                    uncheckedThumbColor = OverPulseColors.Ice,
                    uncheckedTrackColor = OverPulseColors.Glass,
                ),
            )
        }

        Spacer(Modifier.height(16.dp))
        Text("PLAYBACK SPEED", style = MaterialTheme.typography.labelSmall, color = OverPulseColors.Violet)
        Spacer(Modifier.height(6.dp))
        val speeds = listOf(0.5f, 0.75f, 1.0f, 1.25f, 1.5f, 2.0f, 2.5f)
        speeds.chunked(4).forEach { rowSpeeds ->
            Row(
                modifier = Modifier.fillMaxWidth().padding(bottom = 6.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                rowSpeeds.forEach { speed ->
                    GlassButton(
                        modifier = Modifier.weight(1f),
                        active = abs(engine.currentSpeed - speed) < 0.01f && !engine.boostActive,
                        onClick = { engine.setSpeed(speed) },
                    ) {
                        Text("${speed}x", style = MaterialTheme.typography.labelSmall, color = OverPulseColors.Ice)
                    }
                }
            }
        }
        Spacer(Modifier.height(18.dp))
    }
}

@Composable
private fun SelectRow(
    label: String,
    selected: Boolean,
    onClick: () -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 3.dp)
            .clip(RoundedCornerShape(14.dp))
            .background(if (selected) Color(0xCC123044) else Color.Transparent)
            .border(
                1.dp,
                if (selected) OverPulseColors.Cyan else Color.White.copy(alpha = 0.12f),
                RoundedCornerShape(14.dp),
            )
            .clickable(onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween,
    ) {
        Text(
            text = label,
            style = MaterialTheme.typography.bodyMedium,
            color = if (selected) OverPulseColors.Cyan else OverPulseColors.Ice,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )
        Text(
            text = if (selected) "ACTIVE" else "SELECT",
            style = MaterialTheme.typography.labelSmall,
            color = if (selected) OverPulseColors.Cyan else OverPulseColors.Dim,
        )
    }
}

@Composable
fun GlassButton(
    modifier: Modifier = Modifier,
    active: Boolean = false,
    onClick: () -> Unit,
    content: @Composable () -> Unit,
) {
    Box(
        modifier = modifier
            .clip(RoundedCornerShape(18.dp))
            .background(if (active) Color(0xCC123044) else OverPulseColors.GlassScrim)
            .border(1.dp, Brush.horizontalGradient(OverPulseColors.AccentGradient), RoundedCornerShape(18.dp))
            .clickable(onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 9.dp),
        contentAlignment = Alignment.Center,
    ) {
        content()
    }
}
HUD_KT2
  atomic_write "$SRC_DIR/MobileLibraryScreen.kt" 0644 <<'LIBRARY_KT'
package com.overpulse.player

import android.Manifest
import android.content.ContentUris
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.util.Size
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

data class PlayerVideoItem(
    val id: Long,
    val uri: Uri,
    val title: String,
    val durationMs: Long,
    val width: Int,
    val height: Int,
    val sizeBytes: Long,
    val bucket: String,
    val dateAdded: Long,
) {
    val is4k: Boolean get() = width >= 3840 || height >= 2160
    val isHdr: Boolean get() = title.lowercase().let { it.contains("hdr") || it.contains("dolby") || it.contains("hlg") }
    val isHighFps: Boolean get() = title.lowercase().let { it.contains("60fps") || it.contains("120fps") || it.contains("60 fps") }
    val codecBadge: String get() = title.substringAfterLast('.', "MP4").uppercase().take(5)
}

private fun loadDeviceVideos(context: Context): List<PlayerVideoItem> {
    val collection = MediaStore.Video.Media.EXTERNAL_CONTENT_URI
    val bucketColumn = "bucket_display_name"
    val projection = arrayOf(
        MediaStore.Video.Media._ID,
        MediaStore.Video.Media.DISPLAY_NAME,
        MediaStore.Video.Media.DURATION,
        MediaStore.Video.Media.WIDTH,
        MediaStore.Video.Media.HEIGHT,
        MediaStore.Video.Media.SIZE,
        bucketColumn,
        MediaStore.Video.Media.DATE_ADDED,
    )
    val sortOrder = "${MediaStore.Video.Media.DATE_ADDED} DESC"
    val result = mutableListOf<PlayerVideoItem>()
    runCatching {
        context.contentResolver.query(collection, projection, null, null, sortOrder)?.use { cursor ->
            val idCol = cursor.getColumnIndex(MediaStore.Video.Media._ID)
            val nameCol = cursor.getColumnIndex(MediaStore.Video.Media.DISPLAY_NAME)
            val durationCol = cursor.getColumnIndex(MediaStore.Video.Media.DURATION)
            val widthCol = cursor.getColumnIndex(MediaStore.Video.Media.WIDTH)
            val heightCol = cursor.getColumnIndex(MediaStore.Video.Media.HEIGHT)
            val sizeCol = cursor.getColumnIndex(MediaStore.Video.Media.SIZE)
            val bucketCol = cursor.getColumnIndex(bucketColumn)
            val dateCol = cursor.getColumnIndex(MediaStore.Video.Media.DATE_ADDED)
            while (cursor.moveToNext()) {
                val id = if (idCol >= 0) cursor.getLong(idCol) else continue
                val uri = ContentUris.withAppendedId(collection, id)
                val name = if (nameCol >= 0) cursor.getString(nameCol) else null
                val duration = if (durationCol >= 0) cursor.getLong(durationCol) else 0L
                val width = if (widthCol >= 0) cursor.getInt(widthCol) else 0
                val height = if (heightCol >= 0) cursor.getInt(heightCol) else 0
                val size = if (sizeCol >= 0) cursor.getLong(sizeCol) else 0L
                val bucket = if (bucketCol >= 0) cursor.getString(bucketCol) else null
                val date = if (dateCol >= 0) cursor.getLong(dateCol) else 0L
                result.add(
                    PlayerVideoItem(
                        id = id,
                        uri = uri,
                        title = name?.takeIf { it.isNotBlank() } ?: "Untitled video",
                        durationMs = duration.coerceAtLeast(0L),
                        width = width.coerceAtLeast(0),
                        height = height.coerceAtLeast(0),
                        sizeBytes = size.coerceAtLeast(0L),
                        bucket = bucket?.takeIf { it.isNotBlank() } ?: "Device videos",
                        dateAdded = date,
                    ),
                )
            }
        }
    }
    return result
}

@Composable
fun MobileLibraryScreen(
    engine: OverPulsePlayerEngine,
    onPlay: (Uri, String, Long?) -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val permission = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
        Manifest.permission.READ_MEDIA_VIDEO
    } else {
        Manifest.permission.READ_EXTERNAL_STORAGE
    }
    var granted by remember {
        mutableStateOf(ContextCompat.checkSelfPermission(context, permission) == PackageManager.PERMISSION_GRANTED)
    }
    val permissionLauncher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { result ->
        granted = result
    }
    LaunchedEffect(permission) {
        if (!granted) permissionLauncher.launch(permission)
    }
    var videos by remember { mutableStateOf<List<PlayerVideoItem>>(emptyList()) }
    var loading by remember { mutableStateOf(true) }
    var queryNonce by remember { mutableStateOf(0) }
    LaunchedEffect(granted, queryNonce) {
        if (granted) {
            loading = true
            videos = withContext(Dispatchers.IO) { loadDeviceVideos(context) }
            loading = false
        } else {
            loading = false
        }
    }
    var resumeEntries by remember { mutableStateOf<List<ResumeEntry>>(emptyList()) }
    LaunchedEffect(queryNonce, engine.currentUri) {
        resumeEntries = runCatching { engine.loadResumeEntries() }.getOrDefault(emptyList())
    }
    var selectedFolder by remember { mutableStateOf<String?>(null) }
    var selectedCategory by remember { mutableStateOf("ALL") }
    val folders = remember(videos) {
        videos.map { it.bucket }.filter { it.isNotBlank() }.distinct().sorted()
    }
    val filtered = remember(videos, selectedFolder, selectedCategory) {
        videos.filter { item ->
            val folderOk = selectedFolder == null || item.bucket == selectedFolder
            val title = item.title.lowercase()
            val bucket = item.bucket.lowercase()
            val categoryOk = when (selectedCategory) {
                "SCREEN RECORDINGS" -> bucket.contains("screen") || bucket.contains("record") || title.contains("screen record")
                "GAME CLIPS" -> bucket.contains("game") || bucket.contains("clip") || title.contains("game") || title.contains("clip")
                else -> true
            }
            folderOk && categoryOk
        }
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(OverPulseColors.Obsidian)
            .statusBarsPadding()
            .navigationBarsPadding(),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth().padding(start = 18.dp, end = 18.dp, top = 14.dp, bottom = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(Modifier.weight(1f)) {
                Text(
                    text = "OVERPULSE PLAYER",
                    style = MaterialTheme.typography.headlineSmall,
                    color = OverPulseColors.Cyan,
                )
                Text(
                    text = "Holographic Media Hub • ${engine.socProfile.vendor} • ${engine.socProfile.gpu}",
                    style = MaterialTheme.typography.labelSmall,
                    color = OverPulseColors.Dim,
                )
            }
            GlassButton(onClick = { queryNonce += 1 }) {
                Text("REFRESH", style = MaterialTheme.typography.labelSmall, color = OverPulseColors.Ice)
            }
        }

        if (!granted) {
            Box(
                modifier = Modifier.fillMaxSize().padding(24.dp),
                contentAlignment = Alignment.Center,
            ) {
                Column(
                    modifier = Modifier
                        .clip(RoundedCornerShape(24.dp))
                        .background(OverPulseColors.GlassScrim)
                        .border(1.dp, Brush.horizontalGradient(OverPulseColors.AccentGradient), RoundedCornerShape(24.dp))
                        .padding(22.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Text("VIDEO ACCESS NEEDED", style = MaterialTheme.typography.titleMedium, color = OverPulseColors.Cyan)
                    Spacer(Modifier.height(8.dp))
                    Text(
                        "Grant video access to browse device folders, screen recordings, and game clips.",
                        style = MaterialTheme.typography.bodySmall,
                        color = OverPulseColors.Dim,
                    )
                    Spacer(Modifier.height(14.dp))
                    GlassButton(onClick = { permissionLauncher.launch(permission) }) {
                        Text("GRANT VIDEO ACCESS", style = MaterialTheme.typography.labelSmall, color = OverPulseColors.Ice)
                    }
                }
            }
            return@Column
        }

        if (resumeEntries.isNotEmpty()) {
            SectionHeader("CONTINUE WATCHING")
            LazyRow(
                contentPadding = PaddingValues(horizontal = 18.dp),
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                items(count = resumeEntries.size, key = { index -> "resume-${resumeEntries[index].uri}" }) { index ->
                    val entry = resumeEntries[index]
                    ContinueWatchingCard(
                        entry = entry,
                        onPlay = { onPlay(Uri.parse(entry.uri), entry.title, entry.positionMs) },
                        onRemove = {
                            scope.launch {
                                engine.clearResumeEntry(entry.uri)
                                resumeEntries = runCatching { engine.loadResumeEntries() }.getOrDefault(emptyList())
                            }
                        },
                    )
                }
            }
            Spacer(Modifier.height(8.dp))
        }

        SectionHeader("LIBRARY")
        Row(
            modifier = Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 18.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            listOf("ALL", "SCREEN RECORDINGS", "GAME CLIPS").forEach { category ->
                FilterChipButton(
                    label = category,
                    active = selectedCategory == category,
                    onClick = { selectedCategory = category },
                )
            }
        }
        Spacer(Modifier.height(8.dp))
        Row(
            modifier = Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 18.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            FilterChipButton(
                label = "ALL FOLDERS",
                active = selectedFolder == null,
                onClick = { selectedFolder = null },
            )
            folders.forEach { folder ->
                FilterChipButton(
                    label = folder,
                    active = selectedFolder == folder,
                    onClick = { selectedFolder = folder },
                )
            }
        }
        Spacer(Modifier.height(10.dp))

        Box(Modifier.weight(1f).fillMaxWidth()) {
            when {
                loading -> Text(
                    text = "SCANNING MEDIASTORE...",
                    style = MaterialTheme.typography.labelSmall,
                    color = OverPulseColors.Cyan,
                    modifier = Modifier.align(Alignment.Center),
                )
                filtered.isEmpty() -> Text(
                    text = "No videos found in this view.",
                    style = MaterialTheme.typography.bodyMedium,
                    color = OverPulseColors.Dim,
                    modifier = Modifier.align(Alignment.Center),
                )
                else -> LazyVerticalGrid(
                    columns = GridCells.Adaptive(minSize = 160.dp),
                    contentPadding = PaddingValues(start = 18.dp, end = 18.dp, top = 4.dp, bottom = 28.dp),
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    items(filtered, key = { it.id }) { item ->
                        VideoCard(item = item, onClick = { onPlay(item.uri, item.title, null) })
                    }
                }
            }
        }
    }
}

@Composable
private fun SectionHeader(title: String) {
    Text(
        text = title,
        style = MaterialTheme.typography.labelSmall,
        color = OverPulseColors.Violet,
        modifier = Modifier.padding(start = 18.dp, end = 18.dp, top = 8.dp, bottom = 6.dp),
    )
}

@Composable
private fun FilterChipButton(label: String, active: Boolean, onClick: () -> Unit) {
    GlassButton(active = active, onClick = onClick) {
        Text(
            text = label,
            style = MaterialTheme.typography.labelSmall,
            color = if (active) OverPulseColors.Cyan else OverPulseColors.Ice,
        )
    }
}

@Composable
private fun ContinueWatchingCard(
    entry: ResumeEntry,
    onPlay: () -> Unit,
    onRemove: () -> Unit,
) {
    val fraction = if (entry.durationMs > 0L) {
        (entry.positionMs.toFloat() / entry.durationMs.toFloat()).coerceIn(0f, 1f)
    } else {
        0f
    }
    Column(
        modifier = Modifier
            .width(220.dp)
            .clip(RoundedCornerShape(20.dp))
            .background(OverPulseColors.GlassScrim)
            .border(1.dp, Brush.horizontalGradient(OverPulseColors.AccentGradient), RoundedCornerShape(20.dp))
            .clickable(onClick = onPlay)
            .padding(12.dp),
    ) {
        Text(
            text = entry.title,
            style = MaterialTheme.typography.titleSmall,
            color = OverPulseColors.Ice,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
        Spacer(Modifier.height(8.dp))
        Box(
            modifier = Modifier.fillMaxWidth().height(6.dp).clip(RoundedCornerShape(999.dp)).background(Color.White.copy(alpha = 0.14f)),
        ) {
            Box(
                modifier = Modifier
                    .fillMaxWidth(fraction.coerceAtLeast(0.02f))
                    .fillMaxHeight()
                    .background(Brush.horizontalGradient(OverPulseColors.AccentGradient)),
            )
        }
        Spacer(Modifier.height(8.dp))
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                text = "${formatTimeMs(entry.positionMs)} / ${formatTimeMs(entry.durationMs)}",
                style = MaterialTheme.typography.labelSmall,
                color = OverPulseColors.Dim,
            )
            Text(
                text = "REMOVE",
                style = MaterialTheme.typography.labelSmall,
                color = OverPulseColors.Violet,
                modifier = Modifier.clickable(onClick = onRemove).padding(4.dp),
            )
        }
    }
}

@Composable
private fun VideoCard(item: PlayerVideoItem, onClick: () -> Unit) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(20.dp))
            .background(OverPulseColors.GlassScrim)
            .border(1.dp, Brush.horizontalGradient(OverPulseColors.AccentGradient), RoundedCornerShape(20.dp))
            .clickable(onClick = onClick)
            .padding(10.dp),
    ) {
        VideoThumbnail(item)
        Spacer(Modifier.height(8.dp))
        Text(
            text = item.title,
            style = MaterialTheme.typography.titleSmall,
            color = OverPulseColors.Ice,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
        Spacer(Modifier.height(4.dp))
        Text(
            text = "${formatTimeMs(item.durationMs)} • ${item.bucket}",
            style = MaterialTheme.typography.labelSmall,
            color = OverPulseColors.Dim,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

@Composable
private fun VideoThumbnail(item: PlayerVideoItem) {
    val context = LocalContext.current
    val bitmap by produceState<Bitmap?>(initialValue = null, item.uri) {
        value = withContext(Dispatchers.IO) {
            runCatching {
                context.contentResolver.loadThumbnail(item.uri, Size(384, 216), null)
            }.getOrNull()
        }
    }
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .aspectRatio(16f / 9f)
            .clip(RoundedCornerShape(14.dp))
            .background(Color(0xFF0A0E17)),
        contentAlignment = Alignment.Center,
    ) {
        val frame = bitmap
        if (frame != null) {
            Image(
                bitmap = frame.asImageBitmap(),
                contentDescription = item.title,
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize(),
            )
        } else {
            Text("▶", color = OverPulseColors.Cyan, fontSize = 26.sp)
        }
        Row(
            modifier = Modifier.align(Alignment.TopStart).padding(6.dp),
            horizontalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            if (item.is4k) BadgeChip("4K")
            if (item.isHdr) BadgeChip("HDR")
            if (item.isHighFps) BadgeChip("60FPS")
            BadgeChip(item.codecBadge)
        }
    }
}

@Composable
private fun BadgeChip(text: String) {
    Box(
        modifier = Modifier
            .clip(RoundedCornerShape(999.dp))
            .background(Color(0xCC0A0E17))
            .border(1.dp, OverPulseColors.Cyan.copy(alpha = 0.55f), RoundedCornerShape(999.dp))
            .padding(horizontal = 7.dp, vertical = 3.dp),
    ) {
        Text(
            text = text,
            style = MaterialTheme.typography.labelSmall,
            color = OverPulseColors.Cyan,
            maxLines = 1,
        )
    }
}
LIBRARY_KT
  atomic_write "$SRC_DIR/MainActivity.kt" 0644 <<'MAIN_KT'
package com.overpulse.player

import android.app.PendingIntent
import android.app.PictureInPictureParams
import android.app.RemoteAction
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.graphics.drawable.Icon
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.util.Rational
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedCallback
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import java.lang.ref.WeakReference

class MainActivity : ComponentActivity() {
    private var engine by mutableStateOf<OverPulsePlayerEngine?>(null)
    private var showLibrary by mutableStateOf(true)
    private var activeUri: Uri? = null
    private var activeTitle: String? = null
    private var activeStartMs: Long? = null

    private val backCallback = object : OnBackPressedCallback(true) {
        override fun handleOnBackPressed() {
            if (!showLibrary) {
                showLibrary = true
            } else {
                finish()
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        applyImmersiveMode()
        onBackPressedDispatcher.addCallback(this, backCallback)
        parseIntent(intent)
        ensureEngine()
        setContent {
            OverPulsePlayerTheme {
                val current = engine
                if (current != null) {
                    if (showLibrary || current.currentUri == null) {
                        MobileLibraryScreen(
                            engine = current,
                            onPlay = { uri, title, startMs -> openMedia(uri, title, startMs) },
                        )
                    } else {
                        PlayerScreen(
                            activity = this@MainActivity,
                            engine = current,
                            onOpenLibrary = { showLibrary = true },
                            onExit = { finish() },
                        )
                    }
                } else {
                    Box(Modifier.fillMaxSize().background(OverPulseColors.Obsidian))
                }
            }
        }
    }

    override fun onStart() {
        super.onStart()
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        ensureEngine()
    }

    override fun onStop() {
        super.onStop()
        if (!isInPictureInPictureMode) {
            releaseEngine()
            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
    }

    override fun onDestroy() {
        releaseEngine()
        onBackPressedDispatcher.removeCallback(backCallback)
        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        super.onDestroy()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        when (intent.action) {
            Intent.ACTION_VIEW -> {
                val uri = intent.data ?: return
                val title = intent.getStringExtra(Intent.EXTRA_TITLE)
                val startMs = intent.getLongExtra("start_position_ms", 0L).takeIf { it > 0L }
                openMedia(uri, title, startMs)
            }
            Intent.ACTION_MAIN -> showLibrary = true
        }
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        val current = engine ?: return
        if (current.isPlaying && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            runCatching { enterPictureInPictureMode(buildPipParams(current)) }
        }
    }

    override fun onPictureInPictureModeChanged(isInPictureInPictureMode: Boolean, newConfig: Configuration) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        val current = engine ?: return
        if (isInPictureInPictureMode) {
            current.hideHud()
        } else {
            current.showHud()
        }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) hideSystemBars()
    }

    private fun parseIntent(intent: Intent?) {
        if (intent == null) return
        if (intent.action == Intent.ACTION_VIEW && intent.data != null) {
            activeUri = intent.data
            activeTitle = intent.getStringExtra(Intent.EXTRA_TITLE)
            activeStartMs = intent.getLongExtra("start_position_ms", 0L).takeIf { it > 0L }
            showLibrary = false
        }
    }

    private fun openMedia(uri: Uri, title: String?, startMs: Long?) {
        activeUri = uri
        activeTitle = title
        activeStartMs = startMs
        showLibrary = false
        val current = engine
        if (current != null) {
            current.prepare(uri, title, playWhenReady = true, startPositionMs = startMs)
            activeStartMs = null
        } else {
            ensureEngine()
        }
    }

    private fun ensureEngine(): OverPulsePlayerEngine {
        val existing = engine
        if (existing != null) return existing
        val created = OverPulsePlayerEngine(applicationContext)
        engine = created
        MediaActionReceiver.engineRef = WeakReference(created)
        val uri = activeUri
        if (uri != null && !showLibrary) {
            created.prepare(uri, activeTitle, playWhenReady = true, startPositionMs = activeStartMs)
            activeStartMs = null
        }
        return created
    }

    private fun releaseEngine() {
        engine?.release()
        engine = null
        MediaActionReceiver.engineRef = null
    }

    private fun applyImmersiveMode() {
        WindowCompat.setDecorFitsSystemWindows(window, false)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            window.attributes = window.attributes.apply {
                layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
            }
        }
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        hideSystemBars()
    }

    private fun hideSystemBars() {
        val controller = WindowInsetsControllerCompat(window, window.decorView)
        controller.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        controller.hide(WindowInsetsCompat.Type.systemBars())
    }

    private fun buildPipParams(engine: OverPulsePlayerEngine): PictureInPictureParams {
        val width = engine.videoWidth.takeIf { it > 0 } ?: 16
        val height = engine.videoHeight.takeIf { it > 0 } ?: 9
        val ratio = (width.toFloat() / height.toFloat()).coerceIn(0.42f, 2.39f)
        val rational = if (ratio >= 1f) {
            Rational((ratio * 1000f).toInt().coerceAtLeast(1), 1000)
        } else {
            Rational(1000, (1000f / ratio).toInt().coerceAtLeast(1))
        }
        val actions = listOf(
            RemoteAction(
                Icon.createWithResource(this, android.R.drawable.ic_media_rew),
                "Back 10 seconds",
                "Seek back 10 seconds",
                actionPendingIntent(MediaActionReceiver.ACTION_SEEK_BACK, 101),
            ),
            RemoteAction(
                Icon.createWithResource(this, if (engine.isPlaying) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play),
                if (engine.isPlaying) "Pause" else "Play",
                "Play or pause",
                actionPendingIntent(MediaActionReceiver.ACTION_TOGGLE_PLAY, 102),
            ),
            RemoteAction(
                Icon.createWithResource(this, android.R.drawable.ic_media_ff),
                "Forward 10 seconds",
                "Seek forward 10 seconds",
                actionPendingIntent(MediaActionReceiver.ACTION_SEEK_FORWARD, 103),
            ),
        )
        return PictureInPictureParams.Builder()
            .setAspectRatio(rational)
            .setActions(actions)
            .build()
    }

    private fun actionPendingIntent(action: String, requestCode: Int): PendingIntent {
        val intent = Intent(this, MediaActionReceiver::class.java).setAction(action)
        return PendingIntent.getBroadcast(
            this,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }
}

class MediaActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context?, intent: Intent?) {
        val engine = engineRef?.get() ?: return
        when (intent?.action) {
            ACTION_TOGGLE_PLAY -> engine.togglePlayPause()
            ACTION_SEEK_BACK -> engine.seekBy(-10_000L)
            ACTION_SEEK_FORWARD -> engine.seekBy(10_000L)
        }
    }

    companion object {
        @Volatile
        var engineRef: WeakReference<OverPulsePlayerEngine>? = null
        const val ACTION_TOGGLE_PLAY = "com.overpulse.player.action.TOGGLE_PLAY"
        const val ACTION_SEEK_BACK = "com.overpulse.player.action.SEEK_BACK"
        const val ACTION_SEEK_FORWARD = "com.overpulse.player.action.SEEK_FORWARD"
    }
}
MAIN_KT
}

validate_module() {
  local required=(Android.bp AndroidManifest.xml src/com/overpulse/player/Theme.kt src/com/overpulse/player/OverPulsePlayerEngine.kt src/com/overpulse/player/MobileGestureLayer.kt src/com/overpulse/player/HolographicHud.kt src/com/overpulse/player/MobileLibraryScreen.kt src/com/overpulse/player/MainActivity.kt res/values/strings.xml res/values/colors.xml res/values/themes.xml res/drawable/ic_overpulse_player.xml)
  local rel
  for rel in "${required[@]}"; do
    [ -f "$MODULE_DIR/$rel" ] || err "validation failed: missing $rel"
  done

  local -a xml_files=()
  local f
  while IFS= read -r -d '' f; do xml_files+=("$f"); done < <(find "$MODULE_DIR" -type f -name '*.xml' -print0 | LC_ALL=C sort -z)
  if command -v xmllint >/dev/null 2>&1; then
    for f in "${xml_files[@]}"; do
      xmllint --noout "$f" || err "xmllint failed: ${f#$MODULE_DIR/}"
    done
    log "xmllint validated ${#xml_files[@]} XML files"
  else
    log "xmllint not found; using Python XML parser"
  fi

  if ! python3 - "$MODULE_DIR" "$AOSP_ROOT" <<'VALIDATE_PY'
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

module = Path(sys.argv[1])
aosp = Path(sys.argv[2])
errors = []

def check(cond, message):
    if not cond:
        errors.append(message)

kt_files = [
    "Theme.kt",
    "OverPulsePlayerEngine.kt",
    "MobileGestureLayer.kt",
    "HolographicHud.kt",
    "MobileLibraryScreen.kt",
    "MainActivity.kt",
]
xml_files = sorted(module.rglob("*.xml"))
check(len(xml_files) >= 5, "expected manifest and resource XML files")

NS = "{http://schemas.android.com/apk/res/android}"
def attr(el, name):
    return el.attrib.get(NS + name, el.attrib.get(name))

for xf in xml_files:
    try:
        root = ET.parse(xf).getroot()
    except Exception as exc:
        errors.append(f"invalid XML {xf.relative_to(module)}: {exc}")
        continue
    if xf.name == "AndroidManifest.xml":
        check(root.tag == "manifest" and root.attrib.get("package") == "com.overpulse.player", "manifest package is not com.overpulse.player")
        perms = {attr(el, "name") for el in root.findall("uses-permission")}
        for perm in (
            "android.permission.READ_MEDIA_VIDEO",
            "android.permission.FOREGROUND_SERVICE_MEDIA_PLAYBACK",
            "android.permission.FOREGROUND_SERVICE",
        ):
            check(perm in perms, f"manifest missing permission: {perm}")
        app = root.find("application")
        check(app is not None, "manifest missing application element")
        if app is not None:
            check(attr(app, "usesCleartextTraffic") == "true", "application must allow cleartext http streams")
            check(attr(app, "hardwareAccelerated") == "true", "application must enable hardware acceleration")
            check(attr(app, "theme") == "@style/Theme.OverPulsePlayer", "application theme is wrong")
            acts = app.findall("activity")
            main = next((a for a in acts if attr(a, "name") in (".MainActivity", "com.overpulse.player.MainActivity")), None)
            check(main is not None, "manifest missing MainActivity")
            if main is not None:
                check(attr(main, "exported") == "true", "MainActivity must be exported")
                check(attr(main, "supportsPictureInPicture") == "true", "MainActivity must support picture-in-picture")
                check(attr(main, "resizeableActivity") == "true", "MainActivity must be resizeable")
                changes = attr(main, "configChanges") or ""
                for change in ("screenSize", "smallestScreenSize", "screenLayout", "orientation"):
                    check(change in changes, f"configChanges missing {change}")
                has_launcher = False
                has_view = False
                has_extensions = False
                for flt in main.findall("intent-filter"):
                    actions = {attr(a, "name") for a in flt.findall("action")}
                    cats = {attr(c, "name") for c in flt.findall("category")}
                    datas = flt.findall("data")
                    schemes = {attr(d, "scheme") for d in datas if attr(d, "scheme")}
                    mimes = {attr(d, "mimeType") for d in datas if attr(d, "mimeType")}
                    paths = [attr(d, "pathPattern") for d in datas if attr(d, "pathPattern")]
                    if "android.intent.action.MAIN" in actions and "android.intent.category.LAUNCHER" in cats:
                        has_launcher = True
                    if (
                        "android.intent.action.VIEW" in actions
                        and "android.intent.category.DEFAULT" in cats
                        and "android.intent.category.BROWSABLE" in cats
                        and {"file", "content", "http", "https"} <= schemes
                        and "video/*" in mimes
                        and any("mpegurl" in m.lower() for m in mimes)
                        and any("dash" in m.lower() for m in mimes)
                    ):
                        has_view = True
                    if (
                        "android.intent.action.VIEW" in actions
                        and "android.intent.category.DEFAULT" in cats
                        and {"file", "content"} <= schemes
                        and all(any(ext in p for p in paths) for ext in (".mp4", ".mkv", ".webm", ".mov", ".avi", ".ts", ".m3u8", ".mpd"))
                    ):
                        has_extensions = True
                check(has_launcher, "missing MAIN/LAUNCHER intent filter")
                check(has_view, "missing ACTION_VIEW video/stream intent filter")
                check(has_extensions, "missing file extension ACTION_VIEW filters")
            receiver = next((r for r in app.findall("receiver") if attr(r, "name") in (".MediaActionReceiver", "com.overpulse.player.MediaActionReceiver")), None)
            check(receiver is not None and attr(receiver, "exported") == "false", "MediaActionReceiver missing or exported")

bp_path = module / "Android.bp"
check(bp_path.is_file(), "missing Android.bp")
if bp_path.is_file():
    bp = bp_path.read_text("utf-8")
    check(bp.count("{") == bp.count("}"), "Android.bp braces are not balanced")
    check("android_app {" in bp, "Android.bp must define android_app")
    for needle in (
        'name: "OverPulsePlayer"',
        'package_name: "com.overpulse.player"',
        'srcs: ["src/**/*.kt"]',
        'resource_dirs: ["res"]',
        'manifest: "AndroidManifest.xml"',
        "platform_apis: true",
        "privileged: true",
        'certificate: "platform"',
        '"androidx.compose.material3_material3"',
        '"androidx.compose.foundation_foundation"',
        '"androidx.media3_media3-exoplayer"',
        '"androidx.media3_media3-ui-compose"',
        '"androidx.media3_media3-session"',
        '"androidx.media3_media3-datasource"',
        '"androidx.datastore_datastore-preferences"',
    ):
        check(needle in bp, f"Android.bp missing: {needle}")
    check("media3-decoder-ffmpeg" in bp, "Android.bp missing ffmpeg fallback note")
    check(not re.search(r"\bTODO\b|\bFIXME\b", bp), "Android.bp has TODO/FIXME")

def strip_kotlin(source):
    out = []
    i = 0
    n = len(source)
    block_depth = 0
    while i < n:
        c = source[i]
        nxt = source[i + 1] if i + 1 < n else ""
        if block_depth > 0:
            if c == "/" and nxt == "*":
                block_depth += 1
                i += 2
            elif c == "*" and nxt == "/":
                block_depth -= 1
                i += 2
            else:
                if c == "\n":
                    out.append("\n")
                i += 1
            continue
        if c == "/" and nxt == "/":
            i += 2
            while i < n and source[i] != "\n":
                i += 1
            continue
        if c == "/" and nxt == "*":
            block_depth = 1
            i += 2
            continue
        if source.startswith('"""', i):
            i += 3
            while i < n and not source.startswith('"""', i):
                if source[i] == "\n":
                    out.append("\n")
                i += 1
            i += 3
            continue
        if c == '"':
            i += 1
            while i < n:
                ch = source[i]
                if ch == "\\":
                    i += 2
                    continue
                if ch == '"':
                    i += 1
                    break
                if ch == "\n":
                    out.append("\n")
                i += 1
            continue
        if c == "'":
            i += 1
            while i < n:
                ch = source[i]
                if ch == "\\":
                    i += 2
                    continue
                if ch == "'":
                    i += 1
                    break
                i += 1
            continue
        out.append(c)
        i += 1
    return "".join(out)

requirements = {
    "Theme.kt": ["object OverPulseColors", "fun OverPulsePlayerTheme", "Color(0xFF000000)", "Color(0xFF00F0FF)", "Color(0xFF9D4EDD)", "0.68f"],
    "OverPulsePlayerEngine.kt": [
        "class OverPulsePlayerEngine", "preferencesDataStore", "DataStore<Preferences>",
        "ExoPlayer.Builder", "MediaSession.Builder", "DefaultRenderersFactory", "setAudioAttributes",
        "ACTION_MEDIA_METADATA_UPDATE", "matchDisplayRefreshRate", "fun prepare(", "fun release(",
        "fun seekBy(", "fun beginTemporaryBoost", "fun endTemporaryBoost", "fun setSpeed",
        "fun setNightMode", "fun setExternalSubtitle", "DynamicsProcessing", "fun loadResumeEntries",
        "fun applyPinch", "MediaCodecList", "HDR_TYPE_HDR10_PLUS", "HDR_TYPE_DOLBY_VISION",
    ],
    "MobileGestureLayer.kt": [
        "fun MobileGestureLayer", "detectTapGestures", "awaitEachGesture", "beginScrub",
        "previewScrubBy", "commitScrubPreview", "beginTemporaryBoost", "applyPinch",
        "STREAM_MUSIC", "screenBrightness", "10_000L", "0.35f", "0.65f", "380L",
    ],
    "HolographicHud.kt": [
        "fun PlayerScreen", "fun HolographicHud", "fun CrystalScrubBar", "ModalBottomSheet",
        "2.0x >>", "TRACKS & SPEED", "NIGHT MODE", "LOAD EXTERNAL", "AndroidView", "PlayerView",
        "RESIZE_MODE_ZOOM", "AnimatedVisibility", "graphicsLayer", "seekBy(-10_000L)", "seekBy(10_000L)",
    ],
    "MobileLibraryScreen.kt": [
        "fun MobileLibraryScreen", "MediaStore.Video.Media", "loadThumbnail", "CONTINUE WATCHING",
        "LazyVerticalGrid", "SCREEN RECORDINGS", "GAME CLIPS", "4K", "HDR", "60FPS", "produceState",
    ],
    "MainActivity.kt": [
        "class MainActivity", "ComponentActivity", "ACTION_VIEW", "enterPictureInPictureMode",
        "onUserLeaveHint", "PictureInPictureParams.Builder", "RemoteAction",
        "LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES", "MediaActionReceiver", "override fun onStop",
        "override fun onDestroy", "onPictureInPictureModeChanged",
    ],
}

for name in kt_files:
    path = module / "src/com/overpulse/player" / name
    if not path.is_file():
        errors.append(f"missing Kotlin file: {name}")
        continue
    source = path.read_text("utf-8")
    check(re.search(r"^package com\.overpulse\.player\s*$", source, re.M) is not None, f"{name}: wrong package")
    check(re.search(r"\bTODO\b|\bFIXME\b|NotImplementedError", source) is None, f"{name}: has TODO/FIXME/stub")
    stripped = strip_kotlin(source)
    stack = []
    pairs = {")": "(", "]": "[", "}": "{"}
    balanced = True
    for ch in stripped:
        if ch in "([{":
            stack.append(ch)
        elif ch in ")]}":
            if not stack or stack[-1] != pairs[ch]:
                balanced = False
                break
            stack.pop()
    if stack:
        balanced = False
    check(balanced, f"{name}: unbalanced brackets")
    check("import " in source, f"{name}: missing imports")
    for needle in requirements[name]:
        check(needle in source, f"{name}: missing {needle}")

active_products = []
for p in sorted(aosp.glob("device/*/*/overpulse*.mk")):
    if not p.is_file() or p.name.endswith(".bak") or p.name.endswith(("_unified.mk", "_holo.mk", "_desktop.mk", "_player.mk")):
        continue
    text = p.read_text("utf-8", errors="replace")
    if re.search(r"^\s*PRODUCT_NAME\s*:?=", text, re.M):
        active_products.append(p)
if not active_products:
    vendor_common = aosp / "vendor/overpulse/config/common.mk"
    if vendor_common.is_file():
        active_products.append(vendor_common)

def lists_player(text):
    return re.search(r"(^|\s)OverPulsePlayer(\s|\\|$)", text) is not None

wired = False
for p in active_products:
    text = p.read_text("utf-8", errors="replace")
    if lists_player(text) or "inherit-product, device/overpulse/common/overpulse_player.mk" in text:
        wired = True
fallback_mk = aosp / "device/overpulse/common/overpulse_player.mk"
if fallback_mk.is_file() and lists_player(fallback_mk.read_text("utf-8", errors="replace")):
    wired = True
if active_products:
    check(wired, "active product makefile does not include OverPulsePlayer")

if errors:
    for item in errors:
        print(f"validate: {item}", file=sys.stderr)
    sys.exit(1)
print("validate: XML resources, Android.bp, Kotlin syntax, manifest, and product wiring are valid")
VALIDATE_PY
  then
    err "OverPulsePlayer validation failed"
  fi
  log "validated ${#required[@]} module files"
}

if [ "$CI_VALIDATE" -eq 1 ]; then
  validate_module
  log "CI validation passed (read-only)"
  exit 0
fi

FFMPEG_LIB="$(detect_ffmpeg_decoder)"
if [ -n "$FFMPEG_LIB" ]; then
  log "media3 decoder-ffmpeg module found; including $FFMPEG_LIB"
else
  log "media3 decoder-ffmpeg module not found; platform codecs with software fallback"
fi
[ "$PATCH_ONLY" -eq 1 ] && log "patch-only mode: writing module and product wiring"

mkdir -p "$SRC_DIR" "$RES_VALUES" "$RES_DRAWABLE"

write_module_files

wire_product_makefiles
validate_module
log "OverPulsePlayer generated and validated at $MODULE_DIR"
