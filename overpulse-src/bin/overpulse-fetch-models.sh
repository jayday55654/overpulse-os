#!/system/bin/sh
# OverPulse OS first-boot local AI model downloader.
#
# Downloads public GGUF model files into user data storage. It never writes to
# the system partition and never reads API keys. Supports resume (curl -C -),
# free-space checks, active-workload deferral, SHA-256 verification, --dry-run,
# --check, and --self-test.
set -eu

VERSION="2.6"
SCRIPT_DIR="$(cd "$(dirname "$0")" 2>/dev/null && pwd || printf '/system/bin')"
MANIFEST="${OVERPULSE_MODELS_MANIFEST:-}"
MODEL_DIR="${OVERPULSE_MODEL_DIR:-}"
FORCE=0
DRY_RUN=0
CHECK_ONLY=0
SELF_TEST=0
LIST_ONLY=0
ALL_MODELS=0
WANT_MODEL=""
MODE="download"
FAILED=0
DOWNLOADED=0
PRESENT=0
DEFERRED=0
CA_BUNDLE=""

usage() {
  cat <<'EOF'
Usage: overpulse-fetch-models.sh [options]

Download configured local Ultron GGUF models into user data storage.
Default destination: $HOME/.local/share/aicore/models, or
/data/local/tmp/overpulse-models when HOME is not writable.

Options:
  --dry-run       Show the download plan and checks without downloading
  --check         Read-only check of manifest, tools, storage, disk space and model SHA-256
  --list          List configured models and installed state
  --all           Select every configured model (default: default models)
  --model ID      Select one model by id
  --force         Ignore an active_workload lock (never writes to /system)
  --self-test     Run built-in unit tests in a temporary directory
  -h, --help      Show this help

Environment:
  OVERPULSE_MODELS_MANIFEST  Path to models-manifest.json
  OVERPULSE_MODEL_DIR        Destination directory in user data
  OVERPULSE_CURL_BIN         curl binary name or path (default: curl)
  OVERPULSE_WORKLOAD_LOCK    Workload lock file path
  HOME                       User home directory

The manifest is non-secret JSON. Models are never written into /system,
/system_ext, /product, or /vendor.
EOF
}

fail() {
  printf 'overpulse-fetch-models: FAIL: %s\n' "$*" >&2
  exit 1
}

note() {
  printf 'overpulse-fetch-models: %s\n' "$*"
}

json_string() {
  printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

is_uint() {
  case "${1:-}" in ''|*[!0-9]*) return 1 ;; esac
  return 0
}

is_sha256() {
  case "${1:-}" in *[!0-9a-f]*) return 1 ;; esac
  [ "${#1}" -eq 64 ]
}

find_manifest() {
  if [ -n "$MANIFEST" ]; then
    [ -f "$MANIFEST" ] || fail "manifest not found: $MANIFEST"
    return 0
  fi
  for candidate in \
    "$SCRIPT_DIR/../etc/overpulse/models-manifest.json" \
    "$SCRIPT_DIR/../config/overpulse/models-manifest.json" \
    "/system/etc/overpulse/models-manifest.json" \
    "/system_ext/etc/overpulse/models-manifest.json" \
    "/system/opt/overpulse-os/config/overpulse/models-manifest.json" \
    "${HOME:-/data/local/tmp}/.config/overpulse/models-manifest.json"; do
    if [ -f "$candidate" ]; then
      MANIFEST="$candidate"
      return 0
    fi
  done
  fail "missing models-manifest.json (set OVERPULSE_MODELS_MANIFEST or place it in /system/etc/overpulse)"
}

validate_manifest() {
  [ -f "$MANIFEST" ] || fail "manifest not found: $MANIFEST"
  manifest_bytes="$(wc -c < "$MANIFEST" | tr -d ' ')"
  [ "$manifest_bytes" -le 131072 ] || fail "manifest is too large (expected non-secret small JSON): $manifest_bytes bytes"
  if grep -Eq '"(api_key|apikey|token|secret|password|cloud_keys)"[[:space:]]*:' "$MANIFEST"; then
    fail "manifest must not contain credential fields"
  fi
  case "$MANIFEST" in
    *cloud-keys.env*|*play-certification.json*) fail "manifest path must not point at a secret file" ;;
  esac
}

