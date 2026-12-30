#!/usr/bin/env python3
"""
PhotoSweep Unraid Preview & Provenance Server.

Runs alongside the read-only NAS photo share (`/photos:ro`) and caches
640px JPEG thumbnails + EXIF/TIFF provenance metadata on Unraid SSD (`/cache`).
Keeps Mac SSD usage near zero while accelerating grid browsing and inspector provenance.
"""

from __future__ import annotations

import argparse
import concurrent.futures
import hashlib
import io
import json
import os
import sqlite3
import struct
import threading
import time
import urllib.parse
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any

import cv2
import numpy as np
from PIL import Image, ImageCms, ImageOps

try:
    import pillow_heif
    pillow_heif.register_heif_opener()
except Exception:
    pass

try:
    import rawpy
except Exception:
    rawpy = None

RAW_EXTS = {".arw", ".raf", ".dng", ".nef", ".cr2", ".cr3", ".3fr", ".orf", ".rw2", ".pef", ".srw"}
PHOTO_EXTS = {".jpg", ".jpeg", ".heic", ".heif", ".png", ".tif", ".tiff", ".bmp", ".webp"}
TIFF_EXTS = {".tif", ".tiff"}
VIDEO_EXTS = {".mov", ".mp4", ".m4v", ".avi", ".mkv"}

TIFF_COMPRESSION_MAP = {
    1: "Uncompressed",
    2: "CCITT RLE",
    5: "LZW",
    6: "JPEG",
    7: "JPEG",
    8: "ZIP",
    32773: "PackBits",
    32946: "ZIP",
    34712: "JPEG 2000",
}

MAX_COMPUTE_MISSING_BATCH = 64
CANONICAL_THUMB_SIDE = 640


def _read_png_bit_depth(path: Path) -> int | None:
    try:
        with path.open("rb") as f:
            header = f.read(26)
        if len(header) >= 25 and header[:8] == b"\x89PNG\r\n\x1a\n" and header[12:16] == b"IHDR":
            depth = header[24]
            if depth in (1, 2, 4, 8, 16):
                return int(depth)
    except OSError:
        return None
    return None


def resolve_safe_photo_path(photos_root: Path, rel_path: str) -> tuple[str, Path] | None:
    """Strictly validates a relative path and ensures its resolved target stays inside photos_root."""
    if not isinstance(rel_path, str):
        return None
    if "\x00" in rel_path:
        return None
    cleaned = rel_path.strip().replace("\\", "/")
    if not cleaned or cleaned.startswith("/"):
        return None
    parts = cleaned.split("/")
    if any(p in ("", ".", "..") for p in parts):
        return None
    norm_rel = "/".join(parts)
    try:
        root_real = photos_root.resolve(strict=False)
        target_real = (root_real / norm_rel).resolve(strict=False)
        target_real.relative_to(root_real)
    except (ValueError, OSError):
        return None
    return norm_rel, target_real


def _first_int(val: Any) -> int | None:
    if val is None:
        return None
    if isinstance(val, (tuple, list)):
        if not val:
            return None
        val = val[0]
    try:
        return int(val)
    except Exception:
        return None


def _clean_str(val: Any) -> str | None:
    if val is None:
        return None
    if isinstance(val, bytes):
        val = val.decode("utf-8", errors="ignore")
    s = str(val).replace("\x00", "").strip()
    return s if s else None


