#!/usr/bin/env bash
# Overpulse OS v2.4.0 (AICore engine) - aicore-android.sh - Android user-space (Termux) edition
# Zero root, zero flashing, zero changes to the main Android OS.
# Lives in $HOME and $PREFIX/tmp. Optional: termux-api for battery/wake-lock.
AICORE_VERSION="2.4.0"
AICORE_EDITION="android"
HEAT_LIMIT=70

plat_tmp() {
  if [ -n "${AICORE_TMP:-}" ]; then echo "$AICORE_TMP"
  elif [ -n "${PREFIX:-}" ] && [ -d "$PREFIX/tmp" ]; then echo "$PREFIX/tmp/aicore"
  else echo "${TMPDIR:-/tmp}/aicore-$(id -u)"; fi
}
plat_bin_dir() { if [ -n "${PREFIX:-}" ] && [ -d "$PREFIX/bin" ]; then echo "$PREFIX/bin"; else echo "$HOME/.local/bin"; fi; }
plat_wake_on()  { command -v termux-wake-lock   >/dev/null 2>&1 && termux-wake-lock   2>/dev/null; return 0; }
plat_wake_off() { command -v termux-wake-unlock >/dev/null 2>&1 && termux-wake-unlock 2>/dev/null; return 0; }
plat_battery() {
  local b=""
  if command -v termux-battery-status >/dev/null 2>&1; then
    b=$(timeout 3 termux-battery-status 2>/dev/null | grep -o '"percentage": *[0-9]*' | grep -o '[0-9]*$')
  fi
  [ -n "$b" ] || b=$(cat /sys/class/power_supply/battery/capacity 2>/dev/null)
  echo "${b:-n/a}"
}
plat_hal() {
  local p
  echo "termux=${TERMUX_VERSION:-unknown}"
  echo "prefix=${PREFIX:-none}"
  if command -v getprop >/dev/null 2>&1; then
    for p in ro.product.model ro.build.version.release ro.build.version.sdk ro.product.cpu.abi ro.board.platform; do
      echo "${p//./_}=$(getprop "$p" 2>/dev/null)"
    done
  fi
}

# ---- cross86 (x86/x86-64 -> ARM64 translator, user-space) ----
c86_loader() {
  local d="$AH/cross86" l=""
  if [ -x "$d/loader-linux" ]; then l="$d/loader-linux"
  elif [ -x "$BIN/loader-linux" ]; then l="$BIN/loader-linux"
  else l=$(command -v loader-linux 2>/dev/null || true); fi
  echo "$l"
}
plat_cmd_cross86_info() {
  local d="$AH/cross86"
  say "=== cross86 user-space status (ARM64, no root) ==="
  say "source      : https://github.com/asLody/cross86"
  say "runtime dir : $d"
  say "loader-linux: $([ -n "$(c86_loader)" ] && echo found || echo missing)"
  say "arm64ec.dll : $([ -f "$d/cross86-arm64ec.dll" ] && echo found || echo missing)"
  say "wow64.dll   : $([ -f "$d/cross86-wow64.dll" ] && echo found || echo missing)"
}
plat_cmd_cross86_run() {
  [ $# -ge 1 ] || die "usage: cross86-run <x86_64_binary> [args...]"
  local l; l=$(c86_loader); [ -n "$l" ] || die "loader-linux not found in $AH/cross86 or $BIN; place your built ARM64 loader there"
  exec bash "$SELF" autopilot cross86 -- "$l" "$@"
}

# GPU class decides which graphics stack is worth recommending (Turnip is Adreno-only)
plat_gpu_class() {
  local vk soc
  vk=$(getprop ro.hardware.vulkan 2>/dev/null | tr 'A-Z' 'a-z'); soc=$(getprop ro.soc.manufacturer 2>/dev/null | tr 'A-Z' 'a-z')
  case "$vk:$soc" in
    adreno*:*|*:qualcomm*) echo adreno;;
    *mali*:*|*:mediatek*|*:samsung*|*:google*|*:exynos*) echo mali_or_other;;
    *) echo unknown;;
  esac
}

# ============================ CORE ============================
set -u
umask 077
AH="${AICORE_HOME:-$HOME/.aicore}"
TMPD="$(plat_tmp)"
LOGD="$AH/logs"; STD="$AH/state"; PRD="$AH/profiles"; INP="$AH/input"; STO="$AH/store"
SHD="$AH/shaders"; PFX="$AH/prefixes"; HUB="$AH/hub"; SNP="$AH/snapshots"; RPT="$AH/reports"; CLD="$AH/cloud"; BIN="$AH/bin"
CONF="$AH/aicore.conf"; FAVS="$AH/favs.txt"
mkdir -p "$LOGD" "$STD" "$PRD" "$INP" "$STO" "$HUB" "$SNP" "$RPT" "$CLD" "$BIN" "$TMPD" "$SHD" "$PFX" "$AH/cross86"
SELF="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")"

log()  { printf '%s %s\n' "$(date '+%F %T')" "$*" >>"$LOGD/aicore.log" 2>/dev/null; }
say()  { printf '%s\n' "$*"; }
warn() { printf 'aicore: %s\n' "$*" >&2; log "WARN $*"; }
die()  { printf 'aicore: %s\n' "$*" >&2; log "ERR $*"; exit 1; }
is_uint()    { case "${1:-}" in ''|*[!0-9]*) return 1;; esac; return 0; }
valid_name() { [[ "${1:-}" =~ ^[A-Za-z0-9_-]{1,32}$ ]]; }
heavy_guard(){ [ -z "${AICORE_GAME_ACTIVE:-}" ] || die "heavy work is blocked while a game is active"; }

