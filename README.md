# PhotoSweep

Native macOS **SwiftUI + PhotoKit** app for safely hunting, sorting, culling, transcoding, and cleaning oversized Apple Photos / iCloud Photos libraries — with Unraid `icloudpd` matching, durable session persistence, resumable per-asset execution journals, ergonomic single-key culling, and **Elgato Stream Deck +** integration.

## Cleanup Buckets
1. **RAW + JPEG Pairs** — stacked single-asset pairs and separate unstacked pairs (syncs favorite, GPS, caption, keywords, rating, and albums to surviving JPEG before moving RAW to Recently Deleted).
2. **Huge Videos** — sortable by size, bitrate, duration, resolution, and date; duplicate grouping; AVKit preview; optional **HEVC Transcode (`H`)** with archive-first safety (protects Slo-Mo, Cinematic, Spatial, HDR, Timelapse, and Screen Recordings).
3. **Large Photos** — oversized TIFF/BMP/PNG/JPEG/HEIC downscaled via `ImageIO` preserving EXIF, GPS, orientation, and color profile.
4. **Bursts** — Native Apple Bursts and Camera Rapid-Fire sequences conflated into one unified bulk decision (`Keep All`, `Keep K, Del M`, `Move & Delete Entire Burst`, `Delete Entire Burst`) with frame keeper toggling (`T`).
5. **RAW Only** — standalone RAW files (ProRAW DNG, Leica DNG, Sony ARW, Fuji RAF, Nikon NEF, etc.) convertible to 16-bit Display P3 HEIC or JPEG via `CIRAWFilter`.

## Safety & Important Real-World Disclosures
- **Official PhotoKit only** — never reads or modifies `Photos.sqlite`.
- **Zero accidental iCloud downloads during scan/browse** (`isNetworkAccessAllowed = false`).
- **Session Persistence & Resumable Journal** — decisions, burst keepers, presets, and options auto-save to `~/Library/Application Support/PhotoSweep/session.json`. Interrupted or paused runs persist `active_journal.json` so resuming never duplicates replacements or re-exports.
- **Clear Queue vs Reset All** — *Clear Queue* removes pending actions while keeping explicit **Keep** decisions; *Reset All* clears everything.
- **Recently Deleted caveat** — Apple's 30-day recovery window requires available iCloud storage quota. Over-quota accounts may purge deleted items immediately.
- **Replacement asset caveat** — Stripping stacked RAW, downscaling, RAW conversion, and HEVC transcoding create new asset UUIDs. People/Faces, Memories, Shared Albums, Smart Album rules, and `.AAE` edit stacks do not transfer.
- **Shared / Synced Library protection** — Excluded by default unless overridden in Review.
- **Unraid `icloudpd` (`auto_delete=false`)** — Existing NAS originals remain untouched while new derivatives download alongside them. Export **Move & Delete** to a dedicated folder (e.g. `/Volumes/Media/PhotoSweep-Archive`) rather than inside `icloudpd`'s download tree.
- **Live Photos** — Move & Delete exports and SHA-256 verifies `.pairedVideo` (or `.fullSizePairedVideo`) alongside the still image.

## Ergonomic Shortcuts (`?` in app)
- **Left hand:** `F` Keep · `D` Strip / Downscale / Convert / Keep Best (disabled on Videos) · `H` HEVC Transcode (Videos) · `R` Move & Delete (SHA-256 verified) · `X` Delete (entire burst in Bursts) · `S` Stage Album · `E` Clear · `Z` Undo · `T` Toggle Keeper (Burst Loupe) · `V` Fit / 100% pixel zoom
- **Right hand:** `←`/`→` or `K`/`J` Navigate · `[`/`]` or `⌥←`/`⌥→` Burst Group · `N` Next Undecided · `Space` Loupe / Play / Zoom · `G` Grid ↔ Loupe
- **Global:** `1–5` Buckets · `/` Search · `I` Inspector · `⌘↩` Review & Apply · `Esc` Blur / Close / Grid

## Elgato Stream Deck + Plugin
Install the included zero-dependency Node 24 plugin (`dev.photosweep.deck.sdPlugin`) without touching other installed plugins:

```bash
./Scripts/install-streamdeck.sh
```

| Control | Function |
|---|---|
| Key 1 (`F`) | Keep / Keep All |
| Key 2 (`D` / `H`) | Strip RAW / Downscale / Convert / Keep Best / **HEVC** (Videos) |
| Key 3 (`R`) | Move & Delete (SHA-256 verified) |
| Key 4 (`X`) | Delete (`DEL · N` on Bursts, `DEL BOTH` on RAW+JPEG) |
| Key 5 (`S` / `T`) | Stage to Album (or Toggle Keeper ★ in Burst Loupe) |
| Key 6 (`Z`) | Undo (permanent physical key w/ count badge) |
| Key 7 (`G`) | Toggle Grid ↔ Loupe |
| Key 8 (`⌘↩`) | Review & Apply (live count + reclaimable GB) |
| Dial 1 | Scrub item / burst frame · Tap: Loupe / Keeper ★ |
| Dial 2 | Switch Cleanup Bucket · Tap: Next Undecided |
| Dial 3 | Cycle Sort Order · Tap: Fit ↔ 100% Zoom (or Play/Pause) |
| Dial 4 | Min MB / Burst Group / Filter · Tap: Clear Decision |

## Unraid RTX A4000 Indexer (Optional)
Run the included read-only Docker indexer on Unraid (`10.0.0.100`) to compute cryptographic SHA-256 hashes, perceptual dHash near-duplicate clusters, and focus/face-weighted burst quality scores locally next to your NAS media:

- Strictly read-only mount on `/mnt/user/Media/Photos` (`:ro`), capped at `--cpus=8` and `--gpu-budget-mb 450`.
- Uses FP16 CUDA kernels on the RTX A4000 when free VRAM ≥ 300 MiB (clamping its memory fraction safely alongside Ollama) and automatically falls back to multi-core CPU OpenCV otherwise.
- Incremental SQLite checkpoints (`cache.sqlite`) with atomic JSON export on completion to `/mnt/user/Media/PhotoSweep-Index/unraid_index.json` (mounted at `/Volumes/Media/PhotoSweep-Index/unraid_index.json`).
- Unlocks **NAS Match · A4000 Indexed** (with indexed NAS SHA-256 digest), exact SHA-256 video duplicate grouping in **Huge Videos**, and **A4000** focus/face-weighted burst keeper ranking in **Bursts** (while also recording photo exact/near-duplicate group IDs in `unraid_index.json`).

```bash
./Scripts/deploy-unraid-a4000.sh --smoke-test   # 120-file bounded verification
./Scripts/deploy-unraid-a4000.sh --start-full   # detached incremental full run
```

## Build & Test
```bash
swift test
node --test StreamDeck/test/plugin.test.mjs
./Scripts/build-app.sh
open build/PhotoSweep.app
```

A zero-dependency static landing page (using synthetic screenshots) is available at `website/index.html`.
