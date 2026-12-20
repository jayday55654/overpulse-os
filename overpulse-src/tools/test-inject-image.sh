#!/usr/bin/env bash
# Test tools/inject-image.sh on tiny ext4 images (Linux systemd, Linux sysv, Android).
# Needs only e2fsprogs and util-linux; no root and no loop mount.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
ok() { printf 'ok    %s\n' "$*"; }
for t in mkfs.ext4 debugfs truncate; do
  command -v "$t" >/dev/null 2>&1 || fail "missing tool: $t"
done

new_img() {
  truncate -s 16M "$1"
  mkfs.ext4 -q -F "$1"
}

img_mkdirs() {
  local img="$1" path="$2" cur="" part
  local IFS=/
  for part in ${path#/}; do
    cur="$cur/$part"
    if ! debugfs -R "stat $cur" "$img" 2>/dev/null | grep -q '^Inode:'; then
      debugfs -w -R "mkdir $cur" "$img" >/dev/null 2>&1 || fail "mkdir $cur"
    fi
  done
}

img_write() {
  local img="$1" dest="$2" text="$3" src="$TMP/payload-src"
  printf '%s\n' "$text" > "$src"
  debugfs -w -R "write $src $dest" "$img" >/dev/null 2>&1 || fail "write $dest"
}

img_write_exec() {
  local img="$1" dest="$2"
  img_write "$img" "$dest" "#!/bin/sh
exit 0"
  debugfs -w -R "sif $dest mode 0100755" "$img" >/dev/null 2>&1 || fail "chmod $dest"
}

img_has() {
  debugfs -R "stat $2" "$1" 2>/dev/null | grep -q '^Inode:'
}

img_has_mode() {
  debugfs -R "stat $2" "$1" 2>/dev/null | grep -q 'Mode: *'"$3"
}

img_cat() {
  debugfs -R "cat $2" "$1" 2>/dev/null
}

expect_has() {
  img_has "$1" "$2" || fail "$2 missing in $(basename "$1")"
}
expect_mode() {
  img_has_mode "$1" "$2" "$3" || fail "$2 mode $3 wrong in $(basename "$1")"
}
expect_selinux() {
  debugfs -R "ea_list $2" "$1" 2>/dev/null | grep -q 'security.selinux.*system_file' \
    || fail "$2 lost its SELinux system_file label in $(basename "$1")"
}

# Add fake bash + tmux so the preflight check passes on test images.
add_deps() {
  local img="$1"
  img_mkdirs "$img" /bin
  img_mkdirs "$img" /usr/bin
  img_write_exec "$img" /bin/bash
  img_write_exec "$img" /usr/bin/tmux
}

# --- Test 1: Linux rootfs with systemd -------------------------------
IMG="$TMP/linux-systemd.img"
new_img "$IMG"
add_deps "$IMG"
img_mkdirs "$IMG" /etc/systemd/system/multi-user.target.wants
img_mkdirs "$IMG" /etc/profile.d
img_write "$IMG" /etc/os-release "NAME=TinyLinux\nID=tiny"
bash "$HERE/inject-image.sh" "$IMG" >/dev/null
for f in boot-hook.sh start.sh bgworker.sh overpulse-autocheck.sh overpulse-startup.sh setup.sh install.sh uninstall.sh aicore-android.sh aicore-pc.sh README.md PROBLEMS-AND-FIXES.md SHA256SUMS; do
  expect_has "$IMG" "/opt/overpulse-os/$f"
done
expect_has "$IMG" /opt/overpulse-os/android-worker.sh
expect_has "$IMG" /opt/overpulse-os/hub-ui/server.py
expect_has "$IMG" /opt/overpulse-os/hub-ui/index.html
expect_has "$IMG" /opt/overpulse-os/hub-ui/mood_state.py
expect_has "$IMG" /opt/overpulse-os/overpulse-all-in.sh
expect_has "$IMG" /opt/overpulse-os/overpulse-hub-scan
expect_has "$IMG" /opt/overpulse-os/overpulse-supervisor
expect_has "$IMG" /opt/overpulse-os/overpulse-pc-launch
expect_has "$IMG" /opt/overpulse-os/overpulse-upgrade-manager
expect_has "$IMG" /opt/overpulse-os/overpulse-os-patch
expect_has "$IMG" /opt/overpulse-os/overpulse-os-package
expect_has "$IMG" /opt/overpulse-os/overpulse-dev-profile
expect_has "$IMG" /opt/overpulse-os/overpulse-dev-doctor
expect_has "$IMG" /opt/overpulse-os/overpulse-super-optimize
expect_has "$IMG" /opt/overpulse-os/overpulse-layout-patch
expect_has "$IMG" /opt/overpulse-os/overpulse-hub-tune
expect_has "$IMG" /opt/overpulse-os/overpulse-su-gate
expect_has "$IMG" /opt/overpulse-os/overpulse-map-helper
expect_has "$IMG" /opt/overpulse-os/overpulse-camera-helper
expect_has "$IMG" /opt/overpulse-os/overpulse-device-care
expect_has "$IMG" /opt/overpulse-os/overpulse-opencode
expect_has "$IMG" /opt/overpulse-os/overpulse-bg-ai
expect_has "$IMG" /opt/overpulse-os/overpulse-ai-fast
expect_has "$IMG" /opt/overpulse-os/overpulse-ai-slot
expect_has "$IMG" /opt/overpulse-os/overpulse-mood-drawer
expect_has "$IMG" /opt/overpulse-os/overpulse-nav-circle
expect_has "$IMG" /opt/overpulse-os/overpulse-ultron
expect_has "$IMG" /opt/overpulse-os/overpulse-profile-pack
expect_has "$IMG" /opt/overpulse-os/overpulse-game-handoff
expect_has "$IMG" /opt/overpulse-os/overpulse-snapshot
expect_has "$IMG" /opt/overpulse-os/overpulse-self-heal
expect_has "$IMG" /opt/overpulse-os/overpulse-bench-loop
expect_has "$IMG" /opt/overpulse-os/overpulse-recipe
expect_has "$IMG" /opt/overpulse-os/overpulse-plugin
expect_has "$IMG" /opt/overpulse-os/overpulse-sandbox
expect_has "$IMG" /opt/overpulse-os/config/overpulse/stack-versions.json
expect_has "$IMG" /opt/overpulse-os/config/overpulse/obtainium-apps.json
expect_has "$IMG" /opt/overpulse-os/config/overpulse/privacy-net.conf
expect_has "$IMG" /opt/overpulse-os/config/overpulse/gaming-profiles.json
expect_has "$IMG" /opt/overpulse-os/config/overpulse/layout-modes.json
expect_has "$IMG" /opt/overpulse-os/config/overpulse/keymap-cpugpu-hub.json
expect_has "$IMG" /opt/overpulse-os/config/overpulse/device-care.json
expect_has "$IMG" /opt/overpulse-os/config/overpulse/maps-sources.json
expect_has "$IMG" /opt/overpulse-os/config/overpulse/camera-ai.json
expect_has "$IMG" /opt/overpulse-os/config/overpulse/os_modes.json
expect_has "$IMG" /opt/overpulse-os/config/overpulse/modes.json
expect_has "$IMG" /opt/overpulse-os/config/overpulse/opencode/opencode.json
expect_has "$IMG" /opt/overpulse-os/config/overpulse/background-ai-roles.json
expect_has "$IMG" /opt/overpulse-os/config/overpulse/first-boot.json
expect_has "$IMG" /opt/overpulse-os/config/overpulse/ai-slots.json
expect_has "$IMG" /opt/overpulse-os/config/overpulse/lockscreen-assistant.json
expect_has "$IMG" /opt/overpulse-os/config/overpulse/mood-lockscreen.json
expect_has "$IMG" /opt/overpulse-os/config/overpulse/nav-circle.json
expect_has "$IMG" /opt/overpulse-os/config/overpulse/command-center.json
expect_has "$IMG" /opt/overpulse-os/config/overpulse/stack-versions-2026.json
expect_has "$IMG" /opt/overpulse-os/config/overpulse/llama-fast-flags.env
expect_has "$IMG" /opt/overpulse-os/overpulse-auto-repair.sh
expect_has "$IMG" /opt/overpulse-os/apply-overpulse-tier.sh
expect_mode "$IMG" /opt/overpulse-os/apply-overpulse-tier.sh 0755
expect_mode "$IMG" /opt/overpulse-os/boot-hook.sh 0755
expect_mode "$IMG" /opt/overpulse-os/start.sh 0755
expect_mode "$IMG" /opt/overpulse-os/setup.sh 0755
img_cat "$IMG" /opt/overpulse-os/setup.sh | grep -q 'Overpulse OS v2.5' || fail "injected setup.sh is not v2.5"
img_has "$IMG" /etc/systemd/system/overpulse.service || fail "systemd unit missing"
img_cat "$IMG" /etc/systemd/system/overpulse.service | grep -q '^ExecStart=/opt/overpulse-os/boot-hook.sh$' || fail "systemd ExecStart wrong"
expect_has "$IMG" /etc/systemd/system/multi-user.target.wants/overpulse.service
expect_has "$IMG" /etc/profile.d/overpulse.sh
ok "linux systemd: files, unit, enable symlink, profile.d"

# --- Test 2: Linux rootfs with SysV/OpenRC init ----------------------
IMG2="$TMP/linux-sysv.img"
new_img "$IMG2"
add_deps "$IMG2"
img_mkdirs "$IMG2" /etc/init.d
img_mkdirs "$IMG2" /etc/rc2.d
img_mkdirs "$IMG2" /etc/rc3.d
img_mkdirs "$IMG2" /etc/rc4.d
img_mkdirs "$IMG2" /etc/rc5.d
img_mkdirs "$IMG2" /etc/profile.d
img_write "$IMG2" /etc/os-release "NAME=TinyLinux\nID=tiny"
bash "$HERE/inject-image.sh" "$IMG2" >/dev/null
expect_has "$IMG2" /opt/overpulse-os/boot-hook.sh
expect_has "$IMG2" /etc/init.d/overpulse
expect_mode "$IMG2" /etc/init.d/overpulse 0755
img_cat "$IMG2" /etc/init.d/overpulse | grep -q 'exec /opt/overpulse-os/boot-hook.sh' || fail "init.d exec wrong"
expect_has "$IMG2" /etc/rc2.d/S99overpulse
expect_has "$IMG2" /etc/profile.d/overpulse.sh
ok "linux sysv: init.d script, rc symlinks, profile.d"

# --- Test 3: Android system.img layout -------------------------------
IMG3="$TMP/android-system.img"
new_img "$IMG3"
add_deps "$IMG3"
img_mkdirs "$IMG3" /etc/init
img_write "$IMG3" /build.prop "ro.build.id=TEST"
bash "$HERE/inject-image.sh" "$IMG3" >/dev/null
expect_has "$IMG3" /opt/overpulse-os/boot-hook.sh
expect_has "$IMG3" /etc/init/overpulse.rc
img_cat "$IMG3" /etc/init/overpulse.rc | grep -q 'service overpulse /system/bin/sh /system/opt/overpulse-os/boot-hook.sh' || fail "Android init service wrong"
img_cat "$IMG3" /etc/init/overpulse.rc | grep -q 'service overpulse-tier /system/bin/sh /system/opt/overpulse-os/overpulse-tier-early.sh' || fail "Android early tier service wrong"
img_cat "$IMG3" /etc/init/overpulse.rc | grep -q 'start overpulse-tier' || fail "Android early tier action missing"
img_cat "$IMG3" /etc/init/overpulse.rc | grep -q '^    seclabel u:r:shell:s0$' || fail "Android init rc missing shell seclabel"
img_cat "$IMG3" /etc/init/overpulse.rc > "$TMP/injected.rc"
bash "$REPO/tools/validate-init-rc.sh" "$TMP/injected.rc" >/dev/null || fail "injected Android init rc failed validation"
expect_selinux "$IMG3" /opt
expect_selinux "$IMG3" /etc/init/overpulse.rc
expect_selinux "$IMG3" /opt/overpulse-os/boot-hook.sh
expect_selinux "$IMG3" /opt/overpulse-os/overpulse-tier-early.sh
expect_has "$IMG3" /opt/overpulse-os/overpulse-tier-early.sh
expect_has "$IMG3" /opt/overpulse-os/overpulse-hub-scan
expect_has "$IMG3" /opt/overpulse-os/overpulse-supervisor
expect_has "$IMG3" /opt/overpulse-os/overpulse-pc-launch
expect_has "$IMG3" /opt/overpulse-os/overpulse-upgrade-manager
expect_has "$IMG3" /opt/overpulse-os/overpulse-os-patch
expect_has "$IMG3" /opt/overpulse-os/overpulse-os-package
expect_has "$IMG3" /opt/overpulse-os/overpulse-dev-profile
expect_has "$IMG3" /opt/overpulse-os/overpulse-dev-doctor
expect_has "$IMG3" /opt/overpulse-os/overpulse-super-optimize
expect_has "$IMG3" /opt/overpulse-os/overpulse-layout-patch
expect_has "$IMG3" /opt/overpulse-os/overpulse-hub-tune
expect_has "$IMG3" /opt/overpulse-os/overpulse-su-gate
expect_has "$IMG3" /opt/overpulse-os/overpulse-map-helper
expect_has "$IMG3" /opt/overpulse-os/overpulse-camera-helper
expect_has "$IMG3" /opt/overpulse-os/overpulse-device-care
expect_has "$IMG3" /opt/overpulse-os/overpulse-opencode
expect_has "$IMG3" /opt/overpulse-os/overpulse-bg-ai
expect_has "$IMG3" /opt/overpulse-os/overpulse-ai-fast
expect_has "$IMG3" /opt/overpulse-os/overpulse-ai-slot
expect_has "$IMG3" /opt/overpulse-os/overpulse-mood-drawer
expect_has "$IMG3" /opt/overpulse-os/overpulse-nav-circle
expect_has "$IMG3" /opt/overpulse-os/overpulse-ultron
expect_has "$IMG3" /opt/overpulse-os/overpulse-profile-pack
expect_has "$IMG3" /opt/overpulse-os/overpulse-game-handoff
expect_has "$IMG3" /opt/overpulse-os/overpulse-snapshot
expect_has "$IMG3" /opt/overpulse-os/overpulse-self-heal
expect_has "$IMG3" /opt/overpulse-os/overpulse-bench-loop
expect_has "$IMG3" /opt/overpulse-os/overpulse-recipe
expect_has "$IMG3" /opt/overpulse-os/overpulse-plugin
expect_has "$IMG3" /opt/overpulse-os/overpulse-sandbox
expect_has "$IMG3" /opt/overpulse-os/config/overpulse/stack-versions.json
expect_has "$IMG3" /opt/overpulse-os/config/overpulse/background-ai-roles.json
expect_has "$IMG3" /opt/overpulse-os/config/overpulse/first-boot.json
expect_has "$IMG3" /opt/overpulse-os/config/overpulse/ai-slots.json
expect_has "$IMG3" /opt/overpulse-os/config/overpulse/lockscreen-assistant.json
expect_has "$IMG3" /opt/overpulse-os/config/overpulse/mood-lockscreen.json
expect_has "$IMG3" /opt/overpulse-os/config/overpulse/nav-circle.json
expect_has "$IMG3" /opt/overpulse-os/config/overpulse/command-center.json
expect_has "$IMG3" /opt/overpulse-os/config/overpulse/stack-versions-2026.json
expect_has "$IMG3" /opt/overpulse-os/config/overpulse/llama-fast-flags.env
ok "android image: init rc registered with /system paths"

# --- Test 4: missing bash/tmux is rejected before injection ----------
IMG4="$TMP/no-deps.img"
new_img "$IMG4"
img_mkdirs "$IMG4" /etc/systemd/system
img_write "$IMG4" /etc/os-release "NAME=TinyLinux\nID=tiny"
if bash "$HERE/inject-image.sh" "$IMG4" > "$TMP/no-deps.out" 2>&1; then
  fail "injection succeeded on an image without bash and tmux"
fi
grep -q 'missing required boot dependencies: bash tmux' "$TMP/no-deps.out" || fail "unclear missing-deps error: $(cat "$TMP/no-deps.out")"
if img_has "$IMG4" /opt/overpulse-os/boot-hook.sh; then
  fail "image was modified even though the preflight failed"
fi
ok "missing bash/tmux: injection fails clearly and image stays clean"

# --- Test 5: boot hook smoke test with stub tmux ---------------------
mkdir -p "$TMP/home" "$TMP/stubbin"
cat > "$TMP/stubbin/tmux" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  has-session) exit 1 ;;
  new-session) printf '%s\n' "$*" > "$HOME/tmux-called"; exit 0 ;;
  *) exit 0 ;;
