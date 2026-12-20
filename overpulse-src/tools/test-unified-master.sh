#!/usr/bin/env bash
# Self-test for overpulse-unified-master-upgrade.sh. Runs in temporary AOSP/HOME trees.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
ok() { printf 'ok    %s\n' "$*"; }

for t in bash grep python3 sha256sum find sort sh awk; do
  command -v "$t" >/dev/null 2>&1 || fail "missing tool: $t"
done

UNIFIED="$REPO/overpulse-unified-master-upgrade.sh"
[ -f "$UNIFIED" ] || fail "missing $UNIFIED"
[ -x "$UNIFIED" ] || fail "$UNIFIED is not executable"
bash -n "$UNIFIED" || fail "$UNIFIED has a syntax error"

AOSP_ROOT="$TMP/aosp"
HOME_DIR="$TMP/home"
mkdir -p "$AOSP_ROOT" "$HOME_DIR/bin" "$HOME_DIR/.config/overpulse" "$HOME_DIR/.local/share/aicore"
MASTER="$AOSP_ROOT/overpulse-ai-gaming-master.sh"
printf '#!/usr/bin/env bash\necho master\n' > "$MASTER"
for wrapper in overpulse-mood-drawer overpulse-nav-circle overpulse-pc-compat \
  overpulse-ultron; do
  printf '#!/usr/bin/env bash\necho %s\n' "$wrapper" > "$HOME_DIR/bin/$wrapper"
  chmod +x "$HOME_DIR/bin/$wrapper"
done
printf '#!/usr/bin/env bash\necho stale-route\n' > "$HOME_DIR/bin/overpulse-ai-route"
chmod +x "$HOME_DIR/bin/overpulse-ai-route"
printf '<section id="mood"></section>\n' > "$HOME_DIR/.config/overpulse/lockscreen-mood-drawer.html"
printf '<section id="nav"></section>\n' > "$HOME_DIR/.config/overpulse/nav-circle-overlay.html"
cat > "$HOME_DIR/.local/share/aicore/slots.json" <<'JSON'
{
  "schema": "aicore-slots-v1",
  "endpoint": "http://127.0.0",
  "active_slot": "custom",
  "slots": {
    "custom": {"label": "My Custom Slot", "model_file": "custom.gguf", "ctx_size": 2048, "threads": 2},
    "command": {"label": "My Ultron", "model_file": "custom-command.gguf", "endpoint": "http://127.0.0"}
  }
}
JSON

HOME="$HOME_DIR" AOSP_ROOT="$AOSP_ROOT" bash "$UNIFIED" apply > "$TMP/apply.out" 2> "$TMP/apply.err" \
  || fail "unified generator failed: $(cat "$TMP/apply.out" "$TMP/apply.err")"
[ ! -s "$TMP/apply.err" ] || fail "unified generator wrote to stderr: $(cat "$TMP/apply.err")"
grep -qF 'overpulse_holo.mk' "$TMP/apply.out" || fail "generator did not mention overpulse_holo.mk"
grep -qF 'overpulse_unified.mk' "$TMP/apply.out" || fail "generator did not mention overpulse_unified.mk"
grep -qF 'is_local_endpoint' "$HOME_DIR/bin/overpulse-ai-route" \
  || fail "stale user ai-route CLI was not regenerated"
cmp -s "$HOME_DIR/bin/overpulse-ai-route" "$AOSP_ROOT/device/overpulse/common/bin/overpulse-ai-route" \
  || fail "device ai-route CLI does not match regenerated user CLI"
grep -qF 'stale-route' "$HOME_DIR/.local/state/aicore/upgrade-backups/overpulse-ai-route.bak" \
  || fail "stale ai-route CLI was not backed up before replacement"

PKG="$AOSP_ROOT/packages/apps/OverPulseHoloSuite"
COMMON="$AOSP_ROOT/device/overpulse/common"

required=(
  "$PKG/Android.bp"
  "$PKG/AndroidManifest.xml"
  "$PKG/res/values/styles.xml"
  "$PKG/res/xml/network_security_config.xml"
  "$PKG/src/com/overpulse/holo/shaders/HoloShaders.kt"
  "$PKG/src/com/overpulse/holo/sensors/GyroParallaxController.kt"
  "$PKG/src/com/overpulse/holo/notify/HoloNotificationService.kt"
  "$PKG/src/com/overpulse/holo/companion/DraggableAiCompanionOrb.kt"
  "$PKG/src/com/overpulse/holo/companion/UltronOrbBridge.kt"
  "$PKG/src/com/overpulse/holo/launcher/OverPulseHoloLauncherActivity.kt"
  "$PKG/src/com/overpulse/holo/launcher/PcCompatBridge.kt"
  "$PKG/src/com/overpulse/holo/wizard/AiCharacterSetupActivity.kt"
  "$COMMON/bin/overpulse-ai-autoprobe"
  "$COMMON/bin/overpulse-ai-route"
  "$COMMON/bin/overpulse-pc-compat"
  "$COMMON/bin/overpulse-play-certify"
  "$COMMON/init/init.overpulse.holo.rc"
  "$COMMON/config/pc-compat.json"
  "$COMMON/config/release-keys.env.example"
  "$COMMON/bin/overpulse-gaming-hud"
  "$COMMON/bin/overpulse-ultron-advisor"
  "$COMMON/bin/overpulse-ultron-ask"
  "$COMMON/bin/overpulse-ultron-audit"
  "$COMMON/bin/overpulse-optimize"
  "$COMMON/bin/overpulse-pack-release"
  "$COMMON/bin/overpulse-first-boot"
  "$COMMON/config/gaming-hud.json"
  "$COMMON/config/desktop.json"
  "$COMMON/ui/gaming-hud-overlay.html"
  "$COMMON/overpulse_holo.mk"
  "$COMMON/overpulse_unified.mk"
  "$HOME_DIR/bin/overpulse-ai-autoprobe"
  "$HOME_DIR/bin/overpulse-ai-route"
  "$HOME_DIR/bin/overpulse-play-certify"
  "$HOME_DIR/bin/overpulse-gaming-hud"
  "$HOME_DIR/bin/overpulse-ultron-advisor"
  "$HOME_DIR/bin/overpulse-ultron-ask"
  "$HOME_DIR/bin/overpulse-ultron-audit"
  "$HOME_DIR/bin/overpulse-optimize"
  "$HOME_DIR/bin/overpulse-pack-release"
  "$HOME_DIR/.config/overpulse/pc-compat.json"
  "$HOME_DIR/.config/overpulse/play-certification.json"
  "$HOME_DIR/.config/overpulse/gaming-hud.json"
  "$HOME_DIR/.config/overpulse/desktop.json"
  "$HOME_DIR/.config/overpulse/gaming-hud-overlay.html"
)
for f in "${required[@]}"; do
  [ -s "$f" ] || fail "missing or empty generated file: ${f#$TMP/}"
