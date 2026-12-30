#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PLUGIN_SRC="$REPO_ROOT/StreamDeck/dev.photosweep.deck.sdPlugin"
DEST_ROOT="$HOME/Library/Application Support/com.elgato.StreamDeck/Plugins"
PLUGIN_DEST="$DEST_ROOT/dev.photosweep.deck.sdPlugin"
MARKER_DIR="$HOME/Library/Application Support/PhotoSweep/StreamDeck"

echo "==> Checking Stream Deck plugin syntax & manifest"
node --check "$PLUGIN_SRC/bin/plugin.mjs"
python3 -m json.tool "$PLUGIN_SRC/manifest.json" > /dev/null
python3 -m json.tool "$PLUGIN_SRC/dial_meter.json" > /dev/null

if [ ! -f "$PLUGIN_SRC/images/plugin@2x.png" ]; then
  echo "==> Rendering Stream Deck icons"
  swift "$REPO_ROOT/StreamDeck/render-icons.swift" "$PLUGIN_SRC/images"
fi

if [ ! -f "$PLUGIN_SRC/PhotoSweep Plus.streamDeckProfile" ]; then
  echo "==> Building PhotoSweep Plus.streamDeckProfile"
  python3 "$REPO_ROOT/StreamDeck/build-profile.py" "$PLUGIN_SRC/PhotoSweep Plus.streamDeckProfile"
fi

echo "==> Installing dev.photosweep.deck.sdPlugin (preserving all other plugins)"
mkdir -p "$DEST_ROOT"
rm -rf "$PLUGIN_DEST"
cp -R "$PLUGIN_SRC" "$PLUGIN_DEST"
chmod +x "$PLUGIN_DEST/bin/plugin.mjs"

mkdir -p "$MARKER_DIR"
touch "$MARKER_DIR/offer-photosweep-plus"

echo "==> Installed cleanly to: $PLUGIN_DEST"
echo "    Note: Stream Deck app was NOT restarted to avoid interrupting active plugins."
echo "    Restart Elgato Stream Deck when ready to load PhotoSweep Library Cleaner,"
echo "    or open '$PLUGIN_DEST/PhotoSweep Plus.streamDeckProfile' to import the preset."
