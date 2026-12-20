# Changelog

## v2.6 - 2026-12-20
- Android 18 Beta ARM64 GSI "Beta Full OS" testing image for AndVM:
  `overpulse-os-2.6-a18-arm64-system.img.xz` (Android 18 Beta ARM64 GMS GSI,
  Android sparse ext4, XZ-compressed, `system` partition only, no `vbmeta`).
  Built with `tools/patch-a18-gsi.sh` and the pure-Python sparse writer
  `tools/img2simg.py`; published on the v2.6 GitHub release with SHA-256 files
  and `IMPORT-IN-ANDVM.txt`.
- Layer 1: latest agent master (PlayHub with UpdateCache, AI/Ultron routing
  with slots/endpoints and `groq -> gemini -> openrouter -> local` failover,
  loopback 8080 to 8081 fallback, `NO_PROXY` loopback bypass, workload
  deferral), theme/schema configs (`hub-manifest.json`, `dex-parity.json`,
  `control-center.json`, `audio-eq.json`), and Agent Settings constants with
  `overpulse-agent-save-key` and `overpulse-ultron-server`.
- Layer 2: first-boot local model downloader `bin/overpulse-fetch-models.sh`
  with non-secret `config/overpulse/models-manifest.json`. Downloads public
  GGUF models into user data only with `curl -C -` resume, free-space check,
  workload deferral, SHA-256 verification, `--dry-run`, read-only `--check`,
  `--list`, and a 10-case `--self-test`. No model weights are baked into the
  image. See `docs/FIRST-BOOT-MODELS.md`.
- Layer 3: no API keys, `cloud-keys.env`, or `play-certification.json` in the
  source, image, ZIPs, website, or checksums. Import keys after boot with
  `overpulse-agent-save-key --stdin` or Agent Settings.
- Launcher and UI: hardened OverPulse Launcher (try/catch Activity, WebView, JS
  bridge, and Ultron loopback with a visible fallback screen), exported
  MAIN/HOME, missing-WebView handling, Android 16-18 WindowInsets, and default
  HOME set by `bin/overpulse-set-home` with the stock launcher kept as
  fallback. Hub UI adds interruptible transform/opacity spring animations with
  `prefers-reduced-motion`, 120 Hz mode selection, and preserved `data-ui-mode`
  and Samsung DeX gating.
- Runtime: static ARM64 `bash` and `curl`, public CA bundle, and DNS fallback
  for the GSI (which has neither bash nor curl). Desktop Hub, PlayHub, and
  OverPulse Launcher APKs are injected; stock launcher stays installed.
- `tools/make-android-image.sh`: `--xz-only` streams a sparse `.img.xz`
  directly and rejects `--zip`; `--check` in the model downloader is read-only;
  `overpulse-set-home` only writes its done-lock after `set-home-activity`
  succeeds.
- Docs and website: updated `docs/ANDVM.md`, added
  `docs/FIRST-BOOT-MODELS.md`, refreshed `docs/OVERVIEW.md`,
  `docs/FLASHING.md` for the system-only v2.6 image, and the website release,
  download, and PDF overview pages for v2.6. Protected AOSP files are kept.
- Review pass: the v2.6 release image was rebuilt so its
  `overpulse-set-home` and `overpulse-fetch-models.sh` copies match the
  reviewed source; all checksums, docs, website, and archives were refreshed.
  The dead PlayHub preview link was removed and replaced with release links.
- Repo, build, and drift hardening: `overpulse-first-boot` now uses the
  canonical `bin/overpulse-set-home` and `bin/overpulse-fetch-models.sh` files
  instead of embedded copies, with `tools/check-first-boot-drift.sh` failing on
  any byte difference. `tools/build-aosp.sh` stages the agent master (PlayHub
  and `UpdateCache.kt`) plus the theme/schema fixer and merges
  `overpulse_unified.mk` entries via `tools/merge-unified-mk.py`; protected
  AOSP files are unchanged. Root `.github/workflows/build-aosp.yml` targets
  `[self-hosted, linux, x64, aosp]`, uses `working-directory: overpulse-src`,
  and repacks with `make-android-image.sh --no-inject --no-vbmeta --xz`;
  `.github/workflows/ci.yml` adds hosted syntax, checksum, drift, staging, and
  unit checks. Added `tools/verify-android18-boot.sh` and its mock-adb test
  (HOME launcher, crash logcat, WebView provider, SELinux denials, model check,
  two reboots, pass/fail report). Added the public `playhub/` preview page with
  no keys, and repacked the v2.6 image with refreshed digests across the
  release, website, PDFs, and ZIPs.

