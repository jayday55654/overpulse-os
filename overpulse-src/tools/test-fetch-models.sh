#!/usr/bin/env bash
# Test the OverPulse first-boot model downloader and manifest.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
SCRIPT="$REPO/bin/overpulse-fetch-models.sh"
MANIFEST="$REPO/config/overpulse/models-manifest.json"

die() { printf 'test-fetch-models: FAIL: %s\n' "$*" >&2; exit 1; }
note() { printf 'test-fetch-models: %s\n' "$*"; }

[ -x "$SCRIPT" ] || die "helper is not executable: $SCRIPT"
bash -n "$SCRIPT" 2>/dev/null || sh -n "$SCRIPT"
bash -n "$REPO/tools/test-fetch-models.sh"
case "$(grep -c 'curl -C -' "$SCRIPT" || true)" in
  ''|0) die "script does not document curl -C - resume" ;;
esac
command -v sh >/dev/null 2>&1 || die "missing sh"
command -v jq >/dev/null 2>&1 && jq -e '.models | length >= 1' "$MANIFEST" >/dev/null \
  || python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["models"]' "$MANIFEST"
if grep -Eq '"(api_key|apikey|token|secret|password)"[[:space:]]*:' "$MANIFEST"; then
  die "manifest contains credential fields"
fi
if [ -f "$REPO/bin/cloud-keys.env" ] && [ "$(stat -c %a "$REPO/bin/cloud-keys.env")" != 600 ]; then
  die "cloud-keys.env must be 0600"
fi

note "running built-in self-test"
sh "$SCRIPT" --self-test

note "running --dry-run with repository manifest"
out="$(mktemp)"
dest="$(mktemp -d)"
trap 'rm -f "$out"; rm -rf "$dest"' EXIT
OVERPULSE_MODELS_MANIFEST="$MANIFEST" OVERPULSE_MODEL_DIR="$dest" \
  sh "$SCRIPT" --dry-run > "$out" 2>&1 || { cat "$out" >&2; die "--dry-run failed"; }
grep -qF 'Qwen2.5-0.5B-Instruct-Q4_K_M.gguf' "$out" || { cat "$out" >&2; die "--dry-run did not show model"; }
if command -v curl >/dev/null 2>&1; then
  OVERPULSE_MODELS_MANIFEST="$MANIFEST" OVERPULSE_MODEL_DIR="$dest" \
    sh "$SCRIPT" --check > "$out" 2>&1 || { cat "$out" >&2; die "--check failed"; }
  grep -qF 'manifest:' "$out" || { cat "$out" >&2; die "--check did not validate manifest"; }
fi
note "PASS"
