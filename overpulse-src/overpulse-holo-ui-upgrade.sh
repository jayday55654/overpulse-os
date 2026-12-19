#!/usr/bin/env bash
# ==============================================================================
# OverPulse OS - 4D Holographic UI, Diamond Launcher & AI Companion Super Script
# Targets: AOSP (Android 15/16/17+) | Integrates with overpulse-ai-gaming-master.sh
# ==============================================================================
set -euo pipefail

AOSP_ROOT="${AOSP_ROOT:-$(pwd)}"
MODE="${1:-apply}"

log()  { printf '\033[1;36m[OVERPULSE-HOLO]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[WARN]\033[0m %s\n' "$*"; }
err()  { printf '\033[1;31m[ERROR]\033[0m %s\n' "$*" >&2; exit 1; }

case "$MODE" in
  -h|--help)
    echo "Usage: $0 [apply]"
    echo "Set AOSP_ROOT to the AOSP source root (default: current directory)."
    exit 0
    ;;
  apply) ;;
  *) warn "unknown mode '$MODE'; running apply" ;;
esac

PKG_BASE="$AOSP_ROOT/packages/apps/OverPulseHoloSuite"
DEVICE_MK_DIR="$AOSP_ROOT/device/overpulse/common"

create_directories() {
    log "Creating AOSP module directories under $PKG_BASE..."
    mkdir -p \
        "$PKG_BASE/shaders" \
        "$PKG_BASE/src/com/overpulse/holo/shaders" \
        "$PKG_BASE/src/com/overpulse/holo/sensors" \
        "$PKG_BASE/src/com/overpulse/holo/notify" \
        "$PKG_BASE/src/com/overpulse/holo/companion" \
        "$PKG_BASE/src/com/overpulse/holo/launcher" \
        "$PKG_BASE/src/com/overpulse/holo/wizard" \
        "$PKG_BASE/res/values" \
        "$PKG_BASE/res/xml" \
        "$DEVICE_MK_DIR/permissions" \
        "$DEVICE_MK_DIR/overlay/frameworks/base/packages/SettingsProvider/res/values"
}

write_agsl_shaders() {
    log "Writing AGSL 4D Hologram, RGB Galaxy-Sparkle Diamond & Transition Shaders..."

    cat <<'EOF' > "$PKG_BASE/src/com/overpulse/holo/shaders/HoloShaders.kt"
package com.overpulse.holo.shaders

import android.graphics.RuntimeShader
import android.os.Build
import androidx.annotation.RequiresApi

@RequiresApi(Build.VERSION_CODES.TIRAMISU)
object HoloShaders {

    // 1. 4D Holographic Liquid-Crystal Bubble Shader (Gyroscope Z-Depth + Chromatic Split)
    const val HOLO_BUBBLE_AGSL = """
        uniform shader content;
        uniform float2 resolution;
        uniform float time;
        uniform float2 gyroTilt;
        uniform float3 primaryTint;
        uniform float3 secondaryTint;

        half4 main(float2 fragCoord) {
            float2 uv = fragCoord / resolution;
            float shift = 0.0045 + (gyroTilt.x * 0.0035);
            half r = content.eval(fragCoord + float2(shift * resolution.x, 0.0)).r;
            half g = content.eval(fragCoord).g;
            half b = content.eval(fragCoord - float2(shift * resolution.x, 0.0)).b;
            half a = content.eval(fragCoord).a;

            float scanline = sin(fragCoord.y * 1.4 + time * 4.5) * 0.032;
            float edge = smoothstep(0.40, 0.50, max(abs(uv.x - 0.5), abs(uv.y - 0.5)));
            float shimmer = sin((uv.x + uv.y + gyroTilt.x + gyroTilt.y) * 6.2831) * 0.5 + 0.5;
            half3 rim = half3(mix(primaryTint, secondaryTint, shimmer)) * half(edge) * half(0.72);

            return half4(half3(r, g, b) + rim - half(scanline), a);
        }
    """

    // 2. Diamond Crystal Tile Shader with Subtle RGB Galaxy-Sparkle Border
    const val DIAMOND_GALAXY_AGSL = """
        uniform shader content;
        uniform float2 resolution;
        uniform float time;
        uniform float2 gyroTilt;

        float hash21(float2 p) {
            p = fract(p * float2(123.34, 456.21));
            p += dot(p, p + 45.32);
            return fract(p.x * p.y);
        }

        half4 main(float2 fragCoord) {
            float2 uv = fragCoord / resolution;
            half4 base = content.eval(fragCoord);

            // Diamond distance field (L1 norm centered at 0.5)
            float2 centered = abs(uv - 0.5) * 2.0;
            float diamondDist = centered.x + centered.y;

            // Subtle faceted inner glass refraction
            float facet = sin((uv.x - uv.y + gyroTilt.x) * 9.0) * 0.04;

            // Delicate RGB galaxy stardust sparkles concentrated near the diamond border
            float borderBand = smoothstep(0.76, 0.96, diamondDist) * (1.0 - smoothstep(0.96, 1.02, diamondDist));
            float2 starGrid = floor(uv * 38.0);
            float rnd = hash21(starGrid);
            float twinkle = sin(time * (2.5 + rnd * 4.0) + rnd * 6.2831) * 0.5 + 0.5;
            float starMask = step(0.84, rnd) * twinkle * borderBand;

            // Prismatic RGB galaxy hue cycling along border
            float angle = atan(uv.y - 0.5, uv.x - 0.5) + time * 0.4 + gyroTilt.x;
            half3 rgbGalaxy = half3(
                0.5 + 0.5 * sin(angle),
                0.5 + 0.5 * sin(angle + 2.094),
                0.5 + 0.5 * sin(angle + 4.188)
            );

            half3 rimGlow = rgbGalaxy * half(borderBand) * half(0.35);
            half3 sparkles = (rgbGalaxy * half(0.7) + half3(0.35, 0.35, 0.35)) * half(starMask) * half(0.85);

            return half4(base.rgb + half(facet) + rimGlow + sparkles, base.a);
        }
    """

    // 3. Holographic Section Scroll Wave Shader (Silky Page Transition)
    const val SECTION_WAVE_AGSL = """
        uniform shader content;
        uniform float2 resolution;
        uniform float pageOffset; // -1.0 to 1.0
        uniform float time;

        half4 main(float2 fragCoord) {
            float2 uv = fragCoord / resolution;
            float intensity = abs(pageOffset);
            float wave = sin(uv.y * 12.0 + time * 6.0) * 0.015 * intensity;
            float2 sampleCoord = fragCoord + float2(wave * resolution.x, 0.0);

            half r = content.eval(sampleCoord + float2(6.0 * intensity, 0.0)).r;
            half g = content.eval(sampleCoord).g;
            half b = content.eval(sampleCoord - float2(6.0 * intensity, 0.0)).b;
            half a = content.eval(sampleCoord).a;

            half3 sweepGlow = half3(0.0, 0.92, 1.0) * half(intensity) * half(0.18) * half(1.0 - abs(uv.x - 0.5) * 2.0);
            return half4(half3(r, g, b) + sweepGlow, a);
        }
    """

    fun createBubbleShader() = RuntimeShader(HOLO_BUBBLE_AGSL)
    fun createDiamondGalaxyShader() = RuntimeShader(DIAMOND_GALAXY_AGSL)
    fun createSectionWaveShader() = RuntimeShader(SECTION_WAVE_AGSL)
}
EOF
}

