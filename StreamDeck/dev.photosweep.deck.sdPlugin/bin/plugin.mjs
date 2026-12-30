#!/usr/bin/env node
/**
 * PhotoSweep Library Cleaner — Elgato Stream Deck + plugin (SDK v2, zero deps).
 *
 * Connects to Stream Deck via Node 24 WebSocket and to PhotoSweep's local
 * authenticated loopback TCP JSON-lines server discovered via:
 *   ~/Library/Application Support/PhotoSweep/streamdeck.json
 *
 * Safety features:
 * - Binds mutating commands to `expectedItemId` so auto-advance never hits the wrong asset.
 * - Coalesces rapid encoder ticks (40ms window) so spinning across 68k+ items stays smooth.
 * - Never sends silent delete on Huge Videos (`D` maps to HEVC transcode or disabled).
 * - Prominently labels burst-wide delete keys (`DEL BURST · N`).
 */

import crypto from "node:crypto";
import fs from "node:fs";
import net from "node:net";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __filename = fileURLToPath(import.meta.url);
const PLUGIN_ID = "dev.photosweep.deck";
const PLUS_PROFILE_NAME = "PhotoSweep Plus";

const THEME = {
  canvas: "#111318",
  card: "#191D24",
  elevated: "#232833",
  border: "#323A49",
  textPrimary: "#EDF2F7",
  textSecondary: "#AEB7C6",
  textMuted: "#7E8A9E",
  keep: "#29C78F",
  stripRaw: "#2ED4BF",
  downscale: "#7385FA",
  rawOnly: "#FA853D",
  stage: "#F5A838",
  moveAndDelete: "#F56B38",
  delete: "#F04A4D",
  nas: "#59DBAD",
};

const ACCENT_MAP = {
  keep: THEME.keep,
  stripRaw: THEME.stripRaw,
  downscale: THEME.downscale,
  rawOnly: THEME.rawOnly,
  stage: THEME.stage,
  moveAndDelete: THEME.moveAndDelete,
  delete: THEME.delete,
  muted: THEME.textMuted,
};

function escapeXml(str) {
  return String(str ?? "")
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");
}

function svgDataUri(svg) {
  return `data:image/svg+xml;base64,${Buffer.from(svg, "utf8").toString("base64")}`;
}

export function buildMeterSvg(fraction, fillColor = THEME.stripRaw, bgColor = "#252B36") {
  const f = typeof fraction === "number" && Number.isFinite(fraction) ? Math.max(0, Math.min(1, fraction)) : 0;
  const w = Math.max(0, Math.round(172 * f));
  return (
    `<svg xmlns="http://www.w3.org/2000/svg" width="176" height="12" viewBox="0 0 176 12">` +
    `<rect x="1" y="2" width="174" height="8" rx="4" fill="${bgColor}" stroke="#3E4759" stroke-width="1"/>` +
    (w > 0 ? `<rect x="2" y="3" width="${w}" height="6" rx="3" fill="${escapeXml(fillColor)}"/>` : "") +
    `</svg>`
  );
}

