#!/usr/bin/env bash
# Focused behavioral test for the generated PlayHub /api/updates/check cache policy.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
SCRIPT="$REPO/overpulse-agent-master.sh"
HOME="${HOME:-}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

is_executable_file() {
  [ -n "${1:-}" ] && [ -f "$1" ] && [ -x "$1" ]
}

java_runs() {
  local candidate="${1:-}" output
  is_executable_file "$candidate" || return 1
  output="$("$candidate" -version 2>&1)" || return 1
  case "$output" in
    *[Vv]ersion*) return 0 ;;
    *) return 1 ;;
  esac
}

kotlinc_runs() {
  local candidate="${1:-}" output
  is_executable_file "$candidate" || return 1
  output="$("$candidate" -version 2>&1)" || return 1
  case "$output" in
    *[Kk]otlin*) return 0 ;;
    *) return 1 ;;
  esac
}

resolve_kotlinc_override() {
  local raw="$1" resolved
  case "$raw" in
    */*) ;;
    *)
      resolved="$(command -v -- "$raw" 2>/dev/null || true)"
      if is_executable_file "$resolved"; then printf '%s\n' "$resolved"; return 0; fi
      ;;
  esac
  if is_executable_file "$raw"; then
    printf '%s\n' "$raw"
    return 0
  fi
  if is_executable_file "$raw/bin/kotlinc"; then
    printf '%s\n' "$raw/bin/kotlinc"
    return 0
  fi
  if is_executable_file "$raw/kotlinc/bin/kotlinc"; then
    printf '%s\n' "$raw/kotlinc/bin/kotlinc"
    return 0
  fi
  return 1
}

# Find kotlinc in environment homes, package installs, SDKMAN, Homebrew,
# local tool folders, and temporary test tool folders.
find_kotlinc() {
  local candidate pattern
  if [ -n "${KOTLIN_HOME:-}" ]; then
    for candidate in "$KOTLIN_HOME/bin/kotlinc" "$KOTLIN_HOME/kotlinc/bin/kotlinc"; do
      if kotlinc_runs "$candidate"; then printf '%s\n' "$candidate"; return 0; fi
    done
  fi
  for candidate in \
    "${SDKMAN_CANDIDATES_DIR:-$HOME/.sdkman/candidates}/kotlin/current/bin/kotlinc" \
    "/root/.sdkman/candidates/kotlin/current/bin/kotlinc" \
    "/usr/local/sdkman/candidates/kotlin/current/bin/kotlinc" \
    "/opt/sdkman/candidates/kotlin/current/bin/kotlinc" \
    "$HOME/kotlinc/bin/kotlinc" \
    "$HOME/kotlin/bin/kotlinc" \
    "$HOME/.local/kotlinc/bin/kotlinc" \
    "$HOME/.local/kotlin/bin/kotlinc" \
    "$HOME/.local/share/kotlin/bin/kotlinc" \
    "$REPO/.tools/kotlinc/bin/kotlinc" \
    "$REPO/.tools/kotlin/kotlinc/bin/kotlinc" \
    "$REPO/.tools/kotlin/bin/kotlinc" \
    "/usr/bin/kotlinc" \
    "/usr/local/bin/kotlinc" \
    "/usr/local/kotlin/bin/kotlinc" \
    "/usr/share/kotlin/bin/kotlinc" \
    "/opt/kotlin/bin/kotlinc" \
    "/opt/kotlinc/bin/kotlinc" \
    "/opt/kotlin/kotlinc/bin/kotlinc" \
    "/snap/bin/kotlinc" \
    "/snap/kotlin/current/bin/kotlinc" \
    "/opt/homebrew/bin/kotlinc" \
    "/usr/local/opt/kotlin/bin/kotlinc" \
    "/home/linuxbrew/.linuxbrew/bin/kotlinc" \
    "$HOME/.linuxbrew/bin/kotlinc" \
    "/opt/freebuff/toolchains/kotlin/current/bin/kotlinc" \
    "/opt/freebuff/toolchains/kotlinc/bin/kotlinc" \
    "/tmp/ph-check/kotlin/kotlinc/bin/kotlinc" \
    "/tmp/ph-check/kotlin/bin/kotlinc" \
    "/tmp/kotlinc/bin/kotlinc" \
    "/tmp/kotlin/bin/kotlinc" \
    "/tmp/kotlin-compiler/bin/kotlinc" \
  ; do
    if kotlinc_runs "$candidate"; then printf '%s\n' "$candidate"; return 0; fi
  done
  for pattern in \
    "$HOME/.sdkman/candidates/kotlin/*/bin/kotlinc" \
    "/root/.sdkman/candidates/kotlin/*/bin/kotlinc" \
    "/usr/local/sdkman/candidates/kotlin/*/bin/kotlinc" \
    "/opt/sdkman/candidates/kotlin/*/bin/kotlinc" \
    "$REPO/.tools/kotlinc*/bin/kotlinc" \
    "/opt/kotlin*/bin/kotlinc" \
    "/opt/freebuff/toolchains/kotlin/*/bin/kotlinc" \
    "${RUNNER_TOOL_CACHE:-/nonexistent}/kotlin/*/x64/bin/kotlinc" \
    "${RUNNER_TOOL_CACHE:-/nonexistent}/kotlin/*/*/bin/kotlinc" \
    "/tmp/kotlinc*/bin/kotlinc" \
    "/tmp/kotlin*/bin/kotlinc" \
  ; do
    while IFS= read -r candidate; do
      if kotlinc_runs "$candidate"; then printf '%s\n' "$candidate"; return 0; fi
    done < <(compgen -G "$pattern" 2>/dev/null || true)
  done
  return 1
}

