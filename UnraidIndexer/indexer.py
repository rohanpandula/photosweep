#!/usr/bin/env python3
"""
PhotoSweep Unraid RTX A4000 Read-Only Intelligence Indexer.

Scans `/photos` (mounted read-only from `/mnt/user/Media/Photos`) locally on Unraid:
  1. Streaming SHA-256 cryptographic hashes (exact content verification + exact duplicate groups).
  2. Perceptual 64-bit dHash + 4x16-bit LSH band bucketing (near-duplicate clustering in O(N)).
  3. Focus sharpness (Laplacian variance + Tenengrad Sobel energy) using batched FP16 CUDA kernels
     when free VRAM >= 300 MiB (respecting Ollama / other GPU tenants), else multi-core CPU OpenCV.
  4. Face + eyes-open detection via OpenCV Haar cascades to weight burst frame quality scores.
  5. Incremental SQLite cache + atomic JSON export so PhotoSweep over SMB never sees partial files.
"""

from __future__ import annotations

import argparse
import concurrent.futures
import datetime as dt
import hashlib
import io
import json
import math
import os
import signal
import sqlite3
import sys
import threading
import time
from collections import defaultdict
from pathlib import Path
from typing import Any, Callable

import cv2
import numpy as np
from PIL import Image, ImageOps

try:
    import pillow_heif
    pillow_heif.register_heif_opener()
except Exception:
    pass

try:
    import rawpy
except Exception:
    rawpy = None

try:
    import torch
    import torch.nn.functional as F
except Exception:
    torch = None
    F = None

SCHEMA_VERSION = 2
RAW_EXTS = {".arw", ".raf", ".dng", ".nef", ".cr2", ".cr3", ".3fr", ".orf", ".rw2", ".pef", ".srw"}
PHOTO_EXTS = {".jpg", ".jpeg", ".heic", ".heif", ".png", ".tif", ".tiff", ".bmp", ".webp"}
VIDEO_EXTS = {".mov", ".mp4", ".m4v", ".avi", ".mkv"}
SUPPORTED_EXTS = RAW_EXTS | PHOTO_EXTS | VIDEO_EXTS

FACE_CASCADE_PATH = cv2.data.haarcascades + "haarcascade_frontalface_default.xml"
EYE_CASCADE_PATH = cv2.data.haarcascades + "haarcascade_eye_tree_eyeglasses.xml"
_CASCADE_TLS = threading.local()


def get_worker_cascades() -> tuple[Any, Any]:
    """Lazily creates thread-local Haar cascade classifiers (OpenCV 4.x classifiers are not thread-safe)."""
    cached = getattr(_CASCADE_TLS, "pair", None)
    if cached is not None:
        return cached
    has_cc = hasattr(cv2, "CascadeClassifier")
    face = cv2.CascadeClassifier(FACE_CASCADE_PATH) if (has_cc and os.path.exists(FACE_CASCADE_PATH)) else None
    eye = cv2.CascadeClassifier(EYE_CASCADE_PATH) if (has_cc and os.path.exists(EYE_CASCADE_PATH)) else None
    if face is not None and face.empty():
        face = None
    if eye is not None and eye.empty():
        eye = None
    _CASCADE_TLS.pair = (face, eye)
    return face, eye


def sha256_file(path: Path, chunk_size: int = 4 * 1024 * 1024) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        while True:
            chunk = f.read(chunk_size)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


SINGLE_READ_MAX_BYTES = 32 * 1024 * 1024


def _decode_pil_to_rgb(pil_img: Image.Image, max_side: int) -> np.ndarray:
    pil_img = ImageOps.exif_transpose(pil_img)
    if pil_img.mode != "RGB":
        pil_img = pil_img.convert("RGB")
    pil_img.thumbnail((max_side, max_side), Image.Resampling.BILINEAR)
    return np.asarray(pil_img, dtype=np.uint8)


def decode_image_rgb_from_bytes(data: bytes, ext: str, max_side: int = 512) -> np.ndarray | None:
    """Decode already-read non-RAW photo bytes without a second disk open/read."""
    if ext in RAW_EXTS:
        return None
    try:
        with Image.open(io.BytesIO(data)) as pil_img:
            return _decode_pil_to_rgb(pil_img, max_side)
    except Exception:
        return None


def decode_image_gray_rgb(path: Path, max_side: int = 512) -> np.ndarray | None:
    """Decode photo/HEIC/RAW preview thumbnail to RGB uint8 numpy array (capped at max_side)."""
    ext = path.suffix.lower()
    pil_img: Image.Image | None = None
    try:
        if ext in RAW_EXTS and rawpy is not None:
            with rawpy.imread(str(path)) as raw:
                try:
                    thumb = raw.extract_thumb()
                    if thumb.format == rawpy.ThumbFormat.JPEG:
                        pil_img = Image.open(io.BytesIO(thumb.data))
                    elif thumb.format == rawpy.ThumbFormat.BITMAP:
                        pil_img = Image.fromarray(thumb.data)
                except Exception:
                    # Lightweight half-size fallback only if RAW has no embedded preview
                    rgb = raw.postprocess(half_size=True, use_camera_wb=True, no_auto_bright=True)
                    pil_img = Image.fromarray(rgb)
        else:
            pil_img = Image.open(path)

        if pil_img is None:
            return None
        with pil_img:
            return _decode_pil_to_rgb(pil_img, max_side)
    except Exception:
        return None


