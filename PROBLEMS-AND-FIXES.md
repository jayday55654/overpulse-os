# Problems found vs. fixes (Overpulse OS 2.4.0, AICore engine)

Status: FIXED = code changed and covered by selftest. ADVICE = printed for you, never done automatically. OPEN = needs a real phone.

| # | Problem people hit | Source type | Status | What AICore does |
|---|---|---|---|---|
| 1 | Android 12+ kills Termux background jobs (signal 9, exit 137) | Termux issue tracker, Android docs | FIXED + ADVICE | Exit 137 never blames your settings; prints fix steps; optional ADB command shown, never run |
| 2 | Closing a game (130/143) counted as a failure | Own testing | FIXED | Trial kept, no rollback |
| 3 | Old lock file blocks launches after reboot (reused process ID) | Own testing, Termux temp survives reboot | FIXED | Lock only counts if the process is really AICore |
| 4 | `cloud stop` could kill an unrelated process | Own testing | FIXED | Checks process identity first |
| 5 | Nested `EOF` in a builder script truncated the output | Your v2.4.0 upload | FIXED | Bundle ships plain files; no nested heredocs |
| 6 | FEX binary renamed `FEXLoader` to `FEX` | FEX release notes | FIXED | Detects `FEX`; profiles still say `fex-emu` |
| 7 | Box64 0.4.4 DynaCache grows outside the budget | Box64 release notes | FIXED | Caches counted in budget; enforce clears them first |
| 8 | Turnip driver breaks non-Snapdragon phones | GameNative / Winlator notes | ADVICE | GPU class detected; Mali/Tensor told to use system driver |
| 9 | Old Google Play Termux build | Termux community | ADVICE | Tip printed |
| 10 | Scripts run from /sdcard (no execute permission) | Common Termux mistake | FIXED | Warning at start; installer copies to home |
| 11 | Windows line endings break bash | Common mistake | FIXED | Installer and selftest check |
| 12 | Storage budget outside 4 to 8 GB | Your rule | FIXED | Only 4 to 8 accepted; downloads refuse when full |
| 13 | Cloud server open to whole network, no login, read-only | Your v2.4.0 upload | FIXED | Token login, upload with size cap, traversal and symlink blocked |
| 14 | Malicious snapshot archives (paths, symlinks) | Own testing | FIXED | Refused |
| 15 | Settings injected into games | Security | FIXED | Strict allowlist, fuzz-tested |
| 16 | Heavy work during gameplay | Your rule | FIXED | trim/store/snapshot/router refuse inside a game |
| 17 | Router re-proposing settings that already failed | Own testing | FIXED | Known-bad settings remembered |
| 18 | Downloads not verified | Security | FIXED | HTTPS only, sha256 check, size and budget limits, never auto-run |
| 19 | `/tmp` does not exist on Android | Termux basics | FIXED | Uses `$PREFIX/tmp` |
| 20 | APKs and .exe cannot run inside Termux alone | Platform limit | ADVICE | Compat helper explains the right runner |
| 21 | Fragile `set -e` scripts exit silently | Shell pitfalls | FIXED | Not used; explicit error handling |
| 22 | Black screens / wrong colors on some Mali phones, per-game crashes | Winlator / driver notes | OPEN | Cannot be tested without the real phone |
| 23 | Real thermals, real FPS, real NPU access | Platform limit | OPEN | NPU hardware is not reachable without root; router is software only |