resolve_symlink() {
  local target="$1" dir
  while [ -L "$target" ]; do
    dir="$(cd -P "$(dirname "$target")" 2>/dev/null && pwd || true)"
    target="$(readlink "$target" 2>/dev/null || true)"
    [ -n "$target" ] || return 1
    case "$target" in
      /*) ;;
      *) target="$dir/$target" ;;
    esac
  done
  if [ -e "$target" ]; then
    dir="$(cd -P "$(dirname "$target")" 2>/dev/null && pwd || true)"
    if [ -n "$dir" ]; then
      printf '%s/%s\n' "$dir" "$(basename "$target")"
      return 0
    fi
  fi
  printf '%s\n' "$target"
}

# Find java in environment homes, package installs, SDKMAN, Homebrew,
# Android Studio JBR, local tool folders, and temporary test tool folders.
find_java() {
  local candidate pattern home
  for home in \
    "${JDK_HOME:-}" \
    "${JRE_HOME:-}" \
    "${JAVA_HOME_25_X64:-}" \
    "${JAVA_HOME_21_X64:-}" \
    "${JAVA_HOME_17_X64:-}" \
    "${JAVA_HOME_11_X64:-}" \
    "${JAVA_HOME_8_X64:-}" \
    "${JAVA_HOME_25_arm64:-}" \
    "${JAVA_HOME_21_arm64:-}" \
    "${JAVA_HOME_17_arm64:-}" \
    "${JAVA_HOME_11_arm64:-}" \
    "${JAVA_HOME_8_arm64:-}" \
  ; do
    if [ -n "$home" ] && java_runs "$home/bin/java"; then
      printf '%s\n' "$home/bin/java"
      return 0
    fi
  done
  for candidate in \
    "${SDKMAN_CANDIDATES_DIR:-$HOME/.sdkman/candidates}/java/current/bin/java" \
    "/root/.sdkman/candidates/java/current/bin/java" \
    "/usr/local/sdkman/candidates/java/current/bin/java" \
    "/opt/sdkman/candidates/java/current/bin/java" \
    "/usr/lib/jvm/java-21-openjdk-amd64/bin/java" \
    "/usr/lib/jvm/java-21-openjdk-arm64/bin/java" \
    "/usr/lib/jvm/java-17-openjdk-amd64/bin/java" \
    "/usr/lib/jvm/java-17-openjdk-arm64/bin/java" \
    "/usr/lib/jvm/default-java/bin/java" \
    "/usr/lib/jvm/default/bin/java" \
    "/usr/lib/jvm/java-21-openjdk/bin/java" \
    "/usr/lib/jvm/java-17-openjdk/bin/java" \
    "/usr/local/openjdk/bin/java" \
    "/usr/local/java/bin/java" \
    "$HOME/android-studio/jbr/bin/java" \
    "$HOME/Android/android-studio/jbr/bin/java" \
    "$HOME/jdk/bin/java" \
    "$HOME/java/bin/java" \
    "$REPO/.tools/jdk/bin/java" \
    "/opt/android-studio/jbr/bin/java" \
    "/usr/local/android-studio/jbr/bin/java" \
    "/snap/android-studio/current/android-studio/jbr/bin/java" \
    "/opt/java/bin/java" \
    "/opt/jdk/bin/java" \
    "/opt/jbr/bin/java" \
    "/opt/homebrew/opt/openjdk/bin/java" \
    "/opt/homebrew/opt/openjdk@21/bin/java" \
    "/opt/homebrew/opt/openjdk@17/bin/java" \
    "/usr/local/opt/openjdk/bin/java" \
    "/usr/local/opt/openjdk@21/bin/java" \
    "/usr/local/opt/openjdk@17/bin/java" \
    "/opt/freebuff/toolchains/java/current/bin/java" \
    "/opt/freebuff/toolchains/jdk/current/bin/java" \
    "/tmp/jdk-root/usr/lib/jvm/java-17-openjdk-amd64/bin/java" \
    "/tmp/jdk-root/usr/lib/jvm/java-21-openjdk-amd64/bin/java" \
    "/tmp/jdk/bin/java" \
    "/Applications/Android Studio.app/Contents/jbr/Contents/Home/bin/java" \
    "$HOME/Applications/Android Studio.app/Contents/jbr/Contents/Home/bin/java" \
  ; do
    if java_runs "$candidate"; then printf '%s\n' "$candidate"; return 0; fi
  done
  for pattern in \
    "$HOME/.sdkman/candidates/java/*/bin/java" \
    "/root/.sdkman/candidates/java/*/bin/java" \
    "/usr/local/sdkman/candidates/java/*/bin/java" \
    "/opt/sdkman/candidates/java/*/bin/java" \
    "$HOME/.jdks/*/bin/java" \
    "/root/.jdks/*/bin/java" \
    "$HOME/.gradle/jdks/*/bin/java" \
    "/usr/lib/jvm/*/bin/java" \
    "/usr/lib64/jvm/*/bin/java" \
    "/usr/local/openjdk*/bin/java" \
    "/usr/local/java/*/bin/java" \
    "/opt/java/*/bin/java" \
    "/opt/jdk*/bin/java" \
    "/opt/jdk/*/bin/java" \
    "/opt/jvm/*/bin/java" \
    "/opt/android-studio*/jbr/bin/java" \
    "/opt/homebrew/opt/openjdk*/bin/java" \
    "/usr/local/opt/openjdk*/bin/java" \
    "$REPO/.tools/jdk*/bin/java" \
    "$REPO/.tools/jdk/*/bin/java" \
    "$REPO/.tools/java*/bin/java" \
    "/opt/freebuff/toolchains/java/*/bin/java" \
    "/opt/freebuff/toolchains/jdk/*/bin/java" \
    "/tmp/jdk-root/usr/lib/jvm/*/bin/java" \
    "/tmp/jdk*/bin/java" \
    "/tmp/ph-check/jdk*/bin/java" \
    "/opt/hostedtoolcache/Java_Temurin_HotSpot/*/*/bin/java" \
    "/Library/Java/JavaVirtualMachines/*/Contents/Home/bin/java" \
    "$HOME/Library/Java/JavaVirtualMachines/*/Contents/Home/bin/java" \
  ; do
    while IFS= read -r candidate; do
      if java_runs "$candidate"; then printf '%s\n' "$candidate"; return 0; fi
    done < <(compgen -G "$pattern" 2>/dev/null || true)
  done
  return 1
}

