#!/usr/bin/env bash
# Self-test for overpulse-player-master.sh: generation, wiring, validation, flags.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
SCRIPT="$REPO/overpulse-player-master.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

PASSED=0
FAILED=0
pass() { PASSED=$((PASSED + 1)); printf 'ok    %s\n' "$1"; }
fail() { FAILED=$((FAILED + 1)); printf 'FAIL  %s\n' "$1" >&2; }
check() {
  local desc="$1"; shift
  if "$@" >/dev/null 2>&1; then pass "$desc"; else fail "$desc"; fi
}
check_contains() {
  local desc="$1" file="$2" pat="$3"
  if grep -qF -- "$pat" "$file"; then pass "$desc"; else fail "$desc"; fi
}
run_capture() {
  local desc="$1" expected="$2"; shift 2
  set +e
  "$@" >"$TMP/cmd.out" 2>&1
  local rc=$?
  set -e
  if [ "$rc" -eq "$expected" ]; then pass "$desc"; else
    fail "$desc (exit $rc, expected $expected)"
    sed -n '1,25p' "$TMP/cmd.out" >&2
  fi
}

[ -x "$SCRIPT" ] || fail "overpulse-player-master.sh is not executable"
bash -n "$SCRIPT" && pass "generator parses" || fail "generator syntax"
! grep -q '#@' "$SCRIPT" && pass "generator has no leftover markers" || fail "generator has leftover markers"

run_capture "--help exits 0" 0 env AOSP_ROOT="$TMP/none" bash "$SCRIPT" --help
check_contains "--help prints usage" "$TMP/cmd.out" "Usage: overpulse-player-master.sh"
run_capture "unknown flag exits 2" 2 env AOSP_ROOT="$TMP/none" bash "$SCRIPT" --bogus

# Main AOSP fixture with an active product makefile
ROOT_A="$TMP/aosp-a"
PRODUCT_A="$ROOT_A/device/overpulse/arm64/overpulse_arm64.mk"
mkdir -p "$ROOT_A/packages/apps" "$ROOT_A/device/overpulse/arm64"
printf 'PRODUCT_NAME := overpulse_arm64\nPRODUCT_PACKAGES += \\\n    OverPulseDesktop\n' > "$PRODUCT_A"
cp "$PRODUCT_A" "$TMP/product-original.mk"

run_capture "apply generates and validates module" 0 env AOSP_ROOT="$ROOT_A" bash "$SCRIPT" apply
check_contains "apply logs validated module" "$TMP/cmd.out" "validated 12 module files"
APP="$ROOT_A/packages/apps/OverPulsePlayer"
for rel in Android.bp AndroidManifest.xml \
  src/com/overpulse/player/Theme.kt \
  src/com/overpulse/player/OverPulsePlayerEngine.kt \
  src/com/overpulse/player/MobileGestureLayer.kt \
  src/com/overpulse/player/HolographicHud.kt \
  src/com/overpulse/player/MobileLibraryScreen.kt \
  src/com/overpulse/player/MainActivity.kt \
  res/values/strings.xml res/values/colors.xml res/values/themes.xml \
  res/drawable/ic_overpulse_player.xml; do
  check "generated $rel" test -f "$APP/$rel"
done
check "Kotlin file count is 6" test "$(find "$APP/src/com/overpulse/player" -name '*.kt' | wc -l)" -eq 6

