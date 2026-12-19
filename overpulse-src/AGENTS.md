# OverPulse OS project rules

## AndVM compatibility (always required)

AndVM (https://andvm.cn/en) is an Android GSI virtual machine app. OverPulse OS
must stay compatible with AndVM in every change.

- Keep system images as standard ARM64 (`arm64-v8a`) Android GSI `system.img`
  files for Android 10 to 17 (API 29 to 37), with an ext4 filesystem.
- Do not add a dependency on a custom kernel, boot image, vendor image, or
  non-standard partition. AndVM imports only the standard Android system image.
- AndVM does not use `vbmeta.img`. Do not make the AndVM import path require it.
- Keep the OverPulse init rc and boot hook inside the system image. Do not move
  them to a host or VM-only path.
- Keep `tools/check-andvm-image.sh` and `tools/test-andvm-image.sh` passing.
  `tools/make-android-image.sh` runs the compatibility checker automatically.
- Keep `docs/ANDVM.md` and the AndVM notes in `README.md`, `docs/FLASHING.md`,
  `docs/AOSP-BUILD.md`, `docs/PHONE-ONLY.md`, and `docs/TESTING.md` in sync.
- Do not describe AndVM as unsupported or untested. Say that images are built
  for AndVM compatibility and that real-phone validation is separate.
- If a change can break AndVM compatibility, stop and ask the user first.
