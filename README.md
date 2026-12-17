# Overpulse OS (Android)

Overpulse OS is an AI core gaming OS for Android phones. It runs in three ways:

1. **User-space mode (no root, no flashing):** a user-space runtime for Termux
   and PRoot sandboxes. Everything runs inside `$HOME` and `$PREFIX` without
   root, `sudo`, or system partition changes.
2. **Flashable Android system image:** an ARM64 Android system image with
   Overpulse OS built in, flashed to the `system` partition with fastboot. It
   needs an unlocked bootloader and a Project Treble phone. See
   [docs/FLASHING.md](docs/FLASHING.md).
3. **AOSP source build:** the product tree in `device/overpulse/arm64` and
   `tools/build-aosp.sh` compile the system image from AOSP source. See
   [docs/AOSP-BUILD.md](docs/AOSP-BUILD.md).

Real-phone test steps and the report template are in
[docs/TESTING.md](docs/TESTING.md).

## Android architecture (user-space mode)

- **Guarded Background Worker (`bgworker.sh`):** runs in a detached `tmux`
  session with `termux-wake-lock` support when available, guard checks
  (`overpulse.lock` and `~/.local/state/aicore/active_workload`), and a
  500-line capped log at `~/bgworker.log`. On system images without bash or
  tmux, `boot-hook.sh` uses the POSIX `android-worker.sh` fallback.
- **Android Hooks:** supports `Termux:Boot` (`~/.termux/boot/overpulse.sh`)
  for automatic startup after reboot and `Termux:Widget` (`~/.shortcuts/`) for
  one-tap start and status checks. System images start at boot from the
  Android init rc file (`overpulse.rc`).
- **OS Command Router (`~/bin/overpulse`):** user-space subcommands including
  `hud`, `hub-ui`, `hal-detect`, `caps-check`, `sys-guard`, `game-launcher`,
  `autopilot`, `trim`, and `shell`.
- **Hub UI (`hub-ui/`):** local web control center with live status, logs,
  telemetry, AI tab and local GGUF model server controls. `overpulse-all-in.sh`
  installs it and the launcher in one step.
- **Local Credentials:** stores DeepSeek API configuration in
  `~/.config/overpulse/deepseek.env` with `600` permissions.
- **Graphics tiers:** `apply-overpulse-tier.sh` (manual `build.prop` mode) and
  `overpulse-tier-early.sh` (early-boot adaptive profile by Android SDK and
  RAM) choose safe or Vulkan rendering for old and new phones.

## Quick start on Android (Termux, user-space)

```bash
# From the repo folder on the phone:
bash install.sh
# or install the full one-shot bundle (Hub UI, launcher, router):
bash overpulse-all-in.sh

export PATH="$HOME/bin:$PATH"
overpulse hal-detect
overpulse sys-guard
overpulse hud
```

## Flashable image and AOSP build

- CI workflows `.github/workflows/build-overpulse.yml` and
  `.github/workflows/build-img-xz.yml` build the user-space `.tar.gz` and, when
  a GSI/system image URL is given, the Android image set with
  `tools/make-android-image.sh`:
  `overpulse-os-2.5-arm64-system.img`, `.img.xz`, `-vbmeta.img`,
  `-fastboot-bundle.zip` and `-SHA256SUMS`.
- `tools/make-android-image.sh` checks that the base image is an ext4 Android
  system image, injects Overpulse OS and its init service, checks the
  filesystem with `e2fsck`, writes Android sparse `system.img`, writes
  `vbmeta.img` with AVB verity and verification disabled, and verifies all
  checksums.
- `.github/workflows/build-aosp.yml` is a manual workflow for a self-hosted
  runner with enough disk for AOSP. Locally, use `bash tools/build-aosp.sh`
  (Android 14 default, about 250 GB free disk, JDK 17).
- Before flashing run `bash tools/device-check.sh`; after the first boot run
  `bash tools/verify-device.sh`. Both work over adb on old and new phones.

Flashing replaces the `system` partition and can erase user data. Keep the
stock firmware for your exact phone model before you flash. The boot and
vendor partitions stay stock for the GSI-style images; phone-specific kernel
and vendor support needs a device tree (see `docs/AOSP-BUILD.md`).

## Repository layout

| Path | Purpose |
| --- | --- |
| `aicore-android.sh`, `aicore-pc.sh` | Android and PC editions (AICore engine) |
| `setup.sh`, `install.sh`, `overpulse-all-in.sh` | User-space installers |
| `boot-hook.sh`, `android-worker.sh`, `bgworker.sh`, `start.sh` | Worker and boot startup |
| `overpulse-tier-early.sh`, `apply-overpulse-tier.sh` | Graphics tier profiles |
| `hub-ui/`, `bin/overpulse-hub-ui` | Hub UI server, page and launcher |
| `tools/make-android-image.sh` | Build the flashable Android image set |
| `tools/build-aosp.sh`, `device/overpulse/arm64/` | AOSP source build |
| `tools/inject-image.sh` | Inject scripts into an ext4 image |
| `tools/device-check.sh`, `tools/verify-device.sh` | Real-phone checks over adb |
| `docs/FLASHING.md` | Bootloader unlock, flashing, restore steps |
| `docs/AOSP-BUILD.md` | Source build requirements and steps |
| `docs/TESTING.md` | Old/new phone test matrix and report template |
| `PROBLEMS-AND-FIXES.md` | Known issues and fixes |
