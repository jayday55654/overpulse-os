# Build Overpulse OS from AOSP source

This is the full source build path. It syncs the Android Open Source Project
(AOSP), adds the Overpulse OS product tree in `device/overpulse/arm64`, builds
a system image, and packs it with `tools/make-android-image.sh`.

It replaces staging files and copying them into a prebuilt image. You get a
system image compiled by the Android build system.

> **v2.6 fast GSI image:** the released v2.6 testing image is
> `overpulse-os-2.6-a18-arm64-system.img.xz`. It is patched onto the official
> Android 18 Beta ARM64 GMS GSI with `tools/patch-a18-gsi.sh` and packed with
> `tools/make-android-image.sh --no-inject --no-vbmeta --xz --xz-only`; no
> full AOSP sync is needed for that image. The protected AOSP files (product
> makefiles, `Android.bp`, manifests, `tools/build-aosp.sh`,
> `tools/device-check.sh`, and `docs/PHONE-ONLY.md`) stay intact for this
> native build path. Future native builds still merge the latest agent master,
> theme/schema fixer, and model downloader into the AOSP staging flow without
> overwriting `overpulse_unified.mk`.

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
> runs supported ARM64 Android 10–17 GSI images as a VM on a phone, and
> Overpulse OS is built for AndVM compatibility. Import the ARM64 `system.img`
> into AndVM; `vbmeta.img` is not needed there. See `docs/ANDVM.md`. DroidDeck
> is **not** an Android VM and cannot boot Android system images; it runs a
> Linux desktop and Steam/Proton games on Android with GPU limits (Adreno 730+
> normal; Mali, Xclipse, PowerVR experimental; Adreno 710 unsupported). Only
> Termux user-space mode and VM apps (including AndVM) leave the main Android
> system untouched. Android emulators cannot flash a real phone.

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
4. Runs `overpulse-holo-ui-upgrade.sh`, `overpulse-unified-master-upgrade.sh`,
   `overpulse-desktop-master.sh`, `overpulse-player-master.sh`,
   `overpulse-agent-settings-master.sh`, `overpulse-agent-master.sh`
   (including OverPulsePlayHub and `UpdateCache.kt`), and
   `overpulse-theme-schema-fixer.sh`, then merges the `overpulse_unified.mk`
   entries from the agent master and unified upgrade without overwriting each
   other to generate the `OverPulseHoloSuite`
   module in `packages/apps/OverPulseHoloSuite`, the `OverPulseDesktop` Gaming
   Edition module in `vendor/overpulse/packages/apps/OverPulseDesktop`, the
   `OverPulsePlayer` module in `packages/apps/OverPulsePlayer`, the
   `OverPulseAgentSettings` module in `packages/apps/OverPulseAgentSettings`,
   and the product includes `device/overpulse/common/overpulse_holo.mk`,
   `device/overpulse/common/overpulse_unified.mk`, and
   `device/overpulse/common/overpulse_desktop.mk`. The agent settings generator
   also writes SELinux policy for `persist.overpulse.*` under
   `device/overpulse/common/sepolicy/system_ext/private`, wires
   `SYSTEM_EXT_PRIVATE_SEPOLICY_DIRS` in `BoardConfig.mk`, and patches SystemUI
   with a loopback-only cleartext network config. The player generator adds
   `OverPulsePlayer` and the agent settings generator adds
   `OverPulseAgentSettings` to the active product makefile's
   `PRODUCT_PACKAGES`.
5. Runs `source build/envsetup.sh`, `lunch overpulse_arm64-trunk_staging-userdebug`
   and `m systemimage`.
6. Copies `out/target/product/overpulse_arm64/system.img` and packs it with
   `tools/make-android-image.sh --no-inject --zip` into `dist/aosp/`.

Outputs in `dist/aosp/`:

- `overpulse-os-2.6-a18-arm64-system.img` (sparse ext4; passes the AndVM compatibility check)
- `overpulse-os-2.6-a18-arm64-vbmeta.img` (AVB flags 3; not needed by AndVM)
- `overpulse-os-2.6-a18-arm64-fastboot-bundle.zip` (includes `system.img`, `ANDVM.md`, and the AndVM checker)
- `overpulse-os-2.6-a18-arm64-SHA256SUMS`