done
[ -x "$COMMON/bin/overpulse-ai-autoprobe" ] || fail "device autoprobe is not executable"
[ -x "$HOME_DIR/bin/overpulse-ai-autoprobe" ] || fail "user autoprobe is not executable"
[ -x "$HOME_DIR/bin/overpulse-play-certify" ] || fail "play certify CLI is not executable"
[ -x "$HOME_DIR/bin/overpulse-ai-route" ] || fail "user ai-route CLI is not executable"
[ -x "$COMMON/bin/overpulse-ai-route" ] || fail "device ai-route CLI is not executable"
[ -x "$HOME_DIR/bin/overpulse-gaming-hud" ] || fail "user gaming hud CLI is not executable"
[ -x "$COMMON/bin/overpulse-gaming-hud" ] || fail "device gaming hud CLI is not executable"
[ -x "$HOME_DIR/bin/overpulse-ultron-advisor" ] || fail "user ultron advisor CLI is not executable"
[ -x "$HOME_DIR/bin/overpulse-ultron-ask" ] || fail "user ultron ask CLI is not executable"
[ -x "$HOME_DIR/bin/overpulse-ultron-audit" ] || fail "user ultron audit CLI is not executable"
[ -x "$HOME_DIR/bin/overpulse-optimize" ] || fail "user optimizer CLI is not executable"
[ -x "$HOME_DIR/bin/overpulse-pack-release" ] || fail "user release packer CLI is not executable"
[ -x "$COMMON/bin/overpulse-ultron-advisor" ] || fail "device ultron advisor CLI is not executable"
[ -x "$COMMON/bin/overpulse-ultron-ask" ] || fail "device ultron ask CLI is not executable"
[ -x "$COMMON/bin/overpulse-ultron-audit" ] || fail "device ultron audit CLI is not executable"
[ -x "$COMMON/bin/overpulse-optimize" ] || fail "device optimizer CLI is not executable"
[ -x "$COMMON/bin/overpulse-pack-release" ] || fail "device release packer CLI is not executable"
[ -x "$COMMON/bin/overpulse-first-boot" ] || fail "device first-boot seeder is not executable"
ok "generator writes Holo base, auto-probe, bridges, configs, Gaming HUD, and Play cert CLI"
ok "upgrade replaces a stale user AI router and keeps a backup"

has() {
  local file="$1" needle="$2"
  grep -qF -- "$needle" "$file" || fail "missing '$needle' in ${file#$TMP/}"
}

# Holo base plus RequiresApi shader fix and network policy.
SHADERS="$PKG/src/com/overpulse/holo/shaders/HoloShaders.kt"
for needle in "HOLO_BUBBLE_AGSL" "DIAMOND_GALAXY_AGSL" "SECTION_WAVE_AGSL" \
  "RuntimeShader" "@RequiresApi(Build.VERSION_CODES.TIRAMISU)" "createBubbleShader"; do
  has "$SHADERS" "$needle"
done
MANIFEST="$PKG/AndroidManifest.xml"
for needle in 'android.permission.INTERNET' 'android.permission.BLUR_WINDOWS' \
  'android:networkSecurityConfig="@xml/network_security_config"' \
  'SETUP_WIZARD' 'NotificationListenerService' 'android.intent.category.HOME'; do
  has "$MANIFEST" "$needle"
done
has "$COMMON/permissions/privapp-permissions-overpulse-holo.xml" 'android.permission.BLUR_WINDOWS'
WIZARD="$PKG/src/com/overpulse/holo/wizard/AiCharacterSetupActivity.kt"
for needle in "enableNotificationListener" "enabled_notification_listeners" \
  "HoloNotificationService" "Intent.CATEGORY_HOME" "startActivity"; do
  has "$WIZARD" "$needle"
done
has "$PKG/res/xml/network_security_config.xml" 'cleartextTrafficPermitted="true"'
has "$PKG/res/xml/network_security_config.xml" '127.0.0.1'
ok "Holo shaders, setup wizard, localhost network policy, and INTERNET permission are wired"

# Auto-probe POSIX script and init rc.
AUTOPROBE="$COMMON/bin/overpulse-ai-autoprobe"
for needle in "LLAMA_EXTRA_FLAGS" "hw-tier.json" "llama-fast-flags.env" \
  "ro.board.platform" "FLAGSHIP-GPU-TURBO" "SAFE-STOCK-DEFAULT" "getprop" \
  "OVERPULSE_VULKAN" "overpulse-hub.pid"; do
  has "$AUTOPROBE" "$needle"
done
if grep -q 'pkill' "$AUTOPROBE"; then
  fail "autoprobe must not use pkill"
fi
sh -n "$AUTOPROBE" || fail "autoprobe is not valid POSIX sh"
INITRC="$COMMON/init/init.overpulse.holo.rc"
for needle in "service overpulse_ai_autoprobe /system/bin/sh /system_ext/bin/overpulse-ai-autoprobe" \
  "user system" "oneshot" "disabled" "seclabel u:r:shell:s0" \
  "sys.boot_completed=1" "mkdir /data/overpulse" "start overpulse_ai_autoprobe"; do
  has "$INITRC" "$needle"
done
bash "$HERE/validate-init-rc.sh" "$INITRC" >/dev/null \
  || fail "init.overpulse.holo.rc failed init rc validation"
ok "universal auto-probe and init.rc are generated without pkill"

# Orb wired to local Ultron (:8081) and the workload lock.
ORB="$PKG/src/com/overpulse/holo/companion/DraggableAiCompanionOrb.kt"
BRIDGE="$PKG/src/com/overpulse/holo/companion/UltronOrbBridge.kt"
for needle in "detectDragGestures" "DraggableAiCompanionOrb" '"AURA"' '"NEURAL"' '"CHRONO"' \
  "UltronOrbBridge" "ultronStatus" "clickable" "Dispatchers.IO"; do
  has "$ORB" "$needle"
