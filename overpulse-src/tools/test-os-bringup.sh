#!/usr/bin/env bash
# Self-test for overpulse-os-bringup.sh: staging, first-boot seeding,
# workload-lock deferral, release packing, and AOSP scaffold files.
# Runs in temporary HOME trees and never writes to the real user profile.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
SCRIPT="$REPO/overpulse-os-bringup.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

pass=0
fail=0
ok() { printf 'ok    %s\n' "$*"; pass=$((pass + 1)); }
bad() { printf 'FAIL  %s\n' "$*" >&2; fail=$((fail + 1)); }

for t in bash python3 grep sha256sum find tar; do
  command -v "$t" >/dev/null 2>&1 || { echo "missing tool: $t" >&2; exit 1; }
done

if [ -x "$SCRIPT" ] && bash -n "$SCRIPT"; then
  ok "bring-up script exists, is executable, and passes bash syntax"
else
  bad "bring-up script missing, not executable, or invalid bash"
fi

# --- Main run with custom stage root, release output, and AOSP stub ----------
H="$TMP/home"
STAGE="$TMP/stage"
AOSP="$TMP/aosp"
OUT="$TMP/releases"
mkdir -p "$H" "$H/bin" "$STAGE/system/bin" "$STAGE/system/etc/overpulse/desktop" "$AOSP/packages/apps"
printf '#!/usr/bin/env bash\necho old-first-boot\n' > "$STAGE/system/bin/overpulse-first-boot"
chmod 0755 "$STAGE/system/bin/overpulse-first-boot"
printf '#!/usr/bin/env bash\necho old-user-optimize\n' > "$H/bin/overpulse-optimize"
chmod 0755 "$H/bin/overpulse-optimize"

if HOME="$H" OVERPULSE_STAGE_ROOT="$STAGE" AOSP_ROOT="$AOSP" \
  OVERPULSE_RELEASE_OUT="$OUT" OVERPULSE_VERSION="1.0" \
  bash "$SCRIPT" > "$TMP/run.out" 2> "$TMP/run.err"; then
  run_ok=1
else
  run_ok=0
fi

if [ "$run_ok" = 1 ] && [ ! -s "$TMP/run.err" ] \
  && grep -qF 'Packed & verified' "$TMP/run.out" \
  && grep -qF '"mode":"phone"' "$TMP/run.out"; then
  ok "bring-up script exits 0 with clean output and packs the release"
else
  bad "bring-up script failed: $(cat "$TMP/run.err" 2>/dev/null)"
fi

# --- Staging: tools, configs, Linux slot, PC compat merge, backup ------------
stage_ok=1
for tool in overpulse-desktop-mode overpulse-ultron-audit overpulse-optimize overpulse-pack-release overpulse-first-boot; do
  [ -x "$STAGE/system/bin/$tool" ] || stage_ok=0
  [ -x "$H/bin/$tool" ] || stage_ok=0
  bash -n "$STAGE/system/bin/$tool" || stage_ok=0
  cmp -s "$STAGE/system/bin/$tool" "$H/bin/$tool" || stage_ok=0
done
for f in desktop-theme.json zorin-layout.json desktop-shell.html; do
  [ -s "$STAGE/system/etc/overpulse/desktop/$f" ] || stage_ok=0
  [ -s "$H/.config/overpulse/$f" ] || stage_ok=0
  cmp -s "$STAGE/system/etc/overpulse/desktop/$f" "$H/.config/overpulse/$f" || stage_ok=0
done
[ -f "$STAGE/system/etc/overpulse/linux/README.slot" ] || stage_ok=0
backup_dir="$(find "$H/.local/state/overpulse/os-backups" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
if [ -z "$backup_dir" ] || ! grep -q 'old-first-boot' "$backup_dir/overpulse-first-boot.bak" 2>/dev/null \
  || ! grep -q 'old-user-optimize' "$backup_dir/overpulse-optimize.bak" 2>/dev/null; then
  stage_ok=0
fi
if ! python3 - "$STAGE/system/etc/overpulse/desktop" "$H/.config/overpulse" <<'PY'
import json, os, sys
from pathlib import Path

