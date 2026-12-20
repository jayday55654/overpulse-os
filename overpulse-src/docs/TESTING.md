# Test Overpulse OS on real phones (old and new)

CI checks scripts, checksums and image layout on tiny test images. It cannot
test a real phone. This page gives the test matrix, the scripts, and the
pass/fail record to fill in for each phone you try.

Run the tests on at least one **older** phone and one **newer** phone when
possible. Record real results only. If a phone fails, write the failure and
the logs in the report.

**Release status:** ready for real-device testing. Do not mark this release as
fully verified on hardware until the real-phone checks below pass on a
physical `arm64-v8a` Android 8.0+ phone.

> **Data wipe safety:** Flashing a phone from a host PC (Windows, Mac or
> Linux) with `adb`/`fastboot` needs an unlocked bootloader and erases all
> data. Back up your files first. Android emulators cannot flash a real phone.
> Only Termux user-space mode and VM apps (including AndVM) leave your main
> Android system untouched (no root, no unlock, no data wipe).

## Hardware requirements (target phone)

- 64-bit ARM phone (`arm64-v8a`). 32-bit phones are not supported.
- Android 8.0 (API 26) or newer.
- At least 2 GB RAM and 1 GB free phone storage (4 GB RAM or more is better).

## Test matrix

| Class | Example stock Android | Partition layout | How to flash | What to watch |
| --- | --- | --- | --- | --- |
| Old phone | Android 8.0-9 (API 26-28) | A-only, non-dynamic, arm64 | Fastboot `system` | Android 8 phones may not be Treble-compliant; verify the boot hook sh fallback and the boot log |
| Android 10 | API 29 | Dynamic partitions or A/B | Fastbootd `system` | `delete-logical-partition product_*`, vbmeta verification |
| Android 11-13 | API 30-33 | Dynamic partitions, A/B | Fastbootd `system` | Slot suffix (`system_a`/`system_b`), free space in `super` |
| Android 14-16 | API 34-36 | Dynamic partitions, A/B, newer GKI | Fastbootd `system` | New platform-tools `fastboot`, vbmeta/slot handling |
| Locked bootloader | Any | Any | No flashing | User-space Termux mode only |
| 32-bit phone | Android 8-9 | Non-arm64 | Not supported | `device-check.sh` stops with FAIL |

The system image is `arm64-v8a` only. A full AOSP build uses the same test
steps with the `-aosp-arm64-*` files.

## Tools used in the tests

- `adb` and `fastboot` (Android SDK Platform-Tools) on a PC, for flashing only.
- `tools/device-check.sh`: runs on the phone itself in Termux by default (no
  root, no PC). It prints `PASS`, `WARN` or `FAIL` with a `next:` line. Fails
  on a non-arm64 CPU or API below 26; warns on low RAM/storage, missing phone
  tools, or a locked bootloader. Add `--adb` to run it from a PC over adb
  before flashing.
- `tools/verify-device.sh`: runs on the phone by default, or with `--adb` from
  a PC. Checks `sys.boot_completed`, init rc, boot hook, hub UI files,
  `init.svc.overpulse`, boot log "boot hook finished", worker heartbeat in
  `bgworker.log`, graphics tier properties and SELinux denials. On a
  phone-only phone it reports the user-space install files instead.
- `tools/make-android-image.sh --zip`: bundle also contains both scripts,
  this page, `FLASHING.md` and `PHONE-ONLY.md`, so the phone test can be done
  from the unzipped bundle.
- `tools/test-make-android-image.sh`: CI test for the image builder on tiny
  ext4 images (raw, sparse, xz, non-Android reject, `--no-inject`).

## Test steps for each phone

1. **Before the flash** - on stock Android. Run on the phone in Termux (no
   PC needed):

   ```bash
   bash tools/device-check.sh --out reports/<model>-before.txt
   ```

   Or run from a PC over adb (enable USB debugging first):

   ```bash
   bash tools/device-check.sh --adb --out reports/<model>-before.txt
   ```

   Keep the report. Note the model, build ID, Android version, API level, slot,
   dynamic partitions and bootloader lock state.

2. **Flash** - follow `docs/FLASHING.md` for the phone's partition layout.
   Keep the full stock firmware ready. Flashing from a host PC (Windows, Mac
   or Linux) with `adb`/`fastboot` needs an unlocked bootloader and erases all
   data. Android emulators cannot flash a real phone.