write_gyro_sensor_controller() {
    log "Writing 4D Gyroscope Parallax Sensor Controller..."

    cat <<'EOF' > "$PKG_BASE/src/com/overpulse/holo/sensors/GyroParallaxController.kt"
package com.overpulse.holo.sensors

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

data class TiltVector(val x: Float = 0f, val y: Float = 0f)

class GyroParallaxController(context: Context) : SensorEventListener {
    private val sensorManager = context.getSystemService(Context.SENSOR_SERVICE) as SensorManager
    private val rotationSensor: Sensor? = sensorManager.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)

    private val _tilt = MutableStateFlow(TiltVector())
    val tilt: StateFlow<TiltVector> = _tilt.asStateFlow()

    private val rotationMatrix = FloatArray(9)
    private val orientation = FloatArray(3)

    fun start() {
        rotationSensor?.let {
            sensorManager.registerListener(this, it, SensorManager.SENSOR_DELAY_GAME)
        }
    }

    fun stop() {
        sensorManager.unregisterListener(this)
    }

    override fun onSensorChanged(event: SensorEvent) {
        if (event.sensor.type == Sensor.TYPE_ROTATION_VECTOR) {
            SensorManager.getRotationMatrixFromVector(rotationMatrix, event.values)
            SensorManager.getOrientation(rotationMatrix, orientation)
            // Normalize pitch and roll into [-1.0, 1.0] for smooth 4D Z-depth parallax
            val roll = (orientation[2] / 0.6f).coerceIn(-1f, 1f)
            val pitch = (orientation[1] / 0.6f).coerceIn(-1f, 1f)
            _tilt.value = TiltVector(x = roll, y = pitch)
        }
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit
}
EOF
}

