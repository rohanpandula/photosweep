"use strict";

const $ = selector => document.querySelector(selector);
const all = selector => [...document.querySelectorAll(selector)];
const icon = name => `<svg aria-hidden="true"><use href="#${name}"/></svg>`;

const buckets = [
  { name: "RAW + JPEG", icon: "pair", color: "teal", clean: "Strip RAW", caption: "Check paired files and see what stays with the JPEG." },
  { name: "Huge Videos", icon: "video", color: "blue", clean: "HEVC", caption: "Review HEVC Easy Wins, duplicates, and protected video subtypes." },
  { name: "Large Photos", icon: "photo", color: "indigo", clean: "Downscale", caption: "Inspect file provenance, related versions, and live RTX A4000 indexing alongside smart batches." },
  { name: "Bursts", icon: "burst", color: "amber", clean: "Keep Best", caption: "Step through the filmstrip to toggle keepers across Apple Bursts and rapid-fire shots." },
  { name: "RAW Only", icon: "raw", color: "orange", clean: "Convert", caption: "Review standalone RAW files before converting to 16-bit Display P3." }
];
const views = [...buckets];
views.splice(1, 0, { name: "Side-by-Side Loupe", icon: "loupe", color: "teal", caption: "Compare RAW and JPEG side by side." });
views.splice(4, 0, { name: "Sibling Compare", icon: "photo", color: "indigo", caption: "Compare a 612 MB TIFF against its edited JPEG sibling before deleting either copy." });

function tabs(selector, items, panel, onChange) {
  const group = $(selector);
  group.innerHTML = items.map(({ name, icon: glyph, color }, index) =>
    `<button type="button" role="tab" id="${panel}-${index}" aria-controls="${panel}" style="--accent:var(--${color})">${icon(glyph)}${name}</button>`
  ).join("");
  const buttons = [...group.children];
  let mounted = false;
  function select(index, focus = false) {
    buttons.forEach((button, i) => {
      button.tabIndex = i === index ? 0 : -1;
      button.setAttribute("aria-selected", i === index);
    });
    $("#" + panel).setAttribute("aria-labelledby", buttons[index].id);
    onChange(index);
    if (mounted) {
      buttons[index].scrollIntoView({ block: "nearest", inline: "nearest" });
    }
    mounted = true;
    if (focus) buttons[index].focus({ preventScroll: true });
  }
  buttons.forEach((button, i) => {
    button.onclick = () => select(i);
    button.onkeydown = event => {
      const n = buttons.length;
      const next = { ArrowLeft: (i + n - 1) % n, ArrowRight: (i + 1) % n, Home: 0, End: n - 1 }[event.key];
      if (next === undefined) return;
      event.preventDefault();
      select(next, true);
    };
  });
  select(0);
  return select;
}

const showView = tabs(".views", views, "screen", index => {
  if ($('.shots img[aria-hidden="false"]')) $(".shots").classList.add("switching");
  all(".shots img").forEach((img, i) => img.setAttribute("aria-hidden", i !== index));
  $("#caption").textContent = views[index].caption;
  $("#caption").style.setProperty("--accent", `var(--${views[index].color})`);
});
all(".cards a").forEach((a, i) => {
  a.onclick = () => showView(views.indexOf(buckets[i]), true);
});

const menu = $("#menu");
function setMenu(open) {
  menu.setAttribute("aria-expanded", open);
  $("#nav").classList.toggle("open", open);
}
menu.onclick = event => {
  const open = menu.getAttribute("aria-expanded") !== "true";
  setMenu(open);
  if (open && event.detail === 0) $("#nav a").focus();
};
$(".nav").addEventListener("focusout", event => {
  if (!event.currentTarget.contains(event.relatedTarget)) setMenu(false);
});
document.addEventListener("click", event => {
  if (!menu.contains(event.target)) setMenu(false);
});
document.addEventListener("keydown", event => {
  if (event.key === "Escape" && $("#nav").classList.contains("open")) {
    setMenu(false);
    menu.focus();
  }
});

