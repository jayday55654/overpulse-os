#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# OverPulse OS - All-in-One Stager, Mode Switcher, Auditor, Optimizer & Packer
# ==============================================================================

USER_HOME="${HOME:-/data/local/tmp}"
STAGE_ROOT="${OVERPULSE_STAGE_ROOT:-$USER_HOME/overpulse-os-stage}"
STAGE_BIN="$STAGE_ROOT/system/bin"
STAGE_ETC="$STAGE_ROOT/system/etc/overpulse"
STAGE_DESKTOP="$STAGE_ETC/desktop"
STAGE_LINUX="$STAGE_ETC/linux"
BIN_DIR="$USER_HOME/bin"
CFG_DIR="$USER_HOME/.config/overpulse"
STATE_DIR="$USER_HOME/.local/state/overpulse"
LOCK_FILE="${OVERPULSE_WORKLOAD_LOCK:-$USER_HOME/.local/state/aicore/active_workload}"
SLOTS_FILE="${OVERPULSE_SLOTS_JSON:-$USER_HOME/.local/share/aicore/slots.json}"
OUT_DIR="${OVERPULSE_RELEASE_OUT:-$USER_HOME/overpulse-releases}"
TS="$(date +%Y%m%d_%H%M%S)"
BACKUP_DIR="$STATE_DIR/bringup-backups/$TS"
VERSION="${OVERPULSE_VERSION:-1.0}"
case "$VERSION" in
  *[!A-Za-z0-9._-]*|'') echo "Error: version must use letters, digits, dot, dash, or underscore" >&2; exit 2 ;;
esac

mkdir -p \
  "$STAGE_BIN" "$STAGE_DESKTOP" "$STAGE_LINUX" \
  "$BIN_DIR" "$CFG_DIR" "$STATE_DIR" "$OUT_DIR" "$BACKUP_DIR"

atomic_write() {
  local target="$1"
  local tmp="${target}.tmp.$$"
  cat > "$tmp"
  mv -f "$tmp" "$target"
}

check_bash_syntax() {
  local file="$1"
  if head -n 1 "$file" 2>/dev/null | grep -qE '^#!.*\b(ba)?sh\b'; then
    bash -n "$file"
  fi
}

# 1. Theme pack (PXS glass + holographic clay tokens & HTML shell)
atomic_write "$STAGE_DESKTOP/desktop-theme.json" <<'EOF'
{
  "name": "OverPulse Desktop",
  "preset": "pxs-holo-clay",
  "mode": "dark",
  "available_modes": ["dark", "light", "zorin-hybrid"],
  "top_bar": { "enabled": true, "height_px": 30, "show_brand": true, "brand_text": "OVERPULSE", "show_clock": true },
  "dock": { "enabled": true, "position": "bottom", "floating": true, "blur_px": 18 },
  "widgets": { "enabled": true, "position": "right", "cards": ["clock", "calendar", "weather", "media", "sticky_checklist"] }
}
EOF

atomic_write "$STAGE_DESKTOP/zorin-layout.json" <<'EOF'
{
  "preset_id": "zorin-hybrid",
  "label": "Zorin-Style Desktop",
  "base_compat": "overpulse-desktop",
  "panel": { "position": "bottom", "start_menu": true, "show_window_list": true, "show_tray_status": true },
  "bridge": { "clipboard_sync": true, "notifications_mirror": true, "pc_compat_manifest": "pc_compat.json" },
  "workload_guard": { "respect_active_workload": true, "defer_optimizer_during_gaming": true }
}
EOF