# Manifest and resources
if python3 - "$APP/AndroidManifest.xml" <<'PY'
import sys, xml.etree.ElementTree as ET
root = ET.parse(sys.argv[1]).getroot()
ns = "{http://schemas.android.com/apk/res/android}"
assert root.attrib["package"] == "com.overpulse.player"
perms = {p.attrib[ns + "name"] for p in root.findall("uses-permission")}
assert "android.permission.READ_MEDIA_VIDEO" in perms
assert "android.permission.FOREGROUND_SERVICE_MEDIA_PLAYBACK" in perms
app = root.find("application")
assert app.attrib[ns + "usesCleartextTraffic"] == "true"
main = next(a for a in app.findall("activity") if a.attrib[ns + "name"] == ".MainActivity")
assert main.attrib[ns + "supportsPictureInPicture"] == "true"
assert main.attrib[ns + "resizeableActivity"] == "true"
assert main.attrib[ns + "exported"] == "true"
cfg = main.attrib[ns + "configChanges"]
for part in ("screenSize", "smallestScreenSize", "screenLayout", "orientation"):
    assert part in cfg
filters = main.findall("intent-filter")
assert any(
    any(a.attrib[ns + "name"] == "android.intent.action.MAIN" for a in f.findall("action"))
    and any(c.attrib[ns + "name"] == "android.intent.category.LAUNCHER" for c in f.findall("category"))
    for f in filters
)
view = next(f for f in filters if any(a.attrib[ns + "name"] == "android.intent.action.VIEW" for a in f.findall("action")) and any(d.attrib.get(ns + "mimeType") == "video/*" for d in f.findall("data")))
schemes = {d.attrib.get(ns + "scheme") for d in view.findall("data") if d.attrib.get(ns + "scheme")}
assert {"file", "content", "http", "https"} <= schemes
mimes = {d.attrib.get(ns + "mimeType") for d in view.findall("data") if d.attrib.get(ns + "mimeType")}
assert any("mpegurl" in m.lower() for m in mimes) and any("dash" in m.lower() for m in mimes)
ext = next(f for f in filters if any(d.attrib.get(ns + "pathPattern") for d in f.findall("data")))
paths = " ".join(d.attrib.get(ns + "pathPattern", "") for d in ext.findall("data"))
for suffix in (".mp4", ".mkv", ".webm", ".mov", ".avi", ".ts", ".m3u8", ".mpd"):
    assert suffix in paths
receiver = next(r for r in app.findall("receiver") if r.attrib[ns + "name"] == ".MediaActionReceiver")
assert receiver.attrib[ns + "exported"] == "false"
PY
then pass "manifest has player, PiP, permissions, and VIEW filters"; else fail "manifest has player, PiP, permissions, and VIEW filters"; fi

