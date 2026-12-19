# Run Overpulse OS in the AndVM app

AndVM ([andvm.cn/en](https://andvm.cn/en)) is an Android GSI virtual machine
app. It runs a second Android system on an ARM64 phone without flashing,
rooting, or unlocking the bootloader. It supports Android 10 to 17 GSI images
with standard Android semantics, including AOSP, LineageOS, and PixelOS.

Overpulse OS keeps standard Android GSI structure, so its ARM64 system image
runs inside AndVM as a virtual machine. This is a VM path. It does not replace
a real-phone flashing test.

## What AndVM needs

- An ARM64 phone with Android 11 or newer for the host AndVM app.
- Free RAM and storage for the VM (at least 4 GB RAM and 8 GB free storage
  are good practical targets).
- An ARM64 Android 10 to 17 GSI system image (`system.img`), or a ROM zip that
  contains one. AndVM imports the `system` partition; it does not need
  `vbmeta.img`.
- No custom kernel, boot image, vendor image, or extra partition. Overpulse OS
  builds a GSI-style, system-as-root ARM64 image with its files inside
  `system.img`.

The full AOSP flashable image is not publicly released yet. Testing images and
release bundles are on the private GitHub releases page.

## Image check

`tools/make-android-image.sh` runs the AndVM compatibility check on every image
it builds. You can also check an image directly:

```bash
bash tools/check-andvm-image.sh overpulse-os-2.5-arm64-system.img
```

The check passes only when the image is:

- an ext4 Android system image,
- `arm64-v8a`,
- Android 10 to 17 (API level 29 to 37),
- and contains the Overpulse init rc and boot hook.

Raw ext4, Android sparse ext4, and `.img.xz` inputs are supported. Sparse
input needs `simg2img`. You can run the checker self-test with:

```bash
bash tools/test-andvm-image.sh
```

For a non-Android-10-17 test image that is not meant for AndVM, use
`--skip-andvm-check` with `tools/make-android-image.sh`. Do not use that flag
for release images.

## Import Overpulse OS into AndVM

1. Get the ARM64 system image:
   - from the private GitHub release: `overpulse-os-2.5-arm64-system.img` or
     `overpulse-os-2.5-arm64-system.img.xz`; or
   - from the build output: `overpulse-os-2.5-arm64-system.img`; or
   - from `overpulse-os-2.5-arm64-fastboot-bundle.zip`: extract `system.img`.
2. If the file ends in `.img.xz`, unpack it first:

   ```bash
   xz -d overpulse-os-2.5-arm64-system.img.xz
   ```

3. Open AndVM and choose **Import ROM** (or **Add VM** -> **Import**).
4. Select `system.img` (or the zip that contains it), select the `system`
   partition, and start the import. Do not select `vbmeta.img`; AndVM does not
   need it.
5. Start the VM. The host Android system stays untouched.

## Limits

- AndVM needs an ARM64 host and a lot of RAM and free storage. Performance
  depends on the phone and the AndVM version.
- Overpulse hardware tuning, GPU tiers, and boot scripts see the virtual
  hardware from AndVM, not the host vendor partitions. Some vendor-only
  features can be limited.
- A VM result is a compatibility test, not a real-phone flash test. Use
  `docs/TESTING.md` to record both results.
- Do not install unknown APKs. Install AndVM only from its official source.

## Record the test

When you test an image in AndVM, record:

- AndVM version, host phone model, and host Android version;
- image name, build date, commit, and SHA-256;
- import result, boot result, Hub UI and worker result;
- any display, network, storage, or app crash with a log snippet.

Use the report template in [TESTING.md](TESTING.md).