atomic_write "$STAGE_DESKTOP/desktop-shell.html" <<'EOF'
<!doctype html>
<html lang="en" data-theme="dark">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width,initial-scale=1" />
  <title>OverPulse Desktop</title>
  <style>
    :root { --bg:#090e1a; --glass:rgba(16,20,30,.68); --border:rgba(103,232,249,.35); --text:#f8fafc; --muted:#94a3b8; }
    html[data-theme="light"] { --bg:#e2e8f0; --glass:rgba(255,255,255,.76); --border:rgba(15,23,42,.18); --text:#0f172a; --muted:#475569; }
    body { margin:0; height:100vh; display:flex; flex-direction:column; background:var(--bg); color:var(--text); font-family:system-ui,sans-serif; }
    .bar { height:34px; display:flex; justify-content:space-between; align-items:center; padding:0 14px; background:var(--glass); border-bottom:1px solid var(--border); font-size:12px; }
    .main { flex:1; display:flex; justify-content:center; align-items:center; }
    .dock { margin:14px auto; padding:8px 14px; display:flex; gap:10px; border-radius:18px; background:var(--glass); border:1px solid var(--border); }
    button { background:transparent; color:var(--text); border:1px solid var(--border); border-radius:10px; padding:6px 12px; cursor:pointer; }
  </style>
</head>
<body>
  <div class="bar"><strong>OVERPULSE DESKTOP</strong><button id="t" type="button">Light / Dark</button></div>
  <div class="main"><div><h1>OVERPULSE</h1><p style="color:var(--muted)">127.0.0.1:8081 · Holo Clay Shell</p></div></div>
  <div class="dock"><button>Web</button><button>Files</button><button>PC Compat</button><button>Ultron</button><button>Settings</button></div>
  <script>document.getElementById('t').onclick=()=>{const h=document.documentElement;h.dataset.theme=h.dataset.theme==='dark'?'light':'dark';};</script>
</body>
</html>
EOF

# 2. Placeholder Linux rootfs marker if no external image was supplied yet
if [ -n "${OVERPULSE_LINUX_IMAGE:-}" ] && [ -f "$OVERPULSE_LINUX_IMAGE" ]; then
  cp -f "$OVERPULSE_LINUX_IMAGE" "$STAGE_LINUX/$(basename "$OVERPULSE_LINUX_IMAGE")"
elif [ -z "$(find "$STAGE_LINUX" -type f 2>/dev/null | head -n 1)" ]; then
  printf 'overpulse-linux-rootfs-slot=ready\n' > "$STAGE_LINUX/README.slot"
fi

# 3. Desktop mode switcher (phone | desktop | linux | status)
atomic_write "$STAGE_BIN/overpulse-desktop-mode" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

HOME_DIR="${HOME:-/data/local/tmp}"
LOCK_FILE="${OVERPULSE_WORKLOAD_LOCK:-$HOME_DIR/.local/state/aicore/active_workload}"
STATE_FILE="${OVERPULSE_STATE_DIR:-$HOME_DIR/.local/state/overpulse}/desktop-mode.state"
LINUX_DIR="/system/etc/overpulse/linux"
[ -d "$LINUX_DIR" ] || LINUX_DIR="${OVERPULSE_STAGE_ROOT:-$HOME_DIR/overpulse-os-stage}/system/etc/overpulse/linux"

mkdir -p "$(dirname "$STATE_FILE")"
mode="${1:-status}"

case "$mode" in
  status)
    cur="$(cat "$STATE_FILE" 2>/dev/null || echo "phone")"
    locked="no"; [ -e "$LOCK_FILE" ] && locked="yes"
    printf '{"mode":"%s","workload_lock":"%s","linux_dir":"%s"}\n' "$cur" "$locked" "$LINUX_DIR"
    ;;
  phone|desktop|linux)
    if [ "$mode" = "linux" ] && [ -e "$LOCK_FILE" ]; then
      printf '{"status":"deferred","reason":"active_workload_lock"}\n'
      exit 0
    fi
    printf '%s\n' "$mode" > "$STATE_FILE"
    if [ "$mode" = "desktop" ] && command -v am >/dev/null 2>&1; then
      am start -n com.overpulse.desktop/.ui.OverPulseDesktopActivity >/dev/null 2>&1 || true
    fi
    if [ "$mode" = "linux" ] && [ -x "${OVERPULSE_LINUX_RUNNER:-}" ]; then
      "$OVERPULSE_LINUX_RUNNER" "$LINUX_DIR"
    fi
    printf '{"status":"ok","mode":"%s"}\n' "$mode"
    ;;
  *)
    echo "Usage: overpulse-desktop-mode {status|phone|desktop|linux}" >&2
    exit 2
    ;;
esac
EOF

# 4. Audit tool
atomic_write "$STAGE_BIN/overpulse-ultron-audit" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