write_notification_and_companion() {
    log "Writing 4D Holographic Notification Cascade & Draggable AI Companion Orb..."

    cat <<'EOF' > "$PKG_BASE/src/com/overpulse/holo/notify/HoloNotificationService.kt"
package com.overpulse.holo.notify

import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

data class HoloAlert(
    val key: String,
    val appName: String,
    val title: String,
    val text: String,
    val timestamp: Long
)

class HoloNotificationService : NotificationListenerService() {

    companion object {
        private val _alerts = MutableStateFlow<List<HoloAlert>>(emptyList())
        val alerts: StateFlow<List<HoloAlert>> = _alerts.asStateFlow()

        fun dismissAlert(key: String) {
            _alerts.value = _alerts.value.filterNot { it.key == key }
        }
    }

    override fun onNotificationPosted(sbn: StatusBarNotification) {
        if (sbn.isOngoing) return
        val extras = sbn.notification.extras
        val title = extras.getCharSequence("android.title")?.toString() ?: return
        val body = extras.getCharSequence("android.text")?.toString() ?: ""

        val alert = HoloAlert(
            key = sbn.key,
            appName = sbn.packageName.substringAfterLast('.').replaceFirstChar { it.uppercase() },
            title = title,
            text = body,
            timestamp = sbn.postTime
        )
        _alerts.value = (listOf(alert) + _alerts.value.filterNot { it.key == alert.key }).take(4)
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification) {
        dismissAlert(sbn.key)
    }
}
EOF

    cat <<'EOF' > "$PKG_BASE/src/com/overpulse/holo/companion/DraggableAiCompanionOrb.kt"
package com.overpulse.holo.companion

import androidx.compose.animation.core.*
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch
import kotlin.math.roundToInt

@Composable
fun DraggableAiCompanionOrb(
    companionName: String,
    avatarStyle: String,
    primaryColor: Color = Color(0xFF00F5FF),
    secondaryColor: Color = Color(0xFF9D4EDD),
    initialOffset: Offset? = null
) {
    val scope = rememberCoroutineScope()
    val configuration = LocalConfiguration.current
    val density = LocalDensity.current
    val screenWidthPx = with(density) { configuration.screenWidthDp.dp.toPx() }
    val screenHeightPx = with(density) { configuration.screenHeightDp.dp.toPx() }
    val orbSizePx = with(density) { 84.dp.toPx() }
    val marginPx = with(density) { 24.dp.toPx() }
    val topMarginPx = with(density) { 60.dp.toPx() }
    val bottomMarginPx = with(density) { 80.dp.toPx() }
    val minX = marginPx
    val maxX = (screenWidthPx - orbSizePx - marginPx).coerceAtLeast(minX)
    val minY = topMarginPx
    val maxY = (screenHeightPx - orbSizePx - bottomMarginPx).coerceAtLeast(minY)
    val start = initialOffset ?: Offset(maxX, with(density) { 140.dp.toPx() }.coerceIn(minY, maxY))

    val offsetX = remember { Animatable(start.x.coerceIn(minX, maxX)) }
    val offsetY = remember { Animatable(start.y.coerceIn(minY, maxY)) }
    val infiniteTransition = rememberInfiniteTransition(label = "orbPulse")
    val auraAlpha by infiniteTransition.animateFloat(
        initialValue = 0.45f,
        targetValue = 0.85f,
        animationSpec = infiniteRepeatable(
            animation = tween(1800, easing = FastOutSlowInEasing),
            repeatMode = RepeatMode.Reverse
        ),
        label = "auraAlpha"
    )

    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        modifier = Modifier
            .offset { IntOffset(offsetX.value.roundToInt(), offsetY.value.roundToInt()) }
            .pointerInput(Unit) {
                detectDragGestures(
                    onDragEnd = {
                        scope.launch {
                            offsetX.animateTo(
                                offsetX.value.coerceIn(minX, maxX),
                                spring(dampingRatio = 0.72f, stiffness = 260f)
                            )
                        }
                        scope.launch {
                            offsetY.animateTo(
                                offsetY.value.coerceIn(minY, maxY),
                                spring(dampingRatio = 0.72f, stiffness = 260f)
                            )
                        }
                    }
                ) { change, dragAmount ->
                    change.consume()
                    scope.launch {
                        offsetX.snapTo(offsetX.value + dragAmount.x)
                        offsetY.snapTo(offsetY.value + dragAmount.y)
                    }
                }
            }
    ) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .size(84.dp)
                .shadow(18.dp, CircleShape, ambientColor = primaryColor, spotColor = secondaryColor)
                .clip(CircleShape)
                .background(
                    Brush.radialGradient(
                        colors = listOf(
                            primaryColor.copy(alpha = 0.35f),
                            secondaryColor.copy(alpha = 0.25f),
                            Color(0xAA0B1021)
                        )
                    )
                )
                .border(
                    width = 2.dp,
                    brush = Brush.sweepGradient(
                        listOf(primaryColor.copy(alpha = auraAlpha), secondaryColor, primaryColor)
                    ),
                    shape = CircleShape
                )
        ) {
            Text(
                text = when (avatarStyle.uppercase()) {
                    "AURA" -> "◠‿◠"
                    "NEURAL" -> "◕‿◕"
                    "CHRONO" -> "◔‿◔"
                    else -> "＾◡＾"
                },
                color = Color.White,
                fontSize = 22.sp,
                fontWeight = FontWeight.Bold
            )
        }
        Spacer(modifier = Modifier.height(4.dp))
        Box(
            modifier = Modifier
                .clip(CircleShape)
                .background(Color(0x99090D1A))
                .border(1.dp, primaryColor.copy(alpha = 0.6f), CircleShape)
                .padding(horizontal = 8.dp, vertical = 2.dp)
        ) {
            Text(
                text = "${companionName.uppercase()} • ACTIVE",
                color = primaryColor,
                fontSize = 9.sp,
                fontWeight = FontWeight.SemiBold,
                letterSpacing = 0.8.sp
            )
        }
    }
}
EOF
}

