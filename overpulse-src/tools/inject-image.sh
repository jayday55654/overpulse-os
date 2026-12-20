#!/usr/bin/env bash
# Inject Overpulse OS into a base ARM64 ext4 image and enable startup at boot.
# Usage: tools/inject-image.sh <base.img>
#
# Raw ext4 images are edited offline with debugfs (no root needed).
# Images with a GPT/MBR partition table need root (sudo) to map the partitions.
set -euo pipefail

IMG="${1:-}"
if [ -z "$IMG" ] || [ ! -f "$IMG" ]; then
  echo "usage: $0 <base.img>" >&2
  exit 2
fi

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

die() { printf 'inject-image: %s\n' "$*" >&2; exit 1; }
for t in debugfs blkid; do
  command -v "$t" >/dev/null 2>&1 || die "missing tool: $t (install e2fsprogs and util-linux)"
done

STAGE=""
LOOP=""
TARGET=""
cleanup() {
  if [ -n "$LOOP" ]; then
    sync 2>/dev/null || true
    losetup -d "$LOOP" 2>/dev/null || true
  fi
  if [ -n "$STAGE" ]; then rm -rf "$STAGE"; fi
}
trap cleanup EXIT

# Find the ext4 filesystem to edit: raw image, or the ext4 partition of a disk image.
if [ "$(blkid -o value -s TYPE "$IMG" 2>/dev/null || true)" = "ext4" ]; then
  TARGET="$IMG"
else
  if [ "$(id -u)" != 0 ]; then
    die "image is not raw ext4; run with sudo so loop partitions can be mapped"
  fi
  command -v losetup >/dev/null 2>&1 || die "missing tool: losetup (install util-linux)"
  LOOP="$(losetup --find --show --partscan "$IMG")"
  sleep 1
  for p in "${LOOP}"p*; do
    [ -b "$p" ] || continue
    if [ "$(blkid -o value -s TYPE "$p" 2>/dev/null || true)" = "ext4" ]; then
      TARGET="$p"
      break
    fi
  done
  if [ -z "$TARGET" ] && [ "$(blkid -o value -s TYPE "$LOOP" 2>/dev/null || true)" = "ext4" ]; then
    TARGET="$LOOP"
  fi
  [ -n "$TARGET" ] || die "no ext4 root filesystem found in $IMG"
fi

img_has() {
  debugfs -R "stat $1" "$TARGET" 2>/dev/null | grep -q '^Inode:'
}

# Detect the image type and choose the boot startup method.
IN_SCRIPT_DIR="/opt/overpulse-os"
DEV_SCRIPT_DIR="/opt/overpulse-os"
BOOT_METHOD=""
INIT_RC=""
ANDROID_FALLBACK=""

if img_has /system/build.prop || img_has /build.prop || img_has /init.rc; then
  if img_has /system/build.prop; then
    BOOT_METHOD="android-init (/system/etc/init/overpulse.rc)"
    INIT_RC="/system/etc/init/overpulse.rc"
    DEV_SCRIPT_DIR="/opt/overpulse-os"
  else
    # Raw Android system.img: the image root becomes /system on the device.
    BOOT_METHOD="android-init (/system/etc/init/overpulse.rc)"
    INIT_RC="/etc/init/overpulse.rc"
    DEV_SCRIPT_DIR="/system/opt/overpulse-os"
  fi
elif img_has /etc/systemd/system || img_has /usr/lib/systemd/systemd || img_has /lib/systemd/systemd; then
  BOOT_METHOD="systemd (overpulse.service)"
else
  BOOT_METHOD="sysv/openrc init (overpulse)"
fi

# Preflight: the boot hook needs bash and tmux inside the base image. Refuse to
# build an image whose boot hook would fail at boot.
BASH_FOUND=""
TMUX_FOUND=""
for p in /bin/bash /usr/bin/bash /usr/local/bin/bash /system/bin/bash /system/usr/bin/bash; do
  if img_has "$p"; then BASH_FOUND="$p"; break; fi