done
for needle in "http://127.0.0.1:8081/v1" "active_workload" "chat/completions" \
  "workloadLocked" "PAUSED" "HttpURLConnection"; do
  has "$BRIDGE" "$needle"
done
ok "companion orb is wired to local Ultron (:8081) and the workload lock"

# PC compatibility bridge in the GAMING section.
LAUNCHER="$PKG/src/com/overpulse/holo/launcher/OverPulseHoloLauncherActivity.kt"
for needle in "PcCompatBridgeCard" "sectionName == \"GAMING\"" "HorizontalPager" \
  "DiamondCrystalTile" "FuturisticBottomPrismDock" "overpulse_ai_name"; do
  has "$LAUNCHER" "$needle"
done
PCBRIDGE="$PKG/src/com/overpulse/holo/launcher/PcCompatBridge.kt"
for needle in 'PC COMPATIBILITY BRIDGE' '"FEX"' '"Box64"' '"Proton"' '"DInput"' \
  "pc-compat.json" "workloadLocked" "GAMING SECTION"; do
  has "$PCBRIDGE" "$needle"
done
python3 - "$COMMON/config/pc-compat.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["schema"] == "overpulse-pc-compat-v1"
for layer in ("fex", "box64", "proton", "dinput"):
    assert layer in d["layers"], layer
PY
ok "PC compatibility bridge (FEX/Box64/Proton) is wired into the GAMING section"

# Product makefile copies the new files.
UNIFIEDMK="$COMMON/overpulse_unified.mk"
for needle in "PRODUCT_COPY_FILES +=" "overpulse-ai-autoprobe" "overpulse-ai-route" \
  "overpulse-pc-compat" "overpulse-play-certify" "init.overpulse.holo.rc" \
  "pc-compat.json" "overpulse-gaming-hud" \
  "overpulse-ultron-advisor" "overpulse-ultron-ask" "overpulse-ultron-audit" \
  "overpulse-optimize" "overpulse-pack-release" \
  "overpulse-first-boot" "gaming-hud.json" "desktop.json" "gaming-hud-overlay.html"; do
  has "$UNIFIEDMK" "$needle"
done
has "$UNIFIEDMK" 'device/overpulse/common/bin/overpulse-gaming-hud:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-gaming-hud'
has "$UNIFIEDMK" 'device/overpulse/common/bin/overpulse-ultron-advisor:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-ultron-advisor'
has "$UNIFIEDMK" 'device/overpulse/common/bin/overpulse-ultron-ask:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-ultron-ask'
has "$UNIFIEDMK" 'device/overpulse/common/bin/overpulse-ultron-audit:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-ultron-audit'
has "$UNIFIEDMK" 'device/overpulse/common/bin/overpulse-optimize:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-optimize'
has "$UNIFIEDMK" 'device/overpulse/common/bin/overpulse-pack-release:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-pack-release'
has "$UNIFIEDMK" 'device/overpulse/common/bin/overpulse-first-boot:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-first-boot'
has "$UNIFIEDMK" 'device/overpulse/common/config/gaming-hud.json:$(TARGET_COPY_OUT_SYSTEM)/etc/overpulse/gaming-hud.json'
has "$UNIFIEDMK" 'device/overpulse/common/config/desktop.json:$(TARGET_COPY_OUT_SYSTEM)/etc/overpulse/desktop.json'
has "$UNIFIEDMK" 'device/overpulse/common/ui/gaming-hud-overlay.html:$(TARGET_COPY_OUT_SYSTEM)/etc/overpulse/ui/gaming-hud-overlay.html'
ok "overpulse_unified.mk copies auto-probe, init rc, Gaming HUD, PC config, and Play files"

# User-space staging block copies CLI wrappers, configs, UI fragments, and slots.
STAGE="$HOME_DIR/overpulse-os-stage"
for wrapper in overpulse-mood-drawer overpulse-nav-circle overpulse-pc-compat \
  overpulse-ultron overpulse-ai-route overpulse-gaming-hud \
  overpulse-ultron-advisor overpulse-ultron-ask overpulse-ultron-audit \
  overpulse-optimize overpulse-pack-release; do
  [ -x "$STAGE/system/bin/$wrapper" ] || fail "staged wrapper missing or not executable: $wrapper"
  cmp -s "$HOME_DIR/bin/$wrapper" "$STAGE/system/bin/$wrapper" || fail "staged wrapper differs: $wrapper"
done
[ -x "$STAGE/system/bin/overpulse-first-boot" ] || fail "staged first-boot seeder missing or not executable"
cmp -s "$REPO/bin/overpulse-first-boot" "$STAGE/system/bin/overpulse-first-boot" \
  || fail "staged first-boot seeder differs from repo copy"
for cfg in pc-compat.json gaming-hud.json desktop.json; do
  [ -s "$STAGE/system/etc/overpulse/$cfg" ] || fail "staged config missing: $cfg"
  cmp -s "$HOME_DIR/.config/overpulse/$cfg" "$STAGE/system/etc/overpulse/$cfg" || fail "staged config differs: $cfg"
done
if find "$AOSP_ROOT/device" "$STAGE" \( -name 'play-certification.json' -o -name 'cloud-keys.env' \) -print -quit | grep -q .; then
  fail "secret-named file was staged into AOSP device tree or stage"
fi
if grep -qF 'play-certification.json:' "$UNIFIEDMK"; then
  fail "overpulse_unified.mk must not copy play-certification.json"
fi
for html in lockscreen-mood-drawer.html nav-circle-overlay.html gaming-hud-overlay.html; do
  [ -s "$STAGE/system/etc/overpulse/ui/$html" ] || fail "staged UI fragment missing: $html"
done
cmp -s "$HOME_DIR/.config/overpulse/gaming-hud-overlay.html" "$STAGE/system/etc/overpulse/ui/gaming-hud-overlay.html" \
  || fail "staged gaming HUD overlay differs"
for slots_out in "$STAGE/system/etc/overpulse/aicore/slots.json" \
  "$STAGE/system/etc/overpulse/ai-slots.json"; do
  [ -s "$slots_out" ] || fail "staged slots missing: ${slots_out#$STAGE/}"
  cmp -s "$HOME_DIR/.local/share/aicore/slots.json" "$slots_out" \
    || fail "staged slots differ: ${slots_out#$STAGE/}"
