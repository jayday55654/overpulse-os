#!/usr/bin/env bash
# Patch a raw Android 18 Beta ARM64 GSI system.img with the OverPulse OS v2.6
# payload without syncing or building AOSP. This is the fast GSI/patch route.
#
# Usage:
#   tools/patch-a18-gsi.sh <raw-system-as-root.img>
#
# Inputs (environment):
#   OVERPULSE_STAGE_ROOT   agent-master stage with system/bin, system_ext/bin,
#                          system/etc/overpulse, init rc, permissions
#   OVERPULSE_APK_DIR      OverpulseLauncher.apk, OverPulseDesktop.apk,
#                          OverPulsePlayHub.apk
#   OVERPULSE_RUNTIME_DIR  static ARM64 curl and bash-linux-aarch64
#   OVERPULSE_REPO         repo root (default: parent of this script's dir)
#
# The image is modified in place. Keep a raw base copy for safe rollback.
set -euo pipefail

IMG="${1:-}"
[ -n "$IMG" ] && [ -f "$IMG" ] || { echo "usage: $0 <raw-system-as-root.img>" >&2; exit 2; }
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="${OVERPULSE_REPO:-$(cd "$HERE/.." && pwd)}"
STAGE="${OVERPULSE_STAGE_ROOT:-}"
APK_DIR="${OVERPULSE_APK_DIR:-}"
RUNTIME_DIR="${OVERPULSE_RUNTIME_DIR:-}"

die() { printf 'patch-a18-gsi: %s\n' "$*" >&2; exit 1; }
note() { printf 'patch-a18-gsi: %s\n' "$*"; }

for t in debugfs e2fsck blkid python3; do
  command -v "$t" >/dev/null 2>&1 || die "missing tool: $t"
done
[ -d "$STAGE/system/etc/overpulse" ] || die "missing OVERPULSE_STAGE_ROOT payload: $STAGE"
[ -f "$APK_DIR/OverpulseLauncher.apk" ] || die "missing launcher APK in $APK_DIR"
[ -f "$APK_DIR/OverPulseDesktop.apk" ] || die "missing desktop APK in $APK_DIR"
[ -f "$APK_DIR/OverPulsePlayHub.apk" ] || die "missing PlayHub APK in $APK_DIR"
[ -f "$RUNTIME_DIR/curl" ] || die "missing static curl in $RUNTIME_DIR"
[ -f "$RUNTIME_DIR/bash-linux-aarch64" ] || die "missing static bash in $RUNTIME_DIR"
[ -s "$RUNTIME_DIR/cacert.pem" ] || die "missing public CA bundle cacert.pem in $RUNTIME_DIR"
[ "$(blkid -o value -s TYPE "$IMG" 2>/dev/null || true)" = "ext4" ] || die "not raw ext4: $IMG"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
PAY="$WORK/payload"
SELINUX_VALUE="$WORK/selinux_system_file"
printf 'u:object_r:system_file:s0\0' > "$SELINUX_VALUE"

normalize_shebang() {
  python3 - "$1" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1])
try:
    raw = p.read_bytes()
except OSError:
    raise SystemExit(0)
if not raw.startswith(b"#!"):
    raise SystemExit(0)
line, sep, rest = raw.partition(b"\n")
text = line.decode("utf-8", "replace")
new = None
if "bash" in text and ("/usr/bin/env" in text or text.strip() in ("#!/bin/bash", "#!/usr/bin/bash")):
    new = "#!/system/bin/bash"
elif text.strip() in ("#!/usr/bin/env sh", "#!/bin/sh", "#!/usr/bin/sh"):
    new = "#!/system/bin/sh"
if new is not None and line != new.encode():
    p.write_bytes(new.encode() + sep + rest)
PY
  chmod 0755 "$1"
}

install_file() {
  local src="$1" dst="$2" mode="$3"
  mkdir -p "$(dirname "$dst")"
  cp "$src" "$dst"
  if [ "${dst##*.}" = "sh" ] || [ "$mode" = "0755" ]; then
    case "$(head -c 2 "$dst" 2>/dev/null || true)" in
      '#!') normalize_shebang "$dst" ;;
      *) chmod "$mode" "$dst" ;;
    esac
  else
    chmod "$mode" "$dst"
  fi
}