stage_desktop, cfg = Path(sys.argv[1]), Path(sys.argv[2])
theme = json.loads((stage_desktop / "desktop-theme.json").read_text(encoding="utf-8"))
assert theme["name"] == "OverPulse Desktop" and theme["preset"] == "pxs-holo-clay", theme
layout = json.loads((stage_desktop / "zorin-layout.json").read_text(encoding="utf-8"))
assert layout["preset_id"] == "zorin-hybrid" and layout["workload_guard"]["respect_active_workload"] is True, layout
shell = (stage_desktop / "desktop-shell.html").read_text(encoding="utf-8")
assert "OVERPULSE DESKTOP" in shell and "127.0.0.1:8081" in shell, shell[:120]
canon, alias = cfg / "pc_compat.json", cfg / "pc-compat.json"
assert canon.exists() and alias.exists(), (canon, alias)
merged = json.loads(canon.read_text(encoding="utf-8"))
assert merged["desktop_mode_switcher"] == "overpulse-desktop-mode", merged
assert merged["linux_stage_dir"] == "/system/etc/overpulse/linux", merged
assert alias.is_symlink() and os.readlink(alias) == "pc_compat.json", os.readlink(alias) if alias.exists() else None
PY
then
  stage_ok=0
fi
if [ "$stage_ok" = 1 ]; then
  ok "staging installs executable tools, desktop theme pack, Linux slot, PC compat merge, and backup"
else
  bad "staging output is incomplete or wrong"
fi

# --- Mode switcher and default status with custom stage root -----------------
status_json="$(HOME="$H" OVERPULSE_STAGE_ROOT="$STAGE" "$H/bin/overpulse-desktop-mode" status)"
if printf '%s' "$status_json" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["mode"] == "phone" and d["workload_lock"] == "no", d
assert d["linux_dir"] == sys.argv[1] + "/system/etc/overpulse/linux", d
' "$STAGE" \
  && HOME="$H" OVERPULSE_STAGE_ROOT="$STAGE" "$H/bin/overpulse-desktop-mode" desktop > "$TMP/desktop.json" \
  && grep -qF '"status":"ok","mode":"desktop"' "$TMP/desktop.json" \
  && [ "$(cat "$H/.local/state/overpulse/desktop-mode.state")" = "desktop" ]; then
  ok "mode switcher reports the custom stage Linux folder and switches to desktop"
else
  bad "mode switcher status or desktop switch is wrong"
fi

# --- Workload-lock deferral: mode switch, optimizer, audit -------------------
mkdir -p "$H/.local/state/aicore"
printf 'pc-game-hub:test:1\n' > "$H/.local/state/aicore/active_workload"
opt_state="$H/.local/state/overpulse/optimizer-state.json"
opt_before="$(sha256sum "$opt_state" | awk '{print $1}')"
cat > "$TMP/linux-runner" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$1" > "$OVERPULSE_LINUX_RUNNER_OUT"
EOF
chmod 0755 "$TMP/linux-runner"

locked_ok=1
HOME="$H" OVERPULSE_STAGE_ROOT="$STAGE" OVERPULSE_LINUX_RUNNER="$TMP/linux-runner" \
  OVERPULSE_LINUX_RUNNER_OUT="$TMP/runner.out" \
  "$H/bin/overpulse-desktop-mode" linux > "$TMP/locked-mode.json" || locked_ok=0
grep -qF '"status":"deferred","reason":"active_workload_lock"' "$TMP/locked-mode.json" || locked_ok=0
[ ! -e "$TMP/runner.out" ] || locked_ok=0
[ "$(cat "$H/.local/state/overpulse/desktop-mode.state")" = "desktop" ] || locked_ok=0

opt_out="$(HOME="$H" OVERPULSE_STAGE_ROOT="$STAGE" "$H/bin/overpulse-optimize")" || locked_ok=0
[ "$opt_out" = '{"status":"deferred","reason":"active_workload_lock"}' ] || locked_ok=0
[ "$(sha256sum "$opt_state" | awk '{print $1}')" = "$opt_before" ] || locked_ok=0

