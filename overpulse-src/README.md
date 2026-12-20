# Overpulse OS (Android)

Overpulse OS is an AI core gaming OS for Android phones. It runs in four ways:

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
4. **AndVM VM mode (no root, no flashing):** import the ARM64
   `overpulse-os-*-system.img` GSI image in the Android AndVM app. Overpulse OS
   keeps standard Android GSI structure and is built for AndVM compatibility.
   The main Android system stays untouched. See [docs/ANDVM.md](docs/ANDVM.md).

> **Website overview and release status:** see
> [docs/OVERVIEW.md](docs/OVERVIEW.md) for the public project summary, feature
> list, release links, and current build status.

**Phone-only setup:** you can do everything on the phone with Termux. No PC,
no USB cable and no root. See [docs/PHONE-ONLY.md](docs/PHONE-ONLY.md) for the
steps, backup and recovery.

> **Data wipe safety:** Flashing a phone from a host PC (Windows, Mac or
> Linux) with `adb`/`fastboot` needs an unlocked bootloader and erases all
> data. Back up your files first. Android emulators cannot flash a real phone.
> Only Termux user-space mode and VM apps (including AndVM) leave your main
> Android system untouched (no root, no unlock, no data wipe).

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
  `hud`, `hub-ui`, `pc-launch`, `pc-compat`, `upgrade`, `os-patch`, `os-package`,
  `dev-profile`, `dev-doctor`, `super-optimize`, `layout-patch`, `hub-tune`,
  `su-gate`, `map-helper`, `camera-helper`, `device-care`, `bg-ai`, `ai-fast`, `ai-slot`, `mood-drawer`, `nav-circle`, `ultron`, `profile-pack`, `game-handoff`, `snapshot`, `self-heal`, `bench-loop`, `recipe`, `plugin`, `sandbox`, `hal-detect`, `caps-check`, `sys-guard`,
  `game-launcher`, `autopilot`, `decoder`, `profile`, `games`, `supervise`,
  `trim`, and `shell`.
- **Dev-kit helpers:** `bin/overpulse-dev-doctor` checks available build
  tools. `bin/overpulse-dev-profile` selects `dev-fast`, `pc-compat-lab`, or
  `release-audit` in `~/overpulse-dev-kit/dev-manifest.json` without creating
  placeholder images. `bin/overpulse-os-patch` applies a graphics profile to a
  staged `build.prop` (never the live system) and uses the canonical
  `apply-overpulse-tier.sh` values. `bin/overpulse-os-package` zips
  a staged tree with SHA-256 sums and never creates a fake image. Example:
  `overpulse os-patch ~/overpulse-os-stage/system/build.prop ~/overpulse-os-stage eco`
  and `overpulse os-package ~/overpulse-os-stage ~/overpulse-os-dist overpulse-os-arm64`.
  `bin/overpulse-super-optimize` applies `eco`, `balanced`, or `turbo` to
  `~/.config/overpulse/pc_compat.json`, the staged keymap file if present,
  and saves a snapshot under `~/.local/state/overpulse/backups`. It rolls back
  if a check fails. Example: `overpulse super-optimize turbo`.
  `bin/overpulse-layout-patch` stages `layout-modes.json`, creates
  `~/.config/overpulse/layout.json` if missing, and can switch the layout with
  `overpulse layout-patch classic-android|futuristic-ai` (or show it with
  `overpulse layout-patch status`). It keeps existing manifests and never
  replaces the Hub UI.
- **Layout modes:** the Hub UI has a System Layout Mode card and `/api/layout`.
  `Standard Android` hides the optional navigation helpers. `Futuristic AI OS`
  (the default) shows the AI OS task bar and a compact mini D-pad (Left, Home,
  Right) with horizontal swipe navigation. Left or Right moves one tab; at the
  first or last tab it returns Home (Control). The default mode list lives in
  `config/overpulse/layout-modes.json`.
- **Device, keymap, maps, and camera helpers:** `bin/overpulse-hub-tune`
  shows the staged non-root keymapper/CPU-GPU config (`status`), changes its
  profile (`eco|balanced|performance`), sets or clears the gaming guard
  (`game-session start|stop`), and launches a local `aider` or `opencode`
  session (`ai-agent`). `bin/overpulse-su-gate on|off|status` only manages a
  staged token under `~/overpulse-os-stage/data/local/tmp`; it never changes
  live system files. `bin/overpulse-map-helper` shows `maps-sources.json` and
  clears the map cache. `bin/overpulse-camera-helper` shows `camera-ai.json`
  and clears staged AI camera files. `bin/overpulse-device-care` runs read-only
  RAM, storage, and thermal checks, and is also staged to
  `~/overpulse-os-stage/system/bin/overpulse-device-care`. New manifests live
  in `config/overpulse/` (`keymap-cpugpu-hub.json`, `device-care.json`,
  `maps-sources.json`, `camera-ai.json`, `os_modes.json`). Existing manifests
  and the canonical `overpulse-os-patch` graphics tool are not replaced.
  `config/overpulse/os_modes.json` is copied to `~/.config/overpulse/os_modes.json`
  and staged as `modes.json` only when those files are missing. It defines
  `auto`, `relax`, `gaming`, `entertainment`, `device-care`, and `benchmark`
  modes, widgets, and auto rules. Each mode has one app tile in the Hub UI
  Mode Apps grid, and each reference layout is limited to its matching mode.
  Auto keeps the full Twilight Frost home screen.
  The canonical file is `config/overpulse/modes.json`; it is staged to
  `~/overpulse-os-stage/system/etc/overpulse/modes.json` and copied to
  `~/.config/overpulse/os_modes.json` only if missing. The Hub API exposes
  `GET /api/modes/config`, `POST /api/mode`, and `POST /api/modes/config`.
  The Control tab has a System Modes card to switch the active mode, edit auto
  rules, adjust mode options, and change widget enabled state and placement.
  `bin/overpulse-opencode` copies the staged OpenCode config
  (`config/overpulse/opencode/opencode.json`) to `~/.config/opencode/opencode.json`
  only if missing, then runs `opencode` with the local endpoint
  `http://127.0.0.1:8081/v1`.