function glyphPath(glyph, color) {
  switch (glyph) {
    case "check":
      return `<path d="M52 64 L66 78 L93 48" fill="none" stroke="${color}" stroke-width="8" stroke-linecap="round" stroke-linejoin="round"/>`;
    case "scissors":
      return `<circle cx="56" cy="54" r="9" fill="none" stroke="${color}" stroke-width="5"/><circle cx="56" cy="76" r="9" fill="none" stroke="${color}" stroke-width="5"/><path d="M64 58 L92 78 M64 72 L92 50" stroke="${color}" stroke-width="5" stroke-linecap="round"/>`;
    case "film":
      return `<rect x="48" y="45" width="48" height="36" rx="5" fill="none" stroke="${color}" stroke-width="5"/><path d="M66 55 L82 63 L66 71 Z" fill="${color}"/>`;
    case "scale":
      return `<path d="M50 48 H66 V54 H58 L70 66 L66 70 L54 58 V66 H48 Z M94 80 H78 V74 H86 L74 62 L78 58 L90 70 V62 H96 Z" fill="${color}"/>`;
    case "sparkles":
      return `<path d="M72 40 L78 57 L96 63 L78 69 L72 86 L66 69 L48 63 L66 57 Z" fill="${color}"/>`;
    case "move":
      return `<rect x="48" y="54" width="38" height="28" rx="4" fill="none" stroke="${color}" stroke-width="5"/><path d="M68 62 L94 42 M80 42 H94 V56" fill="none" stroke="${color}" stroke-width="5" stroke-linecap="round" stroke-linejoin="round"/>`;
    case "trash":
      return `<path d="M52 52 H92 M62 52 V46 H82 V52 M57 52 L60 82 H84 L87 52" fill="none" stroke="${color}" stroke-width="5" stroke-linecap="round" stroke-linejoin="round"/>`;
    case "star":
      return `<path d="M72 42 L79 57 L96 59 L84 70 L87 86 L72 78 L57 86 L60 70 L48 59 L65 57 Z" fill="${color}"/>`;
    case "folder":
      return `<path d="M48 50 H66 L71 56 H96 V82 H48 Z" fill="none" stroke="${color}" stroke-width="5" stroke-linejoin="round"/>`;
    case "undo":
      return `<path d="M60 52 L48 64 L60 76 M49 64 H79 C87 64 92 69 92 76 C92 80 90 83 86 85" fill="none" stroke="${color}" stroke-width="5.5" stroke-linecap="round" stroke-linejoin="round"/>`;
    case "loupe":
      return `<rect x="48" y="46" width="48" height="36" rx="5" fill="none" stroke="${color}" stroke-width="5"/><circle cx="72" cy="64" r="9" fill="none" stroke="${color}" stroke-width="4.5"/>`;
    case "review":
      return `<path d="M72 40 L94 49 V64 C94 76 84 84 72 88 C60 84 50 76 50 64 V49 Z" fill="none" stroke="${color}" stroke-width="5" stroke-linejoin="round"/><path d="M63 64 L70 71 L82 57" fill="none" stroke="${color}" stroke-width="5" stroke-linecap="round" stroke-linejoin="round"/>`;
    case "offline":
    default:
      return `<circle cx="72" cy="64" r="14" fill="none" stroke="${color}" stroke-width="4.5" stroke-dasharray="6 5"/>`;
  }
}

export function renderKeySvg({
  label,
  sublabel = "",
  hotkey = "",
  accent = THEME.textSecondary,
  glyph = "offline",
  active = false,
  disabled = false,
  badge = null,
  dotColor = null,
}) {
  const bg = active ? accent : THEME.card;
  const ink = active ? "#0D1014" : disabled ? THEME.textMuted : accent;
  const labelInk = active ? "#0D1014" : disabled ? THEME.textMuted : THEME.textPrimary;
  const subInk = active ? "#141A21" : THEME.textSecondary;
  const border = active ? accent : disabled ? "#252B36" : `${accent}66`;

  const hotkeyChip = hotkey
    ? `<rect x="14" y="14" width="${Math.max(22, hotkey.length * 8 + 10)}" height="19" rx="5" fill="${active ? "rgba(0,0,0,0.2)" : "rgba(255,255,255,0.08)"}"/>` +
      `<text x="${14 + Math.max(22, hotkey.length * 8 + 10) / 2}" y="27.5" text-anchor="middle" font-family="SF Mono,Menlo,monospace" font-size="11" font-weight="700" fill="${active ? "#0D1014" : THEME.textSecondary}">${escapeXml(hotkey)}</text>`
    : "";

  const dotEl = dotColor
    ? `<circle cx="122" cy="23" r="6" fill="${escapeXml(dotColor)}" stroke="${bg}" stroke-width="2"/>`
    : "";

  const badgeText = badge ? String(badge).slice(0, 8) : "";
  const badgeW = badgeText ? Math.max(30, badgeText.length * 7.8 + 14) : 0;
  const badgeEl = badgeText
    ? `<rect x="${130 - badgeW}" y="13" width="${badgeW}" height="21" rx="10.5" fill="${active ? "#0D1014" : THEME.elevated}" stroke="${active ? "rgba(0,0,0,0.35)" : border}" stroke-width="1.5"/>` +
      `<text x="${130 - badgeW / 2}" y="27.5" text-anchor="middle" font-family="-apple-system,Helvetica,sans-serif" font-size="11" font-weight="700" fill="${active ? accent : THEME.textPrimary}">${escapeXml(badgeText)}</text>`
    : "";

  return (
    `<svg xmlns="http://www.w3.org/2000/svg" width="144" height="144" viewBox="0 0 144 144">` +
    `<rect x="0" y="0" width="144" height="144" fill="${THEME.canvas}"/>` +
    `<rect x="6" y="6" width="132" height="132" rx="22" fill="${bg}" stroke="${border}" stroke-width="${active ? 3 : 2}"/>` +
    hotkeyChip +
    (badgeEl || dotEl) +
    glyphPath(glyph, ink) +
    `<text x="72" y="109" text-anchor="middle" font-family="-apple-system,Helvetica,sans-serif" font-size="${label.length > 11 ? 13 : 15}" font-weight="800" fill="${labelInk}">${escapeXml(label)}</text>` +
    (sublabel ? `<text x="72" y="126" text-anchor="middle" font-family="-apple-system,Helvetica,sans-serif" font-size="11" font-weight="600" fill="${subInk}">${escapeXml(sublabel)}</text>` : "") +
    `</svg>`
  );
}