done
cmp -s "$HOME_DIR/bin/overpulse-pc-compat" "$COMMON/bin/overpulse-pc-compat" \
  || fail "existing user pc-compat CLI was not copied to device bin"
ok "user-space staging copies CLI wrappers, configs, UI fragments, and slots"

# Gaming AI HUD device/user CLI behavior.
HUD_HOME="$TMP/hud-cli-home"
mkdir -p "$HUD_HOME"
[ "$(HOME="$HUD_HOME" "$COMMON/bin/overpulse-gaming-hud" status)" = \
  "platform=pc (mode=auto) profile='OverPulse Max' game_mode=fast frame_gen=True dxvk=True hz=120 lock=CLEAR" ] \
  || fail "gaming hud CLI status mismatch"
HOME="$HUD_HOME" "$COMMON/bin/overpulse-gaming-hud" set thermal_profile Balanced >/dev/null \
  || fail "gaming hud CLI set failed"
[ "$(HOME="$HUD_HOME" "$COMMON/bin/overpulse-gaming-hud" json | python3 -c 'import json, sys; d = json.load(sys.stdin); print(d["thermal_profile"])')" = "Balanced" ] \
  || fail "gaming hud CLI json did not keep set value"
HOME="$HUD_HOME" "$COMMON/bin/overpulse-ultron-advisor" "Test Game" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["ok"] is True and d["schema"] == "overpulse-ultron-advice-v1", d
assert d["game"] == "Test Game", d
' || fail "staged ultron advisor output is wrong"
printf '{"endpoint":"http://127.0.0.1:1/v1"}\n' > "$HUD_HOME/slots.json"
HOME="$HUD_HOME" OVERPULSE_SLOTS_JSON="$HUD_HOME/slots.json" \
  "$COMMON/bin/overpulse-ultron-audit" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["schema"] == "overpulse-ultron-audit-v1", d
assert d["python3_available"] is True and d["slots_json_valid"] is True, d
assert d["configs_and_ui"][".config/overpulse/gaming-hud.json"] is True, d
' || fail "staged ultron audit output is wrong"
ok "Gaming HUD CLI, Ultron advisor, and audit CLI are staged and keep validated settings"

# Free cloud AI failover slots and private key template.
CLOUD_KEYS="$HOME_DIR/.config/overpulse/cloud-keys.env"
[ -s "$CLOUD_KEYS" ] || fail "cloud-keys.env template missing"
[ "$(stat -c %a "$CLOUD_KEYS")" = "600" ] || fail "cloud-keys.env is not mode 600"
for key in GROQ_API_KEY GEMINI_API_KEY OPENROUTER_API_KEY; do
  has "$CLOUD_KEYS" "$key=\"\""
done
python3 - "$HOME_DIR/.local/share/aicore/slots.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["failover_chain"] == ["command", "groq_fast", "gemini_flash", "openrouter_free"], d
assert d["active_slot"] == "custom", d
assert d["endpoint"] == "http://127.0.0.1:8081/v1", d
for name in ("command", "groq_fast", "gemini_flash", "openrouter_free"):
    assert name in d["slots"], name
assert d["slots"]["custom"]["label"] == "My Custom Slot", d
assert d["slots"]["command"]["label"] == "My Ultron", d
assert d["slots"]["command"]["model_file"] == "custom-command.gguf", d
assert d["slots"]["command"]["provider"] == "local", d
assert d["slots"]["command"]["endpoint"] == "http://127.0.0.1:8081/v1", d
assert d["slots"]["groq_fast"]["env_key"] == "GROQ_API_KEY", d
assert d["slots"]["groq_fast"]["endpoint"] == "https://api.groq.com/openai/v1", d
assert d["slots"]["gemini_flash"]["model"] == "gemini-2.5-flash", d
assert d["slots"]["gemini_flash"]["endpoint"] == "https://generativelanguage.googleapis.com/v1beta", d
assert d["slots"]["openrouter_free"]["provider"] == "openrouter", d
assert d["slots"]["openrouter_free"]["endpoint"] == "https://openrouter.ai/api/v1", d
PY
[ -x "$COMMON/bin/overpulse-pc-compat" ] || fail "device pc-compat CLI is not executable"
bash -n "$COMMON/bin/overpulse-pc-compat" || fail "device pc-compat CLI syntax error"
[ ! -e "$STAGE/system/etc/overpulse/cloud-keys.env" ] || fail "API key template was staged"
printf '# keep existing keys\nGROQ_API_KEY="unit-test-placeholder"\n' > "$CLOUD_KEYS"
chmod 600 "$CLOUD_KEYS"
ok "free cloud failover slots and private key template are generated"

# AI failover router CLI: status, cloud-key detection, workload pause, failover.
ROUTE="$COMMON/bin/overpulse-ai-route"
[ -x "$ROUTE" ] || fail "device ai-route CLI is not executable"
bash -n "$ROUTE" || fail "device ai-route CLI syntax error"
HOME="$HOME_DIR" "$ROUTE" status > "$TMP/route-status.out" 2> "$TMP/route-status.err" \
  || fail "ai-route status failed: $(cat "$TMP/route-status.out" "$TMP/route-status.err")"
for needle in "chain=command -> groq_fast -> gemini_flash -> openrouter_free" \
  "workload_lock=CLEAR" "command: ready (local http://127.0.0.1:8081/v1)" \
  "groq_fast: ready (groq https://api.groq.com/openai/v1)" \
  "gemini_flash: skipped (missing GEMINI_API_KEY)"; do
  has "$TMP/route-status.out" "$needle"
done
cat > "$TMP/mock-ai.py" <<'PY'
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer

class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        body = json.loads(self.rfile.read(length).decode("utf-8"))
        if self.path.endswith(":generateContent"):
            reply = {"candidates": [{"content": {"parts": [{"text": "mock gemini reply"}]}}]}
        else:
            prompt = body["messages"][-1]["content"]
            reply = {"choices": [{"message": {"role": "assistant", "content": "mock cloud reply: " + prompt}}]}
        raw = json.dumps(reply).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def log_message(self, *args):
        pass

HTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
PY
PORT="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')"
python3 "$TMP/mock-ai.py" "$PORT" > "$TMP/mock.log" 2>&1 &
MOCK_PID=$!
python3 - "$PORT" <<'PY' || fail "mock AI server did not start"
import socket, sys, time
port = int(sys.argv[1])
for _ in range(100):
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=0.2):
            raise SystemExit(0)
    except OSError:
        time.sleep(0.05)
raise SystemExit(1)
PY
cat > "$TMP/route-slots.json" <<JSON
{
  "schema": "overpulse-ai-slots-v2",
  "endpoint": "http://127.0.0.1:1/v1",
  "active_slot": "command",
  "failover_chain": ["command", "groq_fast", "gemini_flash", "openrouter_free"],
  "slots": {
    "command": {"provider": "local", "endpoint": "http://127.0.0.1:1/v1"},
    "groq_fast": {"provider": "groq", "endpoint": "http://127.0.0.1:$PORT/v1", "model": "mock", "env_key": "GROQ_API_KEY"},
    "gemini_flash": {"provider": "gemini", "endpoint": "http://127.0.0.1:$PORT/v1beta", "model": "gemini-2.5-flash", "env_key": "GEMINI_API_KEY"},
    "openrouter_free": {"provider": "openrouter", "endpoint": "http://127.0.0.1:$PORT/v1", "model": "openrouter/free", "env_key": "OPENROUTER_API_KEY"}
  }
}
JSON
printf 'GROQ_API_KEY="unit-test-key"\n' > "$TMP/route-keys.env"
HOME="$HOME_DIR" OVERPULSE_SLOTS_FILE="$TMP/route-slots.json" \
  OVERPULSE_CLOUD_KEYS="$TMP/route-keys.env" "$ROUTE" ask hello \
  > "$TMP/route-ask.out" 2> "$TMP/route-ask.err" \
  || fail "ai-route ask failed: $(cat "$TMP/route-ask.out" "$TMP/route-ask.err")"
grep -qF 'mock cloud reply: hello' "$TMP/route-ask.out" \
  || fail "ai-route did not fail over from local to Groq slot"
[ ! -s "$TMP/route-ask.err" ] || fail "ai-route ask wrote to stderr: $(cat "$TMP/route-ask.err")"
printf 'GEMINI_API_KEY="unit-test-key"\n' > "$TMP/route-keys.env"
HOME="$HOME_DIR" OVERPULSE_SLOTS_FILE="$TMP/route-slots.json" \
  OVERPULSE_CLOUD_KEYS="$TMP/route-keys.env" "$ROUTE" ask vision \
  > "$TMP/route-gemini.out" 2> "$TMP/route-gemini.err" \
  || fail "ai-route gemini failed: $(cat "$TMP/route-gemini.out" "$TMP/route-gemini.err")"
grep -qF 'mock gemini reply' "$TMP/route-gemini.out" \
  || fail "ai-route did not fail over to Gemini slot"
printf 'pc-game-hub\n' > "$TMP/route-lock"
HOME="$HOME_DIR" OVERPULSE_SLOTS_FILE="$TMP/route-slots.json" \
  OVERPULSE_CLOUD_KEYS="$TMP/route-keys.env" OVERPULSE_WORKLOAD_LOCK="$TMP/route-lock" \
  "$ROUTE" ask hello > "$TMP/route-lock.out" 2>&1 \
  || fail "ai-route locked ask failed"
grep -qF '[PAUSED] workload guard active' "$TMP/route-lock.out" \
  || fail "ai-route did not pause on the workload lock"
kill "$MOCK_PID" 2>/dev/null || true
wait "$MOCK_PID" 2>/dev/null || true
ok "AI failover router detects keys, pauses on workload lock, and fails over across slots"

# AI failover router never sends cloud API keys to local endpoints.
cat > "$TMP/capture-ai.py" <<'PY'
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer

log_path = sys.argv[2]


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        body = json.loads(self.rfile.read(length).decode("utf-8"))
        with open(log_path, "a", encoding="utf-8") as fh:
            fh.write(json.dumps({
                "path": self.path,
                "headers": {k.lower(): v for k, v in self.headers.items()},
            }) + "\n")
        if self.path.endswith(":generateContent"):
            reply = {"candidates": [{"content": {"parts": [{"text": "local gemini reply"}]}}]}
        else:
            prompt = body["messages"][-1]["content"]
            reply = {"choices": [{"message": {"role": "assistant", "content": "local reply: " + prompt}}]}
        raw = json.dumps(reply).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def log_message(self, *args):
        pass


HTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
PY
CAPTURE_LOG="$TMP/capture-headers.jsonl"
PORT2="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')"
python3 "$TMP/capture-ai.py" "$PORT2" "$CAPTURE_LOG" > "$TMP/capture.log" 2>&1 &
CAP_PID=$!
python3 - "$PORT2" <<'PY' || fail "capture AI server did not start"
import socket, sys, time
port = int(sys.argv[1])
for _ in range(100):
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=0.2):
            raise SystemExit(0)
    except OSError:
        time.sleep(0.05)
raise SystemExit(1)
PY
cat > "$TMP/local-groq-slots.json" <<JSON
{
  "schema": "overpulse-ai-slots-v2",
  "endpoint": "http://127.0.0.1:$PORT2/v1",
  "active_slot": "rotated_local",
  "failover_chain": ["rotated_local"],
  "slots": {
    "rotated_local": {"provider": "groq", "endpoint": "http://127.0.0.1:$PORT2/v1", "model": "mock", "env_key": "GROQ_API_KEY"}
  }
}
JSON
cat > "$TMP/local-gemini-slots.json" <<JSON
{
  "schema": "overpulse-ai-slots-v2",
  "endpoint": "http://127.0.0.1:$PORT2/v1beta",
  "active_slot": "gemini_local",
  "failover_chain": ["gemini_local"],
  "slots": {
    "gemini_local": {"provider": "gemini", "endpoint": "http://127.0.0.1:$PORT2/v1beta", "model": "gemini-2.5-flash", "env_key": "GEMINI_API_KEY"}
  }
}
JSON
printf 'GROQ_API_KEY="unit-test-key"\nGEMINI_API_KEY="unit-test-key"\n' > "$TMP/local-keys.env"
HOME="$HOME_DIR" OVERPULSE_SLOTS_FILE="$TMP/local-groq-slots.json" \
  OVERPULSE_CLOUD_KEYS="$TMP/local-keys.env" "$ROUTE" ask loopback \
  > "$TMP/route-local-groq.out" 2> "$TMP/route-local-groq.err" \
  || fail "ai-route local groq-style ask failed: $(cat "$TMP/route-local-groq.out" "$TMP/route-local-groq.err")"
