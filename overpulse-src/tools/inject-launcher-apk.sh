#!/usr/bin/env bash
# Inject the Overpulse Launcher APK into an Android system image as a
# privileged HOME app. By default the stock Launcher3/Launcher3QuickStep is
# removed; pass --keep-stock to keep the stock launcher as a fallback.
#
# Usage: tools/inject-launcher-apk.sh [--keep-stock] <raw-ext4-image> <OverpulseLauncher.apk>
set -euo pipefail

KEEP_STOCK=0
while [ "${1:-}" = "--keep-stock" ]; do
  KEEP_STOCK=1
  shift
done
IMG="${1:-}"
APK="${2:-}"

die() { printf 'inject-launcher-apk: %s\n' "$*" >&2; exit 1; }

if [ -z "$IMG" ] || [ -z "$APK" ] || [ ! -f "$IMG" ] || [ ! -f "$APK" ]; then
  echo "usage: $0 [--keep-stock] <raw-ext4-image> <OverpulseLauncher.apk>" >&2
  exit 2
fi
for t in debugfs blkid e2fsck; do
  command -v "$t" >/dev/null 2>&1 || die "missing tool: $t (install e2fsprogs and util-linux)"
done
[ -s "$APK" ] || die "launcher APK is empty: $APK"
[ "$(head -c 2 "$APK" 2>/dev/null || true)" = "PK" ] || die "launcher APK is not a zip/APK: $APK"
[ "$(blkid -o value -s TYPE "$IMG" 2>/dev/null || true)" = "ext4" ] \
  || die "image is not a raw ext4 filesystem: $IMG"

TARGET="$IMG"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
SELINUX_VALUE="$WORK/selinux_system_file"
printf 'u:object_r:system_file:s0\0' > "$SELINUX_VALUE"
img_has() {
  debugfs -R "stat $1" "$TARGET" 2>/dev/null | grep -q '^Inode:'
}
label_system_file() {
  debugfs -w -R "ea_set -f $SELINUX_VALUE $1 security.selinux" "$TARGET" >/dev/null 2>&1 || true
}
has_system_label() {
  debugfs -R "ea_list $1" "$TARGET" 2>/dev/null | grep -q 'security.selinux.*system_file'
}

if img_has /system/build.prop; then
  APP_DIR="/system/priv-app"
  STOCK_DIRS=(
    /system/system_ext/priv-app/Launcher3QuickStep
    /system/priv-app/Launcher3QuickStep
    /system/app/Launcher3
    /system/app/Launcher3QuickStep
    /product/priv-app/Launcher3QuickStep
    /product/app/Launcher3
  )
elif img_has /build.prop || img_has /init.rc; then
  APP_DIR="/priv-app"
  STOCK_DIRS=(
    /system_ext/priv-app/Launcher3QuickStep
    /priv-app/Launcher3QuickStep
    /app/Launcher3
    /app/Launcher3QuickStep
  )
else
  die "image is not an Android system image: $IMG"
fi

remove_tree() {
  local p="$1" mode name
  while read -r mode name; do
    [ -n "$name" ] || continue
    case "$name" in .|..) continue ;; esac
    case "$mode" in
      04*) remove_tree "$p/$name" ;;
      *) debugfs -w -R "rm $p/$name" "$TARGET" >/dev/null 2>&1 || true ;;
    esac
  done < <(debugfs -R "ls -p $p" "$TARGET" 2>/dev/null \
    | awk -F/ 'NF >= 6 && $6 != "" { print $3, $6 }')
  debugfs -w -R "rmdir $p" "$TARGET" >/dev/null 2>&1 || true
}

STOCK_REMOVED=0
STOCK_KEPT=0
if [ "$KEEP_STOCK" = 1 ]; then
  for d in "${STOCK_DIRS[@]}"; do
    if img_has "$d"; then
      STOCK_KEPT=1
      echo "inject-launcher-apk: keeping stock launcher as fallback: $d"
    fi
  done
else
  for d in "${STOCK_DIRS[@]}"; do
    if img_has "$d"; then
      remove_tree "$d"
      img_has "$d" && die "could not remove stock launcher: $d"
      STOCK_REMOVED=1
      echo "inject-launcher-apk: removed stock launcher: $d"
    fi
  done
fi

# GSI images use the ext4 shared_blocks feature (deduplicated APKs). debugfs
# does not track shared block references when it removes a file. Repair the
# block bitmap now, before writing the new APK, so debugfs cannot reuse blocks
# that are still shared with other apps. Shared data stays intact.
if [ "$STOCK_REMOVED" = 1 ]; then
  e2fsck -fy "$TARGET" >/dev/null 2>&1 || true
  e2fsck -fn "$TARGET" >/dev/null 2>&1 || die "e2fsck check failed after stock launcher removal"
fi

ensure_dir() {
  local p="$1" cur="" part
  local IFS=/
  for part in ${p#/}; do
    cur="$cur/$part"
    if ! img_has "$cur"; then
      debugfs -w -R "mkdir $cur" "$TARGET" >/dev/null 2>&1 || true
      img_has "$cur" || die "could not create directory: $cur"
    fi
  done
}

APP_DIR_PATH="$APP_DIR/OverpulseLauncher"
APP_PATH="$APP_DIR_PATH/OverpulseLauncher.apk"
ensure_dir "$APP_DIR_PATH"
label_system_file "$APP_DIR_PATH"
if img_has "$APP_PATH"; then
  debugfs -w -R "rm $APP_PATH" "$TARGET" >/dev/null 2>&1 || true
fi
debugfs -w -R "write $APK $APP_PATH" "$TARGET" >/dev/null 2>&1 || true
img_has "$APP_PATH" || die "could not write launcher APK: $APP_PATH"
debugfs -w -R "sif $APP_PATH mode 0100644" "$TARGET" >/dev/null 2>&1 || true
label_system_file "$APP_PATH"
if ! has_system_label "$APP_DIR_PATH"; then
  die "launcher directory is missing the SELinux system_file label: $APP_DIR_PATH"
fi
if ! has_system_label "$APP_PATH"; then
  die "launcher APK is missing the SELinux system_file label: $APP_PATH"
fi
if ! debugfs -R "cat $APP_PATH" "$TARGET" 2>/dev/null | cmp -s - "$APK"; then
  die "launcher APK content does not match after injection: $APP_PATH"
fi
if [ "$KEEP_STOCK" != 1 ]; then
  for d in "${STOCK_DIRS[@]}"; do
    if img_has "$d"; then die "stock launcher still present in image: $d"; fi
  done
fi
e2fsck -fn "$TARGET" >/dev/null 2>&1 || die "e2fsck check failed after launcher injection"

echo "inject-launcher-apk: launcher APK: $APP_PATH"
echo "inject-launcher-apk: stock launcher removed: $STOCK_REMOVED"
echo "inject-launcher-apk: stock launcher kept as fallback: $STOCK_KEPT"
