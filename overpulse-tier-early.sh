#!/system/bin/sh
# Early-boot adaptive graphics profile for Overpulse OS.
# Runs from the Android init rc on devices that support root init scripts.
# It picks a safe profile for older phones and a faster Vulkan profile for
# newer phones with Android 13+ and at least 6 GB RAM.

MEMINFO="${OVERPULSE_MEMINFO:-/proc/meminfo}"
MEM_KB=$(awk '/MemTotal:/ {print $2}' "$MEMINFO" 2>/dev/null || echo 0)
SDK_VER=$(getprop ro.build.version.sdk 2>/dev/null || echo 0)

case "$MEM_KB" in ''|*[!0-9]*) MEM_KB=0 ;; esac
case "$SDK_VER" in ''|*[!0-9]*) SDK_VER=0 ;; esac

# Android 13+ (SDK 33+) and >= 6 GB RAM (~6,000,000 kB): performance profile.
if [ "$SDK_VER" -ge 33 ] && [ "$MEM_KB" -ge 6000000 ]; then
  setprop debug.hwui.renderer skiavk
  setprop debug.renderengine.backend skiavkthreaded
  setprop debug.sf.latch_unsignaled 1
  setprop debug.sf.auto_latch_unsignaled 1
  setprop debug.sf.disable_backpressure 1
else
  setprop debug.hwui.renderer skiagl
  setprop debug.sf.latch_unsignaled 1
  setprop debug.sf.auto_latch_unsignaled 0
  setprop debug.sf.disable_backpressure 0
fi