check_contains "theme uses AMOLED black" "$APP/src/com/overpulse/player/Theme.kt" "Color(0xFF000000)"
check_contains "theme uses cyan accent" "$APP/src/com/overpulse/player/Theme.kt" "Color(0xFF00F0FF)"
check_contains "theme uses violet accent" "$APP/src/com/overpulse/player/Theme.kt" "Color(0xFF9D4EDD)"
check_contains "theme uses 68 percent glass alpha" "$APP/src/com/overpulse/player/Theme.kt" "0.68f"
check_contains "engine uses hardware ExoPlayer builder" "$APP/src/com/overpulse/player/OverPulsePlayerEngine.kt" "ExoPlayer.Builder"
check_contains "engine creates MediaSession" "$APP/src/com/overpulse/player/OverPulsePlayerEngine.kt" "MediaSession.Builder"
check_contains "engine has ffmpeg extension mode" "$APP/src/com/overpulse/player/OverPulsePlayerEngine.kt" "EXTENSION_RENDERER_MODE_ON"
check_contains "engine probes SoC" "$APP/src/com/overpulse/player/OverPulsePlayerEngine.kt" "private fun probeSocProfile"
check_contains "engine matches display refresh" "$APP/src/com/overpulse/player/OverPulsePlayerEngine.kt" "fun matchDisplayRefreshRate"
check_contains "engine broadcasts metadata" "$APP/src/com/overpulse/player/OverPulsePlayerEngine.kt" "MEDIA_METADATA_UPDATE"
check_contains "engine uses DataStore" "$APP/src/com/overpulse/player/OverPulsePlayerEngine.kt" "preferencesDataStore"
check_contains "engine handles night mode compression" "$APP/src/com/overpulse/player/OverPulsePlayerEngine.kt" "DynamicsProcessing"
check_contains "engine releases media session" "$APP/src/com/overpulse/player/OverPulsePlayerEngine.kt" "mediaSession.release()"
check_contains "gestures use double tap zones" "$APP/src/com/overpulse/player/MobileGestureLayer.kt" "0.35f"
check_contains "gestures use boost hold" "$APP/src/com/overpulse/player/MobileGestureLayer.kt" "380L"
check_contains "gestures adjust brightness" "$APP/src/com/overpulse/player/MobileGestureLayer.kt" "screenBrightness"
check_contains "gestures adjust music volume" "$APP/src/com/overpulse/player/MobileGestureLayer.kt" "STREAM_MUSIC"
check_contains "HUD shows boost pill" "$APP/src/com/overpulse/player/HolographicHud.kt" "2.0x >>"
check_contains "HUD has track and speed sheet" "$APP/src/com/overpulse/player/HolographicHud.kt" "TRACKS & SPEED"
check_contains "HUD has night mode row" "$APP/src/com/overpulse/player/HolographicHud.kt" "NIGHT MODE"
check_contains "HUD loads external subtitle" "$APP/src/com/overpulse/player/HolographicHud.kt" "LOAD EXTERNAL .SRT / .ASS / .VTT"
check_contains "HUD uses cutout-friendly zoom mode" "$APP/src/com/overpulse/player/HolographicHud.kt" "RESIZE_MODE_ZOOM"
check_contains "library queries MediaStore" "$APP/src/com/overpulse/player/MobileLibraryScreen.kt" "MediaStore.Video.Media"
check_contains "library uses thumbnails" "$APP/src/com/overpulse/player/MobileLibraryScreen.kt" "loadThumbnail"
check_contains "library shows continue watching" "$APP/src/com/overpulse/player/MobileLibraryScreen.kt" "CONTINUE WATCHING"
check_contains "library shows codec/HDR badges" "$APP/src/com/overpulse/player/MobileLibraryScreen.kt" "60FPS"
check_contains "activity enters PiP" "$APP/src/com/overpulse/player/MainActivity.kt" "enterPictureInPictureMode"
check_contains "activity uses onUserLeaveHint" "$APP/src/com/overpulse/player/MainActivity.kt" "override fun onUserLeaveHint"
check_contains "activity handles cutout" "$APP/src/com/overpulse/player/MainActivity.kt" "LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES"
check_contains "activity routes ACTION_VIEW" "$APP/src/com/overpulse/player/MainActivity.kt" "Intent.ACTION_VIEW"
check_contains "activity releases player in onStop" "$APP/src/com/overpulse/player/MainActivity.kt" "override fun onStop"
check_contains "activity releases player in onDestroy" "$APP/src/com/overpulse/player/MainActivity.kt" "override fun onDestroy"
check "no TODO or FIXME in generated Kotlin" bash -c "! grep -R -nE '\\bTODO\\b|\\bFIXME\\b|NotImplementedError' '$APP/src'"
check_contains "Android.bp has app name" "$APP/Android.bp" 'name: "OverPulsePlayer"'
check_contains "Android.bp has platform APIs" "$APP/Android.bp" "platform_apis: true"
check_contains "Android.bp omits absent ffmpeg lib but keeps note" "$APP/Android.bp" "// media3-decoder-ffmpeg is added only"
if grep -qF '"androidx.media3_media3-decoder-ffmpeg"' "$APP/Android.bp"; then fail "absent ffmpeg lib should not be listed"; else pass "absent ffmpeg lib is not listed"; fi

# Product wiring: entry once + backup preserved
check "product makefile lists OverPulsePlayer once" test "$(grep -cE '(^|[[:space:]])OverPulsePlayer([[:space:]\\]|$)' "$PRODUCT_A")" -eq 1
check "product makefile backup exists" test -f "$PRODUCT_A.bak"
check "product backup keeps original content" cmp -s "$PRODUCT_A.bak" "$TMP/product-original.mk"
check_contains "product makefile keeps existing packages" "$PRODUCT_A" "OverPulseDesktop"