USER_HOME="${HOME:-/data/local/tmp}"
LOCK_FILE="${OVERPULSE_WORKLOAD_LOCK:-$USER_HOME/.local/state/aicore/active_workload}"
SLOTS_FILE="${OVERPULSE_SLOTS_JSON:-$USER_HOME/.local/share/aicore/slots.json}"
STAGE_ROOT="${OVERPULSE_STAGE_ROOT:-$USER_HOME/overpulse-os-stage}"

if ! command -v python3 >/dev/null 2>&1; then
  printf '{"python3_available":false,"workload_lock_active":%s}\n' "$([ -e "$LOCK_FILE" ] && echo true || echo false)"
  exit 0
fi

python3 - "$USER_HOME" "$LOCK_FILE" "$SLOTS_FILE" "$STAGE_ROOT" <<'PY'
import json, os, sys, urllib.error, urllib.request
from pathlib import Path

home, lock_path, slots_path, stage_root = map(Path, sys.argv[1:5])
tools = [
    "overpulse-desktop-mode", "overpulse-ultron-audit",
    "overpulse-optimize", "overpulse-pack-release", "overpulse-first-boot"
]
bin_status = {
    t: {
        "in_bin": (home / "bin" / t).exists(),
        "in_stage": (stage_root / "system/bin" / t).exists(),
        "executable": os.access(stage_root / "system/bin" / t, os.X_OK) if (stage_root / "system/bin" / t).exists() else False
    }
    for t in tools
}
endpoint = "http://127.0.0.1:8081/v1/models"
reachable = False
try:
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    with opener.open(endpoint, timeout=1.5) as r:
        reachable = 200 <= r.status < 300
except Exception:
    reachable = False

print(json.dumps({
    "workload_lock_active": lock_path.exists(),
    "slots_json_present": slots_path.exists(),
    "ultron_reachable": reachable,
    "stage_root": str(stage_root),
    "tools": bin_status,
}, indent=2))
PY
EOF

# 5. Lock-aware idempotent optimizer
atomic_write "$STAGE_BIN/overpulse-optimize" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

USER_HOME="${HOME:-/data/local/tmp}"
CFG_DIR="${OVERPULSE_CFG_DIR:-$USER_HOME/.config/overpulse}"
STATE_DIR="${OVERPULSE_STATE_DIR:-$USER_HOME/.local/state/overpulse}"
LOCK_FILE="${OVERPULSE_WORKLOAD_LOCK:-$USER_HOME/.local/state/aicore/active_workload}"
OPT_STATE="$STATE_DIR/optimizer-state.json"

mkdir -p "$CFG_DIR" "$STATE_DIR"
if [ -e "$LOCK_FILE" ]; then
  printf '{"status":"deferred","reason":"active_workload_lock"}\n'
  exit 0
fi

python3 - "$CFG_DIR" "$OPT_STATE" <<'PY'
import hashlib, json, os, sys, time
from pathlib import Path

cfg_dir, state_path = map(Path, sys.argv[1:3])
actions = []
mood = cfg_dir / "mood-lockscreen.json"
if mood.exists():
    try:
        data = json.loads(mood.read_text("utf-8"))
        if isinstance(data, dict) and "ok" in data:
            data.pop("ok", None)
            tmp = mood.with_name(f".mood.tmp.{os.getpid()}")
            tmp.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
            os.replace(tmp, mood)
            actions.append("stripped_stray_ok")
    except Exception:
        pass

digest = hashlib.sha256(str(sorted(p.name for p in cfg_dir.glob("*"))).encode()).hexdigest()
prev = {}
if state_path.exists():
    try: prev = json.loads(state_path.read_text("utf-8"))
    except Exception: prev = {}

unchanged = prev.get("digest") == digest and not actions
payload = {"updated_at": int(time.time()), "digest": digest, "actions": actions, "status": "noop_optimal" if unchanged else "optimized"}
tmp = state_path.with_name(f".opt.tmp.{os.getpid()}")
tmp.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")
os.replace(tmp, state_path)
print(json.dumps(payload, indent=2))
PY
EOF

# 6. Release packer with shebang-scoped bash -n + SHA256SUMS
atomic_write "$STAGE_BIN/overpulse-pack-release" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