HOME="$H" OVERPULSE_STAGE_ROOT="$STAGE" "$H/bin/overpulse-ultron-audit" > "$TMP/audit-locked.json" || locked_ok=0
if python3 - "$TMP/audit-locked.json" "$STAGE" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["workload_lock_active"] is True, d
assert d["stage_root"] == sys.argv[2], d
assert "ultron_reachable" in d and "slots_json_present" in d, d
for name, info in d["tools"].items():
    assert info["in_stage"] and info["executable"] and info["in_bin"], (name, info)
PY
then
  :
else
  locked_ok=0
fi
if [ "$locked_ok" = 1 ]; then
  ok "workload lock defers Linux mode and optimizer, keeps state, and audit reports the lock"
else
  bad "workload-lock deferral failed"
fi

# --- Unlock: Linux runner, optimizer, and audit clear ------------------------
rm -f "$H/.local/state/aicore/active_workload"
unlocked_ok=1
HOME="$H" OVERPULSE_STAGE_ROOT="$STAGE" OVERPULSE_LINUX_RUNNER="$TMP/linux-runner" \
  OVERPULSE_LINUX_RUNNER_OUT="$TMP/runner.out" \
  "$H/bin/overpulse-desktop-mode" linux > "$TMP/unlocked-mode.json" || unlocked_ok=0
grep -qF '"status":"ok","mode":"linux"' "$TMP/unlocked-mode.json" || unlocked_ok=0
grep -qxF "$STAGE/system/etc/overpulse/linux" "$TMP/runner.out" 2>/dev/null || unlocked_ok=0
[ "$(cat "$H/.local/state/overpulse/desktop-mode.state")" = "linux" ] || unlocked_ok=0
HOME="$H" OVERPULSE_STAGE_ROOT="$STAGE" "$H/bin/overpulse-optimize" > "$TMP/opt-unlocked.json" || unlocked_ok=0
python3 - "$TMP/opt-unlocked.json" <<'PY' || unlocked_ok=0
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["status"] in ("optimized", "noop_optimal"), d
assert isinstance(d["actions"], list) and "digest" in d, d
PY
HOME="$H" OVERPULSE_STAGE_ROOT="$STAGE" "$H/bin/overpulse-ultron-audit" > "$TMP/audit-unlocked.json" || unlocked_ok=0
python3 - "$TMP/audit-unlocked.json" <<'PY' || unlocked_ok=0
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["workload_lock_active"] is False, d
PY
if [ "$unlocked_ok" = 1 ]; then
  ok "after the lock clears, Linux mode runs the runner, optimizer runs, and audit reports clear"
else
  bad "unlocked mode, optimizer, or audit path failed"
fi

# --- Release packing: archive, checksum, stage manifest, broken-script refusal
archive="$(find "$OUT" -maxdepth 1 -type f -name 'overpulse-os-1.0-*.tar.gz' | head -n 1)"
pack_ok=1
[ -n "$archive" ] && [ -s "${archive}.sha256" ] || pack_ok=0
if [ -n "$archive" ]; then
  sha256sum -c "${archive}.sha256" >/dev/null 2>&1 || pack_ok=0
  tar -tzf "$archive" | grep -q '/system/bin/overpulse-desktop-mode' || pack_ok=0
  tar -tzf "$archive" | grep -q '/system/etc/overpulse/desktop/desktop-shell.html' || pack_ok=0
fi
(cd "$STAGE" && sha256sum -c SHA256SUMS --quiet) || pack_ok=0
BAD_STAGE="$TMP/bad-stage"
mkdir -p "$BAD_STAGE/system/bin"
printf '#!/usr/bin/env bash\nif then\n' > "$BAD_STAGE/system/bin/overpulse-broken"
chmod 0755 "$BAD_STAGE/system/bin/overpulse-broken"
if OVERPULSE_STAGE_ROOT="$BAD_STAGE" OVERPULSE_RELEASE_OUT="$TMP/bad-out" \
  "$STAGE/system/bin/overpulse-pack-release" 1.0 >/dev/null 2>&1; then
  pack_ok=0
fi
if [ -d "$TMP/bad-out" ] && find "$TMP/bad-out" -name 'overpulse-os-1.0-*.tar.gz' | grep -q .; then
  pack_ok=0