done
for p in /bin/tmux /usr/bin/tmux /usr/local/bin/tmux /system/bin/tmux /system/usr/bin/tmux /system/usr/local/bin/tmux; do
  if img_has "$p"; then TMUX_FOUND="$p"; break; fi
done
MISSING_DEPS=""
[ -n "$BASH_FOUND" ] || MISSING_DEPS="$MISSING_DEPS bash"
[ -n "$TMUX_FOUND" ] || MISSING_DEPS="$MISSING_DEPS tmux"
if [ -n "$MISSING_DEPS" ]; then
  case "$BOOT_METHOD" in
    android-init*)
      ANDROID_FALLBACK=1
      echo "inject-image: no bash/tmux in image; using Android sh fallback worker" ;;
    *)
      die "missing required boot dependencies:$MISSING_DEPS. The base image must include bash and tmux so the boot hook can start Overpulse OS. Add them to the base image and run again." ;;
  esac
fi

# Build a staging tree with the scripts and boot registration files.
STAGE="$(mktemp -d)"
PAY="$STAGE/payload"
SELINUX_ANDROID=0
case "$BOOT_METHOD" in android-init*) SELINUX_ANDROID=1 ;; esac
SELINUX_VALUE="$STAGE/selinux_system_file"
printf 'u:object_r:system_file:s0\0' > "$SELINUX_VALUE"
mkdir -p "$PAY$IN_SCRIPT_DIR"

for f in aicore-android.sh aicore-pc.sh bgworker.sh start.sh \
         overpulse-autocheck.sh overpulse-startup.sh boot-hook.sh \
         setup.sh install.sh uninstall.sh README.md PROBLEMS-AND-FIXES.md SHA256SUMS; do
  [ -f "$REPO/$f" ] || die "missing repo file: $f"
  cp "$REPO/$f" "$PAY$IN_SCRIPT_DIR/$f"
  if [ "${f##*.}" = "sh" ]; then
    sed -i 's/\r$//' "$PAY$IN_SCRIPT_DIR/$f"
    chmod 755 "$PAY$IN_SCRIPT_DIR/$f"
  else
    chmod 644 "$PAY$IN_SCRIPT_DIR/$f"
  fi
done

if [ -f "$REPO/android-worker.sh" ]; then
  cp "$REPO/android-worker.sh" "$PAY$IN_SCRIPT_DIR/android-worker.sh"
  sed -i 's/\r$//' "$PAY$IN_SCRIPT_DIR/android-worker.sh"
  chmod 755 "$PAY$IN_SCRIPT_DIR/android-worker.sh"
fi
for f in overpulse-all-in.sh overpulse-auto-repair.sh apply-overpulse-tier.sh overpulse-tier-early.sh bin/overpulse-hub-ui bin/overpulse-hub-scan bin/overpulse-supervisor bin/overpulse-pc-launch bin/overpulse-upgrade-manager bin/overpulse-dev-doctor bin/overpulse-dev-profile bin/overpulse-os-package bin/overpulse-os-patch bin/overpulse-super-optimize bin/overpulse-layout-patch bin/overpulse-hub-tune bin/overpulse-su-gate bin/overpulse-map-helper bin/overpulse-camera-helper bin/overpulse-device-care bin/overpulse-opencode bin/overpulse-bg-ai bin/overpulse-ai-fast bin/overpulse-ai-slot bin/overpulse-mood-drawer bin/overpulse-nav-circle bin/overpulse-ultron bin/overpulse-profile-pack bin/overpulse-game-handoff bin/overpulse-snapshot bin/overpulse-self-heal bin/overpulse-bench-loop bin/overpulse-recipe bin/overpulse-plugin bin/overpulse-sandbox; do
  [ -f "$REPO/$f" ] || continue
  base="${f##*/}"
  cp "$REPO/$f" "$PAY$IN_SCRIPT_DIR/$base"
  sed -i 's/\r$//' "$PAY$IN_SCRIPT_DIR/$base"
  chmod 755 "$PAY$IN_SCRIPT_DIR/$base"
