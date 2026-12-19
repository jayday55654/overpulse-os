#!/usr/bin/env bash
# Run this after you edit any script, then commit SHA256SUMS. The installer refuses files that do not match it.
set -eu
cd "$(dirname "$0")/.."
sha256sum aicore-android.sh aicore-pc.sh bgworker.sh start.sh overpulse-autocheck.sh overpulse-startup.sh boot-hook.sh setup.sh install.sh uninstall.sh README.md PROBLEMS-AND-FIXES.md > SHA256SUMS
echo "SHA256SUMS updated"
