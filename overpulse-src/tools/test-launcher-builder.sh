#!/usr/bin/env bash
# Self-test for tools/build-launcher-apk.sh without a real Android SDK.
# Covers help, skip status, strict --out failures, auto-SDK failure cleanup,
# and the Gradle wrapper path with a fake SDK and fake release APK.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
BUILDER="$REPO/tools/build-launcher-apk.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

pass=0
fail=0
ok() { printf 'ok    %s\n' "$*"; pass=$((pass + 1)); }
bad() { printf 'FAIL  %s\n' "$*" >&2; fail=$((fail + 1)); }

for t in bash env python3 sha256sum cmp find grep head sort tail tr unzip; do
  command -v "$t" >/dev/null 2>&1 || { echo "missing tool: $t" >&2; exit 1; }
done

# Clear host SDK variables so every check is deterministic.
run_clean() {
  env -u ANDROID_HOME -u ANDROID_SDK_ROOT \
    -u OVERPULSE_AUTO_SDK -u OVERPULSE_APK_OUT -u OVERPULSE_SRC_ROOT \
    -u OVERPULSE_SDK_DIR -u OVERPULSE_SDK_CACHE -u OVERPULSE_STAGE_ROOT \
    "$@"
}

# 1. --help prints usage and writes nothing.
HELP_HOME="$TMP/help-home"
mkdir -p "$HELP_HOME"
if run_clean HOME="$HELP_HOME" bash "$BUILDER" --help > "$TMP/help.out" 2> "$TMP/help.err" \
  && [ ! -s "$TMP/help.err" ] \
  && grep -qF 'Usage: tools/build-launcher-apk.sh' "$TMP/help.out" \
  && grep -qF 'OVERPULSE_AUTO_SDK' "$TMP/help.out" \
  && [ -z "$(find "$HELP_HOME" -mindepth 1 -print -quit)" ]; then
  ok "builder --help prints usage and writes no files"
else
  bad "builder --help failed or wrote files"
fi

# 2. Stage mode without an SDK writes explicit skip status and exits 0.
STAGE1="$TMP/stage1"
if run_clean HOME="$TMP/home1" OVERPULSE_SDK_DIR="$TMP/no-sdk" \
  OVERPULSE_STAGE_ROOT="$STAGE1" bash "$BUILDER" > "$TMP/skip.out" 2> "$TMP/skip.err"; then
  SKIP1="$STAGE1/system/priv-app/OverpulseLauncher/APK_BUILD_SKIPPED.json"
  if [ -s "$SKIP1" ] && python3 - "$SKIP1" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["component"] == "OverpulseLauncher.apk", d
assert d["status"] == "skipped_missing_sdk", d
assert d["sdk_found"] is False, d
assert d["auto_sdk_enabled"] is False, d
assert "OVERPULSE_AUTO_SDK=1" in d["fix"] and "ANDROID_SDK_ROOT" in d["fix"], d
PY
  then
    if [ ! -e "$STAGE1/system/priv-app/OverpulseLauncher/OverpulseLauncher.apk" ] \
      && [ ! -e "$STAGE1/system/priv-app/OverpulseLauncher/OverpulseLauncher.apk.sha256" ] \
      && grep -qF 'WARN: Android SDK not found' "$TMP/skip.out"; then
      ok "stage mode without SDK writes skipped_missing_sdk JSON and exits 0"
    else
      bad "stage mode without SDK wrote an unexpected APK or message"
    fi
  else
    bad "stage skip JSON has wrong fields: $(cat "$SKIP1" 2>/dev/null)"
  fi
else
  bad "stage mode without SDK did not exit 0: $(cat "$TMP/skip.err")"
fi

# 3. Strict --out mode without an SDK fails and writes no skip marker.
if run_clean HOME="$TMP/home2" OVERPULSE_SDK_DIR="$TMP/no-sdk" \
  bash "$BUILDER" --out "$TMP/out-fail/OverpulseLauncher.apk" \
  > "$TMP/strict.out" 2> "$TMP/strict.err"; then
  bad "strict --out mode accepted a missing SDK"
elif grep -qF 'missing Android SDK' "$TMP/strict.err" \
  && [ ! -e "$TMP/out-fail/OverpulseLauncher.apk" ] \
  && [ ! -e "$TMP/out-fail/APK_BUILD_SKIPPED.json" ]; then
  ok "strict --out mode fails on a missing SDK without writing output"
else
  bad "strict --out failure message or files are wrong"
fi

# 4. Auto-SDK failure is safe: no partial zip, skip JSON marks auto enabled.
mkdir -p "$TMP/stub-bin"
for n in java unzip; do
  printf '#!/bin/sh\nexit 0\n' > "$TMP/stub-bin/$n"
  chmod +x "$TMP/stub-bin/$n"