done
if [ -d "$REPO/hub-ui" ]; then
  mkdir -p "$PAY$IN_SCRIPT_DIR/hub-ui"
  for f in server.py index.html mood_state.py; do
    [ -f "$REPO/hub-ui/$f" ] || continue
    cp "$REPO/hub-ui/$f" "$PAY$IN_SCRIPT_DIR/hub-ui/$f"
    chmod 644 "$PAY$IN_SCRIPT_DIR/hub-ui/$f"
  done
fi
if [ -d "$REPO/config/overpulse" ]; then
  mkdir -p "$PAY$IN_SCRIPT_DIR/config/overpulse"
  for f in stack-versions.json obtainium-apps.json privacy-net.conf gaming-profiles.json layout-modes.json keymap-cpugpu-hub.json device-care.json maps-sources.json camera-ai.json os_modes.json modes.json background-ai-roles.json llama-fast-flags.env first-boot.json ai-slots.json lockscreen-assistant.json mood-lockscreen.json nav-circle.json command-center.json stack-versions-2026.json; do
    [ -f "$REPO/config/overpulse/$f" ] || continue
    cp "$REPO/config/overpulse/$f" "$PAY$IN_SCRIPT_DIR/config/overpulse/$f"
    chmod 644 "$PAY$IN_SCRIPT_DIR/config/overpulse/$f"
  done
  if [ -f "$REPO/config/overpulse/opencode/opencode.json" ]; then
    mkdir -p "$PAY$IN_SCRIPT_DIR/config/overpulse/opencode"
    cp "$REPO/config/overpulse/opencode/opencode.json" "$PAY$IN_SCRIPT_DIR/config/overpulse/opencode/opencode.json"
    chmod 644 "$PAY$IN_SCRIPT_DIR/config/overpulse/opencode/opencode.json"
  fi
fi

profile_d() {
  mkdir -p "$PAY/etc/profile.d"
  cat > "$PAY/etc/profile.d/overpulse.sh" <<EOF
# Overpulse OS startup check for interactive shells.
if [ -n "\${BASH_VERSION:-}" ] && [ -f "$1/overpulse-startup.sh" ]; then
  . "$1/overpulse-startup.sh"
fi
EOF
  chmod 644 "$PAY/etc/profile.d/overpulse.sh"
}

case "$BOOT_METHOD" in
  systemd*)
    mkdir -p "$PAY/etc/systemd/system/multi-user.target.wants"
    cat > "$PAY/etc/systemd/system/overpulse.service" <<EOF
[Unit]
Description=Overpulse OS startup
After=local-fs.target

[Service]
Type=oneshot
RemainAfterExit=yes
Environment=HOME=/root
Environment=PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
ExecStart=$DEV_SCRIPT_DIR/boot-hook.sh

[Install]
WantedBy=multi-user.target
EOF
    chmod 644 "$PAY/etc/systemd/system/overpulse.service"
    ln -s /etc/systemd/system/overpulse.service "$PAY/etc/systemd/system/multi-user.target.wants/overpulse.service"
    profile_d "$DEV_SCRIPT_DIR"
    ;;
  sysv/openrc*)
    mkdir -p "$PAY/etc/init.d"
    cat > "$PAY/etc/init.d/overpulse" <<EOF
#!/bin/sh
### BEGIN INIT INFO
# Provides:          overpulse
# Required-Start:    \$local_fs
# Required-Stop:     \$local_fs
# Default-Start:     2 3 4 5
# Default-Stop:      0 1 6
# Short-Description: Overpulse OS startup
### END INIT INFO
exec $DEV_SCRIPT_DIR/boot-hook.sh
EOF
    chmod 755 "$PAY/etc/init.d/overpulse"
    if img_has /etc/runlevels/default; then
      mkdir -p "$PAY/etc/runlevels/default"
      ln -s /etc/init.d/overpulse "$PAY/etc/runlevels/default/overpulse"
    else
      for n in 2 3 4 5; do
        mkdir -p "$PAY/etc/rc$n.d"
        ln -s ../init.d/overpulse "$PAY/etc/rc$n.d/S99overpulse"
      done
    fi
    profile_d "$DEV_SCRIPT_DIR"
    ;;
  android-init*)
    mkdir -p "$PAY$(dirname "$INIT_RC")"
    cat > "$PAY$INIT_RC" <<EOF
