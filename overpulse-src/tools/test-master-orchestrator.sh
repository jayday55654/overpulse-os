#!/usr/bin/env bash
# Self-test for overpulse-master.sh. Runs in temporary HOME trees.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
MASTER="$REPO/overpulse-master.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

pass=0
fail=0
ok() { printf 'ok    %s\n' "$*"; pass=$((pass + 1)); }
bad() { printf 'FAIL  %s\n' "$*" >&2; fail=$((fail + 1)); }

for t in bash python3 sha256sum grep tar find cmp; do
  command -v "$t" >/dev/null 2>&1 || { echo "missing tool: $t" >&2; exit 1; }
done

CORE_TOOLS=(
  overpulse-ultron-audit overpulse-optimize overpulse-pack-release
  overpulse-gaming-hud overpulse-ultron-advisor overpulse-ultron-ask
  overpulse-mood-drawer overpulse-nav-circle overpulse-ultron
)

if [ -x "$MASTER" ] && bash -n "$MASTER"; then
  ok "master orchestrator exists and passes syntax check"
else
  bad "master orchestrator is missing or invalid"
fi

HELP_HOME="$TMP/help-home"
mkdir -p "$HELP_HOME"
if HOME="$HELP_HOME" bash "$MASTER" --help > "$TMP/help.out" 2> "$TMP/help.err" \
  && [ ! -s "$TMP/help.err" ] \
  && grep -qF 'Usage: bash overpulse-master.sh' "$TMP/help.out" \
  && grep -qF -- '--unify-pc' "$TMP/help.out" \
  && [ -z "$(find "$HELP_HOME" -mindepth 1 -print -quit)" ]; then
  ok "master help lists modes without writing files"
else
  bad "master help failed or wrote files"
fi

set +e
HOME="$TMP/bad-home" bash "$MASTER" --unknown > "$TMP/bad.out" 2> "$TMP/bad.err"
unknown_rc=$?
HOME="$TMP/bad-home" bash "$MASTER" --version > "$TMP/ver.out" 2> "$TMP/ver.err"
ver_rc=$?
set -e
if [ "$unknown_rc" -eq 2 ] && [ "$ver_rc" -eq 2 ]; then
  ok "master rejects unknown flags and missing --version values with exit 2"
else
  bad "master bad flag exit codes are wrong"
fi

# --- Stage-only -------------------------------------------------------------
HOME1="$TMP/home1"
STAGE1="$HOME1/overpulse-os-stage"
mkdir -p "$HOME1/.config/overpulse" "$HOME1/bin" "$STAGE1/system/bin"
printf '{"custom":"keep"}\n' > "$HOME1/.config/overpulse/gaming-hud.json"
printf '#!/usr/bin/env bash\necho old-user\n' > "$HOME1/bin/overpulse-optimize"
printf '#!/usr/bin/env bash\necho old-stage\n' > "$STAGE1/system/bin/overpulse-optimize"
printf '#!/usr/bin/env bash\necho old-first-boot\n' > "$STAGE1/system/bin/overpulse-first-boot"
chmod 755 "$HOME1/bin/overpulse-optimize" "$STAGE1/system/bin/overpulse-optimize" \
  "$STAGE1/system/bin/overpulse-first-boot"

