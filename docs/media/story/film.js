"use strict";
// The film of Annotate. Each frame is a pure function of the time: render(t).
// There is no clock and no random number in the path: rnd(i) is a fixed hash.
const $ = (id) => document.getElementById(id);
const clamp = (x, a = 0, b = 1) => Math.max(a, Math.min(b, x));
const lerp = (a, b, p) => a + (b - a) * p;
const seg = (t, a, b) => clamp((t - a) / (b - a));
const eOut = (p) => 1 - Math.pow(1 - p, 3);
const eInOut = (p) => p < .5 ? 4 * p * p * p : 1 - Math.pow(-2 * p + 2, 3) / 2;
const eIn = (p) => p * p * p;
/** A spring from 0 to 1 that starts at dt = 0: a small overshoot, settled in about half a second. */
const spring = (dt) => dt <= 0 ? 0 : 1 - Math.exp(-dt * 9) * Math.cos(dt * 15);
/** A softer, rounder spring for big things. */
const boing = (dt) => dt <= 0 ? 0 : 1 - Math.exp(-dt * 6.5) * Math.cos(dt * 11);
const on = (t, a, b) => t >= a && t < b;
const rnd = (i) => { const x = Math.sin(i * 127.1 + 311.7) * 43758.5453; return x - Math.floor(x); };
const W0 = { x: 340, y: 100 };
const TL = window.TL;

// ---------- Camera ----------
function camAt(t) {
  const K = TL.cam;
  if (t <= K[0][0]) return { x: K[0][1], y: K[0][2], s: K[0][3] };
  for (let i = 0; i < K.length - 1; i++) {
    const a = K[i], b = K[i + 1];
    if (t >= a[0] && t <= b[0]) {
      const p = eInOut(seg(t, a[0], b[0]));
      return { x: lerp(a[1], b[1], p), y: lerp(a[2], b[2], p), s: Math.exp(lerp(Math.log(a[3]), Math.log(b[3]), p)) };
    }
  }
  const l = K[K.length - 1];
  return { x: l[1], y: l[2], s: l[3] };
}
function toScreen(x, y, t) { const c = camAt(t); return [960 + (x - c.x) * c.s, 540 + (y - c.y) * c.s]; }
function renderCam(t) {
  const c = camAt(t);
  $("world").style.transform = `translate(${(960 - c.x * c.s).toFixed(3)}px, ${(540 - c.y * c.s).toFixed(3)}px) scale(${c.s.toFixed(5)})`;
}

// ---------- Background ----------
function renderBg(t) {
  const a = t * 0.18;
  const b1 = [320 + 80 * Math.sin(a), 180 + 50 * Math.cos(a * 1.3)];
  const b2 = [1640 + 70 * Math.cos(a * .9), 920 + 60 * Math.sin(a * 1.1)];
  const b3 = [1500 + 90 * Math.sin(a * .7 + 1), 140 + 40 * Math.cos(a)];
  const b4 = [520 + 60 * Math.cos(a * .8), 960 + 40 * Math.sin(a * 1.2)];
  $("bg").style.background = [
    `radial-gradient(760px 620px at ${b1[0]}px ${b1[1]}px, rgba(255,91,69,.22), transparent 70%)`,
    `radial-gradient(820px 640px at ${b2[0]}px ${b2[1]}px, rgba(255,194,75,.24), transparent 70%)`,
    `radial-gradient(760px 600px at ${b3[0]}px ${b3[1]}px, rgba(140,130,255,.18), transparent 70%)`,
    `radial-gradient(700px 520px at ${b4[0]}px ${b4[1]}px, rgba(255,61,110,.12), transparent 70%)`,
    "#F7F7F9"].join(",");
  // Bubbles rise slowly. The camera moves them a little, for depth.
  const c = camAt(t);
  const N = 18;
  let h = "";
  for (let i = 0; i < N; i++) {
    const size = 36 + 150 * rnd(i) * rnd(i + 40);
    const depth = 0.25 + 0.75 * (size / 186);
    const speed = 14 + 38 * rnd(i + 7);
    const span = 1080 + size * 2;
    const y0 = rnd(i + 13) * span;
    const y = ((y0 - t * speed) % span + span) % span - size;
    const x = rnd(i + 21) * 1920 + 26 * Math.sin(t * (0.3 + rnd(i + 3) * 0.5) + i) - (c.x - 960) * 0.10 * depth;
    const yy = y - (c.y - 540) * 0.10 * depth;
    const sc = 1 + (c.s - 1) * 0.18 * depth;
    const edge = Math.min(seg(y, -size, 80 - size), 1 - seg(y, 960, 1080));
    h += `<div class="bub" style="left:${x.toFixed(1)}px;top:${yy.toFixed(1)}px;width:${size.toFixed(1)}px;height:${size.toFixed(1)}px;opacity:${(0.5 * edge * (0.5 + 0.5 * depth)).toFixed(3)};transform:scale(${sc.toFixed(3)})"></div>`;
  }
  $("bubbles").innerHTML = h;
}

// ---------- The Settings page, live and as a picture ----------
const SWATCH = [["#FF5B45", 0], ["#F5B83D", 1], ["#34C759", 2], ["#3B82F6", 3], ["#A855F7", 4], ["#FFFFFF", 5]];
const SW_X = (i) => 500 + i * 34;   // x in the card
const MARK = (id) => `<svg width="20" height="20" viewBox="0 0 100 100"><defs><linearGradient id="g${id}" x1="0" x2="1"><stop offset="0" stop-color="#FF3D6E"/><stop offset=".42" stop-color="#FF5B45"/><stop offset=".68" stop-color="#FF8A3D"/><stop offset="1" stop-color="#FFC24B"/></linearGradient></defs><path d="M20 80 C31 62 41 44 48.5 30 C50.6 26 53.4 26 55.5 30 C62.5 44 70.5 60 81 76" stroke="url(#g${id})" stroke-width="12" fill="none" stroke-linecap="round"/></svg>`;
let markId = 0;
function sidebarHTML(sel) {
  const rows = [["All sessions", 96], ["Last 7 days", 130], ["Only on this Mac", 164]];
  const set = [["General", 262], ["Recording", 296], ["Sounds & banners", 330], ["Meetings", 364], ["Sessions & Drive", 398], ["Smart search", 432], ["Agents", 466], ["Updates", 500]];
  let h = `<div class="sidebar"><div class="sb-brand">${MARK(markId++)}Annotate</div>`;
  for (const [n, y] of rows) h += `<div class="sb-row" style="top:${y}px"><b></b>${n}</div>`;
  h += `<div class="sb-head" style="top:236px">Settings</div>`;
  for (const [n, y] of set) h += `<div class="sb-row${n === sel ? " sel" : ""}" style="top:${y}px"><b></b>${n}</div>`;
  return h + "</div>";
}
function settingsHTML(o = {}) {
  const sel = o.color ?? 0;
  let sw = "";
  for (const [c, i] of SWATCH) sw += `<span class="sw" style="left:${SW_X(i)}px;background:${c};${c === "#FFFFFF" ? "box-shadow:0 0 0 1px rgba(0,0,0,.2)" : ""}"></span>`;
  sw += `<span class="swring" data-ring style="left:${SW_X(sel) - 4}px"></span>`;
  return sidebarHTML("General") + `<div class="page">
    <div class="h1 display">General</div><div class="h1sub">The pen, the ink and the look of Annotate.</div>
    <div class="sec" style="top:150px">Pen</div>
    <div class="card" style="top:172px;height:100px"><div class="row" style="top:0">Hotkey<span class="ctl key">⌃ ⌥ A</span></div><div class="row" style="top:50px">Hold for the wheel<span class="ctl">Normal (180 ms)<i class="chev"></i></span></div></div>
    <div class="sec" style="top:292px">Ink</div>
    <div class="card" style="top:314px;height:150px"><div class="row" style="top:0">Ink fades after<span class="ctl" data-dd>${o.fade ?? "1 minute"}<i class="chev"></i></span></div><div class="row" style="top:50px">Color${sw}</div><div class="row" style="top:100px">Width<span class="slider"><i></i></span></div></div>
    <div class="sec" style="top:484px">Window</div>
    <div class="card" style="top:506px;height:100px"><div class="row" style="top:0">Appearance<span class="seg"><span class="on">Automatic</span><span>Light</span><span>Dark</span></span></div><div class="row" style="top:50px">Onboarding<span class="btn" data-again>Show again</span></div></div>
  </div>`;
}
const BUG_MENU = ["15 seconds", "15 seconds", "30 seconds", "30 seconds", "1 minute", "1 minute", "2 minutes", "2 minutes", "5 minutes", "Never"];
const BUG_CHECK = [4, 5];
const OK_MENU = ["15 seconds", "30 seconds", "1 minute", "2 minutes", "5 minutes", "Never"];
function menuHTML(items, checks, hl = -1) {
  return items.map((n, i) => `<div class="${checks.includes(i) ? "chk" : ""}${i === hl ? " hl" : ""}">${n}</div>`).join("");
}
const DD = { x: 1360, y: 439 };
const MENU_POS = { x: 1276, y: 456 };
const GREEN = [1338, 489], CLEARBTN = [1106, 757], REC = [1056, 56], TAB = [1222, 178], ITEM = [1350, 560];