## Unreleased
- AI and Ultron audit merge: `overpulse-agent-master.sh` now runs the AI/Ultron
  audit checks inside its own `run_audit` (no duplicate script). It verifies
  that `cloud-keys.env` and `play-certification.json` stay 0600, are never
  staged, and are excluded from stage/release `SHA256SUMS`; checks the slots +
  top-level endpoint schema, cloud endpoint rules, and the
  `groq -> gemini -> openrouter` failover chain; verifies `127.0.0.1`/`localhost`
  bypass system proxies; and checks `active_workload` deferral on AI route,
  optimizer, desktop mode, and Filee convert. Slot merges now preserve the
  top-level `schema`/`endpoint`/`failover_chain` fields, normalize aliases
  (`base_url`/`url` and `api_key_env`), and stay atomic. `overpulse-desktop-mode`
  now writes separate `desktop-mode.state` and `phone-hud.state` files (with
  `phone_hud`/`ui_mode` in `status`), defers desktop and dock-connect requests
  on Samsung DeX targets (`OVERPULSE_DEX_TARGET=1` or Samsung
  `ro.product.manufacturer`) unless `--force` is passed, and accepts `--force`
  before or after the command. `overpulse-first-boot` seeds both state files
  without overwriting existing values, and `overpulse-pack-release` keeps
  secrets out of the stage `SHA256SUMS` and release archive. Hub UI and the
  standalone desktop shell gate Phone HUD and Desktop Hub surfaces with
  `data-ui-mode`. Expanded `tools/test-agent-master.sh` to 183 checks,
  `tools/test-desktop-master.sh` to 11 checks, and `tools/test-desktop-mode.sh`
  to 10 checks.
- OverPulse Mobile Player: added `overpulse-player-master.sh` with apply,
  `--patch-only`, `--ci-validate`, and `--help` modes. It generates the
  privileged `com.overpulse.player` module in `packages/apps/OverPulsePlayer`
  (`Android.bp`, manifest, resources, `Theme.kt`, `OverPulsePlayerEngine.kt`,
  `MobileGestureLayer.kt`, `HolographicHud.kt`, `MobileLibraryScreen.kt`,
  `MainActivity.kt`) with SoC probing, hardware MediaCodec plus optional
  Media3 FFmpeg extension, refresh-rate matching, metadata broadcast,
  holographic HUD, gestures, PiP, touch lock, track/subtitle/speed sheet, and
  MediaStore library. It wires `OverPulsePlayer` into the active product
  makefile once with a backup, falls back to
  `device/overpulse/common/overpulse_player.mk`, validates XML, `Android.bp`,
  Kotlin structure, manifest, and wiring, and is staged by
  `tools/build-aosp.sh`. Added `tools/test-player-master.sh` with 91 checks.
- Final unified master: added `overpulse-master-all.sh` with apply, `--check-only`,
  and `--help` modes. Apply runs the fixed `overpulse-agent-master.sh`, smoke
  tests the staged CLIs in an isolated temporary HOME, state, and workload-lock
  tree (so real user state and an active gaming lock are untouched), then runs
  a gate audit that checks required staged files, executable CLIs, 0600 secrets
  with no staged secrets or checksum leaks, quoted environment warnings, slot
  health, lock state, and local Ultron reachability. `--check-only` runs the
  syntax, checksum, and gate audit read-only and prints `GATE_PASS` only when
  every gate passes. Added `tools/test-master-all.sh` with 23 checks.