JAVA_BIN=""
if [ -n "${JAVA_HOME:-}" ] && java_runs "$JAVA_HOME/bin/java"; then
  JAVA_BIN="$JAVA_HOME/bin/java"
fi
if [ -z "$JAVA_BIN" ]; then
  candidate="$(command -v java 2>/dev/null || true)"
  if java_runs "$candidate"; then
    JAVA_BIN="$candidate"
  fi
fi
if [ -z "$JAVA_BIN" ]; then
  JAVA_BIN="$(find_java || true)"
fi
if [ -z "$JAVA_BIN" ]; then
  echo "ERROR: PlayHub update cache test needs Java, but java was not found." >&2
  if [ -n "${JAVA_HOME:-}" ]; then
    if is_executable_file "$JAVA_HOME/bin/java"; then
      echo "JAVA_HOME is set to '$JAVA_HOME', but '$JAVA_HOME/bin/java' did not run successfully." >&2
    else
      echo "JAVA_HOME is set to '$JAVA_HOME', but '$JAVA_HOME/bin/java' is not executable." >&2
    fi
  fi
  echo "Install a JDK (17 or newer), or set JAVA_HOME=/path/to/jdk." >&2
  echo "Checked PATH, JAVA_HOME, /usr/lib/jvm, SDKMAN, Homebrew, Android Studio JBR, and /tmp tool folders." >&2
  exit 2