esac
EOF
chmod +x "$TMP/stubbin/tmux"
HOME="$TMP/home" PATH="$TMP/stubbin:$PATH" OVERPULSE_BOOT_LOG="$TMP/home/boot.log" sh "$REPO/boot-hook.sh"
[ -x "$TMP/home/overpulse-worker/bgworker.sh" ] || fail "boot hook did not install worker"
grep -q -- '-s bgworker' "$TMP/home/tmux-called" || fail "boot hook did not start bgworker session"
grep -q 'boot hook finished' "$TMP/home/boot.log" || fail "boot hook did not finish"
ok "boot hook: installed worker and started bgworker session"

# --- Test 6: Android GSI without bash/tmux uses sh fallback ----------
IMG6="$TMP/android-nodeps.img"
new_img "$IMG6"
img_mkdirs "$IMG6" /etc/init
img_write "$IMG6" /build.prop "ro.build.id=TESTGSI"
bash "$HERE/inject-image.sh" "$IMG6" > "$TMP/nodeps.out" 2>&1 || fail "Android image without bash/tmux was rejected: $(cat "$TMP/nodeps.out")"
grep -q 'Android sh fallback' "$TMP/nodeps.out" || fail "Android fallback was not reported"
expect_has "$IMG6" /opt/overpulse-os/android-worker.sh
expect_has "$IMG6" /opt/overpulse-os/boot-hook.sh
expect_has "$IMG6" /etc/init/overpulse.rc
expect_selinux "$IMG6" /etc/init/overpulse.rc
expect_selinux "$IMG6" /opt/overpulse-os/boot-hook.sh
img_cat "$IMG6" /etc/init/overpulse.rc | grep -q 'setenv OVERPULSE_ANDROID 1' || fail "Android rc missing fallback env"
img_cat "$IMG6" /etc/init/overpulse.rc | grep -q '^    seclabel u:r:shell:s0$' || fail "Android fallback rc missing shell seclabel"
img_cat "$IMG6" /etc/init/overpulse.rc | grep -q 'service overpulse /system/bin/sh /system/opt/overpulse-os/boot-hook.sh' || fail "Android fallback service wrong"
img_cat "$IMG6" /etc/init/overpulse.rc > "$TMP/injected-fallback.rc"
bash "$REPO/tools/validate-init-rc.sh" "$TMP/injected-fallback.rc" >/dev/null || fail "fallback Android init rc failed validation"
ok "android gsi without bash/tmux: injected with sh fallback"