STAGE_ROOT="${OVERPULSE_STAGE_ROOT:-$HOME/overpulse-os-stage}"
OUT_DIR="${OVERPULSE_RELEASE_OUT:-$HOME/overpulse-releases}"
VERSION="${1:-1.0}"
case "$VERSION" in
  *[!A-Za-z0-9._-]*|'') echo "Error: version must use letters, digits, dot, dash, or underscore" >&2; exit 2 ;;
esac
mkdir -p "$OUT_DIR"

while IFS= read -r -d '' f; do
  if head -n 1 "$f" 2>/dev/null | grep -qE '^#!.*\b(ba)?sh\b'; then
    bash -n "$f"
  fi
done < <(find "$STAGE_ROOT/system/bin" -type f -name 'overpulse-*' -print0 2>/dev/null || true)

(
  cd "$STAGE_ROOT"
  rm -f SHA256SUMS
  find . -type f ! -name 'SHA256SUMS' -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum > SHA256SUMS
  sha256sum -c SHA256SUMS >/dev/null
)

STAMP="$(date +%Y%m%d)"
ARCHIVE="$OUT_DIR/overpulse-os-${VERSION}-${STAMP}.tar.gz"
tar --sort=name -czf "$ARCHIVE" -C "$(dirname "$STAGE_ROOT")" "$(basename "$STAGE_ROOT")"
sha256sum "$ARCHIVE" > "${ARCHIVE}.sha256"
echo "Packed & verified: $ARCHIVE"
EOF

# 7. First-boot seeder with backup + rollback
FIRST_BOOT="$STAGE_BIN/overpulse-first-boot"
if [ -f "$FIRST_BOOT" ]; then
  cp -f "$FIRST_BOOT" "$BACKUP_DIR/overpulse-first-boot.bak"
fi
atomic_write "$FIRST_BOOT" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

HOME_DIR="${HOME:-/data/local/tmp}"
STAGE_ROOT="${OVERPULSE_STAGE_ROOT:-$HOME_DIR/overpulse-os-stage}"
CFG_DIR="${OVERPULSE_CFG_DIR:-$HOME_DIR/.config/overpulse}"
BIN_DIR="${OVERPULSE_BIN_DIR:-$HOME_DIR/bin}"
mkdir -p "$CFG_DIR" "$BIN_DIR"

if [ -n "${OVERPULSE_SYSTEM_ETC:-}" ]; then
  ETC="$OVERPULSE_SYSTEM_ETC"
elif [ -d "/system/etc/overpulse/desktop" ]; then
  ETC="/system/etc/overpulse"
else
  ETC="$STAGE_ROOT/system/etc/overpulse"
fi
if [ -n "${OVERPULSE_SYSTEM_BIN:-}" ]; then
  BIN_SRC="$OVERPULSE_SYSTEM_BIN"
elif [ -f "/system/bin/overpulse-desktop-mode" ]; then
  BIN_SRC="/system/bin"
else
  BIN_SRC="$STAGE_ROOT/system/bin"
fi

for f in desktop-theme.json zorin-layout.json desktop-shell.html; do
  if [ -f "$ETC/desktop/$f" ] && [ ! -f "$CFG_DIR/$f" ]; then
    cp -f "$ETC/desktop/$f" "$CFG_DIR/$f"
  fi
done

for b in overpulse-desktop-mode overpulse-ultron-audit overpulse-optimize overpulse-pack-release; do
  if [ -f "$BIN_SRC/$b" ] && [ ! -f "$BIN_DIR/$b" ]; then
    cp -f "$BIN_SRC/$b" "$BIN_DIR/$b"
    chmod 0755 "$BIN_DIR/$b"
  fi
done
EOF

# 8. Permissions, syntax checks, and ~/bin mirror
for tool in overpulse-desktop-mode overpulse-ultron-audit overpulse-optimize overpulse-pack-release overpulse-first-boot; do
  chmod 0755 "$STAGE_BIN/$tool"
  check_bash_syntax "$STAGE_BIN/$tool"
  if [ -f "$BIN_DIR/$tool" ]; then
    cp -f "$BIN_DIR/$tool" "$BACKUP_DIR/$tool.bak"
  fi
  cp -f "$STAGE_BIN/$tool" "$BIN_DIR/$tool"
  chmod 0755 "$BIN_DIR/$tool"
done

