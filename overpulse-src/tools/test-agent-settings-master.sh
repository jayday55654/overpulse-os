#!/usr/bin/env bash
# Focused self-test for overpulse-agent-settings-master.sh:
# app generation, SELinux property policy, SystemUI loopback config, wiring, and idempotency.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
SCRIPT="$REPO/overpulse-agent-settings-master.sh"
BUILD="$REPO/tools/build-aosp.sh"
HELPER="$REPO/bin/overpulse-agent-save-key"
LAUNCHER="$REPO/bin/overpulse-ultron-server"
SETTINGS_ENV="$REPO/config/overpulse/agent-settings.env"
PRODUCT_REPO_MK="$REPO/device/overpulse/arm64/overpulse_arm64.mk"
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

make_fixture() {
  local root="$1" mode="${2:-normal}"
  mkdir -p "$root/packages/apps" "$root/frameworks/base/packages/SystemUI/res/xml" \
    "$root/device/overpulse/arm64"
  local manifest="$root/frameworks/base/packages/SystemUI/AndroidManifest.xml"
  case "$mode" in
    no-internet)
      cat > "$manifest" <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    package="com.android.systemui">
    <uses-permission android:name="android.permission.RECEIVE_BOOT_COMPLETED" />
    <application android:name=".SystemUIApplication" android:persistent="true">
        <service android:name="SystemUIService" android:exported="true" />
    </application>
</manifest>
EOF
      ;;
    foreign-config)
      cat > "$manifest" <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    package="com.android.systemui">
    <uses-permission android:name="android.permission.INTERNET" />
    <application android:name=".SystemUIApplication"
        android:networkSecurityConfig="@xml/other_config">
        <service android:name="SystemUIService" android:exported="true" />
    </application>
</manifest>
EOF
      ;;
    *)
      cat > "$manifest" <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    xmlns:tools="http://schemas.android.com/tools"
    package="com.android.systemui">
    <uses-permission android:name="android.permission.RECEIVE_BOOT_COMPLETED" />
    <uses-permission android:name="android.permission.INTERNET" />
    <application android:name=".SystemUIApplication" android:persistent="true">
        <service android:name="SystemUIService" android:exported="true" />
    </application>
</manifest>
EOF
      ;;
  esac
  cat > "$root/device/overpulse/arm64/BoardConfig.mk" <<'EOF'
TARGET_ARCH := arm64
BOARD_SEPOLICY_DIRS += build/make/target/board/generic_arm64/sepolicy
EOF
  cat > "$root/device/overpulse/arm64/overpulse_arm64.mk" <<'EOF'
PRODUCT_NAME := overpulse_arm64
PRODUCT_PACKAGES += SystemUI
EOF
}

[ -x "$SCRIPT" ] && pass "agent settings generator is executable" || fail "agent settings generator is not executable"
bash -n "$SCRIPT" && pass "agent settings generator parses" || fail "agent settings generator syntax"
run_capture "agent settings generator help exits clean" 0 bash "$SCRIPT" --help
check_contains "help shows script usage" "$TMP/cmd.out" "Usage: overpulse-agent-settings-master.sh"
check_contains "help lists product makefile override" "$TMP/cmd.out" "OVERPULSE_PRODUCT_MK"
run_capture "agent settings generator rejects unknown argument" 1 bash "$SCRIPT" --unknown
check_contains "unknown argument error suggests help" "$TMP/cmd.out" "unknown argument"
run_capture "agent settings generator rejects extra arguments" 1 bash "$SCRIPT" --help extra
check_contains "extra argument error is clear" "$TMP/cmd.out" "unexpected arguments"

# Repository and build integration checks.
check "build-aosp.sh runs overpulse-agent-settings-master.sh" \
  grep -qF 'overpulse-agent-settings-master.sh' "$BUILD"
check "build-aosp.sh has stage_agent_settings" \
  grep -qF 'stage_agent_settings' "$BUILD"
check "build-aosp.sh requires SystemUI after AOSP sync" \
  grep -qF 'OVERPULSE_REQUIRE_SYSTEMUI' "$BUILD"

# Shared settings constants and wiring.
check "shared settings constants file exists" test -s "$SETTINGS_ENV"
check "shared settings constants file parses with sh" sh -n "$SETTINGS_ENV"
check_contains "shared constants define API key property" "$SETTINGS_ENV" 'OVERPULSE_AGENT_PROP_API_KEY=persist.overpulse.nvidia_api_key'
check_contains "shared constants define model" "$SETTINGS_ENV" 'OVERPULSE_AGENT_DEFAULT_MODEL=nvidia/nemotron-3.5-lightning-30b-a3b'
check "save key helper reads shared settings constants" \
  grep -qF 'agent-settings.env' "$HELPER"
check "save key helper has no duplicate API key property constant" \
  bash -c '! grep -qF "persist.overpulse.nvidia_api_key" "$1"' _ "$HELPER"
check "generator reads shared settings constants" \
  grep -qF 'config/overpulse/agent-settings.env' "$SCRIPT"
check "generator reads local Ultron launcher source" \
  grep -qF 'bin/overpulse-ultron-server' "$SCRIPT"
check "generator validates staged local Ultron launcher self-test" \
  grep -qF 'Staged local Ultron launcher self-test failed' "$SCRIPT"
check "generator has no duplicate default model literal" \
  bash -c '! grep -qF "nvidia/nemotron-3.5-lightning-30b-a3b" "$1"' _ "$SCRIPT"
check "product makefile installs shared settings constants" \
  grep -qF 'prebuilt/overpulse-os/config/overpulse/agent-settings.env:$(TARGET_COPY_OUT_SYSTEM)/etc/overpulse/agent-settings.env' "$PRODUCT_REPO_MK"
check "build-aosp.sh stages shared settings constants" \
  grep -qF 'config/overpulse/agent-settings.env' "$BUILD"

# Save key helper wiring and built-in self-test.
[ -x "$HELPER" ] && pass "save key helper is executable" || fail "save key helper is not executable"
bash -n "$HELPER" && pass "save key helper parses with bash" || fail "save key helper bash syntax"
sh -n "$HELPER" && pass "save key helper parses with sh" || fail "save key helper sh syntax"
check "product makefile installs save key helper in /system/bin" \
  grep -qF 'prebuilt/overpulse-os/overpulse-agent-save-key:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-agent-save-key' "$PRODUCT_REPO_MK"
check "build-aosp.sh stages save key helper" \
  grep -qF 'bin/overpulse-agent-save-key' "$BUILD"
check "check-aosp-product maps save key helper" \
  grep -qF 'overpulse-os/overpulse-agent-save-key) src="$REPO/bin/overpulse-agent-save-key"' "$REPO/tools/check-aosp-product.sh"
# Local Ultron llama-server launcher checks.
[ -x "$LAUNCHER" ] && pass "local Ultron launcher is executable" || fail "local Ultron launcher is not executable"
bash -n "$LAUNCHER" && pass "local Ultron launcher parses with bash" || fail "local Ultron launcher bash syntax"
sh -n "$LAUNCHER" && pass "local Ultron launcher parses with sh" || fail "local Ultron launcher sh syntax"
check "product makefile installs local Ultron launcher in /system/bin" \
  grep -qF 'prebuilt/overpulse-os/overpulse-ultron-server:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-ultron-server' "$PRODUCT_REPO_MK"