// ---------- Ink paths (world coordinates) ----------
function loopPath(cx, cy, rx, ry, a0, sweep, wob, n = 90) {
  let d = "";
  for (let i = 0; i <= n; i++) {
    const p = i / n, a = (a0 + sweep * p) * Math.PI / 180;
    const k = 1 + wob * Math.sin(p * 9.0) + 0.05 * p;
    const x = cx + rx * k * Math.cos(a), y = cy + ry * k * Math.sin(a);
    d += (i ? " L" : "M") + x.toFixed(1) + " " + y.toFixed(1);
  }
  return d;
}
const APPLE = { x: 960, y: 410 };
const PATHS = {
  iloop: loopPath(APPLE.x, APPLE.y - 12, 236, 228, -128, 384, 0.022),
  loop: loopPath(1356, 600, 112, 176, -96, 372, 0.025),
  arrow: "M1150 650 C1202 634 1262 596 1310 520 M1310 520 L1273 533 M1310 520 L1312 559",
  scribble: "M1350 690 C1355 676 1361 676 1365 690 C1369 704 1375 704 1380 690 C1385 676 1391 676 1396 690 C1400 701 1404 701 1408 694",
  circle: loopPath(1380, 688, 84, 44, 200, 375, 0.02),
  uline: "M790 778 C866 765 940 786 1012 772 C1062 763 1098 773 1132 766",
};

// ---------- Session page ----------
const TRANSCRIPT = [["0:12", "Every choice is in this menu twice.", 1], ["0:41", "I picked green. The ink stays red.", 2], ["1:05", "After Clear all, my clicks still draw.", 3], ["1:22", "Fix those before the next build.", 0]];
const TASKS = [["A1", "Each menu choice shows twice", "c139e47"], ["A2", "New ink color does not reach the pen", "2d3eddd"], ["A3", "Pen stays on after Clear all", "9e6d4dd"]];
// The middle of the ink of each moment, in the coordinates of the window.
const FOCUS = { 1: [1016, 500], 2: [895, 485], 3: [1040, 588] };

function renderBox(kind) {
  // A picture of the Settings page as it was at a moment, with its ink.
  const o = kind === 1 ? {} : { color: 2 };
  let ink = "";
  if (kind === 1) ink = `<path d="${PATHS.loop}" stroke="#FF5B45" stroke-width="7"/>`;
  if (kind === 2) ink = `<path d="${PATHS.arrow}" stroke="#FF5B45" stroke-width="7"/>`;
  if (kind === 3) ink = `<path d="${PATHS.scribble}" stroke="#FF5B45" stroke-width="7"/><path d="${PATHS.circle}" stroke="#FF5B45" stroke-width="7"/>`;
  const menu = kind === 1 ? `<div class="menu" style="left:${MENU_POS.x - W0.x}px;top:${MENU_POS.y - W0.y}px">${menuHTML(BUG_MENU, BUG_CHECK)}</div>` : "";
  return `<div class="render">${settingsHTML(o)}${menu}<svg width="1240" height="760" viewBox="${W0.x} ${W0.y} 1240 760" style="position:absolute;left:0;top:0;overflow:visible" fill="none" stroke-linecap="round" stroke-linejoin="round">${ink}</svg></div>`;
}
/** A picture of a moment in a box of w x h, with the ink in the middle. */
function thumbHTML(kind, w, h, scale) {
  const [fx, fy] = FOCUS[kind];
  return `<div style="position:absolute;left:${(w / 2 - fx * scale).toFixed(1)}px;top:${(h / 2 - fy * scale).toFixed(1)}px;width:1240px;height:760px;transform:scale(${scale});transform-origin:0 0">${renderBox(kind)}</div>`;
}

function sessionHTML() {
  let h = `<div class="back">‹ Library</div>
    <div class="sess-title display">Build 433 review</div>
    <div class="sess-meta">Today at 4:50 PM · 8 min · 3 moments</div>
    <div class="stagebox" id="stagebox">`;
  for (let k = 1; k <= 3; k++) h += `<div class="stageimg" id="stage${k}" style="position:absolute;inset:0">${renderBox(k)}</div>`;
  h += `</div><div class="timeline"><div class="tl-track" id="track">`;
  [0.17, 0.5, 0.79].forEach((p, i) => h += `<div class="tl-mk" id="mk${i}" style="left:${p * 100}%">${i + 1}</div>`);
  h += `<div class="tl-head" id="head"></div></div><div class="tl-label">Me</div><div class="tl-lane">`;
  [[0.02, .12], [0.15, .1], [0.3, .14], [0.47, .09], [0.6, .12], [0.76, .1], [0.88, .09]].forEach(([a, w]) => h += `<i style="left:${a * 100}%;width:${w * 100}%"></i>`);
  h += `</div></div><div class="side"><div class="tabs" id="tabs"><div class="pillbg" id="tabpill"></div><span id="tWork">Work 20</span><span>Summary</span><span id="tTr">Transcript</span><span>Moments 3</span></div><div id="tr"></div><div id="work"></div></div>`;
  return h;
}