done
printf '#!/bin/sh\necho "stub curl: network disabled" >&2\nexit 7\n' > "$TMP/stub-bin/curl"
chmod +x "$TMP/stub-bin/curl"
STAGE_AUTO="$TMP/stage-auto"
if run_clean HOME="$TMP/home4" OVERPULSE_SDK_DIR="$TMP/no-sdk" \
  OVERPULSE_SDK_CACHE="$TMP/sdk-cache" OVERPULSE_AUTO_SDK=1 \
  OVERPULSE_STAGE_ROOT="$STAGE_AUTO" PATH="$TMP/stub-bin:$PATH" \
  bash "$BUILDER" > "$TMP/auto.out" 2> "$TMP/auto.err"; then
  SKIP_AUTO="$STAGE_AUTO/system/priv-app/OverpulseLauncher/APK_BUILD_SKIPPED.json"
  if [ -s "$SKIP_AUTO" ] \
    && python3 - "$SKIP_AUTO" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["status"] == "skipped_missing_sdk", d
assert d["sdk_found"] is False, d
assert d["auto_sdk_enabled"] is True, d
PY
    then
    if grep -qF 'Downloading Android command-line tools' "$TMP/auto.out" \
      && [ ! -e "$TMP/sdk-cache/cmdline-tools.zip" ] \
      && [ ! -e "$STAGE_AUTO/system/priv-app/OverpulseLauncher/OverpulseLauncher.apk" ]; then
      ok "auto-SDK download failure cleans up and writes skip JSON with auto flag"
    else
      bad "auto-SDK failure left a partial zip or skipped the sync message"
    fi
  else
    bad "auto-SDK skip JSON is wrong: $(cat "$SKIP_AUTO" 2>/dev/null)"
  fi
else
  bad "auto-SDK failure did not exit 0 in stage mode: $(cat "$TMP/auto.err")"
fi

# Fake source tree with a Gradle wrapper that creates a release APK.
SRC="$TMP/fake-src"
mkdir -p "$SRC/hub-ui"
cp -R "$REPO/launcher" "$SRC/launcher"
cp "$REPO/hub-ui/index.html" "$SRC/hub-ui/index.html"
cat > "$SRC/launcher/gradlew" <<'GRADLE'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" > "$(dirname "$0")/gradle-args.txt"
mkdir -p build/outputs/apk/release
printf 'PK\003\004fake-release-apk\n' > build/outputs/apk/release/app-release.apk
GRADLE
chmod +x "$SRC/launcher/gradlew"
printf 'PK\003\004fake-release-apk\n' > "$TMP/fake-expected.apk"
FAKE_SDK="$TMP/fake-sdk"
mkdir -p "$FAKE_SDK/platforms/android-35"
: > "$FAKE_SDK/platforms/android-35/android.jar"

# 5. Stage mode with Gradle wrapper writes APK, checksum, and clears old skip.
STAGE_G="$TMP/stage-gradle"
mkdir -p "$STAGE_G/system/priv-app/OverpulseLauncher"
echo '{}' > "$STAGE_G/system/priv-app/OverpulseLauncher/APK_BUILD_SKIPPED.json"
if run_clean HOME="$TMP/home5" OVERPULSE_SRC_ROOT="$SRC" \
  OVERPULSE_SDK_DIR="$FAKE_SDK" OVERPULSE_STAGE_ROOT="$STAGE_G" \
  bash "$BUILDER" > "$TMP/gradle.out" 2> "$TMP/gradle.err"; then
  OUT_G="$STAGE_G/system/priv-app/OverpulseLauncher"
  if grep -qF -- '--no-daemon assembleRelease' "$SRC/launcher/gradle-args.txt" \
    && cmp -s "$TMP/fake-expected.apk" "$OUT_G/OverpulseLauncher.apk" \
    && [ -s "$OUT_G/OverpulseLauncher.apk.sha256" ] \
    && ( cd "$OUT_G" && sha256sum -c OverpulseLauncher.apk.sha256 >/dev/null 2>&1 ) \
    && [ ! -e "$OUT_G/APK_BUILD_SKIPPED.json" ] \
    && grep -qF 'Built & staged:' "$TMP/gradle.out"; then
    ok "stage mode uses Gradle wrapper, writes APK and checksum, clears stale skip JSON"
  else
    bad "stage Gradle output, checksum, or stale skip cleanup is wrong"
  fi
else
  bad "stage Gradle build failed: $(cat "$TMP/gradle.out" "$TMP/gradle.err")"
fi

# 6. --out PATH still works for CI and writes a matching checksum.
OUT_C="$TMP/out-ci/OverpulseLauncher.apk"
if run_clean HOME="$TMP/home6" OVERPULSE_SRC_ROOT="$SRC" \
  OVERPULSE_SDK_DIR="$FAKE_SDK" bash "$BUILDER" --out "$OUT_C" \
  > "$TMP/out.out" 2> "$TMP/out.err"; then
  if cmp -s "$TMP/fake-expected.apk" "$OUT_C" \
    && [ -s "$OUT_C.sha256" ] \
    && ( cd "$(dirname "$OUT_C")" && sha256sum -c "$(basename "$OUT_C").sha256" >/dev/null 2>&1 ) \
    && [ ! -e "$TMP/out-ci/APK_BUILD_SKIPPED.json" ] \
    && grep -qF 'Built:' "$TMP/out.out"; then
    ok "--out mode writes the APK and checksum without skip JSON"
  else
    bad "--out mode output or checksum is wrong"
  fi
else
  bad "--out mode failed: $(cat "$TMP/out.out" "$TMP/out.err")"
fi

printf 'result: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
