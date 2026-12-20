#!/usr/bin/env bash
# Fast syntax check for every shell and Python source in overpulse-src.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
cd "$REPO"

checked=0
while IFS= read -r -d '' f; do
  rel="${f#./}"
  case "$rel" in
    .git/*|dist/*|build/*|tools/__pycache__/*|*/__pycache__/*) continue ;;
  esac
  first="$(head -n 1 "$f" 2>/dev/null || true)"
  case "$first" in
    *bash*)
      bash -n "$f"
      checked=$((checked + 1))
      ;;
    *"/sh"*|*" sh"*)
      sh -n "$f"
      checked=$((checked + 1))
      ;;
    *python*)
      python3 - "$f" <<'PY'
import ast
import sys
from pathlib import Path
ast.parse(Path(sys.argv[1]).read_text(encoding="utf-8"), filename=sys.argv[1])
PY
      checked=$((checked + 1))
      ;;
    *)
      # Extensionless files without a shell/python shebang are data; only
      # parse files we know are scripts.
      case "$rel" in
        bin/overpulse-*|*.sh)
          if head -n 3 "$f" 2>/dev/null | grep -qE '^#!.*(bash|/sh|python)'; then
            echo "check-syntax: unrecognized shebang in $rel: $first" >&2
            exit 1
          fi
          ;;
      esac
      ;;
  esac
done < <(find . -type f \( -name '*.sh' -o -path './bin/overpulse-*' \) -print0 | sort -z)

# Environment-style config checked as POSIX shell by the existing self-test.
if [ -f config/overpulse/agent-settings.env ]; then
  sh -n config/overpulse/agent-settings.env
  checked=$((checked + 1))
fi

# Python files without a shebang are parsed explicitly.
for f in hub-ui/server.py hub-ui/mood_state.py overpulse_settings_main.py; do
  [ -f "$f" ] || continue
  python3 - "$f" <<'PY'
import ast
import sys
from pathlib import Path
ast.parse(Path(sys.argv[1]).read_text(encoding="utf-8"), filename=sys.argv[1])
PY
  checked=$((checked + 1))
done

# Pure-Python tools without a shebang.
for f in tools/*.py; do
  [ -f "$f" ] || continue
  first="$(head -n 1 "$f" 2>/dev/null || true)"
  case "$first" in
    *python*) continue ;;
  esac
  python3 - "$f" <<'PY'
import ast
import sys
from pathlib import Path
ast.parse(Path(sys.argv[1]).read_text(encoding="utf-8"), filename=sys.argv[1])
PY
  checked=$((checked + 1))
done

echo "check-syntax: PASS ($checked files)"