- **Background AI roles:** `config/overpulse/background-ai-roles.json` defines
  six background roles (`optimizer`, `coder`, `thermal-guard`, `music-dj`,
  `camera-vision`, and `device-care`) for the shared local endpoint
  `http://127.0.0.1:8081/v1`. `overpulse-all-in.sh` copies it to
  `~/.config/overpulse/background-ai-roles.json` and
  `~/overpulse-os-stage/system/etc/overpulse/background-ai-roles.json` only if
  missing. `bin/overpulse-bg-ai` supports `status`, `list`,
  `enable <role_id>`, `disable <role_id>`, and
  `run <role_id> "<prompt>"`. It uses atomic JSON writes for enable/disable.
  Before a run, it checks `~/.local/state/aicore/active_workload`: when that
  guard file exists, it prints `[PAUSED] Workload guard is active` and exits 0
  without calling the model server. Use it with `overpulse bg-ai ...`. Each run
  posts to `<shared_endpoint>/chat/completions` with the role name and
  description as the system prompt, and reports an offline server without a
  traceback.
- **Fast local AI CLI:** `config/overpulse/llama-fast-flags.env` stores the fast
  llama-server flags (`-fa on`, FP8 KV cache, `--ubatch-size 512`, `--keep -1`)
  without the removed `--defrag-thold`. `overpulse-all-in.sh` copies it to
  `~/.config/overpulse/llama-fast-flags.env` and the staged config dir only if
  missing. `bin/overpulse-ai-fast guard` returns `CLEAR` or `BUSY:<reason>` at
  once. `bin/overpulse-ai-fast ask <role> <prompt>` exits at once under the
  workload guard, skips disabled roles, and posts to the shared endpoint with
  HTTP/1.1 keep-alive. Use it with `overpulse ai-fast ...`. The Hub UI server
  reads `LLAMA_EXTRA_FLAGS` (plus `LLAMA_HOST` and `LLAMA_PORT`) when it starts
  `llama-server`. If the process exits during startup, the server retries once
  without the fast flags, so older builds or backends without FP8 KV cache still
  run. The Hub UI server also caches JSON config reads by file mtime and size.
- **AI lock screen and first boot:** `config/overpulse/ai-slots.json` defines
  the `fast`, `vision`, and `coder` model slots. `overpulse-all-in.sh` copies
  it to `~/.local/share/aicore/slots.json` and stages
  `~/overpulse-os-stage/system/etc/overpulse/ai-slots.json` only if missing.
  `config/overpulse/lockscreen-assistant.json` defines the lock-screen policy
  and is copied to `~/.config/overpulse/lockscreen-assistant.json` and staged
  only if missing. `bin/overpulse-ai-slot` supports `status`, `list`,
  `current`, `show <slot>`, and `use <slot>` (alias `set`); `use` updates both
  `slots.json` and the lock-screen policy slot. Use it with
  `overpulse ai-slot ...`. The Hub UI opens a first-boot guided login when
  `first-boot.json` is incomplete, shows an AI front stage on the lock screen,
  and keeps password unlock active. Passwords stay in the form and are never
  stored or sent. `GET /api/lockscreen` returns the lock-screen state, and
  `POST /api/first-boot` rejects any password or secret field.
- **Mood lock-screen drawer:** `config/overpulse/mood-lockscreen.json` stores
  the lock-screen mood score, wave, moments, and drawer state.
  `overpulse-all-in.sh` copies it to `~/.config/overpulse/mood-lockscreen.json`
  and stages it only if missing. `hub-ui/mood_state.py` is the shared mood
  state module for the CLI and Hub UI server. `bin/overpulse-mood-drawer`
  supports `status`, `json`, `open`, `dock`, `toggle`,
  `set-state <docked|open>`, `set-mood <score>`, `set-wave <v1,v2,...>`,
  `set-moments <json|label=value,...>`, and `set <json>`; it repairs missing
  fields, clamps values, and writes JSON atomically. Use it with
  `overpulse mood-drawer ...`. The Hub UI lock screen shows a Mood tab and a
  swipe-to-dismiss drawer. `GET /api/mood-lockscreen` and
  `POST /api/mood-lockscreen` read and save the drawer state; POST also accepts
  `set-mood`, `set-wave`, `set-moments`, and `set` actions. `GET /api/mood-lock`
  and `POST /api/mood-lock/drawer` are aliases for the standalone fragment. The
  API always returns `ok: true` and ignores an `ok` value in the config file.
  The installer also writes `~/.config/overpulse/lockscreen-mood-drawer.html` as
  a standalone XSS-safe drawer fragment.
