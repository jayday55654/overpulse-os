# OverPulse PlayHub Website

Static website for **OverPulse PlayHub** and **OverPulse OS** — the PlayHub gaming
center, the OS feature guide, the Store preview, the System Reference, and the
AI Agent Settings guide.

## Pages

- `index.html` — Home: PlayHub tabs, OS release summary, and project links
- `features.html` — PlayHub and the twelve OverPulse OS feature areas
- `store.html` — Coins, Creators & Partners preview: free games, marked support
  prices, local demo wallet, partner application generator, payout checklist
- `store.js` — Local demo wallet + partner application generator (no network,
  no payments)
- `reference.html` — Full master-script, command, config, and release reference
- `agent-settings.html` — AI Agent Settings / Ultron bridge guide
- `download.html` — Download details, PlayHub preview, and release status
- `playhub/index.html` — Public interactive PlayHub preview (four tabs, local only, no keys or network calls)
- `404.html` — Not-found page
- `styles.css` — Shared styles
- `assets/logo.svg`, `assets/favicon.svg` — Brand icons
  (root `logo.svg` and `favicon.svg` remain for old links)
- `OverPulse-OS.pdf` — Printable two-page OS overview
- `OverPulse-Deploy-Prompt.pdf` — Deployment master prompt for an AI agent
- `robots.txt` — Crawl rules + sitemap pointer
- `sitemap.xml` — Search-engine sitemap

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
Hub. The public PlayHub preview is live at
https://jayday55654.github.io/overpulse-os-website-/playhub/ and switches
through Games, Online Streaming, Steam Install, and GameHub with no keys or
network calls.

The Store page is a demo preview. Games are free; demo coins are stored only
in the browser, no real payments are processed, and no payouts are live.

## Links

- Source: https://github.com/jayday55654/overpulse-os
- v2.6 release: https://github.com/jayday55654/overpulse-os/releases/tag/v2.6
- v2.6 AndVM image: https://github.com/jayday55654/overpulse-os/releases/download/v2.6/overpulse-os-2.6-a18-arm64-system.img.xz
- Live website: https://jayday55654.github.io/overpulse-os-website-/
- PlayHub preview: https://jayday55654.github.io/overpulse-os-website-/playhub/

This repository contains only the static website. It does not contain API keys, secrets, certificates, or build outputs.