The target phone must be 64-bit ARM (`arm64-v8a`), Android 8.0 (API 26) or
newer, with at least 2 GB RAM and 1 GB free storage (4 GB RAM or more is
better).

Flash these with the steps in `docs/FLASHING.md`. Flashing from a host PC
(Windows, Mac or Linux) with `adb`/`fastboot` needs an unlocked bootloader and
erases all data. Back up your files first. Android emulators cannot flash a
real phone. Only Termux user-space mode and VM apps (including AndVM) leave
your main Android system untouched (no root, no unlock, no data wipe).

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
| `IMAGE_NAME` | `overpulse-os-2.6-a18-arm64` (build script default; override as needed) | Output file prefix |
| `OVERPULSE_MIN_DISK_GB` | `250` | Disk check threshold |
| `OVERPULSE_SKIP_DISK_CHECK` | `0` | Set `1` to skip the disk check |
| `OVERPULSE_SKIP_JAVA_CHECK` | `0` | Set `1` to skip the JDK 17 check |

`bash tools/build-aosp.sh --stage-only` copies the product tree and payload
into `$AOSP_DIR/device/overpulse/arm64`, generates the OverPulse Holo Suite,
unified master upgrade, Desktop Gaming Edition, Mobile Player, and Agent
Settings app under `$AOSP_DIR/packages/apps/OverPulseHoloSuite`,
`$AOSP_DIR/vendor/overpulse/packages/apps/OverPulseDesktop`,
`$AOSP_DIR/packages/apps/OverPulsePlayer`,
`$AOSP_DIR/packages/apps/OverPulseAgentSettings`, and
`$AOSP_DIR/device/overpulse/common`, and exits without syncing or building. Use
it to check the staged files on any Linux machine. When `$AOSP_DIR` has a
synced AOSP tree, staging also patches SystemUI for loopback cleartext and the
SELinux policy directory in `BoardConfig.mk`. The image installs
`/system/bin/overpulse-agent-save-key` to save or check
`persist.overpulse.nvidia_api_key` from `adb shell`. Pipe one key line with
`--stdin`; positional keys are rejected. Its `--self-test` mode uses fake
properties and does not touch the device. Shared property names, defaults, and
endpoints live in `config/overpulse/agent-settings.env`, installed at
`/system/etc/overpulse/agent-settings.env`. The image also installs
`/system/bin/overpulse-ultron-server`. It starts local Ultron `llama-server`
with `/data/local/ultron/model.gguf` on `127.0.0.1:8080`, `-fa on`,
`-ctk q8_0 -ctv q8_0`, `--spec-type ngram-mod:n_max=32,n_min=8`,
`--parallel 1`, and `-c 4096 -b 512 -ub 256`. Run
`overpulse-ultron-server --print` to print the command, or set
`OVERPULSE_ULTRON_MODEL`, `OVERPULSE_ULTRON_HOST`, `OVERPULSE_ULTRON_PORT`, and
`OVERPULSE_ULTRON_BIN` to override the defaults. The agent settings master
script stages this launcher with the save-key helper and shared constants.

## 4D Holographic UI, Diamond App Drawer and AI Companion Suite

The AOSP product includes the 4D Holographic UI, Diamond App Drawer and AI
Companion Suite from `OverPulse_OS_4D_Holographic_UI_Super_Script.pdf`.
`tools/build-aosp.sh` runs `overpulse-holo-ui-upgrade.sh` after staging the
product tree and after `repo sync`. You can also run the generator directly
against an AOSP tree:

```bash
AOSP_ROOT=~/aosp bash overpulse-holo-ui-upgrade.sh
```

It writes:

- `packages/apps/OverPulseHoloSuite/` with `Android.bp`, `AndroidManifest.xml`,
  `res/values/styles.xml`, and Kotlin sources for AGSL shaders
  (`HoloShaders.kt`), gyroscope parallax (`GyroParallaxController.kt`),
  notification listener (`HoloNotificationService.kt`), draggable orb
  (`DraggableAiCompanionOrb.kt`), diamond launcher
  (`OverPulseHoloLauncherActivity.kt`), and setup wizard
  (`AiCharacterSetupActivity.kt`).
