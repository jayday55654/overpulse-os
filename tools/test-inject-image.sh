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

# --- Test 1: Linux rootfs with systemd -------------------------------
IMG="$TMP/linux-systemd.img"
new_img "$IMG"
img_mkdirs "$IMG" /etc/systemd/system/multi-user.target.wants
img_mkdirs "$IMG" /etc/profile.d
img_write "$IMG" /etc/os-release "NAME=TinyLinux\nID=tiny"
bash "$HERE/inject-image.sh" "$IMG" >/dev/null
for f in boot-hook.sh start.sh bgworker.sh overpulse-autocheck.sh overpulse-startup.sh install.sh uninstall.sh aicore-android.sh aicore-pc.sh README.md PROBLEMS-AND-FIXES.md SHA256SUMS; do
  expect_has "$IMG" "/opt/overpulse-os/$f"
done
expect_mode "$IMG" /opt/overpulse-os/boot-hook.sh 0755
expect_mode "$IMG" /opt/overpulse-os/start.sh 0755
img_has "$IMG" /etc/systemd/system/overpulse.service || fail "systemd unit missing"
img_cat "$IMG" /etc/systemd/system/overpulse.service | grep -q '^ExecStart=/opt/overpulse-os/boot-hook.sh$' || fail "systemd ExecStart wrong"
expect_has "$IMG" /etc/systemd/system/multi-user.target.wants/overpulse.service
expect_has "$IMG" /etc/profile.d/overpulse.sh
ok "linux systemd: files, unit, enable symlink, profile.d"

# --- Test 2: Linux rootfs with SysV/OpenRC init ----------------------
IMG2="$TMP/linux-sysv.img"
new_img "$IMG2"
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
img_mkdirs "$IMG3" /etc/init
img_write "$IMG3" /build.prop "ro.build.id=TEST"
bash "$HERE/inject-image.sh" "$IMG3" >/dev/null
expect_has "$IMG3" /opt/overpulse-os/boot-hook.sh
expect_has "$IMG3" /etc/init/overpulse.rc
img_cat "$IMG3" /etc/init/overpulse.rc | grep -q 'service overpulse /system/bin/sh /system/opt/overpulse-os/boot-hook.sh' || fail "Android init service wrong"
ok "android image: init rc registered with /system paths"

# --- Test 4: boot hook smoke test with stub tmux ---------------------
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

echo "result: 4 passed, 0 failed"