# 9. Seed ~/.config/overpulse and unify pc_compat.json
for f in desktop-theme.json zorin-layout.json desktop-shell.html; do
  [ -f "$CFG_DIR/$f" ] || cp -f "$STAGE_DESKTOP/$f" "$CFG_DIR/$f"
done

python3 - "$CFG_DIR/pc_compat.json" "$CFG_DIR/pc-compat.json" "$BACKUP_DIR" <<'PY'
import json, os, sys
from pathlib import Path

canon, alias, backup = map(Path, sys.argv[1:4])
if canon.exists():
    (backup / "pc_compat.json.bak").write_bytes(canon.read_bytes())
if alias.exists() and not alias.is_symlink():
    (backup / "pc-compat.json.bak").write_bytes(alias.read_bytes())

def load_json(path):
    if not path.exists():
        return {}
    try:
        data = json.loads(path.read_text("utf-8"))
    except Exception:
        return {}
    return data if isinstance(data, dict) else {}

base = load_json(canon)
extra = load_json(alias) if (alias.exists() and not alias.is_symlink()) else {}
for k, v in extra.items():
    base.setdefault(k, v)
base.setdefault("desktop_mode_switcher", "overpulse-desktop-mode")
base.setdefault("linux_stage_dir", "/system/etc/overpulse/linux")

tmp = canon.with_name(f".pc_compat.tmp.{os.getpid()}")
tmp.write_text(json.dumps(base, indent=2) + "\n", encoding="utf-8")
os.replace(tmp, canon)

if alias.exists() or alias.is_symlink():
    alias.unlink()
try:
    alias.symlink_to(canon.name)
except OSError:
    alias.write_text(json.dumps(base, indent=2) + "\n", encoding="utf-8")
PY

# 10. Optional AOSP OverPulseDesktop scaffold if AOSP_ROOT is valid
if [ -n "${AOSP_ROOT:-}" ] && [ -d "$AOSP_ROOT/packages/apps" ]; then
  APP_DIR="$AOSP_ROOT/packages/apps/OverPulseDesktop"
  mkdir -p "$APP_DIR/src/com/overpulse/desktop/ui" "$APP_DIR/res/drawable" "$APP_DIR/res/values"
  atomic_write "$APP_DIR/Android.bp" <<'EOF'
android_app {
    name: "OverPulseDesktop",
    srcs: ["src/**/*.kt"],
    resource_dirs: ["res"],
    manifest: "AndroidManifest.xml",
    platform_apis: true,
    certificate: "platform",
    privileged: true,
    static_libs: ["kotlin-stdlib"],
}
EOF
  atomic_write "$APP_DIR/AndroidManifest.xml" <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    package="com.overpulse.desktop">
    <application android:label="@string/app_name" android:hardwareAccelerated="true">
        <activity android:name=".ui.OverPulseDesktopActivity"
            android:exported="true"
            android:launchMode="singleTask"
            android:resizeableActivity="true">
            <intent-filter>
                <action android:name="android.intent.action.MAIN" />
                <category android:name="android.intent.category.HOME" />
                <category android:name="android.intent.category.SECONDARY_HOME" />
                <category android:name="android.intent.category.DEFAULT" />
            </intent-filter>
        </activity>
    </application>
</manifest>
EOF
  atomic_write "$APP_DIR/src/com/overpulse/desktop/ui/OverPulseDesktopActivity.kt" <<'EOF'
package com.overpulse.desktop.ui

import android.app.Activity
import android.graphics.Color
import android.os.Bundle
import android.webkit.WebView

class OverPulseDesktopActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val shell = WebView(this)
        shell.setBackgroundColor(Color.parseColor("#090E1A"))
        shell.settings.javaScriptEnabled = true
        shell.settings.allowFileAccess = true
        setContentView(shell)
        shell.loadUrl("file:///system/etc/overpulse/desktop/desktop-shell.html")
    }
}
EOF
  atomic_write "$APP_DIR/res/values/strings.xml" <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <string name="app_name">OverPulse Desktop Mode</string>
</resources>
EOF
fi

# 11. Execute optimize, audit, mode check, and release pack
"$STAGE_BIN/overpulse-optimize"
"$STAGE_BIN/overpulse-ultron-audit"
"$STAGE_BIN/overpulse-desktop-mode" status
"$STAGE_BIN/overpulse-pack-release" "$VERSION"