// ---------- Build the scene ----------
const APPLE_BODY = "M0 -92 C38 -128 128 -122 150 -32 C166 50 112 152 52 152 C26 152 16 142 0 142 C-16 142 -26 152 -52 152 C-112 152 -166 50 -150 -32 C-128 -122 -38 -128 0 -92 Z";
const PROOF = [
  { img: "fix-menu.jpg", size: 1716, pos: [-1023, -390], label: "One check for each choice" },
  { img: "fix-ink.jpg", size: 1070, pos: [-490, -92], label: "Green ink, right away" },
  { img: "ink-library.jpg", after: "fix-clear.jpg", size: 924, pos: [-173, 0], label: "Clear all switches the pen off" },
];
function build() {
  document.querySelectorAll(".apBodyP").forEach(p => p.setAttribute("d", APPLE_BODY));
  $("pageSettings").innerHTML = settingsHTML() + `<div class="menu" id="menu" style="left:${MENU_POS.x - W0.x}px;top:${MENU_POS.y - W0.y}px"></div>`;
  $("pageSession").innerHTML = sessionHTML();
  // Transcript lines
  let tr = "";
  TRANSCRIPT.forEach(([ts, text, m], i) => tr += `<div class="tline" id="tl${i}" style="top:${74 + i * 82}px"><span class="ts">${ts}</span><span class="sp">ME</span>${text}${m ? `<span class="mk">${m}</span>` : ""}</div>`);
  $("tr").innerHTML = tr;
  let wk = "";
  TASKS.forEach(([id, title], i) => wk += `<div class="wcard" id="wc${i}" style="top:${72 + i * 128}px"><div class="th" id="th${i}">${thumbHTML(i + 1, 112, 70, 0.2)}</div><div class="id">${id}</div><div class="tt">${title}</div><div class="st" id="st${i}"></div><div class="pr" id="pr${i}"></div></div>`);
  wk += `<div class="more" id="more"><div class="ml">A4 to A20</div><div class="mc" id="mcount"></div><div class="dots" id="mdots">${"<i></i>".repeat(17)}</div></div>`;
  $("work").innerHTML = wk;
  // Ink paths
  let ink = "";
  for (const k of Object.keys(PATHS)) ink += `<path id="p_${k}" d="${PATHS[k]}" stroke="#FF5B45" stroke-width="${k === "iloop" ? 9 : k === "uline" ? 8 : 6.5}"/>`;
  $("ink").innerHTML = ink;
  for (const k of Object.keys(PATHS)) { const p = $("p_" + k); const L = p.getTotalLength(); p.dataset.len = L; p.style.strokeDasharray = L; }
  $("badges").innerHTML = [0, 1, 2].map(i => `<div class="badge" id="bd${i}">${i + 1}</div>`).join("");
  $("notifs").innerHTML = TL.notifs.map(([a, b, t, body], i) => `<div class="notif" id="nf${i}"><img src="assets/icon.svg" alt=""><div><div class="t">${t}</div><div class="b">${body}</div></div><span class="now">now</span></div>`).join("");
  $("speech").querySelector(".bars").innerHTML = "<i></i>".repeat(5);
  // Agent lines
  $("alines").innerHTML = TL.agent.lines.map((l, i) => {
    if (l[1] === "thumbs") return `<div class="aline thumbs" id="al${i}">${[1, 2, 3].map(k => `<div class="athumb" id="at${k}" style="left:${(k - 1) * 196}px">${thumbHTML(k, 180, 100, 0.3)}<span class="n">${k}</span></div>`).join("")}</div>`;
    return `<div class="aline ${l[1]} ${l[1] === "say" ? "" : "mono"}" id="al${i}"></div>`;
  }).join("");
  // Proof cards
  $("cards").innerHTML = PROOF.map((c, i) => `<div class="pcard" id="pc${i}"><div class="pic" style="background-image:url(assets/${c.img});background-size:${c.size}px auto;background-position:${c.pos[0]}px ${c.pos[1]}px">${c.after ? `<div class="after" id="pafter" style="background-image:url(assets/${c.after});background-size:${c.size}px auto;background-position:${c.pos[0]}px ${c.pos[1]}px"></div><div class="wiper" id="pwiper"></div>` : ""}</div><div class="lb"><span class="ck" id="pk${i}">✓</span>${c.label}</div></div>`).join("");
  // Flying pictures of moments
  $("flies").innerHTML = [1, 2, 3].map(k => `<div class="fly" id="fly${k}">${thumbHTML(k, 200, 123, 0.3)}</div>`).join("");
  $("word").innerHTML = [..."Annotate"].map(c => `<span>${c}</span>`).join("");
  $("iword").innerHTML = [..."Annotate"].map(c => `<span>${c}</span>`).join("");
  document.querySelectorAll("#stagebox .render").forEach(r => { r.style.transform = "translate(-150px,-30px) scale(0.72)"; });
}

// ---------- Cursor ----------
// Where the cursor is: key points with the time to get there. A stroke moves it along its path.
const CUR = [
  [0.85, 1620, 830], [1.42, 826, 406], [1.62, 826, 406], [2.0, null, null, "iloop"], [2.75, null, null, "iloop"], [3.2, 1270, 640], [3.6, 1330, 720],
  [4.35, 1330, 720], [4.94, REC[0], REC[1]], [5.1, REC[0], REC[1]], [5.92, DD.x, DD.y], [6.12, DD.x, DD.y],
  [6.75, null, null, "loop"], [7.75, null, null, "loop"], [8.28, 1300, 566], [8.7, GREEN[0], GREEN[1]], [8.82, GREEN[0], GREEN[1]],
  [9.25, null, null, "arrow"], [9.75, null, null, "arrow"], [10.08, 1210, 640], [10.45, CLEARBTN[0], CLEARBTN[1]], [10.56, CLEARBTN[0], CLEARBTN[1]],
  [11.0, null, null, "scribble"], [11.25, null, null, "scribble"], [11.35, null, null, "circle"], [11.8, null, null, "circle"],
  [12.3, 1290, 600], [12.92, REC[0], REC[1]], [13.1, REC[0], REC[1]], [13.75, 1700, 1010],
  [17.45, 1480, 640], [17.95, TAB[0], TAB[1]], [18.08, TAB[0], TAB[1]], [18.7, 1560, 760],
  [30.75, 1640, 840], [31.2, DD.x, DD.y], [31.32, DD.x, DD.y], [31.7, ITEM[0], ITEM[1]], [31.82, ITEM[0], ITEM[1]], [32.4, 1680, 930],
  [37.3, 1480, 930], [37.75, null, null, "uline"], [38.2, null, null, "uline"], [38.9, 1330, 905],
];
const CUR_VIS = [[0.85, 3.55], [4.35, 13.7], [17.45, 18.7], [30.75, 32.4], [37.3, 38.9]];
function strokePoint(k, p) {
  const el = $("p_" + k); const L = +el.dataset.len;
  const pt = el.getPointAtLength(L * clamp(p));
  return [pt.x, pt.y];
}
// The pen moves like a hand: slow at the two ends of a stroke.
const handEase = (p) => 0.5 - 0.5 * Math.cos(Math.PI * (0.08 + 0.84 * p)) ;
const strokeP = (t, a, b) => { const p = seg(t, a, b); return (handEase(p) - handEase(0)) / (handEase(1) - handEase(0)); };
function cursorAt(t) {
  for (let i = 0; i < CUR.length - 1; i++) {
    const a = CUR[i], b = CUR[i + 1];
    if (t >= a[0] && t <= b[0]) {
      if (a[3] && a[3] === b[3]) return strokePoint(a[3], strokeP(t, a[0], b[0]));
      const pa = a[3] ? strokePoint(a[3], 1) : [a[1], a[2]];
      const pb = b[3] ? strokePoint(b[3], 0) : [b[1], b[2]];
      const p = eInOut((t - a[0]) / (b[0] - a[0] || 1));
      // A small arc, so that the path is not a ruler line.
      const dx = pb[0] - pa[0], dy = pb[1] - pa[1], len = Math.hypot(dx, dy) || 1;
      const bow = Math.sin(Math.PI * p) * Math.min(40, len * 0.08) * (i % 2 ? 1 : -1);
      return [lerp(pa[0], pb[0], p) - dy / len * bow, lerp(pa[1], pb[1], p) + dx / len * bow];
    }
  }
  const last = CUR[t < CUR[0][0] ? 0 : CUR.length - 1];
  return [last[1] ?? 1900, last[2] ?? 1060];
}
function penOn(t, from = 0, to = TL.pen.length) {
  for (let i = from; i < to; i++) { const [a, b] = TL.pen[i]; if (t >= a && t < b) return clamp(Math.min((t - a) / 0.15, (b - t) / 0.12)); }
  return 0;
}
function renderCursor(t) {
  let vis = 0;
  for (const [a, b] of CUR_VIS) if (t >= a - 0.01 && t <= b) vis = Math.min(seg(t, a, a + 0.15), 1 - seg(t, b - 0.2, b));
  const [x, y] = cursorAt(t);
  const [x0] = cursorAt(t - 0.03), [x1] = cursorAt(t + 0.03);
  const tilt = clamp((x1 - x0) / 0.06 / 2600, -1, 1) * 13;
  const c = $("cursor");
  c.style.opacity = vis;
  c.style.transform = `translate(${x.toFixed(2)}px, ${y.toFixed(2)}px)`;
  const pen = penOn(t);
  let press = 1;
  for (const k of TL.clicks) if (t >= k - 0.07 && t < k + 0.16) press = 1 - 0.2 * Math.sin(Math.PI * seg(t, k - 0.07, k + 0.16));
  $("arrow").style.opacity = 1 - pen;
  $("arrow").style.transform = `rotate(${tilt.toFixed(2)}deg) scale(${press * (1 - 0.4 * pen)})`;
  $("pen").style.opacity = pen;
  $("pen").style.transform = `scale(${(0.5 + 0.5 * pen) * press})`;
  let rp = "";
  for (const k of TL.clicks) {
    if (t >= k && t < k + 0.55) {
      const p = seg(t, k, k + 0.55), r = 12 + 46 * eOut(p);
      const [cx, cy] = cursorAt(k);
      rp += `<div class="ripple" style="left:${cx - r}px;top:${cy - r}px;width:${2 * r}px;height:${2 * r}px;opacity:${0.6 * (1 - p)};border-width:${4 - 2 * p}px"></div>`;
    }
  }
  $("ripples").innerHTML = rp;
}

