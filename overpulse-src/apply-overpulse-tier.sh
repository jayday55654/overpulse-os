#!/usr/bin/env bash
# Apply an Overpulse graphics profile to an Android build.prop file.
# Usage: bash apply-overpulse-tier.sh /path/to/system/build.prop [eco|balanced|turbo|universal|performance]
set -euo pipefail

PROP_FILE="${1:-./system/build.prop}"
MODE="${2:-balanced}" # eco (low power) | balanced (safe default) | turbo (newer GPUs) | universal/performance aliases

if [ ! -f "$PROP_FILE" ]; then
  echo "ERROR: Property file not found: $PROP_FILE" >&2
  echo "Usage: bash apply-overpulse-tier.sh /path/to/system/build.prop [eco|balanced|turbo|universal|performance]" >&2
  exit 1
fi

case "$MODE" in
  eco|balanced|turbo|universal|performance) ;;
  *)
    echo "ERROR: Unknown mode: $MODE" >&2
    echo "Usage: bash apply-overpulse-tier.sh /path/to/system/build.prop [eco|balanced|turbo|universal|performance]" >&2
    exit 2
    ;;
esac

# Keep the first backup so the original file is never lost on repeated runs.
if [ ! -f "${PROP_FILE}.bak" ]; then
  cp "$PROP_FILE" "${PROP_FILE}.bak"
fi

set_prop() {
  local key="$1"
  local val="$2"
  if grep -qE "^${key}=" "$PROP_FILE"; then
    sed -i "s|^${key}=.*|${key}=${val}|" "$PROP_FILE"
  else
    printf '\n%s=%s\n' "$key" "$val" >> "$PROP_FILE"
  fi
}

case "$MODE" in
  eco)
    # Low-power profile for older phones or constrained VMs.
    set_prop "debug.hwui.renderer" "skiagl"
    set_prop "debug.renderengine.backend" "skiagl"
    set_prop "debug.sf.latch_unsignaled" "0"
    set_prop "debug.sf.auto_latch_unsignaled" "0"
    set_prop "debug.sf.disable_backpressure" "0"
    set_prop "ro.surface_flinger.use_content_detection_for_refresh_rate" "true"
    set_prop "debug.overpulse.profile" "eco"
    set_prop "debug.overpulse.low_power" "1"
    ;;
  balanced|universal)
    # Balanced profile meant to boot reliably across both newer and older phones.
    set_prop "debug.hwui.renderer" "skiagl"
    set_prop "debug.renderengine.backend" "skiagl"
    set_prop "debug.sf.latch_unsignaled" "1"
    set_prop "debug.sf.auto_latch_unsignaled" "0"
    set_prop "debug.sf.disable_backpressure" "0"
    set_prop "ro.surface_flinger.use_content_detection_for_refresh_rate" "true"
    set_prop "debug.overpulse.profile" "balanced"
    set_prop "debug.overpulse.low_power" "0"
    ;;
  turbo|performance)
    # Aggressive profile aimed at newer devices with strong Vulkan drivers.
    set_prop "debug.hwui.renderer" "skiavk"
    set_prop "debug.renderengine.backend" "skiavkthreaded"
    set_prop "debug.sf.latch_unsignaled" "1"
    set_prop "debug.sf.auto_latch_unsignaled" "1"
    set_prop "debug.sf.disable_backpressure" "1"
    set_prop "ro.surface_flinger.use_content_detection_for_refresh_rate" "false"
    set_prop "debug.overpulse.profile" "turbo"
    set_prop "debug.overpulse.low_power" "0"
    ;;
esac

echo "Applied [$MODE] Overpulse graphics profile to $PROP_FILE (backup: ${PROP_FILE}.bak)"
grep -E "^(debug\.hwui\.renderer|debug\.renderengine\.backend|debug\.sf\.(latch_unsignaled|auto_latch_unsignaled|disable_backpressure)|ro\.surface_flinger\.use_content_detection_for_refresh_rate|debug\.overpulse\.(profile|low_power))=" "$PROP_FILE" || true