write_diamond_app_drawer_launcher() {
    log "Writing Live-Wallpaper-Backed Diamond Crystal App Drawer with Multi-Section Spring Scrolling..."

    cat <<'EOF' > "$PKG_BASE/src/com/overpulse/holo/launcher/OverPulseHoloLauncherActivity.kt"
package com.overpulse.holo.launcher

import android.content.Intent
import android.content.pm.ResolveInfo
import android.graphics.RenderEffect
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.animation.core.spring
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.PagerDefaults
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.CutCornerShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asComposeRenderEffect
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.overpulse.holo.companion.DraggableAiCompanionOrb
import com.overpulse.holo.notify.HoloNotificationService
import com.overpulse.holo.sensors.GyroParallaxController
import com.overpulse.holo.shaders.HoloShaders
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.sin

data class AppEntry(val label: String, val packageName: String, val category: String)

class OverPulseHoloLauncherActivity : ComponentActivity() {
    private lateinit var gyroController: GyroParallaxController

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_SHOW_WALLPAPER)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            window.setBackgroundBlurRadius(36)
        }
        gyroController = GyroParallaxController(this)
        val aiName = Settings.Secure.getString(contentResolver, "overpulse_ai_name") ?: "NOVA"
        val aiStyle = Settings.Secure.getString(contentResolver, "overpulse_ai_style") ?: "CYBER"
        val aiTint = Settings.Secure.getString(contentResolver, "overpulse_ai_tint") ?: "#00F5FF"
        val aiTintColor = parseHoloColor(aiTint, Color(0xFF00F5FF))
        val installedApps = loadLaunchableApps()
        setContent {
            val tilt by gyroController.tilt.collectAsState()
            OverPulseDrawerScreen(
                apps = installedApps,
                aiName = aiName,
                aiStyle = aiStyle,
                aiTint = aiTintColor,
                tiltX = tilt.x,
                tiltY = tilt.y,
                onLaunchApp = { pkg ->
                    packageManager.getLaunchIntentForPackage(pkg)?.let { startActivity(it) }
                }
            )
        }
    }

    override fun onResume() {
        super.onResume()
        gyroController.start()
    }

    override fun onPause() {
        super.onPause()
        gyroController.stop()
    }

    private fun parseHoloColor(value: String, fallback: Color): Color {
        return try {
            Color(android.graphics.Color.parseColor(value))
        } catch (_: IllegalArgumentException) {
            fallback
        }
    }

    private fun loadLaunchableApps(): List<AppEntry> {
        val intent = Intent(Intent.ACTION_MAIN, null).addCategory(Intent.CATEGORY_LAUNCHER)
        val infos: List<ResolveInfo> = packageManager.queryIntentActivities(intent, 0)
        return infos.map { info ->
            val label = info.loadLabel(packageManager).toString()
            val pkg = info.activityInfo.packageName
            val cat = when {
                pkg.contains("game", true) || pkg.contains("steam", true) || pkg.contains("win", true) -> "GAMING"
                pkg.contains("msg", true) || pkg.contains("chat", true) || pkg.contains("music", true) -> "SOCIAL & MEDIA"
                else -> "ALL & TOOLS"
            }
            AppEntry(label, pkg, cat)
        }.sortedBy { it.label.lowercase() }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun OverPulseDrawerScreen(
    apps: List<AppEntry>,
    aiName: String,
    aiStyle: String,
    aiTint: Color,
    tiltX: Float,
    tiltY: Float,
    onLaunchApp: (String) -> Unit
) {
    val sections = listOf("ALL", "SOCIAL & MEDIA", "GAMING", "TOOLS")
    val pagerState = rememberPagerState(pageCount = { sections.size })
    val scope = rememberCoroutineScope()
    var searchQuery by remember { mutableStateOf("") }
    val smoothFling = PagerDefaults.flingBehavior(
        state = pagerState,
        snapAnimationSpec = spring(dampingRatio = 0.78f, stiffness = 280f)
    )
    val waveShader = remember {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            HoloShaders.createSectionWaveShader()
        } else {
            null
        }
    }
    val waveEffect = remember(waveShader) {
        waveShader?.let {
            RenderEffect.createRuntimeShaderEffect(it, "content").asComposeRenderEffect()
        }
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color(0x55060914))
    ) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .statusBarsPadding()
                .navigationBarsPadding()
                .padding(horizontal = 16.dp)
        ) {
            val currentSection = sections[pagerState.currentPage]
            val nextSection = sections.getOrNull(pagerState.currentPage + 1)
            Column(modifier = Modifier.padding(top = 18.dp, start = 8.dp)) {
                Text(
                    text = currentSection,
                    color = Color.White,
                    fontSize = 16.sp,
                    fontWeight = FontWeight.Bold,
                    letterSpacing = 1.4.sp
                )
                if (nextSection != null) {
                    Text(
                        text = "-> $nextSection",
                        color = Color(0xFF00F5FF).copy(alpha = 0.75f),
                        fontSize = 11.sp,
                        letterSpacing = 1.0.sp
                    )
                }
            }
            HorizontalPager(
                state = pagerState,
                flingBehavior = smoothFling,
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
            ) { pageIndex ->
                val sectionName = sections[pageIndex]
                val filteredApps = apps.filter { app ->
                    val matchesSearch = searchQuery.isBlank() || app.label.contains(searchQuery, ignoreCase = true)
                    val matchesSection = sectionName == "ALL" || app.category.contains(sectionName, ignoreCase = true)
                    matchesSearch && matchesSection
                }.take(8)
                val pageOffset = (pagerState.currentPage - pageIndex) + pagerState.currentPageOffsetFraction
                Column(
                    verticalArrangement = Arrangement.spacedBy(14.dp),
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(top = 20.dp)
                        .graphicsLayer {
                            val scale = 1f - (abs(pageOffset) * 0.08f).coerceIn(0f, 0.15f)
                            scaleX = scale
                            scaleY = scale
                            alpha = 1f - (abs(pageOffset) * 0.35f).coerceIn(0f, 0.6f)
                            translationX = tiltX * 14f
                            translationY = tiltY * 14f
                            if (waveShader != null) {
                                waveShader.setFloatUniform("pageOffset", pageOffset)
                                waveShader.setFloatUniform("time", (System.nanoTime() / 1_000_000_000f) % 100f)
                                renderEffect = waveEffect
                            }
                        }
                ) {
                    filteredApps.forEachIndexed { idx, app ->
                        val startPadding = (28.0 + sin(idx * 0.85) * 24.0).dp
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            modifier = Modifier
                                .padding(start = startPadding)
                                .clickable { onLaunchApp(app.packageName) }
                        ) {
                            DiamondCrystalTile(
                                label = app.label,
                                tiltX = tiltX,
                                tiltY = tiltY
                            )
                            Spacer(modifier = Modifier.width(14.dp))
                            Text(
                                text = app.label,
                                color = Color.White,
                                fontSize = 13.sp,
                                fontWeight = FontWeight.Medium
                            )
                        }
                    }
                }
            }
            FuturisticBottomPrismDock(
                sections = sections,
                selectedIndex = pagerState.currentPage,
                searchQuery = searchQuery,
                onSearchChange = { searchQuery = it },
                onSectionSelected = { index ->
                    scope.launch { pagerState.animateScrollToPage(index) }
                }
            )
        }
        HoloNotificationCascade(
            modifier = Modifier
                .align(Alignment.TopCenter)
                .statusBarsPadding()
        )
        DraggableAiCompanionOrb(
            companionName = aiName,
            avatarStyle = aiStyle,
            primaryColor = aiTint
        )
    }
}