# ---------------------------------------------------------------------------
# 1. New v2.6 agent stage payload: /system/bin, /system_ext/bin, configs, init.
# ---------------------------------------------------------------------------
mkdir -p "$PAY/system/bin" "$PAY/system/system_ext/bin" \
         "$PAY/system/etc/init" "$PAY/system/etc/overpulse" \
         "$PAY/system/etc/permissions" "$PAY/system/etc/profile.d" \
         "$PAY/system/system_ext/etc/permissions" \
         "$PAY/system/opt/overpulse-os" \
         "$PAY/system/system_ext/priv-app/OverPulseDesktop" \
         "$PAY/system/system_ext/priv-app/OverPulsePlayHub"

for src in "$STAGE/system/bin"/overpulse-* "$REPO/bin"/overpulse-*; do
  [ -f "$src" ] || continue
  name="$(basename "$src")"
  case "$name" in
    *.sh) name="overpulse-fetch-models" ;;
  esac
  # Staged files are generated from the latest source; never overwrite them
  # with an older repo copy of the same tool.
  if [ -f "$STAGE/system/bin/$name" ] && [ "$src" != "$STAGE/system/bin/$name" ]; then
    continue
  fi
  [ -f "$PAY/system/bin/$name" ] && continue
  install_file "$src" "$PAY/system/bin/$name" 0755
done
# Keep the requested .sh helper name available in both binary directories.
cp "$STAGE/system/bin/overpulse-fetch-models" "$PAY/system/bin/overpulse-fetch-models.sh"
normalize_shebang "$PAY/system/bin/overpulse-fetch-models.sh"

for src in "$PAY/system/bin"/overpulse-*; do
  [ -f "$src" ] || continue
  install_file "$src" "$PAY/system/system_ext/bin/$(basename "$src")" 0755
done

# Agent Settings shared constants and helper tools (non-secret).
[ -f "$REPO/config/overpulse/agent-settings.env" ] \
  && install_file "$REPO/config/overpulse/agent-settings.env" "$PAY/system/etc/overpulse/agent-settings.env" 0644