check "build-aosp.sh stages local Ultron launcher" \
  grep -qF 'bin/overpulse-ultron-server' "$BUILD"
check "check-aosp-product maps local Ultron launcher" \
  grep -qF 'overpulse-os/overpulse-ultron-server) src="$REPO/bin/overpulse-ultron-server"' "$REPO/tools/check-aosp-product.sh"
run_capture "local Ultron launcher self-test passes" 0 sh "$LAUNCHER" --self-test
check_contains "local Ultron launcher self-test reports zero failed" "$TMP/cmd.out" "0 failed"
run_capture "local Ultron launcher self-test ignores host override" 0 \
  env OVERPULSE_ULTRON_HOST=0.0.0.0 sh "$LAUNCHER" --self-test
check_contains "host override self-test reports zero failed" "$TMP/cmd.out" "0 failed"
run_capture "local Ultron launcher print succeeds" 0 sh "$LAUNCHER" --print
check_contains "local Ultron launcher default model path" "$TMP/cmd.out" '-m /data/local/ultron/model.gguf'
check_contains "local Ultron launcher default host and port" "$TMP/cmd.out" '--host 127.0.0.1 --port 8080'
check_contains "local Ultron launcher flash attention flag" "$TMP/cmd.out" '-fa on'
check_contains "local Ultron launcher q8_0 KV cache flags" "$TMP/cmd.out" '-ctk q8_0 -ctv q8_0'
check_contains "local Ultron launcher ngram speculative flag" "$TMP/cmd.out" '--spec-type ngram-mod:n_max=32,n_min=8'
check_contains "local Ultron launcher single parallel slot" "$TMP/cmd.out" '--parallel 1'
check_contains "local Ultron launcher context and batch flags" "$TMP/cmd.out" '-c 4096 -b 512 -ub 256'
run_capture "local Ultron launcher print quotes model path with spaces" 0 \
  env OVERPULSE_ULTRON_MODEL="/data/local/ultron/my model.gguf" sh "$LAUNCHER" --print
check_contains "local Ultron launcher print shows quoted model path" "$TMP/cmd.out" "-m '/data/local/ultron/my model.gguf'"
STUB_ULTRON="$TMP/ultron-stub"
mkdir -p "$STUB_ULTRON"
cat > "$STUB_ULTRON/llama-server" <<'SH'
#!/bin/sh
printf '%s\n' "$@" > "$STUB_ARGS_FILE"
SH
chmod 0755 "$STUB_ULTRON/llama-server"
MODEL_STUB="$TMP/model.gguf"
: > "$MODEL_STUB"
ARGS_FILE="$TMP/ultron-args.txt"
run_capture "local Ultron launcher starts with exact command" 0 \
  env PATH="$STUB_ULTRON:$PATH" STUB_ARGS_FILE="$ARGS_FILE" \
  OVERPULSE_ULTRON_MODEL="$MODEL_STUB" OVERPULSE_ULTRON_BIN="$STUB_ULTRON/llama-server" \
  sh "$LAUNCHER"
cat > "$TMP/expected-ultron-args.txt" <<EOF
-m
$MODEL_STUB
--host
127.0.0.1
--port
8080
-fa
on
-ctk
q8_0
-ctv
q8_0
--spec-type
ngram-mod:n_max=32,n_min=8
--parallel
1
-c
4096
-b
512
-ub
256
EOF
check "local Ultron launcher passes exact llama-server flags" \
  cmp -s "$ARGS_FILE" "$TMP/expected-ultron-args.txt"
run_capture "local Ultron launcher passes host override" 0 \
  env PATH="$STUB_ULTRON:$PATH" STUB_ARGS_FILE="$ARGS_FILE" \
  OVERPULSE_ULTRON_MODEL="$MODEL_STUB" OVERPULSE_ULTRON_HOST=0.0.0.0 \
  OVERPULSE_ULTRON_BIN="$STUB_ULTRON/llama-server" sh "$LAUNCHER"
check "local Ultron launcher passes host override to llama-server" \
  grep -qFx '0.0.0.0' "$ARGS_FILE"
SPACE_MODEL="$TMP/my model.gguf"
: > "$SPACE_MODEL"
run_capture "local Ultron launcher passes model path with spaces" 0 \
  env PATH="$STUB_ULTRON:$PATH" STUB_ARGS_FILE="$ARGS_FILE" \
  OVERPULSE_ULTRON_MODEL="$SPACE_MODEL" OVERPULSE_ULTRON_BIN="$STUB_ULTRON/llama-server" sh "$LAUNCHER"
check "local Ultron launcher keeps spaced model path as one argument" \
  grep -qFx "$SPACE_MODEL" "$ARGS_FILE"
PRINT_CMD="$(OVERPULSE_ULTRON_MODEL="$SPACE_MODEL" OVERPULSE_ULTRON_BIN="$STUB_ULTRON/llama-server" sh "$LAUNCHER" --print)"
run_capture "local Ultron launcher printed command runs with spaced path" 0 \
  env PATH="$STUB_ULTRON:$PATH" STUB_ARGS_FILE="$ARGS_FILE" sh -c "$PRINT_CMD"
check "local Ultron launcher printed command keeps spaced path intact" \
  grep -qFx "$SPACE_MODEL" "$ARGS_FILE"
run_capture "local Ultron launcher rejects a missing model" 1 \
  env PATH="$STUB_ULTRON:$PATH" OVERPULSE_ULTRON_MODEL="$TMP/missing-model.gguf" \
  OVERPULSE_ULTRON_BIN="$STUB_ULTRON/llama-server" sh "$LAUNCHER"
check_contains "missing model error is clear" "$TMP/cmd.out" "model file not found"
run_capture "local Ultron launcher rejects missing llama-server" 1 \
  env PATH="$STUB_ULTRON:$PATH" OVERPULSE_ULTRON_MODEL="$MODEL_STUB" \
  OVERPULSE_ULTRON_BIN="$TMP/no-such-llama-server" sh "$LAUNCHER"
check_contains "missing llama-server error is clear" "$TMP/cmd.out" "llama-server not found"
run_capture "local Ultron launcher help succeeds" 0 sh "$LAUNCHER" --help
check_contains "local Ultron launcher help shows usage" "$TMP/cmd.out" "Usage: overpulse-ultron-server"
run_capture "local Ultron launcher rejects extra print arguments" 1 sh "$LAUNCHER" --print extra
check_contains "extra print argument error is clear" "$TMP/cmd.out" "unexpected arguments"
run_capture "local Ultron launcher rejects extra self-test arguments" 1 sh "$LAUNCHER" --self-test extra
run_capture "local Ultron launcher rejects an unknown argument" 1 sh "$LAUNCHER" --bad-argument
check_contains "unknown launcher argument suggests help" "$TMP/cmd.out" "use --help"
check "save key helper has AOSP 14 temp fallback" \
  grep -qF '/data/local/tmp' "$HELPER"
check "save key helper fake commands use Android sh path" \
  grep -qF 'fake_sh="/system/bin/sh"' "$HELPER"
