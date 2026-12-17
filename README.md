# Overpulse OS

A zero-root, user-space runtime and background guard system for Android (`Termux` / `PRoot`) and Linux/VM environments. Everything lives inside `$HOME` and `$PREFIX` with no root required, no `sudo` assumptions, and no changes to the primary Android OS.

## Key Features
- **Guarded Background Worker (`bgworker.sh`):** Runs in a detached `tmux` session with `termux-wake-lock` support, backoff/skip guards (`overpulse.lock` and `~/.local/state/aicore/active_workload`), and a 500-line log cap at `~/bgworker.log`.
- **Safe Credential Storage:** Keeps API keys locally in `~/.config/overpulse/deepseek.env` with `600` permissions.
- **Modular CLI (`~/bin/overpulse`):** Supports `hud`, `hub-ui`, `hal-detect`, `caps-check`, `sys-guard`, `game-launcher`, `autopilot`, `trim`, and `shell`.
- **Startup & Widget Hooks:** Supports interactive first-run check (`overpulse-autocheck.sh`), shell startup (`overpulse-startup.sh`), `Termux:Boot` (`~/.termux/boot/overpulse.sh`), and `Termux:Widget` shortcuts (`~/.shortcuts/`).
- **Automated Packaging:** GitHub Actions workflow (`.github/workflows/build-overpulse.yml`) builds user-space `.tar.gz` archives and compressed `.img.xz` disk images with `SHA256SUMS`.

## Quick Start (User Space)
```bash
export PATH="$HOME/bin:$PATH"
overpulse hal-detect
overpulse sys-guard
overpulse hud
