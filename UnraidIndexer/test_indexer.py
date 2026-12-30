import json
import math
import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

import indexer


class IndexerTests(unittest.TestCase):
    def _make_sharp_image(self, path: Path, color=(240, 240, 240), offset=0):
        img = Image.new("RGB", (320, 240), (18, 22, 28))
        draw = ImageDraw.Draw(img)
        for x in range(offset, 320, 24):
            draw.line([(x, 0), (x, 240)], fill=color, width=3)
        for y in range(0, 240, 24):
            draw.line([(0, y), (320, y)], fill=(80, 210, 190), width=2)
        draw.rectangle([90 + offset, 60, 230 + offset, 180], outline=(255, 190, 60), width=4)
        img.save(path, format="JPEG", quality=92)
        return img

    def test_exact_near_dups_sharpness_and_incremental_cache(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "photos"
            root.mkdir()
            db = Path(tmp) / "cache.sqlite"
            out = Path(tmp) / "unraid_index.json"

            sharp_path = root / "sharp.jpg"
            sharp_img = self._make_sharp_image(sharp_path)

            # Exact duplicate video bytes
            (root / "vid_a.mov").write_bytes(b"FAKEVIDEO" * 1000)
            (root / "vid_b.mov").write_bytes(b"FAKEVIDEO" * 1000)

            # Near-duplicate (slightly re-saved JPEG of same image)
            sharp_img.save(root / "sharp_resaved.jpg", format="JPEG", quality=70)

            # Heavily blurred version must score lower sharpness
            sharp_img.filter(ImageFilter.GaussianBlur(radius=6)).save(root / "blurry.jpg", format="JPEG", quality=90)

            # Distinct image should NOT match sharp near-dup group
            distinct = Image.new("RGB", (320, 240), (20, 40, 160))
            d_draw = ImageDraw.Draw(distinct)
            d_draw.ellipse([20, 20, 140, 220], fill=(240, 120, 40))
            distinct.save(root / "distinct.jpg", format="JPEG", quality=90)

            res1 = indexer.run_indexer(
                photos_dir=root,
                cache_db=db,
                output_json=out,
                force_cpu=True,
                batch_size=4,
                checkpoint_every=10,
            )
            self.assertEqual(res1["totalFiles"], 6)
            self.assertEqual(res1["exactDupGroups"], 1)
            self.assertGreaterEqual(res1["nearDupGroups"], 1)

            by_name = {f["filename"]: f for f in res1["files"]}
            self.assertEqual(by_name["vid_a.mov"]["exactDupGroupId"], by_name["vid_b.mov"]["exactDupGroupId"])
            self.assertIsNotNone(by_name["sharp.jpg"]["nearDupGroupId"])
            self.assertEqual(by_name["sharp.jpg"]["nearDupGroupId"], by_name["sharp_resaved.jpg"]["nearDupGroupId"])
            self.assertNotEqual(by_name["sharp.jpg"]["nearDupGroupId"], by_name["distinct.jpg"]["nearDupGroupId"])
            self.assertGreater(by_name["sharp.jpg"]["sharpness"], by_name["blurry.jpg"]["sharpness"])
            self.assertGreater(by_name["sharp.jpg"]["qualityScore"], by_name["blurry.jpg"]["qualityScore"])

            # Verify JSON contract on disk
            loaded = json.loads(out.read_text(encoding="utf-8"))
            self.assertEqual(loaded["version"], indexer.SCHEMA_VERSION)
            self.assertIn("generatedAt", loaded)

            # Second run should reuse cache cleanly
            res2 = indexer.run_indexer(photos_dir=root, cache_db=db, output_json=out, force_cpu=True)
            self.assertEqual(res2["totalFiles"], 6)

    def test_haar_cascades_available_and_thread_safe(self):
        face, eye = indexer.get_worker_cascades()
        self.assertIsNotNone(face, "OpenCV face Haar cascade must be present and loaded")
        self.assertIsNotNone(eye, "OpenCV eye Haar cascade must be present and loaded")

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "mixed"
            root.mkdir()
            db = Path(tmp) / "cache.sqlite"
            out = Path(tmp) / "idx.json"
            sizes = [(240, 180), (320, 240), (400, 260), (280, 280), (360, 200), (220, 310), (310, 220), (420, 290)]
            for i, (w, h) in enumerate(sizes):
                img = Image.new("RGB", (w, h), (30 + i * 10, 60, 90))
                d = ImageDraw.Draw(img)
                d.rectangle([20, 20, w - 20, h - 20], outline=(240, 220, 180), width=3)
                img.save(root / f"m_{i}.jpg", format="JPEG", quality=88)
            res = indexer.run_indexer(photos_dir=root, cache_db=db, output_json=out, io_workers=6, batch_size=8, force_cpu=True)
            self.assertEqual(res["totalFiles"], len(sizes))

    def test_uniform_gray_and_checkerboard_finite_and_cuda_parity(self):
        gray = np.full((240, 320), 128, dtype=np.uint8)
        checker = np.indices((384, 384)).sum(axis=0) % 2 * 255
        checker = checker.astype(np.uint8)

        cpu_scores, cpu_used_cuda = indexer.score_batch_sharpness([gray, checker], use_cuda=False)
        self.assertFalse(cpu_used_cuda)
        self.assertLessEqual(cpu_scores[0], 1e-3)
        self.assertTrue(all(math.isfinite(s) for s in cpu_scores))

        use_cuda, _name, lap_k, sx_k, sy_k = indexer.init_cuda(force_cpu=False, gpu_budget_mb=256)
        if use_cuda:
            cuda_scores, cuda_used = indexer.score_batch_sharpness([gray, checker], use_cuda=True, lap_kernel=lap_k, sobel_x=sx_k, sobel_y=sy_k)
            self.assertTrue(cuda_used, "CUDA scoring fell back to CPU unexpectedly")
            self.assertLessEqual(cuda_scores[0], 1e-1)
            self.assertTrue(all(math.isfinite(s) for s in cuda_scores))
            self.assertAlmostEqual(cuda_scores[0], cpu_scores[0], delta=1.0)
            self.assertLess(abs(cuda_scores[1] - cpu_scores[1]) / max(1.0, cpu_scores[1]), 0.10)

    def test_stale_rows_pruned_only_on_full_scan(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "photos"
            root.mkdir()
            db = Path(tmp) / "cache.sqlite"
            out = Path(tmp) / "idx.json"

            f1 = root / "clip_old.mov"
            f2 = root / "other.mov"
            f1.write_bytes(b"CLIPDATA" * 500)
            f2.write_bytes(b"OTHERDATA" * 500)

            res1 = indexer.run_indexer(photos_dir=root, cache_db=db, output_json=out, force_cpu=True)
            self.assertEqual(res1["totalFiles"], 2)
            self.assertEqual(res1["exactDupGroups"], 0)

            # Rename f1 -> clip_new.mov
            f1.rename(root / "clip_new.mov")

            # Limited run MUST NOT prune existing rows
            res_lim = indexer.run_indexer(photos_dir=root, cache_db=db, output_json=out, limit=1, force_cpu=True)
            self.assertGreaterEqual(res_lim["totalFiles"], 2)

            # Full scan MUST prune clip_old.mov so no ghost duplicate group remains
            res_full = indexer.run_indexer(photos_dir=root, cache_db=db, output_json=out, force_cpu=True)
            self.assertEqual(res_full["totalFiles"], 2)
            self.assertEqual(res_full["exactDupGroups"], 0)
            names = sorted(f["filename"] for f in res_full["files"])
            self.assertEqual(names, ["clip_new.mov", "other.mov"])

    def test_failed_refresh_drops_stale_hash_from_export(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "photos"
            root.mkdir()
            db = Path(tmp) / "cache.sqlite"
            out = Path(tmp) / "idx.json"

            f1 = root / "a.mov"
            f2 = root / "b.mov"
            f1.write_bytes(b"IDENTICAL" * 500)
            f2.write_bytes(b"IDENTICAL" * 500)

            res1 = indexer.run_indexer(photos_dir=root, cache_db=db, output_json=out, force_cpu=True)
            self.assertEqual(res1["exactDupGroups"], 1)

            # Mutate f1 size/mtime and simulate read failure during refresh
            f1.write_bytes(b"DIFFERENT" * 500)
            st = f1.stat()
            os.utime(f1, ns=(st.st_atime_ns, st.st_mtime_ns + 1_000_000_000))
            real_sha = indexer.sha256_file

            def flaky_sha(p: Path):
                if p.name == "a.mov":
                    raise OSError("simulated read error")
                return real_sha(p)

            with mock.patch.object(indexer, "sha256_file", side_effect=flaky_sha):
                res2 = indexer.run_indexer(photos_dir=root, cache_db=db, output_json=out, force_cpu=True)
            self.assertEqual(res2["exactDupGroups"], 0)
            self.assertEqual([f["filename"] for f in res2["files"]], ["b.mov"])

    def test_empty_source_refuses_to_prune_populated_cache(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "photos"
            root.mkdir()
            db = Path(tmp) / "cache.sqlite"
            out = Path(tmp) / "idx.json"
            f1 = root / "v1.mov"
            f1.write_bytes(b"DATA" * 500)
            res1 = indexer.run_indexer(photos_dir=root, cache_db=db, output_json=out, force_cpu=True)
            self.assertEqual(res1["totalFiles"], 1)
            f1.unlink()
            with self.assertRaises(RuntimeError):
                indexer.run_indexer(photos_dir=root, cache_db=db, output_json=out, force_cpu=True)
            # Original exported JSON remains untouched
            saved = json.loads(out.read_text(encoding="utf-8"))
            self.assertEqual(saved["totalFiles"], 1)

    def test_dense_identical_dhashes_all_grouped(self):
        rows = [
            (f"2026/01/01/img_{i}.jpg", f"img_{i}.jpg", 1000, 0, indexer.SCHEMA_VERSION, 0, f"sha{i}", "0123456789abcdef", 10.0, 50.0, 0, 0.0, "cpu")
            for i in range(130)
        ]
        _exact, near_map, _eg, ng = indexer.cluster_duplicates(rows)
        self.assertEqual(ng, 1)
        self.assertEqual(len(near_map), 130)
        self.assertEqual(len(set(near_map.values())), 1)

    def test_default_progress_path_and_completed_sidecar(self):
        self.assertEqual(
            indexer._default_progress_path(Path("/cache/cache.sqlite")),
            Path("/cache/progress.json"),
        )
        self.assertEqual(
            indexer._default_progress_path(Path("/cache/smoke_cache.sqlite")),
            Path("/cache/smoke_cache.progress.json"),
        )

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "photos"
            root.mkdir()
            db = Path(tmp) / "cache.sqlite"
            out = Path(tmp) / "unraid_index.json"
            prog = Path(tmp) / "progress.json"

            for i in range(4):
                self._make_sharp_image(root / f"img_{i}.jpg", offset=i * 5)
            (root / "dup_a.mov").write_bytes(b"SAMEVID" * 500)
            (root / "dup_b.mov").write_bytes(b"SAMEVID" * 500)

            res = indexer.run_indexer(
                photos_dir=root,
                cache_db=db,
                output_json=out,
                force_cpu=True,
                batch_size=3,
                checkpoint_every=3,
            )
            self.assertEqual(res["totalFiles"], 6)
            self.assertTrue(prog.is_file())
            p = json.loads(prog.read_text(encoding="utf-8"))
            self.assertEqual(p["status"], "completed")
            self.assertEqual(p["totalFiles"], 6)
            self.assertEqual(p["completedFiles"], 6)
            self.assertEqual(p["processedInRun"], 6)
            self.assertEqual(p["exactDupGroups"], 1)
            self.assertEqual(p["etaSeconds"], 0.0)
            self.assertEqual(p["failedCount"], 0)
            self.assertIsNone(p["error"])

    def test_failed_read_reports_partial_status_and_retains_total(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "photos"
            root.mkdir()
            db = Path(tmp) / "cache.sqlite"
            out = Path(tmp) / "unraid_index.json"
            prog = Path(tmp) / "progress.json"
            (root / "bad.mov").write_bytes(b"BAD" * 500)

            with mock.patch.object(indexer, "sha256_file", side_effect=OSError("disk read error")):
                res = indexer.run_indexer(photos_dir=root, cache_db=db, output_json=out, force_cpu=True)
            self.assertEqual(res["totalFiles"], 0)
            p = json.loads(prog.read_text(encoding="utf-8"))
            self.assertEqual(p["status"], "partial")
            self.assertEqual(p["totalFiles"], 1)
            self.assertEqual(p["completedFiles"], 0)
            self.assertEqual(p["failedCount"], 1)
            self.assertIsNotNone(p["error"])

    def test_sigterm_during_discovery_pauses_and_preserves_export(self):
        import signal
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "photos"
            root.mkdir()
            db = Path(tmp) / "cache.sqlite"
            out = Path(tmp) / "unraid_index.json"
            prog = Path(tmp) / "progress.json"
            (root / "a.mov").write_bytes(b"AAA" * 500)
            res1 = indexer.run_indexer(photos_dir=root, cache_db=db, output_json=out, force_cpu=True)
            self.assertEqual(res1["totalFiles"], 1)
            before_text = out.read_text(encoding="utf-8")
            before_mtime = out.stat().st_mtime_ns

            real_walk = indexer.os.walk
            def sigterm_walk(*args, **kwargs):
                signal.raise_signal(signal.SIGTERM)
                return real_walk(*args, **kwargs)

            with mock.patch.object(indexer.os, "walk", side_effect=sigterm_walk):
                res2 = indexer.run_indexer(photos_dir=root, cache_db=db, output_json=out, force_cpu=True)
            self.assertTrue(res2.get("paused"))
            self.assertEqual(out.read_text(encoding="utf-8"), before_text)
            self.assertEqual(out.stat().st_mtime_ns, before_mtime)
            p = json.loads(prog.read_text(encoding="utf-8"))
            self.assertEqual(p["status"], "paused")

    def test_single_read_hash_matches_streaming_and_sliding_window_avoids_stall(self):
        import threading
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "photos"
            root.mkdir()
            db = Path(tmp) / "cache.sqlite"
            out = Path(tmp) / "unraid_index.json"

            slow_img = root / "img_0_slow.jpg"
            self._make_sharp_image(slow_img, offset=0)
            expected_sha = indexer.sha256_file(slow_img)
            for i in range(1, 9):
                self._make_sharp_image(root / f"img_{i}.jpg", offset=i * 3)

            real_decode_bytes = indexer.decode_image_rgb_from_bytes
            slow_entered = threading.Event()
            release_slow = threading.Event()
            lock = threading.Lock()
            completed_before_slow = 0
            max_batch_seen = 0
            real_score = indexer.score_batch_sharpness

            def timed_decode(data: bytes, ext: str, max_side: int = 512):
                nonlocal completed_before_slow
                if len(data) == slow_img.stat().st_size and indexer.hashlib.sha256(data).hexdigest() == expected_sha:
                    slow_entered.set()
                    release_slow.wait(timeout=2.0)
                else:
                    res = real_decode_bytes(data, ext, max_side=max_side)
                    with lock:
                        if not release_slow.is_set():
                            completed_before_slow += 1
                            if completed_before_slow >= 6:
                                release_slow.set()
                    return res
                return real_decode_bytes(data, ext, max_side=max_side)

            def bounded_score(grays, **kwargs):
                nonlocal max_batch_seen
                max_batch_seen = max(max_batch_seen, len(grays))
                return real_score(grays, **kwargs)

            with mock.patch.object(indexer, "decode_image_rgb_from_bytes", side_effect=timed_decode), \
                 mock.patch.object(indexer, "score_batch_sharpness", side_effect=bounded_score):
                res = indexer.run_indexer(
                    photos_dir=root,
                    cache_db=db,
                    output_json=out,
                    io_workers=4,
                    batch_size=3,
                    force_cpu=True,
                )
            self.assertEqual(res["totalFiles"], 9)
            self.assertTrue(slow_entered.is_set())
            # Must prove work beyond the first batch (3) completed while slow_img was still blocked
            self.assertGreaterEqual(completed_before_slow, 6)
            self.assertLessEqual(max_batch_seen, 3)
            by_name = {f["filename"]: f for f in res["files"]}
            self.assertEqual(by_name["img_0_slow.jpg"]["sha256"], expected_sha)

    def test_single_read_detects_post_decode_mutation_and_unexpected_error_preserves_export(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "photos"
            root.mkdir()
            db = Path(tmp) / "cache.sqlite"
            out = Path(tmp) / "unraid_index.json"
            prog = Path(tmp) / "progress.json"

            img_path = root / "sample.jpg"
            self._make_sharp_image(img_path)
            res1 = indexer.run_indexer(photos_dir=root, cache_db=db, output_json=out, force_cpu=True)
            self.assertEqual(res1["totalFiles"], 1)
            prev_export = out.read_text(encoding="utf-8")

            # Mutate during decode -> must mark partial failure, NOT record stale hash
            self._make_sharp_image(img_path, offset=7)
            st = img_path.stat()
            os.utime(img_path, ns=(st.st_atime_ns, st.st_mtime_ns + 1_000_000_000))
            real_decode = indexer.decode_image_rgb_from_bytes

            def mutate_during_decode(data: bytes, ext: str, max_side: int = 512):
                out_rgb = real_decode(data, ext, max_side=max_side)
                self._make_sharp_image(img_path, offset=11)
                return out_rgb

            with mock.patch.object(indexer, "decode_image_rgb_from_bytes", side_effect=mutate_during_decode):
                res_mut = indexer.run_indexer(photos_dir=root, cache_db=db, output_json=out, force_cpu=True)
            self.assertEqual(res_mut["totalFiles"], 0)
            p_mut = json.loads(prog.read_text(encoding="utf-8"))
            self.assertEqual(p_mut["status"], "partial")
            self.assertEqual(p_mut["failedCount"], 1)

            # Unexpected worker exception must propagate and preserve prior export
            out.write_text(prev_export, encoding="utf-8")
            self._make_sharp_image(img_path, offset=15)
            with mock.patch.object(indexer, "get_worker_cascades", side_effect=RuntimeError("boom")):
                with self.assertRaises(RuntimeError):
                    indexer.run_indexer(photos_dir=root, cache_db=db, output_json=out, force_cpu=True)
            self.assertEqual(out.read_text(encoding="utf-8"), prev_export)


if __name__ == "__main__":
    unittest.main()