@Composable
fun HoloNotificationCascade(modifier: Modifier = Modifier) {
    val alerts by HoloNotificationService.alerts.collectAsState()
    Column(
        verticalArrangement = Arrangement.spacedBy(8.dp),
        modifier = modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 12.dp)
    ) {
        alerts.take(4).forEach { alert ->
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(18.dp))
                    .background(
                        Brush.horizontalGradient(
                            listOf(
                                Color(0xCC00F5FF),
                                Color(0xCC9D4EDD),
                                Color(0xCC0B1021)
                            )
                        )
                    )
                    .border(1.dp, Color(0xAAFFFFFF), RoundedCornerShape(18.dp))
                    .clickable { HoloNotificationService.dismissAlert(alert.key) }
                    .padding(horizontal = 14.dp, vertical = 10.dp)
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = "${alert.appName} • ${alert.title}",
                        color = Color.White,
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Bold,
                        maxLines = 1
                    )
                    if (alert.text.isNotBlank()) {
                        Text(
                            text = alert.text,
                            color = Color.White.copy(alpha = 0.82f),
                            fontSize = 11.sp,
                            maxLines = 2
                        )
                    }
                }
            }
        }
    }
}

@Composable
fun DiamondCrystalTile(label: String, tiltX: Float, tiltY: Float) {
    val diamondShape = RoundedCornerShape(16.dp)
    val diamondShader = remember {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            HoloShaders.createDiamondGalaxyShader()
        } else {
            null
        }
    }
    val diamondEffect = remember(diamondShader) {
        diamondShader?.let {
            RenderEffect.createRuntimeShaderEffect(it, "content").asComposeRenderEffect()
        }
    }
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .size(56.dp)
            .rotate(45f)
            .clip(diamondShape)
            .background(
                Brush.linearGradient(
                    colors = listOf(
                        Color(0x5500F5FF),
                        Color(0x449D4EDD),
                        Color(0x6610162B)
                    )
                )
            )
            .border(
                width = 1.5.dp,
                brush = Brush.sweepGradient(
                    listOf(
                        Color(0xAA00F5FF),
                        Color(0xAAFF6EC7),
                        Color(0xAAFFD700),
                        Color(0xAA00FF88),
                        Color(0xAA00F5FF)
                    )
                ),
                shape = diamondShape
            )
            .graphicsLayer {
                if (diamondShader != null) {
                    diamondShader.setFloatUniform("time", (System.nanoTime() / 1_000_000_000f) % 100f)
                    diamondShader.setFloatUniform("gyroTilt", tiltX, tiltY)
                    renderEffect = diamondEffect
                }
            }
    ) {
        Text(
            text = label.take(2).uppercase(),
            color = Color.White,
            fontWeight = FontWeight.Bold,
            fontSize = 14.sp,
            modifier = Modifier.rotate(-45f)
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun FuturisticBottomPrismDock(
    sections: List<String>,
    selectedIndex: Int,
    searchQuery: String,
    onSearchChange: (String) -> Unit,
    onSectionSelected: (Int) -> Unit
) {
    val prismShape = CutCornerShape(topStart = 14.dp, bottomEnd = 14.dp, topEnd = 6.dp, bottomStart = 6.dp)
    Column(
        verticalArrangement = Arrangement.spacedBy(10.dp),
        modifier = Modifier
            .fillMaxWidth()
            .padding(bottom = 12.dp)
    ) {
        OutlinedTextField(
            value = searchQuery,
            onValueChange = onSearchChange,
            singleLine = true,
            placeholder = {
                Text(
                    "SEARCH APPS...",
                    color = Color(0xFF00F5FF).copy(alpha = 0.75f),
                    fontSize = 12.sp
                )
            },
            shape = prismShape,
            modifier = Modifier
                .fillMaxWidth()
                .background(Color(0x660B1021), prismShape)
                .border(1.dp, Color(0x8800F5FF), prismShape)
        )
        Row(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier.fillMaxWidth()
        ) {
            sections.forEachIndexed { index, title ->
                val active = index == selectedIndex
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .weight(1f)
                        .height(36.dp)
                        .clip(prismShape)
                        .background(if (active) Color(0x6600F5FF) else Color(0x550C1224))
                        .border(
                            width = if (active) 1.5.dp else 1.dp,
                            color = if (active) Color(0xFF00F5FF) else Color(0x669D4EDD),
                            shape = prismShape
                        )
                        .clickable { onSectionSelected(index) }
                ) {
                    Text(
                        text = "+ ${title.substringBefore(" ")}",
                        color = Color.White,
                        fontSize = 10.sp,
                        fontWeight = if (active) FontWeight.Bold else FontWeight.Medium
                    )
                }
            }
        }
    }
}
EOF
}