const viewer = $("dialog");
all("[data-zoom]").forEach(button => {
  button.onclick = () => {
    const img = button.closest(".window") ? $('.shots img[aria-hidden="false"]') : button.querySelector("img");
    const target = viewer.querySelector("img");
    target.src = img.src;
    target.alt = img.alt;
    target.style.maxWidth = img.naturalWidth / 2 + "px";
    viewer.showModal();
  };
});
viewer.onclick = () => viewer.close();

// Static contour lines, drawn once per size. No animation loop or remote artwork.
function landscape() {
  const canvas = $(".sky canvas");
  const ctx = canvas.getContext("2d");
  if (!ctx) return;
  const { clientWidth: w, clientHeight: h } = canvas;
  const scale = Math.min(devicePixelRatio, 2);
  canvas.width = w * scale;
  canvas.height = h * scale;
  ctx.scale(scale * w / 1440, scale * h / 790);
  let seed = 731;
  function rand() {
    seed = seed * 16807 % 2147483647;
    return seed / 2147483647;
  }
  for (let i = 0; i < 650; i++) {
    ctx.fillStyle = `rgba(177,229,225,${rand() * .48})`;
    ctx.fillRect(rand() * 1440, rand() * 535, rand() * 1.8, 1.2);
  }
  const hill = x => Math.exp(-x * x);
  for (let side = 0; side < 2; side++) {
    if (side) { ctx.translate(1440, 0); ctx.scale(-1, 1); }
    for (let row = 0; row < 108; row++) {
      const t = row / 108;
      const peak = 120 + Math.sin(t * 6 + side) * 80 - 115 * t;
      const stroke = ctx.createLinearGradient(0, 0, 604, 0);
      stroke.addColorStop(0, "#319489");
      stroke.addColorStop(.28, "#48e6ce");
      stroke.addColorStop(.62, "#269b96");
      stroke.addColorStop(1, "transparent");
      ctx.strokeStyle = stroke;
      ctx.globalAlpha = (.35 + .15 * Math.cos(10 * t + side)) * (1 - t * .65);
      ctx.lineWidth = .85;
      ctx.beginPath();
      for (let x = -2; x <= 610; x += 3) {
        const ridge = hill((x - peak) / (105 + 60 * t));
        const swell = hill((x - 306 + 122 * Math.sin(t * 6 + side)) / 118);
        const y = 315 + t * 311 + x * .16 - (105 + 37 * side) * ridge - 68 * swell
          + 14 * Math.sin(.024 * x + t * 8 + side) + 5 * Math.cos(x * .041 - t * 15);
        ctx.lineTo(x, y);
      }
      ctx.stroke();
    }
  }
}
landscape();
let resizeTimer;
window.addEventListener("resize", () => {
  clearTimeout(resizeTimer);
  resizeTimer = setTimeout(landscape, 120);
});

// The explorer holds only sample decisions. It has no connection to PhotoSweep.
const sample = [
  { count: 6, mb: 229, save: 214, filters: ["All", "Undecided", "Queued", "Kept"] },
  { count: 6, mb: 2200, save: 1540, filters: ["All", "50 MB+", "100 MB+", "250 MB+", "500 MB+", "1 GB+"] },
  { count: 5, mb: 95, save: 81, filters: ["All", "10 MB+", "15 MB+", "25 MB+", "50 MB+"] },
  { count: 3, mb: 120, save: 110 },
  { count: 3, mb: 68, save: 57, filters: ["All", "Undecided", "Queued", "Kept"] }
];
const sortOptions = ["Largest", "Reclaimable", "Bitrate / MP", "Most frames", "Longest", "Newest", "Oldest", "Filename"];
const queue = new Map();
const burstKeepers = new Map();
const history = [];
const turns = [0, 0, 0, 0];
let mode, item, frame, loupe, zoom, playing, sort, filter;
const current = () => mode + "-" + item;
const burstLoupe = () => mode === 3 && loupe;
const videoLoupe = () => mode === 1 && loupe;
const protectedVideo = () => mode === 1 && item === 1;
const frames = () => [12, 8, 6][item];
function getKeepers(id = current()) {
  const saved = burstKeepers.get(id);
  return saved && saved.length ? saved : [0];
}
const fmtMB = mb => mb >= 1000 ? (mb / 1000).toFixed(2) + " GB" : mb + " MB";
const wrap = (index, n) => (index + n) % n;