# Stage configs (theme fixer outputs, control center, audio EQ, desktop, slots,
# system props, models manifest, launcher config, permissions).
while IFS= read -r src; do
  rel="${src#"$STAGE/system/"}"
  case "$rel" in
    bin/*|system_ext/bin/*) continue ;;
  esac
  install_file "$src" "$PAY/system/$rel" 0644
done < <(find "$STAGE/system" -type f | LC_ALL=C sort)
while IFS= read -r src; do
  rel="${src#"$STAGE/system_ext/"}"
  install_file "$src" "$PAY/system/system_ext/$rel" 0644
done < <(find "$STAGE/system_ext" -type f | LC_ALL=C sort)

# Make sure the staged model manifest and helper have the expected names.
[ -f "$PAY/system/etc/overpulse/models-manifest.json" ] || die "models-manifest.json missing from stage"
cp "$PAY/system/bin/overpulse-fetch-models.sh" "$PAY/system/etc/overpulse/overpulse-fetch-models.sh"
chmod 0644 "$PAY/system/etc/overpulse/overpulse-fetch-models.sh"

# ---------------------------------------------------------------------------
# 2. Legacy OverPulse runtime payload under /system/opt/overpulse-os.
# ---------------------------------------------------------------------------
LEGACY="$PAY/system/opt/overpulse-os"
mkdir -p "$LEGACY/bin" "$LEGACY/hub-ui" "$LEGACY/config/overpulse"
for f in aicore-android.sh aicore-pc.sh bgworker.sh start.sh \
         overpulse-autocheck.sh overpulse-startup.sh boot-hook.sh \
         setup.sh install.sh uninstall.sh README.md PROBLEMS-AND-FIXES.md SHA256SUMS \
         android-worker.sh overpulse-all-in.sh overpulse-auto-repair.sh \
         apply-overpulse-tier.sh overpulse-tier-early.sh; do
  [ -f "$REPO/$f" ] || die "missing repo file: $f"
  if [ "${f##*.}" = "sh" ]; then
    install_file "$REPO/$f" "$LEGACY/$f" 0755
  else
    install_file "$REPO/$f" "$LEGACY/$f" 0644
  fi
done
for f in server.py index.html mood_state.py; do
  [ -f "$REPO/hub-ui/$f" ] || continue
  install_file "$REPO/hub-ui/$f" "$LEGACY/hub-ui/$f" 0644
done
for f in stack-versions.json obtainium-apps.json privacy-net.conf gaming-profiles.json \
         layout-modes.json keymap-cpugpu-hub.json device-care.json maps-sources.json \
         camera-ai.json os_modes.json modes.json background-ai-roles.json \
         llama-fast-flags.env first-boot.json ai-slots.json lockscreen-assistant.json \
         mood-lockscreen.json nav-circle.json command-center.json stack-versions-2026.json \
         models-manifest.json agent-settings.env; do
  [ -f "$REPO/config/overpulse/$f" ] || continue
  install_file "$REPO/config/overpulse/$f" "$LEGACY/config/overpulse/$f" 0644
done
if [ -f "$REPO/config/overpulse/opencode/opencode.json" ]; then
  install_file "$REPO/config/overpulse/opencode/opencode.json" "$LEGACY/config/overpulse/opencode/opencode.json" 0644
fi
for f in overpulse-all-in.sh overpulse-auto-repair.sh apply-overpulse-tier.sh \
         overpulse-tier-early.sh bin/overpulse-hub-ui bin/overpulse-hub-scan \
         bin/overpulse-supervisor bin/overpulse-pc-launch bin/overpulse-upgrade-manager \
         bin/overpulse-dev-doctor bin/overpulse-dev-profile bin/overpulse-os-package \
         bin/overpulse-os-patch bin/overpulse-super-optimize bin/overpulse-layout-patch \
         bin/overpulse-hub-tune bin/overpulse-su-gate bin/overpulse-map-helper \
         bin/overpulse-camera-helper bin/overpulse-device-care bin/overpulse-opencode \
         bin/overpulse-bg-ai bin/overpulse-ai-fast bin/overpulse-ai-slot \
         bin/overpulse-mood-drawer bin/overpulse-nav-circle bin/overpulse-ultron \
         bin/overpulse-profile-pack bin/overpulse-game-handoff bin/overpulse-snapshot \
         bin/overpulse-self-heal bin/overpulse-bench-loop bin/overpulse-recipe \
         bin/overpulse-plugin bin/overpulse-sandbox; do
  [ -f "$REPO/$f" ] || continue
  install_file "$REPO/$f" "$LEGACY/${f##*/}" 0755
done
install_file "$PAY/system/bin/overpulse-fetch-models.sh" "$LEGACY/overpulse-fetch-models.sh" 0755
install_file "$PAY/system/bin/overpulse-fetch-models.sh" "$LEGACY/bin/overpulse-fetch-models.sh" 0755
install_file "$PAY/system/bin/overpulse-agent-save-key" "$LEGACY/overpulse-agent-save-key" 0755
install_file "$PAY/system/bin/overpulse-ultron-server" "$LEGACY/overpulse-ultron-server" 0755
install_file "$PAY/system/bin/overpulse-set-home" "$LEGACY/overpulse-set-home" 0755

cat > "$PAY/system/etc/profile.d/overpulse.sh" <<'EOF'
# Overpulse OS startup check for interactive shells.
if [ -n "${BASH_VERSION:-}" ] && [ -f "/system/opt/overpulse-os/overpulse-startup.sh" ]; then
  . "/system/opt/overpulse-os/overpulse-startup.sh"
fi
EOF

