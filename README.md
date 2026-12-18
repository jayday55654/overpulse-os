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

**Phone-only setup:** you can do everything on the phone with Termux. No PC,
no USB cable and no root. See [docs/PHONE-ONLY.md](docs/PHONE-ONLY.md) for the
steps, backup and recovery.

> **Data wipe safety:** Flashing a phone from a host PC (Windows, Mac or
> Linux) with `adb`/`fastboot` needs an unlocked bootloader and erases all
> data. Back up your files first. Android emulators cannot flash a real phone.
> Only Termux user-space mode and VM apps leave your main Android system
> untouched (no root, no unlock, no data wipe).

**Backup and recovery note:** Back up your data and follow the backup, safe
exit and recovery steps in [docs/PHONE-ONLY.md](docs/PHONE-ONLY.md) before you
run `install.sh` or `uninstall.sh`. Background workers and optional VM/runner
sessions may pause or be reclaimed when idle or backgrounded to save memory and
battery.

## Hardware requirements

- 64-bit ARM phone (`arm64-v8a`). 32-bit phones are not supported.
- Android 8.0 (API 26) or newer.
- At least 2 GB RAM (4 GB or more is better).
- At least 1 GB free phone storage.

Run `bash tools/device-check.sh` on the phone. It prints `PASS`, `WARN` or
`FAIL` with a `next:` hint.

Real-phone test steps and the report template are in
[docs/TESTING.md](docs/TESTING.md). Until those checks pass on a physical
phone, this release is **ready for real-device testing**, not verified on
hardware.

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
  `autopilot`, `decoder`, `profile`, `games`, `supervise`, `trim`, and `shell`.
- **Hub UI (`hub-ui/`):** local web control center with live status, logs,
  telemetry, AI tab, Decoder tab and local GGUF model server controls. Styling
  is inline/local, with no external CDN dependency. `overpulse-all-in.sh`
  installs it and the launcher in one step.
- **Low-power scaling:** the Hub UI selects `Eco`, `Balanced`, or `Turbo`
  automatically from device RAM, CPU cores, and reduced-motion settings, and
  lets the user choose manually. `Eco` lowers particles and disables blur and
  3D tilt; `overpulse profile status|auto|eco|balanced|turbo` shows or stores
  the tier. `overpulse-tier-early.sh` selects the same tiers at early boot.
- **Decoder:** `overpulse decoder status` and
  `overpulse decoder probe <path-or-url> [auto|hardware|software]` inspect
  hardware decode hints and software fallback (`ffprobe` if installed). The Hub
  Decoder tab provides the same checks safely. Hardware decode depends on
  vendor codecs; software decode uses CPU and can add heat and battery drain on
  older phones. Status also reports `arch`, `decode_mode`
  (`hardware-capable` or `software-fallback`), `/dev/dri` and EGL hints, and
  `npu_apu_tpu_accel: not a feature yet`.
- **Game catalog scanner:** `bin/overpulse-hub-scan` (also
  `overpulse games scan` and `overpulse games status`) writes
  `~/.local/state/aicore/hub-catalog.json` from Android `category=GAME`
  packages and `~/overpulse-games/**/*.exe` files. Set `OVERPULSE_PC_GAMES_DIR`
  or `OVERPULSE_PC_RUNNER` to change the PC folder or runner. The Hub UI Game
  Hub button "Scan Android / PC Games" calls `/api/games`. It runs without
  root and only writes inside the Overpulse state directory.
- **Crash supervisor:** `bin/overpulse-supervisor` (also
  `overpulse supervise [--max N] [--window SEC] [--delay SEC] <command>`) runs
  a command, restarts a failed one, and stops after too many crashes in the
  window so it never makes an infinite restart loop. It does not restart on a
  clean exit or signal stop (137/143), and logs to
  `~/.local/state/aicore/supervisor.log`.
- **Local Credentials:** stores DeepSeek API configuration in
  `~/.config/overpulse/deepseek.env` with `600` permissions.
- **Graphics tiers:** `apply-overpulse-tier.sh` (manual `build.prop` mode with
  `eco`, `balanced`, `turbo`, and legacy aliases) and `overpulse-tier-early.sh`
  (early-boot adaptive profile by Android SDK, RAM, and CPU cores) choose the
  rendering profile for old and new phones.

## Quick start with only your phone (Termux, user-space)

1. Back up your phone and install Termux from F-Droid or GitHub. Full steps,
   Android limits, backup and recovery are in
   [docs/PHONE-ONLY.md](docs/PHONE-ONLY.md).
2. In Termux, from the repo folder, check the phone (no root, no PC):

   ```bash
   bash tools/device-check.sh --out ~/device-report.txt
   ```

   Fix every `FAIL` line before you go on.
3. Install Overpulse OS:

   ```bash
   bash install.sh
   # or the full one-shot bundle (Hub UI, launcher, router):
   bash overpulse-all-in.sh
   ```