3. **First boot** - wait up to 15 minutes. Do not interrupt the first boot.
   Run on the phone in Termux:

   ```bash
   bash tools/verify-device.sh --out reports/<model>-after.txt
   ```

   Or run from a PC over adb:

   ```bash
   bash tools/verify-device.sh --adb --out reports/<model>-after.txt
   ```

   All checks should print `PASS`. Save any `FAIL` or `WARN` lines.

4. **Manual checks** - do these on the phone and write the result:

   - [ ] Android home screen shows after the boot animation
   - [ ] Touch, screen rotation and display brightness work
   - [ ] Wi-Fi and mobile network work (vendor-dependent; note what fails)
   - [ ] Camera, sound and calls work (vendor-dependent; note what fails)
   - [ ] Settings shows the new Android version / build
   - [ ] The phone survives two normal reboots
   - [ ] Boot log shows `boot hook finished (Android sh fallback` or
         `boot hook finished`
   - [ ] Background worker log shows `[OK] Guarded background heartbeat`
   - [ ] `debug.hwui.renderer` is set (`skiagl` or `skiavk`) or record that it
         is empty
   - [ ] The Overpulse OS hub UI opens (from the installed files in Termux or
         from `/opt/overpulse-os/hub-ui/` with Python) and `GET /api/status`
         answers

5. **Collect logs if something fails**:

   ```bash
   adb shell getprop > reports/<model>-props.txt
   adb shell dmesg > reports/<model>-dmesg.txt 2>&1 || true
   adb logcat -d > reports/<model>-logcat.txt 2>&1 || true
   ```

   Also save the boot log: `adb shell cat /data/local/tmp/overpulse-boot.log`
   (run `adb root` first if the image is userdebug).

6. **Restore stock Android** after the test, so the phone is usable again.

## Phone-only (user-space) and VM app checks

Phone-only mode does not flash the phone and does not need a PC or root.

1. On stock Android, in Termux in the repo folder, run:

   ```bash
   bash tools/device-check.sh --out reports/<model>-phone-before.txt
   ```

2. Back up your files (see `docs/PHONE-ONLY.md`, Step 0), then install:

   ```bash
   bash install.sh
   bash overpulse-all-in.sh
   ```

3. Run `overpulse hal-detect`, `overpulse sys-guard` and `overpulse hub-ui show`.
   Open the Hub UI address in the phone browser and check `GET /api/status`.
4. Stop the worker and Hub UI, then run `bash uninstall.sh`. Reboot the phone
   and check that Android still starts normally. See `docs/PHONE-ONLY.md` for
   backup, safe exit and recovery steps.
5. **AndVM app check (GSI compatibility):** Install AndVM from its official
   source on an Android 11+ ARM64 phone. Import the ARM64 Overpulse OS GSI
   `system.img` (decompress `.img.xz` first; extract `system.img` from the
   fastboot bundle if needed). Select only the `system` partition. Do not
   import `vbmeta.img`. Start the VM and check that it boots, the OverPulse
   init services run, and the Hub UI / worker respond if included. Run
   `bash tools/check-andvm-image.sh <system.img>` before import and record the
   PASS output. Record the AndVM version, host phone model and Android version,
   image name/commit/SHA-256, boot result, and any log snippet. This is a VM
   compatibility test; do not count it as a real-phone flash test. See
   `docs/ANDVM.md`.
   **DroidDeck** is **not** an Android virtual machine and cannot boot Android
   system images; it runs a Linux desktop and Steam/Proton games. GPU limits
   for DroidDeck: Adreno 730 or newer for normal use; Mali, Xclipse and PowerVR
   are experimental; Adreno 710 is not supported.

## Resilience, Stress & Hardware Checks

Run these manual checks without changing core scripts. Record `PASS`, `WARN`,
or `FAIL` along with the **exact device model, Android version, and app/runner
tested** (a VM app result is not a real-phone flash result).

### Optional Hardware Acceleration (NPU / Phone APU / AMD APU / TPU)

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
  devices, but real-hardware testing is still needed.

### Network Drop & Recovery (Hub UI on `127.0.0.1`)

- [ ] **Offline start:** Turn Wi-Fi and mobile data off, then open the Hub UI
      on `127.0.0.1`. Local pages and `/api/status` should still load.
- [ ] **Mid-session drop:** Turn Wi-Fi off during a cloud AI request or a model
      download. Confirm it shows a clear error and can retry. *(If testing a
      third-party streaming app inside AndVM or DroidDeck, record it as an app
      test, not an Overpulse OS test.)*
- [ ] **Reconnect:** Turn Wi-Fi back on. Confirm the Hub UI, worker, and any
      interrupted download recover without a full reinstall.