- `device/overpulse/common/overpulse_holo.mk`, which adds
  `OverPulseHoloSuite` to `PRODUCT_PACKAGES`, installs its privileged
  permissions XML, and applies the SettingsProvider overlay that turns heads-up
  notifications off.
- `device/overpulse/common/permissions/privapp-permissions-overpulse-holo.xml`.
- `device/overpulse/common/overlay/frameworks/base/packages/SettingsProvider/res/values/defaults.xml`.

`device/overpulse/arm64/overpulse_arm64.mk` inherits
`device/overpulse/common/overpulse_holo.mk`. If
`$AOSP_ROOT/overpulse-ai-gaming-master.sh` exists, the generator adds a small
idempotent hook that exports `OVERPULSE_HOLO_UI_ENABLED=1`.

The module targets Android 13 (API 33) or newer and uses Android 15/16/17-style
platform APIs. It needs a full AOSP build with the platform AndroidX Compose,
Activity, and Kotlin coroutines modules. `--stage-only` also runs the generator
so you can inspect the generated files without building.

The setup wizard uses `android.intent.category.SETUP_WIZARD` after the password
step and saves `overpulse_ai_name`, `overpulse_ai_style` (`CYBER`, `AURA`,
`NEURAL`, `CHRONO`), and `overpulse_ai_tint` in `Settings.Secure`. It also adds
its notification listener to `enabled_notification_listeners`, disables itself,
and launches the HOME intent. The manifest and privileged-permission list
include `android.permission.BLUR_WINDOWS` for the launcher's background blur.
The launcher saves its wallpaper-backed diamond drawer and AI orb; the
notification listener shows up to four alerts in a holographic cascade and
dismisses them on tap.

`bash tools/test-holo-suite.sh` runs the generator in a temporary directory and
checks the generated files, XML, manifest entries, shader names, setup-wizard
keys, idempotency, and master-script hook. CI does not have a full AOSP tree or
Android SDK, so the generated Kotlin is not compiled in GitHub Actions. Run the
full AOSP build and test the module on a real device before calling this feature
verified on hardware.

## Unified master upgrade

`overpulse-unified-master-upgrade.sh` runs the Holo Suite generator and adds
the unified layer:

- Universal hardware auto-probe in
  `device/overpulse/common/bin/overpulse-ai-autoprobe` (POSIX `sh`, started by
  `device/overpulse/common/init/init.overpulse.holo.rc` as
  `/system/bin/sh /system_ext/bin/overpulse-ai-autoprobe`). It chooses
  `FLAGSHIP-GPU-TURBO`, `MIDRANGE-CPU-OPTIMIZED`, `SAFE-STOCK-DEFAULT`, or
  `NO-BINARY-DEFAULT`, writes `llama-fast-flags.env` and `hw-tier.json`, and
  starts the Hub UI only if it is not already running (PID guard, no kill).
- `UltronOrbBridge.kt`: the companion orb probes local Ultron at
  `http://127.0.0.1:8081/v1` and pauses while the workload lock
  (`active_workload`) exists. The manifest gets `INTERNET` permission and a
  localhost-only cleartext policy.
- `PcCompatBridge.kt`: the GAMING section of the diamond launcher shows FEX,
  Box64, Proton, and DInput status from `/system/etc/overpulse/pc-compat.json`
  and shows the workload lock state.
- Free cloud AI failover chain: a user-space run merges `command`, `groq_fast`,
  `gemini_flash`, and `openrouter_free` (with working API base URLs and
  non-destructive per-field defaults) into `~/.local/share/aicore/slots.json`,
  writes an optional API key template to
  `~/.config/overpulse/cloud-keys.env` (mode 600), and installs
  `overpulse-ai-route`. The router reads `failover_chain`, tries Local Ultron,
  Groq, Gemini, and OpenRouter Free in order, skips slots without a key, pauses
  when the workload lock exists, never prints key values, and never sends cloud
  API keys to a local or loopback endpoint. Re-running the generator always
  regenerates `overpulse-ai-route` so stale user copies get security fixes,
  and backs up a differing user copy under
  `~/.local/state/aicore/upgrade-backups/`.
  `OVERPULSE_SKIP_USER_SPACE=1` skips all user-space files, so build outputs
  never include API keys.
