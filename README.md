[![PhotoSweep showing smart batch suggestions, File Provenance, Related Versions, a 612 MB uncompressed TIFF, and a live bottom-left RTX A4000 indexer progress bar.](website/assets/shot-large-photos.png)](https://rohanpandula.github.io/photosweep/)

**PhotoSweep cleans oversized Apple Photos and iCloud Photos libraries on macOS without touching `Photos.sqlite`.** It groups RAW pairs, huge videos, uncompressed TIFFs, bursts, and standalone RAW files into five buckets, suggests safe batches, and verifies every archive export with SHA-256 before deleting anything.

**[Interactive landing page →](https://rohanpandula.github.io/photosweep/)** · [Try demo mode](#try-demo-mode) · [What gets reclaimed](#what-gets-reclaimed) · [Before you apply](#before-you-apply) · [Build and run](#build-and-run)

## Try demo mode

After building the app, run:

```sh
open build/PhotoSweep.app --args --demo
```

Open **Large Photos** and click **Select** on **Extreme TIFF / Uncompressed** to select the 612 MB 16-bit TIFF alongside the other oversized files. Toggle extra items with `⌘+Click` or a range with `⇧+Click`, press `⌘A` to select everything visible, or hit `Esc` to clear the selection. Queue a batch action and press `Z` to undo the whole batch in one step.

Demo mode uses synthetic data from `MockLibraryGenerator` and never reads or modifies your Apple Photos library.

## What gets reclaimed

PhotoSweep scans what is already on disk, sorts items into five cleanup buckets, and surfaces suggested batches from the currently filtered view.

| What PhotoSweep finds | Suggested action |
| --- | --- |
| Extreme TIFF / Uncompressed (for example, a 612 MB 16-bit TIFF or 134 MB TIF; Live Photos and favorites excluded) | Downscale via `ImageIO` |
| Exact duplicate videos (`sha:` match from the optional Unraid index, keeping one copy) | Delete extra copies |
| Metadata duplicate video candidates (no SHA-256 match, keeping one copy) | Stage to album for review |
| HEVC Easy Wins (excludes Slo-Mo favorites, screen recordings, and edited Cinematic clips) | Transcode to HEVC |
| Large screen recordings | Move & Delete (archive first) |
| Native Apple Bursts with auto-picks and A4000-ranked rapid-fire sequences | Keep best, delete the rest |

The test cases behind these rules live in [`Tests/PhotoSweepCoreTests/SmartBatchTests.swift`](Tests/PhotoSweepCoreTests/SmartBatchTests.swift).

- RAW + JPEG pairs handle both stacked single-asset pairs and separate files. For separate pairs, PhotoSweep syncs favorites, GPS, captions, keywords, ratings, and albums to the surviving JPEG before moving the RAW to Recently Deleted.
- Huge videos sort by size, bitrate, duration, resolution, or date and play inline with AVKit. HDR, Dolby Vision, Cinematic, Slo-Mo, Spatial, Timelapse, and edited clips stay protected from automatic HEVC suggestions.
- Large photos downscale through `ImageIO` with EXIF, GPS, upright orientation, and color profiles intact. The Inspector shows a **File Provenance** card with bit depth, color model, compression (such as `16-bit RGB` and `Uncompressed`), editor software tag, and color profile, so you can tell why a file is hundreds of megabytes before resizing it.
- Related versions link nearby captures of the same shot (for example, a 612 MB TIFF and an edited JPEG) using a time-indexed sibling lookup. Click **Compare Side by Side** in the Inspector to inspect both versions together in the loupe before deleting either copy.
- Bursts fold native Apple Bursts and camera rapid-fire sequences into one decision per group. Toggle individual keepers with `T` in the loupe before deciding on the whole burst.
- Standalone RAW files (ProRAW DNG, Leica DNG, Sony ARW, Fuji RAF, Nikon NEF, and similar formats) convert to 16-bit Display P3 HEIC or JPEG through `CIRAWFilter`.

Multi-selection works in every grid: `⌘+Click` toggles items, `⇧+Click` selects a range, `⌘A` selects all visible items, `Esc` clears the selection, and `Z` reverts an entire batch decision as one undo entry. The batch inspector totals reclaimable space for your current selection and shows how many selected items have all resources matched on your NAS.

<p align="center">
  <img src="website/assets/shot-raw-jpeg.png" width="32%" alt="RAW and JPEG pairs grid with savings bars and inspector">
  <img src="website/assets/shot-sibling-compare.png" width="32%" alt="Side-by-side sibling compare loupe with a 612 MB TIFF and its related JPEG">
  <img src="website/assets/shot-bursts.png" width="32%" alt="Burst loupe with frame-by-frame filmstrip">
</p>

<p align="center"><sub>Synthetic screenshots · <a href="website/assets/shot-loupe.png">RAW + JPEG loupe</a> · <a href="website/assets/shot-videos.png">Huge videos</a> · <a href="website/assets/shot-batches.png">Smart batches</a> · <a href="website/assets/shot-server-warm.png">Unraid server warm</a> · <a href="website/assets/shot-review.png">Review and apply</a> · <a href="website/assets/shot-shortcuts.png">Shortcuts sheet</a></sub></p>

## Cull without leaving the home row

Left-hand keys decide; right-hand keys move. Press `?` inside the app for the full sheet.

- Left hand: `F` Keep, `D` Strip RAW / Downscale / Convert / Keep Best (disabled on Videos), `H` HEVC transcode (Videos), `R` Move & Delete, `X` Delete (entire burst in Bursts), `S` Stage album, `E` Clear, `Z` Undo, `T` Toggle keeper in Burst Loupe, `V` Fit or 100% pixel zoom.
- Right hand: `←`/`→` or `K`/`J` Navigate, `[`/`]` or `⌥←`/`⌥→` Burst group, `N` Next undecided, `Space` Loupe / Play / Zoom, `G` Grid or Loupe.
- Global: `1` through `5` Switch buckets, `/` Search, `I` Inspector, `⌘A` Select all visible in grid, `⌘↩` Review & Apply, `Esc` Clear selection / blur / close / back to grid.

For hardware culling, install the included zero-dependency Node 24 plugin (`dev.photosweep.deck.sdPlugin`) for Elgato Stream Deck +. The script updates only that plugin folder and leaves your other plugins alone.

```sh
./Scripts/install-streamdeck.sh
```

| Control | Function |
| --- | --- |
| Key 1 (`F`) | Keep or Keep All |
| Key 2 (`D` / `H`) | Strip RAW, Downscale, Convert, Keep Best, or HEVC on Videos |
| Key 3 (`R`) | Move & Delete (SHA-256 verified) |
| Key 4 (`X`) | Delete (`DEL · N` on Bursts, `DEL BOTH` on RAW + JPEG) |
| Key 5 (`S` / `T`) | Stage to album, or Toggle Keeper in Burst Loupe |
| Key 6 (`Z`) | Undo with queue count badge |
| Key 7 (`G`) | Toggle Grid and Loupe |
| Key 8 (`⌘↩`) | Review & Apply with live count and reclaimable GB |
| Dial 1 | Scrub item or burst frame; press for Loupe or Keeper |
| Dial 2 | Switch cleanup bucket; press for Next undecided |
| Dial 3 | Cycle sort order; press for Fit / 100% zoom or Play / Pause |
| Dial 4 | Min MB, Burst Group, or filter; press to clear decision |

## Before you apply

PhotoSweep uses official PhotoKit APIs only and never reads or edits `Photos.sqlite`. Scanning and browsing pass `isNetworkAccessAllowed = false` so they trigger zero iCloud downloads.

- Move & Delete writes each file atomically (`.tmp` then rename) and verifies a full SHA-256 hash before removing the Photos asset. Live Photos require both the still image and `.pairedVideo` (or `.fullSizePairedVideo`).
- Decisions, burst keepers, presets, and options auto-save to `~/Library/Application Support/PhotoSweep/session.json`. Active apply runs write `active_journal.json` per asset so resuming after a pause or crash skips already finished exports and replacements.
- Clear Queue removes pending actions while keeping explicit Keep decisions. Reset All clears Keeps as well. PhotoSweep runs a local disk space preflight before applying.
- Recently Deleted holds items for 30 days only when your iCloud account has free quota. Over-quota accounts may purge deleted items right away, so archive first.
- Stripping a stacked RAW, downscaling, converting RAW, and HEVC transcoding create replacement assets with new UUIDs. People, Memories, Shared Albums, Smart Album rules, and `.AAE` edit stacks do not transfer to the replacement.
- Shared and Synced Libraries stay excluded by default unless you override them in Review.
- If you run `icloudpd` with `auto_delete=false` on Unraid, originals remain on the NAS while new derivatives download alongside them. Point Move & Delete to a separate archive folder (such as `/Volumes/Media/PhotoSweep-Archive`) outside the `icloudpd` download tree.

## Optional Unraid GPU indexer and preview server

If your photos also live on an Unraid NAS, two optional Docker containers run alongside that read-only photo share:

- The GPU indexer computes SHA-256 hashes, perceptual dHash near-duplicate clusters, and focus/face-weighted burst scores. It mounts `/mnt/user/Media/Photos` read-only, caps CPU at `--cpus=8`, limits GPU memory to `--gpu-budget-mb 450` in FP16 so it runs alongside Ollama (falling back to multi-core CPU OpenCV when free VRAM drops below 300 MiB), checkpoints incrementally to SQLite, and writes `unraid_index.json` atomically to `/mnt/user/Media/PhotoSweep-Index/unraid_index.json`. It also writes `progress.json` during each run.
- In PhotoSweep, the indexer enables **NAS Match · A4000 Indexed** (showing the indexed NAS SHA-256 digest without claiming a live PhotoKit byte hash comparison), exact SHA-256 video duplicate grouping in Huge Videos, and A4000 burst keeper ranking in Bursts.
- The preview and provenance server (`photosweep-media-server` on port `8791`) caches canonical `640px` thumbnails and lazy EXIF/TIFF provenance headers on Unraid SSD so your Mac SSD stays clean. Clients fetch images with `Cache-Control: no-store` over an ephemeral `URLSession` with zero disk cache.
- While the server is configured, a startup warm banner (with an optional `Auto-warm on launch` toggle and Sidebar **Preview Server** controls) lets you pre-warm thumbnails on Unraid SSD.
- A live tracker bar pinned to the bottom left of the sidebar polls `/indexer/status` to show progress, throughput, and ETA while the GPU indexer runs, and refreshes index status automatically when it finishes.

```sh
UNRAID_HOST=root@unraid.local ./Scripts/deploy-unraid-a4000.sh --smoke-test
UNRAID_HOST=root@unraid.local ./Scripts/deploy-unraid-a4000.sh --start-full
UNRAID_HOST=root@unraid.local ./Scripts/deploy-unraid-media-server.sh
```

## Build and run

Requirements: macOS 14 or newer and Xcode's Swift 6 toolchain.

```sh
git clone https://github.com/rohanpandula/photosweep.git
cd photosweep
swift test
node --test StreamDeck/test/plugin.test.mjs
./Scripts/build-app.sh
open build/PhotoSweep.app
```

To try the app without touching your library, append `--args --demo` to the `open` command. The static landing page lives in [`website/`](website/) and deploys automatically to GitHub Pages on pushes to `main`.

PhotoSweep is an independent project unaffiliated with Apple or Elgato. Savings figures in the app and on the landing page are estimates; actual sizes depend on source formats, presets, and kept frames.