# Idempotency
cp "$APP/Android.bp" "$TMP/bp-first"
cp "$APP/src/com/overpulse/player/MainActivity.kt" "$TMP/main-first"
cp "$PRODUCT_A.bak" "$TMP/product-bak-first"
run_capture "second apply succeeds" 0 env AOSP_ROOT="$ROOT_A" bash "$SCRIPT"
check "second apply keeps product entry single" test "$(grep -cE '(^|[[:space:]])OverPulsePlayer([[:space:]\\]|$)' "$PRODUCT_A")" -eq 1
check "second apply keeps product backup stable" cmp -s "$PRODUCT_A.bak" "$TMP/product-bak-first"
check "second apply keeps Android.bp stable" cmp -s "$TMP/bp-first" "$APP/Android.bp"
check "second apply keeps Kotlin stable" cmp -s "$TMP/main-first" "$APP/src/com/overpulse/player/MainActivity.kt"

# Read-only CI validation
cp "$PRODUCT_A" "$TMP/product-before-ci"
run_capture "--ci-validate passes on generated tree" 0 env AOSP_ROOT="$ROOT_A" bash "$SCRIPT" --ci-validate
check_contains "--ci-validate logs read-only pass" "$TMP/cmd.out" "CI validation passed"
check "ci-validate does not rewrite product makefile" cmp -s "$TMP/product-before-ci" "$PRODUCT_A"
run_capture "--ci-validate fails on empty tree" 1 env AOSP_ROOT="$TMP/empty-aosp" bash "$SCRIPT" --ci-validate
mkdir -p "$TMP/empty-aosp"

# Fake xmllint is used when present
FAKE_BIN="$TMP/fakebin"
mkdir -p "$FAKE_BIN"
cat > "$FAKE_BIN/xmllint" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${FAKE_XMLLINT_LOG:-/dev/null}"
exit 0
SH
chmod +x "$FAKE_BIN/xmllint"
FAKE_LOG="$TMP/xmllint.log"
run_capture "--ci-validate uses xmllint when available" 0 env PATH="$FAKE_BIN:$PATH" FAKE_XMLLINT_LOG="$FAKE_LOG" AOSP_ROOT="$ROOT_A" bash "$SCRIPT" --ci-validate
check "xmllint saw AndroidManifest.xml" grep -qF "AndroidManifest.xml" "$FAKE_LOG"
check_contains "xmllint validation is logged" "$TMP/cmd.out" "xmllint validated"

# --patch-only works from the current directory (AOSP_ROOT default ".")
ROOT_B="$TMP/aosp-b"
mkdir -p "$ROOT_B/packages/apps" "$ROOT_B/device/overpulse/arm64"
printf 'PRODUCT_NAME := overpulse_b\n' > "$ROOT_B/device/overpulse/arm64/overpulse_arm64.mk"
set +e
( cd "$ROOT_B" && env -u AOSP_ROOT bash "$SCRIPT" --patch-only ) > "$TMP/cmd.out" 2>&1
rc=$?
set -e
[ "$rc" -eq 0 ] && pass "--patch-only works from cwd default AOSP_ROOT" || fail "--patch-only works from cwd default AOSP_ROOT (exit $rc)"
check_contains "--patch-only logs patch mode" "$TMP/cmd.out" "patch-only mode"
check_contains "--patch-only wires product makefile" "$ROOT_B/device/overpulse/arm64/overpulse_arm64.mk" "PRODUCT_PACKAGES += OverPulsePlayer"

