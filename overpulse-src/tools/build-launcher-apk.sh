#!/usr/bin/env bash
# Build the lightweight Overpulse Launcher APK.
# The APK bundles hub-ui/index.html as assets/index.html and registers itself
# as a HOME app (android.intent.category.HOME).
#
# Default (stage) mode builds into:
#   ${OVERPULSE_APK_OUT:-${OVERPULSE_STAGE_ROOT:-$HOME/overpulse-os-stage}/system/priv-app/OverpulseLauncher}
# and writes OverpulseLauncher.apk plus OverpulseLauncher.apk.sha256.
# If no Android SDK is found in stage mode, it writes APK_BUILD_SKIPPED.json
# and exits 0 so a stage-only bundle stays valid.
# With --out PATH it writes only that APK path and fails if the SDK or tools
# are missing (this is the CI behavior).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
HOME_DIR="${HOME:-/data/data/com.termux/files/home}"

die() { printf 'build-launcher-apk: %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Usage: tools/build-launcher-apk.sh [--out PATH] [--auto-sdk]

Builds OverpulseLauncher.apk and a matching .sha256 file.

Default (stage) mode:
  Writes to $OVERPULSE_APK_OUT, or
  $OVERPULSE_STAGE_ROOT/system/priv-app/OverpulseLauncher (default stage root:
  $HOME/overpulse-os-stage). If no Android SDK is found, writes
  APK_BUILD_SKIPPED.json and exits 0.

Options:
  -o, --out PATH   Build to this APK file. Fails if the SDK or tools are missing.
      --auto-sdk   Download Android command-line tools and SDK packages when
                   no SDK is found (needs curl, unzip, java, and network).
  -h, --help       Show this help and exit without writing files.

Environment:
  OVERPULSE_SRC_ROOT    Source tree with launcher/ and hub-ui/ (default: repo root).
  OVERPULSE_STAGE_ROOT  Stage root (default: $HOME/overpulse-os-stage).
  OVERPULSE_APK_OUT     Output directory for the APK and .sha256.
  OVERPULSE_SDK_CACHE   SDK cache for auto-download (default:
                        $HOME/.local/share/overpulse-sdk).
  OVERPULSE_SDK_DIR     Use only this SDK root; skip system SDK search.
  OVERPULSE_AUTO_SDK=1  Same as --auto-sdk.
  ANDROID_SDK_ROOT or ANDROID_HOME  Preinstalled Android SDK location.

If launcher/gradlew exists, the script tries ./gradlew --no-daemon
assembleRelease first. Otherwise it uses aapt2, d8, zipalign, apksigner,
android.jar, javac, keytool, zip, and unzip.
EOF
}

OUT=""
AUTO_SDK="${OVERPULSE_AUTO_SDK:-0}"
while [ "$#" -gt 0 ]; do
  case "$1" in
    -o|--out)
      [ "$#" -ge 2 ] || die "--out needs a value"
      OUT="$2"
      shift 2
      ;;
    --auto-sdk)
      AUTO_SDK=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "unknown option: $1 (try --help)"
      ;;
  esac
done

case "$(printf '%s' "$AUTO_SDK" | tr '[:upper:]' '[:lower:]')" in
  1|true|yes|on) AUTO_SDK_ON=1 ;;
  *) AUTO_SDK_ON=0 ;;
esac

if [ -n "${OVERPULSE_SRC_ROOT:-}" ]; then
  SRC_ROOT="$OVERPULSE_SRC_ROOT"
elif [ -d "$REPO/launcher" ]; then
  SRC_ROOT="$REPO"
else
  SRC_ROOT="$HOME_DIR/overpulse-src"
fi
LAUNCHER_DIR="$SRC_ROOT/launcher"
STAGE_ROOT="${OVERPULSE_STAGE_ROOT:-$HOME_DIR/overpulse-os-stage}"
SDK_CACHE="${OVERPULSE_SDK_CACHE:-$HOME_DIR/.local/share/overpulse-sdk}"