manifest_rows() {
  awk '
    function unquote(s) {
      sub(/^[[:space:]]*"/, "", s);
      sub(/"[[:space:]]*,?[[:space:]]*$/, "", s);
      return s;
    }
    function text_value(line) {
      sub(/^[^:]*:[[:space:]]*/, "", line);
      sub(/,[[:space:]]*$/, "", line);
      return unquote(line);
    }
    function number_value(line) {
      sub(/^[^:]*:[[:space:]]*/, "", line);
      sub(/,[[:space:]]*$/, "", line);
      gsub(/[[:space:]]/, "", line);
      return line;
    }
    /"id"[[:space:]]*:/ { id = text_value($0) }
    /"name"[[:space:]]*:/ { name = text_value($0) }
    /"file"[[:space:]]*:/ { file = text_value($0) }
    /"url"[[:space:]]*:/ { url = text_value($0) }
    /"sha256"[[:space:]]*:/ { sha = text_value($0) }
    /"size_bytes"[[:space:]]*:/ { size = number_value($0) }
    /"min_free_bytes"[[:space:]]*:/ { minfree = number_value($0) }
    /"default"[[:space:]]*:/ { def = ($0 ~ /true/) ? "1" : "0" }
    /\}/ {
      if (id != "") {
        printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n", id, name, file, url, sha, size, minfree, def;
      }
      id = name = file = url = sha = size = minfree = def = "";
    }
  ' "$MANIFEST"
}

validate_rows() {
  rows="$1"
  [ -n "$rows" ] || fail "manifest has no models: $MANIFEST"
  count=0
  old_ifs="$IFS"
  IFS='
'
  for row in $rows; do
    IFS="$old_ifs"
    id="$(printf '%s\n' "$row" | cut -f1)"
    name="$(printf '%s\n' "$row" | cut -f2)"
    file="$(printf '%s\n' "$row" | cut -f3)"
    url="$(printf '%s\n' "$row" | cut -f4)"
    sha="$(printf '%s\n' "$row" | cut -f5)"
    size="$(printf '%s\n' "$row" | cut -f6)"
    minfree="$(printf '%s\n' "$row" | cut -f7)"
    case "$id" in ''|*[!A-Za-z0-9._-]*) fail "invalid model id in manifest: $id" ;; esac
    [ -n "$name" ] || fail "missing name for model: $id"
    case "$file" in ''|*/*|*'..'*|*[!A-Za-z0-9._-]*) fail "invalid model file name for $id: $file" ;; esac
    case "$file" in *.gguf) ;; *) fail "model file must end in .gguf for $id: $file" ;; esac
    case "$url" in https://*) ;; *) fail "model URL must use https for $id" ;; esac
    is_sha256 "$sha" || fail "invalid SHA-256 for $id: $sha"
    is_uint "$size" || fail "invalid size_bytes for $id: $size"
    is_uint "$minfree" || fail "invalid min_free_bytes for $id: $minfree"
    count=$((count + 1))
    IFS='
'
  done
  IFS="$old_ifs"
  [ "$count" -ge 1 ] || fail "manifest has no valid models"
}

resolve_model_dir() {
  if [ -n "$MODEL_DIR" ]; then
    :
  else
    home_dir="${HOME:-/data/local/tmp}"
    case "$home_dir" in
      ''|'/'|/system|/system/*|/system_ext|/system_ext/*|/product|/product/*|/vendor|/vendor/*)
        MODEL_DIR="/data/local/tmp/overpulse-models"
        ;;
      *)
        MODEL_DIR="$home_dir/.local/share/aicore/models"
        ;;
    esac
  fi
  case "$MODEL_DIR" in
    ''|'/'|/system|/system/*|/system_ext|/system_ext/*|/product|/product/*|/vendor|/vendor/*)
      fail "destination must be user data, not the system partition: $MODEL_DIR"
      ;;
  esac
}

ensure_model_dir() {
  [ -n "$MODEL_DIR" ] || fail "empty model destination"
  mkdir -p "$MODEL_DIR" 2>/dev/null || fail "cannot create model directory: $MODEL_DIR"
  [ -d "$MODEL_DIR" ] && [ -w "$MODEL_DIR" ] || fail "model directory is not writable: $MODEL_DIR"
}

workload_active() {
  if [ -n "${OVERPULSE_WORKLOAD_LOCK:-}" ] && [ -e "$OVERPULSE_WORKLOAD_LOCK" ]; then
    return 0
  fi
  home_dir="${HOME:-/data/local/tmp}"
  if [ -e "$home_dir/.local/state/aicore/active_workload" ] || [ -e "/data/local/overpulse/state/active_workload" ]; then
    return 0
  fi
  return 1
}

available_bytes() {
  df -Pk "$1" 2>/dev/null | awk 'NR == 2 { printf "%.0f\n", $4 * 1024 }'
}

file_size() {
  if [ -f "$1" ]; then
    wc -c < "$1" | tr -d ' '
  else
    printf '0'
  fi
}

sha256_of() {
  sha256sum "$1" 2>/dev/null | awk '{ print $1 }'
}

selected_rows() {
  all_rows="$1"
  old_ifs="$IFS"
  IFS='
'
  found=0
  for row in $all_rows; do
    IFS="$old_ifs"
    id="$(printf '%s\n' "$row" | cut -f1)"
    def="$(printf '%s\n' "$row" | cut -f8)"
    take=0
    if [ "$ALL_MODELS" = 1 ]; then
      take=1
    elif [ -n "$WANT_MODEL" ]; then
      [ "$id" = "$WANT_MODEL" ] && take=1
    elif [ "$def" = "1" ]; then
      take=1
    fi
    if [ "$take" = 1 ]; then
      printf '%s\n' "$row"
      found=$((found + 1))
    fi
    IFS='
'
  done
  IFS="$old_ifs"
  if [ -n "$WANT_MODEL" ] && [ "$found" -eq 0 ]; then
    fail "unknown model id: $WANT_MODEL"
  fi
  if [ "$found" -eq 0 ]; then
    printf '%s\n' "$all_rows"
  fi
}

check_storage_for_row() {
  row="$1"
  mode="$2"
  id="$(printf '%s\n' "$row" | cut -f1)"
  file="$(printf '%s\n' "$row" | cut -f3)"
  size="$(printf '%s\n' "$row" | cut -f6)"
  minfree="$(printf '%s\n' "$row" | cut -f7)"
  dest="$MODEL_DIR/$file"
  part="$MODEL_DIR/$file.part"
  if [ -f "$dest" ]; then
    actual="$(sha256_of "$dest")"
    if [ "$actual" = "$(printf '%s\n' "$row" | cut -f5)" ]; then
      note "model $id: present and verified ($dest)"
      PRESENT=$((PRESENT + 1))
      return 2
    fi
    fail "existing model fails SHA-256 for $id: $dest (remove it and run again)"
  fi
  part_size="$(file_size "$part")"
  if [ "$size" -gt 0 ] && [ "$part_size" -gt "$size" ]; then
    if [ "$mode" = "download" ] && [ "$DRY_RUN" = 0 ]; then
      rm -f "$part"
    else
      note "model $id: partial file is larger than expected ($part_size bytes); it will be removed on download"
    fi
    part_size=0
  fi
  total_needed="$minfree"
  [ "$size" -eq 0 ] || total_needed="$size"
  if [ "$minfree" -gt "$total_needed" ]; then
    total_needed="$minfree"
  fi
  if [ "$size" -eq 0 ]; then
    total_needed=$((total_needed + 134217728))
  fi
  probe_dir="$MODEL_DIR"
  while [ ! -d "$probe_dir" ] && [ "$probe_dir" != "/" ] && [ "$probe_dir" != "." ]; do
    probe_dir="$(dirname "$probe_dir")"
  done
  free_now="$(available_bytes "$probe_dir")"
  is_uint "$free_now" || fail "cannot read free space for $MODEL_DIR"
  need_now=$((total_needed - part_size))
  if [ "$need_now" -lt 0 ]; then
    need_now=0
  fi
  if [ "$mode" = "check" ] || [ "$mode" = "download" ]; then
    if [ "$free_now" -lt "$need_now" ]; then
      fail "not enough free space for $id: need $need_now bytes, have $free_now bytes in $MODEL_DIR"
    fi
  fi
  if [ "$part_size" -gt 0 ]; then
    note "model $id: missing; partial file found ($part_size bytes), resume ready with curl -C -"
  else
    note "model $id: missing; will download with curl -C -"
  fi
  note "model $id: free space $free_now bytes; required $need_now bytes"
  return 0
}

download_row() {
  row="$1"
  id="$(printf '%s\n' "$row" | cut -f1)"
  name="$(printf '%s\n' "$row" | cut -f2)"
  file="$(printf '%s\n' "$row" | cut -f3)"
  url="$(printf '%s\n' "$row" | cut -f4)"
  sha="$(printf '%s\n' "$row" | cut -f5)"
  size="$(printf '%s\n' "$row" | cut -f6)"
  dest="$MODEL_DIR/$file"
  part="$MODEL_DIR/$file.part"

  status=0
  check_storage_for_row "$row" "download" || status=$?
  if [ "$status" -eq 2 ]; then
    return 0
  fi
  [ "$status" -eq 0 ] || return "$status"

  if [ "$DRY_RUN" = 1 ]; then
    note "dry-run: would download $url"
    note "dry-run: output $dest (temporary $part, resume curl -C -)"
    DOWNLOADED=$((DOWNLOADED + 1))
    return 0
  fi

  curl_bin="${OVERPULSE_CURL_BIN:-curl}"
  command -v "$curl_bin" >/dev/null 2>&1 || fail "curl not found (install curl or bundle the OverPulse static curl)"
  part_size="$(file_size "$part")"
  if [ "$size" -gt 0 ] && [ "$part_size" -eq "$size" ]; then
    actual="$(sha256_of "$part")"
    if [ "$actual" = "$sha" ]; then
      mv -f "$part" "$dest"
      chmod 0644 "$dest" 2>/dev/null || true
      note "model $id: completed partial download and verified SHA-256"
      DOWNLOADED=$((DOWNLOADED + 1))
      return 0
    fi
    rm -f "$part"
  fi
  note "downloading $id from $url"
  note "destination: $dest (resume enabled with curl -C -)"
  ca_bundle="${OVERPULSE_CA_BUNDLE:-}"
  if [ -z "$ca_bundle" ]; then
    for ca_candidate in /system/etc/overpulse/cacert.pem \
        /etc/ssl/certs/ca-certificates.crt /etc/ssl/cert.pem; do
      if [ -f "$ca_candidate" ]; then ca_bundle="$ca_candidate"; break; fi
    done
  fi
  if [ -n "$ca_bundle" ]; then
    if ! command "$curl_bin" --cacert "$ca_bundle" -fL --retry 3 --retry-delay 2 \
        --connect-timeout 20 --silent --show-error -C - --output "$part" "$url"; then
      fail "curl failed for $id; partial file kept for resume: $part"
    fi
  elif ! command "$curl_bin" -fL --retry 3 --retry-delay 2 --connect-timeout 20 \
      --silent --show-error -C - --output "$part" "$url"; then
    fail "curl failed for $id; partial file kept for resume: $part"
  fi
  [ -s "$part" ] || fail "downloaded file is empty for $id: $part"
  actual="$(sha256_of "$part")"
  if [ "$actual" != "$sha" ]; then
    rm -f "$part"
    fail "SHA-256 mismatch for $id: expected $sha, got $actual"
  fi
  if [ "$size" -gt 0 ]; then
    actual_size="$(file_size "$part")"
    if [ "$actual_size" != "$size" ]; then
      rm -f "$part"
      fail "size mismatch for $id: expected $size bytes, got $actual_size"
    fi
  fi
  mv -f "$part" "$dest"
  chmod 0644 "$dest" 2>/dev/null || true
  note "verified and installed $id -> $dest"
  DOWNLOADED=$((DOWNLOADED + 1))
}

run_self_test() {
  command -v sha256sum >/dev/null 2>&1 || fail "self-test needs sha256sum"
  command -v df >/dev/null 2>&1 || fail "self-test needs df"
  case "$0" in
    */*) self_path="$0" ;;
    *) self_path="$(command -v "$0" 2>/dev/null || printf '%s' "$0")" ;;
  esac
  tmp_base="${TMPDIR:-/tmp}"
  [ -d "$tmp_base" ] && [ -w "$tmp_base" ] || tmp_base="/data/local/tmp"
  tmp_dir="$(mktemp -d "$tmp_base/overpulse-fetch-models.XXXXXX" 2>/dev/null || true)"
  if [ -z "$tmp_dir" ]; then
    printf 'overpulse-fetch-models: FAIL: cannot create temp dir in %s\n' "$tmp_base" >&2
    return 1
  fi
  trap 'rm -rf "$tmp_dir"' EXIT HUP INT TERM
  mkdir -p "$tmp_dir/bin" "$tmp_dir/data" "$tmp_dir/dest"

  printf 'OverPulse self-test local model payload v2.6\n' > "$tmp_dir/data/model.gguf"
  payload_sha="$(sha256sum "$tmp_dir/data/model.gguf" | awk '{ print $1 }')"
  payload_size="$(wc -c < "$tmp_dir/data/model.gguf" | tr -d ' ')"
  cat > "$tmp_dir/manifest.json" <<EOF
{
  "schema": "overpulse-models-v1",
  "models": [
    {
      "id": "selftest-default",
      "name": "Self Test Default",
      "file": "selftest.gguf",
      "url": "https://example.invalid/selftest.gguf",
      "sha256": "$payload_sha",
      "size_bytes": $payload_size,
      "min_free_bytes": 0,
      "default": true
    },
    {
      "id": "selftest-extra",
      "name": "Self Test Extra",
      "file": "selftest-extra.gguf",
      "url": "https://example.invalid/selftest-extra.gguf",
      "sha256": "$payload_sha",
      "size_bytes": $payload_size,
      "min_free_bytes": 0,
      "default": false
    }
  ]
}
EOF

  cat > "$tmp_dir/curl_fake.sh" <<'FAKE_EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$FAKE_CURL_LOG"