def extract_provenance(path: Path) -> dict[str, Any] | None:
    """Reads header metadata lazily without decoding full pixel buffers."""
    ext = path.suffix.lower()
    if ext not in PHOTO_EXTS and ext not in RAW_EXTS:
        return None

    try:
        with Image.open(path) as img:
            mode = img.mode or ""
            has_alpha = "A" in mode
            info = img.info or {}

            bit_depth: int | None = None
            color_model: str | None = None
            compression: str | None = None
            software: str | None = None
            color_profile: str | None = None

            # Inspect TIFF tags when present (lazy header IFD read).
            tag_v2 = getattr(img, "tag_v2", None)
            if tag_v2 is not None:
                bps = _first_int(tag_v2.get(258))
                if bps and bps > 0:
                    bit_depth = bps
                photometric = _first_int(tag_v2.get(262))
                if photometric in (0, 1):
                    color_model = "Gray"
                elif photometric == 2:
                    color_model = "RGB"
                elif photometric == 5:
                    color_model = "CMYK"
                software = _clean_str(tag_v2.get(305))
                if ext in TIFF_EXTS:
                    comp_code = _first_int(tag_v2.get(259))
                    if comp_code is not None:
                        compression = TIFF_COMPRESSION_MAP.get(comp_code)

            # Mode / header fallbacks when TIFF tags are absent.
            if bit_depth is None:
                if ext == ".png":
                    bit_depth = _read_png_bit_depth(path)
                elif mode.startswith("I;16") or mode == "I":
                    bit_depth = 16
                elif mode == "1":
                    bit_depth = 1
                elif ext in (".jpg", ".jpeg", ".bmp", ".webp") and mode in ("L", "LA", "RGB", "RGBA", "CMYK", "YCbCr", "P"):
                    bit_depth = 8

            if color_model is None:
                if mode in ("1", "L", "LA", "P") or mode.startswith("I;16"):
                    color_model = "Gray" if mode in ("1", "L", "LA") or mode.startswith("I;16") else "RGB"
                elif mode == "CMYK":
                    color_model = "CMYK"
                elif mode in ("RGB", "RGBA", "RGBX", "YCbCr"):
                    color_model = "RGB"

            # EXIF software fallback (JPEG/HEIC/WebP).
            if software is None:
                try:
                    exif = img.getexif()
                    if exif:
                        software = _clean_str(exif.get(305))
                except Exception:
                    pass
            if software is None:
                software = _clean_str(info.get("Software"))

            # ICC profile description.
            icc = info.get("icc_profile")
            if isinstance(icc, (bytes, bytearray)) and icc:
                try:
                    prof = ImageCms.ImageCmsProfile(io.BytesIO(icc))
                    desc = _clean_str(ImageCms.getProfileDescription(prof))
                    if desc:
                        color_profile = desc
                except Exception:
                    pass

            if bit_depth is None and compression is None and software is None and color_profile is None:
                return None

            return {
                "bitDepth": bit_depth,
                "colorModel": color_model,
                "hasAlpha": bool(has_alpha),
                "compression": compression,
                "software": software,
                "colorProfile": color_profile,
                "source": "Unraid Server",
            }
    except Exception:
        return None


def _normalize_pil_to_rgb(pil_img: Image.Image) -> Image.Image:
    pil_img = ImageOps.exif_transpose(pil_img)
    mode = pil_img.mode
    if mode.startswith("I;16") or mode == "I":
        arr = np.asarray(pil_img, dtype=np.float32)
        if arr.size > 0:
            max_val = float(np.max(arr))
            scale = 255.0 / 65535.0 if max_val > 255.0 else (255.0 / max(1.0, max_val))
            arr8 = np.clip(arr * scale, 0, 255).astype(np.uint8)
        else:
            arr8 = np.zeros((1, 1), dtype=np.uint8)
        return Image.fromarray(arr8).convert("RGB")
    if mode == "F":
        arr = np.asarray(pil_img, dtype=np.float32)
        arr8 = np.clip(arr * 255.0, 0, 255).astype(np.uint8)
        return Image.fromarray(arr8).convert("RGB")
    if mode != "RGB":
        return pil_img.convert("RGB")
    return pil_img


def generate_thumbnail(path: Path, max_side: int = 640) -> bytes | None:
    """Generates an EXIF-oriented JPEG thumbnail capped at max_side."""
    ext = path.suffix.lower()
    max_side = max(128, min(1600, int(max_side)))
    try:
        pil_img: Image.Image | None = None
        if ext in VIDEO_EXTS:
            cap = cv2.VideoCapture(str(path))
            try:
                if not cap.isOpened():
                    return None
                cap.set(cv2.CAP_PROP_POS_MSEC, 500)
                ok, frame = cap.read()
                if not ok or frame is None:
                    cap.set(cv2.CAP_PROP_POS_FRAMES, 0)
                    ok, frame = cap.read()
                if not ok or frame is None:
                    return None
                rgb = cv2.cvtColor(frame, cv2.COLOR_BGR2RGB)
                pil_img = Image.fromarray(rgb)
            finally:
                cap.release()
        elif ext in RAW_EXTS and rawpy is not None:
            with rawpy.imread(str(path)) as raw:
                try:
                    thumb = raw.extract_thumb()
                    if thumb.format == rawpy.ThumbFormat.JPEG:
                        pil_img = Image.open(io.BytesIO(thumb.data))
                    elif thumb.format == rawpy.ThumbFormat.BITMAP:
                        pil_img = Image.fromarray(thumb.data)
                except Exception:
                    rgb = raw.postprocess(half_size=True, use_camera_wb=True, no_auto_bright=True)
                    pil_img = Image.fromarray(rgb)
        elif ext in PHOTO_EXTS:
            pil_img = Image.open(path)
        else:
            return None

        if pil_img is None:
            return None

        with pil_img:
            rgb_img = _normalize_pil_to_rgb(pil_img)
            rgb_img.thumbnail((max_side, max_side), Image.Resampling.BILINEAR)
            buf = io.BytesIO()
            rgb_img.save(buf, format="JPEG", quality=80, optimize=False)
            return buf.getvalue()
    except Exception:
        return None