cat > "$PAY/system/etc/init/overpulse.rc" <<'EOF'
# Overpulse OS boot service: starts the user-space runtime after Android boots.
service overpulse /system/bin/sh /system/opt/overpulse-os/boot-hook.sh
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
service overpulse-tier /system/bin/sh /system/opt/overpulse-os/overpulse-tier-early.sh
    class late_start
    user root
    group root
    oneshot
    disabled
    seclabel u:r:shell:s0

on early-boot
    start overpulse-tier
EOF
bash "$HERE/validate-init-rc.sh" "$PAY/system/etc/init/overpulse.rc" \
  || die "generated overpulse.rc failed init rc validation"
chmod 0644 "$PAY/system/etc/init/overpulse.rc"

# ---------------------------------------------------------------------------
# 3. Static ARM64 runtime (GSI has no bash or curl) and license notes.
# ---------------------------------------------------------------------------
install_file "$RUNTIME_DIR/bash-linux-aarch64" "$PAY/system/bin/bash" 0755
install_file "$RUNTIME_DIR/curl" "$PAY/system/bin/curl" 0755
install_file "$RUNTIME_DIR/cacert.pem" "$PAY/system/etc/overpulse/cacert.pem" 0644
# Static musl curl reads /etc/resolv.conf for DNS; the GSI has none. Keep public
# resolvers so the first-boot model downloader can resolve Hugging Face.
cat > "$PAY/system/etc/resolv.conf" <<'EOF'
# OverPulse OS public DNS fallback for static curl in the GSI.
nameserver 8.8.8.8
nameserver 1.1.1.1
EOF
chmod 0644 "$PAY/system/etc/resolv.conf"
cat > "$PAY/system/etc/overpulse/third-party-runtime.txt" <<'EOF'
OverPulse OS v2.6 static ARM64 runtime (packaged in the system image only)
- /system/bin/bash: GNU Bash 5.2.015 static aarch64 (musl), GPL-3.0-or-later
  Source: https://github.com/robxu9/bash-static/releases/download/5.2.015-1.2.3-2/bash-linux-aarch64
  SHA-256: 8877ad33344af461ed801066322fd9a7808cd73e4e81087da228e32e8fad54ca
- /system/bin/curl: curl 8.24.0 static aarch64 (musl), curl license
  Source: https://github.com/stunnel/static-curl/releases/download/8.24.0/curl-linux-aarch64-musl-8.24.0.tar.xz
  SHA-256: da4d3e5d72771f45c864a72fb90c4bbd283339acd5a113a08066de74821c7da4
- /system/etc/overpulse/cacert.pem: Mozilla CA root bundle from https://curl.se/ca/cacert.pem
  (public certificates only; TLS verification bundle for static curl)
These binaries are not stored in the git repository. License texts are available at the source URLs.
EOF
chmod 0644 "$PAY/system/etc/overpulse/third-party-runtime.txt"

# ---------------------------------------------------------------------------
# 4. v2.6 APKs (desktop and PlayHub). Launcher is injected separately by
#    inject-launcher-apk.sh --keep-stock.
# ---------------------------------------------------------------------------
install_file "$APK_DIR/OverPulseDesktop.apk" "$PAY/system/system_ext/priv-app/OverPulseDesktop/OverPulseDesktop.apk" 0644
install_file "$APK_DIR/OverPulsePlayHub.apk" "$PAY/system/system_ext/priv-app/OverPulsePlayHub/OverPulsePlayHub.apk" 0644

# Hard stop if any secret file slipped into the payload.
if find "$PAY" \( -name 'cloud-keys.env' -o -name 'play-certification.json' -o -name '*.keystore' -o -name '*.jks' \) | grep -q .; then
  find "$PAY" \( -name 'cloud-keys.env' -o -name 'play-certification.json' -o -name '*.keystore' -o -name '*.jks' \) >&2
  die "secret file found in payload"
fi

# ---------------------------------------------------------------------------
# 5. Merge overpulse-system.prop into /system/build.prop before branding.
# ---------------------------------------------------------------------------
debugfs -R "cat /system/build.prop" "$IMG" > "$WORK/build.prop.orig" 2>/dev/null \
  || die "not an Android system-as-root image (missing /system/build.prop)"