- **Navigation Circle & gestures:** `config/overpulse/nav-circle.json` stores
  the Navigation Circle schema, mode, rows, and gesture map.
  `overpulse-all-in.sh` backs up the old nav config and server to
  `~/.local/state/overpulse/nav-backups`, copies the config to
  `~/.config/overpulse/nav-circle.json`, stages it only if missing, and writes
  `~/.config/overpulse/nav-circle-overlay.html` as a standalone XSS-safe
  fragment. `bin/overpulse-nav-circle` supports `status`, `json`, `enable`,
  `disable`, `toggle`, and `mode <auto|gaming|relax|entertainment>` with
  atomic JSON writes and workload-guard awareness. Use it with
  `overpulse nav-circle ...`. The Hub UI shows light frosted quick-setting rows
  for Display, Sound, Gestures, Privacy, and System, a dark bottom scrim, and a
  glowing cyan-rimmed Navigation Circle labeled "Navigation Circle". Tap opens
  Home / Hub UI without clearing an active lock; swipe up opens the Big Picture
  task switcher using `os_modes.json` placement rules; long press opens the
  local AI prompt at `http://127.0.0.1:8081/v1` and pauses under a BUSY
  workload guard; horizontal edge swipes go back / dock or dismiss the mood
  drawer and sync drawer state. Extra blur turns off while the guard is BUSY or
  the mode is not `auto`.   `GET /api/nav-circle` and `POST /api/nav-circle` read
  and save state, and mode changes sync the nav mode.
- **Ultron Command Center:** `config/overpulse/command-center.json` stores the
  `command` slot, endpoint, HUD theme, arm state, and local-first Ultron policy.
  `bin/overpulse-ultron` supports `status`, `json`, `endpoint`, `arm`, and
  `standby`; it forces shell execution and ADB remote control off, and `arm`
  stays paused while `~/.local/state/aicore/active_workload` is present. Use it
  with `overpulse ultron ...`. `GET /api/ultron` returns the state and
  `workload_busy`. The all-in-one installer also merges the `command` slot into
  `~/.local/share/aicore/slots.json` without removing existing slots.
- **4D Holographic UI, Diamond App Drawer & AI Companion Suite (AOSP):**
  `overpulse-holo-ui-upgrade.sh` generates the `OverPulseHoloSuite` AOSP
  module (`packages/apps/OverPulseHoloSuite`) and
  `device/overpulse/common/overpulse_holo.mk`. `tools/build-aosp.sh` runs it
  after staging the product tree and after `repo sync`. The module adds a
  live-wallpaper-backed diamond crystal app drawer with 45-degree tiles, RGB
  galaxy-sparkle borders, spring horizontal paging, a bottom prism dock,
  search, and a draggable AI companion orb. AGSL shaders provide the 4D
  holographic bubble, diamond galaxy sparkle, and section wave transitions;
  the gyroscope drives parallax. A privileged notification listener replaces
  heads-up alerts with a holographic cascade, and a post-password setup wizard
  saves `overpulse_ai_name`, `overpulse_ai_style` (`CYBER`, `AURA`, `NEURAL`,
  `CHRONO`), and `overpulse_ai_tint` in `Settings.Secure`, enables its
  notification listener, then disables itself and launches HOME. The manifest
  and privileged-permission list include `BLUR_WINDOWS` for background blur.
  The product inherits `device/overpulse/common/overpulse_holo.mk`.
  `tools/test-holo-suite.sh` checks the generated files. This is an AOSP
  source-build feature; user-space Termux mode and prebuilt image injection do
  not install it.
- **Unified master upgrade (AOSP):** `overpulse-unified-master-upgrade.sh`
  builds on the Holo Suite generator and adds: (1) a universal Android
  hardware auto-probe `overpulse-ai-autoprobe` with boot init rc
  `init.overpulse.holo.rc` that selects a safe flagship, mid-range, or stock
  tier, writes `llama-fast-flags.env` and `hw-tier.json`, and starts the Hub UI
  only when it is present and not already running (no process kill); (2) a free
  cloud AI failover chain (Local Ultron -> Groq -> Gemini -> OpenRouter Free)
  merged into `~/.local/share/aicore/slots.json` with working API base URLs and
  non-destructive per-field slot defaults, plus optional API keys in
  `~/.config/overpulse/cloud-keys.env` (mode 600, never staged) and an
  `overpulse-ai-route` CLI (`status`/`chain`/`ask`) that tries each slot in
  `failover_chain` order and pauses during the workload lock; (3) a draggable
  AI companion orb wired to local Ultron at `http://127.0.0.1:8081/v1`, which
  pauses while the workload lock file exists; (4) a PC compatibility bridge
  (FEX, Box64, Proton) shown in the GAMING section of the diamond launcher and
  an `overpulse-pc-compat` workload-lock CLI; (5) the post-password AI setup
  wizard; and (6) a Google Play readiness audit `overpulse-play-certify` with
  private release keys isolated outside the source tree under
  `~/.config/overpulse/release-keys` (mode 700). The audit scans nested
  `build`/`dist` trees plus `.pem`, `.key`, and `.env` files, and its default
  scan root excludes the private key folder and the managed config folder (so
  `cloud-keys.env` is not flagged). The AI router never sends cloud API keys
  to a local endpoint, and upgrades always regenerate it from the repo (after
  backing up a differing user copy under
  `~/.local/state/aicore/upgrade-backups/`). It also installs the Gaming
  AI HUD CLI, `gaming-hud.json`, and `gaming-hud-overlay.html` fragment into
  `device/overpulse/common`. It writes
  `device/overpulse/common/overpulse_unified.mk`; `tools/build-aosp.sh` runs it
  after the Holo Suite and after `repo sync`. It also stages the CLI wrappers
  (`overpulse-mood-drawer`, `overpulse-nav-circle`, `overpulse-pc-compat`,
  `overpulse-ultron`, `overpulse-ai-route`, `overpulse-gaming-hud`), default
  JSON configs, HTML UI fragments, and AI slots (`aicore/slots.json` plus the
  Hub UI compatibility copy `ai-slots.json`) into
  `~/overpulse-os-stage/system/`.
  `tools/test-unified-master.sh` checks the generated files, auto-probe tiers,
  key isolation, staging, and idempotency. `OVERPULSE_SKIP_USER_SPACE=1` keeps
  build staging out of `$HOME`.
