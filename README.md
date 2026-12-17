# Overpulse OS for Android, v2.4.0

*Powered by the AICore engine. No root. No flashing. Just play.*

**What this is:** a complete gaming layer that runs on top of a normal, unrooted Android phone (through Termux).
It is **not** a flashable Android ROM. It never needs root, never unlocks the bootloader, never changes Android itself.
Everything lives in your own folders and can be removed with `uninstall.sh`.


## Get it from GitHub
```bash
git clone https://github.com/YOUR-USERNAME/overpulse-os.git
cd overpulse-os
bash install.sh
```
(Replace `YOUR-USERNAME` with the account that owns the repository.)

## Install (about 2 minutes)
1. Install **Termux from F-Droid or GitHub** (not the old Google Play version).
2. Copy this folder to your phone's Termux home (`~`). Do not run it from /sdcard.
3. In Termux:  `pkg install -y python curl tar`   then   `bash install.sh`
4. The installer checks the files, installs, runs the self-test, and prints what your phone can do.

PC / Linux / WSL: same steps, `bash install.sh` picks the PC edition automatically.

## Everyday use
| Do this | Command |
|---|---|
| Front page (hologram home) | `overpulse hub-ui show`  (web version: `overpulse hub-ui open`) |
| Add a game | `overpulse favs add mygame /path/to/game` |
| Play with auto-retry on crash | `overpulse autopilot mygame` |
| Check device + best graphics path | `overpulse caps-check` |
| Live stats line | `overpulse hud` |
| Storage limit 4 to 8 GB | `overpulse budget set 6` / `overpulse budget enforce` |
| Save/restore settings | `overpulse snapshot create` / `overpulse snapshot restore FILE` |
| Photos/saves/files server (trusted Wi-Fi or Tailscale only) | `overpulse cloud start --lan` |
| Problem report | `overpulse report` |

All 20 commands: hal-detect, caps-check, sys-guard, vnput-router, game-launcher, autopilot, shell, status, hud, trim, store, favs, input-profile, budget, snapshot, report, hub-ui, cloud, install-bins, selftest. Android also has cross86-info and cross86-run.

**Commands:** type `overpulse` or `aicore`, both do the same thing.

## How it keeps games smooth
The "virtual NPU" (vnput-router, 6 helpers) only runs **before** a game starts or **after** a crash in under 15 seconds. It never runs while you play. It picks safe settings (resolution scale, FPS cap, runner, thermal flags) as a trial profile: kept if the next run is clean or lasts 15 s or more, rolled back if it fails fast.

## Audit (do this, skip the million-run idea)
1. `bash install.sh` already checks file checksums and runs the self-test (22 checks).
2. Run one real game with `overpulse autopilot mygame` and read `overpulse report`.
3. After updates, run `overpulse selftest` again. That is the whole audit.

## Honest limits
This is a user-space layer. Real graphics speed comes from your phone's GPU and from Winlator / GameNative / Box64 / FEX. See `PROBLEMS-AND-FIXES.md` for what is fixed, what is advice only, and what only a real phone can prove.