HOME="$HOME_DIR" OVERPULSE_SLOTS_FILE="$TMP/local-gemini-slots.json" \
  OVERPULSE_CLOUD_KEYS="$TMP/local-keys.env" "$ROUTE" ask loopback \
  > "$TMP/route-local-gemini.out" 2> "$TMP/route-local-gemini.err" \
  || fail "ai-route local gemini ask failed: $(cat "$TMP/route-local-gemini.out" "$TMP/route-local-gemini.err")"
kill "$CAP_PID" 2>/dev/null || true
wait "$CAP_PID" 2>/dev/null || true
grep -qF 'local reply: loopback' "$TMP/route-local-groq.out" \
  || fail "ai-route local groq-style response missing"
grep -qF 'local gemini reply' "$TMP/route-local-gemini.out" \
  || fail "ai-route local gemini response missing"
python3 - "$CAPTURE_LOG" <<'PY' || fail "ai-route sent a cloud API key to a local endpoint"
import json, sys
lines = [json.loads(line) for line in open(sys.argv[1], encoding="utf-8") if line.strip()]
assert len(lines) == 2, lines
for item in lines:
    headers = item["headers"]
    assert "authorization" not in headers, (item["path"], headers)
    assert "x-goog-api-key" not in headers, (item["path"], headers)
PY
ok "AI failover router never sends cloud API keys to local endpoints"

# XML files parse.
python3 - "$MANIFEST" "$PKG/res/values/styles.xml" "$PKG/res/xml/network_security_config.xml" \
  "$COMMON/permissions/privapp-permissions-overpulse-holo.xml" \
  "$COMMON/overlay/frameworks/base/packages/SettingsProvider/res/values/defaults.xml" <<'PY'
import sys
import xml.etree.ElementTree as ET
for path in sys.argv[1:]:
    ET.parse(path)
PY
ok "generated XML files are well formed"

# Auto-probe simulation: flagship, mid-range, and no-binary tiers.
STUB="$TMP/stub"
mkdir -p "$STUB"
cat > "$STUB/getprop" <<'EOF'
#!/bin/sh
case "${1:-}" in
  ro.board.platform) echo "kalama" ;;
  ro.hardware) echo "qcom" ;;
  *) echo "" ;;
esac
EOF
cat > "$STUB/nproc" <<'EOF'
#!/bin/sh
echo 8
EOF
cat > "$STUB/llama-server" <<'EOF'
#!/bin/sh
echo "--flash-attn --cache-type-k --cache-type-v -ngl"
EOF
chmod +x "$STUB/getprop" "$STUB/nproc" "$STUB/llama-server"
printf 'MemTotal:       12000000 kB\nMemAvailable:    8000000 kB\n' > "$TMP/mem-hi"
printf 'MemTotal:        6000000 kB\nMemAvailable:    4000000 kB\n' > "$TMP/mem-mid"
printf 'MemTotal:        3000000 kB\nMemAvailable:    2000000 kB\n' > "$TMP/mem-lo"

run_probe() {
  local cfg="$1" state="$2" mem="$3" vulkan="$4" path="$5"
  shift 5
  env PATH="$path" OVERPULSE_CFG_DIR="$cfg" OVERPULSE_STATE_DIR="$state" \
    OVERPULSE_MEMINFO="$mem" OVERPULSE_VULKAN="$vulkan" OVERPULSE_AUTOPROBE_START_HUB=0 \
    "$@" sh "$HOME_DIR/bin/overpulse-ai-autoprobe" > "$TMP/probe.out" 2> "$TMP/probe.err"
  [ ! -s "$TMP/probe.err" ] || fail "autoprobe wrote to stderr: $(cat "$TMP/probe.err")"
}

run_probe "$TMP/cfg-flagship" "$TMP/state-flagship" "$TMP/mem-hi" 1 "$STUB:$PATH"
python3 - "$TMP/cfg-flagship/hw-tier.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["soc"] == "kalama", d
assert d["tier"] == "FLAGSHIP-GPU-TURBO", d
assert d["perf_threads"] == 6, d
assert d["free_ram_mb"] == 7812, d
assert d["has_vulkan"] == 1, d
assert d["enable_heavy_blur"] is True, d
PY
grep -qF 'LLAMA_EXTRA_FLAGS="--flash-attn on --cache-type-k q8_0 --cache-type-v q8_0 --cont-batching --mlock --no-mmap -ngl 99 -t 6"' \
  "$TMP/cfg-flagship/llama-fast-flags.env" || fail "flagship flags wrong"
grep -qF 'Tier: FLAGSHIP-GPU-TURBO' "$TMP/probe.out" || fail "flagship probe output wrong"

run_probe "$TMP/cfg-mid" "$TMP/state-mid" "$TMP/mem-mid" 0 "$STUB:$PATH"
python3 - "$TMP/cfg-mid/hw-tier.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["tier"] == "MIDRANGE-CPU-OPTIMIZED", d
assert d["has_vulkan"] == 0, d
assert d["enable_heavy_blur"] is True, d
PY
grep -qF 'LLAMA_EXTRA_FLAGS="--cache-type-k q8_0 --cache-type-v q8_0 --cont-batching -ngl 0 -t 6"' \
  "$TMP/cfg-mid/llama-fast-flags.env" || fail "midrange flags wrong"

NOLLAMA="$TMP/nollama"
mkdir -p "$NOLLAMA"
cp "$STUB/getprop" "$STUB/nproc" "$NOLLAMA/"
run_probe "$TMP/cfg-none" "$TMP/state-none" "$TMP/mem-lo" 0 "$NOLLAMA:/usr/bin:/bin"
python3 - "$TMP/cfg-none/hw-tier.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["tier"] == "NO-BINARY-DEFAULT", d
assert d["enable_heavy_blur"] is False, d
PY
grep -qF 'LLAMA_EXTRA_FLAGS=""' "$TMP/cfg-none/llama-fast-flags.env" || fail "no-binary flags wrong"
ok "universal auto-probe selects flagship, mid-range, and safe fallback tiers"

