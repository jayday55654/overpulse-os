# OverPulse OS v2.6 - Android 18 Beta ARM64 GSI Beta Full OS

This release contains the OverPulse OS v2.6 fast-GSI system image for AndVM,
plus refreshed source, website, project, and build archives.

## Beta Full OS (AndVM Import VM)

- **Image:** [overpulse-os-2.6-a18-arm64-system.img.xz](https://github.com/jayday55654/overpulse-os/releases/download/v2.6/overpulse-os-2.6-a18-arm64-system.img.xz)
- **SHA-256:** [overpulse-os-2.6-a18-arm64-system.img.xz.sha256](https://github.com/jayday55654/overpulse-os/releases/download/v2.6/overpulse-os-2.6-a18-arm64-system.img.xz.sha256)
- **Checksum manifest:** [overpulse-os-2.6-a18-arm64-SHA256SUMS](https://github.com/jayday55654/overpulse-os/releases/download/v2.6/overpulse-os-2.6-a18-arm64-SHA256SUMS)
- **Size:** 1,781,457,348 bytes (1698.9 MiB)
- **SHA-256:** `277c4f14a85f02f8c941dc711355fe5d2d02cc70e5cf4e68d00a373346ce38d6`
- **Base:** official Android 18 Beta ARM64 GMS GSI `gsi_gms_arm64-exp-DP21.261204.009-17239458-d83220d6.zip`
  (verified SHA-256 `d83220d60bed1d50fe55edabc26a128b8d7811faced8b8aa35f9db20f2ba4c22`; reports API level 37, accepted by the AndVM checker).
- **Format:** Android sparse ext4 system image, XZ-compressed (`3a ff 26 ed` sparse magic; e2fsck clean; `xz -t` passes).
- **Import:** select `overpulse-os-2.6-a18-arm64-system.img.xz` directly on the AndVM Select File screen (IMG.XZ is accepted; do not unzip it for AndVM), select only the `system` partition, and do not add `vbmeta` (AndVM does not need it). See [OverPulse-OS-Beta-Full-OS-IMPORT.txt](https://github.com/jayday55654/overpulse-os/releases/download/v2.6/OverPulse-OS-Beta-Full-OS-IMPORT.txt).

## What is in the v2.6 image

- **Layer 1:** latest agent master (PlayHub with UpdateCache, AI/Ultron routing with slots/endpoints, failover chain, loopback 8080 to 8081 fallback, NO_PROXY loopback bypass, workload deferral), theme/schema fixer configs (`hub-manifest.json`, `dex-parity.json`, `control-center.json`, `audio-eq.json`), and Agent Settings shared constants with `overpulse-agent-save-key` and `overpulse-ultron-server`.
- **Layer 2:** executable `overpulse-fetch-models.sh` and non-secret `models-manifest.json`; downloads public GGUF models into user data only, with curl `-C -` resume, free-space check, active-workload deferral, SHA-256 verification, `--dry-run`, `--check`, and a 10-case self-test. No model weights are baked into the image.
- **Layer 3:** no API keys, `cloud-keys.env`, or `play-certification.json` in the repo, image, ZIPs, website, or checksums. Import keys after boot with Agent Settings or `printf '%s\n' "$NVIDIA_API_KEY" | overpulse-agent-save-key --stdin`.
- **Launcher and UI:** hardened launcher (try/catch Activity, WebView, JS bridge, and Ultron loopback with a visible fallback screen), exported MAIN/HOME, missing-WebView handling, Android 16-18 WindowInsets, default HOME set to `com.overpulse.launcher/.MainActivity` with stock Launcher3QuickStep kept as fallback. Hub UI uses interruptible physics springs on transform/opacity only for the 45-degree diamond drawer, app launches, tabs, and phone-hud/desktop-hub surfaces, with `prefers-reduced-motion`, sparing `will-change`, 120 Hz mode selection, and preserved `data-ui-mode` and DeX gating.
- **Runtime:** static ARM64 bash and curl, public CA bundle, and DNS fallback for the GSI, which has neither bash nor curl. Desktop Hub and PlayHub APKs are injected. OverPulse Launcher is injected with stock launcher kept.
- **Preserved AOSP files:** product makefiles, Android.bp/manifests, `tools/build-aosp.sh`, `tools/device-check.sh`, and `docs/PHONE-ONLY.md` are preserved for the full AOSP build path; `bash tools/check-aosp-product.sh` passes.

## Post-boot steps

1. Local model:
   `adb shell`, then `export OVERPULSE_MODEL_DIR=/data/local/tmp/overpulse-models`, then
   `overpulse-fetch-models.sh --check`, `overpulse-fetch-models.sh --dry-run`,
   `overpulse-fetch-models.sh --model ultron-qwen2.5-0.5b`.
2. API key:
   `printf '%s\n' "$NVIDIA_API_KEY" | overpulse-agent-save-key --stdin`, then
   `overpulse-agent-save-key --status`.

## Repo, build, and drift fixes

- `overpulse-first-boot` no longer keeps embedded copies of `overpulse-set-home`, `overpulse-fetch-models.sh`, or config/helper scripts; it uses the canonical `bin/` files, and `tools/check-first-boot-drift.sh` fails on any byte difference.
- `tools/build-aosp.sh` stages the agent master (PlayHub + `UpdateCache.kt`) and theme/schema fixer, and merges `device/overpulse/common/overpulse_unified.mk` entries through `tools/merge-unified-mk.py` so neither generator overwrites the other. `--stage-only` and `check-aosp-product.sh` pass; protected AOSP files are unchanged.
- Root `.github/workflows/build-aosp.yml` targets `[self-hosted, linux, x64, aosp]` with `defaults.run.working-directory: overpulse-src`, `IMAGE_NAME: overpulse-os-2.6-a18-arm64`, and the final `make-android-image.sh --no-inject --no-vbmeta --xz` repack. `.github/workflows/ci.yml` runs hosted syntax, checksum, drift, staging, and unit checks on push/PR.
- `tools/verify-android18-boot.sh` verifies the single working HOME launcher, crash logcat, valid WebView provider, overpulse SELinux denials, `overpulse-fetch-models.sh --check`, and two normal reboots, then writes a pass/fail report. `tools/test-verify-android18-boot.sh` passes 27 mock-adb checks.
- The public PlayHub preview lives at https://jayday55654.github.io/overpulse-os-website-/playhub/ with four local-only tabs (Games, Online Streaming, Steam Install, GameHub), no API keys, and no live network calls.
- The v2.6 image was rebuilt so its in-image scripts match canonical `overpulse-src/bin/`, and all digests below were regenerated across the release, website, PDF, and ZIPs.
- Image patch and injection scripts now restore and verify the `u:object_r:system_file:s0` SELinux label on every injected file, directory, `build.prop`, and APK. Previously `debugfs` writes left these files unlabeled, which caused SELinux boot failures and `system_server` restart loops.
- `/system/etc/init/overpulse.rc` and generated `init.overpulse.rc` now keep every `setenv` inside its `service` block and set explicit `seclabel u:r:shell:s0`, matching `/system/bin/sh` (`shell_exec`) in the Android 18 GSI sepolicy. Android init no longer reports `Invalid keyword 'setenv'` or `Could not get process context` for `overpulse` and `overpulse-tier`. `tools/validate-init-rc.sh` checks all generated `.rc` files in the tests for top-level `setenv`, service `seclabel`, and policy domain validity. Appwidget service behavior is unchanged from stock Android 18 GSI (`config_enableAppWidgetService=false` in the untouched base); OverPulse does not disable it.

## Other downloads

- [OverPulse-OS-Source.zip](https://github.com/jayday55654/overpulse-os/releases/download/v2.6/OverPulse-OS-Source.zip) -> `OverPulse-OS-Source/`
- [OverPulse-OS-Website.zip](https://github.com/jayday55654/overpulse-os/releases/download/v2.6/OverPulse-OS-Website.zip) -> `OverPulse-OS-Website/`
- [OverPulse-OS-Project.zip](https://github.com/jayday55654/overpulse-os/releases/download/v2.6/OverPulse-OS-Project.zip) -> `OverPulse-OS/`
- [OverPulse-OS-Deploy-Prompt.zip](https://github.com/jayday55654/overpulse-os/releases/download/v2.6/OverPulse-OS-Deploy-Prompt.zip) -> `OverPulse-OS-Deploy-Prompt/`
- Public website: https://jayday55654.github.io/overpulse-os-website-/
- Public PlayHub preview: https://jayday55654.github.io/overpulse-os-website-/playhub/
- Public source and release: https://github.com/jayday55654/overpulse-os

## Checks and limits

- Passed on the build host: sparse image writer/checker, e2fsck, `xz -t`, SHA-256 manifests, AndVM checker, AOSP product check, `--stage-only`, first-boot canonical drift check, boot verifier mock-adb tests (27/27), `test-make-android-image.sh` (6/6), `test-validate-init-rc.sh` (10/10), `test-andvm-image.sh` (16/16), `test-settings-main.sh` (3/3), launcher/Desktop/PlayHub APK builds, fetch-models self-test (10/10), and agent master, agent settings, launcher, brand, desktop, holo suite, gaming HUD, player, and PlayHub unit tests.
- Not done on this host: booting the image in AndVM or on a phone, Android 18 on-device hardware validation, compiled SELinux policy and SystemUI bridge (need full AOSP build), standalone HoloSuite/Player/AgentSettings APK builds (OverPulse apps are AOSP Soong modules that need the AOSP AndroidX/Compose/Material/Media3 platform deps; no standalone Gradle project exists in this repo).
- Full AOSP flashable image builds are still pending. This release is a fast GSI patch image for Android 18 Beta for AndVM testing.