const keys = Array.from({ length: 8 }, (_, index) => {
  const button = document.createElement("button");
  button.onclick = () => press(index);
  $(".keys").append(button);
  return button;
});
const knobs = turns.map((_, index) => {
  const group = document.createElement("div");
  group.innerHTML = '<button>‹</button><button class="knob"></button><button>›</button>';
  [...group.children].forEach((button, i) => {
    button.onclick = () => dial(index, i - 1);
    button.onkeydown = event => {
      if (!["ArrowLeft", "ArrowRight"].includes(event.key)) return;
      event.preventDefault();
      dial(index, event.key === "ArrowLeft" ? -1 : 1);
    };
  });
  $(".dials").append(group);
  return group.children[1];
});

function drawDeck(message, active = "") {
  const bucket = buckets[mode];
  const { count, mb, save, filters } = sample[mode];
  const burst = mode === 3;
  const vid = mode === 1;
  const keeper = burstLoupe();
  const selected = queue.get(current());
  const stars = burst ? getKeepers() : [];
  const marked = stars.includes(frame);
  const queued = [...queue.values()].filter(d => d.key > 0);
  const bytes = queued.reduce((total, d) => total + d.mb, 0);
  const cleanColor = vid ? "indigo" : bucket.color;
  const layout = [
    ["F", burst ? "Keep All" : "Keep", "check", "keep", burst ? frames() + " frames" : selected?.key === 0 ? "Selected" : "Protect"],
    protectedVideo() ? ["", "Protected", "video", "muted", "HDR video"] :
    [vid ? "H" : "D", bucket.clean, ["cut", "video", "photo", "star", "raw"][mode], cleanColor, vid ? "Transcode" : burst ? "−" + (frames() - Math.max(1, stars.length)) : fmtMB(save)],
    ["R", "Move+Del", "move", "move", "SHA-256"],
    ["X", burst ? "Del · " + frames() : mode === 0 ? "Del Both" : "Delete", "trash", "delete", burst ? "Entire burst" : "Recent Del"],
    keeper ? ["T", marked ? "Keeper" : "Set Keep", "star", "keep", "Frame " + (frame + 1)] : ["S", "Stage", "stage", "amber", "Album"],
    ["Z", "Undo", "undo", "soft", history.length ? history.length + " saved" : "Empty", history.length],
    ["G", loupe ? "Grid" : "Loupe", "loupe", "teal", loupe ? "Overview" : "Inspect"],
    ["⌘↩", "Review", "review", queued.length ? "keep" : "soft", queued.length ? fmtMB(bytes) : "Empty", queued.length]
  ];
  keys.forEach((button, index) => {
    const [hotkey, title, glyph, color, detail, badge] = layout[index];
    button.innerHTML = `<b>${hotkey}</b>${icon(glyph)}${title.toUpperCase()}<small>${detail}</small>${badge ? `<em>${badge}</em>` : ""}`;
    button.style.setProperty("--light", `var(--${color})`);
    button.setAttribute("aria-disabled", index === 1 && protectedVideo());
    button.classList.toggle("lit", active === index);
    button.classList.toggle("chosen", (keeper && index === 4) ? marked : selected?.key === index);
    button.setAttribute("aria-label", [title, hotkey, detail].filter(Boolean).join(", "));
  });
  $("#keep").textContent = layout[0][1];
  $("#smart").textContent = layout[1][0];
  $("#clean").textContent = protectedVideo() ? "Protected clip" : vid ? "HEVC transcode" : bucket.clean;
  $("#remove").textContent = burst ? "Delete burst" : !mode ? "Delete both" : "Delete";
  $("#stageKey").textContent = keeper ? "T" : "S";
  $("#stageText").textContent = keeper ? "Toggle keeper" : "Stage to album";

  const dialNames = [
    [keeper ? "Frame" : "Scrub", keeper ? "Keeper" : "Loupe"],
    ["Bucket", "Next undecided"],
    ["Sort", videoLoupe() ? "Play" : "Zoom"],
    [burst ? "Group" : vid || mode === 2 ? "Min MB" : "Filter", "Clear"]
  ];
  const position = keeper ? frame + 1 : item + 1;
  const length = keeper ? frames() : count;
  const strip = [
    [position + "/" + length, keeper ? marked ? "★ Keeper" : "Tap keeper" : selected ? layout[selected.key][1] : fmtMB(mb), position / length, keeper ? "amber" : "teal"],
    [bucket.name, "Tap next", (mode + 1) / 5, cleanColor],
    [sortOptions[sort], videoLoupe() ? playing ? "Playing" : "Paused" : zoom ? "100% pixel" : "Fit view", zoom || playing ? 1 : .35, "indigo"],
    [burst ? `Group ${item+1}/${count}` : filters[filter], `Queue ${queued.length}`, queued.length ? .8 : .25, "keep"]
  ];
  // Echo the last command until the next input, including empty undo and review.
  if (typeof active === "number") {
    strip[3][1] = active === 7 ? "Review " + queued.length : active === 6 ? (loupe ? "Loupe" : "Grid") : layout[active][1];
    strip[3][3] = layout[active][3];
  } else if (active === "dial3" && message.includes("clear")) {
    strip[3][1] = "Undecided";
  }
  $(".strip").innerHTML = strip.map(([amount, detail, fraction, color], index) => {
    const [rotate, tap] = dialNames[index];
    const knob = knobs[index];
    knob.previousSibling.setAttribute("aria-label", rotate + " backward");
    knob.nextSibling.setAttribute("aria-label", rotate + " forward");
    knob.setAttribute("aria-label", `Dial ${index+1}, ${tap}. ${rotate} with arrow keys. ${amount}, ${detail}`);
    knob.title = `Turn for ${rotate} · Press for ${tap}`;
    knob.classList.toggle("lit", active === "dial" + index);
    knob.style.setProperty("--turn", turns[index] * 35 + "deg");
    return `<div>${rotate.toUpperCase()}<strong>${amount}</strong>${detail}<i style="--fill:${fraction * 100}%;--light:var(--${color})"></i></div>`;
  }).join("");
  $(".deck").style.setProperty("--accent", `var(--${cleanColor})`);
  $("#feedback").textContent = message;
}

