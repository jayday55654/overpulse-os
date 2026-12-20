# OverPulse OS

**OverPulse OS Phone HUD by Day. Desktop & Gaming Hub When Docked.**

- **Version:** v1.0 Early Build / Preview
- **Target:** ARM64 Android (AOSP target: Android 17 QPR2; v2.6 preview image: Android 18 Beta ARM64 GMS GSI)
- **Preview:** PlayHub Web/PWA Preview

## What is OverPulse OS?

OverPulse OS is a dual-mode Android experience built for the moment your phone
becomes more than a phone. OverPulse keeps a fast, isolated Phone HUD in your
hand, then switches into a full Desktop Hub with a dock, terminal, diamond app
drawer, and PlayHub gaming center when you are ready to go big.

## Key features

### 1. Dual-Mode UI (Phone HUD and Desktop Hub)

- Isolated Phone HUD mode that transforms into a full Desktop Hub.
- Desktop Hub has a 10-button dock, a floating Terminal window, and a 12-tile
  45-degree diamond app drawer with instant search and categories.
- State isolation: `phone-hud.state` / `desktop-mode.state`.
- UI gating with `data-ui-mode` (`phone-hud` / `desktop-hub`).

### 2. Samsung DeX Smart Awareness

- Automatically defers to Samsung DeX on external displays.
- Includes a `--force` override to switch into OverPulse Desktop Hub on demand.
- Config: `dex-parity.json` with `respect_samsung_dex: true` and
  `auto_enter_on_external_display: false`.

### 3. OverPulse PlayHub Gaming Center

- Unified hub with Games, Online Streaming, Steam Install, and GameHub tabs.
- Cross-device cloud sync.
- 52,000 indexed ROMs.
- Installable PWA.
- OS integration with `OVERPULSE_PLAYHUB_DIR` and
  `OVERPULSE_PLAYHUB_BUILD=1` (stages `dist/`; fails fast before writing
  stage/release files if missing).

### 4. Control Modes and Audio EQ

- Four instant performance profiles: `relaxed`, `music`, `gaming`, and
  `performance` (`control-center.json`).
- Paired with built-in audio EQ presets (`audio-eq.json`).

### 5. Resilient AI Routing (Cloud and Local)

- Failover routing across `groq -> gemini -> openrouter -> local`, while
  preserving user chains.
- Local Ultron AI probes `127.0.0.1:8080`, then falls back to `8081`.
- `NO_PROXY` / `no_proxy` loopback bypass.
- Automatic deferral during `active_workload`.
- Uses the slots and endpoint schema.

### 6. Hardened Release Pipeline

- Atomic `0644` config writes that preserve user overrides and custom keys.
- `0600` secret isolation outside staging and release bundles.
- Verified `SHA256SUMS` checksums that exclude secrets.
- Master script: `overpulse-src/overpulse-agent-master.sh` with
  `--check-only` for a read-only audit.

### 7. Native AI Screen Agent Settings (AOSP)

- Platform-signed, privileged `OverPulseAgentSettings` app for NVIDIA NIM and
  local Ultron routing.
- Saves the NVIDIA NIM API key, NIM model ID, cloud-first preference, and
  dry-run preview mode.
- Checks the key prefix, 91-character property limit, spaces, and allowed
  characters before saving or testing.
- Tests NVIDIA NIM and local Ultron (`127.0.0.1:8080`, fallback `8081`).
- Adds Clear Key and Reset Defaults actions. Reset keeps the saved API key.
- Shared constants in `config/overpulse/agent-settings.env` and the
  `/system/bin/overpulse-agent-save-key` CLI (`--status`, `--stdin`, `--clear`,
  `--self-test`).
- SELinux property policy permits system app and shell read/write access and
  SystemUI read access. Cleartext traffic is allowed only for loopback.
- Local Ultron launcher `/system/bin/overpulse-ultron-server` starts
  `llama-server` with `/data/local/ultron/model.gguf` on `127.0.0.1:8080`,
  q8_0 KV cache, `-fa on`, ngram speculative decoding, `--parallel 1`, and
  `-c 4096 -b 512 -ub 256`. Use `--print` to show the command without running
  it.
- SystemUI `UltronAgentBridge` checks allowed actions, clamps invalid
  coordinates, and supports cloud/local failover and dry-run mode.
- Staged by `overpulse-agent-settings-master.sh`, including the save-key helper,
  shared constants, and local Ultron launcher (supports `--help`).

### 8. 4D Holographic UI and Diamond App Drawer (AOSP)

- `OverPulseHoloSuite` module with a live-wallpaper-backed diamond crystal app
  drawer, 45-degree tiles, AGSL holographic shaders, gyroscope parallax, RGB
  galaxy-sparkle borders, spring paging, prism dock, search, and a draggable AI
  companion orb.
- Holographic notification cascade and a post-password setup wizard for AI
  name, style, and tint.
- AOSP source-build feature. It is not installed by user-space Termux mode or
  prebuilt image injection.

### 9. Desktop Gaming Edition (AOSP and Hub UI)

- Hub UI Desktop Mode and the privileged `com.overpulse.desktop` app.
- Top telemetry bar, quick-launch rail (Web, Files, PC Compat, Gaming HUD,
  Terminal, VM Containers), central workspace switch (Cyberpunk Tokyo and RGB
  Galaxy), searchable crystal app drawer, and floating dock (Apps, Web, Files,
  PC Compat, Gaming HUD, Terminal, Store, Settings, Trash, Power).