if [ -n "$OUT" ]; then
  STRICT_OUT=1
  OUT_FILE="$OUT"
  OUT_DIR="$(dirname "$OUT")"
else
  STRICT_OUT=0
  OUT_DIR="${OVERPULSE_APK_OUT:-$STAGE_ROOT/system/priv-app/OverpulseLauncher}"
  OUT_FILE="$OUT_DIR/OverpulseLauncher.apk"
fi
SKIP_FILE="$OUT_DIR/APK_BUILD_SKIPPED.json"

[ -f "$LAUNCHER_DIR/AndroidManifest.xml" ] \
  || die "missing $LAUNCHER_DIR/AndroidManifest.xml (set OVERPULSE_SRC_ROOT to the overpulse-src folder)"
[ -f "$LAUNCHER_DIR/res/xml/network_security_config.xml" ] \
  || die "missing launcher/res/xml/network_security_config.xml"
[ -f "$LAUNCHER_DIR/src/com/overpulse/launcher/MainActivity.java" ] \
  || die "missing launcher/src/com/overpulse/launcher/MainActivity.java"
[ -f "$SRC_ROOT/hub-ui/index.html" ] || die "missing hub-ui/index.html"
if grep -qE '<script[^>]+src="https?://' "$SRC_ROOT/hub-ui/index.html"; then
  die "hub-ui/index.html must not load external scripts"
fi
if grep -qE '<link[^>]+href="https?://[^"]+\.css' "$SRC_ROOT/hub-ui/index.html"; then
  die "hub-ui/index.html must not load external CSS"
fi

sdk_has_platform() {
  local root="$1" jar
  [ -d "$root/platforms" ] || return 1
  for jar in "$root"/platforms/android-*/android.jar; do
    [ -f "$jar" ] && return 0
  done
  return 1
}

find_sdk() {
  if [ -n "${OVERPULSE_SDK_DIR:-}" ]; then
    if sdk_has_platform "$OVERPULSE_SDK_DIR"; then
      printf '%s\n' "$OVERPULSE_SDK_DIR"
      return 0
    fi
    return 1
  fi
  local cand
  for cand in \
    "${ANDROID_SDK_ROOT:-}" \
    "${ANDROID_HOME:-}" \
    "$SDK_CACHE" \
    "$HOME_DIR/Android/Sdk" \
    "/opt/android-sdk" \
    "/usr/lib/android-sdk" \
    "/usr/local/lib/android/sdk"
  do
    [ -n "$cand" ] || continue
    if sdk_has_platform "$cand"; then
      printf '%s\n' "$cand"
      return 0
    fi
  done
  return 1
}

install_cmdline_sdk() {
  command -v curl >/dev/null 2>&1 || return 1
  command -v unzip >/dev/null 2>&1 || return 1
  command -v java >/dev/null 2>&1 || return 1

  local zip_path="$SDK_CACHE/cmdline-tools.zip"
  local sdkmanager="$SDK_CACHE/cmdline-tools/latest/bin/sdkmanager"
  local url="https://dl.google.com/android/repository/commandlinetools-linux-11076708_latest.zip"

  mkdir -p "$SDK_CACHE" || return 1
  if [ ! -x "$sdkmanager" ]; then
    echo "Downloading Android command-line tools into $SDK_CACHE..."
    if ! curl -fsSL "$url" -o "$zip_path"; then
      rm -f "$zip_path"
      return 1
    fi
    mkdir -p "$SDK_CACHE/cmdline-tools" || { rm -f "$zip_path"; return 1; }
    if ! unzip -qo "$zip_path" -d "$SDK_CACHE/cmdline-tools"; then
      rm -f "$zip_path"
      return 1
    fi
    rm -f "$zip_path"
    if [ -d "$SDK_CACHE/cmdline-tools/cmdline-tools" ] && [ ! -d "$SDK_CACHE/cmdline-tools/latest" ]; then
      mv "$SDK_CACHE/cmdline-tools/cmdline-tools" "$SDK_CACHE/cmdline-tools/latest" || return 1
    fi
  fi
  [ -x "$sdkmanager" ] || return 1
  yes | "$sdkmanager" --sdk_root="$SDK_CACHE" --licenses >/dev/null 2>&1 || true
  "$sdkmanager" --sdk_root="$SDK_CACHE" \
    "platform-tools" \
    "platforms;android-35" \
    "build-tools;35.0.0" || return 1
  return 0
}