- `overpulse-pc-compat` and `overpulse-ai-route`: the workload-lock
  `status`/`launch` CLI and the AI router are installed in
  `device/overpulse/common/bin/` (copied from the existing user CLI when
  present) and into `system_ext/bin`.
- `overpulse-gaming-hud`: the dual Android + PC Gaming AI HUD CLI is installed
  in `device/overpulse/common/bin/`, with default config
  `/system/etc/overpulse/gaming-hud.json` and overlay fragment
  `/system/etc/overpulse/ui/gaming-hud-overlay.html`; its AI Boost tab has an
  Ask Ultron input that calls `/api/ultron/ask` and shows plain-text answers.
  A user-space run also seeds `~/.config/overpulse/gaming-hud.json` and stages
  the bundle.
- `overpulse-play-certify`: audits Google Play readiness and rejects private
  key files inside the source tree, including nested `build`/`dist` output and
  `.pem`, `.key`, and `.env` files. Release keys stay in
  `~/.config/overpulse/release-keys` (mode 700), and the default scan root
  excludes that folder and the managed config folder (so `cloud-keys.env` is
  not flagged); the JSON report lists every excluded path. `*.jks`,
  `*.keystore`, and related files are ignored by git.
- `device/overpulse/common/overpulse_unified.mk`: installs the auto-probe,
  AI router, pc-compat CLI, init rc, configs, and Play cert CLI into the image.
- User-space staging copies CLI wrappers, JSON configs, HTML fragments, and AI
  slots into `~/overpulse-os-stage/system/`. Slots go to both
  `system/etc/overpulse/aicore/slots.json` and the Hub UI fallback path
  `system/etc/overpulse/ai-slots.json`; `cloud-keys.env` is never staged.

`tools/build-aosp.sh` runs the unified generator with
`OVERPULSE_SKIP_USER_SPACE=1` so staging does not write to the build machine's
`$HOME`. `bash tools/test-unified-master.sh` checks the generated files and
runs the auto-probe in simulated flagship, mid-range, and no-binary tiers, plus
the Play certification audit, nested key-leak detection, default-root private
key folder exclusion, and local-endpoint key safety. The generated Kotlin has
not been compiled here; run a full AOSP build and test on a real device.

## Desktop Gaming Edition (OverPulseDesktop)

`overpulse-desktop-master.sh` implements the v2.5
`2overpulse-desktop-gaming-os-master.pdf` master AOSP script. Run it directly
against an AOSP tree:

```bash
AOSP_ROOT=~/aosp bash overpulse-desktop-master.sh apply
```

It writes:

- `vendor/overpulse/packages/apps/OverPulseDesktop/Android.bp`: privileged
  `OverPulseDesktop` app with Java sources, `platform_apis: true`,
  `certificate: "platform"`, `system_ext_specific: true`, and optimization
  disabled.
- `vendor/overpulse/packages/apps/OverPulseDesktop/AndroidManifest.xml`:
  `com.overpulse.desktop` with HOME/DEFAULT/LAUNCHER categories, a
  `.ui.OverPulseDesktopActivity` compatibility alias, and a localhost-only
  cleartext network policy.
- `vendor/overpulse/packages/apps/OverPulseDesktop/src/com/overpulse/desktop/OverPulseDesktopActivity.java`:
  the specified fields and methods (`mGamingHudEnabled`, `mUltronActive`,
  `mDisplayRefreshRateHz`, `mActiveWorkspaceTheme`, immersive `onCreate`,
  `initPcCompatBridge`, `initUltronAiDaemon`, `toggleWorkspaceMode`,
  `launchFreeformApp`) plus the WebView shell bridge. `initPcCompatBridge` sets
  `overpulse.pc.fex_arm64ec`, `overpulse.pc.dxvk_async`, and
  `overpulse.gpu.adreno_vulkan_bridge`; `initUltronAiDaemon` uses the specified
  `127.0.0.1:8080` endpoint and records the repo's `127.0.0.1:8081` fallback.