run_capture "save key helper self-test passes" 0 sh "$HELPER" --self-test
check_contains "save key helper self-test runs save cases" "$TMP/cmd.out" "ok    saves key from stdin"
check_contains "save key helper self-test rejects positional keys" "$TMP/cmd.out" "ok    rejects positional key argument"
check_contains "save key helper self-test rejects extra arguments" "$TMP/cmd.out" "ok    rejects extra arguments"
check_contains "save key helper self-test rejects multi-line input" "$TMP/cmd.out" "ok    rejects multi-line stdin"
check_contains "save key helper self-test checks rejected writes" "$TMP/cmd.out" "ok    reports a rejected property write"
check_contains "save key helper self-test reports zero failed" "$TMP/cmd.out" "0 failed"
run_capture "save key helper self-test ignores a missing TMPDIR" 0 env TMPDIR=/nonexistent sh "$HELPER" --self-test
check_contains "save key helper fallback self-test reports zero failed" "$TMP/cmd.out" "0 failed"
run_capture "save key helper rejects a missing settings override" 1 env OVERPULSE_AGENT_SETTINGS_ENV="$TMP/missing-settings.env" sh "$HELPER" --status
check_contains "missing override error names settings file" "$TMP/cmd.out" "missing shared settings constants"
printf 'OVERPULSE_AGENT_PROP_API_KEY=persist.overpulse.nvidia_api_key\n' > "$TMP/incomplete-settings.env"
run_capture "save key helper rejects an incomplete settings file" 1 env OVERPULSE_AGENT_SETTINGS_ENV="$TMP/incomplete-settings.env" sh "$HELPER" --status
check_contains "incomplete settings error names missing constant" "$TMP/cmd.out" "missing OVERPULSE_AGENT_PROP_MODEL"
SYSROOT="$TMP/system-layout"
mkdir -p "$SYSROOT/bin" "$SYSROOT/etc/overpulse"
cp "$HELPER" "$SYSROOT/bin/overpulse-agent-save-key"
chmod 0755 "$SYSROOT/bin/overpulse-agent-save-key"
cp "$SETTINGS_ENV" "$SYSROOT/etc/overpulse/agent-settings.env"
run_capture "installed-layout helper self-test passes" 0 sh "$SYSROOT/bin/overpulse-agent-save-key" --self-test
check_contains "installed-layout helper self-test reports zero failed" "$TMP/cmd.out" "0 failed"
run_capture "save key helper rejects positional key" 1 sh "$HELPER" "nvapi-selftest-positional"
check_contains "save key helper positional error mentions --stdin" "$TMP/cmd.out" "positional API keys are not accepted"
run_capture "save key helper rejects piped key without --stdin" 1 bash -c 'printf "nvapi-selftest-pipe\\n" | sh "$1"' _ "$HELPER"
check_contains "save key helper no-flag error mentions --stdin" "$TMP/cmd.out" "requires --stdin"
run_capture "save key helper rejects extra arguments" 1 sh "$HELPER" --status extra
check_contains "save key helper extra-argument error is clear" "$TMP/cmd.out" "unexpected arguments"
run_capture "save key helper rejects extra --stdin arguments" 1 bash -c 'printf "nvapi-selftest-extra\\n" | sh "$1" --stdin extra' _ "$HELPER"
run_capture "save key helper rejects multi-line stdin" 1 bash -c 'printf "nvapi-selftest-one\\nnvapi-selftest-two\\n" | sh "$1" --stdin' _ "$HELPER"
check_contains "save key helper multi-line error is clear" "$TMP/cmd.out" "must be one line"

# Main fixture: active product makefile and normal SystemUI manifest.
ROOT_A="$TMP/aosp-a"
make_fixture "$ROOT_A" normal
SYSUI_A="$ROOT_A/frameworks/base/packages/SystemUI"
SYSUI_MANIFEST_A="$SYSUI_A/AndroidManifest.xml"
SYSUI_CFG_A="$SYSUI_A/res/xml/overpulse_network_security_config.xml"
BOARD_A="$ROOT_A/device/overpulse/arm64/BoardConfig.mk"
PRODUCT_A="$ROOT_A/device/overpulse/arm64/overpulse_arm64.mk"
SEPOLICY_A="$ROOT_A/device/overpulse/common/sepolicy/system_ext/private"
APP_A="$ROOT_A/packages/apps/OverPulseAgentSettings"
HELPER_A="$ROOT_A/device/overpulse/common/bin/overpulse-agent-save-key"
LAUNCHER_A="$ROOT_A/device/overpulse/common/bin/overpulse-ultron-server"
CONFIG_A="$ROOT_A/device/overpulse/common/etc/overpulse/agent-settings.env"
BRIDGE_A="$SYSUI_A/src/com/overpulse/systemui/agent/UltronAgentBridge.kt"
cp "$SYSUI_MANIFEST_A" "$TMP/sysui-original.xml"
cp "$BOARD_A" "$TMP/board-original.mk"
cp "$PRODUCT_A" "$TMP/product-original.mk"

run_capture "apply completes on an AOSP fixture" 0 env AOSP_ROOT="$ROOT_A" bash "$SCRIPT"
check_contains "apply logs SELinux policy creation" "$TMP/cmd.out" "wrote SELinux property policy"
check_contains "apply logs BoardConfig wiring" "$TMP/cmd.out" "wired SELinux property policy"
check_contains "apply logs SystemUI network wiring" "$TMP/cmd.out" "wired loopback-only cleartext config"
check_contains "apply logs validation pass" "$TMP/cmd.out" "Generated files, SELinux policy, SystemUI network config, and XML validation passed"
check_contains "apply logs local Ultron launcher staging" "$TMP/cmd.out" "staged local Ultron launcher"
check_contains "apply logs local Ultron launcher install path" "$TMP/cmd.out" "/system/bin/overpulse-ultron-server"

required=(
  "$APP_A/Android.bp"
  "$APP_A/AndroidManifest.xml"
  "$APP_A/src/com/overpulse/agentsettings/AgentSettingsActivity.kt"
  "$APP_A/res/layout/activity_agent_settings.xml"
  "$APP_A/res/xml/network_security_config.xml"
  "$BRIDGE_A"
  "$SEPOLICY_A/property.te"
  "$SEPOLICY_A/property_contexts"
  "$SEPOLICY_A/overpulse.te"
  "$HELPER_A"
  "$LAUNCHER_A"
  "$CONFIG_A"
  "$SYSUI_CFG_A"
  "$SYSUI_MANIFEST_A"
)
for f in "${required[@]}"; do
  check "generated ${f#$ROOT_A/}" test -s "$f"
done