const switchMode = tabs(".modes", buckets, "hardware", index => {
  mode = index;
  item = frame = sort = 0;
  filter = [0, 2, 1, 0, 0][mode];
  loupe = mode === 3;
  zoom = playing = false;
  drawDeck(`${buckets[mode].name} · ${loupe ? "Loupe" : "Grid"} · Try a key or dial`);
});

function record(decision) {
  history.push({
    mode,
    item,
    frame,
    loupe,
    previous: queue.get(current()),
    previousKeepers: burstKeepers.has(current()) ? [...burstKeepers.get(current())] : null
  });
  if (decision) queue.set(current(), decision);
  else queue.delete(current());
}

function press(index, active = index) {
  let message;
  const { mb, save } = sample[mode];
  if (index === 1 && protectedVideo()) {
    message = "HDR video protected · Transcode unavailable";
  } else if (index === 4 && burstLoupe()) {
    const stars = new Set(getKeepers());
    if (stars.has(frame)) {
      if (stars.size === 1) {
        message = "Keep at least 1 frame (or press X to delete burst)";
        drawDeck(message, active);
        return;
      }
      stars.delete(frame);
    } else {
      stars.add(frame);
    }
    const existing = queue.get(current());
    history.push({
      mode,
      item,
      frame,
      loupe,
      previous: existing,
      previousKeepers: burstKeepers.has(current()) ? [...burstKeepers.get(current())] : null
    });
    burstKeepers.set(current(), [...stars]);
    if (existing?.key === 1) {
      queue.set(current(), { key: 1, mb: Math.round(mb * (1 - stars.size / frames())) });
    }
    message = `Frame ${frame + 1} · ${stars.has(frame) ? "Keeper marked" : "Keeper removed"} · ${stars.size} kept`;
  } else if (index <= 4) {
    const best = mode === 3 && index === 1;
    const stars = best ? getKeepers() : [];
    record({ key: index, mb: best ? Math.round(mb * (1 - stars.length / frames())) : [0, save, mb, mb, 0][index] });
    message = [
      "Keep selected across buckets",
      best ? `Keep ${stars.length} · Delete ${frames() - stars.length} queued` : buckets[mode].clean + " queued",
      "Move & Delete queued · Verify archive before deletion",
      (mode === 3 ? "Delete entire burst" : mode === 0 ? "Delete both" : "Delete") + " queued",
      "Stage to review album queued"
    ][index];
  } else if (index === 5) {
    const last = history.pop();
    if (last) {
      if (last.mode !== mode) switchMode(last.mode);
      ({ item, frame, loupe } = last);
      if (last.previous) queue.set(current(), last.previous);
      else queue.delete(current());
      if (last.previousKeepers) burstKeepers.set(current(), last.previousKeepers);
      else burstKeepers.delete(current());
    }
    message = last ? "Last decision undone" : "No decisions to undo";
  } else if (index === 6) {
    loupe = !loupe;
    zoom = playing = false;
    message = loupe ? "Loupe opened" : "Back to grid";
  } else {
    const actions = [...queue.values()].filter(d => d.key > 0);
    message = actions.length ? `Review · ${actions.length} queued · ${fmtMB(actions.reduce((n, d) => n + d.mb, 0))} estimated · Preview only` : "Review · Queue empty";
  }
  drawDeck(message, active);
}