fi
if [ "$pack_ok" = 1 ]; then
  ok "release packer verifies SHA256SUMS, writes the archive/checksum, and rejects broken scripts"
else
  bad "release packing checks failed"
fi

# --- First-boot seeding: stage fallback and preserved user edits -------------
FB_HOME="$TMP/first-boot-home"
mkdir -p "$FB_HOME"
fb_ok=1
if HOME="$FB_HOME" OVERPULSE_STAGE_ROOT="$STAGE" \
  "$STAGE/system/bin/overpulse-first-boot" >/dev/null 2>&1; then
  for f in desktop-theme.json zorin-layout.json desktop-shell.html; do
    cmp -s "$STAGE/system/etc/overpulse/desktop/$f" "$FB_HOME/.config/overpulse/$f" || fb_ok=0
  done
  for b in overpulse-desktop-mode overpulse-ultron-audit overpulse-optimize overpulse-pack-release; do
    [ -x "$FB_HOME/bin/$b" ] && cmp -s "$STAGE/system/bin/$b" "$FB_HOME/bin/$b" || fb_ok=0
  done
  printf '{"custom":"keep"}\n' > "$FB_HOME/.config/overpulse/desktop-theme.json"
  printf '#!/usr/bin/env bash\necho keep\n' > "$FB_HOME/bin/overpulse-optimize"
  chmod 0755 "$FB_HOME/bin/overpulse-optimize"
  HOME="$FB_HOME" OVERPULSE_STAGE_ROOT="$STAGE" \
    "$STAGE/system/bin/overpulse-first-boot" >/dev/null 2>&1 || fb_ok=0
  grep -qF '"custom":"keep"' "$FB_HOME/.config/overpulse/desktop-theme.json" || fb_ok=0
  grep -qF 'echo keep' "$FB_HOME/bin/overpulse-optimize" || fb_ok=0
else
  fb_ok=0
fi
if [ "$fb_ok" = 1 ]; then
  ok "first-boot seeds configs and tools from the custom stage and keeps existing user edits"
else
  bad "first-boot stage seeding or edit preservation failed"
fi

# --- First-boot explicit system overrides -----------------------------------
OVR_ETC="$TMP/ovr-etc"
OVR_BIN="$TMP/ovr-bin"
FB2="$TMP/first-boot-override"
mkdir -p "$OVR_ETC/desktop" "$OVR_BIN" "$FB2"
printf '{"override":"yes"}\n' > "$OVR_ETC/desktop/desktop-theme.json"
printf '#!/usr/bin/env bash\necho override\n' > "$OVR_BIN/overpulse-optimize"
chmod 0755 "$OVR_BIN/overpulse-optimize"
if HOME="$FB2" OVERPULSE_SYSTEM_ETC="$OVR_ETC" OVERPULSE_SYSTEM_BIN="$OVR_BIN" \
  OVERPULSE_STAGE_ROOT="$TMP/no-such-stage" \
  "$STAGE/system/bin/overpulse-first-boot" >/dev/null 2>&1 \
  && grep -qF '"override":"yes"' "$FB2/.config/overpulse/desktop-theme.json" \
  && grep -qF 'echo override' "$FB2/bin/overpulse-optimize" \
  && [ ! -e "$FB2/.config/overpulse/zorin-layout.json" ]; then
  ok "first-boot honors OVERPULSE_SYSTEM_ETC and OVERPULSE_SYSTEM_BIN overrides"
else
  bad "first-boot system override checks failed"
fi

# --- Release packing with a Linux image name containing spaces ---------------
SPACE_HOME="$TMP/space-home"
SPACE_STAGE="$TMP/space-stage"
SPACE_OUT="$TMP/space-out"
mkdir -p "$SPACE_HOME"
printf 'fake-rootfs\n' > "$TMP/my linux.img"
if HOME="$SPACE_HOME" OVERPULSE_STAGE_ROOT="$SPACE_STAGE" OVERPULSE_RELEASE_OUT="$SPACE_OUT" \
  OVERPULSE_LINUX_IMAGE="$TMP/my linux.img" bash "$SCRIPT" > "$TMP/space.out" 2> "$TMP/space.err" \
  && [ -f "$SPACE_STAGE/system/etc/overpulse/linux/my linux.img" ] \
  && grep -qF 'Packed & verified' "$TMP/space.out" \
  && (cd "$SPACE_STAGE" && sha256sum -c SHA256SUMS --quiet); then
  ok "bring-up script packs a Linux image whose file name contains spaces"