- **Desktop Gaming Edition replica and AOSP master script (AOSP):** the Hub UI
  Desktop Mode shell now replicates `2overpulse-desktop-gaming-os-master.pdf`
  v2.5: top telemetry bar (`OVERPULSE DESKTOP`, `Synthwave Mix` ticker,
  `98% AC`, `NET ONLINE`, lock state, clock, ULTRON pill), left quick-launch
  rail (Web, Files, PC Compat with FEX-Emu / Box64 / Proton / DInput, Gaming
  HUD, Terminal, VM Containers), central workspace switching between Cyberpunk
  Tokyo and RGB Galaxy with live GPU / 120 FPS telemetry and a searchable
  crystal app drawer (All, Desktop, Gaming, Linux / VM, Media, System tabs and
  12 diamond crystal tiles), right Tactical Controls rail (Volume/Brightness
  sliders, Wi-Fi, Bluetooth, Gaming HUD, Display Mode refresh rate, Dolby
  Audio profile, Local Ultron AI, Clear/Balanced workload lock, PC
  Compatibility and Adreno/Vulkan bridge alerts, Schedule & Calendar), and a
  floating dock (Apps, Web, Files, PC Compat, Gaming HUD, Terminal, Store,
  Settings, Trash, red Power). `config/overpulse/desktop.json` and
  `/api/desktop` add validated `controls` and `wallpaper` fields (new default
  `cyberpunk-tokyo`, plus `rgb-galaxy`), terminal/vm/store windows, updated
  alerts, and six schedule rows; `GET/POST /api/desktop` persist them
  atomically and reject invalid controls. `overpulse-desktop-master.sh`
  generates the privileged `com.overpulse.desktop` AOSP app under
  `vendor/overpulse/packages/apps/OverPulseDesktop` (`Android.bp`,
  `AndroidManifest.xml`, `OverPulseDesktopActivity.java` with the specified
  PC-compat and Ultron hooks, resources, and standalone
  `assets/desktop-shell.html`) plus
  `device/overpulse/common/overpulse_desktop.mk` and product makefile
  inheritance (with a backup before editing). `tools/build-aosp.sh` stages it
  after the Holo Suite and unified upgrade; `tools/test-desktop-master.sh`
  checks the generated files, XML, shell surfaces, idempotency, and wiring.
  The generated Java is not compiled in CI; run a full AOSP build and test on
  a real device.
- **OverPulse Mobile Player:** `overpulse-player-master.sh` generates the
  privileged `com.overpulse.player` AOSP app under
  `packages/apps/OverPulsePlayer` (`Android.bp`, `AndroidManifest.xml`, Compose
  UI and Media3 engine sources, resources) with hardware-aware SoC decoding,
  adaptive refresh matching, holographic HUD, mobile gestures, PiP, touch lock,
  track/subtitle/speed sheet, and MediaStore library with Continue Watching.
  It appends `OverPulsePlayer` to the active product makefile once (with a
  `.bak` backup) or creates `device/overpulse/common/overpulse_player.mk`, and
  supports `--patch-only` and read-only `--ci-validate`. `tools/build-aosp.sh`
  stages it; `tools/test-player-master.sh` checks generation, wiring,
  validation, and idempotency. The generated Kotlin is not compiled in CI; run
  a full AOSP build and test on a real device.
- **First boot and profile packs:** `overpulse-all-in.sh` creates
  `~/.config/overpulse/first-boot.json` and
  `~/overpulse-os-stage/system/etc/overpulse/first-boot.json` only if missing.
  `bin/overpulse-profile-pack export <output.zip>` packs the selected JSON
  configs (`os_modes.json`, `keymap-cpugpu-hub.json`,
  `background-ai-roles.json`, `first-boot.json`, `mood-lockscreen.json`,
  `nav-circle.json`, `command-center.json`) after validating each file.
  `import <input.zip>` accepts only those names and replaces each file with a
  temporary-file write and rename.
- **Game guard handoff:** `bin/overpulse-game-handoff status|start|stop` saves
  the current mode, switches to `gaming`, and sets
  `~/.local/state/aicore/active_workload`. `stop` restores the saved mode and
  clears the guard file. Use it with `overpulse game-handoff ...` and
  `overpulse profile-pack ...`.
- **PC compatibility audit and launcher:** `overpulse-pc-compat-master.sh`
  installs `~/bin/overpulse-pc-compat`, audits existing FEX/Box64/Proton/Wine
  references, merges defaults into `~/.config/overpulse/pc-compat.json`, and
  stages the manifest to
  `~/overpulse-os-stage/system/etc/overpulse/pc-compat.json` only if absent.
  The CLI supports `audit`, `status`, `json`,
  `set-runtime <fex|box64|proton|dinput> <path-or-profile>`, and
  `launch <command> [args...]`. `launch` sets the workload guard while the
  program runs, returns its exit code, and clears only its own lock. The
  installer backs up existing `pc-compat.json`, keymap, mode, handoff, staged
  manifest, and previous CLI files under
  `~/.local/state/overpulse/pc-compat-backups`. Run
  `bash overpulse-pc-compat-master.sh`. This manifest is separate from the
  existing `pc_compat.json` used by `overpulse-pc-launch` and the Hub UI.