function dial(index, direction) {
  const { count, filters } = sample[mode];
  const active = "dial" + index;
  let message;
  if (direction) {
    turns[index] += direction;
    if (index === 1) {
      switchMode(wrap(mode + direction, buckets.length));
      message = buckets[mode].name + " selected";
    } else if (index === 2) {
      sort = wrap(sort + direction, sortOptions.length);
      message = "Sort · " + sortOptions[sort];
    } else if (index === 3 && filters) {
      filter = mode === 1 || mode === 2 ? Math.min(filters.length - 1, Math.max(0, filter + direction)) : wrap(filter + direction, filters.length);
      message = "Filter · " + filters[filter];
    } else if (index === 0 && burstLoupe()) {
      frame = wrap(frame + direction, frames());
      message = "Frame " + (frame + 1);
    } else {
      item = wrap(item + direction, count);
      frame = 0;
      playing = false;
      message = (mode === 3 ? "Group " : "Item ") + (item + 1);
    }
  } else if (index === 0) {
    return press(burstLoupe() ? 4 : 6, active);
  } else if (index === 1) {
    const next = Array.from({ length: count }, (_, i) => (item + 1 + i) % count).find(i => !queue.has(mode + "-" + i));
    if (next !== undefined) {
      item = next;
      frame = 0;
      playing = false;
    }
    message = next === undefined ? "No undecided items left" : "Next undecided · Item " + (item + 1);
  } else if (index === 2) {
    if (videoLoupe()) message = (playing = !playing) ? "Playing" : "Paused";
    else message = (zoom = !zoom) ? "Zoom · 100%" : "Zoom · Fit view";
  } else {
    message = queue.has(current()) ? "Decision cleared" : "No decision to clear";
    if (queue.has(current())) record(null);
  }
  drawDeck(message, active);
}

// Keep shortcuts local to the demo so typing elsewhere never queues a sample action.
$(".deck").addEventListener("keydown", event => {
  if (event.altKey || event.ctrlKey || (event.metaKey && event.key !== "Enter")) return;
  const key = event.key.toLowerCase();
  const slot = ["f", mode === 1 ? "h" : "d", "r", "x", burstLoupe() ? "t" : "s", "z", "g", "⌘↩"].indexOf(key);
  if (slot !== -1) press(slot);
  else if (event.metaKey && key === "enter") press(7);
  else if (key === "n") dial(1, 0);
  else if (key === "e") dial(3, 0);
  else if (key === "?") $(".reference button").click();
  else if (key === "arrowleft" || key === "arrowright") {
    if (event.defaultPrevented) return;
    dial(0, key === "arrowleft" ? -1 : 1);
  } else if (mode === 3 && (key === "[" || key === "]")) dial(3, key === "[" ? -1 : 1);
  else if (event.key === " " || event.code === "Space") {
    if (!loupe) press(6);
    else dial(2, 0);
  } else return;
  event.preventDefault();
});