out=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --output) out="$2"; shift 2 ;;
    --retry|--retry-delay|--connect-timeout) shift 2 ;;
    -*) shift ;;
    *) shift ;;
  esac
done
[ -n "$out" ] || exit 2
[ -f "$FAKE_CURL_SOURCE" ] || exit 3
offset="$(wc -c < "$out" 2>/dev/null | tr -d ' ' || printf 0)"
[ -n "$offset" ] || offset=0
tail -c +$((offset + 1)) "$FAKE_CURL_SOURCE" >> "$out"
FAKE_EOF
  chmod 0755 "$tmp_dir/curl_fake.sh"
  # The fake curl logs all arguments, including -C -.
  sed -i 's|printf .%s\\n. "\$\*" >> "\$FAKE_CURL_LOG"|printf "%s\\n" "$*" >> "$FAKE_CURL_LOG"|' "$tmp_dir/curl_fake.sh" 2>/dev/null || true

  fake_bin="$tmp_dir/bin"
  # Wrapper logs the original arguments and forwards to the fake curl body.
  cat > "$fake_bin/curl" <<FAKE_WRAP
#!/bin/sh
printf '%s\n' "\$*" >> "$tmp_dir/curl.log"
exec "$tmp_dir/curl_fake.sh" "\$@"
FAKE_WRAP
  chmod 0755 "$fake_bin/curl"
  : > "$tmp_dir/curl.log"

  passed=0
  failed=0
  ok() { passed=$((passed + 1)); printf 'ok    %s\n' "$1"; }
  bad() { failed=$((failed + 1)); printf 'FAIL  %s\n' "$1" >&2; }

  test_source="$tmp_dir/data/model.gguf"
  env_common() {
    dest_arg="$1"
    shift
    env PATH="$fake_bin:$PATH" \
      OVERPULSE_MODELS_MANIFEST="$tmp_dir/manifest.json" \
      OVERPULSE_MODEL_DIR="$dest_arg" \
      OVERPULSE_CURL_BIN="curl" \
      FAKE_CURL_SOURCE="$test_source" \
      FAKE_CURL_LOG="$tmp_dir/curl.log" \
      OVERPULSE_WORKLOAD_LOCK="$tmp_dir/no-lock" \
      sh "$self_path" "$@"
  }

  out="$tmp_dir/out"
  if env_common "$tmp_dir/dest" --list > "$out" 2>&1 \
      && grep -qF 'selftest-default' "$out" \
      && grep -qF 'missing' "$out"; then
    ok "lists configured models"
  else
    bad "lists configured models"
  fi

  if env_common "$tmp_dir/dest" --dry-run > "$out" 2>&1 \
      && grep -qF 'https://example.invalid/selftest.gguf' "$out" \
      && [ ! -e "$tmp_dir/dest/selftest.gguf" ]; then
    ok "dry-run prints plan without downloading"
  else
    bad "dry-run prints plan without downloading"
  fi

  if env_common "$tmp_dir/dest" --check > "$out" 2>&1 \
      && grep -qF 'will download with curl -C -' "$out"; then
    ok "check mode reports setup ready and model missing"
  else
    bad "check mode reports setup ready and model missing"
  fi

  # Resume test: pre-create a partial file and confirm curl -C - plus SHA verify.
  printf 'OverPulse' > "$tmp_dir/dest/selftest.gguf.part"
  : > "$tmp_dir/curl.log"
  if env_common "$tmp_dir/dest" > "$out" 2>&1 \
      && [ -f "$tmp_dir/dest/selftest.gguf" ] \
      && [ ! -e "$tmp_dir/dest/selftest.gguf.part" ] \
      && grep -qF -- '-C -' "$tmp_dir/curl.log" \
      && grep -qF 'selftest.gguf.part' "$tmp_dir/curl.log"; then
    ok "resumes partial file with curl -C - and verifies SHA-256"
  else
    bad "resumes partial file with curl -C - and verifies SHA-256"
  fi

  : > "$tmp_dir/curl.log"
  if env_common "$tmp_dir/dest" > "$out" 2>&1 \
      && grep -qF 'present and verified' "$out" \
      && [ ! -s "$tmp_dir/curl.log" ]; then
    ok "skips verified model and avoids network access"
  else
    bad "skips verified model and avoids network access"
  fi

  # Corrupt source triggers SHA failure and leaves no final model.
  mkdir -p "$tmp_dir/baddest"
  printf 'corrupt payload\n' > "$tmp_dir/data/bad.gguf"
  test_source="$tmp_dir/data/bad.gguf"
  if env_common "$tmp_dir/baddest" --model selftest-extra > "$out" 2>&1; then
    bad "rejects checksum mismatch"
  elif grep -qF 'SHA-256 mismatch' "$out" \
      && [ ! -e "$tmp_dir/baddest/selftest-extra.gguf.part" ] \
      && [ ! -e "$tmp_dir/baddest/selftest-extra.gguf" ]; then
    ok "rejects checksum mismatch"
  else
    bad "rejects checksum mismatch"
  fi
  test_source="$tmp_dir/data/model.gguf"

  # Active workload lock defers without --force; --force overrides.
  mkdir -p "$tmp_dir/forcedest"
  : > "$tmp_dir/lock"
  if PATH="$fake_bin:$PATH" OVERPULSE_MODELS_MANIFEST="$tmp_dir/manifest.json" \
      OVERPULSE_MODEL_DIR="$tmp_dir/forcedest" OVERPULSE_CURL_BIN="curl" \
      FAKE_CURL_SOURCE="$tmp_dir/data/model.gguf" FAKE_CURL_LOG="$tmp_dir/curl.log" \
      OVERPULSE_WORKLOAD_LOCK="$tmp_dir/lock" \
      sh "$self_path" > "$out" 2>&1 \
      && grep -qF '"status":"deferred"' "$out" \
      && [ ! -e "$tmp_dir/forcedest/selftest.gguf" ]; then
    ok "defers while active_workload lock exists"
  else
    bad "defers while active_workload lock exists"
  fi
  if PATH="$fake_bin:$PATH" OVERPULSE_MODELS_MANIFEST="$tmp_dir/manifest.json" \
      OVERPULSE_MODEL_DIR="$tmp_dir/forcedest" OVERPULSE_CURL_BIN="curl" \
      FAKE_CURL_SOURCE="$tmp_dir/data/model.gguf" FAKE_CURL_LOG="$tmp_dir/curl.log" \
      OVERPULSE_WORKLOAD_LOCK="$tmp_dir/lock" \
      sh "$self_path" --force > "$out" 2>&1 \
      && [ -f "$tmp_dir/forcedest/selftest.gguf" ]; then
    ok "--force overrides active_workload deferral"
  else
    bad "--force overrides active_workload deferral"
  fi

  # System partition destination must always be refused.
  if env_common "/system/etc/overpulse/models" --dry-run > "$out" 2>&1; then
    bad "refuses system partition destination"
  elif grep -qF 'destination must be user data' "$out"; then
    ok "refuses system partition destination"
  else
    bad "refuses system partition destination"
  fi

  # Secret-looking manifest field must be refused.
  printf '{"models":[{"id":"x","name":"x","file":"x.gguf","url":"https://example.invalid/x.gguf","sha256":"%s","size_bytes":1,"min_free_bytes":0,"default":true,"api_key":"nope"}]}\n' "$payload_sha" > "$tmp_dir/secret.json"
  if OVERPULSE_MODELS_MANIFEST="$tmp_dir/secret.json" OVERPULSE_MODEL_DIR="$tmp_dir/dest" \
      sh "$self_path" --check > "$out" 2>&1; then
    bad "rejects credential fields in manifest"
  elif grep -qF 'must not contain credential fields' "$out"; then
    ok "rejects credential fields in manifest"
  else
    bad "rejects credential fields in manifest"
  fi

  printf 'result: %d passed, %d failed\n' "$passed" "$failed"
  [ "$failed" -eq 0 ]
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --dry-run) DRY_RUN=1; shift ;;
    --check) CHECK_ONLY=1; shift ;;
    --list) LIST_ONLY=1; shift ;;
    --all) ALL_MODELS=1; shift ;;
    --model)
      [ "$#" -ge 2 ] || fail "--model needs an id"
      WANT_MODEL="$2"
      shift 2
      ;;
    --force) FORCE=1; shift ;;
    --self-test) SELF_TEST=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) fail "unknown option: $1 (try --help)" ;;
  esac