# App manifest, activity, and route checks.
check_contains "Android.bp has app module name" "$APP_A/Android.bp" 'name: "OverPulseAgentSettings"'
check_contains "Android.bp uses platform APIs" "$APP_A/Android.bp" "platform_apis: true"
check_contains "Android.bp uses platform certificate" "$APP_A/Android.bp" 'certificate: "platform"'
check_contains "Android.bp is privileged" "$APP_A/Android.bp" "privileged: true"
check_contains "manifest uses system UID" "$APP_A/AndroidManifest.xml" 'android:sharedUserId="android.uid.system"'
check_contains "manifest requests INTERNET" "$APP_A/AndroidManifest.xml" "android.permission.INTERNET"
check_contains "manifest requests network state" "$APP_A/AndroidManifest.xml" "android.permission.ACCESS_NETWORK_STATE"
check_contains "manifest points to loopback network config" "$APP_A/AndroidManifest.xml" 'android:networkSecurityConfig="@xml/network_security_config"'
check_contains "activity saves NVIDIA API key property" "$APP_A/src/com/overpulse/agentsettings/AgentSettingsActivity.kt" 'persist.overpulse.nvidia_api_key'
check_contains "activity saves NVIDIA model property" "$APP_A/src/com/overpulse/agentsettings/AgentSettingsActivity.kt" 'persist.overpulse.nvidia_model'
check_contains "activity saves prefer NVIDIA property" "$APP_A/src/com/overpulse/agentsettings/AgentSettingsActivity.kt" 'persist.overpulse.agent_prefer_nvidia'
check_contains "activity saves dry run property" "$APP_A/src/com/overpulse/agentsettings/AgentSettingsActivity.kt" 'persist.overpulse.agent_dry_run'
check_contains "activity uses local Ultron port 8080" "$APP_A/src/com/overpulse/agentsettings/AgentSettingsActivity.kt" 'http://127.0.0.1:8080/v1/chat/completions'
check_contains "activity uses local Ultron port 8081 fallback" "$APP_A/src/com/overpulse/agentsettings/AgentSettingsActivity.kt" 'http://127.0.0.1:8081/v1/chat/completions'
check_contains "activity uses HTTPS NVIDIA endpoint" "$APP_A/src/com/overpulse/agentsettings/AgentSettingsActivity.kt" 'https://integrate.api.nvidia.com/v1/chat/completions'
check_contains "activity bypasses proxy for local calls" "$APP_A/src/com/overpulse/agentsettings/AgentSettingsActivity.kt" 'Proxy.NO_PROXY'
check_contains "activity writes system properties" "$APP_A/src/com/overpulse/agentsettings/AgentSettingsActivity.kt" 'SystemProperties.set(key, value)'
check_contains "activity uses shared default prefer flag" "$APP_A/src/com/overpulse/agentsettings/AgentSettingsActivity.kt" 'SystemProperties.get(PROP_PREFER_NVIDIA, DEFAULT_PREFER_NVIDIA)'
check_contains "layout adds clear key button" "$APP_A/res/layout/activity_agent_settings.xml" '@+id/btnClearKey'
check_contains "layout adds reset defaults button" "$APP_A/res/layout/activity_agent_settings.xml" '@+id/btnResetDefaults'
check_contains "activity wires clear key button" "$APP_A/src/com/overpulse/agentsettings/AgentSettingsActivity.kt" 'btnClearKey.setOnClickListener { clearKey() }'
check_contains "activity wires reset defaults button" "$APP_A/src/com/overpulse/agentsettings/AgentSettingsActivity.kt" 'btnResetDefaults.setOnClickListener { resetDefaults() }'
check_contains "activity validates key length" "$APP_A/src/com/overpulse/agentsettings/AgentSettingsActivity.kt" 'key.length > 91'
check_contains "activity validates key whitespace" "$APP_A/src/com/overpulse/agentsettings/AgentSettingsActivity.kt" 'it.isWhitespace()'
check_contains "activity validates key characters" "$APP_A/src/com/overpulse/agentsettings/AgentSettingsActivity.kt" 'NVIDIA API key contains unsupported characters'
check "generated activity has no unresolved settings constants" \
  bash -c '! grep -qF "__OVERPULSE_AGENT_" "$1"' _ "$APP_A/src/com/overpulse/agentsettings/AgentSettingsActivity.kt"

# Hybrid bridge checks.
check_contains "bridge object is present" "$BRIDGE_A" 'object UltronAgentBridge'
check_contains "bridge reads NVIDIA API key property" "$BRIDGE_A" 'persist.overpulse.nvidia_api_key'
check_contains "bridge reads NVIDIA model property" "$BRIDGE_A" 'persist.overpulse.nvidia_model'
check_contains "bridge reads prefer NVIDIA property" "$BRIDGE_A" 'persist.overpulse.agent_prefer_nvidia'
check_contains "bridge reads dry run property" "$BRIDGE_A" 'persist.overpulse.agent_dry_run'
check_contains "bridge uses local Ultron port 8080" "$BRIDGE_A" 'http://127.0.0.1:8080/v1/chat/completions'
check_contains "bridge uses local Ultron port 8081 fallback" "$BRIDGE_A" 'http://127.0.0.1:8081/v1/chat/completions'
check_contains "bridge uses HTTPS NVIDIA endpoint" "$BRIDGE_A" 'https://integrate.api.nvidia.com/v1/chat/completions'
check_contains "bridge bypasses proxy for loopback" "$BRIDGE_A" 'Proxy.NO_PROXY'
check_contains "bridge disables redirects" "$BRIDGE_A" 'instanceFollowRedirects = false'
check_contains "bridge uses shared default dry run flag" "$BRIDGE_A" 'SystemProperties.get(PROP_DRY_RUN, DEFAULT_DRY_RUN)'
check_contains "bridge whitelists agent actions" "$BRIDGE_A" 'ALLOWED_ACTIONS = setOf("tap", "type", "swipe_up", "done")'
check_contains "bridge rejects unsupported actions" "$BRIDGE_A" 'Unsupported action'
check_contains "bridge clamps invalid coordinates" "$BRIDGE_A" 'it.isFinite() && it >= 0f'
check "generated bridge has no unresolved settings constants" \
  bash -c '! grep -qF "__OVERPULSE_AGENT_" "$1"' _ "$BRIDGE_A"
while IFS='=' read -r cfg_key cfg_value; do
  case "$cfg_key" in ''|'#'*) continue ;; esac
  check_contains "activity matches shared constant $cfg_key" "$APP_A/src/com/overpulse/agentsettings/AgentSettingsActivity.kt" "$cfg_value"
  check_contains "bridge matches shared constant $cfg_key" "$BRIDGE_A" "$cfg_value"
done < "$SETTINGS_ENV"

# SELinux property policy checks.
check_contains "policy defines overpulse_prop type" "$SEPOLICY_A/property.te" 'system_internal_prop(overpulse_prop)'
check_contains "property_contexts maps persist.overpulse." "$SEPOLICY_A/property_contexts" 'persist.overpulse.'
check_contains "property_contexts maps to overpulse_prop" "$SEPOLICY_A/property_contexts" 'u:object_r:overpulse_prop:s0'
check "property_contexts line maps prefix to type" \
  grep -qE '^persist\.overpulse\.[[:space:]]+u:object_r:overpulse_prop:s0$' "$SEPOLICY_A/property_contexts"
check_contains "policy allows system_app writes" "$SEPOLICY_A/overpulse.te" 'set_prop(system_app, overpulse_prop)'
check_contains "policy allows system_app reads" "$SEPOLICY_A/overpulse.te" 'get_prop(system_app, overpulse_prop)'
check_contains "policy allows platform_app_all reads" "$SEPOLICY_A/overpulse.te" 'get_prop(platform_app_all, overpulse_prop)'
check_contains "policy allows shell writes" "$SEPOLICY_A/overpulse.te" 'set_prop(shell, overpulse_prop)'
check_contains "policy allows shell reads" "$SEPOLICY_A/overpulse.te" 'get_prop(shell, overpulse_prop)'

# AOSP 14-16 has platform_app but not platform_app_all.
ROOT_G="$TMP/aosp-g"
make_fixture "$ROOT_G" normal
mkdir -p "$ROOT_G/system/sepolicy/public"
printf 'attribute coredomain;\n' > "$ROOT_G/system/sepolicy/public/attributes"
run_capture "legacy AOSP policy generation succeeds" 0 env AOSP_ROOT="$ROOT_G" bash "$SCRIPT"
SEPOLICY_G="$ROOT_G/device/overpulse/common/sepolicy/system_ext/private/overpulse.te"
check_contains "legacy AOSP grants platform_app reads" "$SEPOLICY_G" 'get_prop(platform_app, overpulse_prop)'
check "legacy AOSP omits missing platform_app_all" \
  bash -c '! grep -qF "platform_app_all" "$1"' _ "$SEPOLICY_G"