# Overpulse OS boot service: starts the user-space runtime after Android boots.
service overpulse /system/bin/sh $DEV_SCRIPT_DIR/boot-hook.sh
    class late_start
    user root
    group root
    oneshot
    disabled
    seclabel u:r:shell:s0
    setenv OVERPULSE_ANDROID 1

on property:sys.boot_completed=1
    start overpulse

# Early-boot adaptive graphics profile (needs root init support).
service overpulse-tier /system/bin/sh $DEV_SCRIPT_DIR/overpulse-tier-early.sh
    class late_start
    user root
    group root
    oneshot
    disabled
    seclabel u:r:shell:s0

on early-boot
    start overpulse-tier
EOF
    bash "$REPO/tools/validate-init-rc.sh" "$PAY$INIT_RC" \
      || die "generated $INIT_RC failed init rc validation"
    chmod 644 "$PAY$INIT_RC"
    ;;
esac

# Apply the staging tree to the ext4 filesystem with debugfs.
label_system_file() {
  [ "$SELINUX_ANDROID" = 1 ] || return 0
  debugfs -w -R "ea_set -f $SELINUX_VALUE $1 security.selinux" "$TARGET" >/dev/null 2>&1 || true
}
has_system_label() {
  debugfs -R "ea_list $1" "$TARGET" 2>/dev/null | grep -q 'security.selinux.*system_file'
}
ensure_dir() {
  local p="$1"
  if ! img_has "$p"; then
    debugfs -w -R "mkdir $p" "$TARGET" >/dev/null 2>&1 || true
    img_has "$p" || die "could not create directory $p"
  fi
  label_system_file "$p"
}

while IFS= read -r d; do
  ensure_dir "${d#$PAY}"
done < <(find "$PAY" -mindepth 1 -type d | LC_ALL=C sort)

while IFS= read -r f; do
  r="${f#$PAY}"
  if img_has "$r"; then debugfs -w -R "rm $r" "$TARGET" >/dev/null 2>&1 || true; fi
  debugfs -w -R "write $f $r" "$TARGET" >/dev/null 2>&1 || true
  img_has "$r" || die "could not write $r into image"
  if [ -x "$f" ]; then debugfs -w -R "sif $r mode 0100755" "$TARGET" >/dev/null 2>&1 || true
  else debugfs -w -R "sif $r mode 0100644" "$TARGET" >/dev/null 2>&1 || true; fi
  label_system_file "$r"
done < <(find "$PAY" -type f | LC_ALL=C sort)

while IFS= read -r l; do
  r="${l#$PAY}"
  t="$(readlink "$l")"
  if img_has "$r"; then debugfs -w -R "rm $r" "$TARGET" >/dev/null 2>&1 || true; fi
  debugfs -w -R "symlink $r $t" "$TARGET" >/dev/null 2>&1 || true
  img_has "$r" || die "could not create symlink $r"
done < <(find "$PAY" -type l | LC_ALL=C sort)

# Verify key files landed correctly.
img_has "$IN_SCRIPT_DIR/boot-hook.sh" || die "boot-hook.sh missing after injection"
if ! debugfs -R "cat $IN_SCRIPT_DIR/boot-hook.sh" "$TARGET" 2>/dev/null | cmp -s - "$REPO/boot-hook.sh"; then
  die "boot-hook.sh content does not match after injection"
fi
img_has "$IN_SCRIPT_DIR/setup.sh" || die "setup.sh missing after injection"
if ! debugfs -R "cat $IN_SCRIPT_DIR/setup.sh" "$TARGET" 2>/dev/null | cmp -s - "$REPO/setup.sh"; then
  die "setup.sh content does not match after injection"
fi
if [ -f "$REPO/android-worker.sh" ]; then
  img_has "$IN_SCRIPT_DIR/android-worker.sh" || die "android-worker.sh missing after injection"
fi
if [ -f "$REPO/apply-overpulse-tier.sh" ]; then
  img_has "$IN_SCRIPT_DIR/apply-overpulse-tier.sh" || die "apply-overpulse-tier.sh missing after injection"