def compute_dhash_hex(gray: np.ndarray) -> str:
    small = cv2.resize(gray, (9, 8), interpolation=cv2.INTER_AREA)
    diff = small[:, 1:] > small[:, :-1]
    bits = 0
    for b in diff.flatten():
        bits = (bits << 1) | int(b)
    return f"{bits:016x}"


def compute_exposure_score(gray: np.ndarray) -> float:
    total = float(gray.size)
    if total <= 0:
        return 0.5
    mean = float(gray.mean()) / 255.0
    clipped_hi = float((gray >= 250).sum()) / total
    clipped_lo = float((gray <= 5).sum()) / total
    # Reward balanced midtones near 0.45 and penalize harsh clipping
    mid_score = max(0.0, 1.0 - abs(mean - 0.45) * 2.0)
    clip_penalty = min(0.8, (clipped_hi + clipped_lo) * 2.5)
    return max(0.0, min(1.0, mid_score * (1.0 - clip_penalty)))


def compute_faces_and_eyes(
    gray: np.ndarray,
    face_cascade: cv2.CascadeClassifier | None,
    eye_cascade: cv2.CascadeClassifier | None,
) -> tuple[int, float, float]:
    """Returns (faces_count, eyes_open_score [0..1], face_roi_sharpness)."""
    if face_cascade is None or face_cascade.empty():
        return 0, 0.0, 0.0
    h, w = gray.shape[:2]
    if h < 60 or w < 60:
        return 0, 0.0, 0.0
    faces = face_cascade.detectMultiScale(gray, scaleFactor=1.15, minNeighbors=5, minSize=(36, 36))
    count = int(len(faces))
    if count == 0:
        return 0, 0.0, 0.0

    best_face_sharp = 0.0
    eyes_hits = 0
    for (x, y, fw, fh) in faces[:4]:
        roi = gray[y : y + fh, x : x + fw]
        if roi.size > 0:
            lap_var = float(cv2.Laplacian(roi, cv2.CV_32F).var())
            best_face_sharp = max(best_face_sharp, lap_var)
        if eye_cascade is not None and not eye_cascade.empty():
            upper = roi[: max(1, int(fh * 0.6)), :]
            eyes = eye_cascade.detectMultiScale(upper, scaleFactor=1.1, minNeighbors=3, minSize=(10, 10))
            if len(eyes) >= 2:
                eyes_hits += 1
            elif len(eyes) == 1:
                eyes_hits += 0.5
    eyes_score = min(1.0, eyes_hits / min(count, 4))
    return count, float(eyes_score), best_face_sharp


def score_batch_sharpness(
    grays: list[np.ndarray],
    use_cuda: bool,
    lap_kernel: Any = None,
    sobel_x: Any = None,
    sobel_y: Any = None,
) -> tuple[list[float], bool]:
    """Computes comparable sharpness across CUDA FP16 conv2d and CPU OpenCV using identical resize & reflect padding.
    Returns (scores, used_cuda)."""
    if not grays:
        return [], False
    fixed = [cv2.resize(g, (384, 384), interpolation=cv2.INTER_AREA) for g in grays]
    if use_cuda and torch is not None and F is not None:
        try:
            arr = np.stack(fixed, axis=0)[:, None, :, :]
            t = torch.from_numpy(arr).to(device="cuda", dtype=torch.float16) / 255.0
            with torch.no_grad():
                t_pad = F.pad(t, (1, 1, 1, 1), mode="reflect")
                lap = F.conv2d(t_pad, lap_kernel, padding=0).float()
                lap_var = lap.var(dim=(1, 2, 3), unbiased=False) * (255.0 * 255.0)
                gx = F.conv2d(t_pad, sobel_x, padding=0).float()
                gy = F.conv2d(t_pad, sobel_y, padding=0).float()
                tenengrad = (gx * gx + gy * gy).mean(dim=(1, 2, 3)) * (255.0 * 255.0)
                combined = (0.7 * lap_var + 0.3 * (tenengrad * 0.12)).cpu().tolist()
            del t, t_pad, lap, gx, gy, lap_var, tenengrad
            return [float(v) if math.isfinite(float(v)) else 0.0 for v in combined], True
        except Exception:
            # Never crash if another GPU tenant (e.g. Ollama) momentarily grabs VRAM
            pass

    out: list[float] = []
    for g in fixed:
        g32 = g.astype(np.float32)
        lap_var = float(cv2.Laplacian(g32, cv2.CV_32F, borderType=cv2.BORDER_REFLECT_101).var())
        sx = cv2.Sobel(g32, cv2.CV_32F, 1, 0, ksize=3, borderType=cv2.BORDER_REFLECT_101)
        sy = cv2.Sobel(g32, cv2.CV_32F, 0, 1, ksize=3, borderType=cv2.BORDER_REFLECT_101)
        ten = float((sx * sx + sy * sy).mean()) * 0.12
        val = 0.7 * lap_var + 0.3 * ten
        out.append(val if math.isfinite(val) else 0.0)
    return out, False


