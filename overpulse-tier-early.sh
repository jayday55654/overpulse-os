#!/system/bin/sh
# Early-boot adaptive graphics profile for Overpulse OS.
# Runs from the Android init rc on devices that support root init scripts.
# Chooses Eco / Balanced / Turbo from Android version, RAM, and CPU cores.

MEMINFO="${OVERPULSE_MEMINFO:-/proc/meminfo}"
MEM_KB=$(awk '/MemTotal:/ {print $2}' "$MEMINFO" 2>/dev/null || echo 0)
SDK_VER=$(getprop ro.build.version.sdk 2>/dev/null || echo 0)
CORES=$(nproc 2>/dev/null || echo 1)

case "$MEM_KB" in ''|*[!0-9]*) MEM_KB=0 ;; esac
case "$SDK_VER" in ''|*[!0-9]*) SDK_VER=0 ;; esac
case "$CORES" in ''|*[!0-9]*) CORES=1 ;; esac

if [ "$SDK_VER" -lt 29 ] || [ "$MEM_KB" -lt 3000000 ] || [ "$CORES" -le 4 ]; then
  # Eco: older/low-RAM phones. No aggressive SurfaceFlinger tuning.
  setprop debug.hwui.renderer skiagl
  setprop debug.renderengine.backend skiagl
  setprop debug.sf.latch_unsignaled 0
  setprop debug.sf.auto_latch_unsignaled 0
  setprop debug.sf.disable_backpressure 0
  setprop debug.overpulse.profile eco
  setprop debug.overpulse.low_power 1
elif [ "$SDK_VER" -ge 33 ] && [ "$MEM_KB" -ge 6000000 ] && [ "$CORES" -ge 6 ]; then
  # Turbo: newer phones with Android 13+, >= 6 GB RAM, and 6+ cores.
  setprop debug.hwui.renderer skiavk
  setprop debug.renderengine.backend skiavkthreaded
  setprop debug.sf.latch_unsignaled 1
  setprop debug.sf.auto_latch_unsignaled 1
  setprop debug.sf.disable_backpressure 1
  setprop debug.overpulse.profile turbo
  setprop debug.overpulse.low_power 0
else
  # Balanced: safe default for moderate phones.
  setprop debug.hwui.renderer skiagl
  setprop debug.sf.latch_unsignaled 1
  setprop debug.sf.auto_latch_unsignaled 0
  setprop debug.sf.disable_backpressure 0
  setprop debug.overpulse.profile balanced
  setprop debug.overpulse.low_power 0
fi
