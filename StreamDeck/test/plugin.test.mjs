import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

import {
  buildMeterSvg,
  createTickCoalescer,
  renderKeySvg,
  resolveSmartDial,
  resolveSmartKey,
} from "../dev.photosweep.deck.sdPlugin/bin/plugin.mjs";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const PLUGIN_DIR = path.resolve(__dirname, "../dev.photosweep.deck.sdPlugin");

function sampleState(overrides = {}) {
  return {
    category: "rawPlusJpeg",
    categoryIndex: 0,
    categoryLabel: "RAW + JPEG",
    categoryCount: 42,
    categoryBytesLabel: "1.4 GB",
    viewMode: "grid",
    itemIndex: 3,
    itemCount: 42,
    itemId: "item-3",
    filename: "DSC08492.ARW",
    sizeLabel: "69 MB",
    savingsLabel: "62 MB",
    decision: "undecided",
    decisionLabel: "—",
    canPrimaryClean: true,
    canTranscodeVideo: false,
    primaryCleanLabel: "Strip RAW",
    primaryCleanAccent: "stripRaw",
    burstDeleteLabel: "DELETE",
    isBurst: false,
    burstFrameIndex: 0,
    burstFrameCount: 0,
    burstKeeperCount: 0,
    burstDeleteCount: 0,
    isCurrentFrameKeeper: false,
    isVideo: false,
    isPlaying: false,
    zoom100: false,
    nasVerified: true,
    sortOption: "largestFirst",
    sortLabel: "Largest First",
    thresholdLabel: "All",
    statusFilterLabel: "All",
    queuedCount: 4,
    queuedBytesLabel: "2.1 GB",
    canUndo: true,
    undoCount: 6,
    archiveDirConfigured: true,
    isApplying: false,
    isScanning: false,
    modalOpen: false,
    ...overrides,
  };
}

test("offline keys render muted SVG without commands", () => {
  for (let slot = 1; slot <= 8; slot++) {
    const k = resolveSmartKey(slot, null, false);
    assert.equal(k.command, null);
    const svg = renderKeySvg(k.svgSpec);
    assert.ok(svg.startsWith("<svg "));
    assert.ok(svg.endsWith("</svg>"));
  }
  const dial = resolveSmartDial(1, null, false);
  assert.equal(dial.rotate, null);
  assert.equal(dial.press, null);
  assert.equal(dial.feedback.amount, "Offline");
});

test("video bucket maps key 2 to HEVC (never silent delete) and disables protected subtypes", () => {
  const normalVid = sampleState({
    category: "hugeVideos",
    categoryIndex: 1,
    categoryLabel: "Huge Videos",
    isVideo: true,
    canPrimaryClean: false,
    canTranscodeVideo: true,
    primaryCleanLabel: "HEVC",
    primaryCleanAccent: "downscale",
  });
  const k2 = resolveSmartKey(2, normalVid, true);
  assert.equal(k2.command, "transcodeVideo");
  assert.equal(k2.mutating, true);
  assert.equal(k2.svgSpec.label, "HEVC");

  const protectedVid = sampleState({ ...normalVid, canTranscodeVideo: false });
  const k2p = resolveSmartKey(2, protectedVid, true);
  assert.equal(k2p.command, null);
  assert.equal(k2p.svgSpec.label, "PROTECTED");
});

test("burst loupe prominently labels DEL · N and flips key 5 to Keeper toggle", () => {
  const burstState = sampleState({
    category: "bursts",
    categoryIndex: 3,
    categoryLabel: "Bursts",
    viewMode: "loupe",
    isBurst: true,
    burstFrameIndex: 4,
    burstFrameCount: 17,
    burstKeeperCount: 2,
    burstDeleteCount: 15,
    isCurrentFrameKeeper: true,
    primaryCleanLabel: "Keep Best",
    primaryCleanAccent: "stage",
  });
  const k4 = resolveSmartKey(4, burstState, true);
  assert.equal(k4.command, "delete");
  assert.equal(k4.svgSpec.label, "DEL · 17");
  assert.equal(k4.svgSpec.sublabel, "Entire Burst");

  const k5 = resolveSmartKey(5, burstState, true);
  assert.equal(k5.command, "toggleKeeper");
  assert.equal(k5.svgSpec.active, true);

  const d1 = resolveSmartDial(1, burstState, true);
  assert.equal(d1.press, "toggleKeeper");
  assert.equal(d1.feedback.amount, "4/17");
});

test("tick coalescer batches rapid encoder rotations", async () => {
  const sent = [];
  const c = createTickCoalescer((cmd, payload) => sent.push({ cmd, payload }), 20);
  c.push("d1", "navigate", 1);
  c.push("d1", "navigate", 1);
  c.push("d1", "navigate", -1);
  c.push("d1", "navigate", 2);
  await new Promise((r) => setTimeout(r, 50));
  assert.deepEqual(sent, [{ cmd: "navigate", payload: { ticks: 3 } }]);
});

test("manifest.json, dial_meter.json, and profile exist and parse cleanly", () => {
  const manifest = JSON.parse(fs.readFileSync(path.join(PLUGIN_DIR, "manifest.json"), "utf8"));
  assert.equal(manifest.UUID, "dev.photosweep.deck");
  assert.equal(manifest.SDKVersion, 2);
  assert.equal(manifest.Actions.length, 12);

  const layout = JSON.parse(fs.readFileSync(path.join(PLUGIN_DIR, "dial_meter.json"), "utf8"));
  assert.equal(layout.id, "PhotoSweepDialMeter");

  const meterSvg = buildMeterSvg(0.6);
  assert.ok(meterSvg.includes("<svg"));
});
