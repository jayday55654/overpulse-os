#!/usr/bin/env bash
# Self-test for overpulse-optimize, overpulse-pack-release, and overpulse-suite-master.sh.
# Runs in temporary HOME trees and never writes to the real user profile.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
OPT="$REPO/bin/overpulse-optimize"
PACK="$REPO/bin/overpulse-pack-release"
MASTER="$REPO/overpulse-suite-master.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

pass=0
fail=0
ok() { printf 'ok    %s\n' "$*"; pass=$((pass + 1)); }
bad() { printf 'FAIL  %s\n' "$*" >&2; fail=$((fail + 1)); }

for t in bash python3 sha256sum grep tar find stat cmp; do
  command -v "$t" >/dev/null 2>&1 || { echo "missing tool: $t" >&2; exit 1; }
done

# --- Static files and help --------------------------------------------------
if [ -x "$OPT" ] && [ -x "$PACK" ] && [ -x "$MASTER" ] \
  && bash -n "$OPT" && bash -n "$PACK" && bash -n "$MASTER"; then
  ok "optimizer, release packer, and suite master exist and pass syntax checks"
else
  bad "optimizer, release packer, or suite master is missing or invalid"
fi

HELP_HOME="$TMP/help-home"
mkdir -p "$HELP_HOME"
if HOME="$HELP_HOME" "$OPT" --help >"$TMP/opt-help.out" 2>"$TMP/opt-help.err" \
  && HOME="$HELP_HOME" "$PACK" --help >"$TMP/pack-help.out" 2>"$TMP/pack-help.err" \
  && HOME="$HELP_HOME" bash "$MASTER" --help >"$TMP/master-help.out" 2>"$TMP/master-help.err" \
  && [ ! -s "$TMP/opt-help.err" ] && [ ! -s "$TMP/pack-help.err" ] && [ ! -s "$TMP/master-help.err" ] \
  && grep -qF 'Usage: overpulse-optimize' "$TMP/opt-help.out" \
  && grep -qF 'Usage: overpulse-pack-release' "$TMP/pack-help.out" \
  && grep -qF 'Usage: bash overpulse-suite-master.sh' "$TMP/master-help.out" \
  && [ -z "$(find "$HELP_HOME" -mindepth 1 -print -quit)" ]; then
  ok "all three tools print help without writing files"
else
  bad "help mode failed or wrote files"
fi

# --- Optimizer --------------------------------------------------------------
OH="$TMP/opt-home"
mkdir -p "$OH/.config/overpulse" "$OH/.local/share/aicore" "$OH/bin" \
  "$OH/.local/state/aicore" "$OH/.local/state/overpulse/optimizer-backups"
for name in overpulse-mood-drawer overpulse-nav-circle overpulse-pc-compat \
  overpulse-ultron overpulse-ai-route overpulse-gaming-hud \
  overpulse-ultron-advisor overpulse-ultron-ask overpulse-ultron-audit \
  overpulse-pack-release; do
  printf '#!/usr/bin/env bash\nexit 0\n' > "$OH/bin/$name"
  chmod 755 "$OH/bin/$name"
done
printf '#!/usr/bin/env bash\nexit 0\n' > "$OH/bin/overpulse-optimize"
chmod 644 "$OH/bin/overpulse-optimize"
printf '{"ok":true,"state":"docked"}\n' > "$OH/.config/overpulse/mood-lockscreen.json"
printf '{"mode":"auto"}\n' > "$OH/.config/overpulse/nav-circle.json"
printf '{"slots":{}}\n' > "$OH/.local/share/aicore/slots.json"
printf 'old temp\n' > "$OH/.config/overpulse/old.json.tmp.1"
touch -d '2 days ago' "$OH/.config/overpulse/old.json.tmp.1"
printf 'new temp\n' > "$OH/.config/overpulse/new.json.tmp.2"
for n in 1 2 3 4 5 6; do
  mkdir -p "$OH/.local/state/overpulse/optimizer-backups/2026010${n}_000000"
  printf 'backup %s\n' "$n" > "$OH/.local/state/overpulse/optimizer-backups/2026010${n}_000000/file"
done
echo "test:lock" > "$OH/.local/state/aicore/active_workload"
if HOME="$OH" "$OPT" --once > "$TMP/deferred.json" 2> "$TMP/deferred.err" \
  && [ ! -s "$TMP/deferred.err" ] \
  && python3 - "$TMP/deferred.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["status"] == "deferred" and d["reason"] == "active_workload_lock", d