cp "$WORK/build.prop.orig" "$WORK/build.prop.new"
python3 - "$WORK/build.prop.new" "$PAY/system/etc/overpulse/overpulse-system.prop" <<'PY'
import sys
from pathlib import Path

prop = Path(sys.argv[1])
extra = Path(sys.argv[2])
text = prop.read_text(encoding="utf-8", errors="replace")
existing = set()
for line in text.splitlines():
    s = line.strip()
    if s and not s.startswith("#") and "=" in s:
        existing.add(s.split("=", 1)[0].strip())
add = []
for line in extra.read_text(encoding="utf-8", errors="replace").splitlines():
    s = line.strip()
    if not s or s.startswith("#") or "=" not in s:
        continue
    key = s.split("=", 1)[0].strip()
    if key not in existing:
        add.append(s)
        existing.add(key)
if add:
    if not text.endswith("\n"):
        text += "\n"
    text += "\n# OverPulse OS system properties\n" + "\n".join(add) + "\n"
prop.write_text(text, encoding="utf-8", newline="\n")
PY
printf '%s\n' "$(stat -c %a "$WORK/build.prop.orig")" > "$WORK/build.prop.mode" || true

# ---------------------------------------------------------------------------
# 6. Write payload into ext4 with debugfs and keep SELinux labels.
# ---------------------------------------------------------------------------
img_has() { debugfs -R "stat $1" "$IMG" 2>/dev/null | grep -q '^Inode:'; }
label_system_file() {
  debugfs -w -R "ea_set -f $SELINUX_VALUE $1 security.selinux" "$IMG" >/dev/null 2>&1 || true
}
has_system_label() {
  debugfs -R "ea_list $1" "$IMG" 2>/dev/null | grep -q 'security.selinux.*system_file'
}

if ! debugfs -R "stat /system/etc/overpulse" "$IMG" >/dev/null 2>&1; then
  for d in /system/bin /system/etc /system/etc/init /system/etc/overpulse /system/etc/profile.d \
           /system/etc/permissions /system/opt /system/opt/overpulse-os \
           /system/system_ext /system/system_ext/bin /system/system_ext/etc \
           /system/system_ext/etc/permissions /system/system_ext/priv-app \
           /system/priv-app; do
    if ! img_has "$d"; then
      debugfs -w -R "mkdir $d" "$IMG" >/dev/null 2>&1 || true
      img_has "$d" || die "could not create directory $d"
    fi
    label_system_file "$d"
  done
fi

while IFS= read -r d; do
  r="${d#$PAY}"
  if ! img_has "$r"; then
    debugfs -w -R "mkdir $r" "$IMG" >/dev/null 2>&1 || true
    img_has "$r" || die "could not create directory $r"
  fi
  label_system_file "$r"
done < <(find "$PAY" -mindepth 1 -type d | LC_ALL=C sort)

while IFS= read -r f; do
  r="${f#$PAY}"
  mode="0100644"
  if [ -x "$f" ]; then mode="0100755"; fi
  if img_has "$r"; then
    debugfs -w -R "rm $r" "$IMG" >/dev/null 2>&1 || true
  fi
  debugfs -w -R "write $f $r" "$IMG" >/dev/null 2>&1 || true
  img_has "$r" || die "could not write $r into image (free space?)"
  debugfs -w -R "sif $r mode $mode" "$IMG" >/dev/null 2>&1 || true
  label_system_file "$r"
done < <(find "$PAY" -type f | LC_ALL=C sort)

# Replace /system/build.prop with the merged property file.
debugfs -w -R "rm /system/build.prop" "$IMG" >/dev/null 2>&1 || true
e2fsck -fy "$IMG" >/dev/null 2>&1 || true
e2fsck -fn "$IMG" >/dev/null 2>&1 || die "e2fsck failed after removing build.prop"
debugfs -w -R "write $WORK/build.prop.new /system/build.prop" "$IMG" >/dev/null 2>&1 || true
img_has /system/build.prop || die "could not write merged build.prop"
debugfs -w -R "sif /system/build.prop mode 0100600" "$IMG" >/dev/null 2>&1 || true
label_system_file /system/build.prop
debugfs -R "cat /system/build.prop" "$IMG" 2>/dev/null | cmp -s - "$WORK/build.prop.new" \
  || die "merged build.prop content mismatch"