# BoardConfig wiring and backup checks.
check "BoardConfig has existing policy line" \
  grep -qF 'BOARD_SEPOLICY_DIRS += build/make/target/board/generic_arm64/sepolicy' "$BOARD_A"
check "BoardConfig wires system_ext private policy once" \
  test "$(grep -cF 'SYSTEM_EXT_PRIVATE_SEPOLICY_DIRS += device/overpulse/common/sepolicy/system_ext/private' "$BOARD_A")" -eq 1
check "BoardConfig backup exists" test -f "$BOARD_A.bak"
check "BoardConfig backup keeps original content" cmp -s "$BOARD_A.bak" "$TMP/board-original.mk"

# SystemUI network config and manifest checks.
check "SystemUI config disables blanket cleartext" \
  grep -qF '<base-config cleartextTrafficPermitted="false" />' "$SYSUI_CFG_A"
check "SystemUI config has one cleartext allow block" \
  test "$(grep -cF 'cleartextTrafficPermitted="true"' "$SYSUI_CFG_A")" -eq 1
check_contains "SystemUI config allows 127.0.0.1" "$SYSUI_CFG_A" '<domain includeSubdomains="false">127.0.0.1</domain>'
check_contains "SystemUI config allows localhost" "$SYSUI_CFG_A" '<domain includeSubdomains="false">localhost</domain>'
check "SystemUI config does not allow subdomains" \
  bash -c '! grep -qF "includeSubdomains=\"true\"" "$1"' _ "$SYSUI_CFG_A"
check "SystemUI manifest has networkSecurityConfig once" \
  test "$(grep -cF 'android:networkSecurityConfig="@xml/overpulse_network_security_config"' "$SYSUI_MANIFEST_A")" -eq 1
check "SystemUI manifest has INTERNET permission once" \
  test "$(grep -cF 'android.permission.INTERNET' "$SYSUI_MANIFEST_A")" -eq 1
check "SystemUI manifest does not add blanket cleartext" \
  bash -c '! grep -qF "usesCleartextTraffic" "$1"' _ "$SYSUI_MANIFEST_A"
check "SystemUI manifest backup exists" test -f "$SYSUI_MANIFEST_A.bak"
check "SystemUI manifest backup keeps original content" cmp -s "$SYSUI_MANIFEST_A.bak" "$TMP/sysui-original.xml"

# XML structure assertions using Python.
if python3 - "$APP_A/AndroidManifest.xml" "$APP_A/res/layout/activity_agent_settings.xml" \
  "$APP_A/res/xml/network_security_config.xml" "$SYSUI_CFG_A" "$SYSUI_MANIFEST_A" <<'PY'
import sys
import xml.etree.ElementTree as ET

ns = "{http://schemas.android.com/apk/res/android}"

app_manifest = ET.parse(sys.argv[1]).getroot()
assert app_manifest.attrib["package"] == "com.overpulse.agentsettings"
assert app_manifest.attrib[ns + "sharedUserId"] == "android.uid.system"
perms = {p.attrib[ns + "name"] for p in app_manifest.findall("uses-permission")}
assert {"android.permission.INTERNET", "android.permission.ACCESS_NETWORK_STATE"} <= perms
app = app_manifest.find("application")
assert app.attrib[ns + "networkSecurityConfig"] == "@xml/network_security_config"
activity = app.find("activity")
assert activity is not None and activity.attrib[ns + "exported"] == "true"
assert len(activity.findall("intent-filter")) >= 1

ET.parse(sys.argv[2])

app_cfg = ET.parse(sys.argv[3]).getroot()
base = app_cfg.find("base-config")
assert base is not None and base.attrib["cleartextTrafficPermitted"] == "false"
domain_cfg = app_cfg.find("domain-config")
assert domain_cfg is not None and domain_cfg.attrib["cleartextTrafficPermitted"] == "true"
assert {d.text.strip() for d in domain_cfg.findall("domain")} == {"127.0.0.1", "localhost"}
assert all(d.attrib.get("includeSubdomains") == "false" for d in domain_cfg.findall("domain"))

sysui_cfg = ET.parse(sys.argv[4]).getroot()
base = sysui_cfg.find("base-config")
assert base is not None and base.attrib["cleartextTrafficPermitted"] == "false"
domain_cfgs = sysui_cfg.findall("domain-config")
assert len(domain_cfgs) == 1
assert domain_cfgs[0].attrib["cleartextTrafficPermitted"] == "true"
assert {d.text.strip() for d in domain_cfgs[0].findall("domain")} == {"127.0.0.1", "localhost"}
assert all(d.attrib.get("includeSubdomains") == "false" for d in domain_cfgs[0].findall("domain"))

sysui_manifest = ET.parse(sys.argv[5]).getroot()
perms = {p.attrib[ns + "name"] for p in sysui_manifest.findall("uses-permission")}
assert "android.permission.INTERNET" in perms
assert "android.permission.RECEIVE_BOOT_COMPLETED" in perms
app = sysui_manifest.find("application")
assert app.attrib[ns + "networkSecurityConfig"] == "@xml/overpulse_network_security_config"
assert "usesCleartextTraffic" not in app.attrib
assert app.find("service").attrib[ns + "name"] == "SystemUIService"
PY
then
  pass "XML manifests and network configs have the expected structure"
else
  fail "XML manifests and network configs have the expected structure"
fi

# Product makefile wiring and backup checks.
check "product makefile lists OverPulseAgentSettings once" \
  test "$(grep -cF 'OverPulseAgentSettings' "$PRODUCT_A")" -eq 1
check "product makefile backup exists" test -f "$PRODUCT_A.bak"
check "product makefile backup keeps original content" cmp -s "$PRODUCT_A.bak" "$TMP/product-original.mk"
check_contains "product makefile keeps SystemUI" "$PRODUCT_A" "SystemUI"
check_contains "active product makefile installs save key helper" "$PRODUCT_A" 'PRODUCT_COPY_FILES += device/overpulse/common/bin/overpulse-agent-save-key:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-agent-save-key'
check "active product makefile wires helper once" \
  test "$(grep -cF 'overpulse-agent-save-key:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-agent-save-key' "$PRODUCT_A")" -eq 1
check_contains "active product makefile installs shared settings constants" "$PRODUCT_A" 'PRODUCT_COPY_FILES += device/overpulse/common/etc/overpulse/agent-settings.env:$(TARGET_COPY_OUT_SYSTEM)/etc/overpulse/agent-settings.env'
check "active product makefile wires settings constants once" \
  test "$(grep -cF 'agent-settings.env:$(TARGET_COPY_OUT_SYSTEM)/etc/overpulse/agent-settings.env' "$PRODUCT_A")" -eq 1
check_contains "active product makefile installs local Ultron launcher" "$PRODUCT_A" 'PRODUCT_COPY_FILES += device/overpulse/common/bin/overpulse-ultron-server:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-ultron-server'
check "active product makefile wires local Ultron launcher once" \
  test "$(grep -cF 'overpulse-ultron-server:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-ultron-server' "$PRODUCT_A")" -eq 1