// ---------- Intro: the apple, the bite, the ink ----------
const BITE = [-212, -8];
function introXform(t) {
  // The whole mark goes up into the pill at the end.
  const o = eInOut(seg(t, TL.intro.out[0], TL.intro.out[1]));
  return { k: lerp(1, 0.07, o), x: lerp(APPLE.x, 962, o), y: lerp(APPLE.y, 55, o), o };
}
function renderIntro(t) {
  const I = TL.intro;
  const el = $("intro");
  if (t > I.out[1] + 0.02) { el.style.display = "none"; return; }
  el.style.display = "block";
  const X = introXform(t);
  // The fall, the landing and the bounce.
  const fall = seg(t, I.drop, I.land);
  const yDrop = -760 * (1 - fall * fall);
  const dt = t - I.land;
  const squash = dt > 0 ? 0.26 * Math.exp(-dt * 7) * Math.cos(dt * 17) : -0.10 * fall;
  // The bite: a jolt, then calm. The ink loop: a small lean.
  const bdt = t - I.bite;
  const jolt = bdt > 0 ? -9 * Math.exp(-bdt * 8) * Math.cos(bdt * 20) : 0;
  const breathe = 1 + 0.012 * Math.sin(t * 2.6);
  const w = $("appleWrap");
  w.style.opacity = t < I.drop ? 0 : 1 - seg(X.o, 0.8, 1);
  w.style.transform = `translate(${(X.x - APPLE.x).toFixed(2)}px, ${(X.y - APPLE.y + yDrop * (1 - X.o)).toFixed(2)}px) scale(${X.k})`;
  $("apple").style.transform = `rotate(${jolt.toFixed(2)}deg) scale(${(1 + squash) * breathe}, ${(1 - squash) / breathe})`;
  const sh = $("appleShadow");
  sh.style.opacity = fall * fall * (1 - seg(X.o, 0, 0.4));
  sh.style.transform = `scale(${0.4 + 0.6 * fall + squash})`;
  $("apLeafG").setAttribute("transform", `rotate(${(8 * Math.sin(t * 3.1) * Math.exp(-Math.max(0, dt) * 0.6) + (dt > 0 ? -22 * Math.exp(-dt * 5) * Math.cos(dt * 14) : 14 * fall) + jolt * 1.6).toFixed(2)} 14 -126)`);
  // The bite grows from the edge.
  const bp = bdt > 0 ? boing(bdt * 1.5) : 0;
  document.querySelectorAll(".biteG").forEach(g => g.setAttribute("transform", `translate(${BITE[0]} ${BITE[1]}) scale(${(bp * 1.14).toFixed(4)}) translate(${-BITE[0]} ${-BITE[1]})`));
  // Crumbs
  let cr = "";
  if (bdt > 0 && bdt < 0.9 && X.o === 0) {
    for (let i = 0; i < 9; i++) {
      const a = Math.PI * (0.78 + 0.5 * rnd(i + 60)), v = 260 + 380 * rnd(i + 70);
      const x = 815 + Math.cos(a) * v * bdt, y = 400 - Math.sin(a) * v * bdt * 0.9 + 1100 * bdt * bdt;
      const s = (7 + 13 * rnd(i + 80)) * (1 - 0.5 * bdt);
      cr += `<div class="crumb" style="left:${x.toFixed(1)}px;top:${y.toFixed(1)}px;width:${s.toFixed(1)}px;height:${s.toFixed(1)}px;background:${i % 3 ? "#FFE9BD" : "#FF6A4F"};opacity:${(1 - seg(bdt, 0.5, 0.9)).toFixed(3)}"></div>`;
    }
  }
  $("crumbs").innerHTML = cr;
  // The name and the line
  [...$("iword").children].forEach((s, i) => {
    const d = t - I.word - i * 0.04;
    s.style.opacity = clamp(d / 0.1) * (1 - seg(X.o, 0, 0.5));
    s.style.transform = `translateY(${((1 - spring(d)) * 54 + X.o * 60).toFixed(2)}px) scale(${0.6 + 0.4 * spring(d)})`;
  });
  const tg = $("itag");
  tg.style.opacity = seg(t, I.tag, I.tag + 0.3) * (1 - seg(X.o, 0, 0.4));
  tg.style.transform = `translateY(${((1 - eOut(seg(t, I.tag, I.tag + 0.45))) * 20 + X.o * 70).toFixed(2)}px)`;
}

// ---------- Outro ----------
function renderLogo(t) {
  const O = TL.outro;
  const vis = seg(t, O.in, O.in + 0.3);
  const lg = $("logo");
  lg.style.opacity = vis;
  lg.style.display = vis <= 0 ? "none" : "block";
  if (vis <= 0) return;
  const ic = $("icon");
  const s = boing(t - O.icon);
  ic.style.opacity = clamp((t - O.icon) * 7);
  ic.style.transform = `scale(${0.3 + 0.7 * s}) rotate(${(1 - s) * -14}deg)`;
  ic.style.filter = `drop-shadow(0 30px 40px rgba(25,20,40,${0.25 * vis}))`;
  [...$("word").children].forEach((sp, i) => {
    const d = t - O.word - i * 0.04;
    sp.style.opacity = clamp(d / 0.12);
    sp.style.transform = `translateY(${(1 - spring(d)) * 44}px) scale(${0.65 + 0.35 * spring(d)})`;
  });
  $("tag").textContent = "Mark the moment.";
  $("sub").textContent = "Draw on it. Say it. Your agent fixes it.";
  $("tag").style.opacity = seg(t, O.tag, O.tag + 0.35);
  $("tag").style.transform = `translateY(${(1 - eOut(seg(t, O.tag, O.tag + 0.45))) * 18}px)`;
  $("sub").style.opacity = seg(t, O.sub, O.sub + 0.35);
  $("sub").style.transform = `translateY(${(1 - eOut(seg(t, O.sub, O.sub + 0.45))) * 14}px)`;
}

