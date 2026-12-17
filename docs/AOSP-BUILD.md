# Build Overpulse OS from AOSP source

This is the full source build path. It syncs the Android Open Source Project
(AOSP), adds the Overpulse OS product tree in `device/overpulse/arm64`, builds
a system image, and packs it with `tools/make-android-image.sh`.

It replaces staging files and copying them into a prebuilt image. You get a
system image compiled by the Android build system.

> **What this build is and is not.** The `overpulse_arm64` product is a
> GSI-style, system-as-root ARM64 image: it contains Android plus Overpulse
> OS, but no kernel, boot image or vendor files. On a Project Treble phone the
> stock boot and vendor partitions stay in place (same as a GSI). For a full
> ROM with its own kernel and vendor images for one phone model, add a device
> tree and vendor blobs for that phone and build a full image (see the end of
> this file). AOSP 14 is the default and the tested target for this product
> tree in the repository, but a full build has not been run on GitHub-hosted
> CI (too big). Run it on a real build machine or a self-hosted runner, then
> test on real phones with `docs/TESTING.md`.

> **Phone-only users:** you cannot build AOSP on a phone. Use Termux
> user-space mode (`docs/PHONE-ONLY.md`). VM apps do not change this: AndVM
> runs supported Android GSI images as a VM on a phone (**not tested** with
> Overpulse OS), and DroidDeck is **not** an Android VM and cannot boot Android
> system images; it runs a Linux desktop and Steam/Proton games on Android
> with GPU limits (Adreno 730+ normal; Mali, Xclipse, PowerVR experimental;
> Adreno 710 unsupported). Only Termux user-space mode and VM apps leave the
> main Android system untouched. Android emulators cannot flash a real phone.

## Requirements

- Linux x86_64 (Ubuntu 22.04 or 24.04 recommended).
- About 250 GB free disk space minimum, 400 GB recommended.
- 32 GB RAM recommended (16 GB works, but builds are slow).
- JDK 17 for AOSP 14 (`sudo apt-get install -y openjdk-17-jdk`).
- Packages: `git`, `repo`, `curl`, `python3`, `xz-utils`, `e2fsprogs`,
  `util-linux`, `zip`, `unzip`, plus the AOSP build packages:

```bash
sudo apt-get update
sudo apt-get install -y git-core gnupg flex bison build-essential zip curl \
  zlib1g-dev libc6-dev-i386 libncurses6 lib32ncurses-dev x11proto-core-dev \
  libx11-dev lib32z1-dev libgl1-mesa-dev libxml2-utils xsltproc unzip fontconfig \
  openjdk-17-jdk python3 xz-utils e2fsprogs util-linux
mkdir -p ~/bin
curl https://storage.googleapis.com/git-repo-downloads/repo > ~/bin/repo
chmod +x ~/bin/repo
export PATH="$HOME/bin:$PATH"
```

## Build

From this repo on the build machine:

```bash
bash tools/build-aosp.sh
```

What the script does:

1. Checks disk space and JDK 17 (for Android 14).
2. Runs `repo init -u https://android.googlesource.com/platform/manifest -b android-14.0.0_r1`
   in `$HOME/aosp` (first run) and `repo sync`.
3. Copies `device/overpulse/arm64` into the AOSP tree and stages the payload
   files into `device/overpulse/arm64/prebuilt/`.
4. Runs `source build/envsetup.sh`, `lunch overpulse_arm64-trunk_staging-userdebug`
   and `m systemimage`.
5. Copies `out/target/product/overpulse_arm64/system.img` and packs it with
   `tools/make-android-image.sh --no-inject --zip` into `dist/aosp/`.

Outputs in `dist/aosp/`:

- `overpulse-os-2.5-aosp-arm64-system.img` (sparse ext4)
- `overpulse-os-2.5-aosp-arm64-vbmeta.img` (AVB flags 3)
- `overpulse-os-2.5-aosp-arm64-fastboot-bundle.zip`
- `overpulse-os-2.5-aosp-arm64-SHA256SUMS`

The target phone must be 64-bit ARM (`arm64-v8a`), Android 8.0 (API 26) or
newer, with at least 2 GB RAM and 1 GB free storage (4 GB RAM or more is
better).

Flash these with the steps in `docs/FLASHING.md`. Flashing from a host PC
(Windows, Mac or Linux) with `adb`/`fastboot` needs an unlocked bootloader and
erases all data. Back up your files first. Android emulators cannot flash a
real phone. Only Termux user-space mode and VM apps leave your main Android
system untouched (no root, no unlock, no data wipe).

