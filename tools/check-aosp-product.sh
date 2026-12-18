#!/usr/bin/env bash
# Check that the AOSP product makefile only lists real Overpulse files and
# that tools/build-aosp.sh stages them. Catches typos before a long build.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
MK="$REPO/device/overpulse/arm64/overpulse_arm64.mk"
BUILD="$REPO/tools/build-aosp.sh"

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
[ -f "$MK" ] || fail "missing $MK"
[ -f "$BUILD" ] || fail "missing $BUILD"
[ -f "$REPO/device/overpulse/arm64/AndroidProducts.mk" ] || fail "missing AndroidProducts.mk"
[ -f "$REPO/device/overpulse/arm64/BoardConfig.mk" ] || fail "missing BoardConfig.mk"
[ -f "$REPO/device/overpulse/arm64/overpulse.rc" ] || fail "missing overpulse.rc"

grep -q 'overpulse_arm64.mk' "$REPO/device/overpulse/arm64/AndroidProducts.mk" \
  || fail "AndroidProducts.mk does not list overpulse_arm64.mk"
grep -q '^service overpulse /system/bin/sh /system/opt/overpulse-os/boot-hook.sh$' \
  "$REPO/device/overpulse/arm64/overpulse.rc" || fail "overpulse.rc service line is wrong"
grep -q '^service overpulse-tier /system/bin/sh /system/opt/overpulse-os/overpulse-tier-early.sh$' \
  "$REPO/device/overpulse/arm64/overpulse.rc" || fail "overpulse.rc early tier service line is wrong"
grep -q 'overpulse.rc:\$(TARGET_COPY_OUT_SYSTEM)/etc/init/overpulse.rc' "$MK" \
  || fail "product mk does not install overpulse.rc into /system/etc/init"

count=0
while IFS= read -r rel; do
  [ -n "$rel" ] || continue
  case "$rel" in
    overpulse.rc) src="$REPO/device/overpulse/arm64/overpulse.rc" ;;
    overpulse-os/overpulse-hub-ui) src="$REPO/bin/overpulse-hub-ui" ;;
    overpulse-os/overpulse-hub-scan) src="$REPO/bin/overpulse-hub-scan" ;;
    overpulse-os/overpulse-supervisor) src="$REPO/bin/overpulse-supervisor" ;;
    overpulse-os/hub-ui/*) src="$REPO/hub-ui/${rel#overpulse-os/hub-ui/}" ;;
    overpulse-os/*) src="$REPO/${rel#overpulse-os/}" ;;
    *) fail "unknown prebuilt path in product mk: $rel" ;;
  esac
  [ -f "$src" ] || fail "product mk needs missing repo file: $rel -> $src"
  if [ "$rel" != "overpulse.rc" ]; then
    base="${src#"$REPO"/}"
    grep -qF "$base" "$BUILD" || fail "tools/build-aosp.sh does not stage $base (needed for $rel)"
  else
    grep -qF 'overpulse.rc' "$BUILD" || fail "tools/build-aosp.sh does not stage overpulse.rc"
  fi
  count=$((count + 1))
done < <(grep -o '\$(LOCAL_PATH)/prebuilt/[^:]*' "$MK" | sed 's#\$(LOCAL_PATH)/prebuilt/##' | sort -u)

[ "$count" -ge 20 ] || fail "only $count prebuilt files listed in product mk; expected at least 20"
echo "ok    AOSP product tree references $count real files and stages them"
