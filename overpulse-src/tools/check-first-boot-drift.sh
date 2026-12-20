#!/usr/bin/env bash
# Focused byte-for-byte drift test for overpulse-first-boot and canonical bins.
# Fails immediately on the first staged/embedded copy that differs from repo bin/.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
ok() { printf 'ok    %s\n' "$*"; }

CANONICAL=(
  overpulse-first-boot
  overpulse-set-home
  overpulse-fetch-models.sh
  overpulse-optimize
  overpulse-pack-release
  overpulse-ai-slot
  overpulse-ultron-audit
)
for name in "${CANONICAL[@]}"; do
  [ -s "$REPO/bin/$name" ] || fail "missing canonical repo file: bin/$name"
  bash -n "$REPO/bin/$name" || fail "syntax error in bin/$name"
done
! grep -qE '<<.?EOF.?.*overpulse|atomic_write "\$STAGE_BIN/overpulse-first-boot"' "$REPO/overpulse-agent-master.sh" \
  || fail "agent master still contains an embedded first-boot heredoc pattern"
grep -qF 'copy_canonical_bin "overpulse-first-boot"' "$REPO/overpulse-agent-master.sh" \
  || fail "agent master does not copy canonical first-boot"
grep -qF 'copy_canonical_bin "overpulse-set-home"' "$REPO/overpulse-agent-master.sh" \
  || fail "agent master does not copy canonical set-home"
grep -qF 'copy_canonical_bin "overpulse-fetch-models.sh"' "$REPO/overpulse-agent-master.sh" \
  || fail "agent master does not copy canonical fetch-models.sh"
ok "canonical binaries exist, parse, and agent master contains no embedded first-boot copy"

# 1. Agent master staged copies must equal canonical repo bytes.
AGENT_HOME="$TMP/agent-home"
HOME="$AGENT_HOME" OVERPULSE_REPO_ROOT="$REPO" OVERPULSE_VERSION="drift-check" \
  bash "$REPO/overpulse-agent-master.sh" > "$TMP/agent.log" 2>&1 \
  || { sed -n '1,80p' "$TMP/agent.log" >&2; fail "agent master apply failed"; }
STAGE="$AGENT_HOME/overpulse-os-stage"
for name in "${CANONICAL[@]}"; do
  target_name="$name"
  [ "$name" = "overpulse-fetch-models.sh" ] && target_name="overpulse-fetch-models"
  cmp -s "$REPO/bin/$name" "$STAGE/system/bin/$target_name" \
    || fail "staged copy differs: system/bin/$target_name vs bin/$name"
  cmp -s "$REPO/bin/$name" "$STAGE/system/bin/$name" \
    || fail "staged copy differs: system/bin/$name vs bin/$name"
  cmp -s "$REPO/bin/$name" "$AGENT_HOME/bin/$name" \
    || fail "user copy differs: ~/bin/$name vs bin/$name"
done
cmp -s "$REPO/bin/overpulse-fetch-models.sh" "$AGENT_HOME/bin/overpulse-fetch-models" \
  || fail "user alias differs: ~/bin/overpulse-fetch-models vs bin/overpulse-fetch-models.sh"
ok "agent master stages every canonical binary byte-for-byte"

# 2. Running staged first-boot into a fresh home copies canonical bytes.
FRESH_HOME="$TMP/fresh-home"
HOME="$FRESH_HOME" OVERPULSE_STAGE_ROOT="$STAGE" bash "$STAGE/system/bin/overpulse-first-boot" \
  > "$TMP/first-boot.log" 2>&1 || fail "staged first-boot failed"
for name in "${CANONICAL[@]}"; do
  cmp -s "$REPO/bin/$name" "$FRESH_HOME/bin/$name" \
    || fail "first-boot seeded copy differs: ~/bin/$name vs bin/$name"
done
cmp -s "$STAGE/system/etc/overpulse/desktop/dex-parity.json" \
  "$FRESH_HOME/.config/overpulse/dex-parity.json" \
  || fail "first-boot seeded dex-parity.json differs from staged config"
cmp -s "$STAGE/system/etc/overpulse/aicore/slots.json" \
  "$FRESH_HOME/.local/share/aicore/slots.json" \
  || fail "first-boot seeded slots.json differs from staged canonical slots"
[ -f "$FRESH_HOME/.local/state/overpulse/models-setup.state" ] \
  || fail "first-boot did not seed models-setup.state"
[ -d "$FRESH_HOME/.local/share/aicore/models" ] \
  || fail "first-boot did not create the model directory"
ok "first-boot seeds canonical binaries and configs byte-for-byte"

# 3. Suite master rewrites staged first-boot with the canonical repo file.
SUITE_HOME="$TMP/suite-home"
SUITE_STAGE="$SUITE_HOME/overpulse-os-stage"
mkdir -p "$SUITE_STAGE/system/bin"
printf '#!/usr/bin/env bash\necho stale\n' > "$SUITE_STAGE/system/bin/overpulse-first-boot"
chmod 755 "$SUITE_STAGE/system/bin/overpulse-first-boot"
HOME="$SUITE_HOME" bash "$REPO/overpulse-suite-master.sh" --stage-only \
  > "$TMP/suite.log" 2>&1 || fail "suite master stage-only failed"
cmp -s "$REPO/bin/overpulse-first-boot" "$SUITE_STAGE/system/bin/overpulse-first-boot" \
  || fail "suite master staged first-boot differs from canonical"
find "$SUITE_HOME/.local/state/overpulse/suite-backups" -name 'overpulse-first-boot.bak' \
  -type f -print -quit | grep -q . || fail "suite master did not back up old first-boot"
ok "suite master installs canonical first-boot byte-for-byte"

# 4. Master orchestrator stages canonical first-boot.
MASTER_HOME="$TMP/master-home"
HOME="$MASTER_HOME" bash "$REPO/overpulse-master.sh" --stage-only \
  > "$TMP/master.log" 2>&1 || fail "master orchestrator stage-only failed"
cmp -s "$REPO/bin/overpulse-first-boot" \
  "$MASTER_HOME/overpulse-os-stage/system/bin/overpulse-first-boot" \
  || fail "master orchestrator staged first-boot differs from canonical"
ok "master orchestrator stages canonical first-boot byte-for-byte"

echo "result: drift check PASSED"