- Tactical Controls rail with brightness/volume, connectivity, refresh rate,
  Dolby Audio profile, local Ultron, workload lock, PC compatibility alerts,
  and schedule.
- Separate `phone-hud.state` and `desktop-mode.state` files, with
  `data-ui-mode` gating.

### 10. OverPulse Mobile Player (AOSP)

- Privileged `com.overpulse.player` app with Compose UI and a Media3 engine.
- Hardware-aware SoC decoding, adaptive refresh matching, holographic HUD,
  mobile gestures, picture-in-picture, touch lock, and track/subtitle/speed
  controls.
- MediaStore library with Continue Watching.

### 11. Gaming AI HUD and Local AI Tools

- Frosted-glass Gaming AI HUD with Controls, Performance, AI Boost, Keyboard,
  and Exit tabs.
- Live FPS/CPU/GPU/NPU and temperature readouts, sparkline, Android/PC switch,
  AI Frame Gen, DXVK shader cache, 60/90/120/144 Hz refresh, thermal profiles,
  and workload lock.
- Local Ultron advisor and ask cards with 30-second request timeouts.
- Ultron Command Center, mood lock-screen drawer, Navigation Circle gestures,
  local AI slots, snapshots, self-heal, benchmark loop, game recipes, plugin
  scanner, and config sandbox.
- PC compatibility bridge for FEX-Emu, Box64, Proton, and DInput.

### 12. First Boot, Profile Packs, and Local Hub

- Local Hub UI control center with live status, logs, telemetry, AI tab,
  Decoder tab, and local model server controls. Styling is local, with no
  external CDN dependency.
- First-boot seeding for user configs, UI fragments, AI slots, and CLI
  wrappers. Existing user files are kept.
- Profile pack export/import with validated names and atomic writes.
- Game guard handoff saves the current mode, sets the workload lock, and
  restores the saved mode when stopped.

## Download and release status

### Available now: OverPulse PlayHub Preview (Web / PWA)

Launch the live Web/PWA preview of OverPulse PlayHub. Explore the unified gaming
hub with Games, Online Streaming, Steam Install, and GameHub tabs.

**Link:** <https://ais-pre-s4ndnphutjc4qvklhksigc-431295256445.us-west2.run.app>

### OverPulse OS (ARM64) - v1.0 Coming Soon / View Source

- **Version:** v1.0 (Early Build / Preview)
- **Target:** ARM64 Android (OverPulseDesktop app / AOSP staging for Android
  14–17; agent settings target Android 17 QPR2; AndVM-compatible GSI image)
- **Release image:** Full AOSP flashable image is not publicly released yet.
- **Source:** <https://github.com/jayday55654/overpulse-os>

### Current build status

| Status | Check |
| --- | --- |
| PASS | AOSP staging passes. |
| PASS | APK compilation passes. |
| PASS | Agent Settings staging, helper self-test, and Kotlin compile check pass. |
| PASS | AndVM image compatibility check self-test passes on ARM64 Android 10–17 GSI fixtures. |
| PENDING | Full AOSP image builds are still pending. |
| PENDING | Physical DeX / emulator boot validation is still pending. |
| NOTE | Full AOSP flashable image is not publicly released yet. |

## Master script compatibility (reference)

- Agent master: `overpulse-src/overpulse-agent-master.sh` (outer repo root or
  inside `overpulse-src/`). Audit with `--check-only` (read-only).
- Agent Settings staging: `overpulse-src/overpulse-agent-settings-master.sh`
  with `--help`; env overrides `AOSP_ROOT`, `OVERPULSE_REQUIRE_SYSTEMUI`,
  `OVERPULSE_BOARD_CONFIG`, and `OVERPULSE_PRODUCT_MK`.
- Save key helper: `overpulse-src/bin/overpulse-agent-save-key` with
  `--status`, `--stdin`, `--clear`, and `--self-test`; constants live in
  `overpulse-src/config/overpulse/agent-settings.env`.
- Local Ultron server: `overpulse-src/bin/overpulse-ultron-server` with
  `--print`, `--self-test`, and `--help`; env overrides
  `OVERPULSE_ULTRON_MODEL`, `OVERPULSE_ULTRON_HOST`, `OVERPULSE_ULTRON_PORT`,
  and `OVERPULSE_ULTRON_BIN`.
- Agent properties: `persist.overpulse.nvidia_api_key`,
  `persist.overpulse.nvidia_model`, `persist.overpulse.agent_prefer_nvidia`,
  and `persist.overpulse.agent_dry_run`; SELinux type `overpulse_prop`.
- PlayHub flags: `OVERPULSE_PLAYHUB_DIR`, `OVERPULSE_PLAYHUB_BUILD=1` (stages
  `dist/`; fail-fast).
- States: `phone-hud.state` isolated from `desktop-mode.state`; `data-ui-mode`
  gating.
- Configs: `hub-manifest.json`, `dex-parity.json`, `control-center.json`,
  `audio-eq.json`.
- DeX: `respect_samsung_dex: true`,
  `auto_enter_on_external_display: false`.
- AI: `groq -> gemini -> openrouter -> local`; Ultron `127.0.0.1:8080` then
  `8081` fallback; `NO_PROXY` / `no_proxy` bypass; `active_workload` deferral.
- Security: atomic `0644` slots writes preserving custom keys; `0600` secrets
  outside staging; verified `SHA256SUMS` excluding secrets.

## Links

- **PlayHub Preview:** <https://ais-pre-s4ndnphutjc4qvklhksigc-431295256445.us-west2.run.app>
- **GitHub (source and releases):** <https://github.com/jayday55654/overpulse-os>