# ffmpeg module detection when present in tree
ROOT_C="$TMP/aosp-c"
mkdir -p "$ROOT_C/packages/apps" "$ROOT_C/device/overpulse/arm64" "$ROOT_C/packages/modules/Media3/libraries/decoder_ffmpeg/src/main"
printf 'PRODUCT_NAME := overpulse_c\n' > "$ROOT_C/device/overpulse/arm64/overpulse_arm64.mk"
cat > "$ROOT_C/packages/modules/Media3/libraries/decoder_ffmpeg/Android.bp" <<'BP'
android_library {
    name: "androidx.media3_media3-decoder-ffmpeg",
    srcs: ["src/main/**/*.java"],
}
BP
run_capture "apply detects tree ffmpeg module" 0 env AOSP_ROOT="$ROOT_C" bash "$SCRIPT"
check_contains "Android.bp includes detected ffmpeg module" "$ROOT_C/packages/apps/OverPulsePlayer/Android.bp" '"androidx.media3_media3-decoder-ffmpeg"'
check_contains "apply logs ffmpeg module" "$TMP/cmd.out" "including androidx.media3_media3-decoder-ffmpeg"
run_capture "OVERPULSE_PLAYER_FFMPEG=1 forces ffmpeg module" 0 env AOSP_ROOT="$ROOT_C" OVERPULSE_PLAYER_FFMPEG=1 bash "$SCRIPT" --patch-only
check_contains "forced ffmpeg module listed" "$ROOT_C/packages/apps/OverPulsePlayer/Android.bp" '"androidx.media3_media3-decoder-ffmpeg"'

# Pre-existing package entry is not duplicated and creates no backup
ROOT_D="$TMP/aosp-d"
mkdir -p "$ROOT_D/packages/apps" "$ROOT_D/device/overpulse/arm64"
MK_D="$ROOT_D/device/overpulse/arm64/overpulse_arm64.mk"
printf 'PRODUCT_NAME := overpulse_d\nPRODUCT_PACKAGES += OverPulsePlayer OverPulseDesktop\n' > "$MK_D"
run_capture "apply with existing package entry succeeds" 0 env AOSP_ROOT="$ROOT_D" bash "$SCRIPT"
check_contains "apply reports existing OverPulsePlayer entry" "$TMP/cmd.out" "already listed"
check "existing entry is not duplicated" test "$(grep -cE '(^|[[:space:]])OverPulsePlayer([[:space:]\\]|$)' "$MK_D")" -eq 1
check "existing entry does not create backup" test ! -e "$MK_D.bak"

# Fallback player makefile when no active product makefile exists
ROOT_E="$TMP/aosp-e"
mkdir -p "$ROOT_E/packages/apps"
run_capture "apply without product makefile succeeds" 0 env AOSP_ROOT="$ROOT_E" bash "$SCRIPT"
check "fallback player makefile created" test -f "$ROOT_E/device/overpulse/common/overpulse_player.mk"
check_contains "fallback makefile adds OverPulsePlayer" "$ROOT_E/device/overpulse/common/overpulse_player.mk" "PRODUCT_PACKAGES += OverPulsePlayer"

# Broken manifest and stub Kotlin fail validation
BAD="$TMP/bad-aosp"
cp -R "$ROOT_A" "$BAD"
printf '<manifest><broken>' > "$BAD/packages/apps/OverPulsePlayer/AndroidManifest.xml"
run_capture "ci-validate rejects broken XML" 1 env AOSP_ROOT="$BAD" bash "$SCRIPT" --ci-validate
BAD2="$TMP/bad-aosp2"
cp -R "$ROOT_A" "$BAD2"
printf '\n// TODO stub\n' >> "$BAD2/packages/apps/OverPulsePlayer/src/com/overpulse/player/Theme.kt"
run_capture "ci-validate rejects TODO stub" 1 env AOSP_ROOT="$BAD2" bash "$SCRIPT" --ci-validate

printf 'result: %d passed, %d failed\n' "$PASSED" "$FAILED"
[ "$FAILED" -eq 0 ]
