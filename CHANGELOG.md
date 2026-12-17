# Changelog

## 2.4.0
- Product name: **Overpulse OS** (engine and legacy command name: AICore). New `overpulse` command; `aicore` still works.
- One bundle: Android (Termux) and PC/Linux/WSL editions, installer, uninstaller.
- Strict gatekeeper allowlist (fuzz-tested); trial profiles roll back on fast failure, promote on clean or 15 s+ runs.
- 4 to 8 GB storage budget; Box64/FEX caches counted; downloads HTTPS-only with optional sha256.
- Cloud server: token login, size-capped uploads, traversal and symlink blocked.
- Fixes: reused-PID locks, safe `cloud stop`, exit 130/137/143 never blame a trial, snapshot link/path checks.
- GPU-aware "best path" advice and Android reliability tips in `caps-check`.
- 22 built-in self-test checks (`aicore selftest`).