assert d["lock_age_sec"] >= 0, d
PY
then
  ok "optimizer defers while the workload lock is active"
else
  bad "optimizer did not defer on the workload lock"
fi
rm -f "$OH/.local/state/aicore/active_workload"

if HOME="$OH" "$OPT" --once --keep-backups 2 > "$TMP/opt1.json" 2> "$TMP/opt1.err" \
  && [ ! -s "$TMP/opt1.err" ] \
  && python3 - "$TMP/opt1.json" "$OH" <<'PY'
import json, os, sys
from pathlib import Path
d = json.load(open(sys.argv[1], encoding="utf-8"))
home = Path(sys.argv[2])
assert d["schema"] == "overpulse-optimizer-result-v1", d
assert d["status"] == "optimized" and d["dry_run"] is False, d
actions = d["actions"]
assert any(a.startswith("cleaned_stray_ok:") for a in actions), actions
assert "chmod_755:overpulse-optimize" in actions, actions
assert any(a.startswith("pruned_tmp:old.json.tmp.1") for a in actions), actions
assert sum(1 for a in actions if a.startswith("pruned_backup:")) == 4, actions
assert d["missing_workers"] == [], d["missing_workers"]
assert d["warnings"] == [], d["warnings"]
mood = json.loads((home / ".config/overpulse/mood-lockscreen.json").read_text(encoding="utf-8"))
assert "ok" not in mood and mood["state"] == "docked", mood
assert not (home / ".config/overpulse/old.json.tmp.1").exists()
assert (home / ".config/overpulse/new.json.tmp.2").exists()
assert os.access(home / "bin/overpulse-optimize", os.X_OK)
assert len(list((home / ".local/state/overpulse/optimizer-backups").iterdir())) == 2
state = json.loads((home / ".local/state/overpulse/optimizer-state.json").read_text(encoding="utf-8"))
assert state["schema"] == "overpulse-optimizer-state-v1" and state["cycle"] == 1, state
PY
then
  ok "optimizer cleans state, fixes CLI mode, prunes old temp files and backups, and writes state"
else
  bad "optimizer first run output is wrong: $(cat "$TMP/opt1.err" 2>/dev/null)"
fi

if HOME="$OH" "$OPT" --once --keep-backups 2 > "$TMP/opt2.json" 2> "$TMP/opt2.err" \
  && HOME="$OH" "$OPT" --once --keep-backups 2 > "$TMP/opt3.json" 2> "$TMP/opt3.err" \
  && [ ! -s "$TMP/opt2.err" ] && [ ! -s "$TMP/opt3.err" ] \
  && python3 - "$TMP/opt2.json" "$TMP/opt3.json" <<'PY'
import json, sys
second = json.load(open(sys.argv[1], encoding="utf-8"))
third = json.load(open(sys.argv[2], encoding="utf-8"))
assert second["actions"] == [] and second["warnings"] == [], second
assert third["status"] == "noop_optimal" and third["unchanged_since_last_pass"] is True, third
PY
then
  ok "optimizer second pass updates the digest and third pass reports noop_optimal"
else
  bad "optimizer repeat run output is wrong: $(cat "$TMP/opt2.err" "$TMP/opt3.err" 2>/dev/null)"
fi

OH2="$TMP/opt-warn-home"
mkdir -p "$OH2/.config/overpulse"
printf '{bad json\n' > "$OH2/.config/overpulse/nav-circle.json"
set +e
HOME="$OH2" "$OPT" --once > "$TMP/warn.json" 2> "$TMP/warn.err"
warn_rc=$?
HOME="$OH2" "$OPT" --once --strict > "$TMP/strict.json" 2> "$TMP/strict.err"
strict_rc=$?
HOME="$OH2" "$OPT" --loop 0 > "$TMP/badloop.out" 2> "$TMP/badloop.err"
badloop_rc=$?
set -e
if [ "$warn_rc" -eq 0 ] && [ "$strict_rc" -eq 1 ] && [ "$badloop_rc" -eq 2 ] \
  && python3 - "$TMP/warn.json" "$TMP/strict.json" <<'PY'
import json, sys
warn = json.load(open(sys.argv[1], encoding="utf-8"))
strict = json.load(open(sys.argv[2], encoding="utf-8"))
for d in (warn, strict):
    assert d["status"] == "warn", d
    assert any("invalid_json:nav-circle.json" in w for w in d["warnings"]), d