// ---------- Window ----------
function winTransform(t) {
  // In, then to the left for the agent, then back, then out.
  const s0 = boing(t - TL.win.in);
  let x = 0, y = (1 - s0) * 150, s = 0.82 + 0.18 * s0, o = clamp((t - TL.win.in) / 0.18);
  const ag = eInOut(seg(t, TL.agent.in[0], TL.agent.in[1])) * (1 - eInOut(seg(t, TL.fixed.winBack[0], TL.fixed.winBack[1])));
  x += -330 * ag; s *= 1 - 0.2 * ag;
  const out1 = eInOut(seg(t, TL.cards.in[0] - 0.1, TL.cards.in[0] + 0.4));
  s *= 1 - 0.08 * out1; o *= 1 - 0.78 * out1;
  const out2 = eIn(seg(t, TL.cards.out[0], TL.cards.out[1]));
  o *= 1 - out2;
  return { x, y, s, o };
}
function renderWindow(t) {
  const w = winTransform(t);
  const el = $("win");
  el.style.opacity = w.o;
  el.style.display = w.o <= 0 ? "none" : "block";
  el.style.transform = `translate(${w.x}px, ${w.y}px) scale(${w.s})`;
  const sIn = seg(t, TL.session.in[0], TL.session.in[1]), sOut = seg(t, TL.fixed.winBack[0] + 0.1, TL.fixed.winBack[1]);
  const sess = eInOut(sIn) * (1 - eInOut(sOut));
  $("pageSettings").style.opacity = 1 - seg(sess, 0, 0.45);
  $("pageSettings").style.transform = `translateX(${-70 * sess}px)`;
  $("pageSession").style.opacity = seg(sess, 0.45, 1);
  $("pageSession").style.transform = `translateX(${70 * (1 - sess)}px)`;
  $("pageSession").style.display = sess <= 0 ? "none" : "block";

  // The color ring: coral, then green.
  const ring = document.querySelector("#pageSettings [data-ring]");
  const gp = eOut(seg(t, TL.green, TL.green + 0.25));
  ring.style.left = (lerp(SW_X(0), SW_X(2), gp) - 4) + "px";
  ring.style.transform = `scale(${1 + 0.35 * Math.sin(Math.PI * gp)})`;
  document.querySelector("#pageSettings [data-dd]").firstChild.textContent = t >= TL.fixed.menu[1] ? "2 minutes" : "1 minute";

  // Menus
  const m = $("menu");
  let mo = 0, items = BUG_MENU, checks = BUG_CHECK, hl = -1;
  if (on(t, TL.menuBug[0], TL.menuBug[1] + 0.2)) { mo = Math.min(spring(t - TL.menuBug[0]), 1 - seg(t, TL.menuBug[1], TL.menuBug[1] + 0.2)); }
  if (on(t, TL.fixed.menu[0], TL.fixed.menu[1] + 0.25)) {
    items = OK_MENU; checks = [t < TL.fixed.menu[1] ? 2 : 3];
    hl = t > TL.fixed.menu[0] + 0.3 ? 3 : -1;
    mo = Math.min(spring(t - TL.fixed.menu[0]), 1 - seg(t, TL.fixed.menu[1] + 0.05, TL.fixed.menu[1] + 0.25));
  }
  m.innerHTML = menuHTML(items, checks, hl);
  m.style.opacity = clamp(mo * 1.4);
  m.style.display = mo <= 0.001 ? "none" : "block";
  m.style.transform = `scale(${0.8 + 0.2 * mo})`;
  if (sess > 0) renderSession(t);
}

function renderSession(t) {
  const S = TL.session, A = TL.agent;
  S.markers.forEach((mt, i) => { const s = spring(t - mt); const el = $("mk" + i); el.style.transform = `scale(${s})`; el.style.opacity = clamp((t - mt) * 8); });
  const pp = seg(t, S.play[0], S.play[1]);
  $("head").style.left = (pp * 96 + 1) + "%";
  // Which moment the stage shows
  const cuts = [S.lines[1], S.lines[2]];
  for (let k = 1; k <= 3; k++) {
    const a = k === 1 ? 1 - seg(t, cuts[0], cuts[0] + 0.2) : k === 2 ? Math.min(seg(t, cuts[0], cuts[0] + 0.2), 1 - seg(t, cuts[1], cuts[1] + 0.2)) : seg(t, cuts[1], cuts[1] + 0.2);
    $("stage" + k).style.opacity = a;
  }
  // Tabs: Transcript, then Work
  const wt = eOut(seg(t, S.workTab, S.workTab + 0.25));
  const rW = $("tWork"), rT = $("tTr");
  const x0 = rT.offsetLeft, w0 = rT.offsetWidth, x1 = rW.offsetLeft, w1 = rW.offsetWidth;
  const tp = $("tabpill"); tp.style.left = lerp(x0, x1, wt) + "px"; tp.style.width = lerp(w0, w1, wt) + "px";
  rW.style.color = wt > .5 ? "var(--text)" : ""; rT.style.color = wt <= .5 ? "var(--text)" : "";
  $("tr").style.opacity = 1 - wt; $("tr").style.transform = `translateX(${-20 * wt}px)`;
  $("work").style.opacity = wt;
  TRANSCRIPT.forEach((_, i) => {
    const el = $("tl" + i); const a = S.in[1] + 0.05 + i * 0.1;
    el.style.opacity = clamp((t - a) / 0.2);
    const lit = t >= S.lines[i] && (i === 3 || t < S.lines[i + 1]);
    const bump = lit ? 1 + 0.03 * Math.exp(-(t - S.lines[i]) * 9) * Math.cos((t - S.lines[i]) * 16) : 1;
    el.style.transform = `translateY(${(1 - spring(t - a)) * 16}px) scale(${bump})`;
    el.style.background = lit ? "rgba(255,91,69,.14)" : "transparent";
  });
  // Work cards and their state
  TASKS.forEach(([, , hash], i) => {
    const el = $("wc" + i); const a = S.cards[i];
    const st = $("st" + i), pr = $("pr" + i);
    const done = t >= A.done[i], prog = t >= A.progress;
    const dd = t - A.done[i];
    el.style.opacity = clamp((t - a) / 0.15);
    el.style.transform = `translateY(${(1 - spring(t - a)) * 34}px) scale(${(0.9 + 0.1 * spring(t - a)) * (done ? 1 + 0.05 * Math.exp(-dd * 8) * Math.cos(dd * 16) : 1)})`;
    if (done) { st.innerHTML = "✓ Done"; st.style.background = "#1FA971"; st.style.color = "#fff"; }
    else if (prog) { st.innerHTML = "In progress"; st.style.background = "rgba(245,168,0,.18)"; st.style.color = "#8A5300"; }
    else { st.innerHTML = "Open"; st.style.background = "rgba(255,91,69,.12)"; st.style.color = "#C5311D"; }
    const pop = done ? spring(dd) : prog ? spring(t - A.progress - i * 0.08) : 1;
    st.style.transform = `scale(${0.75 + 0.25 * pop})`;
    pr.textContent = hash;
    pr.style.left = (138 + st.offsetWidth + 8) + "px";
    pr.style.opacity = done ? clamp((dd - 0.1) / 0.15) : 0;
    pr.style.transform = `translateX(${done ? (1 - spring(dd - 0.1)) * -14 : 0}px)`;
    el.style.boxShadow = done && dd < 0.7 ? `0 0 0 ${(3 * (1 - seg(dd, 0, 0.7))).toFixed(2)}px rgba(31,169,113,.7), 0 2px 6px rgba(0,0,0,.04)` : "";
  });
  // The other 17
  const mo = $("more");
  mo.style.opacity = clamp((t - S.more) / 0.15);
  mo.style.transform = `translateY(${(1 - spring(t - S.more)) * 34}px)`;
  let n = 0; A.done.forEach(d => { if (t >= d) n++; });
  [...$("mdots").children].forEach((d, j) => {
    const dt = A.more[0] + j * (A.more[1] - A.more[0]) / 17;
    const isDone = t >= dt;
    if (isDone) n++;
    const pop = isDone ? spring(t - dt) : 1;
    d.style.background = isDone ? "#1FA971" : t >= A.progress ? "rgba(245,168,0,.22)" : "rgba(255,91,69,.14)";
    d.style.boxShadow = isDone ? "none" : t >= A.progress ? "inset 0 0 0 2px rgba(200,130,0,.55)" : "inset 0 0 0 2px rgba(255,91,69,.5)";
    d.textContent = isDone ? "✓" : "";
    d.style.transform = `scale(${0.7 + 0.3 * pop})`;
  });
  const mc = $("mcount");
  mc.textContent = `${n} of 20 done`;
  mc.style.color = n === 20 ? "#0E7351" : "";
}