# --- Test 7: boot hook Android fallback smoke test -------------------
mkdir -p "$TMP/home2"
OVERPULSE_FORCE_ANDROID=1 HOME="$TMP/home2" OVERPULSE_BOOT_LOG="$TMP/home2/boot.log" sh "$REPO/boot-hook.sh"
for i in 1 2 3 4 5 6 7 8 9 10; do
  [ -f "$TMP/home2/bgworker.log" ] && break
  sleep 0.2
done
grep -q 'boot hook finished (Android sh fallback' "$TMP/home2/boot.log" || fail "boot hook did not use Android fallback"
grep -q '\[OK\] Guarded background heartbeat' "$TMP/home2/bgworker.log" || fail "android worker did not write heartbeat"
WPID="$(cat "$TMP/home2/overpulse-check/android-worker.pid" 2>/dev/null || true)"
[ -n "$WPID" ] || fail "android worker pid missing"
kill "$WPID" 2>/dev/null || true
ok "android boot hook fallback: started sh worker without bash/tmux"

# --- Test 8: graphics tier profiles on build.prop --------------------
PROP="$TMP/build.prop"
printf 'ro.build.id=TEST\ndebug.hwui.renderer=opengl\n' > "$PROP"
cp "$PROP" "$TMP/build.prop.orig"
bash "$REPO/apply-overpulse-tier.sh" "$PROP" universal >/dev/null
grep -qx 'debug.hwui.renderer=skiagl' "$PROP" || fail "universal renderer wrong"
grep -qx 'debug.sf.latch_unsignaled=1' "$PROP" || fail "universal latch_unsignaled wrong"
grep -qx 'debug.sf.auto_latch_unsignaled=0' "$PROP" || fail "universal auto_latch_unsignaled wrong"
grep -qx 'debug.sf.disable_backpressure=0' "$PROP" || fail "universal disable_backpressure wrong"
grep -qx 'ro.surface_flinger.use_content_detection_for_refresh_rate=true' "$PROP" || fail "universal refresh rate prop wrong"
cmp -s "$TMP/build.prop.orig" "${PROP}.bak" || fail "universal backup is not the original file"
bash "$REPO/apply-overpulse-tier.sh" "$PROP" performance >/dev/null
grep -qx 'debug.hwui.renderer=skiavk' "$PROP" || fail "performance renderer wrong"
grep -qx 'debug.renderengine.backend=skiavkthreaded' "$PROP" || fail "performance backend wrong"
grep -qx 'debug.sf.auto_latch_unsignaled=1' "$PROP" || fail "performance auto_latch_unsignaled wrong"
grep -qx 'debug.sf.disable_backpressure=1' "$PROP" || fail "performance disable_backpressure wrong"
grep -qx 'ro.surface_flinger.use_content_detection_for_refresh_rate=false' "$PROP" || fail "performance refresh rate prop wrong"
cmp -s "$TMP/build.prop.orig" "${PROP}.bak" || fail "backup changed on second run"
if bash "$REPO/apply-overpulse-tier.sh" "$PROP" bogus > "$TMP/bad-tier.out" 2>&1; then
  fail "unknown tier mode was accepted"