done

if [ "$SELF_TEST" = 1 ]; then
  run_self_test
  exit $?
fi

find_manifest
validate_manifest
ROWS="$(manifest_rows)"
validate_rows "$ROWS"
resolve_model_dir

if [ "$LIST_ONLY" = 1 ]; then
  printf 'manifest: %s\n' "$MANIFEST"
  printf 'destination: %s\n' "$MODEL_DIR"
  old_ifs="$IFS"
  IFS='
'
  for row in $ROWS; do
    IFS="$old_ifs"
    id="$(printf '%s\n' "$row" | cut -f1)"
    name="$(printf '%s\n' "$row" | cut -f2)"
    file="$(printf '%s\n' "$row" | cut -f3)"
    sha="$(printf '%s\n' "$row" | cut -f5)"
    size="$(printf '%s\n' "$row" | cut -f6)"
    state="missing"
    if [ -f "$MODEL_DIR/$file" ]; then
      if [ "$(sha256_of "$MODEL_DIR/$file")" = "$sha" ]; then
        state="present (verified)"
      else
        state="present (SHA-256 mismatch)"
      fi
    elif [ -f "$MODEL_DIR/$file.part" ]; then
      state="partial (resume ready)"
    fi
    printf '%s\t%s\t%s bytes\t%s\t%s\n' "$id" "$name" "$size" "$state" "$MODEL_DIR/$file"
    IFS='