fi
if [ -f "$REPO/overpulse-tier-early.sh" ]; then
  img_has "$IN_SCRIPT_DIR/overpulse-tier-early.sh" || die "overpulse-tier-early.sh missing after injection"
fi
if [ -f "$REPO/bin/overpulse-hub-scan" ]; then
  img_has "$IN_SCRIPT_DIR/overpulse-hub-scan" || die "overpulse-hub-scan missing after injection"
fi
if [ -f "$REPO/bin/overpulse-supervisor" ]; then
  img_has "$IN_SCRIPT_DIR/overpulse-supervisor" || die "overpulse-supervisor missing after injection"
fi
if [ -f "$REPO/bin/overpulse-pc-launch" ]; then
  img_has "$IN_SCRIPT_DIR/overpulse-pc-launch" || die "overpulse-pc-launch missing after injection"
fi
if [ -f "$REPO/bin/overpulse-upgrade-manager" ]; then
  img_has "$IN_SCRIPT_DIR/overpulse-upgrade-manager" || die "overpulse-upgrade-manager missing after injection"
fi
for b in overpulse-dev-doctor overpulse-dev-profile overpulse-os-package overpulse-os-patch overpulse-super-optimize overpulse-layout-patch overpulse-hub-tune overpulse-su-gate overpulse-map-helper overpulse-camera-helper overpulse-device-care overpulse-opencode overpulse-bg-ai overpulse-ai-fast overpulse-ai-slot overpulse-mood-drawer overpulse-profile-pack overpulse-game-handoff overpulse-snapshot overpulse-self-heal overpulse-bench-loop overpulse-recipe overpulse-plugin overpulse-sandbox; do
  if [ -f "$REPO/bin/$b" ]; then
    img_has "$IN_SCRIPT_DIR/$b" || die "$b missing after injection"
  fi
done
if [ -f "$REPO/hub-ui/index.html" ]; then
  img_has "$IN_SCRIPT_DIR/hub-ui/index.html" || die "hub-ui/index.html missing after injection"
fi
for mf in stack-versions.json obtainium-apps.json privacy-net.conf gaming-profiles.json layout-modes.json keymap-cpugpu-hub.json device-care.json maps-sources.json camera-ai.json os_modes.json modes.json background-ai-roles.json llama-fast-flags.env first-boot.json ai-slots.json lockscreen-assistant.json mood-lockscreen.json nav-circle.json command-center.json stack-versions-2026.json; do
  if [ -f "$REPO/config/overpulse/$mf" ]; then
    img_has "$IN_SCRIPT_DIR/config/overpulse/$mf" || die "config/overpulse/$mf missing after injection"
  fi
done
if [ -f "$REPO/config/overpulse/opencode/opencode.json" ]; then
  img_has "$IN_SCRIPT_DIR/config/overpulse/opencode/opencode.json" || die "config/overpulse/opencode/opencode.json missing after injection"
fi
case "$BOOT_METHOD" in
  systemd*) img_has /etc/systemd/system/overpulse.service || die "systemd unit missing"
            img_has /etc/systemd/system/multi-user.target.wants/overpulse.service || die "systemd enable link missing" ;;
  sysv/openrc*) img_has /etc/init.d/overpulse || die "init script missing" ;;
  android-init*) img_has "$INIT_RC" || die "Android init rc missing" ;;
esac

if [ "$SELINUX_ANDROID" = 1 ]; then
  while IFS= read -r p; do
    r="${p#$PAY}"
    has_system_label "$r" || die "missing SELinux system_file label after injection: $r"
  done < <(find "$PAY" -mindepth 1 | LC_ALL=C sort)
fi

echo "Injected Overpulse OS into $IMG"
echo "  scripts: $IN_SCRIPT_DIR"
echo "  boot startup: $BOOT_METHOD"
echo "  boot dependencies: bash=${BASH_FOUND:-none} tmux=${TMUX_FOUND:-none}${ANDROID_FALLBACK:+ (Android sh fallback)}"