- **Gaming AI HUD (Android + PC):** `overpulse-gaming-hud-master.sh` installs
  `~/bin/overpulse-gaming-hud`, seeds
  `~/.config/overpulse/gaming-hud.json`, copies the frosted-glass overlay
  `hub-ui/gaming-hud-overlay.html` to
  `~/.config/overpulse/gaming-hud-overlay.html`, backs up old files under
  `~/.local/state/overpulse/gaming-hud-backups`, and stages the CLI, config, and
  overlay under `~/overpulse-os-stage/system/`. The overlay has Controls,
  Performance, AI Boost, Keyboard, and Exit tabs, live FPS/CPU/GPU/NPU and
  temperature readouts with a sparkline, an Android/PC switch, AI Frame Gen,
  DXVK Shader Cache, touch overlay, refresh rate (60/90/120/144 Hz), Game Mode
  (Fast, Medium, Save; each mode maps to a thermal profile: OverPulse Max,
  Balanced, Battery), thermal profiles, and Workload Lock. The
  bottom-left AI orb sends `overpulse:ai-assist` for local Ultron
  (`127.0.0.1:8081/v1`) and calls `POST /api/ultron/advise` to show CPU, GPU,
  and RAM advice in the Ultron Advisor card. The AI Boost tab has a small Ask
  Ultron input that calls `POST /api/ultron/ask` and shows the answer as plain
  text; duplicate submits are blocked and the request aborts after 30 seconds.
  `overpulse-ultron-ask` supports OpenAI-compatible and native Gemini cloud
  slots, loads keys from `OVERPULSE_CLOUD_KEYS`, `OVERPULSE_CFG_DIR`, or
  `cloud-keys.env`, and sends keys only to remote endpoints (local requests
  also bypass proxies). The CLI supports `status`, `json`,
  and `set <key> <value>` with validation and atomic JSON writes. Workload Lock
  writes `gaming-hud-<platform>` to `~/.local/state/aicore/active_workload`
  and never removes a lock owned by another tool. The Hub UI serves
  `GET /api/gaming-hud` and `POST /api/gaming-hud` for the same state,
  `POST /api/ultron/advise` for `overpulse-ultron-advisor`, and
  `POST /api/ultron/ask` for `overpulse-ultron-ask` (local Ultron chat).
  `overpulse-first-boot` seeds missing user configs, UI fragments, AI slots,
  and CLI wrappers (including `overpulse-ultron-audit`, `overpulse-optimize`,
  and `overpulse-pack-release`) from `/system` or the staged bundle without
  overwriting user files. `overpulse-ultron-audit` prints a JSON health report
  for worker CLIs, configs, first-boot seeding, AI slots, workload lock state,
  and local Ultron reachability. `overpulse-optimize` cleans stray state,
  prunes old temp files and backups, fixes CLI modes, defers during a workload
  lock, and writes atomic optimizer state. `overpulse-pack-release [version]`
  checks staged shell CLIs, regenerates and verifies stage `SHA256SUMS`, and
  writes a `.tar.zst` or `.tar.gz` release archive with a `.sha256` file.
  `overpulse-suite-master.sh` installs the optimizer and packer into user bin
  and the stage bundle, updates the staged first-boot seeder, and can pack a
  release (`--stage-only`, `--pack`, `--all`). `overpulse-master.sh` is the
  orchestrator: `--stage-only` stages the core tools and seeds missing core
  configs, UI fragments, and AI slots; `--audit` prints and saves
  `~/.local/state/overpulse/ultron-audit.json`; `--optimize` runs one cleanup
  cycle; `--unify-pc` installs the PC compatibility CLI and config; `--pack`
  packs the stage; and `--all` runs the full flow. It backs up replaced files
  under `~/.local/state/overpulse/master-backups/`. `tools/test-gaming-hud.sh`,
  `tools/test-optimizer-pack.sh`, and `tools/test-master-orchestrator.sh` cover
  the CLIs, API, overlay, first-boot seeder, installers, optimizer, release
  packer, and master modes.
- **Desktop Mode (dual-tone holographic clay shell):** the Hub UI adds a
  `desktop` display mode and a `Desktop` tab. The shell has a floating top
  navigation bar (back, home, live clock, network and workload lock chips, and
  a ULTRON drawer trigger), a workspace with freeform draggable and resizable
  windows, and a centered segmented dock (Web, Files, PC Compat, Gaming HUD,
  Settings, Trash, Power). The right rail has a dark quick-settings panel with
  circular clay buttons (Wi-Fi, Bluetooth, Gaming HUD, Display Mode, Audio,
  Ultron, Workload Lock status) and a frosted pearl-white rail card with
  grouped alerts, dismiss actions, a daily schedule with toggles, and an
  embossed status pill (temperature, clock, lock state). The dock apps use
  local-only data: Web opens only `127.0.0.1`/`localhost`/`[::1]` addresses,
  Files lists fixed home folders read-only, PC Compat reads/merges the PC
  config, Gaming HUD shows live HUD state, Settings has mode/toggle/reset
  controls, Trash lists dismissed alerts, and Power exits the desktop, opens
  the lock screen, or reloads the Hub UI without system power commands.
  The Hub API exposes `GET /api/desktop` and `POST /api/desktop` with atomic
  `~/.config/overpulse/desktop.json` persistence, validation, and window
  geometry clamping; `GET /api/pc/config` is now readable too. Desktop mode is
  in `config/overpulse/modes.json`, `os_modes.json`, and
  `config/overpulse/desktop.json`; first-boot, the master orchestrator, the
  unified master, the all-in-one installer, and the AOSP stage copy it.
  `tools/test-desktop-mode.sh` covers configs, UI static checks/JS syntax, the
  API, validation, persistence, and mode switching. Hub UI and the standalone
  `assets/desktop-shell.html` keep the Phone HUD and Desktop Hub surfaces
  isolated with `data-ui-mode` (`phone-hud` / `desktop-hub`).
  `overpulse-desktop-mode` keeps separate `phone-hud.state` and
  `desktop-mode.state` files; on Samsung DeX targets (`OVERPULSE_DEX_TARGET=1`
  or `getprop ro.product.manufacturer` matching `samsung*`) it defers desktop
  and dock-connect requests with `samsung_dex_target` unless `--force` is
  passed. `overpulse-first-boot` seeds both state files on first boot.
