# OverPulse OS Website

Static website for **OverPulse OS** — Phone HUD by day, Desktop and Gaming Hub when docked.

## Pages

- `index.html` — product overview and entry point
- `features.html` — full feature guide
- `agent-settings.html` — native AI screen agent settings
- `download.html` — preview links, source, PDF overview, and release status
- `404.html` — not-found page
- `OverPulse-OS.pdf` — printable two-page project overview

## Local preview

No build step is needed. Open `index.html` directly, or run:

```bash
python3 -m http.server 8000
```

Then open `http://localhost:8000/`.

## Release status

The OverPulse OS v2.6 Beta Full OS image for AndVM is available now:
`overpulse-os-2.6-a18-arm64-system.img.xz` on the v2.6 GitHub release
(Android 18 Beta ARM64 GMS GSI system image, `system` partition only, no
`vbmeta`). The full AOSP flashable image is not publicly released yet.
OverPulse PlayHub is included in the v2.6 image as an app and in the Desktop
Hub. The standalone PlayHub Web/PWA preview link is not reachable at this
time.

## Links

- Source: https://github.com/jayday55654/overpulse-os
- v2.6 release: https://github.com/jayday55654/overpulse-os/releases/tag/v2.6
- v2.6 AndVM image: https://github.com/jayday55654/overpulse-os/releases/download/v2.6/overpulse-os-2.6-a18-arm64-system.img.xz
- Live website: https://jayday55654.github.io/overpulse-os-website-/

This repository contains only the static website. It does not contain API keys, secrets, certificates, or build outputs.