### Hub UI Stress & Real Inputs

- [ ] **Rapid switching:** Switch Hub UI tabs rapidly, open and close the log
      panel and AI panel, and open and close the wallpaper drawer. Confirm no
      freezes, crashes, or stuck overlays.
- [ ] **Invalid inputs:** Test real invalid inputs: an empty path, a path with
      spaces, a missing `.exe` or game file, a bad Hub UI port, and a missing
      model file. Confirm clean error messages instead of crashes.
- [ ] **Display and graphics modes:** In tested apps or runners that offer
      display, windowed, fullscreen, or graphics-mode toggles, switch each mode
      and confirm the display is correct. Record visual glitches or
      mode-specific crashes as `WARN` or `FAIL` with the mode name and device
      details. Skip this check if the app or runner has no such toggle.
- [ ] **Hub UI display modes and offline styling:** Turn off Wi-Fi/mobile data
      (or block network), then load the local Hub UI. Confirm styling is local
      and inline with no CDN/Tailwind request, switch Phone View / Wide Hub
      View, rotate if supported, and check that tabs, logs, Decoder, and
      drawers stay usable. Record missing styling, visual glitches, freezes, or
      mode crashes as `WARN` or `FAIL` with the mode, screen size, and device
      details.
- [ ] **Low-power scaling (`Auto`, `Eco`, `Balanced`, `Turbo`):** In the Hub UI
      Game Hub, check Auto and manually switch each profile. In `Eco` (and on
      devices with reduced motion or low RAM/cores), confirm particles are
      reduced, backdrop blur and 3D tilt are simplified, animations stay
      lightweight, and tabs do not lag. Run `overpulse profile status` and
      record the suggested tier. Record lag, visual glitches, or crashes as
      `WARN` or `FAIL` with device RAM/CPU details.
- [ ] **Rotation & backgrounding:** Rotate the screen (if supported) and
      switch away/back from the app; verify layout and session state remain
      intact. For the Hub UI, the page should load again and the worker should
      keep running. On Android 12 and newer, Android may stop the worker in the
      background; record `WARN` with device details.

### NPU / APU / GPU checks

- [ ] **Baseline vs. offload:** Record frame pacing, visual glitches, heat and
      battery drain with optional upscaling/offload off vs. on (only on
      devices with supported drivers/hardware). Overpulse OS has no built-in
      switch now; record the app or runner name if you test an optional
      third-party feature.
- [ ] **Fallback check (`overpulse-tier-early.sh`):** On older phones or
      unsupported GPUs, confirm the early-boot graphics tier profile
      (`overpulse-tier-early.sh`) falls back gracefully without black screens
      or crashes. Record the result for that exact device; do not mark `PASS`
      before you test it.


### Decoder checks

- [ ] **Capability inspection:** Run `overpulse decoder status` and open the Hub
      UI Decoder tab. Confirm it reports `hardware_decode` (`likely` or
      `unknown`) with evidence, `software_fallback` (`available` or `limited`),
      codec hints, and the software CPU/battery/heat warning. Hardware decode
      depends on vendor codecs; Overpulse detection does not add codecs.
- [ ] **Safe probe:** Probe a short local clip with
      `overpulse decoder probe <path> auto`, then with `software` mode; also
      test the Hub Decoder probe form. Test an invalid path and unsafe input
      (`/tmp/a;id`). Confirm unsafe input is rejected, streams must start with
      `http://` or `https://`, the probe has a 10-second timeout, and no shell
      command runs. On older phones, watch heat and battery during software
      decode. Record crashes, hangs, or unsafe behavior as `FAIL`; record heavy
      heat or battery drain with software-only decode as `WARN` with device
      details.

### Game catalog and supervisor checks

- [ ] **Game scan:** Put a test `.exe` in `~/overpulse-games/` and install at
      least one game package. Run `overpulse games scan` and
      `overpulse games status`, then press "Scan Android / PC Games" in the Hub
      UI Game Hub. Confirm `~/.local/state/aicore/hub-catalog.json` is valid
      JSON and lists the Android and PC entries. Confirm a missing folder or
      missing `cmd`/`dumpsys` does not crash the scan. Test an app name with
      spaces or quotes. No root permission should be requested.
- [ ] **Crash supervisor:** Run
      `overpulse supervise --max 2 --window 60 --delay 0 sh -c 'exit 7'` and
      confirm it exits with code 7 after 3 runs (one start plus two restarts)
      and writes "Too many crashes" in
      `~/.local/state/aicore/supervisor.log`. Confirm a command that exits 0
      stops immediately and is not restarted.

