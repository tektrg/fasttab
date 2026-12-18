# Fast Tab for Mac media kit (as code)

Maintainer: Fast Tab delivery chief (pipeline). Copy and asset choice (cover text, queries, stage tabs): marketing/content chief, by editing `demo/*.json`.
Mirrors the MDLY demo pipeline (`markdown-lite-mac/marketing/demo`).

```mermaid
flowchart LR
  S[demo/stage.json + cover.json] --> A[shoot.sh: Air builds app, stages browsers, records]
  A --> R[raw/ on the VM]
  R -->|render.sh, ffmpeg| O[marketing/social/2026-12-mac-1.7/]
```

## One command

```bash
./run-all.sh                               # build main on the Air, shoot, render
./shoot.sh --dmg FastTab-1.7.1.dmg all     # shoot a released DMG instead (needs the demo hooks, main after d1a087bb)
./shoot.sh recording && ./render.sh recording   # one asset
```

| Asset | Shoot step | Output |
| --- | --- | --- |
| 3-letter jump across Safari, Edge, Brave, Chrome | `recording` | `fasttab-mac-command-bar.mp4` / `.gif` |
| Switcher with many tabs | `switcher` | `fasttab-mac-switcher.png` |
| Bar opened from a screen corner | `edge` | `fasttab-mac-edge.png` |
| Row swipe action (Copy Link) | `actions` | `fasttab-mac-actions.png` |
| 16:9 cover | (uses `switcher`) | `fasttab-mac-cover-16x9.png` |
| Reader, iPhone + Mac (optional) | `reader`, `iphone` | `fasttab-mac-reader.png`, `fasttab-mac-iphone-control.png` |

## Surgical edits

| Change | Edit | Re-run |
| --- | --- | --- |
| Cover headline/colors | `demo/cover.json` | `./render.sh cover` |
| Which letters are typed | `queries` in `demo/stage.json` (each must hit a demo tab) | `./shoot.sh recording && ./render.sh recording` |
| GIF length/trim | `recording` in `demo/stage.json` | `./render.sh recording` |
| Demo tabs in the bar | `Sources/FastTab/Demo/MacDemoData.swift` and the same URLs in `stage.json` | `./run-all.sh` |

## How it stays clean

- The app runs in demo mode (`-FastTabAppStoreDemo YES`): made-up tabs, no real browser read, no iCloud. Demo-only hooks: `-FastTabDemoScreen` (`commandbar`, `edge`, `actions`, `reader`, …) and `-FastTabDemoType "lis,rss"` (types each query, opens the top hit). Opening a tab is written to `jumps.tsv` in the demo folder; `lib/shoot-air.sh` then brings that browser forward.
- Chromium browsers run with throwaway profiles (`--user-data-dir`) and show local made-up pages (`lib/stage-server.py`, host names mapped to 127.0.0.1). Safari shows them at `127.0.0.1`.
- Every other app (terminal included) is hidden during capture and unhidden afterwards; only the browser area or the app window is captured.
- Air: refuses when the screen is locked or under 10 GB free. Raw files are deleted on the Air after the pull.

## Gotchas

- Chrome forces https on `.dev` (HSTS preload): keep demo stage hosts off `.dev`/`.app`.
- macOS `/bin/bash` is 3.2: no associative arrays in `lib/shoot-air.sh`.
- Resizing Safari needs Automation permission; without it Safari keeps its last window size.
- The released 1.7.0 DMG predates the demo hooks: shoot it only for plain stills.