// Rates are planning assumptions, separate from the app's per-file estimates.
const example = [1382, 615, 1361, 120, 133];
const initial = [340, 420, 260, 50, 90];
const rates = [85, 70, 65, 80, 75];
const format = value => value.toLocaleString("en-US", { maximumFractionDigits: 2 });
const videoMode = `<div class="toggle" role="group" aria-label="Video action">
  <button aria-pressed="true">HEVC ~70%</button><button aria-pressed="false">Delete</button>
</div>`;

$("#ranges").innerHTML = buckets.map(({ name, color }, i) => `
  <div class="range" style="--accent:var(--${color})">
    <label for="size-${i}"><i class="dot"></i>${name}</label>
    ${i === 1 ? videoMode : ""}
    <output for="size-${i}"></output>
    <input id="size-${i}" type="range" min="0" max="${[2500, 2000, 2500, 500, 1000][i]}" value="${initial[i]}">
  </div>`).join("");

const ranges = all(".range input");
function estimate() {
  let gb = 0;
  const savings = ranges.map((input, i) => {
    const value = input.valueAsNumber;
    gb += value;
    const label = format(value) + " GB";
    input.setAttribute("aria-valuetext", label);
    input.previousElementSibling.textContent = label;
    input.style.setProperty("--percent", value / input.max * 100 + "%");
    return value * rates[i] / 100;
  });
  const total = savings.reduce((a, b) => a + b, 0);
  $("#total").innerHTML = total >= 1000 ? (total / 1000).toFixed(2) + " <span>TB</span>" : format(total) + " <span>GB</span>";
  $("#summary").textContent = `${format(total)} GB saved from ${format(gb)} GB selected`;
  $("#bar").innerHTML = savings.map((n, i) => `<i style="flex:${n}; background:var(--${buckets[i].color})"></i>`).join("");
  $("#breakdown").innerHTML = buckets.map(({ name, color }, i) =>
    `<p style="--accent:var(--${color})"><i class="dot"></i>${name}<small>${rates[i]}%</small><strong>${format(savings[i])} GB</strong></p>`
  ).join("");
}
function setVideoMode(remove) {
  rates[1] = remove ? 100 : 70;
  all(".toggle button").forEach((button, i) => button.setAttribute("aria-pressed", Boolean(i) === remove));
  estimate();
}
all(".toggle button").forEach((button, i) => button.onclick = () => setVideoMode(i === 1));
$("#ranges").oninput = estimate;
$("#example").onclick = () => {
  ranges.forEach((input, i) => input.value = example[i]);
  setVideoMode(false);
};
estimate();

all(".commands li").forEach(row => {
  const code = row.querySelector("code");
  const button = document.createElement("button");
  const original = icon("copy") + "Copy";
  button.innerHTML = original;
  button.setAttribute("aria-label", "Copy " + code.textContent);
  const status = document.createElement("span");
  status.className = "sr-only";
  status.setAttribute("role", "status");
  row.append(button, status);
  let timer;
  button.onclick = async () => {
    let copied = false;
    try {
      await navigator.clipboard.writeText(code.textContent);
      copied = true;
    } catch {
      // Direct file and non-secure HTTP contexts may lack the Clipboard API.
      const selection = window.getSelection();
      selection.selectAllChildren(code);
      try { copied = document.execCommand("copy"); } catch { /* keep text selected */ }
      if (copied) selection.removeAllRanges();
    }
    button.innerHTML = copied ? icon("check") + "Copied" : "Press ⌘C";
    status.textContent = copied ? "Command copied" : "Command selected. Press Command C to copy.";
    clearTimeout(timer);
    timer = setTimeout(() => {
      status.textContent = "";
      button.innerHTML = original;
    }, 2200);
  };
});