- Agent-ready master script: added `overpulse-agent-master.sh` with apply and
  `--check-only` modes. It creates mode-600 cloud key and Play certification
  files, removes secrets from the stage, merges and canonicalizes user and
  staged `slots.json` files (user fields win, aliases map, broken endpoints
  repair, custom fields stay), and stages DeX parity, Holo/Zorin theme files,
  and the Filee converter manifest. It writes `overpulse-desktop-mode`
  (dock connect/disconnect and workload deferral), `overpulse-ai-route`
  (local-only key safety and proxy bypass), `overpulse-ai-slot`,
  `overpulse-pc-compat`, `overpulse-convert`, `overpulse-ultron-audit`,
  `overpulse-optimize`, `overpulse-first-boot`, and `overpulse-pack-release`
  (NUL-safe filenames, secret exclusion, checksum verification). Optional Hub
  UI polish updates both `hub-ui/index.html` and its embedded copy in
  `overpulse-all-in.sh`; optional `AOSP_ROOT` wiring installs device tree
  tools/configs, writes `overpulse_unified.mk`, adds product inheritance, and
  calls `overpulse-desktop-master.sh` instead of writing a conflicting Kotlin
  scaffold. Added `tools/test-agent-master.sh` with 141 checks.
- Desktop Gaming Edition replica: the Hub UI Desktop Mode now matches the
  `2overpulse-desktop-gaming-os-master.pdf` v2.5 layout. The top telemetry bar
  shows `OVERPULSE DESKTOP`, the `Synthwave Mix` media ticker, `98% AC`,
  `NET ONLINE`, lock state, clock, and the ULTRON pill; the left quick-launch
  rail has Web, Files, PC Compat (FEX-Emu / Box64 / Proton / DInput), Gaming
  HUD, Terminal, and VM Containers. The central workspace switches between
  Cyberpunk Tokyo (live GPU / 120 FPS telemetry badge) and RGB Galaxy with a
  searchable crystal app drawer and All, Desktop, Gaming, Linux / VM, Media,
  and System tabs over 12 diamond tiles (Browser, Steam, Lutris, Terminal,
  VS Code, Blender, Files, Discord, Spotify, Sys Monitor, Wine/Proton,
  Settings). Tactical Controls adds Volume and Brightness sliders, Display
  Mode refresh-rate cycling, Dolby Audio profile, Local Ultron AI, and
  Clear/Balanced workload lock; alerts cover PC Compatibility, the
  Adreno/Vulkan Linux bridge, and calendar events; the dock adds Apps,
  Terminal, Store, and the red Power action; freeform Terminal, VM Containers,
  and Store windows use local-only content. `config/overpulse/desktop.json`
  and `/api/desktop` add validated `controls` and `wallpaper` fields (new
  default `cyberpunk-tokyo`, plus `rgb-galaxy`), terminal/vm/store windows,
  and six schedule rows. Added `overpulse-desktop-master.sh`, which generates
  the privileged `com.overpulse.desktop` AOSP module under
  `vendor/overpulse/packages/apps/OverPulseDesktop` with
  `OverPulseDesktopActivity.java`, manifest/resources, the standalone
  `assets/desktop-shell.html` replica, and
  `device/overpulse/common/overpulse_desktop.mk` plus product makefile
  inheritance; `tools/build-aosp.sh` stages it and `tools/test-desktop-master.sh`
  covers the generated files, XML, shell interactions, idempotency, and
  wiring. Update `tools/test-desktop-mode.sh` for the new config, API fields,
  and replica surfaces.
- Gaming HUD: added a small Ask Ultron input to the AI Boost tab. It sends the
  question to `POST /api/ultron/ask` and shows the answer as plain text with
  `textContent`.
- Review fixes: the `overpulse-ai-route` CLIs generated by
  `overpulse-unified-master-upgrade.sh` and `overpulse-ultimate-unified.sh`
  never send cloud API keys to a local or loopback endpoint. The generated
  `overpulse-play-certify` now scans nested `build`/`dist` trees and `.pem`,
  `.key`, and `.env` files, and its default scan root excludes the private
  key folder. `tools/test-unified-master.sh` covers the router and Play
  certification fixes; new `tools/test-ultimate-unified.sh` covers the
  ultimate router and staging.