check "active staged settings constants are present" test -f "$CONFIG_A"
check "active staged settings constants match source" cmp -s "$SETTINGS_ENV" "$CONFIG_A"
check "active staged save key helper is executable" test -x "$HELPER_A"
check "active staged save key helper matches source" cmp -s "$HELPER" "$HELPER_A"
run_capture "active staged save key helper self-test passes" 0 sh "$HELPER_A" --self-test
check_contains "active staged helper self-test reports zero failed" "$TMP/cmd.out" "0 failed"
check "active staged local Ultron launcher is executable" test -x "$LAUNCHER_A"
check "active staged local Ultron launcher matches source" cmp -s "$LAUNCHER" "$LAUNCHER_A"
run_capture "active staged local Ultron launcher self-test passes" 0 sh "$LAUNCHER_A" --self-test
check_contains "active staged launcher self-test reports zero failed" "$TMP/cmd.out" "0 failed"

# Second apply must be idempotent and keep backups stable.
sha256sum \
  "$APP_A/AndroidManifest.xml" \
  "$APP_A/src/com/overpulse/agentsettings/AgentSettingsActivity.kt" \
  "$BRIDGE_A" \
  "$SEPOLICY_A/property.te" \
  "$SEPOLICY_A/property_contexts" \
  "$SEPOLICY_A/overpulse.te" \
  "$SYSUI_CFG_A" \
  "$SYSUI_MANIFEST_A" \
  "$BOARD_A" \
  "$PRODUCT_A" \
  "$HELPER_A" \
  "$LAUNCHER_A" \
  "$CONFIG_A" > "$TMP/idempotent.sha256"
cp "$BOARD_A.bak" "$TMP/board-bak-first.mk"
cp "$SYSUI_MANIFEST_A.bak" "$TMP/sysui-bak-first.xml"
cp "$PRODUCT_A.bak" "$TMP/product-bak-first.mk"

run_capture "second apply succeeds" 0 env AOSP_ROOT="$ROOT_A" bash "$SCRIPT"
check_contains "second apply reports SELinux already wired" "$TMP/cmd.out" "SELinux policy already wired"
check_contains "second apply reports SystemUI already wired" "$TMP/cmd.out" "SystemUI network security config already wired"
check_contains "second apply reports package already listed" "$TMP/cmd.out" "already listed"
check_contains "second apply reports save key helper already wired" "$TMP/cmd.out" "save key helper already wired"
check_contains "second apply reports shared settings constants already wired" "$TMP/cmd.out" "shared settings constants already wired"
check_contains "second apply reports local Ultron launcher already wired" "$TMP/cmd.out" "local Ultron launcher already wired"
check "second apply keeps generated files unchanged" sha256sum -c "$TMP/idempotent.sha256"
check "second apply keeps BoardConfig policy entry single" \
  test "$(grep -cF 'SYSTEM_EXT_PRIVATE_SEPOLICY_DIRS += device/overpulse/common/sepolicy/system_ext/private' "$BOARD_A")" -eq 1
check "second apply keeps SystemUI attr single" \
  test "$(grep -cF 'android:networkSecurityConfig="@xml/overpulse_network_security_config"' "$SYSUI_MANIFEST_A")" -eq 1
check "second apply keeps package entry single" \
  test "$(grep -cF 'OverPulseAgentSettings' "$PRODUCT_A")" -eq 1
check "second apply keeps save key helper entry single" \
  test "$(grep -cF 'overpulse-agent-save-key:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-agent-save-key' "$PRODUCT_A")" -eq 1
check "second apply keeps settings constants entry single" \
  test "$(grep -cF 'agent-settings.env:$(TARGET_COPY_OUT_SYSTEM)/etc/overpulse/agent-settings.env' "$PRODUCT_A")" -eq 1
check "second apply keeps local Ultron launcher entry single" \
  test "$(grep -cF 'overpulse-ultron-server:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-ultron-server' "$PRODUCT_A")" -eq 1
check "second apply keeps BoardConfig backup stable" cmp -s "$BOARD_A.bak" "$TMP/board-bak-first.mk"
check "second apply keeps SystemUI backup stable" cmp -s "$SYSUI_MANIFEST_A.bak" "$TMP/sysui-bak-first.xml"
check "second apply keeps product backup stable" cmp -s "$PRODUCT_A.bak" "$TMP/product-bak-first.mk"

# Standard product wiring must restore missing staged helper/config/launcher files.
rm -f "$HELPER_A" "$CONFIG_A" "$LAUNCHER_A"
run_capture "re-apply restores missing staged helper, constants, and launcher" 0 env AOSP_ROOT="$ROOT_A" bash "$SCRIPT"
check "re-apply restores executable save key helper" test -x "$HELPER_A"
check "re-apply restores matching save key helper" cmp -s "$HELPER" "$HELPER_A"
check "re-apply restores matching settings constants" cmp -s "$SETTINGS_ENV" "$CONFIG_A"
check_contains "re-apply logs staged helper restore" "$TMP/cmd.out" "staged save key helper"
check "re-apply restores executable local Ultron launcher" test -x "$LAUNCHER_A"
check "re-apply restores matching local Ultron launcher" cmp -s "$LAUNCHER" "$LAUNCHER_A"
check_contains "re-apply logs staged launcher restore" "$TMP/cmd.out" "staged local Ultron launcher"

# Fallback product makefile and missing INTERNET permission insertion.
ROOT_B="$TMP/aosp-b"
make_fixture "$ROOT_B" no-internet
BOARD_B="$ROOT_B/device/overpulse/arm64/BoardConfig.mk"
PRODUCT_B="$ROOT_B/device/overpulse/arm64/overpulse_arm64.mk"
COMMON_MK_B="$ROOT_B/device/overpulse/common/overpulse_agent_settings.mk"
HELPER_B="$ROOT_B/device/overpulse/common/bin/overpulse-agent-save-key"
LAUNCHER_B="$ROOT_B/device/overpulse/common/bin/overpulse-ultron-server"
CONFIG_B="$ROOT_B/device/overpulse/common/etc/overpulse/agent-settings.env"
SYSUI_MANIFEST_B="$ROOT_B/frameworks/base/packages/SystemUI/AndroidManifest.xml"
printf '# placeholder product makefile\n' > "$PRODUCT_B"
cp "$PRODUCT_B" "$TMP/product-b-original.mk"
cp "$SYSUI_MANIFEST_B" "$TMP/sysui-b-original.xml"
run_capture "fallback apply succeeds without product makefile entries" 0 env AOSP_ROOT="$ROOT_B" bash "$SCRIPT"
check "fallback makefile is created" test -s "$COMMON_MK_B"
check_contains "fallback makefile adds OverPulseAgentSettings" \
  "$COMMON_MK_B" 'PRODUCT_PACKAGES += OverPulseAgentSettings'
check_contains "fallback makefile adds PRODUCT_COPY_FILES" \
  "$COMMON_MK_B" 'PRODUCT_COPY_FILES +='
check_contains "fallback makefile installs save key helper" \
  "$COMMON_MK_B" 'device/overpulse/common/bin/overpulse-agent-save-key:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-agent-save-key'
check_contains "fallback makefile installs shared settings constants" \
  "$COMMON_MK_B" 'device/overpulse/common/etc/overpulse/agent-settings.env:$(TARGET_COPY_OUT_SYSTEM)/etc/overpulse/agent-settings.env'