class MediaCacheStore:
    def __init__(
        self,
        photos_root: Path,
        cache_dir: Path,
        workers: int = 6,
        max_side: int = 640,
        indexer_progress_path: Path | None = None,
        indexer_output_path: Path | None = None,
    ):
        self.photos_root = photos_root
        self.cache_dir = cache_dir
        self.thumbs_dir = cache_dir / "thumbs"
        self.db_path = cache_dir / "provenance.sqlite"
        self.workers = max(1, min(16, int(workers)))
        self.default_max_side = max(128, min(1600, int(max_side)))
        self.indexer_progress_path = indexer_progress_path
        self.indexer_output_path = indexer_output_path
        self._index_meta_lock = threading.Lock()
        self._index_meta_cache_key: tuple[int, int] | None = None
        self._index_meta_cache_val: dict[str, Any] | None = None

        self.cache_dir.mkdir(parents=True, exist_ok=True)
        self.thumbs_dir.mkdir(parents=True, exist_ok=True)

        self._db_lock = threading.Lock()
        self._conn = sqlite3.connect(str(self.db_path), check_same_thread=False)
        self._conn.execute("PRAGMA journal_mode=WAL;")
        self._conn.execute("PRAGMA synchronous=NORMAL;")
        self._conn.execute(
            """
            CREATE TABLE IF NOT EXISTS media_cache (
                rel_path TEXT PRIMARY KEY,
                size INTEGER NOT NULL,
                mtime_ns INTEGER NOT NULL,
                bit_depth INTEGER,
                color_model TEXT,
                has_alpha INTEGER NOT NULL DEFAULT 0,
                compression TEXT,
                software TEXT,
                color_profile TEXT,
                thumb_rel TEXT,
                updated_at REAL NOT NULL
            )
            """
        )
        self._conn.commit()

        self._job_lock = threading.Lock()
        self._cancel_event: threading.Event | None = None
        self._active_job: dict[str, Any] | None = None
        self._cache_bytes_lock = threading.Lock()
        self._cache_bytes_estimate = self._compute_cache_bytes()
        self._key_locks_guard = threading.Lock()
        self._key_locks: dict[str, threading.Lock] = {}

    def _lock_for_key(self, key: str) -> threading.Lock:
        with self._key_locks_guard:
            lock = self._key_locks.get(key)
            if lock is None:
                if len(self._key_locks) > 4096:
                    self._key_locks.clear()
                lock = threading.Lock()
                self._key_locks[key] = lock
            return lock

    def _compute_cache_bytes(self) -> int:
        total = 0
        try:
            if self.db_path.exists():
                total += self.db_path.stat().st_size
            for p in self.thumbs_dir.rglob("*.jpg"):
                try:
                    total += p.stat().st_size
                except OSError:
                    pass
        except OSError:
            pass
        return total

    def _thumb_rel_for(self, norm_rel: str, max_side: int, size: int, mtime_ns: int) -> str:
        digest = hashlib.sha1(f"{norm_rel}|{max_side}|{size}|{mtime_ns}".encode("utf-8")).hexdigest()
        return f"{digest[:2]}/{digest}.jpg"

    def _canonical_side(self, requested: int | None) -> int:
        side = requested or self.default_max_side
        side = max(128, min(1600, int(side)))
        if side <= CANONICAL_THUMB_SIDE:
            return CANONICAL_THUMB_SIDE
        return side

    def _read_row(self, norm_rel: str) -> sqlite3.Row | None:
        with self._db_lock:
            self._conn.row_factory = sqlite3.Row
            return self._conn.execute(
                "SELECT * FROM media_cache WHERE rel_path = ?",
                (norm_rel,),
            ).fetchone()

    def _write_row(
        self,
        norm_rel: str,
        size: int,
        mtime_ns: int,
        prov: dict[str, Any] | None,
        thumb_rel: str | None,
    ) -> None:
        with self._db_lock:
            self._conn.execute(
                """
                INSERT INTO media_cache (
                    rel_path, size, mtime_ns,
                    bit_depth, color_model, has_alpha, compression, software, color_profile,
                    thumb_rel, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(rel_path) DO UPDATE SET
                    size=excluded.size,
                    mtime_ns=excluded.mtime_ns,
                    bit_depth=CASE WHEN media_cache.size = excluded.size AND media_cache.mtime_ns = excluded.mtime_ns THEN COALESCE(excluded.bit_depth, media_cache.bit_depth) ELSE excluded.bit_depth END,
                    color_model=CASE WHEN media_cache.size = excluded.size AND media_cache.mtime_ns = excluded.mtime_ns THEN COALESCE(excluded.color_model, media_cache.color_model) ELSE excluded.color_model END,
                    has_alpha=CASE WHEN media_cache.size = excluded.size AND media_cache.mtime_ns = excluded.mtime_ns THEN (CASE WHEN excluded.bit_depth IS NOT NULL THEN excluded.has_alpha ELSE media_cache.has_alpha END) ELSE excluded.has_alpha END,
                    compression=CASE WHEN media_cache.size = excluded.size AND media_cache.mtime_ns = excluded.mtime_ns THEN (CASE WHEN excluded.bit_depth IS NOT NULL OR excluded.compression IS NOT NULL THEN excluded.compression ELSE media_cache.compression END) ELSE excluded.compression END,
                    software=CASE WHEN media_cache.size = excluded.size AND media_cache.mtime_ns = excluded.mtime_ns THEN COALESCE(excluded.software, media_cache.software) ELSE excluded.software END,
                    color_profile=CASE WHEN media_cache.size = excluded.size AND media_cache.mtime_ns = excluded.mtime_ns THEN COALESCE(excluded.color_profile, media_cache.color_profile) ELSE excluded.color_profile END,
                    thumb_rel=CASE WHEN media_cache.size = excluded.size AND media_cache.mtime_ns = excluded.mtime_ns THEN COALESCE(excluded.thumb_rel, media_cache.thumb_rel) ELSE excluded.thumb_rel END,
                    updated_at=excluded.updated_at
                """,
                (
                    norm_rel,
                    size,
                    mtime_ns,
                    prov.get("bitDepth") if prov else None,
                    prov.get("colorModel") if prov else None,
                    1 if (prov and prov.get("hasAlpha")) else 0,
                    prov.get("compression") if prov else None,
                    prov.get("software") if prov else None,
                    prov.get("colorProfile") if prov else None,
                    thumb_rel,
                    time.time(),
                ),
            )
            self._conn.commit()

    def _row_to_provenance(self, row: sqlite3.Row) -> dict[str, Any] | None:
        if (
            row["bit_depth"] is None
            and row["compression"] is None
            and row["software"] is None
            and row["color_profile"] is None
        ):
            return None
        return {
            "bitDepth": row["bit_depth"],
            "colorModel": row["color_model"],
            "hasAlpha": bool(row["has_alpha"]),
            "compression": row["compression"],
            "software": row["software"],
            "colorProfile": row["color_profile"],
            "source": "Unraid Server",
            "hasThumb": bool(row["thumb_rel"] and (self.thumbs_dir / row["thumb_rel"]).exists()),
        }

    def _save_thumb_atomic(self, thumb_rel: str, jpeg_bytes: bytes) -> None:
        dst = self.thumbs_dir / thumb_rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        existed_size = dst.stat().st_size if dst.exists() else 0
        tmp = dst.parent / f".{dst.stem}.{os.getpid()}.{threading.get_ident()}.{uuid.uuid4().hex[:8]}.tmp"
        try:
            tmp.write_bytes(jpeg_bytes)
            os.replace(tmp, dst)
        finally:
            if tmp.exists():
                try:
                    tmp.unlink()
                except OSError:
                    pass
        with self._cache_bytes_lock:
            self._cache_bytes_estimate += len(jpeg_bytes) - existed_size

    def ensure_item(self, norm_rel: str, full_path: Path, max_side: int | None = None, need_thumb: bool = True) -> tuple[str, dict[str, Any] | None, bytes | None]:
        """Returns (status, provenance_dict_or_none, thumb_bytes_or_none). status is 'hit', 'generated', or 'failed'."""
        if not full_path.is_file():
            return "failed", None, None
        try:
            st = full_path.stat()
        except OSError:
            return "failed", None, None

        side = self._canonical_side(max_side)
        want_thumb_rel = self._thumb_rel_for(norm_rel, side, st.st_size, st.st_mtime_ns)
        lock = self._lock_for_key(want_thumb_rel)
        with lock:
            row = self._read_row(norm_rel)
            fresh_row = row is not None and row["size"] == st.st_size and row["mtime_ns"] == st.st_mtime_ns
            cached_prov = self._row_to_provenance(row) if fresh_row and row is not None else None
            cached_thumb_path = self.thumbs_dir / want_thumb_rel

            if fresh_row and (not need_thumb or cached_thumb_path.is_file()):
                thumb_bytes = None
                if need_thumb and cached_thumb_path.is_file():
                    try:
                        thumb_bytes = cached_thumb_path.read_bytes()
                    except OSError:
                        thumb_bytes = None
                return "hit", cached_prov, thumb_bytes

            prov = cached_prov if fresh_row else extract_provenance(full_path)

            thumb_bytes: bytes | None = None
            saved_rel: str | None = (row["thumb_rel"] if (fresh_row and row is not None) else None)
            if need_thumb:
                if cached_thumb_path.is_file():
                    thumb_bytes = cached_thumb_path.read_bytes()
                    saved_rel = want_thumb_rel
                else:
                    thumb_bytes = generate_thumbnail(full_path, max_side=side)
                    if thumb_bytes is not None:
                        self._save_thumb_atomic(want_thumb_rel, thumb_bytes)
                        saved_rel = want_thumb_rel

            self._write_row(norm_rel, st.st_size, st.st_mtime_ns, prov, saved_rel)
            if prov is not None:
                prov = dict(prov)
                prov["hasThumb"] = bool(saved_rel and (self.thumbs_dir / saved_rel).exists())
            if need_thumb and thumb_bytes is None:
                return "failed", prov, None
            return "generated", prov, thumb_bytes

    def get_provenance_batch(self, rel_paths: list[str], compute_missing: bool = False) -> dict[str, dict[str, Any]]:
        results: dict[str, dict[str, Any]] = {}
        computed = 0
        for raw in rel_paths:
            resolved = resolve_safe_photo_path(self.photos_root, raw)
            if resolved is None:
                continue
            norm_rel, full_path = resolved
            row = self._read_row(norm_rel)
            if row is not None:
                try:
                    st = full_path.stat()
                    if row["size"] == st.st_size and row["mtime_ns"] == st.st_mtime_ns:
                        prov = self._row_to_provenance(row)
                        if prov is not None:
                            results[norm_rel] = prov
                            continue
                except OSError:
                    continue
            if compute_missing and computed < MAX_COMPUTE_MISSING_BATCH:
                computed += 1
                _, prov, _ = self.ensure_item(norm_rel, full_path, need_thumb=False)
                if prov is not None:
                    results[norm_rel] = prov
        return results

    def _read_index_output_meta(self) -> dict[str, Any] | None:
        if self.indexer_output_path is None:
            return None
        try:
            st = self.indexer_output_path.stat()
        except OSError:
            return None
        cache_key = (int(st.st_size), int(st.st_mtime_ns))
        with self._index_meta_lock:
            if self._index_meta_cache_key == cache_key and self._index_meta_cache_val is not None:
                return dict(self._index_meta_cache_val)

        parsed: dict[str, Any] | None = None
        try:
            with self.indexer_output_path.open("rb") as f:
                head = f.read(4096).decode("utf-8", errors="ignore")
            marker_idx = head.find(',"files":[')
            if marker_idx != -1:
                parsed = json.loads(head[:marker_idx] + "}")
            else:
                alt_idx = head.find('"files":[')
                if alt_idx != -1:
                    prefix = head[:alt_idx].rstrip()
                    if prefix.endswith(","):
                        prefix = prefix[:-1]
                    parsed = json.loads(prefix + "}")
            if not isinstance(parsed, dict):
                full_data = json.loads(self.indexer_output_path.read_text(encoding="utf-8"))
                parsed = full_data if isinstance(full_data, dict) else None
        except Exception:
            try:
                full_data = json.loads(self.indexer_output_path.read_text(encoding="utf-8"))
                parsed = full_data if isinstance(full_data, dict) else None
            except Exception:
                return None

        if parsed is None:
            return None

        def _opt_int(val: Any) -> int | None:
            try:
                return None if val is None else int(val)
            except (TypeError, ValueError):
                return None

        total_meta = _opt_int(parsed.get("totalFiles"))
        if total_meta is None:
            return None

        meta = {
            "totalFiles": total_meta,
            "generatedAt": parsed.get("generatedAt") if isinstance(parsed.get("generatedAt"), str) else None,
            "gpuName": str(parsed.get("gpuName") or ""),
            "deviceMode": str(parsed.get("deviceMode") or ""),
            "exactDupGroups": _opt_int(parsed.get("exactDupGroups")),
            "nearDupGroups": _opt_int(parsed.get("nearDupGroups")),
            "indexBytes": int(st.st_size),
        }
        with self._index_meta_lock:
            self._index_meta_cache_key = cache_key
            self._index_meta_cache_val = meta
        return dict(meta)

    def indexer_status(self, stale_after_sec: float = 180.0) -> dict[str, Any]:
        def _safe_int(val: Any, default: int = 0) -> int:
            try:
                return default if val is None or isinstance(val, bool) else int(val)
            except (TypeError, ValueError):
                return default

        def _safe_opt_int(val: Any) -> int | None:
            try:
                return None if val is None or isinstance(val, bool) else int(val)
            except (TypeError, ValueError):
                return None

        def _safe_float(val: Any, default: float = 0.0) -> float:
            try:
                return default if val is None or isinstance(val, bool) else float(val)
            except (TypeError, ValueError):
                return default

        def _safe_opt_float(val: Any) -> float | None:
            try:
                return None if val is None or isinstance(val, bool) else float(val)
            except (TypeError, ValueError):
                return None

        def _unavailable() -> dict[str, Any]:
            return {
                "available": False,
                "status": "idle",
                "totalFiles": 0,
                "cachedAtStart": 0,
                "todoTotal": 0,
                "processedInRun": 0,
                "completedFiles": 0,
                "failedCount": 0,
                "ratePerSec": 0.0,
                "etaSeconds": None,
                "deviceMode": "",
                "gpuName": "",
                "updatedAt": None,
                "exactDupGroups": None,
                "nearDupGroups": None,
                "indexTotalFiles": None,
                "indexGeneratedAt": None,
                "indexBytes": None,
                "error": None,
            }

        try:
            meta = self._read_index_output_meta()
            data: dict[str, Any] | None = None
            if self.indexer_progress_path is not None and self.indexer_progress_path.is_file():
                try:
                    raw = json.loads(self.indexer_progress_path.read_text(encoding="utf-8"))
                    if isinstance(raw, dict):
                        data = raw
                except Exception:
                    data = None

            if data is not None:
                status = str(data.get("status") or "idle")
                err_msg = data.get("error") if isinstance(data.get("error"), str) else None
                updated_at = _safe_opt_float(data.get("updatedAt"))
                if status in ("scanning", "running", "exporting") and updated_at is not None:
                    if time.time() - updated_at > stale_after_sec:
                        status = "stalled"
                if status in ("completed", "partial") and self.indexer_output_path is not None and meta is None:
                    status = "error"
                    err_msg = "Exported index file is missing or unreadable."
                exact_dup = _safe_opt_int(data.get("exactDupGroups"))
                near_dup = _safe_opt_int(data.get("nearDupGroups"))
                if exact_dup is None and meta is not None:
                    exact_dup = meta.get("exactDupGroups")
                if near_dup is None and meta is not None:
                    near_dup = meta.get("nearDupGroups")
                return {
                    "available": True,
                    "status": status,
                    "totalFiles": _safe_int(data.get("totalFiles")),
                    "cachedAtStart": _safe_int(data.get("cachedAtStart")),
                    "todoTotal": _safe_int(data.get("todoTotal")),
                    "processedInRun": _safe_int(data.get("processedInRun")),
                    "completedFiles": _safe_int(data.get("completedFiles")),
                    "failedCount": _safe_int(data.get("failedCount")),
                    "ratePerSec": _safe_float(data.get("ratePerSec")),
                    "etaSeconds": _safe_opt_float(data.get("etaSeconds")),
                    "deviceMode": str(data.get("deviceMode") or ""),
                    "gpuName": str(data.get("gpuName") or ""),
                    "updatedAt": updated_at,
                    "exactDupGroups": exact_dup,
                    "nearDupGroups": near_dup,
                    "indexTotalFiles": meta.get("totalFiles") if meta else None,
                    "indexGeneratedAt": meta.get("generatedAt") if meta else None,
                    "indexBytes": meta.get("indexBytes") if meta else None,
                    "error": err_msg,
                }

            if meta is not None:
                total = _safe_int(meta.get("totalFiles"))
                return {
                    "available": True,
                    "status": "completed",
                    "totalFiles": total,
                    "cachedAtStart": 0,
                    "todoTotal": 0,
                    "processedInRun": 0,
                    "completedFiles": total,
                    "failedCount": 0,
                    "ratePerSec": 0.0,
                    "etaSeconds": 0.0,
                    "deviceMode": meta.get("deviceMode") or "",
                    "gpuName": meta.get("gpuName") or "",
                    "updatedAt": None,
                    "exactDupGroups": meta.get("exactDupGroups"),
                    "nearDupGroups": meta.get("nearDupGroups"),
                    "indexTotalFiles": total,
                    "indexGeneratedAt": meta.get("generatedAt"),
                    "indexBytes": meta.get("indexBytes"),
                    "error": None,
                }
        except Exception:
            return _unavailable()

        return _unavailable()

    def health(self) -> dict[str, Any]:
        with self._db_lock:
            row = self._conn.execute("SELECT COUNT(*) FROM media_cache").fetchone()
            cached_count = int(row[0]) if row else 0
        with self._cache_bytes_lock:
            cache_bytes = int(self._cache_bytes_estimate)
        with self._job_lock:
            active = dict(self._active_job) if self._active_job is not None else None
        return {
            "ok": True,
            "cachedCount": cached_count,
            "cacheBytes": cache_bytes,
            "activeJob": active,
            "indexerStatus": self.indexer_status(),
        }

    def warm_status(self) -> dict[str, Any]:
        with self._job_lock:
            if self._active_job is None:
                with self._cache_bytes_lock:
                    cb = int(self._cache_bytes_estimate)
                return {
                    "jobId": "",
                    "status": "idle",
                    "total": 0,
                    "processed": 0,
                    "cachedHits": 0,
                    "generated": 0,
                    "failed": 0,
                    "cacheBytes": cb,
                    "ratePerSec": 0.0,
                }
            status = dict(self._active_job)
        with self._cache_bytes_lock:
            status["cacheBytes"] = int(self._cache_bytes_estimate)
        return status

    def cancel_warm(self) -> dict[str, Any]:
        with self._job_lock:
            if self._cancel_event is not None:
                self._cancel_event.set()
            if self._active_job is not None and self._active_job.get("status") == "running":
                self._active_job["status"] = "cancelled"
        return self.warm_status()

    def start_warm(self, rel_paths: list[str], max_side: int | None = None) -> dict[str, Any]:
        seen: set[str] = set()
        valid: list[tuple[str, Path]] = []
        for raw in rel_paths:
            resolved = resolve_safe_photo_path(self.photos_root, raw)
            if resolved is None:
                continue
            norm_rel, full_path = resolved
            if norm_rel in seen:
                continue
            seen.add(norm_rel)
            valid.append((norm_rel, full_path))

        side = max_side or self.default_max_side
        with self._job_lock:
            if self._cancel_event is not None:
                self._cancel_event.set()
            cancel_event = threading.Event()
            self._cancel_event = cancel_event
            job_id = str(uuid.uuid4())
            started = time.monotonic()
            with self._cache_bytes_lock:
                cb = int(self._cache_bytes_estimate)
            self._active_job = {
                "jobId": job_id,
                "status": "running" if valid else "completed",
                "total": len(valid),
                "processed": 0,
                "cachedHits": 0,
                "generated": 0,
                "failed": 0,
                "cacheBytes": cb,
                "ratePerSec": 0.0,
            }
            snapshot = dict(self._active_job)

        if not valid:
            return snapshot

        def _worker() -> None:
            def _one(item: tuple[str, Path]) -> str:
                if cancel_event.is_set():
                    return "cancelled"
                norm_rel, full_path = item
                status, _, _ = self.ensure_item(norm_rel, full_path, max_side=side, need_thumb=True)
                return status

            with concurrent.futures.ThreadPoolExecutor(max_workers=self.workers) as pool:
                futures = [pool.submit(_one, it) for it in valid]
                for fut in concurrent.futures.as_completed(futures):
                    try:
                        res = fut.result()
                    except Exception:
                        res = "failed"
                    if res == "cancelled":
                        continue
                    with self._job_lock:
                        if self._active_job is None or self._active_job.get("jobId") != job_id:
                            return
                        self._active_job["processed"] += 1
                        if res == "hit":
                            self._active_job["cachedHits"] += 1
                        elif res == "generated":
                            self._active_job["generated"] += 1
                        else:
                            self._active_job["failed"] += 1
                        elapsed = max(0.05, time.monotonic() - started)
                        self._active_job["ratePerSec"] = round(self._active_job["processed"] / elapsed, 2)

            with self._job_lock:
                if self._active_job is not None and self._active_job.get("jobId") == job_id:
                    if cancel_event.is_set():
                        self._active_job["status"] = "cancelled"
                    else:
                        self._active_job["status"] = "completed"

        t = threading.Thread(target=_worker, name=f"warm-{job_id[:8]}", daemon=True)
        t.start()
        return snapshot


