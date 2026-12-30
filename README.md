# PhotoSweep

Native macOS **SwiftUI + PhotoKit** studio for auditing, sorting, culling, and safely cleaning a large Apple Photos / iCloud Photos library—with optional read-only Unraid `icloudpd` backup verification.

## What PhotoSweep Finds

1. **RAW + JPEG Pairs** — both **Stacked** single-asset pairs and **Separate** unstacked pairs (`.ARW`, `.RAF`, `.DNG`, `.3FR`, `.CR2`, `.CR3`, `.NEF`, and more). Separate pairs require stem + timestamp proximity (never stem alone, preventing camera counter rollover bugs).
2. **Huge Videos** — sortable by size, bitrate, duration, resolution, and date; duplicate video grouping; inline `AVKit` preview (local-first with NAS fallback); optional SHA-256 verified archive export.
3. **Large Photos (Downscalable)** — oversized `.JPG`, `.TIF`, `.BMP`, `.PNG`, `.HEIC` and high-MP photos. Downscales/re-encodes via `ImageIO` to HEIC or JPEG while preserving EXIF, GPS, color profile, orientation (normalizing rotated EXIF to prevent double-rotation), favorite, caption, keywords, rating, and user album memberships.
4. **Bursts** — both **Native Apple Bursts** (`smartAlbumBursts` with `autoPick`/`userPick`) and **Camera Rapid-Fire Sequences** clustered by capture-time gap and matching aspect ratio, with a dedicated Burst Strip + Loupe Culler and one-click **Keep Picked & Delete Rest**.
5. **RAW Only** — standalone RAW assets with no JPEG pair (e.g. Apple ProRAW `.DNG`, Leica `.DNG`, Sony `.ARW`, Fujifilm `.RAF`, Hasselblad `.3FR`, Nikon `.NEF`), grouped into **DNG / ProRAW** and **Camera RAW**. Converts natively via Apple's `CoreImage.CIRAWFilter` pipeline to HEIC or JPEG (preserving EXIF, GPS, color profile, dates, and albums) or deletes directly so you can remove **all** RAW files from Apple Photos.

## Build & Run

```bash
./Scripts/build-app.sh
open build/PhotoSweep.app
```

For safe exploration with synthetic data only (never touches Apple Photos):

```bash
./build/PhotoSweep.app/Contents/MacOS/PhotoSweepApp --demo
```

Run tests:

```bash
swift test
```

## Keyboard Culling Shortcuts (Zero Wrist Travel)

**Left hand rests on home row (`F D S X E Z W V`); right hand navigates (`← → J K [ ] N Space`).** Press `?` inside the app for the visual cheat sheet.

| Key | Action |
| --- | --- |
| `F` (`P`) | Keep (index homing key) |
| `D` | Smart clean: Strip RAW / Downscale / Delete Video / Cull Burst Rest |
| `S` | Stage to review album |
| `X` (`⌫`) | Delete (moves to Recently Deleted) |
| `R` | Archive + Delete (Huge Videos) |
| `E` (`U`) | Clear decision |
| `Z` (`⌘Z`) | Single-key Undo (including bulk queues) |
| `W` | Keep Picked & Delete Rest (Bursts) |
| `V` | Toggle Fit / 100% zoom |
| `G` (`↩`) | Toggle Grid ↔ Loupe |
| `Space` | Open Loupe (Grid) · Play/Pause (Video Loupe) · Zoom (Photo Loupe) |
| `←` / `→` (`K` / `J`) | Prev / Next item or burst frame |
| `[` / `]` (`⌥←` / `⌥→`) | Prev / Next burst group |
| `N` (`⇧→`) | Jump to next undecided |
| `1`–`5` (`⌘1`–`5`) | Switch criteria bucket |
| `/` (`⌘F`) | Focus search (`Esc` returns focus to culling) |
| `I` (`⌘I`) | Toggle Inspector |
| `⌘↩` | Open Review & Apply sheet |
| `?` | Open Keyboard Shortcuts sheet |

## Safety Guarantees

- **Official PhotoKit only**: never reads or edits `Photos.sqlite`.
- **Zero accidental iCloud downloads**: scanning and browsing use metadata and local/NAS previews only. Network access occurs only on explicit user-confirmed execution or opt-in preview load.
- **Recently Deleted (30 days)**: all deletions and replacements use `PHAssetChangeRequest.deleteAssets(_:)` batched in chunks of 25 (one confirmation sheet per chunk).
- **Verified replace-before-delete**: Stacked RAW stripping and Large Photo downscaling verify the newly created `PHAsset` exists (and for downscaling, is at least 10% smaller) before queuing the original for deletion.
- **Guardrails**: user-edited assets and Live Photos are badged and skipped by default unless explicitly opted in. Every run supports **Dry Run**, **Canary (1 Item)**, and **Apply All**, and saves a JSON receipt under `~/Library/Application Support/PhotoSweep/receipts/`.
