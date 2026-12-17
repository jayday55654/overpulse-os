#!/usr/bin/env bash
# Verify that the scripts embedded in setup.sh match the canonical repo files.
# Fails if any embedded copy is missing, changed, or out of sync.
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 1

[ -f setup.sh ] || { echo "check-setup-sync: setup.sh not found" >&2; exit 1; }

TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP"' EXIT

fail=0
checked=0

entries=(
  "bgworker.sh:__OP_BGWORKER__"
  "start.sh:__OP_START__"
  "overpulse-autocheck.sh:__OP_AUTOCHECK__"
  "overpulse-startup.sh:__OP_STARTUP__"
)

for entry in "${entries[@]}"; do
  file="${entry%%:*}"
  marker="${entry##*:}"
  out="$TMP/$file"
  header="cat > \"\$OVERPULSE_DIR/$file\" <<'$marker'"

  if ! awk -v header="$header" -v marker="$marker" '
    $0 == header { inside = 1; next }
    inside && $0 == marker { closed = 1; exit }
    inside { print }
    END { if (!closed) exit 2 }
  ' setup.sh > "$out"; then
    echo "FAIL: setup.sh has no closed embedded block for $file" >&2
    fail=1
    continue
  fi

  if [ ! -s "$out" ]; then
    echo "FAIL: setup.sh embedded block for $file is empty" >&2
    fail=1
    continue
  fi

  if [ ! -f "$file" ]; then
    echo "FAIL: canonical script $file is missing from the repo" >&2
    fail=1
    continue
  fi

  if cmp -s "$out" "$file"; then
    echo "ok    setup.sh embeds current $file"
    checked=$((checked + 1))
  else
    echo "FAIL: embedded $file in setup.sh differs from canonical $file" >&2
    diff -u "$file" "$out" | sed 's/^/    /' >&2 || true
    fail=1
  fi
done

if [ "$fail" != 0 ]; then
  exit 1
fi

echo "result: $checked embedded scripts match canonical files"