- `vendor/overpulse/packages/apps/OverPulseDesktop/res/` and
  `assets/desktop-shell.html`: the standalone replica of the top telemetry
  bar, left quick-launch rail, Cyberpunk Tokyo / RGB Galaxy workspaces with
  live GPU / 120 FPS telemetry, RGB Galaxy crystal app drawer (search, All /
  Desktop / Gaming / Linux / VM / Media / System tabs, 12 diamond tiles),
  Tactical Controls sliders and toggles, Notifications & Schedule, ULTRON
  panel, and floating dock. The shell is local-only and uses the
  `OverPulseBridge` JavaScript interface when it runs inside the AOSP app.
- `device/overpulse/common/overpulse_desktop.mk`: adds `OverPulseDesktop` to
  `PRODUCT_PACKAGES`, and appends the inherit-product line to
  `device/overpulse/arm64/overpulse_arm64.mk` once (backing up the makefile to
  `.bak` first) if it is not already present.

`tools/build-aosp.sh` runs the script in both staging passes. The Hub UI
Desktop Mode shell and `/api/desktop` expose the same controls and workspace
themes for user-space and prebuilt-image use. `bash tools/test-desktop-master.sh`
checks the generated module, XML, shell surfaces, local-only safety, product
wiring, backups, and idempotency. CI does not compile the generated Java; run a
full AOSP build and test the app on a real device before calling it verified on
hardware.

## OverPulse Mobile Player (OverPulsePlayer)

`overpulse-player-master.sh` generates the privileged
`com.overpulse.player` system video player and media engine. Run it directly
against an AOSP tree:

```bash
AOSP_ROOT=~/aosp bash overpulse-player-master.sh apply
```

Modes:

- Default / `apply`: write the module, wire the product makefile, and validate.
- `--patch-only`: write the module and wire the product makefile, then validate.
- `--ci-validate`: read-only validation of an existing generated module.
- `--help`: print usage and exit `0`.

It writes into `packages/apps/OverPulsePlayer/`:

- `Android.bp`: privileged `android_app` named `OverPulsePlayer` with
  `platform_apis: true`, `certificate: "platform"`, Compose Material 3,
  Media3 (`media3-exoplayer`, `media3-ui-compose`, `media3-session`,
  `media3-datasource`), and DataStore static libraries. The Media3 FFmpeg
  decoder library (`androidx.media3_media3-decoder-ffmpeg`) is added only when
  `OVERPULSE_PLAYER_FFMPEG=1` or the module exists in the tree; otherwise the
  build uses platform codecs with a software fallback note.
- `AndroidManifest.xml`: `READ_MEDIA_VIDEO`,
  `FOREGROUND_SERVICE_MEDIA_PLAYBACK`, `supportsPictureInPicture`,
  `resizeableActivity`, `configChanges` for orientation and screen size,
  launcher activity, high-priority `ACTION_VIEW` filters for `video/*` and
  `mp4`, `mkv`, `webm`, `mov`, `avi`, `ts`, `m3u8`, `mpd` over `file`,
  `content`, `http`, and `https`, plus the PiP `MediaActionReceiver`.
- `src/com/overpulse/player/`: `MainActivity.kt` (immersive cutout window,
  `ACTION_VIEW` router, `onUserLeaveHint` PiP with RemoteAction controls,
  release in `onStop`/`onDestroy` unless in PiP), `OverPulsePlayerEngine.kt`
  (SoC probe for Snapdragon/Adreno, MediaTek/Mali, Google Tensor, and Samsung
  Exynos; hardware MediaCodec with FFmpeg extension fallback; display refresh
  matching for 24/30/60/120 fps; `MediaSession`; audio focus; DataStore resume
  positions; `com.overpulse.action.MEDIA_METADATA_UPDATE` broadcast; Night
  Mode compression; external subtitles), `MobileGestureLayer.kt` (single tap
  HUD, 35% double-tap zones +/-10s, long-press 2.0x boost, left brightness,
  right volume, horizontal scrub preview, pinch/pan FIT/FILL/FREE zoom),
  `HolographicHud.kt` (obsidian glass `#0A0E17` 68% alpha, cyan `#00F0FF` to
  violet `#9D4EDD` accents, crystal scrub bar, track/subtitle/speed sheet,
  touch lock, orientation cycle), `MobileLibraryScreen.kt` (MediaStore video
  browser with folders, screen recordings, game clips, Continue Watching,
  thumbnails, and 4K/HDR/60FPS/codec badges), and `Theme.kt` (AMOLED black
  holographic Material 3 theme).