write_post_setup_wizard() {
    log "Writing Post-Password AI Character Creation & Naming Setup Wizard..."

    cat <<'EOF' > "$PKG_BASE/src/com/overpulse/holo/wizard/AiCharacterSetupActivity.kt"
package com.overpulse.holo.wizard

import android.content.ActivityNotFoundException
import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Bundle
import android.provider.Settings
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.CutCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.overpulse.holo.notify.HoloNotificationService

@OptIn(ExperimentalMaterial3Api::class)
class AiCharacterSetupActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent {
            var aiName by remember { mutableStateOf("NOVA") }
            var selectedStyle by remember { mutableStateOf("CYBER") }
            var selectedTint by remember { mutableStateOf("#00F5FF") }
            val styles = listOf("CYBER", "AURA", "NEURAL", "CHRONO")
            val tints = listOf("#00F5FF", "#9D4EDD", "#FFD700", "#00FF88")
            val tintColor = remember(selectedTint) { parseHoloColor(selectedTint) }

            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.SpaceBetween,
                modifier = Modifier
                    .fillMaxSize()
                    .background(
                        Brush.verticalGradient(
                            listOf(Color(0xFF050814), Color(0xFF0D142C), Color(0xFF050814))
                        )
                    )
                    .padding(24.dp)
            ) {
                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    Text(
                        text = "OVERPULSE OS // SETUP COMPLETE",
                        color = Color(0xFF00F5FF),
                        fontSize = 11.sp,
                        letterSpacing = 1.5.sp
                    )
                    Spacer(modifier = Modifier.height(6.dp))
                    Text(
                        text = "AWAKEN YOUR AI COMPANION",
                        color = Color.White,
                        fontSize = 18.sp,
                        fontWeight = FontWeight.Bold
                    )
                }
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(160.dp)
                        .clip(CircleShape)
                        .background(
                            Brush.radialGradient(
                                listOf(
                                    tintColor.copy(alpha = 0.35f),
                                    Color(0x339D4EDD),
                                    Color(0xFF080C1C)
                                )
                            )
                        )
                        .border(2.dp, tintColor, CircleShape)
                ) {
                    Text(
                        text = when (selectedStyle) {
                            "AURA" -> "◠‿◠"
                            "NEURAL" -> "◕‿◕"
                            "CHRONO" -> "◔‿◔"
                            else -> "＾◡＾"
                        },
                        color = Color.White,
                        fontSize = 40.sp,
                        fontWeight = FontWeight.Bold
                    )
                }
                Column(
                    verticalArrangement = Arrangement.spacedBy(14.dp),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    OutlinedTextField(
                        value = aiName,
                        onValueChange = { if (it.length <= 16) aiName = it },
                        label = { Text("Name your AI Companion", color = Color(0xFF00F5FF)) },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                    )
                    Text("FACE STYLE", color = Color.White, fontSize = 11.sp, fontWeight = FontWeight.Bold)
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        styles.forEach { style ->
                            val active = style == selectedStyle
                            Box(
                                contentAlignment = Alignment.Center,
                                modifier = Modifier
                                    .weight(1f)
                                    .height(44.dp)
                                    .clip(CutCornerShape(10.dp))
                                    .background(if (active) Color(0x4400F5FF) else Color(0xFF0E152E))
                                    .border(
                                        1.dp,
                                        if (active) Color(0xFF00F5FF) else Color.Gray,
                                        CutCornerShape(10.dp)
                                    )
                                    .clickable { selectedStyle = style }
                            ) {
                                Text(style, color = Color.White, fontSize = 11.sp, fontWeight = FontWeight.SemiBold)
                            }
                        }
                    }
                    Text("HOLOGRAM TINT", color = Color.White, fontSize = 11.sp, fontWeight = FontWeight.Bold)
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        tints.forEach { tint ->
                            val active = tint == selectedTint
                            Box(
                                contentAlignment = Alignment.Center,
                                modifier = Modifier
                                    .weight(1f)
                                    .height(38.dp)
                                    .clip(CutCornerShape(8.dp))
                                    .background(if (active) Color(0x33FFFFFF) else Color(0xFF0E152E))
                                    .border(
                                        1.dp,
                                        if (active) Color(0xFF00F5FF) else Color.DarkGray,
                                        CutCornerShape(8.dp)
                                    )
                                    .clickable { selectedTint = tint }
                            ) {
                                Text(tint, color = Color.White, fontSize = 10.sp)
                            }
                        }
                    }
                }
                Button(
                    onClick = {
                        val finalName = aiName.trim().ifEmpty { "NOVA" }
                        Settings.Secure.putString(contentResolver, "overpulse_ai_name", finalName)
                        Settings.Secure.putString(contentResolver, "overpulse_ai_style", selectedStyle)
                        Settings.Secure.putString(contentResolver, "overpulse_ai_tint", selectedTint)
                        Settings.Global.putInt(contentResolver, Settings.Global.DEVICE_PROVISIONED, 1)
                        Settings.Secure.putInt(contentResolver, Settings.Secure.USER_SETUP_COMPLETE, 1)
                        try {
                            enableNotificationListener()
                        } catch (_: SecurityException) {
                            // Keep setup usable if WRITE_SECURE_SETTINGS is not granted.
                        }
                        packageManager.setComponentEnabledSetting(
                            ComponentName(this@AiCharacterSetupActivity, AiCharacterSetupActivity::class.java),
                            PackageManager.COMPONENT_ENABLED_STATE_DISABLED,
                            PackageManager.DONT_KILL_APP
                        )
                        launchHome()
                        finish()
                    },
                    colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF00F5FF)),
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(52.dp)
                ) {
                    Text(
                        text = "LAUNCH OVERPULSE OS ->",
                        color = Color(0xFF040814),
                        fontWeight = FontWeight.ExtraBold,
                        fontSize = 14.sp
                    )
                }
            }
        }
    }

    private fun enableNotificationListener() {
        val component = ComponentName(this, HoloNotificationService::class.java).flattenToString()
        val current = Settings.Secure.getString(
            contentResolver,
            "enabled_notification_listeners"
        ).orEmpty()
        val listeners = current.split(':').filter { it.isNotBlank() }.toMutableList()
        if (component !in listeners) {
            listeners.add(component)
            Settings.Secure.putString(
                contentResolver,
                "enabled_notification_listeners",
                listeners.joinToString(":")
            )
        }
    }

    private fun launchHome() {
        val homeIntent = Intent(Intent.ACTION_MAIN).apply {
            addCategory(Intent.CATEGORY_HOME)
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        try {
            startActivity(homeIntent)
        } catch (_: ActivityNotFoundException) {
            // Finish setup even if no HOME activity is available.
        }
    }

    private fun parseHoloColor(value: String): Color {
        return try {
            Color(android.graphics.Color.parseColor(value))
        } catch (_: IllegalArgumentException) {
            Color(0xFF00F5FF)
        }
    }
}
EOF
}