4. Run it:

   ```bash
   export PATH="$HOME/bin:$PATH"
   overpulse hal-detect
   overpulse sys-guard
   overpulse hud
   overpulse hub-ui show
   ```

This mode does not change the Android system partition. To stop it, follow
"Safe exit" in [docs/PHONE-ONLY.md](docs/PHONE-ONLY.md). To remove it, run
`bash uninstall.sh`.

## Optional VM apps (not tested)

These apps are not part of Overpulse OS. Install them only from official
sources.

- **AndVM** ([andvm.cn/en](https://andvm.cn/en)) runs supported Android GSI
  images as a virtual machine on a phone. It is **not tested** with Overpulse
  OS. Virtual machine apps need a lot of RAM and free storage.
- **DroidDeck** ([droid-deck.dev](https://droid-deck.dev/)) is **not** an
  Android virtual machine and cannot boot Android system images. It runs a
  Linux desktop and Steam/Proton games on Android. GPU limits: Adreno 730 or
  newer for normal use; Mali, Xclipse and PowerVR are experimental; Adreno 710
  is not supported.

Termux user-space mode is the recommended phone-only path.

## Optional Hardware Acceleration (NPU / Phone APU / AMD APU / TPU)

- **Not a feature yet:** Overpulse OS does not include NPU-assisted upscaling
  or frame generation now. Some apps and device runners may offer these
  features where the chipset, vendor driver, and app support them, but they
  are not guaranteed on every phone or PC.
- **Requires vendor libraries:** NPU use needs vendor libraries and delegates
  (such as Qualcomm QNN, MediaTek NeuroPilot, or Android NNAPI). A setting
  alone does nothing, and NPUs do not replace a GPU for raw 3D rendering.
- **Phone APU vs. AMD APU:** On phones, "APU" often refers to the AI
  processing unit; on PCs, AMD uses "APU" for its combined CPU+GPU chip. For
  AMD APU and Linux/Proton setups, keeping Vulkan, Mesa, Proton, and shader
  pre-caching up to date matters most.
- **TPU note:** Pixel Tensor chips include a Google TPU/NPU, but games do not
  use it for 3D rendering. TPUs are not a standard gaming accelerator on
  phones or PCs.
- **Permissions, heat & battery limits:** Apps may not have permission to
  access the NPU on all Android versions. Long AI tasks can add heat and drain
  battery—test each device.
- **Testing status:** Graphics tier profiles exist for older and newer
  devices, but real-hardware testing is still needed (see
  [docs/TESTING.md](docs/TESTING.md)).

## Optional offline-first and local-sync apps (reference/bundling)

Any built-in or optional utility should save data locally on the phone first.
When Wi-Fi or internet returns, send queued changes with a sync queue. Local
Wi-Fi transfer (for example LocalSend) is also valid. Show clear offline and
sync status indicators. When two edits conflict, keep both or ask the user.
Do not lose local edits.

Do not overwrite core OS checks when you add optional app bundles. Keep
`tools/device-check.sh`, `tools/verify-device.sh` and `SHA256SUMS` working.

## Resilience and stress checks

Before you rely on a phone or VM app, run the manual checks in
[docs/TESTING.md](docs/TESTING.md): network drop and recovery (offline start,
mid-session drop, clean reconnect), UI stress (rapid tab, panel and drawer
switching, real invalid inputs, rotation and backgrounding), NPU/APU/GPU
baseline vs. offload and fallback on older or unsupported GPUs, low storage,
reboot after install, and uninstall with restore. Record `PASS`, `WARN` or
`FAIL` with your exact phone model and Android version.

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
- Run the phone check directly on the phone: `bash tools/device-check.sh`.
  After the first boot run `bash tools/verify-device.sh`. Both run without
  root or a PC. For PC-based flashing, add `--adb` to either script.

Flashing is not a phone-only step. It needs a host PC (Windows, Mac or Linux)
with `adb`/`fastboot`, an unlocked bootloader and a USB cable. Android
emulators cannot flash a real phone. For no-PC setup use
[docs/PHONE-ONLY.md](docs/PHONE-ONLY.md).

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
| `bin/overpulse-hub-scan`, `bin/overpulse-supervisor` | Game catalog scanner and bounded crash supervisor |
| `tools/make-android-image.sh` | Build the flashable Android image set |
| `tools/build-aosp.sh`, `device/overpulse/arm64/` | AOSP source build |
| `tools/inject-image.sh` | Inject scripts into an ext4 image |
| `tools/device-check.sh`, `tools/verify-device.sh` | Phone checks: run on the phone, or with `--adb` from a PC |
| `docs/PHONE-ONLY.md` | Use Overpulse OS with only a phone: Termux, backup, safe exit, recovery |
| `docs/FLASHING.md` | Bootloader unlock, flashing, restore steps (needs a PC) |
| `docs/AOSP-BUILD.md` | Source build requirements and steps |
| `docs/TESTING.md` | Old/new phone test matrix and report template |
| `PROBLEMS-AND-FIXES.md` | Known issues and fixes |
