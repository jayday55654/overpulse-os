# Flash Overpulse OS on a real Android phone

This document covers bootloader unlock, fastboot flashing, and restore steps
for the Overpulse OS Android image set.

> **Phone-only setup (no PC):** if you want to use Overpulse OS on the phone
> with no computer, do not flash. Follow [PHONE-ONLY.md](PHONE-ONLY.md). The
> steps on this page need a host PC (Windows, Mac or Linux) with `adb` and
> `fastboot` and an unlocked bootloader. Android emulators cannot flash a real
> phone. Only Termux user-space mode and VM apps (including AndVM) leave your
> main Android system untouched (no root, no unlock, no data wipe).

> **Read this first.** Flashing from a host PC (Windows, Mac or Linux) with
> `adb`/`fastboot` needs an unlocked bootloader and erases all data. It
> replaces your Android `system` partition. A wrong image or a wrong command
> can make the phone refuse to boot. Android emulators cannot flash a real
> phone. Use a phone you can restore, keep a full stock firmware package for
> your exact model, and back up your data first. No one but you can test your
> exact phone model.

## What files you get

The image builders (`tools/make-android-image.sh`, the GitHub Actions workflows
and `tools/build-aosp.sh`) write a set of partition images, not a full disk
image:

| File | What it is |
| --- | --- |
| `overpulse-os-2.6-a18-arm64-system.img.xz` | v2.6 Android 18 Beta ARM64 GSI system image (Android sparse ext4, xz-compressed), published on the v2.6 release. Unpack it before fastboot flashing: `xz -d file.img.xz` |
| `overpulse-os-2.6-a18-arm64-system.img.xz.sha256` | SHA-256 file for the compressed v2.6 image |
| `overpulse-os-2.6-a18-arm64-SHA256SUMS` | Checksum manifest for generated image files |
| `overpulse-os-2.6-a18-arm64-system.img` | The unpacked Android `system` partition image (Android sparse ext4); rename it to `system.img` for the fastboot steps below |

Optional outputs from `tools/make-android-image.sh --zip` and
`tools/build-aosp.sh` add a `-fastboot-bundle.zip` and a `-vbmeta.img`. The
v2.6 GSI release has neither, and its image set flashes `system.img` only.

Check the checksum before you flash:

```bash
sha256sum -c overpulse-os-2.6-a18-arm64-system.img.xz.sha256
```

For AndVM, import `overpulse-os-2.6-a18-arm64-system.img.xz` directly with the
`system` partition only and no `vbmeta` (see [ANDVM.md](ANDVM.md)). The v2.6
fast GSI route does not create `vbmeta.img`. The protected full AOSP build path
in `tools/build-aosp.sh` keeps its existing default output prefix
`overpulse-os-2.5-aosp-arm64-*` until the pending native AOSP merge; images
from that path may include `vbmeta.img` and a fastboot bundle.

## Flash requirements

- 64-bit ARM phone (`arm64-v8a`), Android 8.0 (API 26) or newer.
- At least 2 GB RAM and 1 GB free phone storage (4 GB RAM or more is better).
- A custom system image works best on a **Project Treble** phone that launched
  with Android 9 (API 28) or newer. Older phones may boot, or may not. Use the
  user-space Termux mode on locked or non-Treble phones.
- Bootloader unlocked. Many carrier-locked phones cannot be unlocked.
- Host PC (Windows, Mac or Linux) with Android platform-tools (`adb` and
  `fastboot`). Android emulators cannot flash a real phone. Not needed for
  phone-only user-space mode; see [PHONE-ONLY.md](PHONE-ONLY.md).
- The full stock firmware package for your exact model (to restore).
- Phone charged above 50 %, USB cable that supports data.
- The image is `arm64` only. Do not flash it on a 32-bit phone.

## Step 1: Check the phone before flashing

You can run the check on the phone itself, with no root, no USB cable and no
PC. Do this first:

1. Install Termux on the phone (see [PHONE-ONLY.md](PHONE-ONLY.md), Step 1).
2. Put the repo on the phone and open Termux in that folder.
3. Run:

   ```bash
   bash tools/device-check.sh --out device-report.txt
   ```

It prints only the model, Android version, API level, ABI, Treble state, A/B
slot, dynamic partition state, bootloader lock state, RAM and free space, and
marks `PASS`, `WARN` or `FAIL` with a `next:` line. Fix `FAIL` lines before you
go on. If the bootloader is locked, read the next step, or use the Termux mode
(see the end of this file).

For flashing, also turn on **Developer options** on the phone: open
**Settings > About phone**, tap **Build number** 7 times, then open
**Developer options** and turn on **USB debugging** and, if shown,
**OEM unlocking**. Connect the phone to the PC and accept the USB debugging
prompt. You can re-run the check from the PC over adb:

```bash
bash tools/device-check.sh --adb --out device-report.txt
```

## Step 2: Unlock the bootloader

Unlocking **erases all user data**. It also turns off phone-specific
protections. Exact steps differ per maker.

Common flow:

```bash
adb reboot bootloader
fastboot devices
```

Then use the unlock command for your device:

```bash
# Most Android 5+ phones:
fastboot flashing unlock

# Some older phones:
fastboot oem unlock

# Pixel / Google devices: follow the on-screen volume key prompt.
```

Maker notes:

- **Xiaomi / Redmi / POCO:** use the Mi Unlock tool and wait for the unlock
  period. `fastboot flashing unlock` alone does not work.
- **Samsung:** uses Download mode and Odin, not fastboot. This fastboot guide
  does not cover Samsung phones. Their bootloader unlock also removes Knox
  features.
- **Huawei / Honor:** bootloader unlock codes are not given out any more on
  most models. Use Termux mode.
- **Carrier-locked phones:** unlock may be blocked. Use Termux mode.
- Re-run `fastboot reboot bootloader` and check `ro.boot.flash.locked` is `0`
  after unlock (or `bash tools/device-check.sh --adb` again).

On phones with a **dynamic partition** layout (Android 10 or newer, `super`
partition in `device-check.sh` output), the `system` partition is a logical
partition inside `super`. You must flash from **fastbootd** (user-space
fastboot). The normal bootloader cannot write it.

## Step 3: Flash the image

Check the download, then unpack it into `system.img` for fastboot:

```bash
sha256sum -c overpulse-os-2.6-a18-arm64-system.img.xz.sha256
xz -d overpulse-os-2.6-a18-arm64-system.img.xz
mv overpulse-os-2.6-a18-arm64-system.img system.img
```

The v2.6 GSI image set has no `vbmeta.img` and no fastboot bundle. The steps
below flash only `system.img`. If you use an image set that includes
`vbmeta.img` (for example from `tools/build-aosp.sh`), flash it first with
`fastboot --disable-verity --disable-verification flash vbmeta vbmeta.img`.

### Method A: older phones (single slot or A/B, no dynamic partitions)

```bash
adb reboot bootloader
fastboot devices
fastboot getvar current-slot        # prints a or b on A/B phones; ignore errors on old phones
fastboot flash system system.img
fastboot -w
fastboot reboot
```

- `fastboot flash system system.img` writes the **active slot** on A/B phones.
  To flash the other slot, repeat with `fastboot --set-active=other` or use the
  explicit partition name from your device guide (for example `system_b`).
- If `vbmeta` fails with "partition not found", the phone has no vbmeta
  partition. Skip that line.
- If the phone has `vbmeta_system` or `vbmeta_vendor` and shows a verity error
  after reboot, follow your device forum guide for those partitions. Do not
  flash a vbmeta image made for another phone model.
- Some old phones need `fastboot erase system` before `fastboot flash system`.

### Method B: newer phones with dynamic partitions

```bash
adb reboot bootloader
fastboot devices
fastboot reboot fastboot             # enter fastbootd; the phone screen shows fastbootd
fastboot devices
fastboot delete-logical-partition product_a    # replace a with your current slot
fastboot delete-logical-partition product_b    # only if the partition exists
fastboot flash system system.img
fastboot -w
fastboot reboot
```

- Use `fastboot getvar current-slot` in the bootloader to read the slot
  (`a` or `b`). On A/B phones some tools accept `system` and pick the active
  slot; if that fails with "partition not found", use `system_a` or `system_b`.
- `delete-logical-partition product_*` frees room for a larger system image.
  The stock `product` partition is gone until you restore stock firmware.
  Do not delete `system_a` or `system_b`.
- If flashing stops with "not enough space", delete the other logical
  partitions you do not need (`product_a`, `product_b`), then flash again.
- Some Android 14+ phones need a newer platform-tools `fastboot`. Update
  Android SDK Platform-Tools if `fastboot reboot fastboot` is unknown.

### First boot

- The first boot can take 5 to 15 minutes. Do not interrupt it.
- Check progress on the phone in Termux (no PC needed):

```bash
bash tools/verify-device.sh --out verify-report.txt
```

  On Android 10 and newer, Termux may not read some boot logs. If a log check
  fails on the phone, connect the USB cable and run the same check from the
  PC:

```bash
adb devices
bash tools/verify-device.sh --adb --out verify-report.txt
```

`verify-device.sh` checks that Android booted, the init rc and files exist,
the boot hook finished, and the background worker wrote a heartbeat. See
`docs/TESTING.md` (or `TESTING.md` in the bundle) for manual checks.

### If the phone does not boot