fi

# The kotlinc launcher starts a JVM itself. Make the discovered Java visible even
# when it is not on PATH, and point JAVA_HOME at the matching JDK home.
JAVA_REAL="$(resolve_symlink "$JAVA_BIN" 2>/dev/null || printf '%s' "$JAVA_BIN")"
JAVA_BIN_DIR="$(cd -P "$(dirname "$JAVA_REAL")" 2>/dev/null && pwd || true)"
if [ -n "$JAVA_BIN_DIR" ]; then
  RESOLVED_JAVA_HOME="$(cd -P "$JAVA_BIN_DIR/.." 2>/dev/null && pwd || true)"
  if [ -n "$RESOLVED_JAVA_HOME" ] && is_executable_file "$RESOLVED_JAVA_HOME/bin/java"; then
    export JAVA_HOME="$RESOLVED_JAVA_HOME"
  else
    unset JAVA_HOME || true
  fi
  export PATH="$JAVA_BIN_DIR:${PATH:-/usr/local/bin:/usr/bin:/bin}"
else
  export PATH="$(dirname "$JAVA_BIN"):${PATH:-/usr/local/bin:/usr/bin:/bin}"
fi

KOTLINC_BIN=""
if [ -n "${KOTLINC:-}" ]; then
  if ! KOTLINC_BIN="$(resolve_kotlinc_override "$KOTLINC")"; then
    echo "ERROR: KOTLINC is set to '$KOTLINC', but no executable kotlinc was found there." >&2
    echo "Set KOTLINC to the kotlinc launcher (or its install folder), or unset it to search common locations." >&2
    exit 2
  fi
  if ! kotlinc_runs "$KOTLINC_BIN"; then
    echo "ERROR: KOTLINC is set to '$KOTLINC', but '$KOTLINC_BIN' did not run successfully." >&2
    echo "Set KOTLINC to a working kotlinc launcher (or its install folder), or unset it to search common locations." >&2
    exit 2
  fi
else
  KOTLINC_BIN="$(command -v kotlinc 2>/dev/null || true)"
  if ! kotlinc_runs "$KOTLINC_BIN"; then
    KOTLINC_BIN="$(find_kotlinc || true)"
  fi
  if [ -z "$KOTLINC_BIN" ]; then
    echo "ERROR: PlayHub update cache test needs kotlinc, but kotlinc was not found." >&2
    echo "Install Kotlin, or set KOTLINC=/path/to/kotlinc (or its install folder)." >&2
    echo "Checked PATH, KOTLIN_HOME, SDKMAN, Homebrew, /usr, /opt, /tmp tool folders, and repo .tools." >&2
    exit 2
  fi
fi

python3 - "$SCRIPT" "$TMP/UpdateCache.kt" <<'PY'
import sys
from pathlib import Path

