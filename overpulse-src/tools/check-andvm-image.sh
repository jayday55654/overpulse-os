#!/usr/bin/env bash
# Check an Overpulse OS system image for AndVM app compatibility.
#
# AndVM runs standard ARM64 Android 10-17 GSI system images as a virtual
# machine on a phone. It imports a system image; it does not need vbmeta.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

die() { printf 'check-andvm-image: FAIL: %s\n' "$*" >&2; exit 1; }
note() { printf 'check-andvm-image: %s\n' "$*"; }

usage() {
  cat <<'EOF'
Usage: tools/check-andvm-image.sh <system.img[.img.xz]>

Check that an Overpulse OS system image meets the AndVM app requirements:
  - Android system image with an ext4 filesystem
  - ARM64 (arm64-v8a) ABI from a standard Android build.prop
  - Android 10 to 17 (API level 29 to 37)
  - Overpulse init rc and boot hook present in the image

Raw ext4, Android sparse ext4, and .img.xz inputs work. Sparse input needs
simg2img. Exit status is 0 when all checks pass.
EOF
}

case "${1:-}" in
  -h|--help) usage; exit 0 ;;
esac
[ "$#" -eq 1 ] || { usage >&2; exit 2; }
IMAGE="$1"
[ -f "$IMAGE" ] || die "image not found: $IMAGE"

for t in od blkid debugfs; do
  command -v "$t" >/dev/null 2>&1 || die "missing tool: $t"
done

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# 1. Unpack xz input by magic bytes. Raw ext4 is read directly so large images
# do not need a duplicate copy in the temp directory.
MAGIC="$(od -An -tx1 -N6 "$IMAGE" | tr -d ' \n')"
CANDIDATE="$IMAGE"
case "$MAGIC" in
  fd377a585a00*)
    command -v xz >/dev/null 2>&1 || die "missing tool: xz"
    xz -dc "$IMAGE" > "$WORK/base.img" || die "xz could not unpack $IMAGE"
    CANDIDATE="$WORK/base.img"
    ;;
esac

# 2. Convert Android sparse input to raw ext4.
SMAGIC="$(od -An -tx1 -N4 "$CANDIDATE" | tr -d ' \n')"
if [ "$SMAGIC" = "3aff26ed" ]; then
  command -v simg2img >/dev/null 2>&1 || die "sparse image needs simg2img"
  [ "$CANDIDATE" = "$IMAGE" ] && cp "$CANDIDATE" "$WORK/base.img" && CANDIDATE="$WORK/base.img"
  simg2img "$CANDIDATE" "$WORK/base.raw" || die "simg2img failed"
  RAW="$WORK/base.raw"
else
  RAW="$CANDIDATE"
fi

# 3. The image must be an ext4 Android system image.
FSTYPE="$(blkid -o value -s TYPE "$RAW" 2>/dev/null || true)"
[ "$FSTYPE" = "ext4" ] || die "filesystem is '${FSTYPE:-unknown}', not ext4"

img_has() { debugfs -R "stat $1" "$RAW" 2>/dev/null | grep -q '^Inode:'; }

if img_has /system/build.prop; then
  LAYOUT="system-as-root"
  PROP_PATH="/system/build.prop"
  INIT_RC="/system/etc/init/overpulse.rc"
  img_has "$INIT_RC" || INIT_RC="/etc/init/overpulse.rc"
elif img_has /build.prop; then
  LAYOUT="legacy Android system image"
  PROP_PATH="/build.prop"
  INIT_RC="/etc/init/overpulse.rc"
else
  die "not a standard Android system image (no /system/build.prop or /build.prop)"
fi
BOOT_HOOK="/system/opt/overpulse-os/boot-hook.sh"
img_has "$BOOT_HOOK" || BOOT_HOOK="/opt/overpulse-os/boot-hook.sh"

# 4. Read standard Android properties.
debugfs -R "cat $PROP_PATH" "$RAW" > "$WORK/build.prop" 2>/dev/null \
  || die "could not read $PROP_PATH"