1. Check the ABI is `arm64-v8a` and that the phone is Treble-compatible.
2. Check that the image set matches the phone steps. The v2.6 GSI image has no
   `vbmeta.img`; if you flashed an AOSP build set that includes `vbmeta.img`,
   flash it before `system.img`. Without it, verified boot may reject the
   changed system partition.
3. Boot to bootloader or recovery. On A/B phones, try the other slot:
   `fastboot --set-active=other` then `fastboot reboot`. The old slot may still
   hold the stock system.
4. If nothing boots, flash the full stock firmware for your exact model with
   the maker's tool or `flash-all` script.
5. For a successful boot with a broken init service (for example SELinux
   denials), see `TESTING.md` and collect `adb shell dmesg` and
   `adb logcat -d` before you restore.

## Step 4: Restore stock Android

Keep the stock firmware for your model ready before flashing. Restore methods:

- **Pixel / Google / phones with factory images:** download the factory image
  for your build, extract it, and run `flash-all.sh` (or `.bat`) in the
  bootloader. This restores boot, vendor, system, vbmeta and user data.
- **Phones with fastboot stock firmware:** flash the stock `boot`, `vendor`,
  `vbmeta` and `system` images for your build with fastboot, or flash the full
  `super` image on dynamic-partition phones.
- **Samsung:** use Odin with the stock AP/BL/CP/CSC files for your model.
- **MediaTek phones:** use SP Flash Tool with the stock scatter firmware.
- **A/B phones without a stock package:** try switching back to the other slot
  first (`fastboot --set-active=other`). It only helps if that slot was not
  overwritten.

## How the image starts Overpulse OS

The image contains:

- `/system/etc/init/overpulse.rc` (or `/etc/init/overpulse.rc` in legacy
  layout): starts `boot-hook.sh` after `sys.boot_completed=1`, and starts
  `overpulse-tier-early.sh` at `early-boot`.
- `/opt/overpulse-os` (GSI injected) or `/system/opt/overpulse-os` (AOSP
  product): scripts, hub UI and docs.

The boot hook on Android uses `/system/bin/sh` and starts `android-worker.sh`.
It does not need bash or tmux. HOME is set to `/data/local/tmp` when init
starts the service root user, so the boot log is
`/data/local/tmp/overpulse-boot.log` and the worker log is
`/data/local/tmp/bgworker.log`.

Some phones run SELinux in Enforcing mode and may block a root shell service
started by init. If `verify-device.sh` reports the service missing or
restarting, collect `adb shell dmesg | grep avc` and test with your device
tree or report it in an issue. Do not disable SELinux on a daily phone.

## Option C: no flashing, user-space mode (Termux)

If the bootloader is locked, the phone is 32-bit, or you do not want to change
the system partition, use the phone-only guide: [PHONE-ONLY.md](PHONE-ONLY.md).
In short: install Termux and the Termux:Boot app, copy this repo to the phone,
run `bash tools/device-check.sh`, then `bash install.sh` (or `bash setup.sh`).
This runs in `$HOME` with no PC, no root and no flashing. The system image is
optional. The same guide covers backup, safe exit and recovery.

### VM apps (AndVM compatible)

VM apps do not flash your phone. Install them only from official sources.

- **AndVM** runs supported ARM64 Android 10–17 GSI images as a virtual machine
  on a phone. Overpulse OS system images are built for AndVM compatibility:
  import `overpulse-os-2.6-a18-arm64-system.img.xz` directly (do not unzip it
  for AndVM). AndVM does not need `vbmeta.img`, does not unlock the bootloader,
  and does not change your main Android system. See [ANDVM.md](ANDVM.md). AndVM
  needs an Android 11+ ARM64 host phone, plus a lot of RAM and free storage.
- **DroidDeck** is **not** an Android virtual machine and cannot boot Android
  system images. It runs a Linux desktop and Steam/Proton games on Android.
  GPU limits: Adreno 730 or newer for normal use; Mali, Xclipse and PowerVR
  are experimental; Adreno 710 is not supported.

### Optional apps and hardware acceleration

Do not let optional app bundles overwrite core OS checks. Any built-in or
optional utility should use local-first storage, queue sync changes when
Wi-Fi or internet returns (or use local Wi-Fi transfer such as LocalSend),
show clear offline/sync indicators, and keep local edits on conflict.

NPU-assisted upscaling or frame generation is **not a feature yet** in
Overpulse OS. It depends on the hardware, vendor driver and app, is not a GPU
replacement, and is not guaranteed. Long AI tasks can add heat and drain
battery; test each device. PC and Linux/Proton gaming relies on keeping
Vulkan, Mesa, Proton and shader pre-caching up to date. TPUs are primarily
cloud and edge AI hardware, not standard phone or desktop gaming chips.
Graphics tier profiles exist for older and newer phones, but real-hardware
testing is still needed.