- `res/values/` and `res/drawable/`: strings, colors, theme, and launcher icon.

Product wiring appends `PRODUCT_PACKAGES += OverPulsePlayer` to the active
OverPulse OS product makefile (`device/*/*/overpulse*.mk` with `PRODUCT_NAME`,
else `vendor/overpulse/config/common.mk`) once, after a `.bak` backup. If no
active product makefile exists, it writes
`device/overpulse/common/overpulse_player.mk`.

Validation checks required files, XML with `xmllint` when available (otherwise
Python's XML parser), `Android.bp` structure and dependencies, manifest
permissions/PiP/VIEW filters, Kotlin package and bracket balance, banned
`TODO`/`FIXME`/stub markers, required feature symbols, and product wiring.

`tools/build-aosp.sh` runs the generator in both staging passes.
`bash tools/test-player-master.sh` covers generation, manifest/resources,
feature markers, product wiring, backups, idempotency, `--patch-only`,
`--ci-validate`, `xmllint` use, FFmpeg detection, fallback makefile, and
broken XML/stub rejection. CI does not compile the generated Kotlin; run a full
AOSP build and test the player on a real device before calling it verified on
hardware.

## GitHub Actions

The workflows live at the **repository root** `.github/workflows/` (GitHub
ignores workflow files under `overpulse-src/.github/`).

`.github/workflows/build-aosp.yml` is a manual (`workflow_dispatch`) workflow
for a **self-hosted runner** with labels `self-hosted`, `linux`, `x64`, `aosp`.
GitHub-hosted runners do not have the disk or time for AOSP. It sets
`defaults.run.working-directory: overpulse-src`, `IMAGE_NAME:
overpulse-os-2.6-a18-arm64`, runs `bash tools/build-aosp.sh` with
`OVERPULSE_SKIP_PACK=1`, then repacks the built `system.img` with `bash
tools/make-android-image.sh --no-inject --no-vbmeta --xz --out-dir
"$GITHUB_WORKSPACE/overpulse-src/dist/aosp" --name "$IMAGE_NAME"` and uploads
the image set from `overpulse-src/dist/aosp/`.

`.github/workflows/ci.yml` is the lightweight GitHub-hosted workflow for push,
pull request, and manual runs. It checks shell/Python syntax, `SHA256SUMS`,
byte-for-byte first-boot canonical drift, product/schema/setup/Hub sync,
`tools/build-aosp.sh --stage-only`, and the host unit tests (including the
Android 18/AndVM boot verifier with mock adb).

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

`selftest.yml` checks script syntax, product tree file paths, the Holo Suite
generator, and the image builder on tiny ext4 images. Those checks prove the
files are in the right place and the image format is valid. They cannot prove
that a specific phone boots the image: bootloader policies, AVB, SELinux rules,
vendor libraries, the kernel and the phone's Android version all matter. In
particular, the generated Holo Suite Kotlin is not compiled by the hosted CI;
validate it with a full AOSP build and a real-device test. Real test steps and
a report template are in `docs/TESTING.md`. Run `tools/device-check.sh` on the
phone before a flash (or add `--adb` to run it from a PC) and run
`tools/verify-device.sh` after the first boot. Both run on the phone without
root or a PC by default. For an Android 18 Beta / AndVM test image, run
`bash tools/verify-android18-boot.sh --adb` to check the single working HOME
launcher, crash logcat, WebView provider, SELinux denials, model downloader
`--check`, and two normal reboots, then read its pass/fail report.