if HOME="$HOME1" bash "$MASTER" --stage-only > "$TMP/stage.out" 2> "$TMP/stage.err" \
  && [ ! -s "$TMP/stage.err" ] \
  && grep -qF 'Staged ' "$TMP/stage.out"; then
  stage_ok=1
  for name in "${CORE_TOOLS[@]}"; do
    [ -x "$HOME1/bin/$name" ] || stage_ok=0
    [ -x "$STAGE1/system/bin/$name" ] || stage_ok=0
    cmp -s "$REPO/bin/$name" "$HOME1/bin/$name" || stage_ok=0
    cmp -s "$REPO/bin/$name" "$STAGE1/system/bin/$name" || stage_ok=0
  done
  [ -x "$STAGE1/system/bin/overpulse-first-boot" ] || stage_ok=0
  cmp -s "$REPO/bin/overpulse-first-boot" "$STAGE1/system/bin/overpulse-first-boot" || stage_ok=0
  grep -qF 'overpulse-optimize' "$STAGE1/system/bin/overpulse-first-boot" || stage_ok=0
  grep -qF 'overpulse-pack-release' "$STAGE1/system/bin/overpulse-first-boot" || stage_ok=0
  grep -qF '"custom":"keep"' "$HOME1/.config/overpulse/gaming-hud.json" || stage_ok=0
  for cfg in mood-lockscreen.json nav-circle.json command-center.json desktop.json first-boot.json; do
    [ -s "$HOME1/.config/overpulse/$cfg" ] || stage_ok=0
    [ -s "$STAGE1/system/etc/overpulse/$cfg" ] || stage_ok=0
  done
  for ui in lockscreen-mood-drawer.html nav-circle-overlay.html gaming-hud-overlay.html; do
    [ -s "$HOME1/.config/overpulse/$ui" ] || stage_ok=0
    [ -s "$STAGE1/system/etc/overpulse/ui/$ui" ] || stage_ok=0
  done
  [ -s "$HOME1/.local/share/aicore/slots.json" ] || stage_ok=0
  [ -s "$STAGE1/system/etc/overpulse/aicore/slots.json" ] || stage_ok=0
  backup_dir="$(find "$HOME1/.local/state/overpulse/master-backups" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
  [ -n "$backup_dir" ] || stage_ok=0
  grep -qF 'old-user' "$backup_dir/bin-overpulse-optimize.bak" || stage_ok=0
  grep -qF 'old-stage' "$backup_dir/stage-overpulse-optimize.bak" || stage_ok=0
  grep -qF 'old-first-boot' "$backup_dir/stage-overpulse-first-boot.bak" || stage_ok=0
  if [ "$stage_ok" = 1 ]; then
    ok "stage-only copies core tools, seeds configs/UI/slots, and backs up old files"
  else
    bad "stage-only output is wrong"
  fi
else
  bad "master stage-only failed: $(cat "$TMP/stage.err" 2>/dev/null)"
fi

# --- Audit ------------------------------------------------------------------
if HOME="$HOME1" bash "$MASTER" --audit > "$TMP/audit.json" 2> "$TMP/audit.err" \
  && [ ! -s "$TMP/audit.err" ] \
  && cmp -s "$TMP/audit.json" "$HOME1/.local/state/overpulse/ultron-audit.json" \
  && python3 - "$TMP/audit.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["schema"] == "overpulse-ultron-audit-v1", d
assert d["workers"]["overpulse-ultron-audit"]["executable"] is True, d
assert d["workers"]["overpulse-optimize"]["executable"] is True, d
assert d["workers"]["overpulse-pack-release"]["executable"] is True, d
assert d["configs_and_ui"][".config/overpulse/gaming-hud.json"] is True, d
assert d["configs_and_ui"][".config/overpulse/mood-lockscreen.json"] is True, d
assert d["slots_json_valid"] is True, d
assert d["first_boot"]["found"] is True and d["first_boot"]["seeds_audit"] is True, d
PY
then
  ok "audit mode prints JSON and saves the audit report"
else
  bad "audit mode failed: $(cat "$TMP/audit.err" 2>/dev/null)"
fi

# --- Optimize ---------------------------------------------------------------
if HOME="$HOME1" bash "$MASTER" --optimize > "$TMP/opt.json" 2> "$TMP/opt.err" \
  && [ ! -s "$TMP/opt.err" ] \
  && python3 - "$TMP/opt.json" "$HOME1/.local/state/overpulse/optimizer-state.json" <<'PY'
import json, sys
result = json.load(open(sys.argv[1], encoding="utf-8"))
state = json.load(open(sys.argv[2], encoding="utf-8"))
assert result["schema"] == "overpulse-optimizer-result-v1", result
assert result["status"] in ("optimized", "noop_optimal"), result
assert state["schema"] == "overpulse-optimizer-state-v1", state
assert set(result["missing_workers"]) <= {"overpulse-pc-compat", "overpulse-ai-route"}, result["missing_workers"]
PY
then
  ok "optimize mode runs one cycle and writes optimizer state"
