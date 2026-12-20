# OverPulse OS - full project archive

This archive contains:

- `overpulse-src/` - OverPulse OS source, scripts, AOSP staging files, docs, launcher, and tests.
- `overpulse-os-website/` - public static website files.
- `KingssOverPulse-Deploy-Prompt.pdf` - website deployment reference.

The full AOSP flashable system image is not included in this archive and is
not publicly released yet. The v2.6 Beta Full OS testing image for AndVM is on
the v2.6 GitHub release:

- `overpulse-os-2.6-a18-arm64-system.img.xz`
- Size: 1,781,443,220 bytes (1698.9 MiB)
- SHA-256: `618f499dc6bf535dda50a0c032b5790a73accb034ae4193c39c5fae7ac774f2a`

Secrets, API keys, certificates, build outputs, and `.git` history are excluded.

## AndVM compatibility

OverPulse OS keeps ARM64 Android 10-17 GSI system-image structure for the
AndVM app. The v2.6 image is patched onto the official Android 18 Beta ARM64
GMS GSI (API level 37 is accepted by the checker) and imports the `system`
partition only; AndVM does not need `vbmeta.img`. See
`overpulse-src/docs/ANDVM.md`, `overpulse-src/docs/FIRST-BOOT-MODELS.md`,
`overpulse-src/AGENTS.md`, and `overpulse-src/tools/check-andvm-image.sh`.
