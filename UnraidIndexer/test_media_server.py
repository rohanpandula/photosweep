#!/usr/bin/env python3
import json
import sys
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.parse
import urllib.request
from http.server import ThreadingHTTPServer
from pathlib import Path

from PIL import Image, TiffImagePlugin

sys.path.insert(0, str(Path(__file__).resolve().parent))
import media_server


class MediaServerTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.photos = self.root / "photos"
        self.cache = self.root / "cache"
        (self.photos / "2026/01/01").mkdir(parents=True)

        # Uncompressed 16-bit grayscale/RGB TIFF with Software tag
        tiff_path = self.photos / "2026/01/01/sample.tif"
        img = Image.new("RGB", (64, 48), color=(40, 120, 200))
        info = TiffImagePlugin.ImageFileDirectory_v2()
        info[259] = 1
        info[305] = "Adobe Photoshop Lightroom Classic 14.2 (Macintosh)"
        img.save(tiff_path, format="TIFF", tiffinfo=info)

        # Standard JPEG (must never report compression="Uncompressed")
        jpg_path = self.photos / "2026/01/01/sample.jpg"
        img.save(jpg_path, format="JPEG", quality=85)

        self.store = media_server.MediaCacheStore(self.photos, self.cache, workers=2, max_side=256)
        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), media_server.make_handler(self.store))
        self.port = self.httpd.server_address[1]
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self) -> None:
        self.httpd.shutdown()
        self.httpd.server_close()
        self.tmp.cleanup()

    def _url(self, path: str) -> str:
        return f"http://127.0.0.1:{self.port}{path}"

    def _post(self, path: str, payload: dict) -> dict:
        req = urllib.request.Request(
            self._url(path),
            data=json.dumps(payload).encode("utf-8"),
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        with urllib.request.urlopen(req, timeout=5) as resp:
            return json.loads(resp.read().decode("utf-8"))

    def test_rejects_traversal_and_absolute_paths(self) -> None:
        self.assertIsNone(media_server.resolve_safe_photo_path(self.photos, "../secret.txt"))
        self.assertIsNone(media_server.resolve_safe_photo_path(self.photos, "/etc/passwd"))
        self.assertIsNone(media_server.resolve_safe_photo_path(self.photos, "2026/../../secret.jpg"))
        self.assertIsNone(media_server.resolve_safe_photo_path(self.photos, "2026/a\x00b.jpg"))

        with self.assertRaises(urllib.error.HTTPError) as ctx:
            urllib.request.urlopen(self._url("/thumb?path=../etc/passwd"))
        self.assertEqual(ctx.exception.code, 400)

    def test_health_thumb_and_provenance_batch(self) -> None:
        with urllib.request.urlopen(self._url("/health")) as resp:
            h = json.loads(resp.read().decode("utf-8"))
            self.assertTrue(h["ok"])

        prov = self._post("/provenance/batch", {
            "paths": ["2026/01/01/sample.tif", "2026/01/01/sample.jpg"],
            "computeMissing": True,
        })
        tif_info = prov["items"]["2026/01/01/sample.tif"]
        self.assertEqual(tif_info["bitDepth"], 8)
        self.assertEqual(tif_info["colorModel"], "RGB")
        self.assertEqual(tif_info["compression"], "Uncompressed")
        self.assertIn("Lightroom Classic 14.2", tif_info["software"])

        jpg_info = prov["items"]["2026/01/01/sample.jpg"]
        self.assertEqual(jpg_info["bitDepth"], 8)
        self.assertIsNone(jpg_info["compression"])

        q = urllib.parse.urlencode({"path": "2026/01/01/sample.tif", "size": 256})
        with urllib.request.urlopen(self._url(f"/thumb?{q}")) as resp:
            self.assertEqual(resp.headers.get("Content-Type"), "image/jpeg")
            jpeg_bytes = resp.read()
            self.assertTrue(jpeg_bytes.startswith(b"\xff\xd8"))

    def test_warm_and_cancel(self) -> None:
        start = self._post("/warm", {
            "paths": ["2026/01/01/sample.tif", "2026/01/01/sample.jpg", "2026/01/01/sample.tif"],
            "maxSide": 256,
        })
        self.assertEqual(start["total"], 2)
        for _ in range(40):
            with urllib.request.urlopen(self._url("/warm/status")) as resp:
                st = json.loads(resp.read().decode("utf-8"))
            if st["status"] != "running":
                break
            time.sleep(0.05)
        self.assertEqual(st["status"], "completed")
        self.assertEqual(st["processed"], 2)
        cancelled = self._post("/warm/cancel", {})
        self.assertIn(cancelled["status"], ("cancelled", "completed"))

    def test_canonical_size_reuse_file_replacement_plus_path_and_png16(self) -> None:
        # Warmed 640px cache must satisfy 440px request as a cache hit
        tif = self.photos / "2026/01/01/sample.tif"
        status1, _, _ = self.store.ensure_item("2026/01/01/sample.tif", tif, max_side=640, need_thumb=True)
        self.assertEqual(status1, "generated")
        status2, _, _ = self.store.ensure_item("2026/01/01/sample.tif", tif, max_side=440, need_thumb=True)
        self.assertEqual(status2, "hit")

        # File replacement invalidates old thumbnail bytes and clears stale software metadata
        replaced = self.photos / "2026/01/01/replace.jpg"
        Image.new("RGB", (64, 48), color=(255, 0, 0)).save(replaced, format="JPEG", quality=90)
        old_bytes = self.store.ensure_item("2026/01/01/replace.jpg", replaced, max_side=640, need_thumb=True)[2]
        time.sleep(0.02)
        Image.new("RGB", (80, 60), color=(0, 0, 255)).save(replaced, format="JPEG", quality=90)
        _ = self.store.get_provenance_batch(["2026/01/01/replace.jpg"], compute_missing=True)
        st3, _, new_bytes = self.store.ensure_item("2026/01/01/replace.jpg", replaced, max_side=640, need_thumb=True)
        self.assertEqual(st3, "generated")
        self.assertNotEqual(old_bytes, new_bytes)

        # Literal '+' in path resolves accurately over HTTP
        plus_path = self.photos / "2026/01/01/IMG+1.jpg"
        Image.new("RGB", (32, 32), color=(0, 255, 0)).save(plus_path, format="JPEG", quality=90)
        with urllib.request.urlopen(self._url("/thumb?path=2026/01/01/IMG%2B1.jpg&size=640")) as resp:
            self.assertEqual(resp.headers.get("Cache-Control"), "no-store")
            self.assertTrue(resp.read().startswith(b"\xff\xd8"))

        # 16-bit PNG IHDR bit depth must report 16, never Pillow's decoded 8
        png16_path = self.photos / "2026/01/01/depth16.png"
        import struct, zlib
        def chunk(tag: bytes, data: bytes) -> bytes:
            return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xffffffff)
        ihdr = struct.pack(">IIBBBBB", 4, 4, 16, 2, 0, 0, 0)
        raw = b"".join(b"\x00" + (b"\x00\x80\x00\x40\x00\xc0" * 4) for _ in range(4))
        png16_path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))
        prov = media_server.extract_provenance(png16_path)
        self.assertIsNotNone(prov)
        self.assertEqual(prov["bitDepth"], 16)

    def test_indexer_status_endpoint_and_health_inclusion(self) -> None:
        # 1. Idle when neither progress.json nor output JSON are configured/present
        with urllib.request.urlopen(self._url("/indexer/status")) as resp:
            self.assertEqual(resp.headers.get("Cache-Control"), "no-store")
            idle = json.loads(resp.read().decode("utf-8"))
        self.assertFalse(idle["available"])
        self.assertEqual(idle["status"], "idle")

        with urllib.request.urlopen(self._url("/health")) as resp:
            h = json.loads(resp.read().decode("utf-8"))
        self.assertIn("indexerStatus", h)
        self.assertEqual(h["indexerStatus"]["status"], "idle")

        # 2. Configure progress + output paths
        prog_path = self.root / "progress.json"
        out_path = self.root / "unraid_index.json"
        self.store.indexer_progress_path = prog_path
        self.store.indexer_output_path = out_path

        # Fallback to output JSON header metadata when progress.json does not exist
        out_payload = {
            "version": 2,
            "generatedAt": "2026-12-30T17:00:00Z",
            "gpuName": "NVIDIA RTX A4000",
            "deviceMode": "cuda:NVIDIA RTX A4000",
            "totalFiles": 230711,
            "exactDupGroups": 148,
            "nearDupGroups": 412,
            "files": [{"relPath": "a.jpg"}],
        }
        out_path.write_text(json.dumps(out_payload, separators=(",", ":")), encoding="utf-8")
        with urllib.request.urlopen(self._url("/indexer/status")) as resp:
            fallback = json.loads(resp.read().decode("utf-8"))
        self.assertTrue(fallback["available"])
        self.assertEqual(fallback["status"], "completed")
        self.assertEqual(fallback["totalFiles"], 230711)
        self.assertEqual(fallback["exactDupGroups"], 148)
        self.assertEqual(fallback["nearDupGroups"], 412)
        self.assertEqual(fallback["indexTotalFiles"], 230711)

        # Active running state from progress.json
        prog_path.write_text(
            json.dumps({
                "status": "running",
                "totalFiles": 230711,
                "cachedAtStart": 35000,
                "todoTotal": 195711,
                "processedInRun": 2420,
                "completedFiles": 37420,
                "ratePerSec": 7.8,
                "etaSeconds": 24780.0,
                "deviceMode": "cuda:NVIDIA RTX A4000",
                "gpuName": "NVIDIA RTX A4000",
                "updatedAt": time.time(),
            }),
            encoding="utf-8",
        )
        with urllib.request.urlopen(self._url("/indexer/status")) as resp:
            running = json.loads(resp.read().decode("utf-8"))
        self.assertTrue(running["available"])
        self.assertEqual(running["status"], "running")
        self.assertEqual(running["completedFiles"], 37420)
        self.assertEqual(running["indexTotalFiles"], 230711)

        # Stale active progress downgrades to "stalled"
        prog_path.write_text(
            json.dumps({
                "status": "running",
                "totalFiles": 230711,
                "completedFiles": 37420,
                "updatedAt": time.time() - 300.0,
            }),
            encoding="utf-8",
        )
        with urllib.request.urlopen(self._url("/indexer/status")) as resp:
            stalled = json.loads(resp.read().decode("utf-8"))
        self.assertEqual(stalled["status"], "stalled")

        # Completed progress with missing exported JSON downgrades to error
        out_path.unlink()
        prog_path.write_text(
            json.dumps({
                "status": "completed",
                "totalFiles": 230711,
                "completedFiles": 230711,
                "updatedAt": time.time(),
            }),
            encoding="utf-8",
        )
        with urllib.request.urlopen(self._url("/indexer/status")) as resp:
            missing_export = json.loads(resp.read().decode("utf-8"))
        self.assertEqual(missing_export["status"], "error")
        self.assertIn("missing", missing_export["error"])

        # Malformed sidecar must not break /health
        prog_path.write_text(json.dumps({"status": "running", "totalFiles": "N/A", "updatedAt": "bad"}), encoding="utf-8")
        with urllib.request.urlopen(self._url("/health")) as resp:
            h2 = json.loads(resp.read().decode("utf-8"))
        self.assertTrue(h2["ok"])
        self.assertEqual(h2["indexerStatus"]["totalFiles"], 0)


if __name__ == "__main__":
    unittest.main()