function renderInk(t) {
  const S = TL.strokes;
  const fadeClear = 1 - seg(t, TL.clear, TL.clear + 0.3);
  const X = introXform(t);
  const vis = {
    iloop: 1 - seg(X.o, 0.75, 1),
    loop: fadeClear, arrow: fadeClear, uline: 1,
    scribble: 1 - seg(t, TL.pen[2][1] + 0.1, TL.pen[2][1] + 0.5),
    circle: 1 - seg(t, TL.pen[2][1] + 0.1, TL.pen[2][1] + 0.5),
  };
  for (const k of Object.keys(PATHS)) {
    const p = $("p_" + k), L = +p.dataset.len;
    const d = k === "arrow" ? seg(t, S[k][0], S[k][1]) : strokeP(t, S[k][0], S[k][1]);
    p.style.strokeDashoffset = L * (1 - d);
    p.style.opacity = d > 0 ? vis[k] : 0;
  }
  $("p_iloop").setAttribute("transform", `translate(${X.x} ${X.y}) scale(${X.k}) translate(${-APPLE.x} ${-APPLE.y})`);
  // Clear all: the ink swells a little as it goes.
  const cl = seg(t, TL.clear, TL.clear + 0.3);
  for (const k of ["loop", "arrow"]) $("p_" + k).style.strokeWidth = 6.5 + 8 * cl;
  $("ink").style.filter = "drop-shadow(0 0 5px rgba(255,91,69,.35))";
  // Badges of moments
  const at = [strokePoint("loop", 0.02), strokePoint("arrow", 0.0), strokePoint("circle", 0.75)];
  const offs = [[44, -22], [-26, 22], [58, 26]];
  TL.moments.forEach((mt, i) => {
    const b = $("bd" + i);
    const s = spring(t - mt);
    const gone = i < 2 ? seg(t, TL.clear, TL.clear + 0.3) : seg(t, TL.pen[2][1] + 0.1, TL.pen[2][1] + 0.5);
    b.style.left = (at[i][0] + offs[i][0]) + "px"; b.style.top = (at[i][1] + offs[i][1]) + "px";
    b.style.opacity = t >= mt ? (1 - gone) : 0;
    b.style.transform = `scale(${s})`;
  });
  // The flash of a moment, and its picture that flies to the pill
  let fl = 0;
  TL.moments.forEach((mt) => { if (t >= mt && t < mt + 0.4) fl = Math.max(fl, 0.5 * (1 - seg(t, mt, mt + 0.4))); });
  $("flash").style.opacity = fl;
  TL.moments.forEach((mt, i) => {
    const f = $("fly" + (i + 1)); const p = seg(t, mt + 0.02, mt + 0.6);
    if (p <= 0 || p >= 1) { f.style.display = "none"; return; }
    f.style.display = "block";
    const [fx, fy] = FOCUS[i + 1];
    const [x0, y0] = toScreen(W0.x + fx, W0.y + fy, t);
    const pop = spring((t - mt) * 1.6);
    const e = eInOut(seg(p, 0.42, 1));
    const x = lerp(x0, 1000, e), y = lerp(y0, 56, e) - Math.sin(Math.PI * e) * 70;
    f.style.left = (x - 100) + "px"; f.style.top = (y - 62) + "px";
    f.style.transform = `scale(${lerp(0.9 + 0.9 * pop, 0.12, e)}) rotate(${lerp(-5, 0, e)}deg)`;
    f.style.opacity = p < 0.9 ? 1 : 1 - seg(p, 0.9, 1);
  });
}

function renderPenbar(t) {
  const p = penOn(t, 1, 3);
  const el = $("penbar");
  el.style.opacity = p;
  el.style.display = p <= 0 ? "none" : "flex";
  el.style.transform = `translateY(${(1 - p) * 30}px) scale(${0.9 + 0.1 * p})`;
  const c = el.querySelector(".clear");
  const k = TL.clear;
  const hot = t >= k - 0.05 && t < k + 0.25;
  c.style.background = hot ? "rgba(255,91,69,.95)" : "rgba(255,255,255,.12)";
  c.style.color = hot ? "#0A0A0C" : "#fff";
  c.style.transform = hot ? "scale(.94)" : "none";
  // The bar shows the color of the settings. The ink does not follow: that is the fault.
  const g = t >= TL.green;
  $("pd0").style.boxShadow = g ? "none" : "0 0 0 2px #fff";
  $("pd2").style.boxShadow = g ? "0 0 0 2px #fff" : "none";
  $("glow").style.opacity = p;
}