def make_handler(store: MediaCacheStore):
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, format: str, *args: Any) -> None:
            return

        def _send_json(self, code: int, payload: dict[str, Any], no_store: bool = False) -> None:
            body = json.dumps(payload).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            if no_store:
                self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)

        def _read_json(self) -> dict[str, Any] | None:
            try:
                length = int(self.headers.get("Content-Length", "0"))
                if length <= 0 or length > 64 * 1024 * 1024:
                    return {}
                raw = self.rfile.read(length)
                data = json.loads(raw.decode("utf-8"))
                return data if isinstance(data, dict) else None
            except Exception:
                return None

        def do_GET(self) -> None:
            parsed = urllib.parse.urlparse(self.path)
            if parsed.path == "/health":
                self._send_json(200, store.health(), no_store=True)
                return
            if parsed.path == "/warm/status":
                self._send_json(200, store.warm_status(), no_store=True)
                return
            if parsed.path == "/indexer/status":
                self._send_json(200, store.indexer_status(), no_store=True)
                return
            if parsed.path == "/thumb":
                qs = urllib.parse.parse_qs(parsed.query)
                rel = (qs.get("path") or [""])[0]
                size_raw = (qs.get("size") or [str(store.default_max_side)])[0]
                try:
                    size = max(128, min(1600, int(size_raw)))
                except ValueError:
                    size = store.default_max_side
                resolved = resolve_safe_photo_path(store.photos_root, rel)
                if resolved is None:
                    self._send_json(400, {"error": "invalid path"})
                    return
                norm_rel, full_path = resolved
                _, _, jpeg_bytes = store.ensure_item(norm_rel, full_path, max_side=size, need_thumb=True)
                if not jpeg_bytes:
                    self._send_json(404, {"error": "thumbnail unavailable"})
                    return
                self.send_response(200)
                self.send_header("Content-Type", "image/jpeg")
                self.send_header("Content-Length", str(len(jpeg_bytes)))
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                self.wfile.write(jpeg_bytes)
                return
            self._send_json(404, {"error": "not found"})

        def do_POST(self) -> None:
            parsed = urllib.parse.urlparse(self.path)
            if parsed.path == "/warm/cancel":
                self._send_json(200, store.cancel_warm())
                return
            payload = self._read_json()
            if payload is None:
                self._send_json(400, {"error": "invalid json"})
                return
            if parsed.path == "/provenance/batch":
                paths = payload.get("paths") or []
                if not isinstance(paths, list):
                    self._send_json(400, {"error": "paths must be list"})
                    return
                compute_missing = bool(payload.get("computeMissing", False))
                items = store.get_provenance_batch(paths, compute_missing=compute_missing)
                self._send_json(200, {"items": items})
                return
            if parsed.path == "/warm":
                paths = payload.get("paths") or []
                if not isinstance(paths, list):
                    self._send_json(400, {"error": "paths must be list"})
                    return
                max_side = payload.get("maxSide")
                try:
                    side = int(max_side) if max_side is not None else None
                except (TypeError, ValueError):
                    side = None
                self._send_json(200, store.start_warm(paths, max_side=side))
                return
            self._send_json(404, {"error": "not found"})

    return Handler


def main() -> None:
    parser = argparse.ArgumentParser(description="PhotoSweep Unraid Preview & Provenance Server")
    parser.add_argument("--photos-dir", default="/photos")
    parser.add_argument("--cache-dir", default="/cache")
    parser.add_argument("--host", default="0.0.0.0")
    parser.add_argument("--port", type=int, default=8791)
    parser.add_argument("--workers", type=int, default=6)
    parser.add_argument("--max-side", type=int, default=640)
    parser.add_argument("--indexer-progress", default="")
    parser.add_argument("--indexer-output", default="")
    args = parser.parse_args()

    store = MediaCacheStore(
        photos_root=Path(args.photos_dir),
        cache_dir=Path(args.cache_dir),
        workers=args.workers,
        max_side=args.max_side,
        indexer_progress_path=Path(args.indexer_progress) if args.indexer_progress else None,
        indexer_output_path=Path(args.indexer_output) if args.indexer_output else None,
    )
    server = ThreadingHTTPServer((args.host, args.port), make_handler(store))
    print(f"photosweep-media-server listening on {args.host}:{args.port} (photos={args.photos_dir}, cache={args.cache_dir}, workers={args.workers})", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