def combined_quality_score(
    sharpness: float,
    exposure: float,
    faces_count: int,
    eyes_open: float,
    face_sharpness: float,
) -> float:
    sharpness = float(sharpness) if math.isfinite(float(sharpness)) else 0.0
    exposure = float(exposure) if math.isfinite(float(exposure)) else 0.0
    face_sharpness = float(face_sharpness) if math.isfinite(float(face_sharpness)) else 0.0
    eff_sharp = max(sharpness, face_sharpness * 1.15) if faces_count > 0 else sharpness
    # Soft log curve maps typical 20..2500 Laplacian variance cleanly to 0..100
    sharp_norm = min(1.0, np.log1p(max(0.0, eff_sharp)) / np.log1p(1800.0))
    score = 62.0 * sharp_norm + 20.0 * exposure
    if faces_count > 0:
        score += 18.0 * (0.4 + 0.6 * eyes_open)
    else:
        score += 10.0 * sharp_norm
    return round(float(max(0.0, min(100.0, score))), 1)


def init_cuda(force_cpu: bool, gpu_budget_mb: int) -> tuple[bool, str, Any, Any, Any]:
    if force_cpu or torch is None or not torch.cuda.is_available():
        return False, "cpu", None, None, None
    try:
        name = torch.cuda.get_device_name(0)
        free_b, total_b = torch.cuda.mem_get_info(0)
        free_mb = free_b / (1024 * 1024)
        total_mb = total_b / (1024 * 1024)
        if free_mb < 300:
            print(f"[gpu] {name} has only {free_mb:.0f} MiB free (<300 MiB safe floor) — falling back to CPU.", flush=True)
            return False, f"{name} (cpu-fallback:{free_mb:.0f}MiB-free)", None, None, None
        # Clamp per-process fraction safely inside budget so Ollama is never disturbed
        target_mb = min(float(gpu_budget_mb), free_mb * 0.60)
        frac = max(0.01, min(0.85, target_mb / max(1.0, total_mb)))
        torch.cuda.set_per_process_memory_fraction(frac, device=0)
        lap = torch.tensor([[[[0.0, 1.0, 0.0], [1.0, -4.0, 1.0], [0.0, 1.0, 0.0]]]], device="cuda", dtype=torch.float16)
        sx = torch.tensor([[[[-1.0, 0.0, 1.0], [-2.0, 0.0, 2.0], [-1.0, 0.0, 1.0]]]], device="cuda", dtype=torch.float16)
        sy = torch.tensor([[[[-1.0, -2.0, -1.0], [0.0, 0.0, 0.0], [1.0, 2.0, 1.0]]]], device="cuda", dtype=torch.float16)
        print(f"[gpu] Active: {name} | free={free_mb:.0f} MiB | budget={target_mb:.0f} MiB FP16", flush=True)
        return True, name, lap, sx, sy
    except Exception as exc:
        print(f"[gpu] Init failed ({exc}) — using CPU.", flush=True)
        return False, "cpu", None, None, None


def init_db(db_path: Path) -> sqlite3.Connection:
    db_path.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(str(db_path))
    conn.execute("PRAGMA journal_mode=WAL;")
    conn.execute("PRAGMA synchronous=NORMAL;")
    conn.execute(
        """
        CREATE TABLE IF NOT EXISTS files (
            rel_path TEXT PRIMARY KEY,
            filename TEXT NOT NULL,
            bytes INTEGER NOT NULL,
            mtime_ns INTEGER NOT NULL,
            schema_version INTEGER NOT NULL,
            is_video INTEGER NOT NULL,
            sha256 TEXT NOT NULL,
            dhash TEXT,
            sharpness REAL,
            quality_score REAL,
            faces_count INTEGER,
            eyes_open_score REAL,
            device_used TEXT
        )
        """
    )
    return conn


def hamming64(a: int, b: int) -> int:
    return (a ^ b).bit_count()


