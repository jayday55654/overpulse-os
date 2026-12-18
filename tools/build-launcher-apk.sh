#!/usr/bin/env bash
# Build the lightweight Overpulse Launcher APK with Android SDK tools only.
# The APK bundles hub-ui/index.html as assets/index.html and registers itself
# as a HOME app (android.intent.category.HOME).
#
# Usage: tools/build-launcher-apk.sh [--out PATH]
# Needs: ANDROID_HOME (or ANDROID_SDK_ROOT) with build-tools, platforms and
#        android.jar; javac and keytool from JDK 17.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"

OUT="$REPO/dist/OverpulseLauncher.apk"
while [ "$#" -gt 0 ]; do
  case "$1" in
    -o|--out) [ "$#" -ge 2 ] || { echo "--out needs a value" >&2; exit 2; }; OUT="$2"; shift 2 ;;
    -h|--help)
      echo "Usage: tools/build-launcher-apk.sh [--out PATH]"
      exit 0
      ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

die() { printf 'build-launcher-apk: %s\n' "$*" >&2; exit 1; }

SDK_ROOT="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-/usr/local/lib/android/sdk}}"
[ -d "$SDK_ROOT" ] || die "missing Android SDK: $SDK_ROOT"
BUILD_TOOLS="$(find "$SDK_ROOT/build-tools" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort -V | tail -n 1)"
[ -n "$BUILD_TOOLS" ] || die "missing Android build-tools under $SDK_ROOT"
AAPT2="$BUILD_TOOLS/aapt2"
D8="$BUILD_TOOLS/d8"
ZIPALIGN="$BUILD_TOOLS/zipalign"
APKSIGNER="$BUILD_TOOLS/apksigner"
for t in "$AAPT2" "$D8" "$ZIPALIGN" "$APKSIGNER"; do
  [ -x "$t" ] || die "missing tool: $t"
done
ANDROID_JAR="$(find "$SDK_ROOT/platforms" -mindepth 2 -maxdepth 2 -name android.jar 2>/dev/null | sort -V | tail -n 1)"
[ -n "$ANDROID_JAR" ] || die "missing android.jar under $SDK_ROOT/platforms"
for t in javac keytool zip unzip; do
  command -v "$t" >/dev/null 2>&1 || die "missing tool: $t"
done

[ -f "$REPO/launcher/AndroidManifest.xml" ] || die "missing launcher/AndroidManifest.xml"
[ -f "$REPO/launcher/res/xml/network_security_config.xml" ] \
  || die "missing launcher/res/xml/network_security_config.xml"
[ -f "$REPO/launcher/src/com/overpulse/launcher/MainActivity.java" ] \
  || die "missing launcher/src/com/overpulse/launcher/MainActivity.java"
[ -f "$REPO/hub-ui/index.html" ] || die "missing hub-ui/index.html"
[ -f "$REPO/hub-ui/offline-tailwind.js" ] || die "missing hub-ui/offline-tailwind.js"
grep -q 'id="overpulse-offline-tailwind"' "$REPO/hub-ui/index.html" \
  || die "hub-ui/index.html must inline the offline utility CSS"
if grep -qE '<script[^>]+src="https?://' "$REPO/hub-ui/index.html"; then
  die "hub-ui/index.html must not load external scripts"
fi
if grep -qE '<link[^>]+href="https?://[^"]+\.css' "$REPO/hub-ui/index.html"; then
  die "hub-ui/index.html must not load external CSS"
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/classes" "$WORK/dex" "$WORK/assets" "$WORK/apk" "$(dirname "$OUT")"
cp "$REPO/hub-ui/index.html" "$WORK/assets/index.html"
cp "$REPO/hub-ui/offline-tailwind.js" "$WORK/assets/offline-tailwind.js"

# 1. Compile the localhost network security config and link the manifest.
"$AAPT2" compile --dir "$REPO/launcher/res" -o "$WORK/res.zip"
"$AAPT2" link \
  -o "$WORK/apk/base.apk" \
  --manifest "$REPO/launcher/AndroidManifest.xml" \
  -R "$WORK/res.zip" \
  -I "$ANDROID_JAR" \
  --min-sdk-version 26 \
  --target-sdk-version 28 \
  --version-code 25000 \
  --version-name 2.5

# 2. Compile Java and convert bytecode to dex.
javac -source 8 -target 8 -Xlint:-options \
  -classpath "$ANDROID_JAR" \
  -d "$WORK/classes" \
  "$REPO/launcher/src/com/overpulse/launcher/MainActivity.java"
mapfile -t CLASS_FILES < <(find "$WORK/classes" -name '*.class' -type f | LC_ALL=C sort)
[ "${#CLASS_FILES[@]}" -gt 0 ] || die "javac produced no classes"
"$D8" --lib "$ANDROID_JAR" --min-api 26 --output "$WORK/dex" "${CLASS_FILES[@]}"
[ -f "$WORK/dex/classes.dex" ] || die "d8 produced no classes.dex"

# 3. Add classes.dex and the Hub UI asset at the APK root.
( cd "$WORK/dex" && zip -q -u "$WORK/apk/base.apk" classes.dex )
( cd "$WORK" && zip -q -u "$WORK/apk/base.apk" assets/index.html assets/offline-tailwind.js )

# 4. Align and sign with a local debug key.
"$ZIPALIGN" -f 4 "$WORK/apk/base.apk" "$WORK/apk/aligned.apk"
KEYSTORE="$WORK/debug.keystore"
keytool -genkeypair -keystore "$KEYSTORE" -storepass android \
  -alias androiddebugkey -keypass android -keyalg RSA -keysize 2048 \
  -validity 10000 -dname "CN=Android Debug,O=Android,C=US" >/dev/null 2>&1
"$APKSIGNER" sign \
  --ks "$KEYSTORE" --ks-pass pass:android --key-pass pass:android \
  --out "$OUT" "$WORK/apk/aligned.apk"
"$APKSIGNER" verify "$OUT" >/dev/null

# 5. Check the package, the HOME intent category and the bundled asset.
BADGING="$("$AAPT2" dump badging "$OUT")"
printf '%s\n' "$BADGING" | grep -q "package: name='com.overpulse.launcher'" \
  || die "APK package is not com.overpulse.launcher"
printf '%s\n' "$BADGING" | grep -q "launchable-activity: name='com.overpulse.launcher.MainActivity'" \
  || die "APK has no launchable MainActivity"
printf '%s\n' "$BADGING" | grep -q "application: label='OVERPULSE'" \
  || die "APK application label is not OVERPULSE"
"$AAPT2" dump xmltree "$OUT" --file AndroidManifest.xml \
  | grep -q 'android.intent.category.HOME' \
  || die "APK manifest has no android.intent.category.HOME"
"$AAPT2" dump xmltree "$OUT" --file AndroidManifest.xml \
  | grep -q 'android.intent.category.DEFAULT' \
  || die "APK manifest has no android.intent.category.DEFAULT"
"$AAPT2" dump xmltree "$OUT" --file AndroidManifest.xml \
  | grep -q 'networkSecurityConfig' \
  || die "APK manifest is missing networkSecurityConfig"
unzip -l "$OUT" | grep -q 'res/xml/network_security_config.xml' \
  || die "APK does not bundle network_security_config.xml"
unzip -l "$OUT" | grep -q 'assets/index.html' \
  || die "APK does not bundle assets/index.html"
unzip -l "$OUT" | grep -q 'assets/offline-tailwind.js' \
  || die "APK does not bundle assets/offline-tailwind.js"

echo "Built $OUT"
ls -lh "$OUT"