script = Path(sys.argv[1]).read_text(encoding="utf-8")
cache_marker = 'atomic_write "$PLAYHUB_APP_DIR/src/com/overpulse/playhub/UpdateCache.kt" 0644 <<\'EOF\'\n'
start = script.index(cache_marker)
start = script.index("\n", start) + 1
end = script.index("\nEOF\n", start)
Path(sys.argv[2]).write_text(script[start:end] + "\n", encoding="utf-8")

main_marker = 'atomic_write "$PLAYHUB_APP_DIR/src/com/overpulse/playhub/MainActivity.kt" 0644 <<\'EOF\'\n'
main_start = script.index(main_marker)
main_start = script.index("\n", main_start) + 1
main_end = script.index("\nEOF\n", main_start)
main = script[main_start:main_end]
for needle in (
    "updateCache = UpdateCache<JSONObject>()",
    "updateCache.get(SystemClock.elapsedRealtime(), force)",
    "buildUpdatesPayload()",
    "UpdateCachePayload(payload, updateTtlMs(remoteReachable))",
    'put("cached", true)',
):
    assert needle in main, f"MainActivity is not wired to UpdateCache: {needle}"
PY

cat > "$TMP/UpdateCacheTest.kt" <<'KT'
package com.overpulse.playhub

import kotlin.system.exitProcess

private var checks = 0
private var failures = 0

private fun check(name: String, ok: Boolean) {
    checks += 1
    if (ok) {
        println("ok    $name")
    } else {
        failures += 1
        println("FAIL  $name")
    }
}

