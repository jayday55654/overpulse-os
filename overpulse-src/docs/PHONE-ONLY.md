# Use Overpulse OS with only your phone (no PC)

This guide is for a general user who has only an Android phone. You do not
need a PC, a USB cable, a root account or an unlocked bootloader.

Phone-only setup uses **Termux**, a free terminal app for Android. Overpulse OS
runs in your Termux home folder (`$HOME`). It does not change the Android
system partition, the bootloader or any system file.

## What you can do on the phone alone

- Check your phone with `tools/device-check.sh`.
- Install and run Overpulse OS in user-space mode (`install.sh`).
- Install the Hub UI, launcher and router (`overpulse-all-in.sh`).
- Start and stop the guarded background worker.
- Back up your Overpulse files, remove the install and return to normal.

## What still needs a PC or root

- **Flashing a system image (`docs/FLASHING.md`, fastboot):** this needs a PC
  with `adb` and `fastboot`, an unlocked bootloader and a USB cable. A normal
  phone-only setup cannot do it.
- **Building a system image from AOSP source (`docs/AOSP-BUILD.md`):** this
  needs a Linux PC or build server with about 250 GB free disk and 32 GB RAM.
  Do not try it on a phone.
- **Reading some logs:** on Android 10 and newer, apps may not read
  `/data/local/tmp` or `dmesg`. A PC with `adb` can read them if needed.

The rest of this guide is the phone-only path.

## Step 0: Back up your phone first

Do this before you install anything. It takes a few minutes and keeps your
data safe.

1. **Phone data:** open **Settings > System > Backup** (or **Settings >
   Google > Backup**) and run a backup. Copy photos, videos and documents to an
   SD card or the cloud.
2. **Write down your Android details:** open **Settings > About phone** and
   note the model, Android version and build number. You can also save them
   with the check script in Step 3.
3. **Back up old Overpulse files (only if you installed them before):** open
   Termux and run:

   ```bash
   termux-setup-storage
   cd ~
   tar -czf ~/storage/downloads/overpulse-backup-$(date +%F).tgz \
     $(ls -d .config/overpulse .local/share/aicore .aicore overpulse-worker 2>/dev/null)
   ```

   This saves your settings, local models and worker files to the phone's
   Downloads folder. Copy that file to an SD card or the cloud too.

## Step 1: Install Termux

1. Install **Termux** from F-Droid or the official Termux GitHub releases.
   Do not use the old Play Store version.
2. Optional: install **Termux:Boot** (same source) if you want the guard worker
   to start after a reboot.
3. Open Termux and update its packages:

   ```bash
   pkg update && pkg upgrade -y
   pkg install -y bash git unzip curl python tmux
   ```

4. Give Termux access to your Downloads folder (needed to open a zip you
   downloaded with the phone browser):

   ```bash
   termux-setup-storage
   ```

   Android shows a permission prompt. Tap **Allow**.

**Termux and Android limits:**

- Termux works on Android 7.0 and newer. Overpulse OS needs Android 8.0
  (API 26) or newer. Android 9 (API 28) or newer is best.
- The phone must be 64-bit ARM (`arm64-v8a`). A 32-bit phone cannot run it.
- At least 2 GB RAM is needed. 4 GB or more is better.
- Keep at least 1 GB free in phone storage.
- On Android 11 and newer, Termux can read shared storage (Downloads,
  Pictures) only after `termux-setup-storage`.
- On Android 12 and newer, Android may stop background work when memory is
  low. Keep one heavy task at a time.
- To let the background worker run, allow Termux battery use:
  **Settings > Apps > Termux > Battery > Unrestricted**. On Android 13 and
  newer, allow Termux notifications when Android asks.
- Termux has no root. Phone-only mode does not need root. Do not root your
  phone for this guide.

## Step 2: Put the Overpulse OS files on the phone

Pick one way:

**Way A: download a zip in the phone browser**

1. Open the GitHub page for `jayday55654/overpulse-os` in the phone browser.
2. Download the repo zip (`Code > Download ZIP`) or a release bundle that has
   the scripts.
3. In Termux:

   ```bash
   cd ~/storage/downloads
   unzip overpulse-os-main.zip -d ~/overpulse-os
   cd ~/overpulse-os
   ```

   Change the zip file name to the one you downloaded.

**Way B: clone with git in Termux**

```bash
cd ~
git clone https://github.com/jayday55654/overpulse-os.git
cd overpulse-os
```

The repo is private. Use your GitHub sign-in if git asks for a username and
token.

Do not run the scripts from `~/storage/downloads` or `~/storage/shared`.
Android blocks execute permission there. Always copy them to `~` first, as
shown above.

## Step 3: Check the phone (no PC, no root)

In the repo folder in Termux, run:

```bash
bash tools/device-check.sh --out ~/device-report.txt
```

The script reads only phone facts. It prints `PASS`, `WARN` or `FAIL` for each
check, with a `next:` line that tells you what to do.

- Fix every `FAIL` line before you go on.
- Read every `WARN` line and follow its `next:` step if you can.
- The report is saved in `~/device-report.txt` if you need to share it.

The same script can also check a phone from a PC over USB (not needed here):
`bash tools/device-check.sh --adb`.