- **Developer tools and Dec 2026 stack targets:**
  `config/overpulse/stack-versions-2026.json` lists FEX-2612.1, Box64 v0.4.4,
  and llama.cpp v1.0.0+ notes. `overpulse-all-in.sh` copies it to
  `~/.config/overpulse/stack-versions-2026.json` and the staged config dir
  only if missing. New tools: `bin/overpulse-snapshot`
  (`save [tag]`, `list`, `rollback [latest|path]`),
  `bin/overpulse-self-heal` (clears old locks, dead PID files, and checks JSON
  and removed llama.cpp flags), `bin/overpulse-bench-loop` (writes
  `~/.local/state/overpulse/last_bench.json`),
  `bin/overpulse-recipe` (`list`, `init <game_id>`, `show <game_id>`),
  `bin/overpulse-plugin` (scans `~/.config/overpulse/plugins/*/plugin.json`),
  and `bin/overpulse-sandbox` (runs a command in a temporary copy of config).
  Call them with `overpulse snapshot ...`, `overpulse self-heal`,
  `overpulse bench-loop`, `overpulse recipe ...`, `overpulse plugin`, and
  `overpulse sandbox [command]`.
- **Hub UI (`hub-ui/`):** local web control center with live status, logs,
  telemetry, AI tab, Decoder tab and local GGUF model server controls. Styling
  is inline/local, with no external CDN dependency. `overpulse-all-in.sh`
  installs it and the launcher in one step.
- **Launcher APK build:** `tools/build-launcher-apk.sh` builds
  `OverpulseLauncher.apk` and a matching `.sha256` file. The default stage mode
  writes to
  `~/overpulse-os-stage/system/priv-app/OverpulseLauncher/`; if no Android SDK
  is found there, it writes `APK_BUILD_SKIPPED.json` and exits 0. `--out PATH`
  builds to a file and fails when the SDK or tools are missing. The script
  uses `launcher/gradlew` when present, otherwise `aapt2`, `d8`, `zipalign`,
  `apksigner`, `javac`, and `keytool`. Set `OVERPULSE_AUTO_SDK=1` to download
  Android command-line tools and SDK packages into
  `~/.local/share/overpulse-sdk` (online, needs `curl`, `unzip`, and `java`).
  `tools/test-launcher-builder.sh` covers the skip, strict, auto-SDK failure,
  and Gradle paths without a real SDK.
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

## VM app compatibility (AndVM)