PY
then
  ok "optimizer warnings keep non-strict exit 0, strict exits 1, and bad --loop exits 2"
else
  bad "optimizer warning or strict exit behavior is wrong"
fi

# --- Release packer ---------------------------------------------------------
PSTAGE="$TMP/pack-stage"
mkdir -p "$PSTAGE/system/bin" "$PSTAGE/system/etc/overpulse"
printf '#!/usr/bin/env bash\necho good\n' > "$PSTAGE/system/bin/overpulse-good"
printf '#!/system/bin/sh\necho sh\n' > "$PSTAGE/system/bin/overpulse-sh"
printf '{"note":"not a shell script"}\n' > "$PSTAGE/system/bin/overpulse-data"
printf '{"demo":true}\n' > "$PSTAGE/system/etc/overpulse/demo.json"
PACK_OUT="$TMP/pack-out"
if OVERPULSE_STAGE_ROOT="$PSTAGE" OVERPULSE_RELEASE_OUT="$PACK_OUT" \
  "$PACK" testtag > "$TMP/pack.out" 2> "$TMP/pack.err" \
  && [ ! -s "$TMP/pack.err" ] \
  && grep -qF 'Verified SHA256SUMS and packed:' "$TMP/pack.out" \
  && [ -s "$PSTAGE/SHA256SUMS" ] \
  && (cd "$PSTAGE" && sha256sum -c SHA256SUMS >/dev/null) \
  && grep -qF './system/bin/overpulse-good' "$PSTAGE/SHA256SUMS" \
  && grep -qF './system/etc/overpulse/demo.json' "$PSTAGE/SHA256SUMS" \
  && [ ! -e "$PSTAGE/.SHA256SUMS.tmp" ] \
  && archive="$(find "$PACK_OUT" -maxdepth 1 -type f -name 'overpulse-os-testtag-*' ! -name '*.sha256' | head -n 1)" \
  && [ -n "$archive" ] && [ -s "$archive" ] && [ -s "${archive}.sha256" ] \
  && sha256sum -c "${archive}.sha256" >/dev/null; then
  if [[ "$archive" == *.tar.zst ]]; then
    list_out="$(zstd -dc "$archive" | tar -tf -)"
  else
    list_out="$(tar -tzf "$archive")"
  fi
  if printf '%s\n' "$list_out" | grep -q 'pack-stage/system/bin/overpulse-good' \
    && printf '%s\n' "$list_out" | grep -q 'pack-stage/SHA256SUMS'; then
    ok "release packer verifies stage checksums and writes a verified archive"
  else
    bad "release archive does not contain the expected stage files"
  fi
else
  bad "release packer failed: $(cat "$TMP/pack.err" 2>/dev/null)"
fi

BAD_STAGE="$TMP/bad-stage"
mkdir -p "$BAD_STAGE/system/bin"
printf '#!/usr/bin/env bash\nif then\n' > "$BAD_STAGE/system/bin/overpulse-bad"
BAD_OUT="$TMP/bad-out"
set +e
OVERPULSE_STAGE_ROOT="$BAD_STAGE" OVERPULSE_RELEASE_OUT="$BAD_OUT" \
  "$PACK" bad > "$TMP/pack-bad.out" 2> "$TMP/pack-bad.err"
bad_pack_rc=$?
OVERPULSE_STAGE_ROOT="$PSTAGE" OVERPULSE_RELEASE_OUT="$PACK_OUT" \
  "$PACK" '../bad' > "$TMP/pack-ver.out" 2> "$TMP/pack-ver.err"
bad_ver_rc=$?
set -e
if [ "$bad_pack_rc" -ne 0 ] && grep -qF 'syntax check failed' "$TMP/pack-bad.err" \
  && [ -z "$(find "$BAD_OUT" -type f -name 'overpulse-os-bad-*' 2>/dev/null -print -quit)" ] \
  && [ "$bad_ver_rc" -eq 2 ]; then
  ok "release packer rejects bad shell scripts and unsafe version tags"
else
  bad "release packer failure checks are wrong"
fi

# --- Suite master installer ------------------------------------------------
WHOME="$TMP/wrap-home"
WSTAGE="$WHOME/overpulse-os-stage"
mkdir -p "$WSTAGE/system/bin" "$WHOME/bin"
cat > "$WSTAGE/system/bin/overpulse-first-boot" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
for b in \
  overpulse-gaming-hud \
  overpulse-ultron-ask
