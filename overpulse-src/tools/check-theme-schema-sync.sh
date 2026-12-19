#!/usr/bin/env bash
# Verify that schema and theme defaults in overpulse-theme-schema-fixer.sh
# stay in sync with the defaults embedded in overpulse-agent-master.sh.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"

python3 - "$REPO/overpulse-agent-master.sh" "$REPO/overpulse-theme-schema-fixer.sh" <<'PY'
import ast
import re
import sys
from pathlib import Path


def python_blocks(path):
    lines = Path(path).read_text(encoding="utf-8").splitlines()
    blocks = []
    idx = 0
    while idx < len(lines):
        match = re.search(r"<<'([A-Z0-9_]+)'", lines[idx])
        if match and match.group(1).startswith("PY"):
            marker = match.group(1)
            end = idx + 1
            while end < len(lines) and lines[end] != marker:
                end += 1
            blocks.append((idx + 1, "\n".join(lines[idx + 1 : end])))
            idx = end
        idx += 1
    return blocks


def literal_defaults(path):
    values = {}
    for line_no, source in python_blocks(path):
        try:
            tree = ast.parse(source)
        except SyntaxError as exc:
            raise SystemExit(f"FAIL: cannot parse embedded Python in {path}:{line_no}: {exc}")
        for node in tree.body:
            if not isinstance(node, ast.Assign) or len(node.targets) != 1:
                continue
            target = node.targets[0]
            if not isinstance(target, ast.Name):
                continue
            try:
                value = ast.literal_eval(node.value)
            except Exception:
                continue
            if target.id in values and values[target.id] != value:
                raise SystemExit(
                    f"FAIL: {path} defines {target.id} twice with different values (line {line_no})"
                )
            values[target.id] = value
    return values


master_path, fixer_path = sys.argv[1:3]
master = literal_defaults(master_path)
fixer = literal_defaults(fixer_path)

try:
    slot_defaults = master["defaults"]
    checks = [
        ("slots schema", fixer["DEFAULT_SCHEMA"], slot_defaults["schema"]),
        ("slots endpoint", fixer["DEFAULT_ENDPOINT"], slot_defaults["endpoint"]),
        ("slots failover chain", fixer["DEFAULT_FAILOVER_CHAIN"], slot_defaults["failover_chain"]),
        ("slots active slot", fixer["DEFAULT_ACTIVE_SLOT"], slot_defaults["active_slot"]),
        ("default slot entries", fixer["DEFAULT_SLOTS"], slot_defaults["slots"]),
        ("required failover order", fixer["REQUIRED_CHAIN"], master["canonical_slots"]),
        ("audit required failover order", fixer["REQUIRED_CHAIN"], master["REQUIRED_CHAIN"]),
        ("slot aliases", fixer["ALIASES"], master["aliases"]),
        ("slot field aliases", fixer["FIELD_ALIASES"], master["field_aliases"]),
        ("reserved slot keys", set(fixer["RESERVED_TOP_KEYS"]), set(master["reserved_keys"])),
    ]
    for name in ("HUB_DEFAULTS", "DEX_DEFAULTS", "CONTROL_DEFAULTS", "AUDIO_DEFAULTS"):
        checks.append((f"theme {name}", fixer[name], master[name]))
except KeyError as exc:
    raise SystemExit(f"FAIL: missing defaults constant: {exc}")

failed = 0
for label, fixer_value, master_value in checks:
    if fixer_value == master_value:
        print(f"ok    {label} matches master")
    else:
        failed += 1
        print(f"FAIL: {label} differs from master", file=sys.stderr)
        print(f"  fixer:  {fixer_value!r}", file=sys.stderr)
        print(f"  master: {master_value!r}", file=sys.stderr)

if failed:
    raise SystemExit(1)
print(f"result: {len(checks)} schema and theme defaults match")
PY