else
  bad "spaced Linux image name broke bring-up: $(cat "$TMP/space.err" 2>/dev/null)"
fi

# --- Corrupt pc_compat.json recovery ----------------------------------------
CORRUPT_HOME="$TMP/corrupt-home"
CORRUPT_CFG="$CORRUPT_HOME/.config/overpulse"
mkdir -p "$CORRUPT_CFG"
printf '{bad json\n' > "$CORRUPT_CFG/pc_compat.json"
if HOME="$CORRUPT_HOME" OVERPULSE_STAGE_ROOT="$TMP/corrupt-stage" \
  OVERPULSE_RELEASE_OUT="$TMP/corrupt-out" bash "$SCRIPT" > "$TMP/corrupt.out" 2> "$TMP/corrupt.err" \
  && grep -rqF '{bad json' "$CORRUPT_HOME/.local/state/overpulse/os-backups" \
  && python3 - "$CORRUPT_CFG/pc_compat.json" "$CORRUPT_CFG/pc-compat.json" <<'PY'
import json, os, sys
from pathlib import Path
canon, alias = Path(sys.argv[1]), Path(sys.argv[2])
merged = json.loads(canon.read_text(encoding="utf-8"))
assert merged["desktop_mode_switcher"] == "overpulse-desktop-mode", merged
assert merged["linux_stage_dir"] == "/system/etc/overpulse/linux", merged
assert alias.is_symlink() and os.readlink(alias) == "pc_compat.json"
PY
then
  ok "bring-up recovers from a corrupt pc_compat.json, merges defaults, and keeps a backup"
else
  bad "bring-up failed on corrupt pc_compat.json: $(cat "$TMP/corrupt.err" 2>/dev/null)"
fi

# --- Optional AOSP scaffold files -------------------------------------------
APP="$AOSP/packages/apps/OverPulseDesktop"
aosp_ok=1
for f in Android.bp AndroidManifest.xml \
  src/com/overpulse/desktop/ui/OverPulseDesktopActivity.kt res/values/strings.xml; do
  [ -s "$APP/$f" ] || aosp_ok=0
done
if [ "$aosp_ok" = 1 ]; then
  grep -qF 'name: "OverPulseDesktop"' "$APP/Android.bp" || aosp_ok=0
  grep -qF 'srcs: ["src/**/*.kt"]' "$APP/Android.bp" || aosp_ok=0
  grep -qF 'package="com.overpulse.desktop"' "$APP/AndroidManifest.xml" || aosp_ok=0
  grep -qF 'android:label="@string/app_name"' "$APP/AndroidManifest.xml" || aosp_ok=0
  grep -qF 'android.intent.category.HOME' "$APP/AndroidManifest.xml" || aosp_ok=0
  grep -qF '.ui.OverPulseDesktopActivity' "$APP/AndroidManifest.xml" || aosp_ok=0
  grep -qF 'package com.overpulse.desktop.ui' "$APP/src/com/overpulse/desktop/ui/OverPulseDesktopActivity.kt" || aosp_ok=0
  grep -qF 'class OverPulseDesktopActivity : Activity()' "$APP/src/com/overpulse/desktop/ui/OverPulseDesktopActivity.kt" || aosp_ok=0
  grep -qF 'file:///system/etc/overpulse/desktop/desktop-shell.html' "$APP/src/com/overpulse/desktop/ui/OverPulseDesktopActivity.kt" || aosp_ok=0
  grep -qF 'name="app_name"' "$APP/res/values/strings.xml" || aosp_ok=0
  grep -qF 'OverPulse Desktop Mode' "$APP/res/values/strings.xml" || aosp_ok=0
fi
if [ "$aosp_ok" = 1 ]; then
  ok "AOSP scaffold contains Android.bp, manifest, WebView activity, and strings"
else
  bad "AOSP scaffold files are missing or wrong"
fi

printf 'result: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