check_contains "fallback makefile installs local Ultron launcher" \
  "$COMMON_MK_B" 'device/overpulse/common/bin/overpulse-ultron-server:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-ultron-server'
check "fallback staged save key helper is executable" test -x "$HELPER_B"
check "fallback staged save key helper matches source" cmp -s "$HELPER" "$HELPER_B"
check "fallback staged settings constants are present" test -f "$CONFIG_B"
check "fallback staged settings constants match source" cmp -s "$SETTINGS_ENV" "$CONFIG_B"
check "fallback staged local Ultron launcher is executable" test -x "$LAUNCHER_B"
check "fallback staged local Ultron launcher matches source" cmp -s "$LAUNCHER" "$LAUNCHER_B"
run_capture "fallback staged save key helper self-test passes" 0 sh "$HELPER_B" --self-test
check_contains "fallback staged helper self-test reports zero failed" "$TMP/cmd.out" "0 failed"
run_capture "fallback staged local Ultron launcher self-test passes" 0 sh "$LAUNCHER_B" --self-test
check_contains "fallback staged launcher self-test reports zero failed" "$TMP/cmd.out" "0 failed"
check_contains "fallback inherits agent settings makefile" "$PRODUCT_B" \
  '$(call inherit-product, device/overpulse/common/overpulse_agent_settings.mk)'
check "fallback product backup exists" test -f "$PRODUCT_B.bak"
check "fallback product backup keeps original content" cmp -s "$PRODUCT_B.bak" "$TMP/product-b-original.mk"
check "missing INTERNET permission is added once" \
  test "$(grep -cF 'android.permission.INTERNET' "$SYSUI_MANIFEST_B")" -eq 1
check "missing networkSecurityConfig is added" \
  grep -qF 'android:networkSecurityConfig="@xml/overpulse_network_security_config"' "$SYSUI_MANIFEST_B"
check "missing INTERNET manifest backup exists" test -f "$SYSUI_MANIFEST_B.bak"
check "missing INTERNET manifest backup keeps original content" cmp -s "$SYSUI_MANIFEST_B.bak" "$TMP/sysui-b-original.xml"
check "missing INTERNET manifest remains valid XML" \
  python3 -c 'import sys, xml.etree.ElementTree as ET; ET.parse(sys.argv[1])' "$SYSUI_MANIFEST_B"

# Fallback-to-active transition must not add duplicate direct wiring.
cat >> "$PRODUCT_B" <<'EOF'
PRODUCT_NAME := overpulse_arm64
PRODUCT_PACKAGES += SystemUI
EOF
cp "$PRODUCT_B" "$TMP/product-b-before-transition.mk"
run_capture "fallback-to-active transition succeeds" 0 env AOSP_ROOT="$ROOT_B" bash "$SCRIPT"
check_contains "transition reports inherited agent settings makefile" "$TMP/cmd.out" "already inherits"
check "transition adds no direct OverPulseAgentSettings line" \
  bash -c '! grep -qF "PRODUCT_PACKAGES += OverPulseAgentSettings" "$1"' _ "$PRODUCT_B"
check "transition adds no direct helper copy line" \
  bash -c '! grep -qF "overpulse-agent-save-key:" "$1"' _ "$PRODUCT_B"
check "transition adds no direct launcher copy line" \
  bash -c '! grep -qF "overpulse-ultron-server:" "$1"' _ "$PRODUCT_B"
check "transition keeps product makefile unchanged" cmp -s "$PRODUCT_B" "$TMP/product-b-before-transition.mk"
check "transition keeps single app entry in fallback makefile" \
  test "$(grep -cF 'PRODUCT_PACKAGES += OverPulseAgentSettings' "$COMMON_MK_B")" -eq 1
check "transition keeps single helper copy in fallback makefile" \
  test "$(grep -cF 'overpulse-agent-save-key:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-agent-save-key' "$COMMON_MK_B")" -eq 1
check "transition keeps single settings constants copy in fallback makefile" \
  test "$(grep -cF 'agent-settings.env:$(TARGET_COPY_OUT_SYSTEM)/etc/overpulse/agent-settings.env' "$COMMON_MK_B")" -eq 1
check "transition keeps single launcher copy in fallback makefile" \
  test "$(grep -cF 'overpulse-ultron-server:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-ultron-server' "$COMMON_MK_B")" -eq 1
check "transition keeps fallback helper executable" test -x "$HELPER_B"
run_capture "transition fallback helper self-test passes" 0 sh "$HELPER_B" --self-test
check_contains "transition helper self-test reports zero failed" "$TMP/cmd.out" "0 failed"
check "transition keeps fallback launcher executable" test -x "$LAUNCHER_B"
run_capture "transition fallback launcher self-test passes" 0 sh "$LAUNCHER_B" --self-test
check_contains "transition launcher self-test reports zero failed" "$TMP/cmd.out" "0 failed"

# Stage-only fixture without SystemUI source skips the SystemUI patch but stages the rest.
ROOT_C="$TMP/aosp-c"
mkdir -p "$ROOT_C/packages/apps" "$ROOT_C/device/overpulse/arm64"
cp "$BOARD_B" "$ROOT_C/device/overpulse/arm64/BoardConfig.mk"
printf 'PRODUCT_NAME := overpulse_arm64\nPRODUCT_COPY_FILES += $(LOCAL_PATH)/overpulse-agent-save-key:system/bin/overpulse-agent-save-key\nPRODUCT_COPY_FILES += $(LOCAL_PATH)/agent-settings.env:system/etc/overpulse/agent-settings.env\nPRODUCT_COPY_FILES += $(LOCAL_PATH)/overpulse-ultron-server:system/bin/overpulse-ultron-server\n' > "$ROOT_C/device/overpulse/arm64/overpulse_arm64.mk"
run_capture "stage-only apply without SystemUI succeeds" 0 env AOSP_ROOT="$ROOT_C" bash "$SCRIPT"
check "legacy helper path is detected without duplicate wiring" \
  test "$(grep -cF 'overpulse-agent-save-key:' "$ROOT_C/device/overpulse/arm64/overpulse_arm64.mk")" -eq 1
check "legacy constants path is detected without duplicate wiring" \
  test "$(grep -cF 'agent-settings.env:' "$ROOT_C/device/overpulse/arm64/overpulse_arm64.mk")" -eq 1
check "legacy launcher path is detected without duplicate wiring" \
  test "$(grep -cF 'overpulse-ultron-server:' "$ROOT_C/device/overpulse/arm64/overpulse_arm64.mk")" -eq 1
check "legacy paths do not stage unused common helper" \
  test ! -e "$ROOT_C/device/overpulse/common/bin/overpulse-agent-save-key"
check "legacy paths do not stage unused common constants" \
  test ! -e "$ROOT_C/device/overpulse/common/etc/overpulse/agent-settings.env"
check "legacy paths do not stage unused common launcher" \
  test ! -e "$ROOT_C/device/overpulse/common/bin/overpulse-ultron-server"
check_contains "stage-only apply logs skipped SystemUI config" "$TMP/cmd.out" "skipped loopback network config"
check "stage-only apply does not create SystemUI network config" \
  test ! -e "$ROOT_C/frameworks/base/packages/SystemUI/res/xml/overpulse_network_security_config.xml"
check "stage-only apply still writes bridge" \
  test -s "$ROOT_C/frameworks/base/packages/SystemUI/src/com/overpulse/systemui/agent/UltronAgentBridge.kt"