# Play certification audit and key isolation.
CERT="$HOME_DIR/bin/overpulse-play-certify"
[ "$(stat -c %a "$HOME_DIR/.config/overpulse/release-keys")" = "700" ] \
  || fail "release-keys dir is not mode 700"
HOME="$HOME_DIR" "$CERT" audit "$AOSP_ROOT" > "$TMP/cert.out" 2> "$TMP/cert.err" \
  || fail "play certify audit failed: $(cat "$TMP/cert.out" "$TMP/cert.err")"
grep -qF 'PASS  key-leak' "$TMP/cert.out" || fail "play certify did not pass key-leak check"
if grep -qF 'NEEDS-FIX' "$TMP/cert.out"; then
  fail "clean audit reported NEEDS-FIX"
fi
PUBLIC_ENV_TREE="$TMP/public-env-tree"
mkdir -p "$PUBLIC_ENV_TREE/config/overpulse"
printf 'OVERPULSE_AGENT_PROP_API_KEY=persist.overpulse.nvidia_api_key\n' > "$PUBLIC_ENV_TREE/config/overpulse/agent-settings.env"
printf 'LLAMA_EXTRA_FLAGS=""\n' > "$PUBLIC_ENV_TREE/config/overpulse/llama-fast-flags.env"
if HOME="$HOME_DIR" "$CERT" audit "$PUBLIC_ENV_TREE" > "$TMP/public-env.out" 2>&1 \
  && grep -qF 'PASS  key-leak' "$TMP/public-env.out"; then
  ok "Play certification allows public runtime .env config files"
else
  fail "Play certification flagged public runtime .env config files: $(cat "$TMP/public-env.out" 2>/dev/null)"
fi
HOME="$HOME_DIR" "$CERT" json > "$TMP/cert.json" 2> "$TMP/cert.json.err" \
  || fail "play certify json failed: $(cat "$TMP/cert.json.err")"
python3 - "$TMP/cert.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["ok"] is True, d
assert d["schema"] == "overpulse-play-audit-v1", d
assert d["key_dir_mode"] == "0o700", d
PY
printf 'fake\n' > "$TMP/leak.jks"
if HOME="$HOME_DIR" "$CERT" audit "$TMP" > "$TMP/leak.out" 2>&1; then
  fail "play certify audit accepted a key file inside the tree"
fi
grep -qF 'key-leak' "$TMP/leak.out" || fail "play certify audit did not report the key leak"
rm -f "$TMP/leak.jks"
ok "Play certification audit passes clean trees and rejects leaked key files"

# Play certify scans nested build/dist trees and .pem/.key/.env files.
LEAK_TREE="$TMP/play-leak-tree"
mkdir -p "$LEAK_TREE/app/build/generated/signing" "$LEAK_TREE/app/dist/release" "$LEAK_TREE/deploy/config"
printf 'fake\n' > "$LEAK_TREE/app/build/generated/signing/upload.pem"
printf 'fake\n' > "$LEAK_TREE/app/build/.env"
printf 'fake\n' > "$LEAK_TREE/app/dist/release/android.key"
printf 'STORE_PASSWORD=fake\n' > "$LEAK_TREE/deploy/config/prod.env"
if HOME="$HOME_DIR" "$CERT" audit "$LEAK_TREE" > "$TMP/leak-tree.out" 2>&1; then
  fail "play certify audit accepted nested build/dist key files"
fi
for leaked in app/build/generated/signing/upload.pem app/build/.env \
  app/dist/release/android.key deploy/config/prod.env; do
  grep -qF "$leaked" "$TMP/leak-tree.out" \
    || fail "play certify audit missed nested key file: $leaked"
done
ok "Play certification scans nested build/dist trees and .pem/.key/.env files"

# Play certify default scan root excludes the private key folder.
DEFAULT_ROOT="$TMP/play-default-root"
DEFAULT_KEYS="$DEFAULT_ROOT/.config/overpulse/release-keys"
mkdir -p "$DEFAULT_ROOT"
HOME="$HOME_DIR" OVERPULSE_RELEASE_KEYS_DIR="$DEFAULT_KEYS" "$CERT" keys-dir > /dev/null
printf 'fake\n' > "$DEFAULT_KEYS/upload.p12"
chmod 600 "$DEFAULT_KEYS/upload.p12"
if ( cd "$DEFAULT_ROOT" && HOME="$HOME_DIR" OVERPULSE_RELEASE_KEYS_DIR="$DEFAULT_KEYS" "$CERT" audit ) \
  > "$TMP/cert-default.out" 2>&1 \
  && grep -qF 'PASS  key-isolation' "$TMP/cert-default.out" \
  && grep -qF 'PASS  key-leak' "$TMP/cert-default.out" \
  && ( cd "$DEFAULT_ROOT" && HOME="$HOME_DIR" OVERPULSE_RELEASE_KEYS_DIR="$DEFAULT_KEYS" "$CERT" json ) \
  > "$TMP/cert-default.json" 2>&1 \
  && python3 - "$TMP/cert-default.json" "$DEFAULT_KEYS" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["ok"] is True, d
assert d["leaks"] == [], d["leaks"]
assert d["excluded"] == [sys.argv[2]], d
try:
    chosen = [c for c in d["checks"] if c["name"] == "key-isolation"][0]
    assert chosen["level"] == "PASS" and "excluded" in chosen["detail"], chosen
except IndexError:
    raise AssertionError("missing key-isolation check")
PY
then
  ok "Play certification default scan root excludes the private key folder"
else
  fail "play certify default root did not exclude the private key folder: $(cat "$TMP/cert-default.out" 2>/dev/null)"
fi

# Play certify default scan from HOME excludes the managed config folder and cloud keys.
if ( cd "$HOME_DIR" && HOME="$HOME_DIR" "$CERT" audit ) > "$TMP/cert-home.out" 2>&1 \
  && grep -qF 'PASS  key-isolation' "$TMP/cert-home.out" \
  && grep -qF 'PASS  key-leak' "$TMP/cert-home.out" \
  && ( cd "$HOME_DIR" && HOME="$HOME_DIR" "$CERT" json ) > "$TMP/cert-home.json" 2>&1 \
  && python3 - "$TMP/cert-home.json" "$HOME_DIR/.config/overpulse" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["ok"] is True, d