export function resolveSmartKey(slot, state, connected) {
  if (!connected || !state) {
    const names = ["KEEP", "CLEAN", "MOVE+DEL", "DELETE", "STAGE", "UNDO", "LOUPE", "REVIEW"];
    return {
      command: null,
      mutating: false,
      svgSpec: {
        label: names[slot - 1] || "OFFLINE",
        sublabel: slot === 8 ? "Launch App" : "Offline",
        accent: THEME.textMuted,
        glyph: "offline",
        disabled: true,
      },
    };
  }

  const dec = state.decision;
  const isBurst = Boolean(state.isBurst);
  const isBurstLoupe = isBurst && state.viewMode === "loupe";
  const isVideo = Boolean(state.isVideo);
  const busy = Boolean(state.isApplying);

  switch (slot) {
    case 1:
      return {
        command: "keep",
        mutating: true,
        svgSpec: {
          label: isBurst ? "KEEP ALL" : "KEEP",
          sublabel: isBurst ? `${state.burstFrameCount} frames` : (state.decision === "keep" ? "Selected" : ""),
          hotkey: "F",
          accent: THEME.keep,
          glyph: "check",
          active: dec === "keep",
          disabled: busy,
        },
      };
    case 2: {
      if (isVideo) {
        return {
          command: state.canTranscodeVideo ? "transcodeVideo" : null,
          mutating: Boolean(state.canTranscodeVideo),
          svgSpec: {
            label: state.canTranscodeVideo ? "HEVC" : "PROTECTED",
            sublabel: state.canTranscodeVideo ? "Transcode" : "Video",
            hotkey: state.canTranscodeVideo ? "H" : "",
            accent: state.canTranscodeVideo ? THEME.downscale : THEME.textMuted,
            glyph: "film",
            active: dec === "transcodeVideo",
            disabled: busy || !state.canTranscodeVideo,
          },
        };
      }
      const accent = ACCENT_MAP[state.primaryCleanAccent] || THEME.stripRaw;
      const glyph =
        state.category === "rawPlusJpeg" ? "scissors" :
        state.category === "bursts" ? "sparkles" :
        state.category === "standaloneRaw" ? "sparkles" : "scale";
      const active =
        (state.category === "rawPlusJpeg" && dec === "stripRaw") ||
        ((state.category === "largePhotos" || state.category === "standaloneRaw") && dec === "downscale") ||
        (state.category === "bursts" && dec === "keepBestDeleteRest");
      return {
        command: "primaryClean",
        mutating: true,
        svgSpec: {
          label: (state.primaryCleanLabel || "CLEAN").toUpperCase(),
          sublabel: isBurst ? `-${state.burstDeleteCount}` : state.savingsLabel,
          hotkey: "D",
          accent,
          glyph,
          active,
          disabled: busy || !state.canPrimaryClean,
          badge: isBurst && state.burstDeleteCount > 0 ? `-${state.burstDeleteCount}` : null,
        },
      };
    }
    case 3:
      return {
        command: "moveAndDelete",
        mutating: true,
        svgSpec: {
          label: "MOVE+DEL",
          sublabel: state.archiveDirConfigured ? "SHA-256" : "Set Dir",
          hotkey: "R",
          accent: THEME.moveAndDelete,
          glyph: "move",
          active: dec === "archiveAndDelete",
          disabled: busy,
          dotColor: state.archiveDirConfigured ? null : THEME.stage,
        },
      };
    case 4:
      return {
        command: "delete",
        mutating: true,
        svgSpec: {
          label: isBurst ? `DEL · ${state.burstFrameCount}` : (state.category === "rawPlusJpeg" ? "DEL BOTH" : "DELETE"),
          sublabel: isBurst ? "Entire Burst" : "Recent Del",
          hotkey: "X",
          accent: THEME.delete,
          glyph: "trash",
          active: dec === "delete",
          disabled: busy,
        },
      };
    case 5:
      if (isBurstLoupe) {
        return {
          command: "toggleKeeper",
          mutating: true,
          svgSpec: {
            label: state.isCurrentFrameKeeper ? "KEEPER" : "SET KEEP",
            sublabel: `Frame ${state.burstFrameIndex}/${state.burstFrameCount}`,
            hotkey: "T",
            accent: THEME.keep,
            glyph: "star",
            active: Boolean(state.isCurrentFrameKeeper),
            disabled: busy,
          },
        };
      }
      return {
        command: "stage",
        mutating: true,
        svgSpec: {
          label: "STAGE",
          sublabel: "Album",
          hotkey: "S",
          accent: THEME.stage,
          glyph: "folder",
          active: dec === "stageAlbum",
          disabled: busy,
        },
      };
    case 6:
      return {
        command: state.canUndo ? "undo" : null,
        mutating: true,
        svgSpec: {
          label: "UNDO",
          sublabel: state.canUndo ? `${state.undoCount} saved` : "Empty",
          hotkey: "Z",
          accent: THEME.textSecondary,
          glyph: "undo",
          disabled: busy || !state.canUndo,
          badge: state.undoCount > 0 ? String(state.undoCount) : null,
        },
      };
    case 7:
      return {
        command: "toggleLoupe",
        mutating: false,
        svgSpec: {
          label: state.viewMode === "loupe" ? "GRID" : "LOUPE",
          sublabel: state.viewMode === "loupe" ? "Overview" : "Inspect",
          hotkey: "G",
          accent: THEME.stripRaw,
          glyph: "loupe",
          active: state.viewMode === "loupe",
          disabled: false,
        },
      };
    case 8: {
      const count = Number(state.queuedCount || 0);
      return {
        command: "openApply",
        mutating: false,
        svgSpec: {
          label: "REVIEW",
          sublabel: count > 0 ? state.queuedBytesLabel : "Queue Empty",
          hotkey: "⌘↩",
          accent: count > 0 ? THEME.nas : THEME.textSecondary,
          glyph: "review",
          active: count > 0 && Boolean(state.modalOpen),
          disabled: false,
          badge: count > 0 ? String(count) : null,
        },
      };
    }
    default:
      return { command: null, mutating: false, svgSpec: { label: "—", glyph: "offline", disabled: true } };
  }
}