check "stage-only apply still writes SELinux policy" \
  test -s "$ROOT_C/device/overpulse/common/sepolicy/system_ext/private/property.te"
check "stage-only apply still writes AndroidManifest.xml" \
  test -s "$ROOT_C/packages/apps/OverPulseAgentSettings/AndroidManifest.xml"
run_capture "require SystemUI fails without manifest" 1 env AOSP_ROOT="$ROOT_C" OVERPULSE_REQUIRE_SYSTEMUI=1 bash "$SCRIPT"
check_contains "require SystemUI error names missing manifest" "$TMP/cmd.out" "SystemUI AndroidManifest.xml not found"

# Commented makefile entries must not suppress active wiring or validation.
ROOT_COMMENT="$TMP/aosp-comment"
make_fixture "$ROOT_COMMENT" normal
PRODUCT_COMMENT="$ROOT_COMMENT/device/overpulse/arm64/overpulse_arm64.mk"
cat >> "$PRODUCT_COMMENT" <<'EOF'
# PRODUCT_PACKAGES += OverPulseAgentSettings
# PRODUCT_COPY_FILES += device/overpulse/common/bin/overpulse-agent-save-key:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-agent-save-key
# PRODUCT_COPY_FILES += device/overpulse/common/etc/overpulse/agent-settings.env:$(TARGET_COPY_OUT_SYSTEM)/etc/overpulse/agent-settings.env
# PRODUCT_COPY_FILES += device/overpulse/common/bin/overpulse-ultron-server:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-ultron-server
EOF
run_capture "commented makefile entries are ignored and replaced" 0 \
  env AOSP_ROOT="$ROOT_COMMENT" bash "$SCRIPT"
check_contains "commented fixture logs launcher wiring" "$TMP/cmd.out" "wired local Ultron launcher"
check "commented fixture adds active package entry" \
  test "$(grep -vE '^[[:space:]]*#' "$PRODUCT_COMMENT" | grep -cF 'PRODUCT_PACKAGES += OverPulseAgentSettings')" -eq 1
check "commented fixture adds active helper entry" \
  test "$(grep -vE '^[[:space:]]*#' "$PRODUCT_COMMENT" | grep -cF 'overpulse-agent-save-key:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-agent-save-key')" -eq 1
check "commented fixture adds active settings constants entry" \
  test "$(grep -vE '^[[:space:]]*#' "$PRODUCT_COMMENT" | grep -cF 'agent-settings.env:$(TARGET_COPY_OUT_SYSTEM)/etc/overpulse/agent-settings.env')" -eq 1
check "commented fixture adds active launcher entry" \
  test "$(grep -vE '^[[:space:]]*#' "$PRODUCT_COMMENT" | grep -cF 'overpulse-ultron-server:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-ultron-server')" -eq 1
check "commented fixture stages launcher" \
  test -x "$ROOT_COMMENT/device/overpulse/common/bin/overpulse-ultron-server"

# Existing foreign networkSecurityConfig must be rejected without editing the manifest.
ROOT_D="$TMP/aosp-d"
make_fixture "$ROOT_D" foreign-config
SYSUI_MANIFEST_D="$ROOT_D/frameworks/base/packages/SystemUI/AndroidManifest.xml"
SYSUI_DIR_D="$ROOT_D/frameworks/base/packages/SystemUI"
cp "$SYSUI_MANIFEST_D" "$TMP/sysui-d-original.xml"
run_capture "foreign networkSecurityConfig is rejected" 1 env AOSP_ROOT="$ROOT_D" bash "$SCRIPT"
check_contains "foreign config error explains refusal" "$TMP/cmd.out" "refusing to replace it"
check "foreign config leaves SystemUI manifest unchanged" cmp -s "$SYSUI_MANIFEST_D" "$TMP/sysui-d-original.xml"
check "foreign config does not create manifest backup" test ! -e "$SYSUI_MANIFEST_D.bak"
if ls "$SYSUI_DIR_D"/AndroidManifest.xml.tmp.* >/dev/null 2>&1; then
  fail "foreign config leaves no temporary manifest"
else
  pass "foreign config leaves no temporary manifest"
fi

# Missing BoardConfig must fail because the SELinux policy cannot be wired.
ROOT_E="$TMP/aosp-e"
make_fixture "$ROOT_E" normal
rm -f "$ROOT_E/device/overpulse/arm64/BoardConfig.mk"
run_capture "missing BoardConfig is rejected" 1 env AOSP_ROOT="$ROOT_E" bash "$SCRIPT"
check_contains "missing BoardConfig error is clear" "$TMP/cmd.out" "No BoardConfig.mk found"

# Explicit path overrides must fail cleanly when the file is missing.
run_capture "missing product makefile override is rejected" 1 \
  env AOSP_ROOT="$ROOT_A" OVERPULSE_PRODUCT_MK="$TMP/missing-product.mk" bash "$SCRIPT"
check_contains "missing product override error is clear" "$TMP/cmd.out" "OVERPULSE_PRODUCT_MK does not exist"
run_capture "missing board config override is rejected" 1 \
  env AOSP_ROOT="$ROOT_A" OVERPULSE_BOARD_CONFIG="$TMP/missing-board.mk" bash "$SCRIPT"
check_contains "missing board override error is clear" "$TMP/cmd.out" "OVERPULSE_BOARD_CONFIG does not exist"

# Missing launcher source must fail before staging.
MASTER_NO_LAUNCHER="$TMP/master-no-launcher"
mkdir -p "$MASTER_NO_LAUNCHER/bin" "$MASTER_NO_LAUNCHER/config/overpulse"
cp "$SCRIPT" "$MASTER_NO_LAUNCHER/overpulse-agent-settings-master.sh"
cp "$HELPER" "$MASTER_NO_LAUNCHER/bin/overpulse-agent-save-key"
cp "$SETTINGS_ENV" "$MASTER_NO_LAUNCHER/config/overpulse/agent-settings.env"
: > "$MASTER_NO_LAUNCHER/bin/overpulse-ultron-server"
run_capture "missing local Ultron launcher source is rejected" 1 \
  env AOSP_ROOT="$ROOT_A" bash "$MASTER_NO_LAUNCHER/overpulse-agent-settings-master.sh"
check_contains "missing launcher source error is clear" "$TMP/cmd.out" "Missing local Ultron launcher"

# A staged launcher that fails self-test must fail validation.
printf '#!/bin/sh\nexit 1\n' > "$MASTER_NO_LAUNCHER/bin/overpulse-ultron-server"
ROOT_V="$TMP/aosp-v"
make_fixture "$ROOT_V" normal
run_capture "invalid staged local Ultron launcher fails validation" 1 \
  env AOSP_ROOT="$ROOT_V" bash "$MASTER_NO_LAUNCHER/overpulse-agent-settings-master.sh"
check_contains "invalid staged launcher error is clear" "$TMP/cmd.out" "Staged local Ultron launcher self-test failed"

# Non-AOSP root must fail.
ROOT_F="$TMP/empty"
mkdir -p "$ROOT_F"
run_capture "non-AOSP root is rejected" 1 env AOSP_ROOT="$ROOT_F" bash "$SCRIPT"
check_contains "non-AOSP root error is clear" "$TMP/cmd.out" "does not look like an AOSP tree"

printf 'result: %d passed, %d failed\n' "$PASSED" "$FAILED"
[ "$FAILED" -eq 0 ]
