#!/usr/bin/env bash
set -euo pipefail

UNRAID_HOST="${UNRAID_HOST:-root@unraid.local}"
REMOTE_DIR="/mnt/user/appdata/photosweep-indexer"
OUTPUT_DIR="/mnt/user/Media/PhotoSweep-Index"
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MODE="${1:---smoke-test}"

echo "==> Syncing UnraidIndexer/ to ${UNRAID_HOST}:${REMOTE_DIR}"
ssh -o BatchMode=yes "$UNRAID_HOST" "mkdir -p '${REMOTE_DIR}' '${OUTPUT_DIR}'"
tar -C "$REPO_ROOT/UnraidIndexer" -czf - Dockerfile docker-compose.yml indexer.py test_indexer.py media_server.py test_media_server.py \
  | ssh -o BatchMode=yes "$UNRAID_HOST" "tar -C '${REMOTE_DIR}' -xzf -"

echo "==> Building photosweep-a4000-indexer:latest on Unraid"
ssh -o BatchMode=yes "$UNRAID_HOST" "cd '${REMOTE_DIR}' && docker build -t photosweep-a4000-indexer:latest ."

echo "==> Verifying /mnt/user/Media/Photos is mounted and non-empty on ${UNRAID_HOST}"
ssh -o BatchMode=yes "$UNRAID_HOST" "test -d /mnt/user/Media/Photos && [ -n \"\$(ls -A /mnt/user/Media/Photos 2>/dev/null | head -n 1)\" ]" || {
  echo "ERROR: /mnt/user/Media/Photos is missing or empty on ${UNRAID_HOST}; refusing to run indexer." >&2
  exit 1
}

if [ "$MODE" = "--smoke-test" ]; then
  echo "==> Running unit tests inside Unraid container (with GPU access for CUDA parity)"
  ssh -o BatchMode=yes "$UNRAID_HOST" "docker run --rm --gpus all --entrypoint python3 -v '${REMOTE_DIR}/test_indexer.py:/app/test_indexer.py:ro' photosweep-a4000-indexer:latest -m unittest /app/test_indexer.py"

  echo "==> Running isolated 120-file RTX A4000 read-only smoke test (production index & Ollama untouched)"
  ssh -o BatchMode=yes "$UNRAID_HOST" "rm -f '${REMOTE_DIR}/smoke_cache.sqlite' '${REMOTE_DIR}/smoke_index.json' && \
    docker run --rm --gpus all \
    --mount type=bind,source=/mnt/user/Media/Photos,target=/photos,readonly \
    -v '${REMOTE_DIR}:/cache' \
    photosweep-a4000-indexer:latest \
    --photos-dir /photos \
    --cache-db /cache/smoke_cache.sqlite \
    --output-json /cache/smoke_index.json \
    --limit 120 \
    --gpu-budget-mb 450 \
    --checkpoint-every 60 \
    --io-workers 6"

  echo "==> Checking GPU & isolated smoke JSON health"
  ssh -o BatchMode=yes "$UNRAID_HOST" "nvidia-smi --query-gpu=name,memory.used,memory.free --format=csv,noheader; python3 - <<'PY'
import json
with open('${REMOTE_DIR}/smoke_index.json', encoding='utf-8') as f:
    d = json.load(f)
assert d['version'] == 2, f\"unexpected version: {d['version']}\"
assert d['totalFiles'] == 120, f\"unexpected totalFiles: {d['totalFiles']}\"
assert d['deviceMode'].startswith('cuda:'), f\"expected active CUDA mode, got: {d['deviceMode']}\"
print({k: d[k] for k in ('version', 'totalFiles', 'deviceMode', 'exactDupGroups', 'nearDupGroups')})
PY"

elif [ "$MODE" = "--start-full" ]; then
  echo "==> Starting detached full read-only RTX A4000 index container"
  ssh -o BatchMode=yes "$UNRAID_HOST" "HOST_CPUS=\$(nproc 2>/dev/null || echo 4); \
    CPUS=${INDEXER_CPUS:-12}; \
    if [ \"\$CPUS\" -gt \"\$HOST_CPUS\" ]; then CPUS=\"\$HOST_CPUS\"; fi; \
    docker rm -f photosweep-a4000-indexer 2>/dev/null || true; \
    docker run -d --name photosweep-a4000-indexer --gpus all --cpus=\"\$CPUS\" --restart no \
    --mount type=bind,source=/mnt/user/Media/Photos,target=/photos,readonly \
    -v '${REMOTE_DIR}:/cache' \
    -v '${OUTPUT_DIR}:/output' \
    photosweep-a4000-indexer:latest \
    --photos-dir /photos \
    --cache-db /cache/cache.sqlite \
    --output-json /output/unraid_index.json \
    --progress-json /cache/progress.json \
    --gpu-budget-mb 450 \
    --checkpoint-every 500 \
    --batch-size 48 \
    --io-workers 12"
  echo "==> Started! Monitor with: ssh ${UNRAID_HOST} 'docker logs -f --tail 20 photosweep-a4000-indexer'"
else
  echo "Usage: $0 [--smoke-test | --start-full]"
  exit 1
fi