Optional hardware acceleration (NPU/APU/TPU) is **not a feature yet** in
Overpulse OS and is hardware and driver dependent. NPU-assisted upscaling or
frame generation is not a GPU replacement and is not guaranteed. Long AI
tasks can add heat and drain battery; test each device. PC and Linux/Proton
gaming relies on keeping Vulkan, Mesa, Proton and shader pre-caching up to
date. TPUs are primarily cloud and edge AI hardware, not standard phone or
desktop gaming chips. Graphics tier profiles exist for older and newer
phones, but real-hardware testing is still needed.

Optional app bundles must not overwrite core OS checks. Utilities should use
local-first storage with a sync queue when Wi-Fi or internet returns (or local
Wi-Fi transfer such as LocalSend), show clear offline/sync indicators, and
handle conflicts without losing local edits.

## Options and environment variables

| Variable | Default | Use |
| --- | --- | --- |
| `AOSP_DIR` | `$HOME/aosp` | Where the AOSP tree lives |
| `AOSP_TAG` | `android-14.0.0_r1` | AOSP manifest tag or branch |
| `AOSP_MANIFEST_URL` | AOSP `platform/manifest` | Mirror URL (for example a local mirror) |
| `PRODUCT` | `overpulse_arm64` | Product name |
| `AOSP_RELEASE` | `trunk_staging` | Release config in `lunch` |
| `AOSP_VARIANT` | `userdebug` | Build variant (`userdebug` or `user`) |
| `JOBS` | `nproc` | Parallel build jobs |
| `OUT_DIR` | `dist/aosp` | Final output folder |
| `IMAGE_NAME` | `overpulse-os-2.5-aosp-arm64` | Output file prefix |
| `OVERPULSE_MIN_DISK_GB` | `250` | Disk check threshold |
| `OVERPULSE_SKIP_DISK_CHECK` | `0` | Set `1` to skip the disk check |
| `OVERPULSE_SKIP_JAVA_CHECK` | `0` | Set `1` to skip the JDK 17 check |

`bash tools/build-aosp.sh --stage-only` copies the product tree and payload
into `$AOSP_DIR/device/overpulse/arm64` without syncing or building. Use it to
check the staged files on any Linux machine.

## GitHub Actions

`.github/workflows/build-aosp.yml` is a manual (`workflow_dispatch`) workflow
for a **self-hosted runner** with labels `self-hosted`, `linux`, `x64`, `aosp`.
GitHub-hosted runners do not have the disk or time for AOSP. The workflow runs
`bash tools/build-aosp.sh` and uploads the image set from `dist/aosp/`.

Typical self-hosted runner setup: one Ubuntu machine with 32 GB RAM and 400 GB
SSD. Register the runner with the labels above, then start the workflow from
the Actions tab. The tree is cached in `$HOME/aosp` between runs.

## Adding a specific phone (full ROM with kernel and vendor)

The generic product boots as a GSI on Treble phones. A full device ROM needs
phone-specific code that AOSP does not ship:

1. Add a device tree for the phone, for example
   `device/<vendor>/<codename>` with `BoardConfig.mk`, `device.mk` and
   `AndroidProducts.mk`.
2. Add the kernel sources or a prebuilt kernel and the vendor blobs for that
   phone. Vendor blobs usually come from the phone's stock firmware (extract
   them with the tools from your device community). Respect their licences.
3. Make your product inherit the same Overpulse payload lines from
   `device/overpulse/arm64/overpulse_arm64.mk` (the `PRODUCT_COPY_FILES` block
   and `device/overpulse/arm64/overpulse.rc`).
4. Build the full images with `m` (or `m systemimage vendorimage bootimage`
   for your target) instead of only `systemimage`.
5. Pack `system.img` with `tools/make-android-image.sh --no-inject` and flash
   boot, vendor, dtbo and the other images with your device's fastboot steps.

Only do this for a phone you can restore. Vendor blobs and kernel features
determine which old and new phones boot; test both with `docs/TESTING.md`.

## Why the image still needs real phone tests

`selftest.yml` checks script syntax, product tree file paths and the image
builder on tiny ext4 images. Those checks prove the files are in the right
place and the image format is valid. They cannot prove that a specific phone
boots the image: bootloader policies, AVB, SELinux rules, vendor libraries,
the kernel and the phone's Android version all matter. Real test steps and a
report template are in `docs/TESTING.md`. Run `tools/device-check.sh` on the
phone before a flash (or add `--adb` to run it from a PC) and run
`tools/verify-device.sh` after the first boot. Both run on the phone without
root or a PC by default.