write_manifests_and_aosp_bp() {
    log "Writing AndroidManifest.xml, Android.bp, Privapp Permissions & System Overlays..."

    cat <<'EOF' > "$PKG_BASE/res/values/styles.xml"
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <style name="Theme.OverPulseHolo" parent="@android:style/Theme.DeviceDefault.NoActionBar">
        <item name="android:windowShowWallpaper">true</item>
        <item name="android:windowBackground">@android:color/transparent</item>
        <item name="android:statusBarColor">@android:color/transparent</item>
        <item name="android:navigationBarColor">@android:color/transparent</item>
        <item name="android:windowLightStatusBar">false</item>
        <item name="android:windowLightNavigationBar">false</item>
    </style>
</resources>
EOF

    cat <<'EOF' > "$PKG_BASE/AndroidManifest.xml"
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    package="com.overpulse.holo">

    <uses-permission android:name="android.permission.SYSTEM_ALERT_WINDOW" />
    <uses-permission android:name="android.permission.BLUR_WINDOWS" />
    <uses-permission android:name="android.permission.INTERNAL_SYSTEM_WINDOW" />
    <uses-permission android:name="android.permission.STATUS_BAR_SERVICE" />
    <uses-permission android:name="android.permission.WRITE_SECURE_SETTINGS" />

    <queries>
        <intent>
            <action android:name="android.intent.action.MAIN" />
            <category android:name="android.intent.category.LAUNCHER" />
        </intent>
    </queries>

    <application
        android:label="OverPulse Holo Suite"
        android:theme="@style/Theme.OverPulseHolo"
        android:supportsRtl="true"
        android:hardwareAccelerated="true">

        <activity
            android:name=".launcher.OverPulseHoloLauncherActivity"
            android:exported="true"
            android:launchMode="singleTask"
            android:stateNotNeeded="true">
            <intent-filter>
                <action android:name="android.intent.action.MAIN" />
                <category android:name="android.intent.category.HOME" />
                <category android:name="android.intent.category.DEFAULT" />
            </intent-filter>
        </activity>

        <activity
            android:name=".wizard.AiCharacterSetupActivity"
            android:exported="true"
            android:excludeFromRecents="true">
            <intent-filter android:priority="50">
                <action android:name="android.intent.action.MAIN" />
                <category android:name="android.intent.category.SETUP_WIZARD" />
                <category android:name="android.intent.category.DEFAULT" />
            </intent-filter>
        </activity>

        <service
            android:name=".notify.HoloNotificationService"
            android:permission="android.permission.BIND_NOTIFICATION_LISTENER_SERVICE"
            android:exported="true">
            <intent-filter>
                <action android:name="android.service.notification.NotificationListenerService" />
            </intent-filter>
        </service>
    </application>
</manifest>
EOF

    cat <<'EOF' > "$PKG_BASE/Android.bp"
android_app {
    name: "OverPulseHoloSuite",
    srcs: ["src/**/*.kt"],
    resource_dirs: ["res"],
    manifest: "AndroidManifest.xml",
    platform_apis: true,
    certificate: "platform",
    privileged: true,
    system_ext_specific: true,
    min_sdk_version: "33",
    static_libs: [
        "androidx.annotation_annotation",
        "androidx.core_core-ktx",
        "androidx.activity_activity-compose",
        "androidx.compose.runtime_runtime",
        "androidx.compose.foundation_foundation",
        "androidx.compose.material3_material3",
        "androidx.compose.ui_ui",
        "kotlinx_coroutines_android",
    ],
    optimize: {
        enabled: true,
    },
}
EOF

    cat <<'EOF' > "$DEVICE_MK_DIR/permissions/privapp-permissions-overpulse-holo.xml"
<?xml version="1.0" encoding="utf-8"?>
<permissions>
    <privapp-permissions package="com.overpulse.holo">
        <permission name="android.permission.BLUR_WINDOWS" />
        <permission name="android.permission.INTERNAL_SYSTEM_WINDOW" />
        <permission name="android.permission.STATUS_BAR_SERVICE" />
        <permission name="android.permission.WRITE_SECURE_SETTINGS" />
        <permission name="android.permission.BIND_NOTIFICATION_LISTENER_SERVICE" />
    </privapp-permissions>
</permissions>
EOF

    cat <<'EOF' > "$DEVICE_MK_DIR/overlay/frameworks/base/packages/SettingsProvider/res/values/defaults.xml"
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <integer name="def_heads_up_enabled">0</integer>
</resources>
EOF

    cat <<'EOF' > "$DEVICE_MK_DIR/overpulse_holo.mk"
PRODUCT_PACKAGES += \
    OverPulseHoloSuite

PRODUCT_COPY_FILES += \
    device/overpulse/common/permissions/privapp-permissions-overpulse-holo.xml:$(TARGET_COPY_OUT_SYSTEM_EXT)/etc/permissions/privapp-permissions-overpulse-holo.xml

DEVICE_PACKAGE_OVERLAYS += \
    device/overpulse/common/overlay
EOF
}