function renderPill(t) {
  const P = TL.pill;
  const el = $("pill");
  const s = boing(t - P.in);
  const out = eIn(seg(t, P.out[0], P.out[1]));
  el.style.opacity = clamp((t - P.in) * 8) * (1 - out);
  el.style.display = t < P.in || out >= 1 ? "none" : "flex";
  const live = t >= P.recStart && t < P.recStop;
  const rec = el.querySelector(".rec");
  rec.classList.toggle("live", live);
  const secs = live ? Math.floor(t - P.recStart) : 0;
  rec.querySelector(".rl").textContent = live ? `Stop  0:${String(secs).padStart(2, "0")}` : t >= P.recStop ? "Saved" : "Record";
  rec.style.background = t >= P.recStop ? "#1FA971" : "var(--coral)";
  rec.style.color = t >= P.recStop ? "#fff" : "#0A0A0C";
  const dot = rec.querySelector("i");
  dot.style.display = t >= P.recStop ? "none" : "block";
  dot.style.opacity = live ? 0.55 + 0.45 * Math.cos((t - P.recStart) * Math.PI * 2) : 1;
  let n = 0; for (const m of TL.moments) if (t >= m + 0.55) n++;
  const mo = el.querySelector(".mo");
  mo.textContent = n ? `${n} moment${n > 1 ? "s" : ""}` : "";
  mo.style.display = n ? "inline" : "none";
  const pulse = [P.recStart, P.recStop, ...TL.moments.map(m => m + 0.55)].reduce((a, k) => a + (t >= k && t < k + 0.4 ? 0.09 * Math.sin(Math.PI * seg(t, k, k + 0.4)) : 0), 0);
  el.style.transform = `translateX(-50%) translateY(${(1 - s) * -10 - out * 90}px) scale(${(0.3 + 0.7 * s) * (1 + pulse)})`;
  // Merged, then installed.
  const F = TL.fixed;
  const bp = $("buildpill");
  const bs = boing(t - F.merged);
  const bo = eIn(seg(t, TL.cards.out[0], TL.cards.out[1]));
  bp.style.display = t < F.merged || bo >= 1 ? "none" : "flex";
  bp.style.opacity = clamp((t - F.merged) * 7) * (1 - bo);
  const flip = t >= F.build ? 1 + 0.12 * Math.exp(-(t - F.build) * 9) * Math.cos((t - F.build) * 17) : 1;
  bp.style.transform = `translateX(-50%) translateY(${(1 - bs) * -90 - bo * 90}px) scale(${flip})`;
  if (t >= F.build) { $("bpicon").innerHTML = `<span class="ck">✓</span>`; $("bptext").textContent = "Build 467 is installed"; }
  else { $("bpicon").innerHTML = `<span class="mg"><svg width="18" height="18" viewBox="0 0 18 18" fill="none" stroke="#fff" stroke-width="2" stroke-linecap="round"><circle cx="5" cy="4" r="2"/><circle cx="5" cy="14" r="2"/><circle cx="13" cy="9" r="2"/><path d="M5 6 V12 M5 7 C5 9 8 9 11 9"/></svg></span>`; $("bptext").textContent = "PR 75 is merged"; }
}

function renderSpeech(t) {
  const el = $("speech");
  let cur = null;
  for (const s of TL.speech) if (t >= s[0] && t < s[1]) cur = s;
  if (!cur) { el.style.display = "none"; return; }
  el.style.display = "flex";
  const [a, b, text] = cur;
  const words = text.split(" ");
  const n = Math.min(words.length, Math.floor((t - a) / 0.12) + 1);
  el.querySelector(".tx").innerHTML = words.map((w, i) => `<span style="opacity:${i < n ? 1 : 0}">${w}</span>`).join(" ");
  const sIn = spring(t - a), out = seg(t, b - 0.18, b);
  el.style.opacity = clamp((t - a) * 9) * (1 - out);
  el.style.transform = `translateX(-50%) translateY(${(1 - sIn) * 40 + out * 14}px) scale(${0.85 + 0.15 * sIn})`;
  const talking = n < words.length;
  [...el.querySelectorAll(".bars i")].forEach((bar, i) => {
    const h = talking ? 8 + 24 * Math.abs(Math.sin(t * 13 + i * 1.7)) * Math.abs(Math.sin(t * 5.3 + i)) : 7;
    bar.style.height = h + "px";
  });
}

function renderKeys(t) {
  const el = $("keys");
  let shown = null;
  for (const k of TL.keys.hotkey) if (t >= k && t < k + 0.75) shown = ["⌃", "⌥", "A", k];
  for (const k of TL.keys.esc) if (t >= k && t < k + 0.55) shown = ["esc", k];
  if (!shown) { el.style.display = "none"; return; }
  const k0 = shown[shown.length - 1], keys = shown.slice(0, -1), dur = keys.length > 1 ? 0.75 : 0.55;
  el.style.display = "flex";
  el.innerHTML = keys.map(k => `<span class="k">${k}</span>`).join("");
  const s = spring(t - k0), out = seg(t, k0 + dur - 0.15, k0 + dur);
  el.style.opacity = clamp((t - k0) * 9) * (1 - out);
  el.style.transform = `translateX(-50%) translateY(${(1 - s) * -24}px) scale(${0.8 + 0.2 * s})`;
  [...el.children].forEach((c, i) => {
    const down = t >= k0 + 0.04 + i * 0.03 && t < k0 + 0.4;
    c.style.transform = down ? "translateY(4px)" : "none";
    c.style.boxShadow = down ? "0 0 0 1px rgba(0,0,0,.12), 0 0 0 #D9D9DE" : "";
    c.style.background = down ? "#FFE9E5" : "#fff";
  });
}

function renderNotifs(t) {
  TL.notifs.forEach(([a, b], i) => {
    const el = $("nf" + i);
    if (t < a || t > b) { el.style.display = "none"; return; }
    el.style.display = "flex";
    let slot = 0; if (i === 2) slot = 1 - eInOut(seg(t, TL.notifs[1][1] - 0.3, TL.notifs[1][1] + 0.1));
    const sIn = boing(t - a), out = eIn(seg(t, b - 0.35, b));
    el.style.top = (28 + slot * 108) + "px";
    el.style.opacity = clamp((t - a) * 8) * (1 - out);
    el.style.transform = `translateX(${(1 - sIn) * 470 + out * 470}px) scale(${0.92 + 0.08 * sIn})`;
  });
}

function renderCaption(t) {
  const el = $("cap");
  let c = null; for (const x of TL.captions) if (t >= x[0] && t < x[1]) c = x;
  if (!c) { el.style.opacity = 0; return; }
  if (el.textContent !== c[2]) el.textContent = c[2];
  const i = spring(t - c[0]), o = seg(t, c[1] - 0.22, c[1]);
  el.style.opacity = clamp((t - c[0]) * 7) * (1 - o);
  el.style.transform = `translateX(-50%) translateY(${(1 - i) * 36 + o * 14}px) scale(${0.9 + 0.1 * i})`;
}

// ---------- Agent ----------
const LINE_H = { tool: 42, result: 38, thumbs: 122, edit: 42, test: 42, say: 56 };
function renderAgent(t) {
  const A = TL.agent;
  const el = $("agent");
  const sIn = boing(t - A.in[0]), out = eInOut(seg(t, A.out[0], A.out[1]));
  if (t < A.in[0] || out >= 1) { el.style.display = "none"; return; }
  el.style.display = "block";
  el.style.opacity = clamp((t - A.in[0]) * 6) * (1 - out);
  el.style.transform = `translateX(${(1 - sIn) * 560 + out * 700}px) scale(${0.92 + 0.08 * sIn})`;
  // The person's message
  const bub = $("bubble"); const text = "Do you see the latest meeting? Fix it.";
  const tp = seg(t, A.bubble[0], A.bubble[1]);
  bub.style.display = t < A.bubble[0] ? "none" : "block";
  const sent = t >= A.send;
  bub.innerHTML = text.slice(0, Math.max(1, Math.round(text.length * tp))) + (sent ? "" : `<span style="opacity:${Math.floor(t * 4) % 2 ? 0.2 : 1}">▍</span>`);
  bub.style.transform = !sent ? `scale(${0.85 + 0.15 * spring(t - A.bubble[0])})` : `translateY(${(1 - spring(t - A.send)) * 14}px) scale(${1 + 0.08 * Math.exp(-(t - A.send) * 8) * Math.cos((t - A.send) * 15)})`;
  bub.style.opacity = clamp((t - A.bubble[0]) * 7);
  bub.style.background = sent ? "var(--coral)" : "#2A2A30";
  bub.style.color = sent ? "#0A0A0C" : "#F5F5F7";
  // The work, line by line. The list moves up when it is long.
  let y = 118; const ys = [];
  let bottom = y;
  A.lines.forEach((l) => { ys.push(y); const h = LINE_H[l[1]]; y += h; bottom += h * eOut(seg(t, l[0], l[0] + 0.3)); });
  $("ascroll").style.transform = `translateY(${-Math.max(0, bottom - 590)}px)`;
  A.lines.forEach((l, i) => {
    const e = $("al" + i);
    const [lt, kind, a, b] = l;
    if (t < lt) { e.style.display = "none"; return; }
    e.style.display = "block";
    e.style.top = ys[i] + "px";
    e.style.opacity = clamp((t - lt) * 9);
    e.style.transform = `translateY(${(1 - eOut(clamp((t - lt) / 0.25))) * 12}px)`;
    const typed = (s) => s.slice(0, Math.ceil(s.length * clamp((t - lt) / 0.22)));
    if (kind === "tool") {
      const ok = (t >= lt + 0.25) ? ` <span class="ok">✓</span>` : "";
      e.innerHTML = `<span class="f">⏺ annotate.${a}</span> <span class="a">${typed(b)}</span>${ok}`;
    } else if (kind === "result") {
      e.innerHTML = `⎿ ${typed(a)}`;
    } else if (kind === "say") {
      e.textContent = typed(a);
    } else if (kind === "edit") {
      const p = eOut(clamp((t - lt) / 0.6));
      e.innerHTML = `⏺ ${a}  <span class="plus">+${Math.round(591 * p)}</span> <span class="minus">−${Math.round(21 * p)}</span>`;
    } else if (kind === "test") {
      const run = t < lt + 0.5;
      e.innerHTML = run ? `⏺ Running tests… ${Math.round(842 * clamp((t - lt) / 0.5))}` : `⏺ <span class="ok">✓ ${a}</span>`;
    } else if (kind === "thumbs") {
      A.thumbs.forEach((tt, k) => {
        const th = $("at" + (k + 1)); const s = spring(t - tt);
        th.style.opacity = clamp((t - tt) * 9);
        th.style.transform = `scale(${0.5 + 0.5 * s}) rotate(${(1 - s) * (k - 1) * 8}deg)`;
      });
    }
  });
}