## Step 4: Install Overpulse OS in Termux

From the repo folder:

**Basic install:**

```bash
bash install.sh
```

**Full install (Hub UI, launcher and router):**

```bash
bash overpulse-all-in.sh
```

Then open a new Termux session (or add the path) and try the commands:

```bash
export PATH="$HOME/bin:$PATH"
overpulse hal-detect
overpulse sys-guard
overpulse hud
overpulse hub-ui show
```

`overpulse hub-ui show` prints the local Hub UI address (usually
`http://127.0.0.1:8765`). Open that address in the phone browser. Only your
phone can open it.

To check the install later:

```bash
bash tools/verify-device.sh --out ~/verify-report.txt
```

## Optional: other apps (AndVM, DroidDeck)

These apps are not part of Overpulse OS. Install them only from their official
source. Do not install unknown APKs. Keep these limits in mind:

- **AndVM** runs supported ARM64 Android 10–17 GSI images as a virtual machine
  on a phone. Overpulse OS is built for AndVM compatibility: import the ARM64
  `system.img` (decompress `.img.xz` first; extract it from the fastboot bundle
  if needed). AndVM does not need `vbmeta.img`. It needs a lot of RAM and free
  storage, and the host AndVM app needs Android 11 or newer on an ARM64 phone.
  It does not unlock the bootloader and does not change your main Android
  system. See [ANDVM.md](ANDVM.md).
- **DroidDeck** is **not** an Android virtual machine and cannot boot Android
  system images. It runs a Linux desktop and Steam/Proton games on Android.
  GPU limits: Adreno 730 or newer for normal use; Mali, Xclipse and PowerVR
  are experimental; Adreno 710 is not supported. It needs several GB of free
  storage.

These apps follow their own permissions and Android version limits. They do
not unlock the bootloader and do not let a locked phone flash a system image.
Do not build AOSP on a phone, even in a container. Use a PC for that.

Phone-only mode with Termux is simpler and does not need these apps.

## Safe exit: stop Overpulse OS

You can stop it at any time. Nothing on the Android system is changed.

1. Stop the background worker:

   ```bash
   tmux kill-session -t bgworker 2>/dev/null || true
   termux-wake-unlock 2>/dev/null || true
   ```

2. Stop the Hub UI if it is running in the background:

   ```bash
   pkill -f "$HOME/overpulse-worker/hub-ui/server.py" 2>/dev/null || true
   ```

   If the Hub UI runs in the foreground in Termux, press `CTRL+C` instead.

3. Close Termux: pull down the Android notification shade and tap **Exit** in
   the Termux notification. Or open **Settings > Apps > Termux > Force stop**.

Your phone returns to its normal state. Reboot the phone if anything seems
stuck.

## Remove Overpulse OS from the phone

1. From the repo folder, run the uninstaller:

   ```bash
   bash uninstall.sh
   ```

   It removes the Overpulse commands, the worker, the boot hook and
   `~/.aicore`. It never touches Android system files.
   If you used cloud files in `~/.aicore/cloud`, it asks first. Type `YES` to
   delete them, or anything else to keep them.
2. Optional: delete the repo folder:

   ```bash
   rm -rf ~/overpulse-os
   ```

3. Optional: remove Termux itself. Uninstall the Termux app in Android
   **Settings > Apps**, or open **Settings > Apps > Termux > Storage > Clear
   storage**. This deletes everything in the Termux home folder, including
   all Overpulse files. Also uninstall Termux:Boot or Termux:Widget if you
   installed them.

## Recovery: if a step fails

Phone-only mode writes only inside Termux's home folder. It cannot stop the
phone from starting normally. If something goes wrong:

1. **Phone feels slow, hot or noisy:** stop the background worker and Hub UI
   (see "Safe exit"), then force stop Termux in **Settings > Apps > Termux >
   Force stop**. Reboot the phone if needed.
2. **Install stopped halfway:** run `bash install.sh` again from the repo
   folder. If it still fails, run `bash uninstall.sh` to remove the partial
   install, reboot the phone, then try again.
3. **`overpulse` command is not found:** open a new Termux session, or run:

   ```bash
   export PATH="$HOME/bin:$PATH"
   ```

   Then run `bash tools/verify-device.sh` to see which files are missing.
4. **Hub UI does not open:** make sure `overpulse-all-in.sh` finished. Run
   `overpulse hub-ui show` again, or repair with:

   ```bash
   bash overpulse-auto-repair.sh
   ```

5. **Restore your old Overpulse files:** if you made a backup in Step 0, run:

   ```bash
   cd ~
   tar -xzf ~/storage/downloads/overpulse-backup-YYYY-MM-DD.tgz
   ```

   Replace the date with your backup file name. For phone data, use the
   Android backup in **Settings > System > Backup**.
6. **Remove everything and start again:** run `bash uninstall.sh`, uninstall
   Termux (or clear its storage), reboot the phone, and start again from
   Step 1.
7. **You flashed a system image earlier (with a PC):** phone-only steps cannot
   fix a system image. Restore stock Android with the steps in
   `docs/FLASHING.md`.

If you still have a problem, keep the outputs of `device-check.sh` and
`verify-device.sh`. They show the phone model, Android version and the failed
check.