def cluster_duplicates(rows: list[tuple[Any, ...]]) -> tuple[dict[str, str], dict[str, str], int, int]:
    """Returns (exact_dup_map, near_dup_map, exact_group_count, near_group_count)."""
    by_sha: dict[str, list[str]] = defaultdict(list)
    by_dhash: dict[int, list[str]] = defaultdict(list)

    for r in rows:
        rel_path, _fname, fbytes, sha, dhash_hex = r[0], r[1], r[2], r[6], r[7]
        if sha and fbytes > 0:
            by_sha[sha].append(rel_path)
        if dhash_hex and len(dhash_hex) == 16:
            try:
                by_dhash[int(dhash_hex, 16)].append(rel_path)
            except ValueError:
                pass

    exact_map: dict[str, str] = {}
    exact_groups = 0
    for sha, paths in by_sha.items():
        if len(paths) >= 2:
            gid = f"sha:{sha[:12]}"
            exact_groups += 1
            for p in paths:
                exact_map[p] = gid

    # Deduplicate identical dHashes BEFORE 4 x 16-bit LSH band bucketing so dense identical groups never drop members
    unique_hashes = list(by_dhash.keys())
    bands: list[dict[int, list[int]]] = [defaultdict(list) for _ in range(4)]
    parent = list(range(len(unique_hashes)))

    def find(x: int) -> int:
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    def union(a: int, b: int) -> None:
        ra, rb = find(a), find(b)
        if ra != rb:
            parent[rb] = ra

    for idx, hv in enumerate(unique_hashes):
        for b in range(4):
            key = (hv >> (b * 16)) & 0xFFFF
            bucket = bands[b][key]
            # Cap extremely dense distinct-hash buckets to avoid pathological O(K^2)
            if len(bucket) < 128:
                for prev_idx in bucket:
                    if hamming64(hv, unique_hashes[prev_idx]) <= 3:
                        union(idx, prev_idx)
            bucket.append(idx)

    comps: dict[int, list[str]] = defaultdict(list)
    for idx, hv in enumerate(unique_hashes):
        comps[find(idx)].extend(by_dhash[hv])

    near_map: dict[str, str] = {}
    near_groups = 0
    for _root, paths in comps.items():
        if len(paths) >= 2:
            near_groups += 1
            gid = f"dhash:{near_groups}"
            for p in paths:
                near_map[p] = gid

    return exact_map, near_map, exact_groups, near_groups


def write_atomic_json(output_path: Path, payload: dict[str, Any]) -> None:
    output_path.parent.mkdir(parents=True, exist_ok=True)
    tmp = output_path.parent / f".{output_path.name}.{os.getpid()}.{threading.get_ident()}.tmp"
    with tmp.open("w", encoding="utf-8") as f:
        json.dump(payload, f, separators=(",", ":"), allow_nan=False)
    os.replace(tmp, output_path)


def _default_progress_path(cache_db: Path) -> Path:
    if cache_db.name == "cache.sqlite":
        return cache_db.parent / "progress.json"
    return cache_db.with_suffix(".progress.json")


def _write_progress_safe(progress_path: Path | None, payload: dict[str, Any]) -> None:
    if progress_path is None:
        return
    try:
        write_atomic_json(progress_path, payload)
    except OSError:
        pass


def discover_files(
    root: Path,
    limit: int | None,
    on_progress: Callable[[int], None] | None = None,
    should_stop: Callable[[], bool] | None = None,
) -> tuple[list[tuple[str, Path, int, int, bool]], bool, bool]:
    found: list[tuple[str, Path, int, int, bool]] = []
    had_errors = False
    stopped = False
    last_report = time.time()

    def _on_walk_err(_err: OSError) -> None:
        nonlocal had_errors
        had_errors = True

    for dirpath, dirnames, filenames in os.walk(root, onerror=_on_walk_err):
        if should_stop is not None and should_stop():
            stopped = True
            break
        dirnames[:] = sorted(d for d in dirnames if not d.startswith(".") and d != "@eaDir")
        for fn in sorted(filenames):
            if should_stop is not None and should_stop():
                stopped = True
                break
            if fn.startswith("."):
                continue
            p = Path(dirpath) / fn
            ext = p.suffix.lower()
            if ext not in SUPPORTED_EXTS:
                continue
            try:
                st = p.stat()
            except FileNotFoundError:
                continue
            except OSError:
                had_errors = True
                continue
            if not p.is_file() or st.st_size <= 0:
                continue
            rel = str(p.relative_to(root))
            found.append((rel, p, int(st.st_size), int(st.st_mtime_ns), ext in VIDEO_EXTS))
            if on_progress is not None and len(found) % 2000 == 0:
                now = time.time()
                if (now - last_report) >= 1.5:
                    on_progress(len(found))
                    last_report = now
            if limit and len(found) >= limit:
                return found, had_errors, False
        if stopped:
            break
    return found, had_errors, stopped


def export_snapshot(conn: sqlite3.Connection, output_json: Path, gpu_name: str, device_mode: str) -> dict[str, Any]:
    rows = conn.execute(
        "SELECT rel_path, filename, bytes, mtime_ns, schema_version, is_video, sha256, dhash, sharpness, quality_score, faces_count, eyes_open_score, device_used FROM files ORDER BY rel_path"
    ).fetchall()
    exact_map, near_map, exact_groups, near_groups = cluster_duplicates(rows)

    records = []
    for r in rows:
        rel_path = r[0]
        records.append(
            {
                "relPath": rel_path,
                "filename": r[1],
                "bytes": int(r[2]),
                "sha256": r[6],
                "dhash": r[7],
                "sharpness": r[8],
                "qualityScore": r[9],
                "facesCount": r[10],
                "eyesOpenScore": r[11],
                "exactDupGroupId": exact_map.get(rel_path),
                "nearDupGroupId": near_map.get(rel_path),
            }
        )

    payload = {
        "version": SCHEMA_VERSION,
        "generatedAt": dt.datetime.now(dt.timezone.utc).isoformat().replace("+00:00", "Z"),
        "gpuName": gpu_name,
        "deviceMode": device_mode,
        "totalFiles": len(records),
        "exactDupGroups": exact_groups,
        "nearDupGroups": near_groups,
        "files": records,
    }
    write_atomic_json(output_json, payload)
    return payload