export function resolveSmartDial(slot, state, connected) {
  if (!connected || !state) {
    return {
      layout: "dial_meter.json",
      rotate: null,
      press: null,
      feedback: {
        heading: "PHOTOSWEEP",
        amount: "Offline",
        detail: "Open app to connect",
        meter: svgDataUri(buildMeterSvg(0, THEME.textMuted)),
      },
    };
  }

  switch (slot) {
    case 1: {
      const inBurstLoupe = Boolean(state.isBurst) && state.viewMode === "loupe";
      const idx = inBurstLoupe ? Number(state.burstFrameIndex || 0) : Number(state.itemIndex || 0);
      const total = Math.max(1, inBurstLoupe ? Number(state.burstFrameCount || 1) : Number(state.itemCount || 1));
      return {
        layout: "dial_meter.json",
        rotate: "navigate",
        press: inBurstLoupe ? "toggleKeeper" : "toggleLoupe",
        feedback: {
          heading: inBurstLoupe ? "BURST FRAME" : "ITEM SCRUB",
          amount: total > 0 && idx > 0 ? `${idx}/${total}` : "0/0",
          detail: inBurstLoupe
            ? (state.isCurrentFrameKeeper ? "★ Keeper · Tap toggle" : "Tap: Mark Keeper")
            : `${state.sizeLabel} · ${state.decisionLabel}`,
          meter: svgDataUri(buildMeterSvg(idx / total, inBurstLoupe ? THEME.stage : THEME.stripRaw)),
        },
      };
    }
    case 2: {
      const catIdx = Number(state.categoryIndex || 0);
      return {
        layout: "dial_meter.json",
        rotate: "cycleCategory",
        press: "nextUndecided",
        feedback: {
          heading: "BUCKET (TAP: NEXT)",
          amount: state.categoryLabel || "RAW + JPEG",
          detail: `${state.categoryCount} · ${state.categoryBytesLabel}`,
          meter: svgDataUri(buildMeterSvg((catIdx + 1) / 5, ACCENT_MAP[state.primaryCleanAccent] || THEME.stripRaw)),
        },
      };
    }
    case 3: {
      const isVidLoupe = Boolean(state.isVideo) && state.viewMode === "loupe";
      return {
        layout: "dial_meter.json",
        rotate: "cycleSort",
        press: isVidLoupe ? "togglePlay" : "toggleZoom",
        feedback: {
          heading: isVidLoupe ? "SORT · TAP PLAY" : "SORT · TAP ZOOM",
          amount: (state.sortLabel || "Largest").replace(" First", ""),
          detail: isVidLoupe ? (state.isPlaying ? "Playing" : "Paused") : (state.zoom100 ? "100% Pixel" : "Fit View"),
          meter: svgDataUri(buildMeterSvg(state.zoom100 || state.isPlaying ? 1 : 0.35, THEME.downscale)),
        },
      };
    }
    case 4: {
      const heading =
        state.category === "bursts" ? "GROUP · TAP CLEAR" :
        (state.category === "hugeVideos" || state.category === "largePhotos") ? "MIN MB · TAP CLEAR" :
        "FILTER · TAP CLEAR";
      return {
        layout: "dial_meter.json",
        rotate: "cycleThresholdOrStatus",
        press: "clear",
        feedback: {
          heading,
          amount: state.thresholdLabel || "All",
          detail: state.queuedCount > 0 ? `Queue: ${state.queuedCount} (${state.queuedBytesLabel})` : state.statusFilterLabel,
          meter: svgDataUri(buildMeterSvg(state.queuedCount > 0 ? 0.8 : 0.25, state.queuedCount > 0 ? THEME.nas : THEME.textSecondary)),
        },
      };
    }
    default:
      return {
        layout: "dial_meter.json",
        rotate: null,
        press: null,
        feedback: { heading: "—", amount: "—", detail: "", meter: svgDataUri(buildMeterSvg(0)) },
      };
  }
}

