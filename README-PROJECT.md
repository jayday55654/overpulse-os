# OverPulse OS — full project archive

This archive contains:

- `overpulse-src/` — OverPulse OS source, scripts, AOSP staging files, docs, launcher, and tests.
- `overpulse-os-website/` — public static website files.
- `KingssOverPulse-Deploy-Prompt.pdf` — website deployment reference.

The full AOSP flashable system image is not included in this archive. It is not publicly released yet.
The v2.5 testing image remains available on the private GitHub release page.
Secrets, API keys, certificates, build outputs, and `.git` history are excluded.

## AndVM compatibility

OverPulse OS keeps ARM64 Android 10-17 GSI system-image structure for the
AndVM app. See `overpulse-src/docs/ANDVM.md`, `overpulse-src/AGENTS.md`, and
`overpulse-src/tools/check-andvm-image.sh`. Import `system.img` only; AndVM
does not need `vbmeta.img`.