write_skip_json() {
  local status="$1" sdk_found="$2" fix="$3" sdk_json="false" auto_json="false"
  [ "$sdk_found" = "1" ] && sdk_json="true"
  [ "$AUTO_SDK_ON" = "1" ] && auto_json="true"
  mkdir -p "$OUT_DIR"
  cat <<EOF > "$SKIP_FILE"
{
  "component": "OverpulseLauncher.apk",
  "status": "$status",
  "sdk_found": $sdk_json,
  "auto_sdk_enabled": $auto_json,
  "fix": "$fix"
}
EOF
}

write_checksum() {
  local target="$1" base dir
  base="$(basename "$target")"
  dir="$(dirname "$target")"
  ( cd "$dir" && sha256sum "$base" > "$base.sha256" )
}

resolve_tool() {
  local name="$1"
  if [ -n "${BUILD_TOOLS:-}" ] && [ -x "$BUILD_TOOLS/$name" ]; then
    printf '%s\n' "$BUILD_TOOLS/$name"
    return 0
  fi
  command -v "$name" 2>/dev/null || true
}

WORK=""
cleanup() {
  if [ -n "${WORK:-}" ]; then
    rm -rf "$WORK"
  fi
}
trap cleanup EXIT

SDK_DIR="$(find_sdk || true)"
if [ -z "$SDK_DIR" ] && [ "$AUTO_SDK_ON" = "1" ]; then
  if install_cmdline_sdk; then
    SDK_DIR="$(find_sdk || true)"
    if [ -z "$SDK_DIR" ] && sdk_has_platform "$SDK_CACHE"; then
      SDK_DIR="$SDK_CACHE"
    fi
  fi
fi

if [ -z "$SDK_DIR" ]; then
  if [ "$STRICT_OUT" = "1" ]; then
    die "missing Android SDK: set ANDROID_SDK_ROOT or ANDROID_HOME, or run with --auto-sdk / OVERPULSE_AUTO_SDK=1 (online)."
  fi
  write_skip_json "skipped_missing_sdk" 0 \
    "Run with OVERPULSE_AUTO_SDK=1 (online) or set ANDROID_SDK_ROOT to a preinstalled SDK."
  echo "WARN: Android SDK not found; wrote $SKIP_FILE (stage-only bundle remains valid)."
  exit 0
fi

export ANDROID_SDK_ROOT="$SDK_DIR"
export ANDROID_HOME="$SDK_DIR"
echo "Using Android SDK: $SDK_DIR"

if [ "$STRICT_OUT" = "0" ]; then
  rm -f "$SKIP_FILE"
fi

