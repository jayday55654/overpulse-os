# Overpulse OS (Android)

A zero-root, user-space operating system runtime for Android (`Termux` and `PRoot` sandboxes). Everything runs inside `$HOME` and `$PREFIX` without root, `sudo`, or modifying the main Android OS.

## Android Architecture
- **Guarded Background Worker (`bgworker.sh`):** Runs in a detached `tmux` session with `termux-wake-lock` support when available, guard checks (`overpulse.lock` and `~/.local/state/aicore/active_workload`), and a 500-line capped log at `~/bgworker.log`.
- **Android Hooks:** Supports `Termux:Boot` (`~/.termux/boot/overpulse.sh`) for automatic startup after reboot and `Termux:Widget` (`~/.shortcuts/`) for one-tap start and status checks.
- **OS Command Router (`~/bin/overpulse`):** Provides user-space subcommands including `hud`, `hub-ui`, `hal-detect`, `caps-check`, `sys-guard`, `game-launcher`, `autopilot`, `trim`, and `shell`.
- **Local Credentials:** Stores DeepSeek API configuration in `~/.config/overpulse/deepseek.env` with `600` permissions.
- **Automated Packaging:** GitHub Actions workflow (`.github/workflows/build-overpulse.yml`) builds user-space `.tar.gz` archives and `.img.xz` images with `SHA256SUMS`.

## Quick Start on Android
```bash
export PATH="$HOME/bin:$PATH"
overpulse hal-detect
overpulse sys-guard
overpulse hud