# Inject launcher but keep stock Launcher3QuickStep available as fallback.
OVERPULSE_REPO="$REPO" bash "$HERE/inject-launcher-apk.sh" --keep-stock "$IMG" "$APK_DIR/OverpulseLauncher.apk"

# Brand identity properties (OVERPULSE Gaming OS v2.6, Android 18 Beta GSI).
bash "$HERE/brand-overpulse-image.sh" "$IMG"

# ---------------------------------------------------------------------------
# 7. Post-patch sanity checks on the raw image.
# ---------------------------------------------------------------------------
for r in /system/bin/bash /system/bin/curl /system/bin/overpulse-fetch-models.sh \
         /system/bin/overpulse-fetch-models /system/bin/overpulse-agent-save-key \
         /system/bin/overpulse-ultron-server /system/bin/overpulse-set-home \
         /system/system_ext/bin/overpulse-first-boot \
         /system/system_ext/bin/overpulse-fetch-models \
         /system/etc/overpulse/models-manifest.json \
         /system/etc/overpulse/agent-settings.env \
         /system/etc/overpulse/cacert.pem /system/etc/resolv.conf \
         /system/etc/init/init.overpulse.rc /system/etc/init/overpulse.rc \
         /system/opt/overpulse-os/boot-hook.sh /system/opt/overpulse-os/hub-ui/index.html \
         /system/opt/overpulse-os/overpulse-fetch-models.sh \
         /system/system_ext/priv-app/OverPulseDesktop/OverPulseDesktop.apk \
         /system/system_ext/priv-app/OverPulsePlayHub/OverPulsePlayHub.apk \
         /system/priv-app/OverpulseLauncher/OverpulseLauncher.apk; do
  img_has "$r" || die "missing after patch: $r"
done
while IFS= read -r p; do
  r="${p#$PAY}"
  has_system_label "$r" || die "missing SELinux label after patch: $r"
done < <(find "$PAY" -mindepth 1 | LC_ALL=C sort)
has_system_label /system/build.prop || die "missing SELinux label after patch: /system/build.prop"
debugfs -R "cat /system/etc/init/overpulse.rc" "$IMG" > "$WORK/overpulse.rc.check" 2>/dev/null \
  || die "could not read /system/etc/init/overpulse.rc after patch"
grep -q 'start overpulse' "$WORK/overpulse.rc.check" \
  || die "legacy overpulse.rc does not start overpulse"
debugfs -R "cat /system/etc/init/init.overpulse.rc" "$IMG" > "$WORK/init.overpulse.rc.check" 2>/dev/null \
  || die "could not read /system/etc/init/init.overpulse.rc after patch"
grep -q 'TMPDIR' "$WORK/init.overpulse.rc.check" \
  || die "init.overpulse.rc missing TMPDIR wiring"
POLICY_CHECK="$WORK/plat_sepolicy.cil"
if debugfs -R "cat /system/etc/selinux/plat_sepolicy.cil" "$IMG" > "$POLICY_CHECK" 2>/dev/null && [ -s "$POLICY_CHECK" ]; then
  bash "$HERE/validate-init-rc.sh" --sepolicy "$POLICY_CHECK" \
    "$WORK/overpulse.rc.check" "$WORK/init.overpulse.rc.check" \
    || die "patched init rc files failed validation against image sepolicy"
else
  bash "$HERE/validate-init-rc.sh" "$WORK/overpulse.rc.check" "$WORK/init.overpulse.rc.check" \
    || die "patched init rc files failed init rc validation"
fi
e2fsck -fn "$IMG" >/dev/null 2>&1 || die "e2fsck failed after patch"
note "raw image patched and e2fsck clean: $IMG"