- Review fixes (full line-by-line audit): `overpulse-ultron-ask` now builds
  correct OpenAI-compatible and native Gemini URLs, loads keys from
  `OVERPULSE_CLOUD_KEYS`, `OVERPULSE_CFG_DIR`, or `cloud-keys.env`, sends key
  headers only to remote endpoints, and bypasses proxies for local endpoints.
  The unified master upgrade always regenerates `overpulse-ai-route` (backing
  up a differing user copy under `~/.local/state/aicore/upgrade-backups/`),
  and its default Play certification scan excludes the managed config folder
  as well as the private key folder; `excluded` reports every excluded path.
  Bring-up and all-in-one staging recover from corrupt `pc_compat.json`, back
  up replaced user tools, validate versions, pack Linux images whose names
  contain spaces, and honor `OVERPULSE_CFG_DIR`/`OVERPULSE_STATE_DIR`
  overrides. The ultimate script honors `OVERPULSE_CFG_DIR` (including quoted
  and `export` keys), backs up replaced tools, bypasses proxies for local
  requests, and wires the AOSP device tree (`device/overpulse/common/bin`,
  `config`, `overpulse_unified.mk`, and product makefile inheritance). Hub UI
  server JSON writes use unique temp files with preserved modes; local Hub,
  Ultron, and background AI requests bypass system proxies; the Gaming HUD Ask
  Ultron form blocks duplicate submits and aborts after 30 seconds; user-space
  JSON helpers use per-process temp names; `bin/overpulse-hub-ui`, and the
  launcher APK scripts are executable. Tests cover these paths.
- Ultimate unified script: added `overpulse-ultimate-unified.sh`. It tightens
  permissions on cloud key and Play certification files, merges `slots.json`
  with stage defaults and user edits taking priority, stages desktop presets
  and the Linux rootfs slot, and stages the `overpulse-ai-slot`,
  `overpulse-ai-route`, `overpulse-desktop-mode`, audit, lock-aware optimizer,
  first-boot seeder, PC compat fallback, and release packer. First-boot and
  the mode switcher honor stage and system overrides, user edits are kept,
  and optional AOSP wiring writes `overpulse_unified.mk`, `system_ext/bin`
  copies, and an existing `OverPulseDesktop` app's `Android.bp`.
- OS-only bring-up: added `overpulse-os-bringup.sh`. It stages the desktop theme
  pack (`desktop-theme.json`, `zorin-layout.json`, `desktop-shell.html`), a
  Linux rootfs slot, the `overpulse-desktop-mode` switcher, audit, lock-aware
  optimizer, release packer, and first-boot seeder; seeds user configs and
  tools from `/system` or the stage tree without overwriting existing files;
  merges `pc_compat.json` with a `pc-compat.json` alias; and writes an
  optional AOSP `OverPulseDesktop` scaffold (manifest, `Android.bp`, WebView
  activity, strings) when `AOSP_ROOT` is set. Added `tools/test-os-bringup.sh`
  and wired it into CI; it covers staging, first-boot seeding, workload-lock
  deferral, release packing, and the AOSP scaffold files.
- Gaming HUD: added `game_mode` with `fast`, `medium`, and `save` modes. Each
  mode sets its thermal profile (`fast` = OverPulse Max, `medium` = Balanced,
  `save` = Battery), and setting a thermal profile updates the mode. Added a
  Game Mode selector to the HUD overlay Performance tab and the Desktop Gaming
  window, plus CLI (`overpulse-gaming-hud set game_mode <mode>`) and Hub API
  support. The CLI `status` line now includes `game_mode=<mode>`.
- Desktop Mode stager: added `overpulse-all-in-one-stager.sh`. It stages the
  desktop theme pack (`desktop-theme.json`, `zorin-layout.json`,
  `desktop-shell.html`), a Linux rootfs slot, the `overpulse-desktop-mode`
  switcher, audit, lock-aware optimizer, release packer, and first-boot
  seeder; merges `pc_compat.json` with a `pc-compat.json` alias; and writes an
  optional AOSP `OverPulseDesktop` app scaffold when `AOSP_ROOT` is set.