def run_indexer(
    photos_dir: Path,
    cache_db: Path,
    output_json: Path,
    limit: int | None = None,
    io_workers: int = 6,
    batch_size: int = 16,
    checkpoint_every: int = 500,
    gpu_budget_mb: int = 450,
    force_cpu: bool = False,
    allow_empty_prune: bool = False,
    progress_json: Path | None = None,
) -> dict[str, Any]:
    t0 = time.time()
    prog_path = progress_json if progress_json is not None else _default_progress_path(cache_db)
    use_cuda, gpu_name, lap_k, sx_k, sy_k = init_cuda(force_cpu=force_cpu, gpu_budget_mb=gpu_budget_mb)
    device_mode = f"cuda:{gpu_name}" if use_cuda else "cpu"

    total_files = 0
    cached_at_start = 0
    todo_total = 0
    processed = 0
    failed_count = 0
    cur_mode = device_mode
    stop_requested = False
    prev_sigterm = None
    is_main_thread = threading.current_thread() is threading.main_thread()

    progress_lock = threading.Lock()
    last_progress_payload: dict[str, Any] | None = None
    heartbeat_stop = threading.Event()
    heartbeat_interval = 15.0

    def emit_progress(
        status: str,
        *,
        rate_per_sec: float = 0.0,
        eta_seconds: float | None = None,
        exact_dup_groups: int | None = None,
        near_dup_groups: int | None = None,
        error: str | None = None,
        total_override: int | None = None,
        completed_override: int | None = None,
        mode_override: str | None = None,
    ) -> None:
        nonlocal last_progress_payload
        tot = total_files if total_override is None else total_override
        comp = (cached_at_start + processed) if completed_override is None else completed_override
        payload_out = {
            "status": status,
            "totalFiles": int(tot),
            "cachedAtStart": int(cached_at_start),
            "todoTotal": int(todo_total),
            "processedInRun": int(processed),
            "completedFiles": int(comp),
            "failedCount": int(failed_count),
            "ratePerSec": round(float(rate_per_sec), 2),
            "etaSeconds": None if eta_seconds is None else round(float(eta_seconds), 1),
            "deviceMode": mode_override if mode_override is not None else cur_mode,
            "gpuName": gpu_name,
            "startedAt": t0,
            "updatedAt": time.time(),
            "exactDupGroups": exact_dup_groups,
            "nearDupGroups": near_dup_groups,
            "error": error,
        }
        with progress_lock:
            last_progress_payload = dict(payload_out)
        _write_progress_safe(prog_path, payload_out)

    def _heartbeat_loop() -> None:
        while not heartbeat_stop.wait(heartbeat_interval):
            with progress_lock:
                snap = dict(last_progress_payload) if last_progress_payload is not None else None
            if snap is None:
                continue
            if snap.get("status") not in ("scanning", "running", "exporting"):
                continue
            now_ts = time.time()
            if (now_ts - float(snap.get("updatedAt") or 0.0)) < heartbeat_interval:
                continue
            snap["updatedAt"] = now_ts
            with progress_lock:
                if last_progress_payload is not None and last_progress_payload.get("status") in ("scanning", "running", "exporting"):
                    last_progress_payload["updatedAt"] = now_ts
                else:
                    continue
            _write_progress_safe(prog_path, snap)

    heartbeat_thread = threading.Thread(target=_heartbeat_loop, name="indexer-heartbeat", daemon=True)
    if prog_path is not None:
        heartbeat_thread.start()

    def _handle_sigterm(_signum: int, _frame: Any) -> None:
        nonlocal stop_requested
        stop_requested = True

    if is_main_thread:
        prev_sigterm = signal.getsignal(signal.SIGTERM)
        signal.signal(signal.SIGTERM, _handle_sigterm)

    conn: sqlite3.Connection | None = None
    try:
        conn = init_db(cache_db)
        existing: dict[str, tuple[int, int, int]] = {}
        for rel_path, b, mt, sv in conn.execute("SELECT rel_path, bytes, mtime_ns, schema_version FROM files"):
            existing[rel_path] = (int(b), int(mt), int(sv))

        print(f"[scan] Walking {photos_dir} (limit={limit or 'all'})…", flush=True)
        emit_progress("scanning", total_override=0, completed_override=0)
        discovered, had_walk_errors, stopped_in_walk = discover_files(
            photos_dir,
            limit=limit,
            on_progress=lambda count: emit_progress("scanning", total_override=count, completed_override=0),
            should_stop=lambda: stop_requested,
        )

        if stopped_in_walk or stop_requested:
            emit_progress("paused", total_override=len(discovered), completed_override=0)
            print("[paused] Stopped during discovery on SIGTERM; existing export preserved.", flush=True)
            return {"version": SCHEMA_VERSION, "paused": True, "totalFiles": len(discovered), "completedFiles": 0}

        if limit is None and not had_walk_errors and photos_dir.is_dir():
            if len(discovered) == 0 and len(existing) > 0 and not allow_empty_prune:
                raise RuntimeError(
                    f"Source {photos_dir} yielded 0 media files while cache has {len(existing)} rows; "
                    "refusing to prune/overwrite (pass --allow-empty-prune if intentional)."
                )
            discovered_paths = {item[0] for item in discovered}
            stale = [(rp,) for rp in existing.keys() if rp not in discovered_paths]
            if stale:
                conn.executemany("DELETE FROM files WHERE rel_path = ?", stale)
                conn.commit()
                for (rp,) in stale:
                    existing.pop(rp, None)
                print(f"[prune] Removed {len(stale)} deleted/renamed path(s) from cache.", flush=True)

        todo = [item for item in discovered if existing.get(item[0]) != (item[2], item[3], SCHEMA_VERSION)]
        total_files = len(discovered)
        cached_at_start = len(discovered) - len(todo)
        todo_total = len(todo)
        print(f"[scan] Found {total_files} files ({cached_at_start} cached, {todo_total} to process).", flush=True)

        if stop_requested:
            emit_progress("paused", completed_override=cached_at_start)
            print("[paused] Stopped before processing on SIGTERM; existing export preserved.", flush=True)
            return {"version": SCHEMA_VERSION, "paused": True, "totalFiles": total_files, "completedFiles": cached_at_start}

        processing_t0 = time.time()
        last_progress_write = processing_t0
        emit_progress("running", rate_per_sec=0.0, eta_seconds=(0.0 if todo_total == 0 else None))

        def process_decode_and_hash(entry: tuple[str, Path, int, int, bool]) -> tuple[Any, np.ndarray | None]:
            rel, path, fbytes, mtime_ns, is_video = entry
            ext = path.suffix.lower()
            if not is_video and ext not in RAW_EXTS and fbytes <= SINGLE_READ_MAX_BYTES:
                try:
                    with path.open("rb") as f:
                        data = f.read(fbytes + 1)
                except OSError:
                    return ("FAILED", rel), None
                if len(data) != fbytes:
                    return ("FAILED", rel), None
                sha = hashlib.sha256(data).hexdigest()
                rgb = decode_image_rgb_from_bytes(data, ext)
                try:
                    st_after = path.stat()
                except OSError:
                    return ("FAILED", rel), None
                if int(st_after.st_size) != fbytes or int(st_after.st_mtime_ns) != mtime_ns:
                    return ("FAILED", rel), None
            else:
                try:
                    sha = sha256_file(path)
                except OSError:
                    return ("FAILED", rel), None
                if is_video:
                    try:
                        st_after = path.stat()
                    except OSError:
                        return ("FAILED", rel), None
                    if int(st_after.st_size) != fbytes or int(st_after.st_mtime_ns) != mtime_ns:
                        return ("FAILED", rel), None
                    return (rel, path.name, fbytes, mtime_ns, is_video, sha, None, None, None, None, None), None
                rgb = decode_image_gray_rgb(path)
                try:
                    st_after = path.stat()
                except OSError:
                    return ("FAILED", rel), None
                if int(st_after.st_size) != fbytes or int(st_after.st_mtime_ns) != mtime_ns:
                    return ("FAILED", rel), None
            if rgb is None:
                return (rel, path.name, fbytes, mtime_ns, is_video, sha, None, None, None, None, None), None
            gray = cv2.cvtColor(rgb, cv2.COLOR_RGB2GRAY)
            dhash = compute_dhash_hex(gray)
            exp = compute_exposure_score(gray)
            face_cascade, eye_cascade = get_worker_cascades()
            faces_count, eyes_open, face_sharp = compute_faces_and_eyes(gray, face_cascade, eye_cascade)
            return (rel, path.name, fbytes, mtime_ns, is_video, sha, dhash, exp, faces_count, eyes_open, face_sharp), gray

        since_checkpoint = 0
        any_cuda_used = False
        any_cuda_fallback = False

        max_in_flight = max(io_workers * 4, batch_size * 2)
        todo_iter = iter(todo)
        todo_exhausted = False
        in_flight_map: dict[concurrent.futures.Future[Any], str] = {}
        pending_img: list[tuple[Any, np.ndarray]] = []
        pending_db: list[tuple[Any, ...]] = []
        pending_failed: list[tuple[str]] = []
        last_img_flush = time.time()

        def flush_pending(force_img: bool, force_commit: bool) -> None:
            nonlocal processed, since_checkpoint, failed_count, any_cuda_used, any_cuda_fallback
            nonlocal cur_mode, last_progress_write, last_img_flush

            now = time.time()
            while pending_img and (force_img or len(pending_img) >= batch_size or (now - last_img_flush) >= 1.5):
                chunk_img = pending_img[:batch_size]
                del pending_img[:batch_size]
                grays = [g for _, g in chunk_img]
                sharp_vals, batch_used_cuda = score_batch_sharpness(grays, use_cuda=use_cuda, lap_kernel=lap_k, sobel_x=sx_k, sobel_y=sy_k)
                if batch_used_cuda:
                    any_cuda_used = True
                elif use_cuda and not any_cuda_fallback:
                    any_cuda_fallback = True
                    print("[warn] CUDA batch failed; fell back to CPU.", flush=True)
                batch_device = device_mode if batch_used_cuda else "cpu"
                for (meta, _gray), sharp in zip(chunk_img, sharp_vals):
                    rel, fname, fbytes, mtime_ns, is_video, sha, dhash, exp, faces_count, eyes_open, face_sharp = meta
                    q = combined_quality_score(sharp, exp, faces_count, eyes_open, face_sharp)
                    sharp_clean = round(float(sharp), 2) if math.isfinite(float(sharp)) else 0.0
                    pending_db.append(
                        (
                            rel,
                            fname,
                            fbytes,
                            mtime_ns,
                            SCHEMA_VERSION,
                            int(is_video),
                            sha,
                            dhash,
                            sharp_clean,
                            q,
                            int(faces_count),
                            round(float(eyes_open), 3),
                            batch_device,
                        )
                    )
                last_img_flush = now

            had_failures = bool(pending_failed)
            if pending_failed:
                failed_count += len(pending_failed)
                conn.executemany("DELETE FROM files WHERE rel_path = ?", pending_failed)
                pending_failed.clear()

            if pending_db:
                conn.executemany(
                    """
                    INSERT OR REPLACE INTO files (
                        rel_path, filename, bytes, mtime_ns, schema_version, is_video,
                        sha256, dhash, sharpness, quality_score, faces_count, eyes_open_score, device_used
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    pending_db,
                )
                processed += len(pending_db)
                since_checkpoint += len(pending_db)
                pending_db.clear()

            cur_mode = device_mode if (any_cuda_used and not any_cuda_fallback) else (f"{device_mode}+cpu-fallback" if any_cuda_used else "cpu")
            now = time.time()
            run_elapsed = max(0.05, now - processing_t0)
            rate = processed / run_elapsed
            remaining = max(0, todo_total - processed)
            eta = round(remaining / rate, 1) if rate > 0.05 and remaining > 0 else (0.0 if remaining == 0 else None)

            should_checkpoint = force_commit or since_checkpoint >= checkpoint_every or had_failures
            if should_checkpoint and (since_checkpoint > 0 or had_failures or force_commit):
                conn.commit()
                if since_checkpoint > 0 or had_failures:
                    since_checkpoint = 0
                    print(f"[progress] {processed}/{todo_total} processed ({rate:.1f} files/s, mode={cur_mode})", flush=True)

            if should_checkpoint or (now - last_progress_write) >= 2.0:
                emit_progress("running", rate_per_sec=rate, eta_seconds=eta, mode_override=cur_mode)
                last_progress_write = now

        pool = concurrent.futures.ThreadPoolExecutor(max_workers=io_workers)
        aborted = False

        def refill_pool() -> None:
            nonlocal todo_exhausted
            while not stop_requested and not todo_exhausted and len(in_flight_map) < max_in_flight:
                try:
                    entry = next(todo_iter)
                except StopIteration:
                    todo_exhausted = True
                    break
                fut = pool.submit(process_decode_and_hash, entry)
                in_flight_map[fut] = entry[0]

        try:
            refill_pool()
            while in_flight_map:
                if stop_requested:
                    break
                done, _pending = concurrent.futures.wait(
                    set(in_flight_map.keys()),
                    timeout=0.5,
                    return_when=concurrent.futures.FIRST_COMPLETED,
                )
                for fut in done:
                    in_flight_map.pop(fut)
                    # Propagate unexpected worker exceptions so systemic bugs preserve the prior snapshot
                    meta, gray = fut.result()
                    if meta is None:
                        continue
                    if isinstance(meta, tuple) and len(meta) == 2 and meta[0] == "FAILED":
                        rel = meta[1]
                        pending_failed.append((rel,))
                        print(f"[warn] Failed to read {rel}; dropping stale cache entry for retry.", flush=True)
                        continue
                    if gray is not None:
                        pending_img.append((meta, gray))
                    else:
                        rel, fname, fbytes, mtime_ns, is_video, sha = meta[:6]
                        pending_db.append((rel, fname, fbytes, mtime_ns, SCHEMA_VERSION, int(is_video), sha, None, None, None, None, None, "hash-only"))

                refill_pool()
                flush_pending(force_img=not in_flight_map, force_commit=not in_flight_map)

            if stop_requested:
                for fut in list(in_flight_map.keys()):
                    fut.cancel()
                in_flight_map.clear()
                flush_pending(force_img=True, force_commit=True)
                now = time.time()
                run_elapsed = max(0.05, now - processing_t0)
                rate = processed / run_elapsed
                remaining = max(0, todo_total - processed)
                eta = round(remaining / rate, 1) if rate > 0.05 and remaining > 0 else (0.0 if remaining == 0 else None)
                emit_progress("paused", rate_per_sec=rate, eta_seconds=eta, mode_override=cur_mode)
                print(f"[paused] {cached_at_start + processed}/{total_files} checkpointed on SIGTERM.", flush=True)
                return {"version": SCHEMA_VERSION, "paused": True, "totalFiles": total_files, "completedFiles": cached_at_start + processed}
        except BaseException:
            aborted = True
            for fut in list(in_flight_map.keys()):
                fut.cancel()
            raise
        finally:
            pool.shutdown(wait=not (stop_requested or aborted), cancel_futures=(stop_requested or aborted))

        final_device_mode = device_mode if (any_cuda_used and not any_cuda_fallback) else (f"{device_mode}+cpu-fallback" if any_cuda_used else ("cpu" if not todo else "cpu"))
        if not todo and use_cuda:
            # Preserve declared CUDA mode when every row was already cached from a previous run
            final_device_mode = device_mode
        cur_mode = final_device_mode

        if stop_requested:
            conn.commit()
            emit_progress("paused", completed_override=cached_at_start + processed, mode_override=final_device_mode)
            print(f"[paused] Stopped before export on SIGTERM; existing export preserved.", flush=True)
            return {"version": SCHEMA_VERSION, "paused": True, "totalFiles": total_files, "completedFiles": cached_at_start + processed}

        if limit is None and had_walk_errors:
            err_msg = "Incomplete full scan (traversal/stat errors); keeping existing snapshot unchanged."
            emit_progress("error", error=err_msg, mode_override=final_device_mode)
            print(f"[warn] {err_msg}", flush=True)
            return {"version": SCHEMA_VERSION, "incomplete": True, "totalFiles": len(existing)}

        emit_progress("exporting", eta_seconds=0.0, completed_override=cached_at_start + processed, mode_override=final_device_mode)
        payload = export_snapshot(conn, output_json, gpu_name=gpu_name, device_mode=final_device_mode)
        final_total = max(total_files, payload["totalFiles"])
        final_status = "partial" if failed_count > 0 else "completed"
        final_err = f"{failed_count} file(s) failed to read or changed during indexing; rerun to retry." if failed_count > 0 else None
        emit_progress(
            final_status,
            eta_seconds=0.0,
            total_override=final_total,
            completed_override=payload["totalFiles"],
            exact_dup_groups=payload["exactDupGroups"],
            near_dup_groups=payload["nearDupGroups"],
            error=final_err,
            mode_override=final_device_mode,
        )
        print(
            f"[done] total={payload['totalFiles']} failed={failed_count} exactDups={payload['exactDupGroups']} nearDups={payload['nearDupGroups']} elapsed={time.time() - t0:.1f}s -> {output_json}",
            flush=True,
        )
        return payload
    except Exception as exc:
        emit_progress("error", error=str(exc))
        raise
    finally:
        heartbeat_stop.set()
        if heartbeat_thread.is_alive():
            heartbeat_thread.join(timeout=1.0)
        if conn is not None:
            conn.close()
        if is_main_thread and prev_sigterm is not None:
            signal.signal(signal.SIGTERM, prev_sigterm)


def main() -> None:
    parser = argparse.ArgumentParser(description="PhotoSweep Unraid RTX A4000 Read-Only Intelligence Indexer")
    parser.add_argument("--photos-dir", default="/photos")
    parser.add_argument("--cache-db", default="/cache/cache.sqlite")
    parser.add_argument("--output-json", default="/output/unraid_index.json")
    parser.add_argument("--progress-json", default="")
    parser.add_argument("--limit", type=int, default=None)
    parser.add_argument("--io-workers", type=int, default=6)
    parser.add_argument("--batch-size", type=int, default=16)
    parser.add_argument("--checkpoint-every", type=int, default=500)
    parser.add_argument("--gpu-budget-mb", type=int, default=450)
    parser.add_argument("--force-cpu", action="store_true")
    parser.add_argument("--allow-empty-prune", action="store_true")
    args = parser.parse_args()

    run_indexer(
        photos_dir=Path(args.photos_dir),
        cache_db=Path(args.cache_db),
        output_json=Path(args.output_json),
        limit=args.limit,
        io_workers=args.io_workers,
        batch_size=args.batch_size,
        checkpoint_every=args.checkpoint_every,
        gpu_budget_mb=args.gpu_budget_mb,
        force_cpu=args.force_cpu,
        allow_empty_prune=args.allow_empty_prune,
        progress_json=Path(args.progress_json) if args.progress_json else None,
    )


if __name__ == "__main__":
    main()