'
  done
  IFS="$old_ifs"
  exit 0
fi

if [ "$CHECK_ONLY" = 1 ]; then
  note "manifest: $MANIFEST (valid)"
  if [ -d "$MODEL_DIR" ]; then
    note "destination: $MODEL_DIR"
    [ -w "$MODEL_DIR" ] || fail "model directory is not writable: $MODEL_DIR"
  else
    note "destination: $MODEL_DIR (not created; --check is read-only)"
  fi
  curl_bin="${OVERPULSE_CURL_BIN:-curl}"
  if command -v "$curl_bin" >/dev/null 2>&1; then
    note "curl: available ($(command -v "$curl_bin"))"
  else
    fail "curl not found (install curl or bundle the OverPulse static curl)"
  fi
  ca_check="${OVERPULSE_CA_BUNDLE:-/system/etc/overpulse/cacert.pem}"
  if [ -f "$ca_check" ]; then
    note "TLS CA bundle: $ca_check"
  else
    note "TLS CA bundle: curl default"
  fi
  if workload_active; then
    note "workload: active (downloads will defer unless --force)"
  else
    note "workload: clear"
  fi
fi

SELECTED="$(selected_rows "$ROWS")"
[ -n "$SELECTED" ] || fail "no models selected"

if workload_active && [ "$FORCE" = 0 ] && [ "$LIST_ONLY" = 0 ]; then
  if [ "$CHECK_ONLY" = 0 ]; then
    note "active_workload lock found; deferring model download (use --force to override)"
    printf '{"status":"deferred","reason":"active_workload_lock","manifest":"%s","dest":"%s"}\n' \
      "$(json_string "$MANIFEST")" "$(json_string "$MODEL_DIR")"
    exit 0
  fi