export function createTickCoalescer(sendFn, delayMs = 40) {
  const buckets = new Map();
  return {
    push(key, command, delta) {
      if (!delta) return;
      const existing = buckets.get(key);
      if (existing) {
        existing.ticks += delta;
        return;
      }
      const entry = { command, ticks: delta, timer: null };
      entry.timer = setTimeout(() => {
        buckets.delete(key);
        if (entry.ticks !== 0) {
          sendFn(entry.command, { ticks: entry.ticks });
        }
      }, delayMs);
      buckets.set(key, entry);
    },
    clear() {
      for (const entry of buckets.values()) clearTimeout(entry.timer);
      buckets.clear();
    },
  };
}

export function readDiscovery() {
  const file =
    process.env.PHOTOSWEEP_STREAMDECK_DISCOVERY ||
    path.join(os.homedir(), "Library", "Application Support", "PhotoSweep", "streamdeck.json");
  try {
    const raw = fs.readFileSync(file, "utf8");
    const parsed = JSON.parse(raw);
    if (parsed && parsed.host && Number.isInteger(parsed.port) && parsed.token) {
      return parsed;
    }
  } catch {
    return null;
  }
  return null;
}

function parseArgs(argv) {
  const out = {};
  for (let i = 0; i < argv.length; i += 2) {
    out[argv[i]] = argv[i + 1];
  }
  return out;
}