fi
grep -q 'Unknown mode: bogus' "$TMP/bad-tier.out" || fail "unclear unknown-mode error"
ok "graphics tier: universal and performance build.prop profiles work"

# --- Test 9: early-boot adaptive graphics script ---------------------
STUB="$TMP/tierstub"
MEM_HI="$TMP/mem-hi"
MEM_LO="$TMP/mem-lo"
mkdir -p "$STUB"
printf 'MemTotal:        8000000 kB\n' > "$MEM_HI"
printf 'MemTotal:        4000000 kB\n' > "$MEM_LO"
cat > "$STUB/getprop" <<'EOF'
#!/bin/sh
if [ "${1:-}" = "ro.build.version.sdk" ]; then printf '%s\n' "${FAKE_SDK:-0}"; else printf '\n'; fi
EOF
cat > "$STUB/setprop" <<'EOF'
#!/bin/sh
printf '%s=%s\n' "$1" "$2" >> "$FAKE_PROPS"
EOF
chmod +x "$STUB/getprop" "$STUB/setprop"
# New phone: Android 13+ and 8 GB RAM -> performance profile
FAKE_PROPS="$TMP/tier-new.txt" FAKE_SDK=34 OVERPULSE_MEMINFO="$MEM_HI" PATH="$STUB:$PATH" sh "$REPO/overpulse-tier-early.sh"
grep -qx 'debug.hwui.renderer=skiavk' "$TMP/tier-new.txt" || fail "early script new phone renderer wrong"
grep -qx 'debug.renderengine.backend=skiavkthreaded' "$TMP/tier-new.txt" || fail "early script new phone backend wrong"
grep -qx 'debug.sf.auto_latch_unsignaled=1' "$TMP/tier-new.txt" || fail "early script new phone latch wrong"
grep -qx 'debug.sf.disable_backpressure=1' "$TMP/tier-new.txt" || fail "early script new phone backpressure wrong"
# Old phone: older Android with 8 GB RAM -> universal profile
FAKE_PROPS="$TMP/tier-old.txt" FAKE_SDK=30 OVERPULSE_MEMINFO="$MEM_HI" PATH="$STUB:$PATH" sh "$REPO/overpulse-tier-early.sh"
grep -qx 'debug.hwui.renderer=skiagl' "$TMP/tier-old.txt" || fail "early script old phone renderer wrong"
grep -qx 'debug.sf.auto_latch_unsignaled=0' "$TMP/tier-old.txt" || fail "early script old phone latch wrong"
grep -qx 'debug.sf.disable_backpressure=0' "$TMP/tier-old.txt" || fail "early script old phone backpressure wrong"
# New Android with 4 GB RAM -> universal profile
FAKE_PROPS="$TMP/tier-lowmem.txt" FAKE_SDK=34 OVERPULSE_MEMINFO="$MEM_LO" PATH="$STUB:$PATH" sh "$REPO/overpulse-tier-early.sh"
grep -qx 'debug.hwui.renderer=skiagl' "$TMP/tier-lowmem.txt" || fail "early script low RAM renderer wrong"
ok "early graphics tier: picks profile by SDK and RAM"

echo "result: 9 passed, 0 failed"