- Desktop Mode: added the dual-tone holographic clay desktop shell to the Hub UI
  with a `desktop` display mode and `Desktop` tab. It includes a floating top
  bar (back, home, live clock, network/lock chips, ULTRON drawer), a freeform
  workspace with draggable/resizable windows, a quick-settings grid of circular
  clay buttons, a frosted notifications and schedule rail with an embossed
  status pill, and a segmented dock (Web, Files, PC Compat, Gaming HUD,
  Settings, Trash, Power). Added `config/overpulse/desktop.json`, Hub API
  `GET/POST /api/desktop` with atomic validated persistence, and `GET
  /api/pc/config` for the PC window. Updated `modes.json`, `os_modes.json`,
  first-boot seeding, the master orchestrator, unified master, all-in-one
  installers, build staging, CI, README, and added `tools/test-desktop-mode.sh`.
- Master orchestrator: added `overpulse-master.sh` with modes `--all`,
  `--stage-only`, `--audit`, `--optimize`, `--unify-pc`, and `--pack` (plus
  `--version`). It delegates to the canonical audit, optimizer, release packer,
  and PC compatibility tools, stages core tools and first-boot, seeds missing
  core configs/UI/slots without overwriting, backs up replaced tools, saves the
  audit report, and packs a verified release. Added
  `tools/test-master-orchestrator.sh` and updated CI, README, and CHANGELOG.
- Optimizer and release packer: added `bin/overpulse-optimize` (one-shot or
  loop cleanup of stray state, old temp files, old backups, and CLI modes with
  dry-run, strict, rollback-safe atomic state, workload-lock deferral, and a
  fixed non-strict warning path), `bin/overpulse-pack-release` (shebang-safe
  shell checks, atomic stage `SHA256SUMS` regeneration and verification, and
  `.tar.zst`/`.tar.gz` release archive with `.sha256`), and
  `overpulse-suite-master.sh` (`--stage-only`, `--pack`, `--all`, backups, and
  rollback-safe first-boot patch). `overpulse-first-boot` and the Gaming HUD,
  unified master, and all-in-one installers now install and stage both tools.
  Added `tools/test-optimizer-pack.sh` and updated CI, README, and CHANGELOG.
- Ultron audit CLI: added `bin/overpulse-ultron-audit`. It prints a JSON
  report for worker CLIs, configs/UI files, first-boot seeding, AI slots,
  workload lock state, and local Ultron health with a proxy-bypassed check.
  `overpulse-first-boot` now seeds the audit CLI. The Gaming HUD master,
  unified master, and all-in-one installers install and stage it. Tests, CI,
  README, and CHANGELOG are updated.
- Holo Suite permissions and setup wizard: `AndroidManifest.xml` and
  `privapp-permissions-overpulse-holo.xml` now include
  `android.permission.BLUR_WINDOWS` for the launcher's background blur.
  `AiCharacterSetupActivity` now adds `HoloNotificationService` to
  `enabled_notification_listeners`, launches the HOME intent, and then
  finishes. `tools/test-holo-suite.sh` and `tools/test-unified-master.sh`
  check these entries.
- Gaming HUD missing parts: the overlay now has an Ultron Advisor card
  (`#op-ultron-advice`) that calls `POST /api/ultron/advise` from the AI orb;
  the Hub server adds `POST /api/ultron/advise` and `POST /api/ultron/ask`
  routes; new CLIs `bin/overpulse-ultron-advisor` (local CPU/GPU/RAM advice),
  `bin/overpulse-ultron-ask` (local Ultron chat), and `bin/overpulse-first-boot`
  (seeds missing configs, UI, slots, and CLI wrappers from `/system` or the
  staged bundle). The Gaming HUD master, unified master, and all-in-one
  installers install and stage the new files. `tools/test-gaming-hud.sh`
  covers the new CLIs, routes, overlay card, and first-boot seeder.
- Launcher APK builder: `tools/build-launcher-apk.sh` now writes
  `OverpulseLauncher.apk` and a matching `.sha256` file to
  `~/overpulse-os-stage/system/priv-app/OverpulseLauncher/` by default, keeps
  `--out PATH` for CI, uses `launcher/gradlew` when present, falls back to
  `aapt2`/`d8`/`javac`/`zipalign`/`apksigner`, and can auto-download Android
  command-line tools and SDK packages with `OVERPULSE_AUTO_SDK=1` into
  `OVERPULSE_SDK_CACHE`. When no SDK is found in stage mode it writes
  `APK_BUILD_SKIPPED.json` and exits 0. `tools/test-launcher-builder.sh`
  covers the help, skip, strict failure, auto-SDK failure, and Gradle paths.