fun main() {
    val t0 = 1_000_000L

    check("success TTL is 15 minutes", UPDATE_CACHE_TTL_MS == 15 * 60 * 1000L)
    check("failure TTL is 60 seconds", UPDATE_FAILURE_TTL_MS == 60 * 1000L)
    check("force cooldown is 30 seconds", UPDATE_FORCE_COOLDOWN_MS == 30 * 1000L)
    check("reachable checks use the 15-minute TTL", updateTtlMs(true) == UPDATE_CACHE_TTL_MS)
    check("failed checks use the 60-second TTL", updateTtlMs(false) == UPDATE_FAILURE_TTL_MS)

    val successCache = UpdateCache<String>()
    var successFetches = 0
    fun fetchSuccess(tag: String): () -> UpdateCachePayload<String> = {
        successFetches += 1
        UpdateCachePayload(tag, updateTtlMs(true))
    }
    val first = successCache.get(t0, false, fetchSuccess("v1"))
    check("first request fetches", !first.cached && first.payload == "v1" && successFetches == 1)
    val cachedBeforeTtl = successCache.get(
        t0 + UPDATE_CACHE_TTL_MS - 1,
        false,
        fetchSuccess("v2")
    )
    check(
        "success cache stays valid before 15 minutes",
        cachedBeforeTtl.cached && cachedBeforeTtl.payload == "v1" && successFetches == 1
    )
    val expiredAtTtl = successCache.get(t0 + UPDATE_CACHE_TTL_MS, false, fetchSuccess("v2"))
    check(
        "success cache refreshes at 15 minutes",
        !expiredAtTtl.cached && expiredAtTtl.payload == "v2" && successFetches == 2
    )

    val forceCache = UpdateCache<String>()
    var forceFetches = 0
    fun fetchForced(tag: String): () -> UpdateCachePayload<String> = {
        forceFetches += 1
        UpdateCachePayload(tag, updateTtlMs(true))
    }
    forceCache.get(t0, false, fetchForced("f1"))
    val forceTooEarly = forceCache.get(
        t0 + UPDATE_FORCE_COOLDOWN_MS - 1,
        true,
        fetchForced("f2")
    )
    check(
        "force request stays cached before 30 seconds",
        forceTooEarly.cached && forceTooEarly.payload == "f1" && forceFetches == 1
    )
    val normalAtCooldown = forceCache.get(t0 + UPDATE_FORCE_COOLDOWN_MS, false, fetchForced("f2"))
    check(
        "normal request still uses success cache at 30 seconds",
        normalAtCooldown.cached && normalAtCooldown.payload == "f1" && forceFetches == 1
    )
    val forceAtCooldown = forceCache.get(t0 + UPDATE_FORCE_COOLDOWN_MS, true, fetchForced("f2"))
    check(
        "force request refreshes at 30 seconds",
        !forceAtCooldown.cached && forceAtCooldown.payload == "f2" && forceFetches == 2
    )
    val forceAgainTooEarly = forceCache.get(
        t0 + 2 * UPDATE_FORCE_COOLDOWN_MS - 1,
        true,
        fetchForced("f3")
    )
    check(
        "force cooldown restarts after a forced refresh",
        forceAgainTooEarly.cached && forceAgainTooEarly.payload == "f2" && forceFetches == 2
    )
    val forceAgain = forceCache.get(
        t0 + 2 * UPDATE_FORCE_COOLDOWN_MS,
        true,
        fetchForced("f3")
    )
    check(
        "second forced refresh runs after another 30 seconds",
        !forceAgain.cached && forceAgain.payload == "f3" && forceFetches == 3
    )

    val failureCache = UpdateCache<String>()
    var failureFetches = 0
    failureCache.get(t0, false) {
        failureFetches += 1
        UpdateCachePayload("offline1", updateTtlMs(false))
    }
    val cachedBeforeFailureTtl = failureCache.get(t0 + UPDATE_FAILURE_TTL_MS - 1, false) {
        failureFetches += 1
        UpdateCachePayload("offline2", updateTtlMs(false))
    }
    check(
        "failed check stays cached before 60 seconds",
        cachedBeforeFailureTtl.cached &&
            cachedBeforeFailureTtl.payload == "offline1" &&
            failureFetches == 1
    )
    val failureExpired = failureCache.get(t0 + UPDATE_FAILURE_TTL_MS, false) {
        failureFetches += 1
        UpdateCachePayload("online", updateTtlMs(true))
    }
    check(
        "failed check retries at 60 seconds",
        !failureExpired.cached && failureExpired.payload == "online" && failureFetches == 2
    )

    val retryCache = UpdateCache<String>()
    var retryFetches = 0
    retryCache.get(t0, false) {
        retryFetches += 1
        UpdateCachePayload("offline", updateTtlMs(false))
    }
    val retryTooEarly = retryCache.get(t0 + UPDATE_FORCE_COOLDOWN_MS - 1, true) {
        retryFetches += 1
        UpdateCachePayload("online", updateTtlMs(true))
    }
    check(
        "force request stays cached during failure cooldown",
        retryTooEarly.cached && retryTooEarly.payload == "offline" && retryFetches == 1
    )
    val retryAtCooldown = retryCache.get(t0 + UPDATE_FORCE_COOLDOWN_MS, true) {
        retryFetches += 1
        UpdateCachePayload("online", updateTtlMs(true))
    }
    check(
        "force request bypasses failure cache after 30 seconds",
        !retryAtCooldown.cached && retryAtCooldown.payload == "online" && retryFetches == 2
    )

    val rollbackCache = UpdateCache<String>()
    rollbackCache.get(t0, false) { UpdateCachePayload("v1", updateTtlMs(true)) }
    val rollback = rollbackCache.get(t0 - 5000, false) {
        UpdateCachePayload("v2", updateTtlMs(true))
    }
    check("clock rollback clamps age to zero", rollback.cached && rollback.payload == "v1")

    if (failures > 0) {
        println("result: ${checks - failures} passed, $failures failed")
        exitProcess(1)
    }
    println("result: $checks passed, 0 failed")
}
KT

"$KOTLINC_BIN" "$TMP/UpdateCache.kt" "$TMP/UpdateCacheTest.kt" -include-runtime -d "$TMP/cache-test.jar" >"$TMP/kotlinc.out" 2>"$TMP/kotlinc.err" || {
  cat "$TMP/kotlinc.out" >&2
  cat "$TMP/kotlinc.err" >&2
  exit 1
}
"$JAVA_BIN" -jar "$TMP/cache-test.jar"