do
  echo "$b"
done
EOF
chmod 755 "$WSTAGE/system/bin/overpulse-first-boot"
if HOME="$WHOME" bash "$MASTER" --stage-only > "$TMP/wrap1.out" 2> "$TMP/wrap1.err" \
  && [ ! -s "$TMP/wrap1.err" ] \
  && [ -x "$WHOME/bin/overpulse-optimize" ] && [ -x "$WHOME/bin/overpulse-pack-release" ] \
  && [ -x "$WSTAGE/system/bin/overpulse-optimize" ] && [ -x "$WSTAGE/system/bin/overpulse-pack-release" ] \
  && cmp -s "$OPT" "$WHOME/bin/overpulse-optimize" \
  && cmp -s "$PACK" "$WHOME/bin/overpulse-pack-release" \
  && cmp -s "$OPT" "$WSTAGE/system/bin/overpulse-optimize" \
  && cmp -s "$PACK" "$WSTAGE/system/bin/overpulse-pack-release" \
  && bash -n "$WSTAGE/system/bin/overpulse-first-boot" \
  && grep -qF 'overpulse-gaming-hud' "$WSTAGE/system/bin/overpulse-first-boot" \
  && [ "$(grep -cF 'overpulse-optimize' "$WSTAGE/system/bin/overpulse-first-boot")" = 1 ] \
  && [ "$(grep -cF 'overpulse-pack-release' "$WSTAGE/system/bin/overpulse-first-boot")" = 1 ] \
  && [ -s "$(find "$WHOME/.local/state/overpulse/suite-backups" -name 'overpulse-first-boot.bak' | head -n 1)" ]; then
  ok "suite master installs tools, patches an old first-boot seeder, and backs it up"
else
  bad "suite master stage-only failed: $(cat "$TMP/wrap1.err" 2>/dev/null)"
fi

if HOME="$WHOME" bash "$MASTER" --stage-only > "$TMP/wrap2.out" 2> "$TMP/wrap2.err" \
  && [ ! -s "$TMP/wrap2.err" ] \
  && [ "$(grep -cF 'overpulse-optimize' "$WSTAGE/system/bin/overpulse-first-boot")" = 1 ] \
  && [ "$(grep -cF 'overpulse-pack-release' "$WSTAGE/system/bin/overpulse-first-boot")" = 1 ] \
  && cmp -s "$OPT" "$WSTAGE/system/bin/overpulse-optimize"; then
  ok "suite master rerun does not duplicate first-boot entries"
else
  bad "suite master rerun duplicated entries or failed"
fi

WHOME2="$TMP/wrap-home2"
mkdir -p "$WHOME2/overpulse-os-stage/system/bin" "$WHOME2/bin"
if HOME="$WHOME2" bash "$MASTER" --stage-only > "$TMP/wrap3.out" 2> "$TMP/wrap3.err" \
  && [ ! -s "$TMP/wrap3.err" ] \
  && [ -x "$WHOME2/overpulse-os-stage/system/bin/overpulse-first-boot" ] \
  && cmp -s "$REPO/bin/overpulse-first-boot" "$WHOME2/overpulse-os-stage/system/bin/overpulse-first-boot" \
  && grep -qF 'overpulse-optimize' "$WHOME2/overpulse-os-stage/system/bin/overpulse-first-boot" \
  && grep -qF 'overpulse-pack-release' "$WHOME2/overpulse-os-stage/system/bin/overpulse-first-boot"; then
  ok "suite master copies the canonical first-boot seeder when the stage has none"
else
  bad "suite master failed to seed a missing first-boot seeder"
fi

if HOME="$WHOME" bash "$MASTER" --all --version test > "$TMP/wrap-all.out" 2> "$TMP/wrap-all.err" \
  && [ ! -s "$TMP/wrap-all.err" ] \
  && grep -qF 'Verified SHA256SUMS and packed:' "$TMP/wrap-all.out" \
  && find "$WHOME/overpulse-releases" -maxdepth 1 -type f -name 'overpulse-os-test-*' ! -name '*.sha256' | grep -q . \
  && (cd "$WSTAGE" && sha256sum -c SHA256SUMS >/dev/null); then
  ok "suite master --all installs tools and packs a verified release"
else
  bad "suite master --all failed: $(cat "$TMP/wrap-all.err" 2>/dev/null)"
fi

printf 'result: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