**AndVM** ([andvm.cn/en](https://andvm.cn/en)) runs supported ARM64 Android
10–17 GSI images as a virtual machine on a phone. Overpulse OS keeps standard
Android system-image structure and is built for AndVM compatibility. Import
`overpulse-os-2.6-a18-arm64-system.img.xz` directly on the AndVM Select File
screen (it accepts IMG.XZ; do not unzip it for AndVM), or extract `system.img`
from a fastboot bundle for fastboot flashing. AndVM does not need `vbmeta.img`,
does not unlock the bootloader, and does not change your main Android system.
See [docs/ANDVM.md](docs/ANDVM.md) and
[docs/FIRST-BOOT-MODELS.md](docs/FIRST-BOOT-MODELS.md). The v2.6 image is built
on the official Android 18 Beta ARM64 GMS GSI. AndVM needs an ARM64 phone with
Android 11 or newer for the host app, plus a lot of RAM and free storage.

**DroidDeck** ([droid-deck.dev](https://droid-deck.dev/)) is **not** an
Android virtual machine and cannot boot Android system images. It runs a Linux
desktop and Steam/Proton games on Android. GPU limits: Adreno 730 or newer for
normal use; Mali, Xclipse and PowerVR are experimental; Adreno 710 is not
supported.

Install VM apps only from official sources. Termux user-space mode is still
the simplest phone-only path.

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

- Repository-root workflows live in `.github/workflows/` (GitHub ignores
  `overpulse-src/.github/workflows/`). `.github/workflows/ci.yml` runs hosted
  syntax, checksum, drift, staging, and unit checks on push/PR;
  `.github/workflows/build-aosp.yml` runs the native AOSP build on
  `[self-hosted, linux, x64, aosp]` with
  `defaults.run.working-directory: overpulse-src` and
  `IMAGE_NAME: overpulse-os-2.6-a18-arm64`; `.github/workflows/build-overpulse.yml`
  and `.github/workflows/build-img-xz.yml` build the user-space `.tar.gz` and,
  when a GSI/system image URL is given, the Android image set with
  `tools/make-android-image.sh`:
  `overpulse-os-2.6-a18-arm64-system.img.xz` (and `.img` when unpacked),
  optional `-vbmeta.img`, `-fastboot-bundle.zip`, and `-SHA256SUMS`. The v2.6
  GSI image uses `tools/patch-a18-gsi.sh` on the Android 18 Beta GSI and packs
  directly to sparse `.img.xz` with `tools/make-android-image.sh --no-inject
  --no-vbmeta --xz --xz-only`; the bundled `tools/img2simg.py` writes Android
  sparse output when `img2simg` is not installed.
- `tools/make-android-image.sh` checks that the base image is an ext4 Android
  system image, injects Overpulse OS and its init service, checks AndVM
  compatibility (`tools/check-andvm-image.sh`), checks the filesystem with
  `e2fsck`, writes Android sparse `system.img`, writes `vbmeta.img` with AVB
  verity and verification disabled, and verifies all checksums. The `--zip`
  bundle includes `system.img`, `ANDVM.md`, and the AndVM checker. The
  first-boot local model downloader is `bin/overpulse-fetch-models.sh` with a
  non-secret `config/overpulse/models-manifest.json`; see
  [docs/FIRST-BOOT-MODELS.md](docs/FIRST-BOOT-MODELS.md).
- `.github/workflows/build-aosp.yml` is a manual workflow for a self-hosted
  runner with enough disk for AOSP; it builds `systemimage` and repacks with
  `tools/make-android-image.sh --no-inject --no-vbmeta --xz`. Locally, use
  `bash tools/build-aosp.sh` (Android 14 default, about 250 GB free disk,
  JDK 17).
- Run the phone check directly on the phone: `bash tools/device-check.sh`.
  After the first boot run `bash tools/verify-device.sh`. Both run without
  root or a PC. For PC-based flashing, add `--adb` to either script. For the
  Android 18 Beta / AndVM test image run `bash tools/verify-android18-boot.sh`
  to check the default HOME launcher, crash logcat, WebView provider, SELinux
  denials, and model-downloader `--check` across two reboots.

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
| `hub-ui/`, `bin/overpulse-hub-ui` | Hub UI server, page (including Desktop Mode shell), and launcher; `data-ui-mode` gates Phone HUD and Desktop Hub surfaces |
| `config/overpulse/desktop.json`, `tools/test-desktop-mode.sh` | Desktop Mode defaults (Cyberpunk Tokyo / RGB Galaxy, tactical controls, alerts, schedule, windows), API-visible state, and self-test |
| `overpulse-desktop-master.sh`, `tools/test-desktop-master.sh` | AOSP Desktop Gaming Edition generator (`com.overpulse.desktop` privileged app, standalone crystal-drawer shell with `data-ui-mode` gating and `127.0.0.1:8080` with `:8081` fallback bridge, `overpulse_desktop.mk`) and self-test |
| `overpulse-player-master.sh`, `tools/test-player-master.sh` | AOSP OverPulse Mobile Player generator (`com.overpulse.player` privileged Compose/Media3 app, `--patch-only`, `--ci-validate`, product wiring) and self-test |
| `bin/overpulse-hub-scan`, `bin/overpulse-supervisor` | Game catalog scanner and bounded crash supervisor |
| `bin/overpulse-pc-launch`, `bin/overpulse-upgrade-manager` | PC compatibility launcher and safe update staging |
| `overpulse-pc-compat-master.sh`, `tools/test-pc-compat.sh` | PC compatibility audit, manifest merge and safe launcher installer and self-test |
| `overpulse-gaming-hud-master.sh`, `tools/test-gaming-hud.sh` | Dual Android + PC Gaming AI HUD installer, CLI, overlay, Hub API, and self-test |
| `bin/overpulse-ultron-advisor`, `bin/overpulse-ultron-ask`, `bin/overpulse-ultron-audit`, `bin/overpulse-first-boot` | Gaming advice, local Ultron Q&A, JSON health audit, and first-boot seeder that uses canonical `bin/` helpers (no embedded copies; verified by `tools/check-first-boot-drift.sh`) |
| `bin/overpulse-optimize`, `bin/overpulse-pack-release`, `overpulse-suite-master.sh`, `overpulse-master.sh` | State/backup optimizer, stage checksum verifier and release packer, their installer, and the master orchestrator |
| `install-overpulse-all-in-one.sh`, `tools/test-all-in-one.sh` | All-in-one mood drawer, Navigation Circle, PC compatibility, Gaming AI HUD and Ultron installer and self-test |
| `overpulse-all-in-one-stager.sh` | Desktop Mode all-in-one stager: theme pack (`desktop-theme.json`, `zorin-layout.json`, `desktop-shell.html`), Linux rootfs slot, `overpulse-desktop-mode` switcher, audit, lock-aware optimizer, release packer, first-boot seeder, corrupt `pc_compat.json` recovery, tool backups, spaced-name packing, and optional AOSP `OverPulseDesktop` scaffold |
| `overpulse-os-bringup.sh`, `tools/test-os-bringup.sh` | OS-only master bring-up: desktop theme pack and shell, Linux rootfs slot, mode switcher, audit, optimizer, release packer, first-boot seeder, PC compat merge with corrupt-file recovery, user tool backups, spaced-name packing, optional AOSP `OverPulseDesktop` scaffold, and self-test |
| `overpulse-ultimate-unified.sh`, `tools/test-ultimate-unified.sh` | Ultimate unified repair, staging, routing, and packaging: secret permissions, slot merge, desktop presets, AI slot/route CLIs, mode switcher, audit, optimizer, first-boot, PC compat fallback, `OVERPULSE_CFG_DIR` quoted cloud keys, tool backups, local proxy bypass, AOSP device-tree `bin`/`config`/`overpulse_unified.mk` wiring with product inheritance, release packer, and self-test |
| `overpulse-agent-master.sh`, `tools/test-agent-master.sh` | Agent-ready repair, staging, routing, and packaging: apply and `--check-only` modes, merged AI/Ultron audit checks inside the same script (0600 secrets never staged or in `SHA256SUMS`, slots schema + endpoint, `groq -> gemini -> openrouter` failover chain, local proxy bypass, `active_workload` deferral, `phone-hud.state`/`desktop-mode.state` isolation, CSS surface gating), user-first atomic slot merge with alias normalization, DeX parity / Zorin theme / Filee manifest staging, desktop mode with separate state files and Samsung DeX deferral unless `--force`, AI route/slot, PC compat, converter, optimizer, first-boot state seeding, NUL-safe secret-free release packer, synced Hub UI polish, AOSP device-tree wiring that calls `overpulse-desktop-master.sh`, and self-test |
| `overpulse-master-all.sh`, `tools/test-master-all.sh` | Final unified master: runs the agent master, smoke tests staged CLIs in an isolated HOME/state/lock tree, runs a gate audit for required files, executable CLIs, secret modes/checksum exclusion, slot health, lock state, and Ultron reachability; `--check-only` prints `GATE_PASS` only when all gates pass; self-test |
| `bin/overpulse-os-patch`, `bin/overpulse-os-package`, `bin/overpulse-dev-profile`, `bin/overpulse-dev-doctor`, `bin/overpulse-super-optimize`, `bin/overpulse-layout-patch`, `bin/overpulse-hub-tune`, `bin/overpulse-su-gate`, `bin/overpulse-map-helper`, `bin/overpulse-camera-helper`, `bin/overpulse-device-care`, `bin/overpulse-bg-ai`, `bin/overpulse-ai-fast`, `bin/overpulse-ai-slot`, `bin/overpulse-mood-drawer`, `bin/overpulse-nav-circle`, `bin/overpulse-ultron`, `bin/overpulse-gaming-hud`, `bin/overpulse-profile-pack`, `bin/overpulse-game-handoff`, `bin/overpulse-snapshot`, `bin/overpulse-self-heal`, `bin/overpulse-bench-loop`, `bin/overpulse-recipe`, `bin/overpulse-plugin`, `bin/overpulse-sandbox` | Staged OS patch/package tools, dev-kit helpers, profile optimizer, layout switcher, keymapper helper, staged su gate, maps/camera helpers, device care, background AI roles, fast AI CLI, AI slot switcher, mood lock-screen drawer, navigation circle controller, profile pack import/export, game handoff, snapshots, self-heal, benchmark loop, recipes, plugin scanner, and sandbox |
| `tools/build-launcher-apk.sh`, `tools/test-launcher-builder.sh` | Launcher APK builder with staged output, SDK auto-download, skip status, and self-test |
| `tools/make-android-image.sh` | Build the Android image set with the AndVM compatibility check |
| `tools/patch-a18-gsi.sh`, `tools/img2simg.py` | Android 18 Beta GSI fast-patch builder and pure-Python Android sparse writer/checker |
| `bin/overpulse-fetch-models.sh`, `config/overpulse/models-manifest.json`, `tools/test-fetch-models.sh` | First-boot local GGUF model downloader, non-secret manifest, and self-test (models stay in user data) |
| `bin/overpulse-set-home` | Sets OverPulse Launcher as default HOME and keeps the stock launcher as fallback |
| `tools/build-aosp.sh`, `device/overpulse/arm64/` | AOSP source build |
| `overpulse-holo-ui-upgrade.sh`, `tools/test-holo-suite.sh` | AOSP 4D Holographic UI, Diamond App Drawer and AI Companion Suite generator and self-test |
| `overpulse-unified-master-upgrade.sh`, `tools/test-unified-master.sh` | AOSP unified master upgrade: hardware auto-probe, Ultron orb bridge, PC compatibility bridge, Gaming AI HUD, Play certification with nested key-file scanning, private release-key and managed-config exclusion, local-endpoint key safety, automatic stale router regeneration with backup, and self-test |
| `tools/inject-image.sh` | Inject scripts into an ext4 image |
| `tools/device-check.sh`, `tools/verify-device.sh`, `tools/verify-android18-boot.sh` | Phone checks: run on the phone, or with `--adb` from a PC; Android 18 / AndVM boot verifier with two-reboot and mock-adb test |
| `docs/PHONE-ONLY.md` | Use Overpulse OS with only a phone: Termux, backup, safe exit, recovery |
| `docs/FLASHING.md` | Bootloader unlock, flashing, restore steps (needs a PC) |
| `docs/ANDVM.md`, `tools/check-andvm-image.sh`, `tools/test-andvm-image.sh` | AndVM app compatibility guide, ARM64 Android 10–18 Beta GSI checker, and self-test |
| `docs/FIRST-BOOT-MODELS.md` | First-boot local model download and API key import guide (v2.6) |
| `AGENTS.md` | Project rules, including always-on AndVM compatibility |
| `docs/AOSP-BUILD.md` | Source build requirements and steps |
| `docs/OVERVIEW.md` | Public website overview, feature summary, links, and build status |
| `docs/TESTING.md` | Old/new phone test matrix and report template |
| `PROBLEMS-AND-FIXES.md` | Known issues and fixes |