function startPlugin(argv) {
  const args = parseArgs(argv);
  const port = Number(args["-port"]);
  const pluginUUID = args["-pluginUUID"];
  const registerEvent = args["-registerEvent"];
  if (!port || !pluginUUID || !registerEvent) {
    process.exit(64);
  }

  const ws = new WebSocket(`ws://127.0.0.1:${port}`);
  const contexts = new Map();
  const pending = new Map();

  let sock = null;
  let authed = false;
  let buf = "";
  let appState = null;
  let reconnectTimer = null;
  let closed = false;

  const sendSD = (obj) => {
    if (ws.readyState === WebSocket.OPEN) {
      ws.send(JSON.stringify(obj));
    }
  };

  const renderContext = (context, item) => {
    const { short, encoder } = item;
    if (short.startsWith("smartkey") && !encoder) {
      const slot = Number(short.slice("smartkey".length));
      const spec = resolveSmartKey(slot, appState, authed);
      const sig = JSON.stringify(spec.svgSpec);
      if (item.imageSig !== sig) {
        const uri = svgDataUri(renderKeySvg(spec.svgSpec));
        sendSD({ event: "setImage", context, payload: { image: uri, target: 0 } });
        item.imageSig = sig;
      }
      return;
    }

    if (short.startsWith("smartdial") && encoder) {
      const slot = Number(short.slice("smartdial".length));
      const spec = resolveSmartDial(slot, appState, authed);
      if (item.layout !== spec.layout) {
        sendSD({ event: "setFeedbackLayout", context, payload: { layout: spec.layout } });
        item.layout = spec.layout;
        item.feedbackSig = "";
      }
      const fbSig = JSON.stringify(spec.feedback);
      if (item.feedbackSig !== fbSig) {
        sendSD({ event: "setFeedback", context, payload: spec.feedback });
        item.feedbackSig = fbSig;
      }
    }
  };

  const renderAll = () => {
    for (const [context, item] of contexts.entries()) {
      renderContext(context, item);
    }
  };

  const sendCommand = (context, command, payload = {}) => {
    if (!authed || !sock || sock.destroyed) {
      if (context) sendSD({ event: "showAlert", context });
      return;
    }
    const id = crypto.randomUUID();
    const timer = setTimeout(() => {
      const entry = pending.get(id);
      if (entry) {
        pending.delete(id);
        if (entry.context) sendSD({ event: "showAlert", context: entry.context });
      }
    }, 1500);
    pending.set(id, { context, timer });
    sock.write(`${JSON.stringify({ type: "command", id, command, payload })}\n`);
  };

  const coalescer = createTickCoalescer((command, payload) => {
    sendCommand(null, command, payload);
  }, 40);

  const clearPending = () => {
    for (const { timer } of pending.values()) clearTimeout(timer);
    pending.clear();
  };

  const scheduleReconnect = () => {
    if (closed || reconnectTimer) return;
    reconnectTimer = setTimeout(() => {
      reconnectTimer = null;
      connectApp();
    }, 1000);
  };

  const connectApp = () => {
    if (closed || (sock && !sock.destroyed)) return;
    const info = readDiscovery();
    if (!info) {
      scheduleReconnect();
      return;
    }
    buf = "";
    const conn = net.createConnection({ host: info.host, port: info.port });
    sock = conn;

    conn.on("connect", () => {
      conn.write(`${JSON.stringify({ type: "hello", token: info.token, client: PLUGIN_ID })}\n`);
    });

    conn.on("data", (chunk) => {
      buf += chunk.toString("utf8");
      while (true) {
        const nl = buf.indexOf("\n");
        if (nl < 0) break;
        const line = buf.slice(0, nl).trim();
        buf = buf.slice(nl + 1);
        if (!line) continue;
        let msg;
        try { msg = JSON.parse(line); } catch { continue; }
        if (msg.type === "hello_ack") {
          if (msg.ok) {
            authed = true;
            renderAll();
          } else {
            conn.destroy();
          }
        } else if (msg.type === "state" && msg.state) {
          appState = msg.state;
          renderAll();
        } else if (msg.type === "ack" && msg.id) {
          const entry = pending.get(msg.id);
          if (entry) {
            clearTimeout(entry.timer);
            pending.delete(msg.id);
            if (!msg.ok && entry.context) {
              sendSD({ event: "showAlert", context: entry.context });
            }
          }
        }
      }
    });

    conn.on("error", () => {});
    conn.on("close", () => {
      if (sock === conn) sock = null;
      authed = false;
      appState = null;
      coalescer.clear();
      clearPending();
      renderAll();
      scheduleReconnect();
    });
  };

  const offerProfileOnce = (packet) => {
    const device = packet.device;
    const info = packet.deviceInfo;
    if (!device || !info || info.type !== 7) return;
    const marker = path.join(
      os.homedir(),
      "Library",
      "Application Support",
      "PhotoSweep",
      "StreamDeck",
      "offer-photosweep-plus"
    );
    try {
      const stat = fs.lstatSync(marker);
      if (!stat.isFile() || stat.isSymbolicLink()) return;
      sendSD({
        event: "switchToProfile",
        context: pluginUUID,
        device,
        payload: { profile: PLUS_PROFILE_NAME },
      });
      fs.unlinkSync(marker);
    } catch {
      // marker not present
    }
  };

  ws.addEventListener("open", () => {
    sendSD({ event: registerEvent, uuid: pluginUUID });
    connectApp();
  });

  ws.addEventListener("message", (evt) => {
    let packet;
    try { packet = JSON.parse(String(evt.data)); } catch { return; }
    const { event, context, action, payload } = packet;
    if (event === "deviceDidConnect") {
      offerProfileOnce(packet);
      return;
    }
    if (!context || typeof action !== "string" || !action.startsWith(`${PLUGIN_ID}.`)) return;
    const short = action.slice(PLUGIN_ID.length + 1);
    const body = payload || {};

    if (event === "willAppear") {
      const item = { short, encoder: body.controller === "Encoder", pressed: false, imageSig: "", layout: "", feedbackSig: "" };
      contexts.set(context, item);
      renderContext(context, item);
      return;
    }

    const item = contexts.get(context);
    if (!item) return;

    if (event === "willDisappear") {
      contexts.delete(context);
      return;
    }

    if (event === "keyDown" && !item.encoder && short.startsWith("smartkey")) {
      const slot = Number(short.slice("smartkey".length));
      const spec = resolveSmartKey(slot, appState, authed);
      if (!spec.command) return;
      const cmdPayload = spec.mutating && spec.command !== "undo" && appState?.itemId
        ? {
            expectedItemId: appState.itemId,
            ...(spec.command === "toggleKeeper" && appState.burstFrameId ? { expectedFrameId: appState.burstFrameId } : {}),
          }
        : {};
      sendCommand(context, spec.command, cmdPayload);
      return;
    }

    if (event === "dialDown" && item.encoder) {
      item.pressed = true;
      return;
    }

    if (event === "dialRotate" && item.encoder && short.startsWith("smartdial")) {
      item.pressed = false;
      const slot = Number(short.slice("smartdial".length));
      const spec = resolveSmartDial(slot, appState, authed);
      const ticks = Number(body.ticks || 0);
      if (spec.rotate && ticks !== 0) {
        coalescer.push(context, spec.rotate, ticks);
      }
      return;
    }

    if (event === "dialUp" && item.encoder && short.startsWith("smartdial")) {
      const wasPressed = item.pressed;
      item.pressed = false;
      if (wasPressed) {
        const slot = Number(short.slice("smartdial".length));
        const spec = resolveSmartDial(slot, appState, authed);
        if (spec.press) {
          const cmdPayload = (spec.press === "clear" || spec.press === "toggleKeeper") && appState?.itemId
            ? {
                expectedItemId: appState.itemId,
                ...(spec.press === "toggleKeeper" && appState.burstFrameId ? { expectedFrameId: appState.burstFrameId } : {}),
              }
            : {};
          sendCommand(context, spec.press, cmdPayload);
        }
      }
      return;
    }

    if (event === "touchTap" && item.encoder && short.startsWith("smartdial")) {
      const slot = Number(short.slice("smartdial".length));
      const spec = resolveSmartDial(slot, appState, authed);
      if (spec.press) {
        const cmdPayload = (spec.press === "clear" || spec.press === "toggleKeeper") && appState?.itemId
          ? { expectedItemId: appState.itemId }
          : {};
        sendCommand(context, spec.press, cmdPayload);
      }
    }
  });

  ws.addEventListener("close", () => {
    closed = true;
    coalescer.clear();
    if (reconnectTimer) clearTimeout(reconnectTimer);
    clearPending();
    if (sock && !sock.destroyed) sock.destroy();
  });

  ws.addEventListener("error", () => {
    try { ws.close(); } catch {}
  });
}

if (process.argv[1] && path.resolve(process.argv[1]) === __filename && process.argv.includes("-port")) {
  startPlugin(process.argv.slice(2));
}