case "$SELF" in /sdcard/*|/storage/*|/mnt/sdcard/*) warn "script is on shared storage (no execute permission there); move it to \$HOME";; esac
[ "$(id -u)" = 0 ] && warn "running as root is never needed; Overpulse OS is user-space only"

# key=value files (config, hub state)
kv_get() { local v; v=$(grep -m1 "^$2=" "$1" 2>/dev/null | cut -d= -f2-); echo "${v:-${3:-}}"; }
kv_set() { local t="$1.tmp.$$"; { grep -v "^$2=" "$1" 2>/dev/null; echo "$2=$3"; } >"$t"; mv "$t" "$1"; }
cfg_get() { kv_get "$CONF" "$@"; }
cfg_set() { kv_set "$CONF" "$@"; }

FAST="${AICORE_FAST_SECS:-$(cfg_get FAST_SECS 15)}"; is_uint "$FAST" || FAST=15

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
  elif command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | cut -d' ' -f1
  else openssl dgst -sha256 "$1" | awk '{print $NF}'; fi
}

# ---------- system probes (cheap, /proc and /sys only) ----------
mem_avail_kb() { awk '/^MemAvailable:/{print $2}' /proc/meminfo 2>/dev/null; }
mem_total_kb() { awk '/^MemTotal:/{print $2}' /proc/meminfo 2>/dev/null; }
free_kb()      { df -Pk "$AH" 2>/dev/null | awk 'NR==2{print $4}'; }
ext_cache_dirs() { printf '%s\n' "$HOME/.cache/box64" "$HOME/.fex-emu/Cache" "$HOME/.fex-emu/cache"; }
used_kb()      { local t d; t=$(du -sk "$AH" 2>/dev/null | cut -f1); t=${t:-0}
                 while read -r d; do [ -d "$d" ] && t=$((t + $(du -sk "$d" 2>/dev/null | cut -f1))); done < <(ext_cache_dirs); echo "$t"; }
temp_c() {
  local m=0 t f
  for f in /sys/class/thermal/thermal_zone*/temp; do
    [ -r "$f" ] || continue
    t=$(cat "$f" 2>/dev/null) || continue
    is_uint "$t" || continue
    [ "$t" -gt 1000 ] && t=$((t/1000))
    [ "$t" -gt "$m" ] && m=$t
  done
  echo "$m"
}
budget_gb() { local b; b=$(cfg_get BUDGET_GB 6); case "$b" in [4-8]) echo "$b";; *) echo 6;; esac; }
pid_is_ours() {   # pid_is_ours <pid> <cmdline-pattern>: alive AND really our process (pids get reused, even across reboots)
  local pid=${1:-} pat=${2:-}
  is_uint "$pid" || return 1
  kill -0 "$pid" 2>/dev/null || return 1
  [ -r "/proc/$pid/cmdline" ] || return 0
  tr '\0' ' ' <"/proc/$pid/cmdline" 2>/dev/null | grep -q -- "$pat"
}
locks_clean() {
  local f pid
  for f in "$TMPD"/*.lock; do
    [ -f "$f" ] || continue
    pid=$(cat "$f" 2>/dev/null)
    pid_is_ours "$pid" game-launcher || rm -f "$f"
  done
  return 0
}

# ===================== SAFETY GATEKEEPER (strict allowlist) =====================
# Only these keys may ever reach a game's environment, and values are tightly validated.
GK_KEYS=" BOX64_SKIPCPU DXVK_LOG_LEVEL VKD3D_DEBUG MESA_NO_ERROR PROTON_USE_WINED3D WINE_FULLSCREEN_FSR WINE_FULLSCREEN_FSR_STRENGTH FEX_TSOENABLED AICORE_LOW_SPEC_MODE AICORE_THERMAL_GUARD AICORE_INPUT_PROFILE GAME_RES_SCALE GAME_FPS_CAP GAME_THREADS GAME_RENDERER GAME_VSYNC COMPAT_RUNNER LOW_MEM MESA_GLTHREAD WINEDEBUG INPUT_LAYOUT INPUT_DEADZONE INPUT_SENS INPUT_GAMEPAD INPUT_TOUCH_OVERLAY "
gk_ok() {
  case "$GK_KEYS" in *" $1 "*) ;; *) return 1;; esac
  [[ "$2" =~ ^[A-Za-z0-9._-]{0,32}$ ]] || return 1
  case "$1" in
    COMPAT_RUNNER) case "$2" in wine|box64|fex-emu|qemu-x86_64|none) return 0;; *) return 1;; esac;;
    GAME_RENDERER) case "$2" in gl|gles|vulkan|software) return 0;; *) return 1;; esac;;
    WINEDEBUG)     [ "$2" = "-all" ]; return;;
  esac
  return 0
}
gk_filter() {
  local f=$1 line k v
  [ -f "$f" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|\#*) continue;; esac
    k=${line%%=*}; v=${line#*=}
    if [ "$k" != "$line" ] && gk_ok "$k" "$v"; then printf '%s=%s\n' "$k" "$v"
    else log "gatekeeper: dropped '${k:0:24}'"; fi
  done <"$f"
}
# merge validated src into dst (src keys replace dst keys)
promote() {
  local src=$1 dst=$2 tmp="$2.tmp.$$" keys
  keys=$(gk_filter "$src" | cut -d= -f1 | paste -sd'|' -)
  touch "$dst"
  {
    if [ -n "$keys" ]; then grep -vE "^($keys)=" "$dst"; else cat "$dst"; fi
    gk_filter "$src"
  } >"$tmp"
  mv "$tmp" "$dst"
}

# ============================ HAL / CAPS / GUARD ============================
cmd_hal_detect() {
  local mt; mt=$(mem_total_kb); mt=${mt:-0}
  {
    echo "edition=$AICORE_EDITION"; echo "arch=$(uname -m)"; echo "kernel=$(uname -r)"
    echo "cores=$(nproc 2>/dev/null || echo 1)"; echo "mem_total_mb=$((mt/1024))"
    echo "gpu_class=$(plat_gpu_class)"
    plat_hal
  } | tee "$STD/hal.env"
}

cmd_caps_check() {
  local t n; : >"$STD/caps.env"
  for t in curl python3 tar sha256sum wine proton vulkaninfo FEX loader-linux box64 fex-emu qemu-x86_64 proot tailscale termux-battery-status termux-wake-lock xdg-open termux-open; do
    n=$(printf '%s' "$t" | tr -c 'A-Za-z0-9' '_')
    if command -v "$t" >/dev/null 2>&1; then printf 'have     %s\n' "$t"; echo "CAP_$n=1" >>"$STD/caps.env"
    else printf 'missing  %s\n' "$t"; echo "CAP_$n=0" >>"$STD/caps.env"; fi
  done
  command -v tar >/dev/null 2>&1 || { warn "tar is required for snapshots"; return 1; }
  recommend_path
  return 0
}
# Best-suited stack for this OS and GPU (advice only; nothing is installed or changed)
recommend_path() {
  local gc host; gc=$(plat_gpu_class); host=$(uname -m); say ""; say "best path for this device (gpu: $gc, cpu: $host):"
  if [ "$AICORE_EDITION" = android ]; then
    case "$gc" in
      adreno) say "  1. GameNative (Proton + FEX) or Winlator v11 (Wine + Box64 + Turnip): Turnip drivers suit Snapdragon/Adreno";;
      mali_or_other) say "  1. GameNative or Winlator using the SYSTEM GPU driver (Turnip is Adreno-only; avoid it on Mali/Tensor/Exynos/MediaTek)";;
      *) say "  1. GameNative or Winlator v11; try the system driver first, Turnip only if the phone has an Adreno GPU";;
    esac
    say "  2. Termux alone has no direct GPU path: keep Overpulse OS here for profiles, storage budget, cloud and crash-retry logic"
    say "  3. Translators: FEX (Proton/Valve-backed) or Box64 0.4.x; cross86 for the Wine-on-ARM64 route"
  elif [ "$host" = aarch64 ] || [ "$host" = arm64 ]; then
    say "  1. ARM64 Linux: FEX (Proton/Wine) or Box64, with the native Mesa Vulkan driver"
  else
    say "  1. x86_64 PC: no translator needed; use Proton/Wine + DXVK/VKD3D with the vendor Vulkan driver ($gc)"
  fi
  [ "$AICORE_EDITION" = android ] && android_tips
  return 0
}
android_tips() {
  say ""; say "reliability tips (common Termux mistakes; Overpulse OS never changes Android settings for you):"
  say "  - Install Termux from F-Droid or GitHub, not the old Google Play build"
  say "  - Settings > Apps > Termux > Battery > Unrestricted, and tap 'Acquire wakelock' in the Termux notification"
  say "  - Keep scripts in \$HOME, never /sdcard or /storage (no execute permission there); copy files with Unix line endings"
  local sdk; sdk=$(getprop ro.build.version.sdk 2>/dev/null)
  if is_uint "$sdk" && [ "$sdk" -ge 31 ]; then
    say "  - Android 12+ may kill Termux background jobs (signal 9 / exit 137). Optional fix you run yourself over Wireless debugging:"
    say "      adb shell settings put global settings_enable_monitor_phantom_procs false"
    say "    undo with the same command ending in 'true'. Skip it if you only play games in the foreground."
  fi
}

# exit: 0 ok, 2 disk critically low, 3 too hot
cmd_sys_guard() {
  local rc=0 fk av t used lim
  locks_clean
  fk=$(free_kb); av=$(mem_avail_kb); t=$(temp_c); used=$(used_kb)
  lim=$(( $(budget_gb) * 1024 * 1024 ))
  say "free_disk_mb=$(( ${fk:-0} / 1024 )) ram_avail_mb=$(( ${av:-0} / 1024 )) temp_c=$t store_used_mb=$(( ${used:-0} / 1024 )) budget_gb=$(budget_gb)"
  [ "$(id -u)" = 0 ] && say "WARN running as root (not needed)"
  [ "${used:-0}" -gt "$lim" ] && say "WARN over storage budget: run 'budget enforce'"
  [ "${av:-999999}" -lt 300000 ] && say "WARN very low free RAM"
  if [ "${fk:-0}" -lt 262144 ]; then say "FAIL disk almost full (<256MB)"; rc=2; fi
  if [ "$t" -ge $((HEAT_LIMIT+10)) ]; then say "FAIL too hot (${t}C), let it cool down"; rc=3; fi
  [ "$rc" = 0 ] && say "sys-guard: OK"
  return $rc
}

# ============================ TRIM / BUDGET ============================
cmd_trim() {
  heavy_guard
  local cap f sz; cap=$(cfg_get LOG_CAP_KB 256); is_uint "$cap" || cap=256
  for f in "$LOGD"/*.log; do
    [ -f "$f" ] || continue
    sz=$(wc -c <"$f")
    if [ "$sz" -gt $((cap*1024)) ]; then tail -c $((cap*512)) "$f" >"$f.t" && mv "$f.t" "$f"; fi
  done
  locks_clean
  find "$TMPD" -type f -mtime +1 ! -name '*.lock' -delete 2>/dev/null
  rm -f "$STD"/*.proposal
  ls -1t "$PRD"/*.rolledback.*.env 2>/dev/null | tail -n +7 | while read -r f; do rm -f "$f"; done
  ls -1t "$SNP"/*.tgz 2>/dev/null | tail -n +4 | while read -r f; do rm -f "$f"; done
  ls -1t "$RPT"/*.txt 2>/dev/null | tail -n +6 | while read -r f; do rm -f "$f"; done
  say "trim: done (log cap ${cap}KB)"
}

cmd_budget() {
  local a=${1:-show}; shift || true
  local lim_kb used; lim_kb=$(( $(budget_gb) * 1024 * 1024 )); used=$(used_kb)
  case "$a" in
    show)  say "budget_gb=$(budget_gb)"; say "used_mb=$(( ${used:-0} / 1024 ))"; say "limit_mb=$(( lim_kb / 1024 ))";;
    set)   is_uint "${1:-}" && [ "$1" -ge 4 ] && [ "$1" -le 8 ] || die "budget must be a whole number from 4 to 8 (GB)"
           cfg_set BUDGET_GB "$1"; say "budget set to $1 GB";;
    check) if [ "${used:-0}" -gt "$lim_kb" ]; then say "OVER budget ($(( used/1024 ))MB of $(( lim_kb/1024 ))MB)"; return 1; fi
           say "within budget ($(( used/1024 ))MB of $(( lim_kb/1024 ))MB)";;
    enforce)
           heavy_guard; cmd_trim >/dev/null
           used=$(used_kb); local f d
           if [ "$used" -gt "$lim_kb" ]; then while read -r d; do [ -d "$d" ] && rm -rf "${d:?}"/* 2>/dev/null; done < <(ext_cache_dirs); used=$(used_kb); fi
           for f in $(ls -1tr "$SNP"/*.tgz 2>/dev/null); do
             [ "$used" -gt "$lim_kb" ] || break; rm -f "$f"; used=$(used_kb); done
           for f in $(find "$STO" -type f 2>/dev/null | xargs ls -1tr 2>/dev/null); do
             [ "$used" -gt "$lim_kb" ] || break; rm -f "$f"; used=$(used_kb); done
           if [ "$used" -gt "$lim_kb" ]; then
             say "still over budget; your own cloud files (photos/saves/files) are never auto-deleted - remove some by hand"; return 1; fi
           say "budget enforced: $(( used/1024 ))MB used";;
    *) die "usage: budget show|set 4-8|check|enforce";;
  esac
}

# ============================ FAVS / INPUT ============================
fav_cmd() { grep -m1 "^$1|" "$FAVS" 2>/dev/null | cut -d'|' -f2-; }
cmd_favs() {
  local a=${1:-list}; shift || true; touch "$FAVS"
  case "$a" in
    list) cat "$FAVS";;
    add)  local n=${1:-}; shift || true; valid_name "$n" || die "usage: favs add <name> <command...>"
          [ "$#" -gt 0 ] || die "missing command"
          case "$*" in *'|'*|*$'\n'*) die "command may not contain | or newlines (use a wrapper script)";; esac
          { grep -v "^$n|" "$FAVS"; echo "$n|$*"; } >"$FAVS.t"; mv "$FAVS.t" "$FAVS"; say "added $n";;
    rm)   valid_name "${1:-}" || die "usage: favs rm <name>"
          grep -v "^$1|" "$FAVS" >"$FAVS.t"; mv "$FAVS.t" "$FAVS"; say "removed $1";;
    run)  valid_name "${1:-}" || die "usage: favs run <name>"; exec bash "$SELF" game-launcher "$1";;
    *) die "usage: favs list|add|rm|run";;
  esac
}

cmd_input_profile() {
  local a=${1:-list}; shift || true
  case "$a" in
    list) ls -1 "$INP" 2>/dev/null | sed 's/\.env$//';;
    show) valid_name "${1:-}" || die "usage: input-profile show <game>"; cat "$INP/$1.env" 2>/dev/null;;
    reset) valid_name "${1:-}" || die "usage: input-profile reset <game>"; rm -f "$INP/$1.env"; say "reset $1";;
    set)  local g=${1:-}; shift || true; valid_name "$g" || die "usage: input-profile set <game> INPUT_KEY=value ..."
          local kv k v tmp="$TMPD/in.$$"; : >"$tmp"
          for kv in "$@"; do
            k=${kv%%=*}; v=${kv#*=}
            case "$k" in INPUT_*) ;; *) rm -f "$tmp"; die "only INPUT_* keys allowed: $k";; esac
            gk_ok "$k" "$v" || { rm -f "$tmp"; die "rejected by gatekeeper: $k=$v"; }
            echo "$k=$v" >>"$tmp"
          done
          promote "$tmp" "$INP/$g.env"; rm -f "$tmp"; say "input profile updated for $g";;
    *) die "usage: input-profile list|show|set|reset";;
  esac
}

# ============================ VIRTUAL NPU ROUTER ============================
# Out-of-band: runs only before launch or after an early non-zero exit. Refuses inside a game session.
prop_add() { printf '%s=%s\n' "$1" "$2" >>"$PROP"; }
elf_arch() {
  local f=$1 m
  [ -f "$f" ] || f=$(command -v "$f" 2>/dev/null) || return 0
  [ -f "$f" ] || return 0
  [ "$(head -c4 "$f" 2>/dev/null | od -An -c | tr -d ' ')" = '177ELF' ] || return 0
  m=$(od -An -tu1 -j18 -N1 "$f" 2>/dev/null | tr -d ' ')
  case "$m" in 62) echo x86_64;; 183) echo aarch64;; 3) echo x86;; 40) echo arm;; esac
}
default_renderer() { if [ "$AICORE_EDITION" = android ]; then echo gles; else echo gl; fi; }

h_crash() {   # 1 Crash Detective
  [ "$MODE" = post ] || return 0
  local lf="$LOGD/$G.log" t hint=""
  case "${RC:-1}" in 139) hint="crash-139";; 159) hint="sigsys-159";; esac
  if [ ! -f "$lf" ]; then [ -n "$hint" ] && echo "$hint" >"$STD/$G.hint"; return 0; fi
  t=$(tail -n 200 "$lf" 2>/dev/null)
  grep -qiE 'out of memory|bad_alloc|cannot allocate' <<<"$t" && { hint="oom"; prop_add LOW_MEM 1; prop_add GAME_RES_SCALE 0.75; }
  grep -qiE 'libGL|GLX|EGL|vulkan|VK_ERROR|DRI|GLSL' <<<"$t" && { hint="$hint gpu"; prop_add GAME_RENDERER "$(default_renderer)"; }
  grep -qiE 'vulkan.*(failed|not supported)' <<<"$t" && prop_add PROTON_USE_WINED3D 1
  grep -qiE 'error while loading shared libraries|GLIBC_|cannot open shared object' <<<"$t" && hint="$hint missing-lib"
  grep -qiE 'segmentation fault|SIGSEGV|SIGILL|illegal instruction' <<<"$t" && hint="$hint crash"
  echo "${hint:-unknown}" >"$STD/$G.hint"; log "crash-detective $G: ${hint:-unknown}"
}
h_gfx() {     # 2 Graphics & Resolution
  local cur n mt
  cur=$(grep -m1 '^GAME_RES_SCALE=' "$PRD/$G.env" 2>/dev/null | cut -d= -f2); cur=${cur:-1.0}
  if [ "$MODE" = pre ]; then
    mt=$(mem_total_kb); mt=${mt:-0}
    if [ "$mt" -gt 0 ] && [ "$mt" -lt 7340032 ]; then prop_add AICORE_LOW_SPEC_MODE 1; fi
    if [ "$mt" -gt 0 ] && [ "$mt" -lt 3145728 ] && [ ! -s "$PRD/$G.env" ]; then prop_add GAME_RES_SCALE 0.75; prop_add GAME_FPS_CAP 30; fi
  elif grep -qE 'gpu|oom' "$STD/$G.hint" 2>/dev/null; then
    n=$(awk -v c="$cur" 'BEGIN{n=c-0.25; if(n<0.5)n=0.5; if(n<c) printf "%.2f",n}')
    [ -n "$n" ] && prop_add GAME_RES_SCALE "$n"
  fi
}
h_compat() {  # 3 Compatibility & Translation
  local first r=none c arch host; first=$(head -n1 "$STD/$G.cmd" 2>/dev/null); [ -n "$first" ] || return 0
  host=$(uname -m)
  case "${first,,}" in
    *.exe) if command -v wine >/dev/null 2>&1; then r=wine; else log "compat $G: needs wine (not found)"; fi;;
    *.apk) [ "$AICORE_EDITION" = android ] && log "compat $G: APKs cannot run in user-space Termux; install via your normal installer";;
    *) arch=$(elf_arch "$first")
       case "$host:$arch" in
         aarch64:x86_64|arm64:x86_64|armv8l:x86_64)
           for c in box64 FEX fex-emu qemu-x86_64; do command -v "$c" >/dev/null 2>&1 && { r=$c; break; }; done; [ "$r" = FEX ] && r=fex-emu
           [ "$r" = none ] && log "compat $G: x86_64 binary on ARM; install box64 or fex-emu";;
       esac;;
  esac
  if [ "$r" != none ]; then prop_add COMPAT_RUNNER "$r"; fi
  if [ "$r" = wine ] || [[ "${first,,}" == *.exe ]]; then prop_add WINEDEBUG -all; prop_add DXVK_LOG_LEVEL none; prop_add VKD3D_DEBUG none; fi
  return 0
}
h_controls() { # 4 Controls
  [ "$MODE" = pre ] || return 0
  local f="$INP/$G.env"; [ -f "$f" ] && return 0
  { echo "INPUT_LAYOUT=default"; echo "INPUT_DEADZONE=0.15"
    [ "$AICORE_EDITION" = android ] && echo "INPUT_TOUCH_OVERLAY=on"; } >"$f"
  return 0
}
h_ramheat() { # 5 RAM & Heat
  local av t; av=$(mem_avail_kb); t=$(temp_c)
  [ "${av:-999999999}" -lt 1500000 ] && { prop_add LOW_MEM 1; prop_add GAME_THREADS 2; }
  if [ "$t" -ge "$HEAT_LIMIT" ]; then prop_add GAME_FPS_CAP 30; prop_add AICORE_THERMAL_GUARD 1; prop_add WINE_FULLSCREEN_FSR 1; prop_add WINE_FULLSCREEN_FSR_STRENGTH 3; fi
  return 0
}
h_gate() {    # 6 Safety Gatekeeper: dedupe, allowlist, drop known-bad, write ONE trial profile
  local trial="$PRD/$G.trial.env" tmp="$TMPD/trial.$$" line bad
  if [ -s "$trial" ]; then log "gate $G: trial already pending"; return 0; fi
  : >"$tmp.all"
  gk_filter "$PROP" | awk -F= '{a[$1]=$0; if(!($1 in o)){o[$1]=++n; k[n]=$1}} END{for(i=1;i<=n;i++)print a[k[i]]}' >"$tmp.all"
  : >"$tmp"
  while IFS= read -r line; do
    grep -qxF "$line" "$PRD/$G".rolledback.*.env 2>/dev/null && continue
    grep -qxF "$line" "$PRD/$G.env" 2>/dev/null && continue
    echo "$line" >>"$tmp"
  done <"$tmp.all"
  if [ -s "$tmp" ]; then { echo "# trial $(date +%F_%T)"; cat "$tmp"; } >"$trial"; log "gate $G: trial queued ($(wc -l <"$tmp") settings)"; fi
  rm -f "$tmp" "$tmp.all"
}
cmd_vnput_router() {
  local mode=${1:-}; shift || true
  if [ "$mode" = gate ]; then [ -n "${1:-}" ] || die "usage: vnput-router gate <file>"; gk_filter "$1"; return 0; fi
  [ -z "${AICORE_GAME_ACTIVE:-}" ] || die "vnput-router never runs inside the frame loop"
  case "$mode" in pre|post) ;; *) die "usage: vnput-router pre <game> | post <game> <rc> <secs> | gate <file>";; esac
  G=${1:-}; valid_name "$G" || die "bad game name"
  local rc=${2:-1} dur=${3:-0}; is_uint "$rc" || rc=1; is_uint "$dur" || dur=0
  MODE=$mode; RC=$rc; PROP="$STD/$G.proposal"; : >"$PROP"
  if [ "$mode" = post ] && { [ "$rc" -eq 0 ] || [ "$dur" -ge "$FAST" ]; }; then log "router: post skipped for $G"; return 0; fi
  h_crash; h_gfx; h_compat; h_controls; h_ramheat; h_gate
  say "vnput-router $mode $G: done"
}

# ============================ LAUNCHER / AUTOPILOT ============================
cmd_game_launcher() {
  local g=${1:-}; shift || true
  valid_name "$g" || die "usage: game-launcher <name> [-- cmd args...]"
  [ -z "${AICORE_GAME_ACTIVE:-}" ] || die "already inside a game session"
  local argv=()
  if [ "${1:-}" = "--" ]; then shift; argv=("$@"); else read -r -a argv < <(fav_cmd "$g"); fi
  [ "${#argv[@]}" -gt 0 ] || die "no command for '$g' (favs add $g <cmd...> or use: game-launcher $g -- cmd)"

  local lock="$TMPD/launch.lock"
  if [ -f "$lock" ] && pid_is_ours "$(cat "$lock" 2>/dev/null)" game-launcher; then die "another game session is active"; fi
  echo $$ >"$lock"; trap "rm -f '$lock'; plat_wake_off" EXIT

  # ---- pre-launch work (never during gameplay) ----
  cmd_trim >/dev/null 2>&1
  local rcg=0; cmd_sys_guard >/dev/null || rcg=$?
  if [ "$rcg" != 0 ] && [ "${AICORE_FORCE:-}" != 1 ]; then die "sys-guard blocked launch (rc=$rcg); run 'sys-guard' (AICORE_FORCE=1 overrides)"; fi
  printf '%s\n' "${argv[0]}" >"$STD/$g.cmd"
  cmd_vnput_router pre "$g" >/dev/null 2>&1 || true

  local stable="$PRD/$g.env" trial="$PRD/$g.trial.env" had_trial=0 f k v
  [ -s "$trial" ] && had_trial=1
  for f in "$stable" "$INP/$g.env" "$trial"; do
    while IFS='=' read -r k v; do [ -n "$k" ] && export "$k=$v"; done < <(gk_filter "$f")
  done
  mkdir -p "$SHD/$g" "$PFX/$g"; export AICORE_SHADER_DIR="$SHD/$g" AICORE_PREFIX_DIR="$PFX/$g"
  local cmd=()
  case "${COMPAT_RUNNER:-none}" in
    none|'') ;;
    *) local rb="$COMPAT_RUNNER"; [ "$rb" = fex-emu ] && command -v FEX >/dev/null 2>&1 && rb=FEX
       if command -v "$rb" >/dev/null 2>&1; then cmd=("$rb"); else warn "runner $COMPAT_RUNNER not found; running native"; fi;;
  esac
  cmd+=("${argv[@]}")

  # ---- the game: no AICore helper runs while this is alive ----
  plat_wake_on
  local t0=$SECONDS rc dur
  log "launch $g trial=$had_trial runner=${COMPAT_RUNNER:-none}"
  AICORE_GAME_ACTIVE=1 "${cmd[@]}" 2> >(tee -a "$LOGD/$g.log" >&2); rc=$?
  dur=$((SECONDS-t0)); plat_wake_off; sleep 0.3
  log "exit $g rc=$rc dur=${dur}s"
  # 130/143 = the user stopped it; 137 = killed from outside (Android low-memory or phantom-process killer). None of these say the settings were bad.
  local external=0
  case "$rc" in 130|143) external=1;; 137) external=1; echo "os-kill-137" >"$STD/$g.hint"
      say "[aicore] the game was killed from outside (signal 9). On Android 12+ this is often the background-process limit or low memory: run 'caps-check' for the fix steps";; esac

  # ---- post-run bookkeeping ----
  if [ "$had_trial" = 1 ]; then
    if [ "$external" = 1 ] && [ "$dur" -lt "$FAST" ]; then
      say "[aicore] trial profile kept for the next run (run ended by an outside stop, rc=$rc)"
    elif [ "$rc" -ne 0 ] && [ "$dur" -lt "$FAST" ]; then
      mv "$trial" "$PRD/$g.rolledback.$(date +%s).env"; say "[aicore] trial profile ROLLED BACK (failed in ${dur}s)"; log "rollback $g"
    else
      promote "$trial" "$stable"; rm -f "$trial"; say "[aicore] trial profile PROMOTED (rc=$rc, ${dur}s)"; log "promote $g"
    fi
  fi
  if [ "$rc" -ne 0 ] && [ "$dur" -lt "$FAST" ] && [ "$external" = 0 ]; then
    cmd_vnput_router post "$g" "$rc" "$dur" >/dev/null 2>&1
    [ -s "$trial" ] && say "[aicore] new trial profile queued for the next run"
  fi
  exit "$rc"
}

cmd_autopilot() {
  local g=${1:-}; shift || true
  valid_name "$g" || die "usage: autopilot <name> [-- cmd args...]"
  local n=0 rc=1 t0 dur
  while [ "$n" -lt 3 ]; do
    n=$((n+1)); t0=$SECONDS
    bash "$SELF" game-launcher "$g" "$@"; rc=$?; dur=$((SECONDS-t0))
    if [ "$rc" -eq 0 ] || [ "$dur" -ge "$FAST" ]; then say "[autopilot] finished after $n attempt(s), rc=$rc"; return "$rc"; fi
    [ -s "$PRD/$g.trial.env" ] || { say "[autopilot] no further trial profile to try (rc=$rc)"; return "$rc"; }
    say "[autopilot] early failure; retrying with trial profile ($n/3)"
  done
  return "$rc"
}

cmd_shell() {
  exec env AICORE_HOME="$AH" PATH="$BIN:$(plat_bin_dir):$PATH" PS1='(aicore) \u@\h:\w\$ ' bash --norc -i
}

# ============================ STATUS / HUD ============================
cmd_status() {
  local used g n
  used=$(used_kb)
  say "Overpulse OS $AICORE_VERSION ($AICORE_EDITION, AICore engine)   home=$AH"
  say "storage: $(( ${used:-0} / 1024 ))MB used of $(budget_gb)GB budget"
  say "logs: $(du -sk "$LOGD" 2>/dev/null | cut -f1)KB (cap $(cfg_get LOG_CAP_KB 256)KB per file)"
  say "favs: $(grep -c . "$FAVS" 2>/dev/null || echo 0)   fast-fail window: ${FAST}s"
  for g in "$PRD"/*.trial.env; do [ -f "$g" ] && { n=$(basename "$g" .trial.env); say "trial pending: $n"; }; done
  if cloud_running; then say "cloud: running"; else say "cloud: stopped"; fi
  say "hub: theme=$(kv_get "$STD/hub.env" THEME cyan) anim=$(kv_get "$STD/hub.env" ANIM scan)"
}

cmd_hud() {
  local mode=${1:-once} iv=${2:-5} i=0 used=0
  _line() { printf 'Overpulse OS %s/%s | RAM %sMB free | %sC | bat %s%% | store %sMB/%sGB' \
      "$AICORE_VERSION" "$AICORE_EDITION" "$(( $(mem_avail_kb) / 1024 ))" "$(temp_c)" "$(plat_battery)" "$(( used / 1024 ))" "$(budget_gb)"; }
  used=$(used_kb)
  if [ "$mode" = watch ]; then
    heavy_guard; is_uint "$iv" && [ "$iv" -ge 2 ] || iv=5
    while true; do
      [ $((i % 12)) = 0 ] && used=$(used_kb); i=$((i+1))
      printf '\r'; _line; printf '   '; sleep "$iv"
    done
  else _line; echo; fi
}

# ============================ STORE (free HTTPS catalog) ============================
# catalog line format:  id|name|https-url|sha256(optional)|platform(pc|android|all)
URL_RE='^https://[A-Za-z0-9./_~:%?=&+-]+$'
store_catalog() {
  local url t="$TMPD/catalog.$$"; url=$(cfg_get CATALOG_URL "")
  [ -n "$url" ] || die "no catalog set: aicore store set-url https://your-host/catalog.txt"
  curl -fsSL --proto '=https' --proto-redir '=https' --tlsv1.2 --max-time 30 --max-filesize 1048576 "$url" -o "$t" || { rm -f "$t"; die "catalog download failed"; }
  grep -vE '^[[:space:]]*(#|$)' "$t" | awk -F'|' 'NF>=5'; rm -f "$t"
}
cmd_store() {
  local a=${1:-list}; shift || true
  case "$a" in
    set-url) [[ "${1:-}" =~ $URL_RE ]] || die "catalog URL must start with https://"; cfg_set CATALOG_URL "$1"; say "catalog set";;
    list)    store_catalog | awk -F'|' -v e="$AICORE_EDITION" '$5==e||$5=="all"{printf "%-16s %-30s %s\n",$1,$2,($4==""?"(no sha256)":"sha256")}';;
    installed) ls -1 "$STO";;
    rm)      valid_name "${1:-}" || die "usage: store rm <id>"; rm -rf "${STO:?}/$1"; say "removed $1";;
    get)
      heavy_guard; local id=${1:-} line name url sha plat fn dest remain lim_kb used got
      valid_name "$id" || die "usage: store get <id>"
      line=$(store_catalog | awk -F'|' -v id="$id" '$1==id{print; exit}'); [ -n "$line" ] || die "id not in catalog"
      IFS='|' read -r _ name url sha plat <<<"$line"
      [[ "$url" =~ $URL_RE ]] || die "catalog entry has a non-HTTPS url; refusing"
      case "$plat" in all|"$AICORE_EDITION") ;; *) die "entry is for '$plat', this is the $AICORE_EDITION edition";; esac
      fn=$(basename "${url%%\?*}" | tr -cd 'A-Za-z0-9._-'); fn=${fn:-download.bin}
      lim_kb=$(( $(budget_gb) * 1024 * 1024 )); used=$(used_kb); remain=$(( (lim_kb - used) * 1024 ))
      [ "$remain" -gt 1048576 ] || die "storage budget full: run 'budget enforce'"
      dest="$STO/$id"; mkdir -p "$dest"
      curl -fSL --proto '=https' --proto-redir '=https' --tlsv1.2 --max-filesize "$remain" -o "$dest/$fn.part" "$url" || { rm -f "$dest/$fn.part"; die "download failed"; }
      if [ -n "$sha" ]; then
        got=$(sha256_of "$dest/$fn.part")
        [ "$got" = "${sha,,}" ] || { rm -f "$dest/$fn.part"; die "sha256 MISMATCH - file deleted"; }
        say "sha256 verified"
      else warn "no sha256 in catalog: file is UNVERIFIED"; fi
      mv "$dest/$fn.part" "$dest/$fn"; chmod 600 "$dest/$fn"
      say "saved: $dest/$fn  (not executable; Overpulse OS never auto-runs downloads)";;
    *) die "usage: store set-url <https-url> | list | get <id> | installed | rm <id>";;
  esac
}

# ============================ SNAPSHOT / REPORT ============================
cmd_snapshot() {
  heavy_guard
  local a=${1:-list}; shift || true
  case "$a" in
    create) local lbl=${1:-snap} out; valid_name "$lbl" || die "bad label"
            out="$SNP/$lbl-$(date +%Y%m%d-%H%M%S).tgz"
            ( cd "$AH" && tar -czf "$out" $(ls -d aicore.conf favs.txt profiles input hub 2>/dev/null) ) || die "snapshot failed"
            cmd_trim >/dev/null; say "created $out";;
    list)   ls -1t "$SNP" 2>/dev/null;;
    restore) local f=${1:-}; [ -f "$f" ] || f="$SNP/${1:-}"; [ -f "$f" ] || die "usage: snapshot restore <file>"
            if tar -tzf "$f" | grep -qE '^/|(^|/)\.\.(/|$)'; then die "unsafe paths in archive; refusing"; fi
            if tar -tvzf "$f" | cut -c1 | grep -qE '[lh]'; then die "archive contains links; refusing"; fi
            if tar -tzf "$f" | grep -vqE '^(aicore\.conf|favs\.txt|profiles|input|hub)(/|$)'; then die "unexpected content in archive; refusing"; fi
            tar -xzf "$f" -C "$AH" && say "restored $f";;
    *) die "usage: snapshot create [label] | list | restore <file>";;
  esac
}

cmd_report() {
  heavy_guard
  local f="$RPT/report-$(date +%Y%m%d-%H%M%S).txt" g
  {
    echo "== status =="; cmd_status; echo
    echo "== hal =="; cmd_hal_detect; echo
    echo "== caps =="; cmd_caps_check; echo
    echo "== sys-guard =="; cmd_sys_guard; echo
    echo "== aicore.log (tail) =="; tail -n 40 "$LOGD/aicore.log" 2>/dev/null
    for g in $(ls -1t "$LOGD"/*.log 2>/dev/null | grep -v '/aicore.log$' | head -3); do echo; echo "== $(basename "$g") (tail) =="; tail -n 20 "$g"; done
  } 2>&1 | sed "s#$HOME#~#g" | head -c 65536 >"$f"
  say "report written: $f"
}

# ============================ HUB-UI (hologram projector + Android-style home) ============================
hub_acc() { case "$1" in cyan) echo 35e6ff;; magenta) echo ff4fd8;; amber) echo ffb347;; green) echo 5dff9a;; ice) echo bfe9ff;; *) echo 35e6ff;; esac; }
hub_ansi(){ case "$1" in cyan) echo 36;; magenta) echo 35;; amber) echo 33;; green) echo 32;; *) echo 37;; esac; }
cmd_hub_ui() {
  local a=${1:-show}; shift || true; local hs="$STD/hub.env"; touch "$hs"
  local theme anim wp; theme=$(kv_get "$hs" THEME cyan); anim=$(kv_get "$hs" ANIM scan); wp=$(kv_get "$hs" WALLPAPER "")
  case "$a" in
    status) say "theme=$theme anim=$anim wallpaper=${wp:-none}";;
    set)  local kv; for kv in "$@"; do
            case "$kv" in
              theme=cyan|theme=magenta|theme=amber|theme=green|theme=ice) kv_set "$hs" THEME "${kv#*=}";;
              anim=none|anim=scan|anim=pulse|anim=flicker|anim=rotate)    kv_set "$hs" ANIM  "${kv#*=}";;
              *) die "allowed: theme=cyan|magenta|amber|green|ice  anim=none|scan|pulse|flicker|rotate";;
            esac; done; say "hub updated"; cmd_hub_ui render >/dev/null;;
    wallpaper)
      if [ "${1:-}" = clear ]; then rm -f "$HUB"/wallpaper.*; kv_set "$hs" WALLPAPER ""; cmd_hub_ui render >/dev/null; say "wallpaper cleared"; return 0; fi
      local src; src=$(readlink -f "${1:-}" 2>/dev/null); [ -f "$src" ] || die "usage: hub-ui wallpaper <image>|clear"
      case "$src" in "$HOME"/*) ;; *) die "wallpaper must be inside \$HOME";; esac
      local ext=${src##*.}; ext=${ext,,}; case "$ext" in png|jpg|jpeg|webp) ;; *) die "png/jpg/webp only";; esac
      [ "$(wc -c <"$src")" -le 5242880 ] || die "wallpaper must be 5MB or smaller"
      rm -f "$HUB"/wallpaper.*; cp "$src" "$HUB/wallpaper.$ext"; kv_set "$hs" WALLPAPER "wallpaper.$ext"; cmd_hub_ui render >/dev/null; say "wallpaper set";;
    render)
      local acc wpcss="" tiles="" n ic; acc=$(hub_acc "$theme")
      [ -n "$wp" ] && [ -f "$HUB/$wp" ] && wpcss="url($wp)"
      while IFS='|' read -r n _; do
        valid_name "$n" || continue; ic=$(printf '%s' "${n:0:1}" | tr a-z A-Z)
        tiles="$tiles<a class=\"app\" href=\"#\" title=\"aicore game-launcher $n\"><span class=\"ic\">$ic</span><span>$n</span></a>"
      done <"$FAVS"
      [ -n "$tiles" ] || tiles="<span class=\"hint\">No favorites yet: aicore favs add NAME command</span>"
      cat >"$HUB/index.html" <<HTML
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Overpulse OS Hub</title><style>
:root{--a:#$acc}*{box-sizing:border-box}
body{margin:0;min-height:100vh;font-family:system-ui,sans-serif;color:#e8faff;background:#02070d ${wpcss:+$wpcss }center/cover fixed}
.bar{display:flex;justify-content:space-between;padding:10px 16px;font-size:13px}
.proj{margin:18px auto;width:min(92vw,420px);padding:18px;border:1px solid var(--a);border-radius:22px;background:rgba(0,20,30,.5);box-shadow:0 0 24px var(--a),inset 0 0 24px rgba(255,255,255,.05);backdrop-filter:blur(6px);position:relative;overflow:hidden}
.clock{font-size:56px;text-align:center;color:var(--a);text-shadow:0 0 14px var(--a)}.date{text-align:center;opacity:.8;font-size:14px}
.grid{display:grid;grid-template-columns:repeat(4,1fr);gap:14px;margin-top:18px}
.app{display:flex;flex-direction:column;align-items:center;gap:6px;color:inherit;text-decoration:none;font-size:12px}
.ic{width:52px;height:52px;border-radius:16px;display:grid;place-items:center;font-weight:700;border:1px solid var(--a);background:rgba(0,0,0,.35);color:var(--a)}
.dock{display:flex;justify-content:space-around;margin-top:20px;padding:10px;border-radius:22px;background:rgba(255,255,255,.08);font-size:12px}
.hint{grid-column:1/-1;text-align:center;opacity:.7;font-size:12px}
.anim-scan .proj::after{content:"";position:absolute;left:0;right:0;height:40px;top:-40px;background:linear-gradient(transparent,var(--a),transparent);opacity:.18;animation:scan 4s linear infinite}
.anim-pulse .proj{animation:pulse 3s ease-in-out infinite}
.anim-flicker .clock{animation:flick 2.5s steps(1) infinite}
.anim-rotate .proj::before{content:"";position:absolute;width:260px;height:260px;left:50%;top:-40px;margin-left:-130px;border-radius:50%;border:1px dashed var(--a);opacity:.35;animation:spin 14s linear infinite}
@keyframes scan{to{top:100%}}@keyframes spin{to{transform:rotate(360deg)}}
@keyframes pulse{50%{box-shadow:0 0 44px var(--a),inset 0 0 30px rgba(255,255,255,.08)}}
@keyframes flick{0%,92%,96%{opacity:1}94%,98%{opacity:.4}}
@media (prefers-reduced-motion:reduce){*{animation:none!important}}
</style></head><body class="anim-$anim">
<div class="bar"><span>Overpulse OS $AICORE_VERSION &middot; $AICORE_EDITION</span><span id="t2"></span></div>
<div class="proj"><div class="clock" id="c">--:--</div><div class="date" id="d"></div>
<div class="grid">$tiles</div>
<div class="dock"><span>Games</span><span>Store</span><span>Cloud</span><span>Settings</span></div></div>
<script>function tick(){var n=new Date(),p=function(x){return(x<10?"0":"")+x};
document.getElementById("c").textContent=p(n.getHours())+":"+p(n.getMinutes());
document.getElementById("d").textContent=n.toDateString();document.getElementById("t2").textContent="holo-hub";}
tick();setInterval(tick,30000);</script></body></html>
HTML
      say "rendered $HUB/index.html";;
    open) cmd_hub_ui render >/dev/null; local o=""; for o in termux-open xdg-open; do command -v "$o" >/dev/null 2>&1 && break; o=""; done
          if [ -n "$o" ]; then "$o" "$HUB/index.html" >/dev/null 2>&1 & else say "open this file in a browser: $HUB/index.html"; fi;;
    show)
      local c="" r="" n i=0 ac; ac=$(hub_ansi "$theme"); if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then c=$'\033['"$ac"'m'; r=$'\033[0m'; fi
      printf '%s\n' "  $(date +%H:%M)   Overpulse OS $AICORE_VERSION/$AICORE_EDITION   bat $(plat_battery)%"
      printf '%s\n' "${c}  .---------------- HOLOGRAM ($theme/$anim) ----------------.${r}"
      printf '%s\n' "${c}                      $(date '+%H:%M')${r}"
      printf '%s\n' "                   $(date '+%a %d %b')"; echo
      while IFS='|' read -r n _; do valid_name "$n" || continue
        printf '  %s[%-2s]%s %-14s' "$c" "$((i+1))" "$r" "$n"; i=$((i+1)); [ $((i%3)) = 0 ] && echo; done <"$FAVS"
      [ $((i%3)) = 0 ] || echo; [ "$i" -gt 0 ] || say "  (no favorites: aicore favs add NAME command)"; echo
      printf '%s\n' "${c}  [ Games ]  [ Store ]  [ Cloud ]  [ Settings ]${r}";;
    *) die "usage: hub-ui show|render|open|status|set theme=.. anim=..|wallpaper <img>|clear";;
  esac
}

# ============================ CLOUD (local HTTP: photos / saves / files) ============================
cloud_write_py() {
  cat >"$BIN/aicore-cloud.py" <<'PYEOF'
#!/usr/bin/env python3
# AICore cloud: tiny token-protected file server (photos / saves / files). PUT upload, GET download, no delete.
import os, sys, hmac, html, json, shutil, mimetypes, urllib.parse as up
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
ROOT = os.path.realpath(sys.argv[1]); AH = os.path.realpath(sys.argv[2]); HOST = sys.argv[3]; PORT = int(sys.argv[4])
TOKEN = open(sys.argv[5]).read().strip(); MAXUP = int(sys.argv[6]) * 1048576; BUDGET = int(sys.argv[7])
FOLDERS = ("photos", "saves", "files")
for f in FOLDERS: os.makedirs(os.path.join(ROOT, f), exist_ok=True)
def used(p):
    t = 0
    for d, _, fs in os.walk(p):
        for f in fs:
            try: t += os.lstat(os.path.join(d, f)).st_size
            except OSError: pass
    return t
class H(BaseHTTPRequestHandler):
    server_version = "AICoreCloud/2.2.0"
    def log_message(self, *a): pass
    def _auth(self):
        q = up.parse_qs(up.urlsplit(self.path).query); t = q.get("t", [""])[0] or self.headers.get("X-Token", "")
        c = self.headers.get("Cookie", "")
        if not t and "aict=" in c: t = c.split("aict=")[1].split(";")[0]
        return hmac.compare_digest(t.encode(), TOKEN.encode())
    def _send(self, code, body, ctype="text/plain", extra=None):
        if isinstance(body, str): body = body.encode()
        self.send_response(code); self.send_header("Content-Type", ctype); self.send_header("Content-Length", str(len(body)))
        self.send_header("X-Content-Type-Options", "nosniff"); self.send_header("Cache-Control", "no-store")
        for k, v in (extra or {}).items(): self.send_header(k, v)
        self.end_headers(); self.wfile.write(body)
    def _target(self):
        parts = [x for x in up.unquote(up.urlsplit(self.path).path).split("/") if x]
        if len(parts) > 6 or any(x in (".", "..") or x.startswith(".") or "\x00" in x or len(x) > 200 for x in parts): return None
        if parts and parts[0] not in FOLDERS: return None
        full = os.path.realpath(os.path.join(ROOT, *parts))
        if full != ROOT and not full.startswith(ROOT + os.sep): return None
        return full, parts
    def do_GET(self):
        if not self._auth(): return self._send(401, "token required: open /?t=TOKEN")
        extra = {"Set-Cookie": "aict=%s; HttpOnly; SameSite=Strict; Path=/" % TOKEN} if "t=" in up.urlsplit(self.path).query else {}
        r = self._target()
        if not r: return self._send(404, "not found")
        full, parts = r
        if os.path.isdir(full): return self._list(full, parts, extra)
        if not os.path.isfile(full): return self._send(404, "not found")
        ct = mimetypes.guess_type(full)[0] or "application/octet-stream"
        if not ct.startswith("image/"): ct = "application/octet-stream"
        self.send_response(200); self.send_header("Content-Type", ct); self.send_header("Content-Length", str(os.path.getsize(full)))
        self.send_header("X-Content-Type-Options", "nosniff"); self.end_headers()
        with open(full, "rb") as f: shutil.copyfileobj(f, self.wfile)
    def _list(self, full, parts, extra):
        base = "/" + "".join(up.quote(x) + "/" for x in parts)
        rows = []
        if parts: rows.append('<li><a href="/%s">..</a></li>' % "".join(up.quote(x) + "/" for x in parts[:-1]))
        for n in sorted(os.listdir(full)):
            if n.startswith("."): continue
            d = os.path.isdir(os.path.join(full, n))
            rows.append('<li><a href="%s%s">%s%s</a></li>' % (base, up.quote(n) + ("/" if d else ""), html.escape(n), "/" if d else ""))
        form = ""
        if parts:
            b = json.dumps(base).replace("<", "\\u003c")
            form = ('<p><input type=file id=f multiple> <button onclick=go()>Upload</button></p><script>var B=%s;function go(){var fs=document.getElementById("f").files,p=Promise.resolve();'
                    'for(var i=0;i<fs.length;i++){(function(x){p=p.then(function(){return fetch(B+encodeURIComponent(x.name),{method:"PUT",body:x}).then(function(r){if(!r.ok)alert(x.name+": "+r.status)})})})(fs[i])}'
                    'p.then(function(){location.reload()})}</script>') % b
        page = '<!doctype html><meta name=viewport content="width=device-width,initial-scale=1"><title>Overpulse Cloud</title><body style="font-family:system-ui;max-width:640px;margin:2em auto;padding:0 1em"><h2>Overpulse Cloud %s</h2><ul>%s</ul>%s</body>' % (html.escape(base), "".join(rows), form)
        self._send(200, page, "text/html; charset=utf-8", extra)
    def do_PUT(self):
        if not self._auth(): return self._send(401, "unauthorized")
        r = self._target()
        if not r or len(r[1]) < 2: return self._send(400, "bad path")
        full, parts = r
        try: n = int(self.headers.get("Content-Length", ""))
        except ValueError: return self._send(411, "length required")
        if n < 0 or n > MAXUP: return self._send(413, "too large")
        if used(AH) + n > BUDGET: return self._send(507, "storage budget reached")
        if os.path.isdir(full): return self._send(400, "is a directory")
        os.makedirs(os.path.dirname(full), exist_ok=True)
        tmp = full + ".part"; left = n
        with open(tmp, "wb") as f:
            while left > 0:
                b = self.rfile.read(min(65536, left))
                if not b: break
                f.write(b); left -= len(b)
        if left: os.remove(tmp); return self._send(400, "incomplete")
        os.replace(tmp, full); self._send(201, "ok")
ThreadingHTTPServer((HOST, PORT), H).serve_forever()
PYEOF
  chmod 700 "$BIN/aicore-cloud.py"
}
lan_ip() {
  local ip; ip=$(hostname -I 2>/dev/null | awk '{print $1}')
  [ -n "$ip" ] || ip=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}')
  echo "${ip:-<device-ip>}"
}
cloud_running() { [ -f "$STD/cloud.pid" ] && pid_is_ours "$(cat "$STD/cloud.pid" 2>/dev/null)" aicore-cloud.py; }
cloud_token() {
  local f="$STD/cloud.token"
  if [ "${1:-}" = new ] || [ ! -s "$f" ]; then head -c 18 /dev/urandom | od -An -tx1 | tr -d ' \n' >"$f"; chmod 600 "$f"; fi
  cat "$f"
}
cmd_cloud() {
  local a=${1:-status}; shift || true; local pidf="$STD/cloud.pid"
  case "$a" in
    token) cloud_token "${1:-}"; echo;;
    status) if cloud_running; then say "cloud: running (pid $(cat "$pidf")) root=$CLD"; else say "cloud: stopped"; fi;;
    stop)  if cloud_running; then kill "$(cat "$pidf")" 2>/dev/null; fi; rm -f "$pidf"; say "cloud stopped";;
    start)
      command -v python3 >/dev/null 2>&1 || die "python3 is required for cloud (Termux: pkg install python)"
      local host=127.0.0.1 port; port=$(cfg_get CLOUD_PORT 8484); local mode=local tok shown
      while [ $# -gt 0 ]; do
        case "$1" in
          --lan) host=0.0.0.0; mode=lan;;
          --tailscale) command -v tailscale >/dev/null 2>&1 || die "tailscale not installed"
                       host=$(tailscale ip -4 2>/dev/null | head -1); [ -n "$host" ] || die "tailscale is not connected"; mode=tailscale;;
          --port) shift; is_uint "${1:-}" && [ "$1" -ge 1024 ] && [ "$1" -le 65535 ] || die "port must be 1024-65535"; port=$1;;
          *) die "usage: cloud start [--lan|--tailscale] [--port N]";;
        esac; shift
      done
      if cloud_running; then die "already running"; fi
      cmd_budget check >/dev/null || die "over storage budget: run 'budget enforce' first"
      cloud_write_py; tok=$(cloud_token)
      local lim=$(( $(budget_gb) * 1073741824 ))
      local sid=""; command -v setsid >/dev/null 2>&1 && sid=setsid
      $sid nohup python3 "$BIN/aicore-cloud.py" "$CLD" "$AH" "$host" "$port" "$STD/cloud.token" "$(cfg_get CLOUD_MAX_MB 1024)" "$lim" >>"$LOGD/cloud.log" 2>&1 &
      echo $! >"$pidf"; disown 2>/dev/null; sleep 0.5
      kill -0 "$(cat "$pidf")" 2>/dev/null || die "cloud failed to start (see $LOGD/cloud.log)"
      shown=$host; [ "$mode" = lan ] && shown=$(lan_ip)
      say "cloud running on $mode: http://$shown:$port/?t=$tok"
      say "folders: photos/ saves/ files/  under $CLD"
      say "upload from a PC: curl -T file.jpg -H 'X-Token: $tok' http://$shown:$port/photos/file.jpg"
      if [ "$mode" != local ]; then say "NOTE: plain HTTP. Use only on trusted Wi-Fi or Tailscale. Keep the token private ('cloud token new' rotates it)."; fi
      return 0;;
    *) die "usage: cloud start [--lan|--tailscale] [--port N] | stop | status | token [new]";;
  esac
}

# ============================ GAME CATALOG / SUPERVISOR ============================
overpulse_find_tool() {
  local n=$1 p
  if [ -n "${OVERPULSE_TOOL_DIR:-}" ] && [ -f "$OVERPULSE_TOOL_DIR/$n" ]; then echo "$OVERPULSE_TOOL_DIR/$n"; return 0; fi
  for p in "$(dirname "$SELF")/$n" "$(dirname "$SELF")/bin/$n" "/opt/overpulse-os/$n" "$HOME/bin/$n" "$HOME/overpulse-worker/bin/$n"; do
    [ -f "$p" ] && { echo "$p"; return 0; }
  done
  command -v "$n" 2>/dev/null || return 1
}

cmd_games() {
  local a=${1:-status} tool catalog out
  catalog="${OVERPULSE_CATALOG:-$HOME/.local/state/aicore/hub-catalog.json}"
  tool=$(overpulse_find_tool overpulse-hub-scan 2>/dev/null || true)
  case "$a" in
    scan)
      [ -n "$tool" ] || die "overpulse-hub-scan not found (install Overpulse OS scripts or set OVERPULSE_TOOL_DIR)"
      out=$(sh "$tool" 2>&1) || die "game scan failed: $out"
      say "$out"
      ;;
    status|list)
      [ -f "$catalog" ] || die "no game catalog yet: run 'overpulse games scan'"
      cat "$catalog"
      ;;
    *) die "usage: games scan | status";;
  esac
}

cmd_supervise() {
  local tool
  [ "$#" -gt 0 ] || die "usage: supervise [--max N] [--window SEC] [--delay SEC] <command> [args...]"
  tool=$(overpulse_find_tool overpulse-supervisor 2>/dev/null || true)
  [ -n "$tool" ] || die "overpulse-supervisor not found (install Overpulse OS scripts or set OVERPULSE_TOOL_DIR)"
  exec sh "$tool" "$@"
}

# ============================ DECODER / SCALING ============================
cmd_perf_profile() {
  local a=${1:-status} mem_kb cores sdk hint
  mem_kb=$(awk '/MemTotal:/ {print $2}' /proc/meminfo 2>/dev/null || echo 0)
  cores=$(nproc 2>/dev/null || echo 1)
  sdk=$(getprop ro.build.version.sdk 2>/dev/null || echo 0)
  case "$mem_kb" in ''|*[!0-9]*) mem_kb=0 ;; esac
  case "$cores" in ''|*[!0-9]*) cores=1 ;; esac
  case "$sdk" in ''|*[!0-9]*) sdk=0 ;; esac
  if [ "$sdk" -lt 29 ] || [ "$mem_kb" -lt 3000000 ] || [ "$cores" -le 4 ]; then
    hint=eco
  elif [ "$sdk" -ge 33 ] && [ "$mem_kb" -ge 6000000 ] && [ "$cores" -ge 6 ]; then
    hint=turbo
  else
    hint=balanced
  fi
  touch "$STD/perf.env" 2>/dev/null || true
  case "$a" in
    status)
      say "profile=$(kv_get "$STD/perf.env" PROFILE auto) suggested=$hint ram_mb=$((mem_kb / 1024)) cores=$cores sdk=$sdk"
      say "Note: Hub UI uses the same Auto/Eco/Balanced/Turbo limits; early-boot tier props handle system graphics."
      ;;
    auto) kv_set "$STD/perf.env" PROFILE auto; say "profile=auto suggested=$hint";;
    eco|balanced|turbo) kv_set "$STD/perf.env" PROFILE "$a"; say "profile=$a";;
    *) die "usage: profile [status|auto|eco|balanced|turbo]";;
  esac
}

cmd_decoder() {
  local action=${1:-status}; shift || true
  local t arch egl files="" codecs="" tools="" devs="" evidence="" hw="unknown" sw="limited" mode kind
  local warning="WARN software decoding uses CPU; on older phones it can add heat and drain battery. Test short clips first."
  arch=$(uname -m 2>/dev/null || echo unknown)
  egl=$(getprop ro.hardware.egl 2>/dev/null || true)
  for t in ffmpeg ffprobe mpv vlc gst-discoverer-1.0 mediainfo; do
    command -v "$t" >/dev/null 2>&1 && tools="${tools:+$tools }$t"
  done
  for t in ffmpeg ffprobe mpv vlc gst-discoverer-1.0; do
    case " $tools " in *" $t "*) sw="available";; esac
  done
  for t in /vendor/etc/media_codecs*.xml /system/etc/media_codecs*.xml /product/etc/media_codecs*.xml /etc/media_codecs*.xml; do
    [ -r "$t" ] || continue
    files="${files:+$files }$t"
    if [ -z "$codecs" ] && command -v grep >/dev/null 2>&1; then
      codecs=$(grep -hoE '(OMX|c2)\.[A-Za-z0-9_.-]+' "$t" 2>/dev/null | awk '!seen[$0]++' | head -n 12 | paste -sd, - 2>/dev/null || true)
    fi
  done
  for t in /dev/video* /dev/dri/*; do
    [ -e "$t" ] || continue
    devs="${devs:+$devs }$t"
  done
  [ -n "$files$devs$egl" ] && hw="likely"
  mode="software-fallback"; [ "$hw" = likely ] && mode="hardware-capable"
  [ -n "$files" ] && evidence="codec_config=$files"
  [ -n "$devs" ] && evidence="${evidence:+$evidence; }devices=$devs"
  [ -n "$egl" ] && evidence="${evidence:+$evidence; }egl=$egl"
  [ -n "$evidence" ] || evidence="none"
  case "$action" in
    status|caps|inspect)
      say "=== Overpulse Decoder Capabilities ==="
      say "arch=$arch decode_mode=$mode npu_apu_tpu_accel=not a feature yet"
      say "hardware_decode=$hw"
      say "hardware_evidence=$evidence"
      say "software_fallback=$sw"
      say "software_tools=${tools:-none}"
      say "codec_hints=${codecs:-none}"
      say "$warning"
      ;;
    probe)
      local input=${1:-} mode=${2:-auto} out rc
      [ -n "$input" ] || die "usage: decoder probe <path-or-http-url> [auto|hardware|software]"
      case "$mode" in auto|hardware|software) ;; *) die "mode must be auto, hardware, or software";; esac
      case "$input" in
        *$'\n'*|*$'\r'*|*';'*|*'|'*|*'&'*|*'`'*|*'$'*|*'<'*|*'>'*) die "input contains unsafe characters";;
      esac
      case "$input" in
        http://*|https://*) kind=stream ;;
        *) kind=file; [ -f "$input" ] || die "file not found: $input" ;;
      esac
      say "input_kind=$kind mode=$mode"
      if command -v ffprobe >/dev/null 2>&1; then
        if command -v timeout >/dev/null 2>&1; then
          out=$(timeout 10 ffprobe -v error -show_entries format=format_name,duration,bit_rate:stream=codec_type,codec_name,width,height -of default=nw=1 "$input" 2>&1); rc=$?
        else
          out=$(ffprobe -v error -show_entries format=format_name,duration,bit_rate:stream=codec_type,codec_name,width,height -of default=nw=1 "$input" 2>&1); rc=$?
        fi
        if [ "$rc" -ne 0 ]; then say "FAIL decoder probe failed (rc=$rc): $out"; return 1; fi
        say "$out"
      else
        say "WARN ffprobe not installed; capability report only, media was not opened."
      fi
      [ "$mode" = software ] && say "$warning"
      [ "$mode" = hardware ] && [ "$hw" != likely ] && say "WARN no hardware decode hint found; this device may fall back to software."
      say "WARN hardware decode depends on vendor codecs; if hardware fails, software fallback uses CPU."
      ;;
    *)
      die "usage: decoder [status|probe <path-or-http-url> [auto|hardware|software]]"
      ;;
  esac
}

# ============================ INSTALL-BINS ============================
cmd_install_bins() {
  local d; d=$(plat_bin_dir); mkdir -p "$d"
  install -m 755 "$SELF" "$d/aicore" 2>/dev/null || { cp "$SELF" "$d/aicore" && chmod 755 "$d/aicore"; }
  printf '#!/usr/bin/env bash\nexec "%s/aicore" "$@"\n' "$d" >"$d/overpulse"; chmod 755 "$d/overpulse"
  cloud_write_py
  if [ "${1:-}" = "--shims" ]; then
    local s; for s in hal-detect caps-check sys-guard vnput-router game-launcher autopilot shell status hud trim store favs input-profile budget snapshot report hub-ui cloud decoder profile games supervise selftest; do
      printf '#!/usr/bin/env bash\nexec "%s/aicore" %s "$@"\n' "$d" "$s" >"$d/aicore-$s"; chmod 755 "$d/aicore-$s"; done
  fi
  say "installed: $d/overpulse  (also available as: aicore)"
  case ":$PATH:" in *":$d:"*) ;; *) say "add to PATH:  echo 'export PATH=\"$d:\$PATH\"' >> ~/.bashrc";; esac
}

# ============================ SELFTEST ============================
cmd_selftest() {
  local T H pass=0 fail=0 port tok
  T=$(mktemp -d); H="$T/home"
  A() { AICORE_HOME="$H" AICORE_TMP="$T/tmp" AICORE_FORCE=1 AICORE_FAST_SECS="${FASTS:-15}" bash "$SELF" "$@"; }
  ck() { local n=$1; shift; if "$@" >/dev/null 2>&1; then pass=$((pass+1)); printf '  ok    %s\n' "$n"; else fail=$((fail+1)); printf '  FAIL  %s\n' "$n"; fi; }
  A status >/dev/null 2>&1

  t_core()    { A hal-detect && A caps-check && A sys-guard; }
  t_noroot()  { ! grep -nE '^[[:space:]]*(sudo|su|doas|tsu)[[:space:]]' "$SELF"; }
  t_budget()  { ! A budget set 3 && ! A budget set 9 && A budget set 5 && [ "$(A budget show | head -1)" = "budget_gb=5" ]; }
  t_recommend(){ [ -n "$(A caps-check | grep -c 'best path')" ] && A caps-check | grep -q 'best path for this device'; }
  t_gate()    { printf 'GAME_RES_SCALE=0.5\nLD_PRELOAD=/tmp/x.so\nGAME_RENDERER=evil\nCOMPAT_RUNNER=sh\nPATH=/x\n' >"$T/g.env"
                [ "$(A vnput-router gate "$T/g.env" 2>/dev/null)" = "GAME_RES_SCALE=0.5" ]; }
  t_gate2()   { printf 'WINE_FULLSCREEN_FSR=1\nPROTON_USE_WINED3D=a/b\nWINEDEBUG=+all\nWINEDEBUG=-all\n' >"$T/g2.env"
                [ "$(A vnput-router gate "$T/g2.env" 2>/dev/null | paste -sd,)" = "WINE_FULLSCREEN_FSR=1,WINEDEBUG=-all" ]; }
  t_frame()   { ! AICORE_GAME_ACTIVE=1 A vnput-router pre x1 && ! AICORE_GAME_ACTIVE=1 A trim && ! AICORE_GAME_ACTIVE=1 A game-launcher x1 -- true; }
  t_rollback(){ printf 'GAME_RES_SCALE=0.5\n' >"$H/profiles/r1.trial.env"; A game-launcher r1 -- false
                ls "$H"/profiles/r1.rolledback.*.env && ! grep -q 'GAME_RES_SCALE=0.5' "$H/profiles/r1.trial.env"; }
  t_promote() { printf 'GAME_RES_SCALE=0.5\n' >"$H/profiles/p1.trial.env"; A game-launcher p1 -- true
                grep -q 'GAME_RES_SCALE=0.5' "$H/profiles/p1.env" && [ ! -f "$H/profiles/p1.trial.env" ]; }
  t_long()    { printf 'GAME_FPS_CAP=30\n' >"$H/profiles/l1.trial.env"; FASTS=1 A game-launcher l1 -- bash -c 'sleep 2; exit 3'
                [ $? = 3 ] || true; grep -q 'GAME_FPS_CAP=30' "$H/profiles/l1.env"; }
  t_trim()    { head -c 600000 /dev/zero | tr '\0' a >"$H/logs/big.log"; echo 999999 >"$T/tmp/dead.lock"; A trim
                [ "$(wc -c <"$H/logs/big.log")" -le 262144 ] && [ ! -f "$T/tmp/dead.lock" ]; }
  t_store()   { ! A store set-url http://example.com/c.txt && A store set-url https://example.com/c.txt; }
  t_snap()    { A favs add g1 /bin/true && A snapshot create st && A favs rm g1 && A snapshot restore "$(ls -1t "$H"/snapshots/*.tgz | head -1)" && A favs list | grep -q '^g1|'; }
  t_snaplink(){ mkdir -p "$T/lk/profiles" && ln -s /etc/passwd "$T/lk/profiles/l" && tar -czf "$T/lk.tgz" -C "$T/lk" profiles && ! A snapshot restore "$T/lk.tgz"; }
  t_lockreuse(){ local sp; sleep 30 & sp=$!; echo "$sp" >"$T/tmp/launch.lock"; A game-launcher lr -- true; local r=$?; kill "$sp" 2>/dev/null; [ "$r" = 0 ]; }
  t_cloudpid() { local sp r; sleep 30 & sp=$!; echo "$sp" >"$H/state/cloud.pid"; A cloud stop; kill -0 "$sp" 2>/dev/null; r=$?; kill "$sp" 2>/dev/null; [ "$r" = 0 ]; }
  t_extstop()  { printf 'GAME_FPS_CAP=30\n' >"$H/profiles/ec.trial.env"; A game-launcher ec -- bash -c 'exit 143'; A game-launcher ec -- bash -c 'exit 137'
                 [ -f "$H/profiles/ec.trial.env" ] && [ ! -f "$H/profiles/ec.env" ] && ! ls "$H"/profiles/ec.rolledback.* ; }
  t_crlf()     { ! grep -q "$(printf '\r')" "$SELF"; }
  t_hub()     { ! A hub-ui set theme=evil && A hub-ui set theme=cyan anim=scan && A hub-ui render && [ -s "$H/hub/index.html" ] && A hub-ui show; }
  t_input()   { A input-profile set c1 INPUT_LAYOUT=wasd && ! A input-profile set c1 LD_PRELOAD=x && grep -q 'INPUT_LAYOUT=wasd' "$H/input/c1.env"; }
  t_decoder() { A decoder status | grep -q 'hardware_decode=' && A decoder status | grep -q 'decode_mode=' && A decoder status | grep -q 'not a feature yet' && A decoder status | grep -q 'WARN software decoding'; ! A decoder probe "" 2>/dev/null && ! A decoder probe "/tmp/overpulse-missing-file" 2>/dev/null && ! A decoder probe "x;id" 2>/dev/null; }
  t_games()   { mkdir -p "$T/gamein" "$H/state"; : > "$T/gamein/Test Game.exe"
                OVERPULSE_STATE_DIR="$H/state" OVERPULSE_CATALOG="$H/state/hub-catalog.json" OVERPULSE_PC_GAMES_DIR="$T/gamein" A games scan | grep -q 'games=' &&
                [ -s "$H/state/hub-catalog.json" ] && OVERPULSE_STATE_DIR="$H/state" OVERPULSE_CATALOG="$H/state/hub-catalog.json" A games status | grep -q 'pc-native'; }
  t_supervise(){ printf '#!/bin/sh\necho run >> "%s"\nexit 7\n' "$T/sup-count" > "$T/sup-fail.sh"
                OVERPULSE_STATE_DIR="$H/state" A supervise --max 2 --window 60 --delay 0 sh "$T/sup-fail.sh" >/dev/null 2>&1; local rc=$?
                [ "$rc" = 7 ] && [ "$(grep -c '^run$' "$T/sup-count")" = 3 ] && grep -q 'Too many crashes' "$H/state/supervisor.log"; }
  t_profile() { A profile status | grep -q 'suggested=' && A profile eco | grep -q 'profile=eco' && A profile auto | grep -q 'profile=auto'; }
  t_report()  { A report && ls "$H"/reports/*.txt; }
  t_cloud() {
    command -v python3 >/dev/null 2>&1 && command -v curl >/dev/null 2>&1 || return 0
    port=$((20000 + RANDOM % 20000)); A cloud start --port "$port" >/dev/null || return 1
    tok=$(A cloud token); local i; for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do [ "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$port/")" != 000 ] && break; sleep 0.25; done
    [ "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$port/")" = 401 ] &&
    [ "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$port/?t=$tok")" = 200 ] &&
    [ "$(curl -s -o /dev/null -w '%{http_code}' -X PUT --data-binary hello -H "X-Token: $tok" "http://127.0.0.1:$port/saves/a.txt")" = 201 ] &&
    [ "$(curl -s -H "X-Token: $tok" "http://127.0.0.1:$port/saves/a.txt")" = hello ] &&
    [ "$(curl -s -o /dev/null -w '%{http_code}' --path-as-is -H "X-Token: $tok" "http://127.0.0.1:$port/photos/../../x")" = 404 ]
    local rc=$?; A cloud stop >/dev/null; return $rc
  }
  say "Overpulse OS $AICORE_VERSION ($AICORE_EDITION) selftest"
  ck "hal-detect / caps-check / sys-guard" t_core
  ck "no privilege-escalation commands in source" t_noroot
  ck "budget accepts only 4-8 GB" t_budget
  ck "caps-check prints best-path advice" t_recommend
  ck "gatekeeper strict allowlist" t_gate
  ck "gatekeeper v2.4 keys (FSR, WINEDEBUG)" t_gate2
  ck "router/trim/launcher refuse during gameplay" t_frame
  ck "trial rolls back on fast failure" t_rollback
  ck "trial promotes on clean run" t_promote
  ck "trial promotes on 15s+ (window) run" t_long
  ck "trim caps logs, clears stale locks" t_trim
  ck "store accepts HTTPS only" t_store
  ck "snapshot create/restore" t_snap
  ck "snapshot refuses archives with links" t_snaplink
  ck "stale lock with reused pid does not block launches" t_lockreuse
  ck "cloud stop never kills an unrelated process" t_cloudpid
  ck "user stop / OS kill never blames the trial profile" t_extstop
  ck "script has Unix line endings" t_crlf
  ck "hub-ui theme/anim/render/show" t_hub
  ck "input-profile allowlist" t_input
  ck "decoder capability and safe probe checks" t_decoder
  ck "game catalog scan and status" t_games
  ck "crash supervisor bounded restart" t_supervise
  ck "profile auto/eco/balanced/turbo scaling" t_profile
  ck "report" t_report
  ck "cloud auth, upload, traversal block" t_cloud
  A cloud stop >/dev/null 2>&1; rm -rf "$T"
  say "result: $pass passed, $fail failed"; [ "$fail" = 0 ]
}

# ============================ DISPATCH ============================
usage() {
  cat <<EOF
Overpulse OS $AICORE_VERSION ($AICORE_EDITION), powered by AICore - user-space only, no root, no OS changes
  hal-detect | caps-check | sys-guard | vnput-router pre|post|gate | game-launcher <name> [-- cmd...]
  autopilot <name> [-- cmd...] | shell | status | hud [watch [secs]] | trim | budget show|set|check|enforce
  store set-url|list|get|installed|rm | favs list|add|rm|run | input-profile list|show|set|reset
  snapshot create|list|restore | report | hub-ui show|render|open|set|wallpaper | cloud start|stop|status|token
  decoder [status|probe <path-or-url> [auto|hardware|software]] | profile [status|auto|eco|balanced|turbo]
  games scan|status | supervise [--max N] [--window SEC] [--delay SEC] <command> [args...]
  install-bins [--shims] | selftest
$(declare -F plat_cmd_cross86_info >/dev/null && echo "  cross86-info | cross86-run <x86_64_binary> [args...]")
EOF
}
cmd=${1:-help}; shift || true
case "$cmd" in
  hal-detect)     cmd_hal_detect "$@";;
  caps-check)     cmd_caps_check "$@";;
  sys-guard)      cmd_sys_guard "$@";;
  vnput-router)   cmd_vnput_router "$@";;
  game-launcher)  cmd_game_launcher "$@";;
  autopilot)      cmd_autopilot "$@";;
  shell)          cmd_shell "$@";;
  status)         cmd_status "$@";;
  hud)            cmd_hud "$@";;
  trim)           cmd_trim "$@";;
  store)          cmd_store "$@";;
  favs)           cmd_favs "$@";;
  input-profile)  cmd_input_profile "$@";;
  budget)         cmd_budget "$@";;
  snapshot)       cmd_snapshot "$@";;
  report)         cmd_report "$@";;
  hub-ui)         cmd_hub_ui "$@";;
  cloud)          cmd_cloud "$@";;
  decoder)        cmd_decoder "$@";;
  profile)        cmd_perf_profile "$@";;
  games)          cmd_games "$@";;
  supervise)      cmd_supervise "$@";;
  install-bins)   cmd_install_bins "$@";;
  selftest)       cmd_selftest "$@";;
  version|--version) say "Overpulse OS $AICORE_VERSION ($AICORE_EDITION)";;
  help|-h|--help) usage;;
  *) if declare -F "plat_cmd_${cmd//-/_}" >/dev/null 2>&1; then "plat_cmd_${cmd//-/_}" "$@"; else usage; exit 2; fi;;
esac