wire_into_master_script() {
    local master="$AOSP_ROOT/overpulse-ai-gaming-master.sh"
    if [[ -f "$master" ]] && ! grep -q "overpulse_holo.mk" "$master"; then
        log "Hooking overpulse_holo.mk into existing overpulse-ai-gaming-master.sh..."
        cat <<'EOF' >> "$master"
# --- Auto-injected by overpulse-holo-ui-upgrade.sh ---
if [[ -f "device/overpulse/common/overpulse_holo.mk" ]]; then
    export OVERPULSE_HOLO_UI_ENABLED=1
fi
EOF
    fi
}

validate_installation() {
    log "Validating generated OverPulse Holo Suite files..."
    local required=(
        "$PKG_BASE/Android.bp"
        "$PKG_BASE/AndroidManifest.xml"
        "$PKG_BASE/res/values/styles.xml"
        "$PKG_BASE/src/com/overpulse/holo/shaders/HoloShaders.kt"
        "$PKG_BASE/src/com/overpulse/holo/sensors/GyroParallaxController.kt"
        "$PKG_BASE/src/com/overpulse/holo/notify/HoloNotificationService.kt"
        "$PKG_BASE/src/com/overpulse/holo/companion/DraggableAiCompanionOrb.kt"
        "$PKG_BASE/src/com/overpulse/holo/launcher/OverPulseHoloLauncherActivity.kt"
        "$PKG_BASE/src/com/overpulse/holo/wizard/AiCharacterSetupActivity.kt"
        "$DEVICE_MK_DIR/permissions/privapp-permissions-overpulse-holo.xml"
        "$DEVICE_MK_DIR/overlay/frameworks/base/packages/SettingsProvider/res/values/defaults.xml"
        "$DEVICE_MK_DIR/overpulse_holo.mk"
    )
    local f
    for f in "${required[@]}"; do
        [[ -s "$f" ]] || err "Missing or empty file: $f"
    done
    log "Validation passed! All shaders, launcher, companion orb, and setup wizard modules are ready."
}

main() {
    create_directories
    write_agsl_shaders
    write_gyro_sensor_controller
    write_notification_and_companion
    write_diamond_app_drawer_launcher
    write_post_setup_wizard
    write_manifests_and_aosp_bp
    wire_into_master_script
    validate_installation
    log 'Done! Include $(call inherit-product, device/overpulse/common/overpulse_holo.mk) in your device.mk and run m OverPulseHoloSuite or your full OverPulse OS build.'
}

main "$@"
