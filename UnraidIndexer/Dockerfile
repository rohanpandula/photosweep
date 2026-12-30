FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1

RUN apt-get update && apt-get install -y --no-install-recommends \
    libglib2.0-0 \
    libgl1 \
    libgomp1 \
    libraw23 \
    && rm -rf /var/lib/apt/lists/*

RUN pip install --no-cache-dir \
    numpy \
    pillow \
    pillow-heif \
    rawpy \
    "opencv-python-headless>=4.9,<5" \
    && pip install --no-cache-dir torch --index-url https://download.pytorch.org/whl/cu124

WORKDIR /app
COPY indexer.py /app/indexer.py
COPY media_server.py /app/media_server.py

ENTRYPOINT ["python3", "/app/indexer.py"]