# 1. Prefer a Gradle wrapper if the launcher source ships one.
if [ -x "$LAUNCHER_DIR/gradlew" ]; then
  echo "Building launcher APK with Gradle wrapper..."
  GRADLE_BUILT=0
  if ( cd "$LAUNCHER_DIR" && ./gradlew --no-daemon assembleRelease ); then
    APK_SRC="$(find "$LAUNCHER_DIR" -type f -name '*release*.apk' | sort | head -n 1 || true)"
    if [ -n "$APK_SRC" ] && [ -s "$APK_SRC" ] \
      && [ "$(head -c 2 "$APK_SRC" 2>/dev/null || true)" = "PK" ]; then
      mkdir -p "$OUT_DIR"
      cp "$APK_SRC" "$OUT_FILE"
      write_checksum "$OUT_FILE"
      if [ "$STRICT_OUT" = "0" ]; then
        rm -f "$SKIP_FILE"
        echo "Built & staged: $OUT_FILE"
      else
        echo "Built: $OUT_FILE"
      fi
      ls -lh "$OUT_FILE"
      GRADLE_BUILT=1
    else
      echo "WARN: Gradle finished without a release APK; trying direct SDK build." >&2
    fi
  else
    echo "WARN: Gradle assembleRelease failed; trying direct SDK build." >&2
  fi
  if [ "$GRADLE_BUILT" = "1" ]; then
    exit 0
  fi
fi

# 2. Direct SDK build: aapt2, javac, d8, zip, zipalign, and apksigner.
BUILD_TOOLS="$(find "$SDK_DIR/build-tools" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort -V | tail -n 1 || true)"
ANDROID_JAR="$(find "$SDK_DIR/platforms" -mindepth 2 -maxdepth 2 -name android.jar 2>/dev/null | sort -V | tail -n 1 || true)"
AAPT2="$(resolve_tool aapt2)"
D8="$(resolve_tool d8)"
ZIPALIGN="$(resolve_tool zipalign)"
APKSIGNER="$(resolve_tool apksigner)"

MISSING_TOOLS=""
for t in "$AAPT2" "$D8" "$ZIPALIGN" "$APKSIGNER"; do
  [ -n "$t" ] && [ -x "$t" ] || MISSING_TOOLS="$MISSING_TOOLS ${t:-build-tool}"
done
for t in javac keytool zip unzip; do
  command -v "$t" >/dev/null 2>&1 || MISSING_TOOLS="$MISSING_TOOLS $t"
done
[ -n "$ANDROID_JAR" ] || MISSING_TOOLS="$MISSING_TOOLS android.jar"

if [ -n "$MISSING_TOOLS" ]; then
  if [ "$STRICT_OUT" = "1" ]; then
    die "missing Android build tools or JDK tools:$MISSING_TOOLS"
  fi
  write_skip_json "skipped_missing_tools" 1 \
    "Install Android build-tools 35.0.0, platform android-35, and JDK 17 tools (javac, keytool)."
  echo "WARN: Android SDK found but build tools are missing:$MISSING_TOOLS; wrote $SKIP_FILE (stage-only bundle remains valid)."
  exit 0
fi

WORK="$(mktemp -d)"
mkdir -p "$WORK/classes" "$WORK/dex" "$WORK/assets" "$WORK/apk" "$OUT_DIR"
cp "$SRC_ROOT/hub-ui/index.html" "$WORK/assets/index.html"

# Compile the localhost network security config and link the manifest.
"$AAPT2" compile --dir "$LAUNCHER_DIR/res" -o "$WORK/res.zip"
"$AAPT2" link \
  -o "$WORK/apk/base.apk" \
  --manifest "$LAUNCHER_DIR/AndroidManifest.xml" \
  -R "$WORK/res.zip" \
  -I "$ANDROID_JAR" \
  --min-sdk-version 26 \
  --target-sdk-version 28 \
  --version-code 26000 \
  --version-name 2.6

# Compile Java and convert bytecode to dex.
javac -source 8 -target 8 -Xlint:-options \
  -classpath "$ANDROID_JAR" \
  -d "$WORK/classes" \
  "$LAUNCHER_DIR/src/com/overpulse/launcher/MainActivity.java"
mapfile -t CLASS_FILES < <(find "$WORK/classes" -name '*.class' -type f | LC_ALL=C sort)
[ "${#CLASS_FILES[@]}" -gt 0 ] || die "javac produced no classes"
"$D8" --lib "$ANDROID_JAR" --min-api 26 --output "$WORK/dex" "${CLASS_FILES[@]}"
[ -f "$WORK/dex/classes.dex" ] || die "d8 produced no classes.dex"

