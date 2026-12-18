#!/usr/bin/env bash
# Check that the Hub UI files embedded in overpulse-all-in.sh match the repo copies.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
MASTER="$REPO/overpulse-all-in.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

extract() {
  local start="$1" end="$2" out="$3"
  awk -v start="$start" -v end="$end" '
    !done && index($0, start) > 0 { on = 1; done = 1; next }
    on && $0 == end { on = 0 }
    on { print }
  ' "$MASTER" > "$out"
  [ -s "$out" ] || fail "no embedded block for: $start"
}

extract "cat <<'PYEOF' > \"\$HUB_DIR/server.py\"" "PYEOF" "$TMP/server.py"
extract "cat <<'HTMLEOF' > \"\$HUB_DIR/index.html\"" "HTMLEOF" "$TMP/index.html"
extract "cat <<'SHEOF' > \"\$BIN_DIR/overpulse-hub-ui\"" "SHEOF" "$TMP/overpulse-hub-ui"
extract "cat <<'HSCANEOF' > \"\$BIN_DIR/overpulse-hub-scan\"" "HSCANEOF" "$TMP/overpulse-hub-scan"
extract "cat <<'HSUPEOF' > \"\$BIN_DIR/overpulse-supervisor\"" "HSUPEOF" "$TMP/overpulse-supervisor"

cmp -s "$TMP/server.py" "$REPO/hub-ui/server.py" || fail "embedded server.py differs from hub-ui/server.py"
cmp -s "$TMP/index.html" "$REPO/hub-ui/index.html" || fail "embedded index.html differs from hub-ui/index.html"
cmp -s "$TMP/overpulse-hub-ui" "$REPO/bin/overpulse-hub-ui" || fail "embedded launcher differs from bin/overpulse-hub-ui"
cmp -s "$TMP/overpulse-hub-scan" "$REPO/bin/overpulse-hub-scan" || fail "embedded scanner differs from bin/overpulse-hub-scan"
cmp -s "$TMP/overpulse-supervisor" "$REPO/bin/overpulse-supervisor" || fail "embedded supervisor differs from bin/overpulse-supervisor"

python3 -c 'import ast, sys; ast.parse(open(sys.argv[1], encoding="utf-8").read())' "$REPO/hub-ui/server.py"
bash -n "$REPO/bin/overpulse-hub-ui"
sh -n "$REPO/bin/overpulse-hub-scan"
sh -n "$REPO/bin/overpulse-supervisor"
bash -n "$MASTER"
echo "ok    overpulse-all-in.sh matches hub-ui and bin files"