// Dots that go between the app and the agent.
const PACKETS = [];
TL.agent.thumbs.forEach((tt, k) => PACKETS.push({ t0: tt - 0.3, t1: tt, from: [1075, 330 + k * 40], to: [1330 + k * 196, 400], color: "#FF5B45" }));
TL.agent.done.forEach((d, i) => PACKETS.push({ t0: d - 0.25, t1: d, from: [1215, 640], to: [1085, 322 + 102.4 * i], color: "#1FA971" }));
function renderPackets(t) {
  let h = "";
  for (const p of PACKETS) {
    if (t < p.t0 || t > p.t1 + 0.12) continue;
    for (let k = 0; k < 7; k++) {
      const q = eInOut(seg(t - k * 0.012, p.t0, p.t1));
      if (q <= 0 || (q >= 1 && k > 0)) continue;
      const x = lerp(p.from[0], p.to[0], q), y = lerp(p.from[1], p.to[1], q) - Math.sin(Math.PI * q) * 70;
      const s = 1 - k * 0.11, o = (1 - k * 0.14) * (1 - seg(t, p.t1, p.t1 + 0.12));
      h += `<div class="packet" style="left:${x.toFixed(1)}px;top:${y.toFixed(1)}px;background:${p.color};opacity:${o.toFixed(3)};transform:scale(${s.toFixed(2)});box-shadow:0 0 16px 4px ${p.color}66"></div>`;
    }
  }
  $("packets").innerHTML = h;
}

// Small bursts when a thing is done.
const BURSTS = [];
TL.agent.done.forEach((d, i) => BURSTS.push({ t: d, x: 968, y: 342 + 102.4 * i, n: 9, r: 80 }));
BURSTS.push({ t: TL.agent.more[1], x: 960, y: 560, n: 26, r: 220 });
TL.cards.checks.forEach((c, i) => BURSTS.push({ t: c, x: [78, 695, 1312][i], y: [700, 672, 728][i], n: 12, r: 110 }));
const CONF = ["#FF5B45", "#1FA971", "#FFC24B", "#7C5CE0", "#34C759", "#FF8A3D"];
function renderConfetti(t) {
  let h = "";
  BURSTS.forEach((b, bi) => {
    const dt = t - b.t;
    if (dt < 0 || dt > 0.9) return;
    for (let i = 0; i < b.n; i++) {
      const a = 2 * Math.PI * (i / b.n) + rnd(bi * 31 + i) * 0.8, v = b.r * (0.5 + 0.8 * rnd(bi * 17 + i + 5));
      const e = 1 - Math.exp(-dt * 5);
      const x = b.x + Math.cos(a) * v * e, y = b.y + Math.sin(a) * v * e + 220 * dt * dt;
      const s = (6 + 9 * rnd(bi * 13 + i + 9)) * (1 - 0.6 * seg(dt, 0.3, 0.9));
      h += `<div class="conf" style="left:${x.toFixed(1)}px;top:${y.toFixed(1)}px;width:${s.toFixed(1)}px;height:${s.toFixed(1)}px;background:${CONF[(i + bi) % CONF.length]};opacity:${(1 - seg(dt, 0.45, 0.9)).toFixed(3)}"></div>`;
    }
  });
  $("confetti").innerHTML = h;
}

// ---------- Proof ----------
function renderCards(t) {
  const C = TL.cards;
  const pos = [[330, 500, -5], [960, 452, 0], [1590, 500, 5]];
  C.in.forEach((a, i) => {
    const el = $("pc" + i);
    const s = boing(t - a), out = eIn(seg(t, C.out[0] + i * 0.05, C.out[1]));
    if (t < a || out >= 1) { el.style.display = "none"; return; }
    el.style.display = "block";
    const [x, y, r] = pos[i];
    const cd = t - C.checks[i];
    const bump = cd > 0 ? 1 + 0.04 * Math.exp(-cd * 8) * Math.cos(cd * 16) : 1;
    el.style.left = (x - 300) + "px"; el.style.top = (y - 221) + "px";
    el.style.opacity = clamp((t - a) * 7) * (1 - out);
    el.style.transform = `translateY(${(1 - s) * 420 - out * 60}px) rotate(${r * s + (1 - s) * (i - 1) * 10}deg) scale(${(0.6 + 0.4 * s) * (1 - 0.12 * out) * bump})`;
    const k = $("pk" + i);
    k.style.transform = `scale(${t < C.checks[i] ? 0 : spring(cd)})`;
  });
  const wp = eInOut(seg(t, C.wipe[0], C.wipe[1]));
  $("pafter").style.clipPath = `inset(0 ${(100 - wp * 100).toFixed(2)}% 0 0)`;
  const wi = $("pwiper");
  wi.style.left = (wp * 580 - 2) + "px";
  wi.style.opacity = wp > 0 && wp < 1 ? 1 : 0;
}

function render(t) {
  renderCam(t);
  renderBg(t);
  renderIntro(t);
  renderLogo(t);
  renderWindow(t);
  renderInk(t);
  renderPenbar(t);
  renderPill(t);
  renderSpeech(t);
  renderKeys(t);
  renderNotifs(t);
  renderAgent(t);
  renderPackets(t);
  renderConfetti(t);
  renderCards(t);
  renderCaption(t);
  renderCursor(t);
  $("fade").style.opacity = eInOut(seg(t, TL.outro.fade[0], TL.outro.fade[1]));
}
window.render = render;
build();
window.assetsReady = Promise.all([document.fonts.ready, ...["fix-menu.jpg", "fix-ink.jpg", "fix-clear.jpg", "ink-library.jpg", "icon.svg"].map(f => new Promise(r => { const im = new Image(); im.onload = im.onerror = r; im.src = "assets/" + f; }))]);
render(+(new URLSearchParams(location.search).get("t") || 0));