# Add classes.dex and the Hub UI asset at the APK root.
( cd "$WORK/dex" && zip -q -u "$WORK/apk/base.apk" classes.dex )
( cd "$WORK" && zip -q -u "$WORK/apk/base.apk" assets/index.html )

# Align and sign with a local debug key.
"$ZIPALIGN" -f 4 "$WORK/apk/base.apk" "$WORK/apk/aligned.apk"
KEYSTORE="$WORK/debug.keystore"
keytool -genkeypair -keystore "$KEYSTORE" -storepass android \
  -alias androiddebugkey -keypass android -keyalg RSA -keysize 2048 \
  -validity 10000 -dname "CN=Android Debug,O=Android,C=US" >/dev/null 2>&1
"$APKSIGNER" sign \
  --ks "$KEYSTORE" --ks-pass pass:android --key-pass pass:android \
  --out "$OUT_FILE" "$WORK/apk/aligned.apk"
"$APKSIGNER" verify "$OUT_FILE" >/dev/null

# Check the package, the HOME intent category and the bundled asset.
BADGING="$("$AAPT2" dump badging "$OUT_FILE")"
printf '%s\n' "$BADGING" | grep -q "package: name='com.overpulse.launcher'" \
  || die "APK package is not com.overpulse.launcher"
printf '%s\n' "$BADGING" | grep -q "launchable-activity: name='com.overpulse.launcher.MainActivity'" \
  || die "APK has no launchable MainActivity"
printf '%s\n' "$BADGING" | grep -q "application: label='OVERPULSE'" \
  || die "APK application label is not OVERPULSE"
"$AAPT2" dump xmltree "$OUT_FILE" --file AndroidManifest.xml \
  | grep -q 'android.intent.category.HOME' \
  || die "APK manifest has no android.intent.category.HOME"
"$AAPT2" dump xmltree "$OUT_FILE" --file AndroidManifest.xml \
  | grep -q 'android.intent.category.DEFAULT' \
  || die "APK manifest has no android.intent.category.DEFAULT"
"$AAPT2" dump xmltree "$OUT_FILE" --file AndroidManifest.xml \
  | grep -q 'networkSecurityConfig' \
  || die "APK manifest is missing networkSecurityConfig"
unzip -l "$OUT_FILE" | grep -q 'res/xml/network_security_config.xml' \
  || die "APK does not bundle network_security_config.xml"
unzip -l "$OUT_FILE" | grep -q 'assets/index.html' \
  || die "APK does not bundle assets/index.html"
"$AAPT2" dump xmltree "$OUT_FILE" --file AndroidManifest.xml \
  | grep -q 'android:exported' \
  || die "APK manifest is missing android:exported"
"$AAPT2" dump xmltree "$OUT_FILE" --file AndroidManifest.xml \
  | grep -q 'hardwareAccelerated' \
  || die "APK manifest is missing hardwareAccelerated"
grep -q 'LAUNCHER FALLBACK SCREEN' "$LAUNCHER_DIR/src/com/overpulse/launcher/MainActivity.java" \
  || die "launcher source is missing crash fallback screen"
grep -q 'setOnApplyWindowInsetsListener' "$LAUNCHER_DIR/src/com/overpulse/launcher/MainActivity.java" \
  || die "launcher source is missing edge-to-edge WindowInsets handling"
grep -q 'MAX_REFRESH_HZ = 120' "$LAUNCHER_DIR/src/com/overpulse/launcher/MainActivity.java" \
  || die "launcher source is missing 120 Hz refresh support"

write_checksum "$OUT_FILE"
if [ "$STRICT_OUT" = "0" ]; then
  rm -f "$SKIP_FILE"
  echo "Built & staged: $OUT_FILE"
else
  echo "Built: $OUT_FILE"
fi
ls -lh "$OUT_FILE"