- Gaming AI HUD: adds `bin/overpulse-gaming-hud` (`status`, `json`,
  `set <key> <value>` with validation, atomic JSON writes, and owned Workload
  Lock), `config/overpulse/gaming-hud.json`, the frosted-glass
  `hub-ui/gaming-hud-overlay.html` fragment, `overpulse-gaming-hud-master.sh`,
  and Hub API routes `GET/POST /api/gaming-hud`. The HUD has Controls,
  Performance, AI Boost, Keyboard, and Exit tabs, live telemetry with a
  sparkline, Android/PC switch, AI Frame Gen, DXVK Shader Cache, touch overlay,
  refresh rate, thermal profiles, and the AI orb (`overpulse:ai-assist` to local
  Ultron). Unified master, all-in-one installer, CI, and
  `tools/test-gaming-hud.sh` cover the new files.
- All-in-one installer `install-overpulse-all-in-one.sh` adds safe backups,
  staged defaults, quickstart docs, and the `overpulse-ultron` command-center
  CLI with the `command` AI slot and `GET /api/ultron`; `tools/test-all-in-one.sh`
  covers the installer and CLIs.
- PC compatibility master installer: `overpulse-pc-compat-master.sh` installs
  `overpulse-pc-compat` with audit, merge, `set-runtime`, and guarded `launch`
  commands; `tools/test-pc-compat.sh` covers the installer and CLI.
- AOSP unified master upgrade: `overpulse-unified-master-upgrade.sh` builds on
  the Holo Suite to add the universal hardware auto-probe
  (`overpulse-ai-autoprobe` + `init.overpulse.holo.rc`), a free cloud AI
  failover chain (Local Ultron -> Groq -> Gemini -> OpenRouter Free) with
  working API base URLs, non-destructive slot merging, a mode 600 key
  template, merged `slots.json`, and an `overpulse-ai-route`
  `status`/`chain`/`ask` CLI that fails over in chain order and pauses during
  the workload lock, a companion orb wired to local Ultron (`:8081`) with
  workload-lock pause, a PC compatibility bridge (FEX/Box64/Proton) in the
  GAMING section plus an `overpulse-pc-compat` workload-lock CLI, and the
  `overpulse-play-certify` audit with private release keys kept under
  `~/.config/overpulse/release-keys` (mode 700). It stages CLI wrappers, JSON
  configs, HTML UI fragments, and AI slots (`aicore/slots.json` and the Hub UI
  fallback `ai-slots.json`) into `~/overpulse-os-stage/system/`.
  `tools/build-aosp.sh`, `tools/check-aosp-product.sh`, CI, and
  `tools/test-unified-master.sh` cover generation, staging, and safety.
- AOSP 4D Holographic UI, Diamond App Drawer and AI Companion Suite:
  `overpulse-holo-ui-upgrade.sh` generates `OverPulseHoloSuite` and
  `device/overpulse/common/overpulse_holo.mk`; `tools/build-aosp.sh` stages it
  after staging and after `repo sync`; `tools/test-holo-suite.sh` checks the
  generated module and hook.

## 2.4.0
- Product name: **Overpulse OS** (engine and legacy command name: AICore). New `overpulse` command; `aicore` still works.
- One bundle: Android (Termux) and PC/Linux/WSL editions, installer, uninstaller.
- Strict gatekeeper allowlist (fuzz-tested); trial profiles roll back on fast failure, promote on clean or 15 s+ runs.
- 4 to 8 GB storage budget; Box64/FEX caches counted; downloads HTTPS-only with optional sha256.
- Cloud server: token login, size-capped uploads, traversal and symlink blocked.
- Fixes: reused-PID locks, safe `cloud stop`, exit 130/137/143 never blame a trial, snapshot link/path checks.
- GPU-aware "best path" advice and Android reliability tips in `caps-check`.
- 22 built-in self-test checks (`aicore selftest`).
