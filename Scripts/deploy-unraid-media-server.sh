#!/usr/bin/env bash
set -euo pipefail

UNRAID_HOST="${UNRAID_HOST:-root@unraid.local}"
REMOTE_DIR="/mnt/user/appdata/photosweep-indexer"
OUTPUT_DIR="/mnt/user/Media/PhotoSweep-Index"
CACHE_DIR="${CACHE_DIR:-/mnt/ssdcache/appdata/photosweep-media-server}"
PORT="${PORT:-8791}"
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"

echo "==> Syncing UnraidIndexer/ to ${UNRAID_HOST}:${REMOTE_DIR}"
ssh -o BatchMode=yes "$UNRAID_HOST" "mkdir -p '${REMOTE_DIR}' '${OUTPUT_DIR}' '${CACHE_DIR}'"
tar -C "$REPO_ROOT/UnraidIndexer" -czf - Dockerfile docker-compose.yml indexer.py test_indexer.py media_server.py test_media_server.py \
  | ssh -o BatchMode=yes "$UNRAID_HOST" "tar -C '${REMOTE_DIR}' -xzf -"

echo "==> Building photosweep-a4000-indexer:latest on Unraid"
ssh -o BatchMode=yes "$UNRAID_HOST" "cd '${REMOTE_DIR}' && docker build -t photosweep-a4000-indexer:latest ."

echo "==> Verifying /mnt/user/Media/Photos is mounted and non-empty on ${UNRAID_HOST}"
ssh -o BatchMode=yes "$UNRAID_HOST" "test -d /mnt/user/Media/Photos && [ -n \"\$(ls -A /mnt/user/Media/Photos 2>/dev/null | head -n 1)\" ]" || {
  echo "ERROR: /mnt/user/Media/Photos is missing or empty on ${UNRAID_HOST}; refusing to start server." >&2
  exit 1
}

echo "==> Running media server unit tests inside container"
ssh -o BatchMode=yes "$UNRAID_HOST" "docker run --rm --entrypoint python3 -v '${REMOTE_DIR}/test_media_server.py:/app/test_media_server.py:ro' photosweep-a4000-indexer:latest -m unittest /app/test_media_server.py"

echo "==> Replacing only photosweep-media-server on port ${PORT} (cache=${CACHE_DIR})"
ssh -o BatchMode=yes "$UNRAID_HOST" "docker rm -f photosweep-media-server 2>/dev/null || true
  docker run -d --name photosweep-media-server \
    --restart unless-stopped \
    --cpus=4 \
    --mount type=bind,source=/mnt/user/Media/Photos,target=/photos,readonly \
    --mount type=bind,source='${REMOTE_DIR}',target=/indexer-cache,readonly \
    --mount type=bind,source='${OUTPUT_DIR}',target=/indexer-output,readonly \
    -v '${CACHE_DIR}:/cache' \
    -p '${PORT}:8791' \
    --entrypoint python3 \
    photosweep-a4000-indexer:latest \
    /app/media_server.py \
    --photos-dir /photos \
    --cache-dir /cache \
    --host 0.0.0.0 \
    --port 8791 \
    --workers 6 \
    --max-side 640 \
    --indexer-progress /indexer-cache/progress.json \
    --indexer-output /indexer-output/unraid_index.json"

echo "==> Verifying /health endpoint"
ssh -o BatchMode=yes "$UNRAID_HOST" "sleep 2 && curl -sf http://127.0.0.1:${PORT}/health && echo ''"
