# Test Overpulse OS on real phones (old and new)

CI checks scripts, checksums and image layout on tiny test images. It cannot
test a real phone. This page gives the test matrix, the scripts, and the
pass/fail record to fill in for each phone you try.

Run the tests on at least one **older** phone and one **newer** phone when
possible. Record real results only. If a phone fails, write the failure and
the logs in the report.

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

- `adb` and `fastboot` (Android SDK Platform-Tools) on a PC.
- `tools/device-check.sh`: runs on the PC, reads phone facts over adb before
  flashing. Fails on a non-arm64 CPU or API below 26; warns on a locked
  bootloader, missing Treble, or low RAM/storage.
- `tools/verify-device.sh`: runs on the PC after the phone boots. Checks
  `sys.boot_completed`, init rc, boot hook, hub UI files, `init.svc.overpulse`,
  boot log "boot hook finished", worker heartbeat in `bgworker.log`, graphics
  tier properties and SELinux denials.
- `tools/make-android-image.sh --zip`: bundle also contains both scripts and
  this page, so the phone test can be done from the unzipped bundle.
- `tools/test-make-android-image.sh`: CI test for the image builder on tiny
  ext4 images (raw, sparse, xz, non-Android reject, `--no-inject`).

## Test steps for each phone

1. **Before the flash** - on stock Android, with USB debugging on:

   ```bash
   bash tools/device-check.sh --out reports/<model>-before.txt
   ```

   Keep the report. Note the model, build ID, Android version, API level, slot,
   dynamic partitions and bootloader lock state.

2. **Flash** - follow `docs/FLASHING.md` for the phone's partition layout.
   Keep the full stock firmware ready.

3. **First boot** - wait up to 15 minutes. Do not interrupt the first boot.
   Connect USB and run:

   ```bash
   bash tools/verify-device.sh --out reports/<model>-after.txt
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

## Test report template

Copy this table into an issue or a file under `reports/` for each phone:

```markdown
## Overpulse OS hardware test report

- Model / codename:
- Stock build ID and Android version (before flash):
- Image tested: (GSI `overpulse-os-2.5-arm64-system.img` or AOSP `overpulse-os-2.5-aosp-arm64-system.img`, commit/tag):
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