assert d["leaks"] == [], d["leaks"]
assert sys.argv[2] in d["excluded"], d["excluded"]
PY
then
  ok "Play certification default scan from HOME excludes managed config and cloud keys"
else
  fail "play certify default scan from HOME failed: $(cat "$TMP/cert-home.out" 2>/dev/null)"
fi

# Master hook and idempotency.
has "$MASTER" "overpulse_unified.mk"
has "$MASTER" "OVERPULSE_UNIFIED_MASTER=1"
hook_count="$(grep -cF 'Auto-injected by overpulse-unified-master-upgrade.sh' "$MASTER" || true)"
[ "$hook_count" = 1 ] || fail "master script hook was not injected exactly once"
before="$(find "$PKG" "$COMMON" "$HOME_DIR/bin" "$HOME_DIR/.config/overpulse" "$HOME_DIR/.local/share/aicore" "$STAGE" -type f -print0 | sort -z | xargs -0 sha256sum)"
sleep 1
HOME="$HOME_DIR" AOSP_ROOT="$AOSP_ROOT" bash "$UNIFIED" apply > "$TMP/apply2.out" 2> "$TMP/apply2.err" \
  || fail "second generator run failed: $(cat "$TMP/apply2.out" "$TMP/apply2.err")"
[ ! -s "$TMP/apply2.err" ] || fail "second generator run wrote to stderr: $(cat "$TMP/apply2.err")"
after="$(find "$PKG" "$COMMON" "$HOME_DIR/bin" "$HOME_DIR/.config/overpulse" "$HOME_DIR/.local/share/aicore" "$STAGE" -type f -print0 | sort -z | xargs -0 sha256sum)"
[ "$before" = "$after" ] || fail "generator is not idempotent"
hook_count="$(grep -cF 'Auto-injected by overpulse-unified-master-upgrade.sh' "$MASTER" || true)"
has "$CLOUD_KEYS" 'unit-test-placeholder' || fail "second run overwrote existing cloud keys"
[ "$(stat -c %a "$CLOUD_KEYS")" = "600" ] || fail "cloud-keys.env lost mode 600"
[ "$hook_count" = 1 ] || fail "second run duplicated the master script hook"
ok "generator is idempotent and the master hook is injected once"

# Skip-user-space mode for build staging leaves HOME untouched.
SKIP_HOME="$TMP/skip-home"
SKIP_AOSP="$TMP/skip-aosp"
mkdir -p "$SKIP_HOME" "$SKIP_AOSP"
OVERPULSE_SKIP_USER_SPACE=1 HOME="$SKIP_HOME" AOSP_ROOT="$SKIP_AOSP" bash "$UNIFIED" apply \
  > "$TMP/skip.out" 2> "$TMP/skip.err" || fail "skip-user-space run failed: $(cat "$TMP/skip.out" "$TMP/skip.err")"
[ ! -s "$TMP/skip.err" ] || fail "skip-user-space run wrote to stderr: $(cat "$TMP/skip.err")"
[ ! -e "$SKIP_HOME/bin" ] || fail "skip-user-space wrote to HOME/bin"
[ ! -e "$SKIP_HOME/.config/overpulse" ] || fail "skip-user-space wrote config or cloud keys"
[ ! -e "$SKIP_HOME/.local/share/aicore" ] || fail "skip-user-space wrote AI slots"
[ ! -e "$SKIP_HOME/overpulse-os-stage" ] || fail "skip-user-space wrote to overpulse-os-stage"
[ -x "$SKIP_AOSP/device/overpulse/common/bin/overpulse-pc-compat" ] || fail "skip-user-space missed device pc-compat CLI"
[ -x "$SKIP_AOSP/device/overpulse/common/bin/overpulse-ai-route" ] || fail "skip-user-space missed device ai-route CLI"
[ -x "$SKIP_AOSP/device/overpulse/common/bin/overpulse-gaming-hud" ] || fail "skip-user-space missed device gaming hud CLI"
[ -x "$SKIP_AOSP/device/overpulse/common/bin/overpulse-ultron-advisor" ] || fail "skip-user-space missed device ultron advisor CLI"
[ -x "$SKIP_AOSP/device/overpulse/common/bin/overpulse-ultron-ask" ] || fail "skip-user-space missed device ultron ask CLI"
[ -x "$SKIP_AOSP/device/overpulse/common/bin/overpulse-ultron-audit" ] || fail "skip-user-space missed device ultron audit CLI"
[ -x "$SKIP_AOSP/device/overpulse/common/bin/overpulse-optimize" ] || fail "skip-user-space missed device optimizer CLI"
[ -x "$SKIP_AOSP/device/overpulse/common/bin/overpulse-pack-release" ] || fail "skip-user-space missed device release packer CLI"
[ -x "$SKIP_AOSP/device/overpulse/common/bin/overpulse-first-boot" ] || fail "skip-user-space missed device first-boot seeder"
[ -s "$SKIP_AOSP/device/overpulse/common/config/gaming-hud.json" ] || fail "skip-user-space missed device gaming hud config"
[ -s "$SKIP_AOSP/device/overpulse/common/ui/gaming-hud-overlay.html" ] || fail "skip-user-space missed device gaming hud overlay"
[ -s "$SKIP_AOSP/device/overpulse/common/overpulse_unified.mk" ] || fail "skip-user-space missed device outputs"
ok "OVERPULSE_SKIP_USER_SPACE=1 keeps build staging out of HOME"

# Help mode does not write files.
HELP_ROOT="$TMP/help-aosp"
HELP_HOME="$TMP/help-home"
mkdir -p "$HELP_ROOT" "$HELP_HOME"
HOME="$HELP_HOME" AOSP_ROOT="$HELP_ROOT" bash "$UNIFIED" --help > "$TMP/help.out" 2> "$TMP/help.err" \
  || fail "--help failed"
[ ! -s "$TMP/help.err" ] || fail "--help wrote to stderr: $(cat "$TMP/help.err")"
grep -qF 'Usage:' "$TMP/help.out" || fail "--help did not print usage"
[ ! -e "$HELP_ROOT/packages" ] || fail "--help wrote generated files"
[ ! -e "$HELP_HOME/bin" ] || fail "--help wrote user-space files"
ok "--help prints usage without writing files"

echo "result: 22 passed, 0 failed"