fi

if [ "$LIST_ONLY" = 0 ]; then
  resolve_model_dir
  if [ "$CHECK_ONLY" = 1 ]; then
    : # --check is read-only; never create the destination or delete partial files
  elif [ "$DRY_RUN" = 1 ] || [ "$FORCE" = 1 ]; then
    ensure_model_dir
  elif [ ! -d "$MODEL_DIR" ]; then
    ensure_model_dir
  fi
  if [ "$CHECK_ONLY" = 0 ] && [ "$DRY_RUN" = 1 ]; then
    curl_bin="${OVERPULSE_CURL_BIN:-curl}"
    if command -v "$curl_bin" >/dev/null 2>&1; then
      note "curl: available ($(command -v "$curl_bin"))"
    else
      note "curl: missing; download will fail until curl is installed"
    fi
  fi
  old_ifs="$IFS"
  IFS='
'
  for row in $SELECTED; do
    IFS="$old_ifs"
    if [ "$CHECK_ONLY" = 1 ]; then
      check_storage_for_row "$row" "check" || true
    else
      download_row "$row"
    fi
    IFS='
'
  done
  IFS="$old_ifs"
fi

if [ "$DRY_RUN" = 1 ]; then
  note "dry-run complete: $DOWNLOADED model(s) planned; $PRESENT already present"
  printf '{"status":"dry_run","planned":%d,"present":%d,"dest":"%s","manifest":"%s"}\n' \
    "$DOWNLOADED" "$PRESENT" "$(json_string "$MODEL_DIR")" "$(json_string "$MANIFEST")"
elif [ "$CHECK_ONLY" = 1 ]; then
  note "check complete: $PRESENT present; setup ready"
  printf '{"status":"ok","present":%d,"dest":"%s","manifest":"%s"}\n' \
    "$PRESENT" "$(json_string "$MODEL_DIR")" "$(json_string "$MANIFEST")"
else
  note "done: $DOWNLOADED downloaded, $PRESENT already present"
  printf '{"status":"ok","downloaded":%d,"present":%d,"dest":"%s","manifest":"%s"}\n' \
    "$DOWNLOADED" "$PRESENT" "$(json_string "$MODEL_DIR")" "$(json_string "$MANIFEST")"
fi
[ "$FAILED" -eq 0 ]