prop() { sed -n "s/^$1=//p" "$WORK/build.prop" | tail -n 1 | tr -d '\r'; }

SDK="$(prop ro.build.version.sdk)"
case "$SDK" in
  ''|*[!0-9]*) die "missing or invalid ro.build.version.sdk in $PROP_PATH" ;;
esac
if [ "$SDK" -lt 29 ] || [ "$SDK" -gt 37 ]; then
  die "Android SDK $SDK is not supported by AndVM (needs Android 10-17, API 29-37)"
fi

ABI_OK=0
ABI_SOURCE=""
for key in ro.product.cpu.abi ro.product.cpu.abilist64 ro.product.cpu.abilist; do
  value="$(prop "$key")"
  case ",$value," in
    *,arm64-v8a,*) ABI_OK=1; ABI_SOURCE="$key=$value"; break ;;
  esac
done
[ "$ABI_OK" = 1 ] || die "image is not arm64-v8a (AndVM needs an ARM64 GSI)"

# 5. The image must contain the OverPulse OS system payload.
img_has "$INIT_RC" || die "missing OverPulse init rc ($INIT_RC)"
img_has "$BOOT_HOOK" || die "missing OverPulse boot hook ($BOOT_HOOK)"
if ! debugfs -R "cat $INIT_RC" "$RAW" 2>/dev/null | grep -q 'start overpulse'; then
  die "$INIT_RC does not start the overpulse service"
fi

# 6. Validate generated init rc syntax and SELinux service labels.
VALIDATOR="$HERE/validate-init-rc.sh"
[ -f "$VALIDATOR" ] || die "missing init rc validator: $VALIDATOR"
POLICY_FILE=""
if img_has /system/etc/selinux/plat_sepolicy.cil; then
  debugfs -R "cat /system/etc/selinux/plat_sepolicy.cil" "$RAW" > "$WORK/plat_sepolicy.cil" 2>/dev/null || true
  if [ -s "$WORK/plat_sepolicy.cil" ]; then
    POLICY_FILE="$WORK/plat_sepolicy.cil"
  fi
fi
validate_rc_in_image() {
  local rc_path="$1" rc_out="$WORK/rc-check.rc"
  debugfs -R "cat $rc_path" "$RAW" > "$rc_out" 2>/dev/null || die "could not read $rc_path"
  if [ -n "$POLICY_FILE" ]; then
    bash "$VALIDATOR" --sepolicy "$POLICY_FILE" "$rc_out" >/dev/null \
      || die "$rc_path failed init rc validation (top-level setenv or missing/invalid seclabel)"
  else
    bash "$VALIDATOR" "$rc_out" >/dev/null \
      || die "$rc_path failed init rc validation (top-level setenv or missing/invalid seclabel)"
  fi
}
validate_rc_in_image "$INIT_RC"
if img_has /system/etc/init/init.overpulse.rc; then
  validate_rc_in_image /system/etc/init/init.overpulse.rc
fi
if img_has /system/bin/sh; then
  if ! debugfs -R "ea_list /system/bin/sh" "$RAW" 2>/dev/null | grep -q 'security.selinux.*shell_exec'; then
    die "/system/bin/sh is not labeled shell_exec (overpulse services need seclabel u:r:shell:s0)"
  fi
fi
for label_path in "$PROP_PATH" "$INIT_RC" "$BOOT_HOOK"; do
  if ! debugfs -R "ea_list $label_path" "$RAW" 2>/dev/null | grep -q 'security.selinux.*system_file'; then
    die "missing SELinux system_file label on $label_path (SELinux blocks unlabeled system files)"
  fi
done

note "PASS: AndVM-compatible Overpulse OS image"
note "  image: $IMAGE"
note "  layout: $LAYOUT"
note "  filesystem: ext4"
note "  ABI: $ABI_SOURCE"
note "  Android SDK: $SDK (Android 10-17 supported by AndVM)"
note "  Overpulse init: $INIT_RC"