else
  bad "optimize mode failed: $(cat "$TMP/opt.err" 2>/dev/null)"
fi

# --- Unify PC ---------------------------------------------------------------
if HOME="$HOME1" bash "$MASTER" --unify-pc > "$TMP/pc.out" 2> "$TMP/pc.err" \
  && [ ! -s "$TMP/pc.err" ] \
  && [ -x "$HOME1/bin/overpulse-pc-compat" ] \
  && [ -x "$STAGE1/system/bin/overpulse-pc-compat" ] \
  && cmp -s "$HOME1/bin/overpulse-pc-compat" "$STAGE1/system/bin/overpulse-pc-compat" \
  && [ -s "$HOME1/.config/overpulse/pc-compat.json" ] \
  && [ -s "$STAGE1/system/etc/overpulse/pc-compat.json" ] \
  && [ "$(HOME="$HOME1" "$HOME1/bin/overpulse-pc-compat" status | grep -c 'lock=CLEAR fex=True box64=True proton=True')" = 1 ]; then
  ok "unify-pc installs, merges, and stages PC compatibility CLI and config"
else
  bad "unify-pc mode failed: $(cat "$TMP/pc.err" 2>/dev/null)"
fi

# --- Pack -------------------------------------------------------------------
if HOME="$HOME1" bash "$MASTER" --pack --version testmaster > "$TMP/pack.out" 2> "$TMP/pack.err" \
  && [ ! -s "$TMP/pack.err" ] \
  && grep -qF 'Verified SHA256SUMS and packed:' "$TMP/pack.out" \
  && find "$HOME1/overpulse-releases" -maxdepth 1 -type f -name 'overpulse-os-testmaster-*' ! -name '*.sha256' | grep -q . \
  && (cd "$STAGE1" && sha256sum -c SHA256SUMS >/dev/null); then
  ok "pack mode writes a verified release archive"
else
  bad "pack mode failed: $(cat "$TMP/pack.err" 2>/dev/null)"
fi

# --- All --------------------------------------------------------------------
HOME2="$TMP/home2"
all_ok=1
if ! HOME="$HOME2" bash "$MASTER" --all --version alltest > "$TMP/all.out" 2> "$TMP/all.err"; then
  all_ok=0
fi
[ ! -s "$TMP/all.err" ] || all_ok=0
[ -x "$HOME2/bin/overpulse-optimize" ] || all_ok=0
[ -x "$HOME2/overpulse-os-stage/system/bin/overpulse-first-boot" ] || all_ok=0
[ -x "$HOME2/bin/overpulse-pc-compat" ] || all_ok=0
[ -x "$HOME2/overpulse-os-stage/system/bin/overpulse-pc-compat" ] || all_ok=0
[ -s "$HOME2/.local/state/overpulse/optimizer-state.json" ] || all_ok=0
[ -s "$HOME2/.local/state/overpulse/ultron-audit.json" ] || all_ok=0
find "$HOME2/overpulse-releases" -maxdepth 1 -type f -name 'overpulse-os-alltest-*' ! -name '*.sha256' | grep -q . || all_ok=0
grep -qF 'Verified SHA256SUMS and packed:' "$TMP/all.out" || all_ok=0
(cd "$HOME2/overpulse-os-stage" && sha256sum -c SHA256SUMS >/dev/null) || all_ok=0
if [ "$all_ok" = 1 ]; then
  if ! python3 - "$HOME2/.local/state/overpulse/ultron-audit.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["schema"] == "overpulse-ultron-audit-v1", d
assert d["workers"]["overpulse-pc-compat"]["executable"] is True, d
assert d["configs_and_ui"][".config/overpulse/pc-compat.json"] is True, d
assert d["first_boot"]["seeds_audit"] is True, d
PY
  then
    all_ok=0
  fi
fi
if [ "$all_ok" = 1 ]; then
  ok "all mode stages, unifies PC, audits, optimizes, and packs"
else
  bad "all mode failed: $(cat "$TMP/all.err" 2>/dev/null)"
fi

printf 'result: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