### Offline-first and local-sync checks (optional apps)

Any built-in or optional utility should use local-first storage with a sync
queue when Wi-Fi or internet returns (or local Wi-Fi transfer such as
LocalSend), show clear offline/sync indicators, and handle conflicts without
losing local edits. Do not overwrite core OS checks when adding optional app
bundles.

- [ ] **Local edit offline:** Turn Wi-Fi off, make an edit in an optional
      utility, and check that it saves locally and shows an offline or
      pending-sync indicator.
- [ ] **Sync queue:** Turn Wi-Fi back on and confirm the edit syncs or stays
      queued with a clear status.
- [ ] **Conflict handling:** Change the same item on two devices, sync both,
      and confirm both edits are kept or the user is asked. No local edit
      should be lost.

### Extra repo stress checks

- [ ] **Low storage:** Fill phone storage to under 500 MB free, then run
      `bash tools/device-check.sh`. It should print a `WARN` with a `next:`
      step.
- [ ] **Reboot after install:** Reboot the phone. The worker and boot hook must
      not break Android startup.
- [ ] **Uninstall and restore:** Run `bash uninstall.sh`, reboot, and confirm
      the phone is normal. Restore your backup with `docs/PHONE-ONLY.md`.

## Test report template

Copy this table into an issue or a file under `reports/` for each phone:

```markdown
## Overpulse OS hardware test report

- Model / codename:
- Stock build ID and Android version (before flash):
- Image tested: (GSI `overpulse-os-2.6-a18-arm64-system.img.xz` or AOSP `overpulse-os-2.5-aosp-arm64-system.img`, commit/tag):
- Partition layout: A-only / A/B, dynamic: yes/no, slot used:
- Bootloader unlock method:
- Flash method: bootloader / fastbootd / Termux only

| Check | Result | Notes / logs |
| --- | --- | --- |
| Android boots | PASS / FAIL | |
| Boot hook finished | PASS / FAIL | |
| Worker heartbeat | PASS / FAIL | |
| Tier properties | PASS / FAIL / empty | |
| Wi-Fi | PASS / FAIL / n/a | |
| Mobile network | PASS / FAIL / n/a | |
| Camera | PASS / FAIL / n/a | |
| Sound | PASS / FAIL / n/a | |
| Two reboots | PASS / FAIL | |
| Hub UI /api/status | PASS / FAIL | |
| Hub UI offline styling / display modes | PASS / WARN / FAIL | |
| Low-power scaling Auto/Eco/Balanced/Turbo | PASS / WARN / FAIL | |
| Decoder capability + safe probe | PASS / WARN / FAIL | |
| Launcher on Android 18 / AndVM (visible HOME, no black screen) | PASS / FAIL | |
| Spring animations, reduced motion, 60/120 Hz smoothness | PASS / WARN / FAIL |
| `overpulse-fetch-models.sh --check` / `--dry-run` | PASS / FAIL | |
| Local GGUF model download, resume, and SHA-256 | PASS / WARN / FAIL | |
| `overpulse-agent-save-key --stdin` + status | PASS / WARN / FAIL | |

Notes, SELinux denials (`dmesg | grep avc`), boot time:
```

## Known risks on real phones

- **SELinux:** production images run in Enforcing mode. A root shell service
  started by init may be denied. Check `adb shell dmesg | grep avc` and report
  it. Do not turn off SELinux on a phone you use daily.
- **Older phones:** Project Treble started with Android 8 (API 26), but custom
  GSIs are only guaranteed on phones that launched with Android 9 (API 28+) or
  newer. Some old phones boot; some do not. Use the boot log to see where it
  stops.
- **Android version gap:** a system image newer than the vendor partition can
  fail on some phones. The GSI image should match or stay close to the stock
  Android version.
- **Storage:** the system image may be larger than the phone's stock system
  partition. On dynamic partitions, delete `product_a`/`product_b` as shown in
  `docs/FLASHING.md`.
- **vbmeta / AVB:** if the bootloader rejects the image, check the vbmeta
  step. Some phones also have `vbmeta_system` or `vbmeta_vendor`.
- **AOSP generic build:** no Google apps, no phone-specific kernel or vendor
  fixes. Telephony, camera and GPU features depend on the stock vendor
  partition. A phone-specific full build needs a device tree and vendor blobs
  (`docs/AOSP-BUILD.md`).
- **No hardware test in CI:** GitHub-hosted CI cannot boot a phone. The test
  matrix above must be run on real hardware after each image change.
