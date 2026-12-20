#!/usr/bin/env bash
# Apply safe OVERPULSE identity properties to an Android system image.
#
# Only identity and display properties are changed. The GSI fingerprint,
# build id, device codename, ABI and Treble props stay unchanged so the
# image keeps booting as a TrebleDroid GSI.
#
# Usage: tools/brand-overpulse-image.sh <raw-ext4-image>
set -euo pipefail

IMG="${1:-}"
die() { printf 'brand-overpulse-image: %s\n' "$*" >&2; exit 1; }

if [ -z "$IMG" ] || [ ! -f "$IMG" ]; then
  echo "usage: $0 <raw-ext4-image>" >&2
  exit 2
fi
for t in debugfs blkid e2fsck python3; do
  command -v "$t" >/dev/null 2>&1 || die "missing tool: $t"
done
[ "$(blkid -o value -s TYPE "$IMG" 2>/dev/null || true)" = "ext4" ] \
  || die "image is not a raw ext4 filesystem: $IMG"

img_has() {
  debugfs -R "stat $1" "$IMG" 2>/dev/null | grep -q '^Inode:'
}

if img_has /system/build.prop; then
  PROP_PATH="/system/build.prop"
elif img_has /build.prop; then
  PROP_PATH="/build.prop"
else
  echo "brand-overpulse-image: no build.prop in image; skipping (non-Android image)"
  exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
SELINUX_VALUE="$WORK/selinux_system_file"
printf 'u:object_r:system_file:s0\0' > "$SELINUX_VALUE"

debugfs -R "cat $PROP_PATH" "$IMG" > "$WORK/build.prop" 2>/dev/null || true
[ -s "$WORK/build.prop" ] || die "could not read $PROP_PATH from image"

python3 - "$WORK/build.prop" "$WORK/build.prop.new" <<'PYEOF'
import sys

src, dst = sys.argv[1], sys.argv[2]
updates = {
    "ro.product.brand": "OVERPULSE",
    "ro.product.manufacturer": "OVERPULSE",
    "ro.product.model": "OVERPULSE Gaming OS v2.6",
    "ro.product.name": "overpulse_arm64",
    "ro.product.system.brand": "OVERPULSE",
    "ro.product.system.manufacturer": "OVERPULSE",
    "ro.product.system.model": "OVERPULSE Gaming OS v2.6",
    "ro.product.system.name": "overpulse_arm64",
    "ro.build.display.id": "OVERPULSE_OS_2.6_A18_ARM64",
    "ro.build.description": "OVERPULSE Gaming OS v2.6 Android 18 Beta ARM64",
    "ro.overpulse.version": "2.6",
    "ro.overpulse.base": "Android 18 Beta ARM64 GSI",
    "ro.overpulse.edition": "GAMING OS",
    "ro.overpulse.arch": "ARM64",
    "ro.overpulse.brand": "OVERPULSE",
    "ro.overpulse.device": "overpulse_arm64",
}

with open(src, encoding="utf-8", errors="replace") as fh:
    lines = fh.read().splitlines()

seen = set()
out = []
for line in lines:
    stripped = line.lstrip()
    if "=" in line and not stripped.startswith("#"):
        key = line.split("=", 1)[0].strip()
        if key in updates:
            if key in seen:
                continue
            out.append(key + "=" + updates[key])
            seen.add(key)
            continue
    out.append(line)

missing = [k for k in updates if k not in seen]
if missing:
    if out and out[-1].strip():
        out.append("")
    out.append("# Overpulse OS identity")
    for key in updates:
        if key not in seen:
            out.append(key + "=" + updates[key])

with open(dst, "w", encoding="utf-8", newline="\n") as fh:
    fh.write("\n".join(out) + "\n")
PYEOF

# Remove the old file first. GSI images use ext4 shared_blocks, so repair
# shared block references before writing the new file.
debugfs -w -R "rm $PROP_PATH" "$IMG" >/dev/null 2>&1 || true
e2fsck -fy "$IMG" >/dev/null 2>&1 || true
e2fsck -fn "$IMG" >/dev/null 2>&1 || die "e2fsck check failed after removing old build.prop"

debugfs -w -R "write $WORK/build.prop.new $PROP_PATH" "$IMG" >/dev/null 2>&1 || true
img_has "$PROP_PATH" || die "could not write branded build.prop: $PROP_PATH"
debugfs -w -R "sif $PROP_PATH mode 0100600" "$IMG" >/dev/null 2>&1 || true
debugfs -w -R "ea_set -f $SELINUX_VALUE $PROP_PATH security.selinux" "$IMG" >/dev/null 2>&1 || true
if ! debugfs -R "ea_list $PROP_PATH" "$IMG" 2>/dev/null | grep -q 'security.selinux.*system_file'; then
  die "branded build.prop is missing the SELinux system_file label: $PROP_PATH"
fi
if ! debugfs -R "cat $PROP_PATH" "$IMG" 2>/dev/null | cmp -s - "$WORK/build.prop.new"; then
  die "branded build.prop content does not match after write"
fi

for want in \
  "ro.product.brand=OVERPULSE" \
  "ro.product.system.brand=OVERPULSE" \
  "ro.product.model=OVERPULSE Gaming OS v2.6" \
  "ro.build.display.id=OVERPULSE_OS_2.6_A18_ARM64" \
  "ro.overpulse.version=2.6" \
  "ro.overpulse.base=Android 18 Beta ARM64 GSI" \
  "ro.overpulse.edition=GAMING OS"; do
  grep -qxF "$want" "$WORK/build.prop.new" || die "missing property: $want"
done

e2fsck -fn "$IMG" >/dev/null 2>&1 || die "e2fsck check failed after branding"

echo "brand-overpulse-image: updated $PROP_PATH"
echo "brand-overpulse-image: brand=OVERPULSE edition=GAMING OS version=2.6 base=Android 18 Beta GSI"
