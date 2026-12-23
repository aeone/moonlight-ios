/* WoW companion — bottom-screen web pane. Talks to wow_helper.py:
   /state.json (merged snapshot, 1 s poll), /health (10 s poll), /icon/<fileDataID>.jpg,
   /packs/wow.json (the companion pack: pages, fixed choices, texts, taps; re-read with /health).
   The page is drawn from the pack (companion-packs/SCHEMA.md): its generic sections and widgets
   here, and the views it names (wow.map, wow.bags, ...) by the render functions below.
   Without the helper's pack it uses the bundled copy (pack-wow.js, from companion-packs/bundle.py).
   Taps go through the app's input bridge: window.bridge.tap(JSON string) — the page never
   clicks the game itself (spec 4.2). Without a bridge, taps are inert.
   Layout is responsive from ~340 px (centre column between gamepad halves) to ~700 px. */
'use strict';

const $ = s => document.querySelector(s);
const e = s => String(s ?? '').replace(/[&<>"]/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]));
const C = {DRUID:'#ff7c0a',PRIEST:'#ffffff',WARRIOR:'#c69b6d',MAGE:'#3fc7eb',ROGUE:'#fff468',
           HUNTER:'#aad372',PALADIN:'#f48cba',SHAMAN:'#0070dd',WARLOCK:'#8788ee',DEATHKNIGHT:'#c41f3b',
           MONK:'#00ff98',DEMONHUNTER:'#a330c9',EVOKER:'#33937f'};
const clsCol = c => C[String(c || '').toUpperCase().replace(/\s+/g, '')] || null;
const Q = ['#9d9d9d','#ffffff','#1eff00','#0070dd','#a335ee','#ff8000','#e6cc80','#00ccff'];   // item quality colours
const PTC = {MANA:'#4aa3ff',RAGE:'#e0503a',ENERGY:'#f2d24a',FOCUS:'#e8914a',RUNIC_POWER:'#46c8e8',FURY:'#c04cd6',
             LUNAR_POWER:'#6ab0ff',INSANITY:'#a060d0',MAELSTROM:'#3a7ae0',PAIN:'#d070d0',ESSENCE:'#4ac8b0'};
const dur = s => s == null ? '' : s < 0 ? '0s' : s >= 3600 ? Math.round(s/3600)+'h' : s >= 60 ? Math.round(s/60)+'m' : Math.round(s)+'s';
const nf = n => Number(n).toLocaleString('en-US');

let S = null, H = null, tab = 'map', fetchErr = null, fetchedAt = 0;
window.__wcState = () => S;   // test hook
// UI state that survives the 1 s re-render
const UI = {bag: null, eq: null, coll: {rep: 1, sk: 1, cur: 1}, q: {zone: null, id: null},
            chat: {stick: true, seen: 0}, soc: {off: {}}, au: {}, hide: {}};
// the pack's UI values (segmented choices, the chat sub-tab), by their `ui` key; `ui.<key>` in bindings
const UIS = {};
const uiv = k => UIS[k];

// Only touch the DOM when the markup really changed (keeps scroll, selection and image loads calm).
function setHTML(el, html) { if (el._h !== html) { el._h = html; el.innerHTML = html; return true; } return false; }

// ---------------------------------------------------------------- icons
// <img loading=lazy> over a letter fallback, coloured quality border; a failed load removes the img
// and remembers the id so the next render does not ask again (the helper answers 404 for unknown ids).
const BAD = new Set();
document.addEventListener('error', ev => {
  const t = ev.target;
  if (t && t.tagName === 'IMG' && t.dataset && t.dataset.ic) { BAD.add(t.dataset.ic); t.remove(); }
}, true);
function icn(id, o = {}) {
  const ok = /^\d+$/.test(String(id ?? '')) && +id > 0 && !BAD.has(String(id));
  const bc = o.q != null && Q[o.q] ? Q[o.q] : (o.bc || '#3a3022');
  const letter = o.letter || '';
  return `<span class="ic ${o.cls || ''}" style="border-color:${bc}"${o.title ? ` title="${e(o.title)}"` : ''}>` +
    `<span class="lt">${e(letter)}</span>` +
    (ok ? `<img loading="lazy" decoding="async" data-ic="${id}" src="icon/${id}.jpg" alt="">` : '') +
    (o.inner || '') + '</span>';
}

// ---------------------------------------------------------------- bridge
function bridgeTap(obj) {
  const b = window.bridge || window.wcb;
  if (b && typeof b.tap === 'function') { b.tap(JSON.stringify(obj)); return true; }
  return false;
}

// ---------------------------------------------------------------- polling
async function pollState() {
  try {
    const r = await fetch('state.json', {cache:'no-store'});
    S = await r.json(); fetchErr = null; fetchedAt = Date.now();
    const b = S && S.bags;      // a helper older than packs sends no bags.used
    if (b && b.used == null && Number.isInteger(b.total) && Number.isInteger(b.free)) b.used = b.total - b.free;
  } catch (x) { fetchErr = x; }
  renderTop(); renderTab();
}
async function pollHealth() {
  try { H = await (await fetch('health', {cache:'no-store'})).json(); } catch (x) { H = null; }
  renderTop();
  loadPack();
}

// ---------------------------------------------------------------- the pack (companion-packs/packs/wow.json)
// Read from the helper (so an edit there shows at the next /health poll), else the bundled copy.
let PACK = null, packText = null, TABS = [];
const PAGES = new Map();
const packOk = p => !!(p && p.schema === 1 && Array.isArray(p.pages) && p.pages.length &&
  p.pages.every(g => g && typeof g.id === 'string' && /^[a-z0-9][a-z0-9-]*$/.test(g.id) && Array.isArray(g.sections)));
async function loadPack() {
  let txt = null, p = null;
  try {
    const ac = window.AbortController ? new AbortController() : null, to = ac && setTimeout(() => ac.abort(), 4000);
    const r = await fetch('packs/wow.json', {cache: 'no-store', signal: ac ? ac.signal : undefined});
    if (r.ok) { txt = await r.text(); p = JSON.parse(txt); }
    clearTimeout(to);
  } catch (_) { p = null; }
  if (packOk(p)) p = forRenderer(p, RENDERER);
  if (!packOk(p)) { if (PACK) return; p = forRenderer((window.WC_PACKS || {}).wow, RENDERER); txt = 'bundled'; }
  if (!packOk(p) || txt === packText) return;
  packText = txt; applyPack(p);
}
// <for-renderer> (tests/test_companion_packs.py runs this block in node)
// This page is the "web" renderer (SCHEMA.md, "For some renderers only"): a copy of the pack without the
// pages, sections and widgets whose `only` leaves it out, nor widgets whose action is a `device` one.
const RENDERER = 'web';
function forRenderer(p, me) {
  if (!p || typeof p !== 'object' || !Array.isArray(p.pages)) return p;
  const mine = x => !(x && Array.isArray(x.only)) || x.only.includes(me);
  const deviceOnly = w => [w.action, w.actionOn].some(a => a && a.do === 'device');
  const widget = w => mine(w) && !deviceOnly(w);
  const section = s => {
    if (!mine(s)) return null;
    const o = {...s};
    if (Array.isArray(s.items)) o.items = s.items.filter(w => w && widget(w));
    if (s.repeat && s.repeat.item && !widget(s.repeat.item)) delete o.repeat;
    return o;
  };
  const out = {...p, pages: p.pages.filter(mine).map(g => ({...g, sections: (g.sections || []).map(section).filter(Boolean)}))};
  if (p.status) { const st = section(p.status); if (st) out.status = st; else delete out.status; }
  return out;
}
// </for-renderer>
// (Re)build the tab strip and one <section> per page; keeps the open tab when the new pack still has it.
function applyPack(p) {
  PACK = p; PAGES.clear(); TABS = p.pages.map(g => g.id);
  const ly = (p.data && p.data.layers) || [];
  LAYERS = ly.map(x => x.k); LAYER_NAME = Object.fromEntries(ly.map(x => [x.k, x.label]));
  for (const g of p.pages) PAGES.set(g.id, g);
  for (const g of p.pages) for (const s of g.sections) for (const w of (s.items || [])) if (w.w === 'segmented') uiInit(w.ui, w.default || w.options[0].v, w.persist);
  for (const g of p.pages) for (const s of g.sections) if (s.view === 'wow.chat' && s.params && s.params.ui) uiInit(s.params.ui, (s.params.subs || [{v: 'all'}])[0].v);
  if (!PAGES.has(tab)) tab = TABS[0];
  const tb = $('#tabs');
  tb.innerHTML = p.pages.map(g => `<button data-t="${e(g.id)}"${g.id === tab ? ' class="on"' : ''}>${e(g.label)}</button>`).join('');
  tb.querySelectorAll('button').forEach(b => b.onclick = () => showTab(b.dataset.t));
  $('main').innerHTML = p.pages.map(g => `<section id="t-${e(g.id)}"${g.id === tab ? '' : ' hidden'}></section>`).join('');
  renderTop(); renderTab();
}
function uiInit(k, def, persist) {
  if (k in UIS) return;
  let v = def;
  if (persist) try { v = localStorage.getItem(persist) || def; } catch (_) {}
  UIS[k] = v;
}
const pageSections = () => (PAGES.get(tab) || {sections: []}).sections;
const pageHas = view => pageSections().some(s => s.view === view);
function segFor(k) {
  for (const g of (PACK ? PACK.pages : [])) for (const s of g.sections) for (const w of (s.items || [])) if (w.w === 'segmented' && w.ui === k) return w;
  return null;
}

// ---- bindings: "a.b.0.c" in state.json, "health.x" in /health, "ui.k" a UI value, ".x" in the repeated item
function get(path, item) {
  if (path == null) return undefined;
  if (path === '.') return item;
  let cur, parts;
  if (path[0] === '.') { cur = item; parts = path.slice(1).split('.'); }
  else {
    parts = path.split('.');
    if (parts[0] === 'ui') { cur = UIS; parts.shift(); }
    else if (parts[0] === 'health') { cur = H; parts.shift(); }
    else cur = S;
  }
  for (const k of parts) { if (cur == null) return undefined; cur = cur[k]; }
  return cur;
}
function cond(c, item) {
  if (c == null) return true;
  if (typeof c === 'object') return get(c.bind, item) == fill(c.eq, item);   // loose: "3" equals 3
  const neg = c[0] === '!', v = get(neg ? c.slice(1) : c, item);
  const t = Array.isArray(v) ? v.length > 0 : !!v;
  return neg ? !t : t;
}
const FMT = {
  text: v => String(v), int: v => nf(v), fixed1: v => Number(v).toFixed(1), pct: v => Math.round(v * 100) + '%',
  coords: v => (v * 100).toFixed(1), duration: v => dur(v), onoff: v => (v === true || v === 'true' || v === 1) ? 'on' : 'off',
  money: v => { const m = +v || 0, g = Math.floor(m / 10000), s = Math.floor((m % 10000) / 100), c = m % 100;
    return (g ? nf(g) + 'g ' : '') + (g || s ? s + 's ' : '') + c + 'c'; },
};
const fmtVal = (v, f) => v == null || v === '' ? '' : (FMT[f] || FMT.text)(v);
// "{path}" or "{path|format}" placeholders; missing values are empty
const tpl = (s, item) => String(s ?? '').replace(/\{([^{}|]+)(?:\|([a-z0-9]+))?\}/g, (_, p, f) => fmtVal(get(p.trim(), item), f));
// an action's fields: a string that is exactly one "{path}" keeps the value's type, others are templates
function fill(x, item) {
  if (typeof x === 'string') { const m = /^\{([^{}|]+)\}$/.exec(x); return m ? get(m[1].trim(), item) : tpl(x, item); }
  if (Array.isArray(x)) return x.map(y => fill(y, item));
  if (x && typeof x === 'object') { const o = {}; for (const k in x) o[k] = fill(x[k], item); return o; }
  return x;
}
function runAction(a, item) {
  if (!a) return;
  if (a.do === 'bridge') bridgeTap(fill(a.tap, item));
  else if (a.do === 'key') bridgeTap({t: 'key', keys: a.keys, holdMs: a.holdMs || 0});      // the app sends the chord into the game
  else if (a.do === 'page') { if (PAGES.has(a.page)) showTab(a.page); }
  else if (a.do === 'ui') Object.assign(UIS, fill(a.set, item));
  else if (a.do === 'helper') {
    const b = fill(a.body, item);
    fetch(fill(a.path, item).replace(/^\//, ''), {method: a.method || 'POST', headers: {'X-Sys': '1', 'X-Helper-Key': window.HELPER_KEY || '', 'Content-Type': 'application/json'},
      body: (a.method || 'POST') === 'GET' ? undefined : (typeof b === 'string' ? b : JSON.stringify(b ?? {}))}).catch(() => {});
  }
}

// ---- generic sections and widgets (the views are the render functions further down)
let TAPS = [];        // the actions of the buttons drawn in this render, by data-i
const BLOCK = w => (w.w === 'text' && ['empty', 'note'].includes(w.style)) || (w.w === 'segmented' && w.style === 'subs');
function widgetHTML(w, item) {
  if (w.if != null && !cond(w.if, item)) return '';
  switch (w.w) {
    case 'text': {
      const t = e(tpl(w.text, item));
      return w.style === 'title' ? `<span class="t">${t}</span>` : w.style === 'note' ? `<div class="note">${t}</div>`
        : w.style === 'empty' ? `<div class="empty">${t}</div>` : w.style === 'hint' ? `<span class="hint">${t}</span>` : `<span>${t}</span>`;
    }
    case 'readout': {
      const v = w.bind != null ? get(w.bind, item) : undefined;
      const val = w.text != null ? e(tpl(w.text, item)) : w.format === 'money' ? money(+v || 0) : e(fmtVal(v, w.format));
      return `<span${w.tone && w.tone !== 'normal' ? ` class="${w.tone === 'warn' ? 'bad' : w.tone === 'on' ? 'ok' : w.tone === 'dim' ? 'dim' : 'gold'}"` : ''}>` +
        (w.label ? `<span class="dim">${e(tpl(w.label, item))}</span> ` : '') + val + '</span>';
    }
    case 'bar': {
      const v = +get(w.value, item) || 0, mx = +get(w.max, item) || 0;
      return `<div class="pbw">${w.label ? `<span class="dim">${e(tpl(w.label, item))}</span>` : ''}${pbar(mx ? v / mx : 0, w.color || '#9a7a2a', mx ? nf(v) + ' / ' + nf(mx) : '')}</div>`;
    }
    case 'segmented': {
      const cur = UIS[w.ui];
      const bs = w.options.map(o => `<button class="${cur === o.v ? 'on' : ''}" data-a="${e(w.ui)}" data-v="${e(o.v)}">${e(o.label)}</button>`).join('');
      return w.style === 'subs' ? `<div class="subs">${bs}</div>` : `<span class="seg">${bs}</span>`;
    }
    case 'button': {
      const on = w.on != null && cond(w.on, item), en = w.enabled == null || cond(w.enabled, item);
      const i = TAPS.push({a: on && w.actionOn ? w.actionOn : w.action, item}) - 1;
      const tone = on ? 'on' : en ? (w.tone || 'normal') : 'dim';
      const sp = w.span ? ` style="grid-column:span ${w.span[0]};grid-row:span ${w.span[1]}"` : '';
      return `<button class="pbtn t-${tone}"${en ? ` data-a="pack" data-i="${i}"` : ''}${sp}><b>${e(tpl(w.label, item))}</b>` +
        (w.sub ? `<small>${e(tpl(w.sub, item))}</small>` : '') + '</button>';
    }
    case 'stepper': {
      const v = get(w.bind, item), known = v != null;
      const mn = +fill(w.min ?? -Infinity, item), mx = +fill(w.max ?? Infinity, item);
      const dn = TAPS.push({a: w.action, item, value: known && v > mn ? +v - 1 : null}) - 1;
      const up = TAPS.push({a: w.action, item, value: known && v < mx ? +v + 1 : null}) - 1;
      return `<div class="pstep"><span class="dim">${e(tpl(w.label, item))}</span><span><button data-a="pack" data-i="${dn}">−</button>` +
        `<b>${known ? e(v) : '?'}</b><button data-a="pack" data-i="${up}">+</button></span></div>`;
    }
  }
  return '';
}
function sectionHTML(s) {
  if (s.if != null && !cond(s.if)) return '';
  if (s.kind === 'view') {
    const v = VIEWS[s.view];
    return v ? v(s.params || {}, s) : `<div class="empty">this companion page cannot show ${e(s.view)} yet</div>`;
  }
  if (s.kind === 'row') {
    const items = s.items.filter(w => w.if == null || cond(w.if));
    const h = items.map(w => widgetHTML(w)).join('');
    return items.length === 1 && BLOCK(items[0]) ? h : h ? `<div class="bar">${h}</div>` : '';
  }
  if (s.kind === 'grid') {
    let h = (s.items || []).map(w => widgetHTML(w)).join('');
    if (s.repeat) { const arr = get(s.repeat.each); if (Array.isArray(arr)) h += arr.slice(0, s.repeat.max || 200).map(x => widgetHTML(s.repeat.item, x)).join(''); }
    const cols = s.cols || (PAGES.get(tab).grid || PACK.grid || {}).cols || 7;
    return (s.title ? `<h2>${e(s.title)}</h2>` : '') + `<div class="pgrid" style="grid-template-columns:repeat(${cols},1fr)">${h}</div>`;
  }
  return '';
}

// ---------------------------------------------------------------- tabs
function showTab(t) {
  if (!PAGES.has(t)) return;
  tab = t;
  document.querySelectorAll('#tabs button').forEach(x => {
    const on = x.dataset.t === tab; x.classList.toggle('on', on);
    if (on && x.scrollIntoView) x.scrollIntoView({inline: 'nearest', block: 'nearest'});
  });
  for (const id of TABS) document.getElementById('t-' + id).hidden = id !== tab;
  if (pageHas('wow.chat')) { UI.chat.stick = true; }
  $('main').scrollTop = 0;
  renderTab();
}
// views that keep their own DOM (a canvas, a scrolled log): they take the page's element and must be its only section
const OWN = {'wow.map': (el) => renderMap(el), 'wow.chat': (el, p) => renderChat(el, p)};
function renderTab() {
  if (!S || !PACK) return;
  const el = document.getElementById('t-' + tab), secs = pageSections();
  const own = secs.find(s => s.kind === 'view' && OWN[s.view]);
  if (own) { OWN[own.view](el, own.params || {}); return; }
  TAPS = [];
  setHTML(el, secs.map(sectionHTML).join(''));
}

// one delegated click handler: every interactive element carries data-a (action) + data-v
const ACT = {
  // a pack button or stepper; a stepper's step carries the new value (null: at its limit)
  pack: (v, a) => { const t = TAPS[+a.dataset.i]; if (!t || t.value === null) return;
    runAction(t.a, t.value === undefined ? t.item : {...t.item, value: t.value}); },
  bag: v => { UI.bag = UI.bag === v ? null : v; },
  eq: v => { UI.eq = UI.eq === v ? null : v; },
  coll: v => { UI.coll[v] = !UI.coll[v]; },
  au: v => { UI.au[v] = !UI.au[v]; },
  qzone: v => { UI.q = {zone: v, id: null}; $('main').scrollTop = 0; },
  qopen: (v, a) => { if (a && a.dataset.z != null) UI.q.zone = a.dataset.z; UI.q.id = v; $('main').scrollTop = 0; },
  qroot: () => { UI.q = {zone: null, id: null}; $('main').scrollTop = 0; },
  qback: () => { qBack(); },
  chjump: () => { UI.chat.stick = true; const l = $('#chlog'); if (l) l.scrollTop = l.scrollHeight; const j = $('#chjump'); if (j) j.hidden = true; },
  socoff: v => { UI.soc.off[v] = !UI.soc.off[v]; },
  // a gamepad-layer cell (Actions, Macros): the action is the view's `tap` in the pack
  cell: (v, a) => { const sec = pageSections().find(s => s.params && s.params.tap);
    runAction(sec ? sec.params.tap : null, {row: a.dataset.row, p: +a.dataset.p, cell: +a.dataset.cell, id: +a.dataset.id, k: a.dataset.k}); },
};
// a segmented choice (or the chat sub-tabs): data-a is its `ui` key, data-v the option
function setUi(k, v) {
  UIS[k] = v;
  const w = segFor(k);
  if (w && w.persist) try { localStorage.setItem(w.persist, v); } catch (_) {}
  if (w && w.resetScroll) $('main').scrollTop = 0;
  if (pageHas('wow.chat')) UI.chat.stick = true;
}
document.addEventListener('click', ev => {
  const a = ev.target.closest && ev.target.closest('[data-a]');
  if (!a) return;
  if (ACT[a.dataset.a]) ACT[a.dataset.a](a.dataset.v, a);
  else if (a.dataset.a in UIS) setUi(a.dataset.a, a.dataset.v);
  else return;
  renderTab();
});
function qBack() { if (UI.q.id != null) UI.q.id = null; else UI.q.zone = null; $('main').scrollTop = 0; }
// For a hosting app / gamepad "B": returns true if the page consumed it (quest drill-down).
window.addEventListener('resize', () => { if (typeof renderTab === 'function') renderTab(); });
window.wcBack = () => { if (pageHas('wow.quests') && (UI.q.zone != null || UI.q.id != null)) { qBack(); renderTab(); return true; } return false; };

// ---------------------------------------------------------------- top bar
function renderTop() {
  const z = $('#zone'), chip = $('#chip'), off = $('#off'), badges = $('#badges');
  if (fetchErr || !S) { z.textContent = 'helper not reachable'; chip.textContent = ''; off.hidden = false;
    off.textContent = 'The helper is not reachable from here. Check it is running on the stream host (port 8744) and the address in the pane gear.'; return; }
  const m = S.map || {};
  const live = S.gameLive, out = S.loggedOut;
  const stale = out || (!live && ((S.ages && (S.ages.beat == null || S.ages.beat > 30) && (S.ages.auras == null || S.ages.auras > 120))));
  document.body.style.opacity = stale ? 0.55 : 1;
  z.textContent = out ? 'Not in game' : ((m.zone || '—') + (m.subzone ? ' · ' + m.subzone : '') +
      (m.x != null ? `  ${(m.x*100).toFixed(1)}, ${(m.y*100).toFixed(1)}` : ''));
  const bs = [];
  if (m.indoors) bs.push('indoors');
  if (m.inst) bs.push('instance');
  if (m.onTaxi) bs.push('flight');
  if (S.dungeon && S.dungeon.dn) bs.push('⚔ ' + e(S.dungeon.dn));
  badges.innerHTML = bs.map(b => `<span class="dim">· ${b}</span>`).join('');
  chip.innerHTML = out ? '<span class="bad">logged out</span>'
    : S.gameLive ? '<span class="ok">live</span>' : '<span class="dim">waiting…</span>';
  off.hidden = !out;
  off.textContent = out ? 'WoW is not running or logged out — the last data is kept dimmed below.' : '';
}

// ---------------------------------------------------------------- map tab
function renderMap(el) {
  if (!$('#map')) el.innerHTML = '<div id="mapwrap"><canvas id="map"></canvas></div><div id="mapfoot"></div>';
  const cv = $('#map'), wrap = $('#mapwrap');
  const availW = wrap.clientWidth || 340;
  const availH = Math.max(140, window.innerHeight - 62);
  let w = Math.min(availW - 4, availH * 1.5);
  let hgt = w / 1.5;                                   // zone maps are exactly 3:2
  const dpr = window.devicePixelRatio || 1;
  cv.style.width = w + 'px'; cv.style.height = hgt + 'px';
  cv.width = Math.round(w * dpr); cv.height = Math.round(hgt * dpr);
  const c = cv.getContext('2d'); c.setTransform(dpr, 0, 0, dpr, 0, 0);
  c.clearRect(0, 0, w, hgt);
  const m = S.map || {};

  // grid
  c.strokeStyle = '#241f17'; c.lineWidth = 1;
  for (let i = 1; i < 10; i++) {
    c.beginPath(); c.moveTo(w*i/10, 0); c.lineTo(w*i/10, hgt); c.stroke();
    c.beginPath(); c.moveTo(0, hgt*i/10); c.lineTo(w, hgt*i/10); c.stroke();
  }
  c.fillStyle = '#3a3022'; c.font = '8px sans-serif';
  for (let i = 1; i < 10; i += 2) { c.fillText(String(i*10), 2, hgt*i/10 - 2); c.fillText(String(i*10), w*i/10 + 2, hgt - 2); }

  const px = x => x * w, py = y => y * hgt;
  const inMap = (x, y) => x >= 0 && x <= 1 && y >= 0 && y <= 1;
  const label = (x, y, txt, color, dx = 0, dy = -8) => {
    c.fillStyle = color; c.font = '9px sans-serif'; c.textAlign = 'center';
    c.fillText(txt, px(x) + dx, py(y) + dy); c.textAlign = 'left';
  };

  // movement trail (from the 30 Hz sample ring riding the position ticks) — under the pins
  if (m.tr) {
    const pts = m.tr.split(';').map(s => s.split(',')).filter(a => a.length === 4);
    c.strokeStyle = 'rgba(235,215,160,.5)'; c.lineWidth = 2.5; c.lineCap = 'round'; c.beginPath(); let started = false;
    for (const [, xs, ys] of pts) {
      const x = +xs / 10000, y = +ys / 10000;
      if (!inMap(x, y)) continue;
      if (!started) { c.moveTo(px(x), py(y)); started = true; } else c.lineTo(px(x), py(y));
    }
    if (started) c.stroke(); c.lineWidth = 1; c.lineCap = 'butt';
  }
  // flight nodes (continent-wide list, clipped to this map)
  for (const f of (m.fly || [])) if (inMap(f.x, f.y)) {
    c.fillStyle = '#3d6a8a'; c.beginPath();
    c.moveTo(px(f.x), py(f.y) - 4); c.lineTo(px(f.x) - 4, py(f.y) + 3); c.lineTo(px(f.x) + 4, py(f.y) + 3);
    c.closePath(); c.fill();
  }
  // POIs
  for (const p of (m.pois || [])) if (inMap(p.x, p.y)) {
    c.fillStyle = '#3fc7eb'; c.save(); c.translate(px(p.x), py(p.y)); c.rotate(Math.PI/4);
    c.fillRect(-3, -3, 6, 6); c.restore();
    if (p.name) label(p.x, p.y, p.name, '#7fb8d4');
  }
  // quests on this map
  for (const q of (m.quests || [])) if (inMap(q.x, q.y)) {
    const done = q.done;
    c.fillStyle = done ? '#8fcf7a' : '#f2c75c';
    c.beginPath(); c.arc(px(q.x), py(q.y), 5, 0, 7); c.fill();
    c.fillStyle = '#14110d'; c.font = 'bold 8px sans-serif'; c.textAlign = 'center';
    c.fillText(done ? '?' : '!', px(q.x), py(q.y) + 3); c.textAlign = 'left';
    label(q.x, q.y, (q.title || '') + (q.dist != null ? ' · ' + q.dist + 'y' : ''), done ? '#8fcf7a' : '#e8c981', 0, -9);
    if (q.done && q.tx != null && q.ty != null && inMap(q.tx, q.ty)) {    // hand-in waypoint
      c.strokeStyle = '#8fcf7a'; c.beginPath(); c.arc(px(q.tx), py(q.ty), 4, 0, 7); c.stroke();
    }
  }
  // focused-quest way out of this map: point the map edge from the player
  if (m.stWay && m.x != null) {
    const dx = m.stWay.x - m.x, dy = m.stWay.y - m.y;
    if (Math.abs(dx) + Math.abs(dy) > 0.001) {
      const a = Math.atan2(dx, -dy);
      c.save(); c.translate(px(m.x + dx*0.5), py(m.y + dy*0.5)); c.rotate(a);
      c.fillStyle = '#f2c75c'; c.beginPath(); c.moveTo(0,-7); c.lineTo(5,2); c.lineTo(-5,2); c.closePath(); c.fill();
      c.restore();
    }
  }
  // user waypoint
  if (m.uwp && m.uwp.m === m.mapID && inMap(m.uwp.x, m.uwp.y)) {
    c.strokeStyle = m.uwp.st ? '#f2c75c' : '#b8b0a0'; c.lineWidth = 1.5;
    c.beginPath(); c.arc(px(m.uwp.x), py(m.uwp.y), 4, 0, 7); c.stroke(); c.lineWidth = 1;
  }
  // corpse / ghost
  for (const k of ['corpse', 'ghost']) {
    const p = m[k];
    if (p && inMap(p.x, p.y)) {
      c.strokeStyle = k === 'corpse' ? '#e06b5a' : '#9fb6d4'; c.lineWidth = 2;
      c.beginPath(); c.moveTo(px(p.x)-4, py(p.y)-4); c.lineTo(px(p.x)+4, py(p.y)+4);
      c.moveTo(px(p.x)+4, py(p.y)-4); c.lineTo(px(p.x)-4, py(p.y)+4); c.stroke(); c.lineWidth = 1;
    }
  }
  // group members: world coords -> this map's coords via the zone rect
  const r = m.rect;
  if (r && r.l != null && r.r != null && r.t != null && r.b != null) {
    const W = r.l - r.r, Hh = r.t - r.b;
    for (const g of (m.grp || [])) {
      if (g.wx == null || g.wy == null || W <= 0 || Hh <= 0) continue;
      const nx = (r.l - g.wy) / W, ny = (r.t - g.wx) / Hh;
      if (!inMap(nx, ny)) continue;
      c.fillStyle = '#' + (g.col || 'ffffff');
      c.beginPath(); c.arc(px(nx), py(ny), 4, 0, 7); c.fill();
      if (g.dead) { c.strokeStyle = '#e06b5a'; c.beginPath(); c.moveTo(px(nx)-4, py(ny)-4); c.lineTo(px(nx)+4, py(ny)+4); c.stroke(); }
      if (g.n) label(nx, ny, g.n, '#' + (g.col || 'ffffff'), 0, 11);
    }
  }
  // player arrow (facing 0 = north, counter-clockwise — same rule as the game's minimap)
  if (m.x != null && m.y != null && inMap(m.x, m.y)) {
    c.save(); c.translate(px(m.x), py(m.y)); c.rotate(-(m.facing || 0));
    c.fillStyle = '#f5efe0'; c.strokeStyle = '#14110d';
    c.beginPath(); c.moveTo(0, -8); c.lineTo(5, 5); c.lineTo(0, 2); c.lineTo(-5, 5); c.closePath();
    c.fill(); c.stroke(); c.restore();
  } else if (!m.mapID) {
    c.fillStyle = '#9a8e74'; c.font = '12px sans-serif'; c.textAlign = 'center';
    c.fillText('no map data yet — enable the add-ons and move the character', w/2, hgt/2); c.textAlign = 'left';
  }

  const foot = [];
  if (m.mapID != null) foot.push('uiMap ' + m.mapID);
  if (m.viewRadius) foot.push('view r' + Math.round(m.viewRadius * 533.33) + 'y');
  const nq = (m.quests || []).length, ng = (m.grp || []).length;
  if (nq) foot.push(nq + ' quest pin' + (nq > 1 ? 's' : ''));
  if (ng) foot.push(ng + ' group member' + (ng > 1 ? 's' : ''));
  if (m.chk && m.chk.ok === 0) foot.push('coords self-test failed');
  $('#mapfoot').textContent = foot.join(' · ');
}

// ---------------------------------------------------------------- shared bits
const money = m => {
  const g = Math.floor(m / 10000), s = Math.floor((m % 10000) / 100), c = m % 100;
  return (g ? `${nf(g)}<span style="color:#f2c75c">g</span> ` : '') + (g || s ? `${s}<span style="color:#c0c0c0">s</span> ` : '') +
         `${c}<span style="color:#b87333">c</span>`;
};
const pbar = (frac, col, txt) => `<div class="pb"><i style="width:${Math.max(0, Math.min(1, frac)) * 100}%;background:${col}"></i><span>${e(txt || '')}</span></div>`;
const word = s => String(s || '').toLowerCase().replace(/_/g, ' ').replace(/^./, c => c.toUpperCase());
const gameNow = () => { const g = S && S.actionbar && S.actionbar.hudS && S.actionbar.hudS.g;
  return g != null ? g + (S.barAge || 0) + (Date.now() - fetchedAt) / 1000 : null; };
// name -> class file, from every list that knows both (party, social) — colours chat speakers
function classOf(name) {
  if (!name || !S) return null;
  const k = String(name).split('-')[0];
  if (!classOf.m || classOf.t !== fetchedAt) {
    const m = new Map(); classOf.t = fetchedAt; classOf.m = m;
    for (const x of (S.party || [])) if (x.n && x.c) m.set(x.n.split('-')[0], x.c);
    const so = S.social || {};
    for (const part of ['group', 'friends', 'guild'])
      for (const x of ((so[part] && so[part].list) || [])) { const n = x.n; if (n && x.cls) m.set(n.split('-')[0], x.cls); }
    for (const x of ((so.friends && so.friends.bn) || [])) if (x.char && x.cls) m.set(x.char, x.cls);
    for (const l of (S.chat || [])) if (l.who && l.cls && !m.has(l.who)) m.set(l.who.split('-')[0], l.cls);
  }
  return classOf.m.get(k) || null;
}

// ---------------------------------------------------------------- items: detail + compare
const INVSLOTS = {INVTYPE_HEAD: [1], INVTYPE_NECK: [2], INVTYPE_SHOULDER: [3], INVTYPE_BODY: [4], INVTYPE_CHEST: [5], INVTYPE_ROBE: [5],
  INVTYPE_WAIST: [6], INVTYPE_LEGS: [7], INVTYPE_FEET: [8], INVTYPE_WRIST: [9], INVTYPE_HAND: [10], INVTYPE_FINGER: [11, 12],
  INVTYPE_TRINKET: [13, 14], INVTYPE_CLOAK: [15], INVTYPE_WEAPON: [16, 17], INVTYPE_2HWEAPON: [16], INVTYPE_WEAPONMAINHAND: [16],
  INVTYPE_SHIELD: [17], INVTYPE_WEAPONOFFHAND: [17], INVTYPE_HOLDABLE: [17], INVTYPE_RANGED: [18], INVTYPE_RANGEDRIGHT: [18],
  INVTYPE_THROWN: [18], INVTYPE_RELIC: [18], INVTYPE_TABARD: [19]};
const SLOTNAME = {1: 'Head', 2: 'Neck', 3: 'Shoulder', 4: 'Shirt', 5: 'Chest', 6: 'Waist', 7: 'Legs', 8: 'Feet', 9: 'Wrist', 10: 'Hands',
  11: 'Ring 1', 12: 'Ring 2', 13: 'Trinket 1', 14: 'Trinket 2', 15: 'Back', 16: 'Main hand', 17: 'Off hand', 18: 'Ranged', 19: 'Tabard'};
const fmtv = v => Number.isInteger(v) ? String(v) : String(Math.round(v * 10) / 10);
const sgn = v => (v > 0 ? '+' : '') + fmtv(v);
function statsHTML(stats) {
  if (!stats || !stats.length) return '';
  return '<div class="stl">' + stats.map(s => `<span><b class="${s.v < 0 ? 'bad' : 'ok'}">${sgn(s.v)}</b> ${e(s.n || s.k)}</span>`).join('') + '</div>';
}
function compareHTML(it) {
  const slots = INVSLOTS[it.equip];
  if (!slots) return '';
  const eq = new Map((S.equipped || []).filter(r => r.item || r.id).map(r => [r.slot, r]));
  let h = '<div class="cmp">';
  for (const s of slots) {
    const cur = eq.get(s);
    const lab = SLOTNAME[s] || 'slot ' + s;
    if (!cur) { h += `<div class="cr"><span class="dim">${lab}:</span> nothing equipped</div>`; continue; }
    const nw = new Map((it.stats || []).map(x => [x.k, x])), od = new Map((cur.stats || []).map(x => [x.k, x]));
    const rows = [];
    for (const k of new Set([...nw.keys(), ...od.keys()])) {
      const d = (nw.get(k) ? nw.get(k).v : 0) - (od.get(k) ? od.get(k).v : 0);
      if (Math.abs(d) > 1e-9) rows.push([d, (nw.get(k) || od.get(k)).n || k]);
    }
    rows.sort((a, b) => b[0] - a[0]);
    const il = it.ilvl != null && cur.ilvl != null ? it.ilvl - cur.ilvl : null;
    h += `<div class="cr"><span class="dim">vs ${lab}</span> <b style="color:${Q[cur.quality] || '#e8dcc0'}">${e(cur.item || cur.name)}</b>` +
      (il != null ? ` <span class="${il > 0 ? 'ok' : il < 0 ? 'bad' : 'dim'}">ilvl ${sgn(il)}</span>` : '') + '</div>';
    h += rows.length ? '<div class="stl">' + rows.map(([d, n]) => `<span><b class="${d > 0 ? 'ok' : 'bad'}">${sgn(d)}</b> ${e(n)}</span>`).join('') + '</div>'
                     : '<div class="dim cr">no stat difference</div>';
  }
  if (it.equip === 'INVTYPE_2HWEAPON') { const oh = eq.get(17); if (oh) h += `<div class="cr dim">also replaces off hand: ${e(oh.item || oh.name)}</div>`; }
  return h + '</div>';
}
// o: {it, nm, label, compare}
function itemDetail(o) {
  const it = o.it, nm = o.nm;
  const sub = it.itype ? it.itype + (it.isub && it.isub !== it.itype ? ' / ' + it.isub : '') : '';
  const flags = [it.bound && 'bound', it.quest && 'quest item', it.locked && 'locked', it.use && 'usable', it.readable && 'readable',
    it.noValue && 'no sell value', it.dur != null && 'durability ' + it.dur + '%'].filter(Boolean);
  const tip = (it.tip || []).slice(1).filter(t => t && t.t && !/^[+-]?\d+(\.\d+)? [A-Za-z' ]+$/.test(t.t) && t.t !== 'Soulbound')
    .slice(0, 12).map(t => `<div style="color:#${/^[0-9a-f]{6}$/i.test(t.c || '') ? t.c : 'c9bfa6'}">${e(t.t)}${t.r ? ` <span class="dim">${e(t.r)}</span>` : ''}</div>`).join('');
  return `<div class="detail">${icn(it.icon, {q: it.quality, letter: nm.slice(0, 3)})}<div class="tx">` +
    `<div><b style="color:${Q[it.quality] || '#e8dcc0'}">${e(nm)}</b>${it.count > 1 ? ` <span class="dim">×${it.count}</span>` : ''}</div>` +
    `<div class="dim">${[o.label, it.ilvl && 'ilvl ' + it.ilvl, sub, it.equip && it.equip.replace('INVTYPE_', '').toLowerCase()].filter(Boolean).map(e).join(' · ')}</div>` +
    (flags.length ? `<div class="dim">${flags.map(e).join(' · ')}</div>` : '') +
    statsHTML(it.stats) + (tip ? `<div class="tip">${tip}</div>` : '') + (o.compare ? compareHTML(it) : '') + '</div></div>';
}

// ---------------------------------------------------------------- bags tab
// the pack draws the "Bags n/m · Slots|Type · money" row and the no-data text; this is the detail + grid
function viewBags(p) {
  const b = S.bags;
  if (!b) return '';
  const TYPE_ORDER = p.typeOrder || [];
  const bagMode = () => UIS[p.sortUi || 'bagsort'] === 'type' ? 'type' : 'slots';
  const items = b.items || [];
  const keyOf = it => (it.bag ?? 0) + ':' + it.slot;
  const sel = UI.bag ? items.find(i => keyOf(i) === UI.bag) : null;
  const cell = it => {
    const key = keyOf(it), nm = it.name || ('#' + it.id);
    const marks = (it.quest ? '<span class="tl q">!</span>' : '') + (it.locked ? '<span class="tl l">⚿</span>' : '');
    return `<span data-a="bag" data-v="${key}" title="${e(nm)}">` + icn(it.icon, {q: it.quality, letter: nm.slice(0, 3),
      cls: UI.bag === key ? 'sel' : '', inner: marks + (it.count > 1 ? `<span class="n">${it.count}</span>` : '')}) + '</span>';
  };
  let grid = '<div class="grid">';
  if (bagMode() === 'type') {
    const g = new Map();
    for (const it of items) { const t = it.itype || 'Other'; if (!g.has(t)) g.set(t, []); g.get(t).push(it); }
    const ord = t => { const i = TYPE_ORDER.indexOf(t); return i < 0 ? 50 : i; };
    for (const [t, list] of [...g.entries()].sort((a, c) => ord(a[0]) - ord(c[0]) || a[0].localeCompare(c[0]))) {
      list.sort((a, c) => (c.quality || 0) - (a.quality || 0) || String(a.name || '').localeCompare(String(c.name || '')));
      grid += `<div class="bh"><b>${e(t)}</b> ${list.length}</div>` + list.map(cell).join('');
    }
  } else {
    const byBag = {};
    for (const it of items) (byBag[it.bag ?? 0] = byBag[it.bag ?? 0] || []).push(it);
    for (const bag of (b.bags || [])) {
      const bySlot = new Map((byBag[bag.bag] || []).map(i => [i.slot, i]));
      const zero = bySlot.has(0);
      grid += `<div class="bh">${e(bag.name || (bag.bag === 0 ? 'Backpack' : 'Bag ' + bag.bag))} · ${bag.slots - (bag.free ?? 0)}/${bag.slots}</div>`;
      for (let s = zero ? 0 : 1; s < (zero ? bag.slots : bag.slots + 1); s++) {
        const it = bySlot.get(s);
        grid += it ? cell(it) : '<span class="ic e"><span class="lt"></span></span>';
      }
    }
  }
  grid += '</div>';
  const det = sel ? itemDetail({it: sel, nm: sel.name || ('#' + sel.id), compare: true})
                  : '<div class="detail"><span class="hint">tap an item for details</span></div>';
  return det + grid;
}

// ---------------------------------------------------------------- character tab
const SLOT_ORDER = [1,2,3,15,5,4,19,9,10,6,7,8,11,12,13,14,16,17,18,0];
const SLOT_ABBR = {1:'Hd',2:'Nk',3:'Sh',15:'Bk',5:'Ch',4:'Sr',19:'Tb',9:'Wr',10:'Hn',6:'Wa',7:'Lg',8:'Ft',11:'R1',12:'R2',13:'T1',14:'T2',16:'MH',17:'OH',18:'Rg',0:'Am'};
const REPCOL = ['','#c0392b','#d9541e','#e08a1e','#d6c43a','#3fae3f','#2fae7a','#3f9fd0','#9b59e0'];
function viewChar() {
  const ch = S.char || {};
  const who = ch.who || {}, pl = S.player || {};
  const name = who.name || pl.name || '—';
  const cls = who.cls || pl.class || '';
  const lvl = who.lvl || pl.level || '';
  const cc = clsCol(who.clsFile || cls) || '#f2c75c';
  const info = S.equippedInfo || {};
  const bits = [lvl && ('Lv ' + lvl), who.race, cls, who.faction].filter(x => x && String(x).trim());
  let h = `<div id="theader"><div class="who" style="color:${cc}">${e(who.title || name)}</div>` +
    `<div class="dim">${bits.map(e).join(' · ')}</div>` +
    `<div class="dim">${[pl.hpMax && 'HP ' + nf(pl.hpMax), pl.powerMax && 'Power ' + nf(pl.powerMax), info.ilvl && 'avg ilvl ' + Number(info.ilvl).toFixed(1),
        (who.elvl && who.elvl !== lvl) && 'effective ' + who.elvl].filter(Boolean).map(e).join(' · ')}</div>`;
  const xp = ch.xp;
  if (xp && xp.max) h += pbar(xp.cur / xp.max, '#7a4fd0', `XP ${nf(xp.cur)} / ${nf(xp.max)}` + (xp.rest ? ` · rested ${nf(xp.rest)}` : '') + (xp.resting ? ' (resting)' : ''));
  h += '</div>';

  // equipment: icon grid in paper-doll order, tap for the item
  const eq = S.equipped;
  let selEq = null;
  if (eq && eq.length) {
    const ord = s => { const i = SLOT_ORDER.indexOf(s.slot); return i < 0 ? 99 : i; };
    h += '<h2>Equipment</h2><div class="grid">';
    for (const r of [...eq].sort((a, b) => ord(a) - ord(b))) {
      const filled = !!(r.item || r.id);
      if (String(UI.eq) === String(r.slot)) selEq = r;
      let inner = '';
      if (filled && r.ilvl) inner += `<span class="tl">${r.ilvl}</span>`;
      if (filled && r.dur != null && r.dur < 100) inner += `<span class="db"><i style="width:${r.dur}%;background:${r.dur < 25 ? '#e06b5a' : r.dur < 60 ? '#f2c75c' : '#5ec85e'}"></i></span>`;
      h += `<span data-a="eq" data-v="${r.slot}" title="${e(r.name || '')}">` + (filled
        ? icn(r.icon, {q: r.quality, bc: r.alert === 2 ? '#e06b5a' : null, letter: (r.item || '').slice(0, 3), inner, cls: String(UI.eq) === String(r.slot) ? 'sel' : ''})
        : `<span class="ic e ${String(UI.eq) === String(r.slot) ? 'sel' : ''}"><span class="lt">${SLOT_ABBR[r.slot] ?? e((r.name || '').slice(0, 2))}</span></span>`) + '</span>';
    }
    h += '</div>';
    if (selEq) {
      const r = selEq;
      h += r.item ? itemDetail({it: Object.assign({}, r, {dur: r.dur != null && r.dur < 100 ? r.dur : null}), nm: r.item, label: r.name, compare: false})
                  : `<div class="detail"><div class="dim">${e(r.name || 'slot')} — empty</div></div>`;
    }
  } else h += '<div class="empty">no equipment data yet</div>';

  // statistics: compact cards
  const st = ch.st;
  if (st && st.length) {
    h += '<h2>Statistics</h2><div class="cards">';
    for (const sec of st) {
      h += `<div class="card"><h3>${e(sec.h || '')}</h3>`;
      for (const r of (sec.r || [])) h += `<div class="kv"><span>${e(String(r.l || word(r.k)).replace(/:$/, ''))}</span><b>${e(r.v)}</b></div>`;
      h += '</div>';
    }
    h += '</div>';
  }
  // reputation / skills / currency: collapsible, bars in a multi-column grid
  const sec = (id, title, count, body) => `<h2 class="tg ${UI.coll[id] ? 'c' : ''}" data-a="coll" data-v="${id}">${title} <span class="dim">${count}</span></h2>` + (UI.coll[id] ? '' : body);
  if (ch.rep) {
    let b = '<div class="cards">', n = 0;
    for (const r of ch.rep) {
      if (r.h || !r.bar) { if (r.h) b += `<div class="rph">${e(r.n)}</div>`; continue; }
      n++;
      b += `<div class="rp"><div class="nm"><span>${e(r.n)}</span><span class="dim">${e(r.bar.st || '')}</span></div>` +
           pbar(r.bar.max ? r.bar.cur / r.bar.max : 0, REPCOL[r.bar.col] || '#888', r.bar.p) + '</div>';
    }
    h += sec('rep', 'Reputation', n, b + '</div>');
  }
  if (ch.sk) {
    let b = '<div class="cards">', n = 0;
    for (const r of ch.sk) {
      if (r.h) { b += `<div class="rph">${e(r.n)}</div>`; continue; }
      if (r.rank == null && !r.bt) continue;
      n++;
      b += `<div class="rp"><div class="nm"><span>${e(r.n)}</span></div>` + pbar(r.max ? r.rank / r.max : 0, '#9a7a2a', r.bt || (r.rank + (r.max ? ' / ' + r.max : ''))) + '</div>';
    }
    h += sec('sk', 'Skills', n, b + '</div>');
  }
  if (ch.cur) {
    const list = Array.isArray(ch.cur) ? ch.cur : (ch.cur.l || ch.cur.list || []);
    if (list.length) {
      const b = '<div class="cards">' + list.filter(x => !x.h).map(x => `<div class="kv"><span>${e(x.n || x.name || '')}</span><b>${e(x.v ?? x.q ?? x.cnt ?? x.count ?? x.quantity ?? '')}</b></div>`).join('') + '</div>';
      h += sec('cur', 'Currency', list.length, b);
    }
  }
  if (ch.sets && ch.sets.length)
    h += '<h2>Equipment sets</h2><div class="chips">' + ch.sets.map(s => `<span class="chip2">${icn(s.icon, {cls: 'xs', letter: (s.n || '').slice(0, 1)})}<span class="${s.eq ? 'ok' : ''}">${e(s.n)}${s.lost ? ` <span class="bad">−${s.lost}</span>` : ''}</span></span>`).join('') + '</div>';
  if (!S.char) h += '<div class="empty">no character document yet — enable WowCompanionCharacter</div>';
  return h;
}

// ---------------------------------------------------------------- action bar tab
// the gamepad layers, in order, with their names: the pack's data.layers (set in applyPack)
let LAYERS = [], LAYER_NAME = {};
// one tappable gamepad-layer cell (shared by Actions and Macros): carries the bridge.tap contract
function cellHTML(k, j, b, s, gNow) {
  b = b || {}; s = s || {};
  let sweep = '', cdt = '';
  const cd = s.cd === 1;
  if (cd && s.st != null && s.du > 0 && gNow != null) {
    const left = s.st + s.du - gNow;
    if (left > 0) sweep = `<span class="sweep" style="height:${Math.min(100, left / s.du * 100).toFixed(0)}%"></span>`;
  }
  if (s.ch >= 0 && s.cnt >= 0) cdt = `<span class="n">${s.cnt}${s.ch > 1 ? '/' + s.ch : ''}</span>`;
  if (cd) {
    const left = (s.st != null && s.du > 0 && gNow != null) ? Math.max(0, s.st + s.du - gNow) : null;
    if (left != null && left > 0.5) cdt += `<span class="cd">${left >= 60 ? Math.ceil(left / 60) + 'm' : Math.ceil(left)}</span>`;
  }
  const empty = !b.k && !b.id && !b.n;
  const cls = ['cell']
    .concat(empty ? 'off' : [])
    .concat(s.u === 0 && !empty ? 'dis' : [])
    .concat(s.m ? 'mana' : [])
    .concat(s.r === 0 ? 'range' : [])
    .concat(s.eq ? 'eq' : [])
    .concat(b.c >= 0 ? 'tap' : []).join(' ');
  const label = b.n || b.fx || (b.k && b.k !== 'fixed' ? b.k : '') || '';
  const tapAttr = b.c >= 0 ? ` data-a="cell" data-row="${k}" data-p="${b.p ?? (j + 1)}" data-cell="${b.c}" data-id="${b.id || ''}" data-k="${e(b.k || '')}"` : '';
  return `<span${tapAttr} title="${e(b.n || b.fx || b.k || '')}">` + icn(b.i, {cls, letter: label.slice(0, 7), inner: sweep + cdt}) + '</span>';
}
function viewActions() {
  const ab = S.actionbar || {};
  const hud = ab.hud, hudS = ab.hudS, slots = ab.slots;
  if (!hud && !hudS && !slots) return '<div class="empty">no action bar data yet — enable the WowCompanion core add-on and /reload</div>';
  const gNow = gameNow();
  let h = '';
  const cs = hudS && hudS.cs;
  if (cs && cs.s != null && cs.e != null && gNow != null && gNow < cs.e + 0.5) {
    const p = Math.max(0, Math.min(1, (gNow - cs.s) / Math.max(0.01, cs.e - cs.s)));
    h += `<div id="castbar"><div class="fill" style="width:${(p*100).toFixed(0)}%"></div><div class="lbl">${e(cs.nm || '')}${cs.k === 'h' ? ' (channel)' : ''}</div></div>`;
  }
  const gd = hudS && hudS.gd;
  if (gd && gd.s != null && gd.d > 0 && gNow != null) {
    const p = Math.max(0, Math.min(1, 1 - (gd.s + gd.d - gNow) / gd.d));
    h += `<div id="gcdline"><div class="fill" style="width:${(p*100).toFixed(0)}%"></div></div>`;
  }
  const meta = [];
  if (hudS) { if (hudS.aa) meta.push('auto-attack'); if (hudS.bu === 0) meta.push('bars unusable'); if (hudS.sw) meta.push('swinging'); if (ab.combat) meta.push('in combat'); }
  if (hud && hud.ov) for (const k of LAYERS) if (hud.ov[k]) meta.push('overlay ' + hud.ov[k]);
  if (meta.length) h += `<div id="barmeta">${meta.map(e).join(' · ')}</div>`;

  // the keybound action bar (flat slots: icon, key, usable, range, cooldown) — display only
  if (slots && slots.length) {
    h += `<div class="layer"><h4>Action bar${ab.page ? ' · page ' + ab.page : ''} <span class="dim">(display only)</span></h4><div class="cells">`;
    for (const s of slots) {
      let sweep = '', cdt = '';
      if (s.cdDur > 0 && gNow != null) {
        const left = s.cdStart + s.cdDur - gNow;
        if (left > 0) { sweep = `<span class="sweep" style="height:${Math.min(100, left / s.cdDur * 100).toFixed(0)}%"></span>`;
          if (left > 0.5) cdt = `<span class="cd">${left >= 60 ? Math.ceil(left / 60) + 'm' : Math.ceil(left)}</span>`; }
      }
      if (s.charges > 1) cdt += `<span class="n">${s.charges}</span>`;
      const cls = ['cell'].concat(s.usable === false ? 'dis' : []).concat(s.range === 0 || s.range === false ? 'range' : []).join(' ');
      h += `<span title="${e(s.name || s.kind || '')}">` + icn(s.icon, {cls, letter: (s.name || s.kind || '').slice(0, 7),
        inner: (s.key ? `<span class="kb">${e(s.key)}</span>` : '') + sweep + cdt}) + '</span>';
    }
    h += '</div></div>';
  }

  const L = hud && hud.L, SL = hudS && hudS.L;
  for (const k of LAYERS) {
    const cells = L && L[k], states = SL && SL[k];
    if (!cells || !cells.length || !cells.some(c => c && (c.k || c.id || c.n))) continue;
    const head = LAYER_NAME[k] + ((hud.ov && hud.ov[k]) ? ' · ' + hud.ov[k] : '');
    h += `<div class="layer"><h4 title="${k}">${e(head)}</h4><div class="cells">`;
    for (let j = 0; j < cells.length; j++) h += cellHTML(k, j, cells[j], states && states[j], gNow);
    h += '</div></div>';
  }
  return h || '<div class="empty">no action bar layout yet</div>';
}

// ---------------------------------------------------------------- macros tab
// The add-ons send no macro NAME or BODY for the keybound bar (only kind=='macro' slots with icon/key/usable).
// The gamepad layer layout (hud) does carry the macro's name and a cell id, so those are tappable.
function viewMacros() {
  const ab = S.actionbar || {};
  const hud = ab.hud, hudS = ab.hudS, L = hud && hud.L, SL = hudS && hudS.L;
  const gNow = gameNow();
  let h = '', n = 0;
  if (L) for (const k of LAYERS) {
    const cells = L[k] || [];
    const idx = cells.map((c, j) => [c, j]).filter(([c]) => c && c.k === 'macro');
    if (!idx.length) continue;
    n += idx.length;
    h += `<div class="layer"><h4 title="${k}">${e(LAYER_NAME[k])}</h4><div class="cells">` +
      idx.map(([c, j]) => `<span class="mc">${cellHTML(k, j, c, SL && SL[k] && SL[k][j], gNow)}</span>`).join('') + '</div></div>';
  }
  const ms = (ab.slots || []).filter(s => s.kind === 'macro');
  if (ms.length) {
    n += ms.length;
    h += '<div class="layer"><h4>Action bar slots <span class="dim">(display only)</span></h4><div class="cells">' + ms.map(s =>
      `<span title="macro slot ${s.slot}">` + icn(s.icon, {cls: 'cell' + (s.usable === false ? ' dis' : ''), letter: 'M' + s.slot,
        inner: s.key ? `<span class="kb">${e(s.key)}</span>` : ''}) + '</span>').join('') + '</div></div>';
  }
  if (!n) h = '<div class="empty">no macros on the bars yet' + (ab.slots || L ? '' : ' — no action bar data (enable the core add-on and /reload)') + '</div>';
  return h;
}

// ---------------------------------------------------------------- info tab (auras)
const DISP = {Magic: '#3f9fd0', Curse: '#a050d0', Disease: '#a07a30', Poison: '#3fae3f'};
function auraRow(x, kind, i) {
  const key = kind + ':' + (x.sp || x.n || i);
  const left = x.left == null ? null : x.left - Math.round(S.aurasAge || 0) - (Date.now() - fetchedAt) / 1000;
  const open = UI.au[key];
  const bc = kind === 'd' ? (DISP[x.t] || '#a33a2a') : (x.me ? '#3f6f3a' : '#3a3022');
  return `<div class="au ${open ? 'open' : ''}" data-a="au" data-v="${e(key)}">` +
    icn(x.i, {cls: 'sm', bc, letter: (x.n || '').slice(0, 2), inner: x.s > 1 ? `<span class="n">${x.s}</span>` : ''}) +
    `<div class="tx"><div class="${kind === 'd' ? 'bad' : ''}">${e(x.n)}</div>` +
    (open ? (x.tip || []).map(t => `<div class="auhelp">${e(t)}</div>`).join('') : '') + '</div>' +
    `<span class="tm">${left == null ? '' : dur(left)}</span></div>`;
}
function viewAuras() {
  const bu = S.buffs || [], db = S.debuffs || [];
  let h = `<h2>Debuffs <span class="dim">${db.length}</span></h2>` + (db.length ? `<div class="auras">${db.map((x, i) => auraRow(x, 'd', i)).join('')}</div>` : '<div class="empty">none</div>');
  h += `<h2>Buffs <span class="dim">${bu.length}</span></h2>` + (bu.length ? `<div class="auras">${bu.map((x, i) => auraRow(x, 'b', i)).join('')}</div>` : '<div class="empty">none</div>');
  if (S.dungeon) h += `<h2>Dungeon</h2><div class="row"><span>${e(S.dungeon.dn || '')}</span><span class="dim">${(S.dungeon.k || []).map(kk => e(kk.n)).join(', ')}</span></div>`;
  return h;
}

// ---------------------------------------------------------------- quests tab (zones > quests > quest)
function qKey(q, i) { return String(q.id ?? q.title ?? i); }
let qWideFrom = 300;
const qWide = () => window.innerWidth >= qWideFrom;
function questDetail(q, zone) {
  const mapName = id => (S.questMaps && S.questMaps[id]) || '';
  const H = t => `<h2 style="margin-left:0">${t}</h2>`;
  let h = `<div class="qd"><div class="tt ${q.ready || q.done ? 'ok' : q.failed ? 'bad' : ''}">${e(q.title)}</div><div>` +
    (q.lv ? `<span class="tag">Lv ${q.lv}</span>` : '') + (q.ready || q.done ? '<span class="tag ok">ready to hand in</span>' : '') + (q.failed ? '<span class="tag bad">failed</span>' : '') +
    (q.watch ? '<span class="tag">tracked</span>' : '') + (q.trivial ? '<span class="tag">low level</span>' : '') +
    (q.grp ? '<span class="tag">group</span>' : '') + (q.dist != null ? `<span class="tag">${nf(q.dist)} yd away</span>` : '') + '</div>';
  const objs = q.objs && q.objs.length ? q.objs : (q.obj || []).map(t => ({t}));
  if (objs.length) {
    h += H('Objectives');
    for (const o of objs) {
      const multi = o.need > 1;
      h += `<div class="ob"><span class="${o.f ? 'ok' : ''}">${o.f ? '✓ ' : '• '}${e(o.t)}</span>` + (multi ? pbar((o.have || 0) / o.need, o.f ? '#3f8f3a' : '#9a7a2a', `${o.have || 0}/${o.need}`) : '') + '</div>';
    }
  }
  if (q.desc) h += H('Story') + `<div class="desc">${e(q.desc)}</div>`;
  const rw = q.rw || {};
  const items = (arr, lab) => arr && arr.length ? `<div class="dim" style="font-size:10px;margin-top:2px">${lab}</div><div class="chips" style="padding:1px 0">` + arr.map(r =>
    `<span class="chip2">${icn(r.ic, {cls: 'sm', q: r.q, letter: (r.n || '').slice(0, 2), inner: r.c > 1 ? `<span class="n">${r.c}</span>` : ''})}<span class="${r.u === false ? 'dim' : ''}" style="color:${r.u === false ? '' : (Q[r.q] || '')}">${e(r.n)}</span></span>`).join('') + '</div>' : '';
  const rwHtml = (rw.xp ? `<div>${nf(rw.xp)} experience</div>` : '') + (rw.m ? `<div>${money(rw.m)}</div>` : '') +
    items(rw.ch, 'Choose one') + items(rw.it, 'You will receive') +
    (rw.sp && rw.sp.length ? `<div class="chips" style="padding:1px 0">${rw.sp.map(s => `<span class="chip2">${icn(s.ic, {cls: 'sm', letter: (s.n || '').slice(0, 2)})}<span>${e(s.n)}</span></span>`).join('')}</div>` : '');
  if (rwHtml) h += H('Rewards') + rwHtml;
  const ti = (q.turnin || []).filter(t => t && t.n);
  if (ti.length) h += H('Turn in') + ti.map(t => `<div>${e(t.n)} <span class="dim">${[mapName(t.m), t.x != null && `${(t.x * 100).toFixed(0)}, ${(t.y * 100).toFixed(0)}`].filter(Boolean).map(e).join(' · ')}</span></div>`).join('');
  return h + '</div>';
}
function viewQuests(p) {
  qWideFrom = p.wideFrom || 300;
  const qs = S.quests || [];
  if (!qs.length) return '<div class="empty">no quests — enable WowCompanionQuests and /reload</div>';
  const plvl = (S.player && S.player.level) || 0;
  const diff = lv => { const d = lv - plvl; return !plvl || !lv ? '#e8dcc0' : d <= -6 ? '#9d9d9d' : d <= -3 ? '#5ec85e' : d <= 2 ? '#f2d24a' : d <= 4 ? '#ff9a3a' : '#e06b5a'; };
  const groups = new Map();
  qs.forEach((q, i) => { const z = q.zone || 'Other'; if (!groups.has(z)) groups.set(z, []); groups.get(z).push([q, i]); });
  if (UI.q.zone != null && !groups.has(UI.q.zone)) UI.q = {zone: null, id: null};
  let cur = null;
  if (UI.q.id != null && UI.q.zone != null) cur = groups.get(UI.q.zone).find(([q, i]) => qKey(q, i) === UI.q.id);
  if (UI.q.id != null && !cur) UI.q.id = null;
  const here = S.player && S.player.zone;
  const zs = [...groups.entries()].sort((a, b) => (b[0] === here) - (a[0] === here) || b[1].length - a[1].length);
  const head = `<div class="bar"><span class="t">Quests ${qs.length}/${S.questMax || p.maxQuests || 25}</span>${S.questFocus ? `<span class="dim">focus: ${e(typeof S.questFocus === 'object' ? (S.questFocus.title || S.questFocus.q || '') : S.questFocus)}</span>` : ''}</div>`;
  const qrow = (q, i, z, selected) => {
    const st = q.failed ? '<span class="bad">failed</span>' : (q.ready || q.done) ? '<span class="ok">ready</span>' : '';
    const o = (q.obj || [])[0];
    return `<button class="li ${selected ? 'sel' : ''}" data-a="qopen" data-v="${e(qKey(q, i))}" data-z="${e(z)}"><span class="m"><div><span style="color:${diff(q.lv)}">${q.lv || ''}</span> <b class="${q.ready || q.done ? 'ok' : q.failed ? 'bad' : ''}">${e(q.title)}</b></div>` +
      (o ? `<div class="dim" style="font-size:10px">${e(String(o).split('\n')[0])}</div>` : '') + '</span>' +
      `<span class="r">${st}${q.dist != null ? `<div>${nf(q.dist)}y</div>` : ''}</span><span class="go">›</span></button>`;
  };
  let h;
  if (qWide()) {
    // three stacked columns: zones | quests in the zone | the quest. The columns to the left of the
    // one in use shrink to a strip showing the first few characters; tap a strip to go back to it.
    const zone = UI.q.zone, stage = cur ? 2 : zone != null ? 1 : 0;
    const strip = (cls, items, act) => `<div class="qc strip ${cls}">${items}</div>`;
    let c0 = '', c1 = '', c2 = '';
    if (stage === 0) {
      c0 = head;
      for (const [z, list] of zs) {
        const ready = list.filter(([q]) => q.ready || q.done).length;
        c0 += `<button class="li" data-a="qzone" data-v="${e(z)}"><span class="m"><div>${e(z)}${z === here ? ' <span class="tag">here</span>' : ''}</div></span>` +
          `<span class="r">${ready ? `<span class="ok">${ready} ready</span> · ` : ''}${list.length}</span><span class="go">›</span></button>`;
      }
    } else {
      c0 = `<button class="sb back" data-a="qroot" title="all zones">‹</button>` + zs.map(([z]) => `<button class="sb ${z === zone ? 'on' : ''}" data-a="qzone" data-v="${e(z)}" title="${e(z)}">${e(z.slice(0, 3))}</button>`).join('');
      const list = groups.get(zone);
      if (stage === 1) {
        c1 = `<div class="zh">${e(zone)} <span class="dim">${list.length}</span></div>` + list.map(([q, i]) => qrow(q, i, zone, false)).join('');
      } else {
        c1 = `<button class="sb back" data-a="qzone" data-v="${e(zone)}" title="quests in ${e(zone)}">‹</button>` + list.map(([q, i]) =>
          `<button class="sb ${q === cur[0] ? 'on' : ''}" data-a="qopen" data-v="${e(qKey(q, i))}" data-z="${e(zone)}" title="${e(q.title)}"><span style="color:${diff(q.lv)}">${q.lv || ''}</span> ${e(q.title.slice(0, 3))}</button>`).join('');
        c2 = questDetail(cur[0]);
      }
    }
    h = `<div class="qsplit"><div class="qc c0 ${stage ? 'strip' : 'open'}">${c0}</div>` +
      (stage >= 1 ? `<div class="qc c1 ${stage === 2 ? 'strip' : 'open'}">${c1}</div>` : '') +
      (stage === 2 ? `<div class="qc c2 open">${c2}</div>` : '') + '</div>';
  } else if (UI.q.zone == null) {
    h = head;
    for (const [z, list] of zs) {
      const ready = list.filter(([q]) => q.ready || q.done).length;
      h += `<button class="li" data-a="qzone" data-v="${e(z)}"><span class="m"><div>${e(z)}${z === here ? ' <span class="tag">here</span>' : ''}</div></span>` +
        `<span class="r">${ready ? `<span class="ok">${ready} ready</span> · ` : ''}${list.length}</span><span class="go">›</span></button>`;
    }
  } else {
    const crumb = `<div class="crumb"><button data-a="qback">‹ Back</button><span class="bc"><button data-a="qroot">Quests</button> › ` +
      (cur ? `<button data-a="qzone" data-v="${e(UI.q.zone)}">${e(UI.q.zone)}</button> › <span>${e(cur[0].title)}</span>` : `<span>${e(UI.q.zone)}</span>`) + '</span></div>';
    h = crumb + (cur ? questDetail(cur[0]) : groups.get(UI.q.zone).map(([q, i]) => qrow(q, i, UI.q.zone, false)).join(''));
  }
  return h;
}

// ---------------------------------------------------------------- party tab
const ROLE = {TANK: ['T', '#5aa0ff'], HEALER: ['H', '#5ec85e'], DAMAGER: ['D', '#e06b5a']};
function viewParty(p) {
  const pa = S.party || [], pinfo = S.partyInfo || {};
  const grp = (S.social && S.social.group) || null;
  const inGroup = pinfo.grp === true || pa.length > 1 || (grp && grp.kind && grp.kind !== 'none');
  if (!inGroup) {
    return '<div class="na"><b>Not in a group</b>Party and raid members show up here when you join one.' +
      (S.party ? '' : '<br>(no party document yet — enable the add-ons and /reload)') + '</div>';
  }
  const extra = new Map(((grp && grp.list) || []).map(m => [m.n.split('-')[0], m]));
  const lead = grp && grp.lead;
  let h = `<div class="bar"><span class="t">${grp && grp.kind === 'raid' ? 'Raid' : 'Party'} ${grp && grp.n ? grp.n : pa.length}</span>` +
    (lead ? `<span class="dim">leader ${e(lead)}</span>` : '') + '</div>';
  for (const m of pa) {
    const x = extra.get(String(m.n).split('-')[0]) || {};
    const col = clsCol(m.c) || '#e8dcc0';
    const r = ROLE[m.role];
    const rc = x.rc === 'ready' ? '<span class="ok">ready</span>' : x.rc === 'notready' ? '<span class="bad">not ready</span>' : x.rc === 'waiting' ? '<span class="dim">…</span>' : '';
    h += `<div class="pm ${m.dead ? 'dead' : ''} ${m.off ? 'offl' : ''}">` +
      (r ? `<span class="role" style="background:${r[1]}">${r[0]}</span>` : '<span class="role" style="background:#2c2418"></span>') +
      `<div class="nm"><div style="color:${col}">${x.rank === 2 || lead === m.n ? '<span class="gold">★</span> ' : ''}${e(m.n)}${m.u === 'player' ? ' <span class="dim">(you)</span>' : ''}</div>` +
      `<div class="s">${[word(m.c), x.race, x.zone, x.guild && '<' + x.guild + '>'].filter(Boolean).map(e).join(' · ')}</div></div>` +
      (m.dead ? '<span class="bad">dead</span>' : '') + (m.off ? '<span class="dim">offline</span>' : '') + rc +
      (m.pt ? `<span class="pt" style="color:${PTC[m.pt] || '#bdb193'};border-color:${PTC[m.pt] || '#3a3022'}">${e(word(m.pt))}</span>` : '') +
      `<span class="lv">${m.lv || ''}</span></div>`;
  }
  if (p.note) h += `<div class="note">${e(p.note)}</div>`;
  // group buffs: auras on you that someone else cast
  const gb = (S.buffs || []).filter(b => b.me === false);
  if (gb.length) h += `<h2>Buffs on you from others <span class="dim">${gb.length}</span></h2><div class="auras">${gb.map((x, i) => auraRow(x, 'b', i)).join('')}</div>`;
  return h;
}

// ---------------------------------------------------------------- social tab
function ago(h) { return h == null ? '' : h < 1 ? '<1h' : h < 48 ? Math.round(h) + 'h' : h < 24 * 60 ? Math.round(h / 24) + 'd' : Math.round(h / 24 / 30) + 'mo'; }
function socRow(name, o) {
  const dotc = !o.on ? '' : o.dnd || o.st === 2 ? 'dnd' : o.afk || o.st === 1 ? 'afk' : 'on';
  const col = clsCol(o.cls) || (o.on ? '#e8dcc0' : '#7a7160');
  const stt = o.dnd || o.st === 2 ? 'busy' : o.afk || o.st === 1 ? 'away' : '';
  return `<div class="pm ${o.on ? '' : 'offl'}"><span class="dot ${dotc}"></span>` +
    `<div class="nm"><div style="color:${col}">${e(name)}${o.sub ? ` <span class="dim">${e(o.sub)}</span>` : ''}${o.fav ? ' <span class="gold">★</span>' : ''}${stt ? ` <span class="dim">(${stt})</span>` : ''}${o.mob ? ' <span class="dim">(mobile)</span>' : ''}</div>` +
    `<div class="s">${[o.where, o.rank, o.note && '“' + o.note + '”', !o.on && o.ago != null && 'seen ' + ago(o.ago) + ' ago'].filter(Boolean).map(e).join(' · ')}</div></div>` +
    `<span class="lv">${o.lvl || ''}</span></div>`;
}
function socList(key, rows) {
  // online rows first (already so from the add-on, but merged lists are sorted again), offline behind a toggle
  const on = rows.filter(r => r[1].on), off = rows.filter(r => !r[1].on);
  let h = on.slice(0, 200).map(r => socRow(r[0], r[1])).join('') || '<div class="empty">nobody online</div>';
  if (on.length > 200) h += `<div class="note">+${on.length - 200} more online</div>`;
  if (off.length) {
    h += `<div class="more"><button data-a="socoff" data-v="${key}">${UI.soc.off[key] ? 'hide' : 'show'} offline (${off.length})</button></div>`;
    if (UI.soc.off[key]) h += off.slice(0, 150).map(r => socRow(r[0], r[1])).join('') + (off.length > 150 ? `<div class="note">+${off.length - 150} more</div>` : '');
  }
  return h;
}
// the Friends | Guild choice is the pack's segmented row above this view
function viewSocial(p) {
  const so = S.social;
  const sub = UIS[p.subUi || 'socsub'];
  if (!so || !Object.keys(so).length) return '<div class="na"><b>No social data yet</b>Enable WowCompanionSocial and /reload.</div>';
  let h = '';
  if (sub === 'friends') {
    const f = so.friends;
    if (!f) h += '<div class="na"><b>No friends list received yet</b>Enable WowCompanionSocial and /reload.</div>';
    else if (f.failed) h += '<div class="empty">the add-on could not read the friends list</div>';
    else {
      const rows = [];
      for (const b of (f.bn || [])) rows.push([b.char || b.tag, {on: b.on, cls: b.cls, lvl: b.lvl, afk: b.afk, dnd: b.dnd, fav: b.fav,
        sub: b.char && b.tag && b.char !== b.tag ? b.tag : '', where: b.area || (b.on && b.game && b.game !== 'WoW' ? b.game : ''), note: b.note,
        ago: b.last ? Math.max(0, (Date.now() / 1000 - b.last) / 3600) : null}]);
      for (const c of (f.list || [])) rows.push([c.n, {on: c.on, cls: c.cls, lvl: c.lvl, afk: c.afk, dnd: c.dnd, where: c.area, note: c.note}]);
      h += `<div class="bar"><span class="t">Friends</span><span class="dim">${(f.on || 0) + (f.bnOn || 0)} online / ${(f.n || 0) + (f.bnN || 0)}</span>${f.req ? `<span class="gold">${f.req} request${f.req > 1 ? 's' : ''}</span>` : ''}</div>`;
      h += rows.length ? socList('f', rows) : '<div class="empty">no friends</div>';
    }
  } else {
    const g = so.guild;
    if (!g) h += '<div class="na"><b>No guild data received yet</b>Enable WowCompanionSocial and /reload.</div>';
    else if (g.failed) h += '<div class="empty">the add-on could not read the guild roster</div>';
    else if (g.inGuild === false) h += '<div class="na"><b>Not in a guild</b></div>';
    else {
      h += `<div class="bar"><span class="t">${e(g.name || 'Guild')}</span><span class="dim">${e(g.rank || '')}</span><span class="dim" style="margin-left:auto">${g.on ?? '?'} online / ${g.n ?? '?'}</span></div>`;
      if (g.motd) h += `<div class="mot">${e(g.motd)}</div>`;
      if (g.hidden) h += '<div class="empty">The game is hiding the roster right now (secret values) — try again out of combat.</div>';
      else h += socList('g', (g.list || []).map(m => [m.n, {on: m.on, cls: m.cls, lvl: m.lvl, st: m.st, mob: m.mob, where: m.zone, rank: m.rank, note: m.note, ago: m.ago}]))
        + (g.cut ? `<div class="note">${g.cut} more members not sent</div>` : '');
    }
  }
  return h;
}

// ---------------------------------------------------------------- chat tab
// the sub-tabs, and which `ch` value the Chat add-on writes goes under which, are the view's params in the
// pack (subs, groups, otherGroup for anything unknown, unavailable for a sub-tab with nothing to show)
let chP = {subs: [], groups: {}, otherGroup: 'sys', unavailable: {}};
const CHCOL = {say: '#e8e8e8', yell: '#ff5a4a', party: '#8fb4ff', raid: '#ff9a3a', guild: '#5ee05e', officer: '#4ac84a',
               whisper: '#ff7fe0', channel: '#e0b890', npc: '#f2d870', emote: '#ff9ac8', system: '#f2d24a', error: '#e06b5a',
               info: '#f2d24a', loot: '#8fcf7a', money: '#f2c75c', currency: '#f2c75c', skill: '#7fd0e0', xp: '#b48aff', honor: '#ff9a3a', rep: '#7fd0e0'};
const CHSHORT = {General: 'Gen', Trade: 'Trd', LocalDefense: 'LD', Services: 'Svc', LookingForGroup: 'LFG', WorldDefense: 'WD'};
const chGroup = l => (chP.groups || {})[l.ch] || chP.otherGroup || 'sys';
function chLine(l) {
  const col = CHCOL[l.ch] || '#c9bfa6';
  let tag = '';
  if (l.ch === 'channel') { const nm = String(l.chan || '').replace(/^\d+\.\s*/, '').split(/\s+-\s+/)[0].trim();
    tag = `<span class="tg" style="color:${col}">[${l.idx ?? ''}${nm ? (l.idx != null ? '.' : '') + e(CHSHORT[nm] || nm.slice(0, 4)) : ''}]</span> `; }
  else if (l.ch === 'raid') tag = `<span class="tg" style="color:${col}">[R]</span> `;
  else if (l.ch === 'party') tag = `<span class="tg" style="color:${col}">[P]</span> `;
  else if (l.ch === 'guild') tag = `<span class="tg" style="color:${col}">[G]</span> `;
  else if (l.ch === 'officer') tag = `<span class="tg" style="color:${col}">[O]</span> `;
  else if (l.ch === 'yell') tag = `<span class="tg" style="color:${col}">[Y]</span> `;
  const who = l.who ? String(l.who) : '';
  const wc = clsCol(l.cls) || clsCol(classOf(who)) || '';
  const wn = who ? `<b style="color:${wc || col}">${e(who)}</b>` : '';
  let body;
  if (l.style === 'plain' || !who) body = `<span style="color:${col}">${who && l.style !== 'plain' ? '' : ''}${e(l.text)}</span>`;
  else if (l.style === 'emote' || l.ch === 'emote') body = `${wn} <span style="color:${col}">${e(l.text)}</span>`;
  else if (l.ch === 'whisper') body = (l.dir === 'out' ? `<span style="color:${col}">To</span> ${wn}` : `${wn} <span style="color:${col}">whispers</span>`) + `<span style="color:${col}">: ${e(l.text)}</span>`;
  else body = `${wn}<span style="color:${col}">: ${e(l.text)}</span>`;
  return `<div class="cl"><span class="ts">${e(l.hm || '')}</span> ${tag}${body}</div>`;
}
function renderChat(el, p) {
  chP = p;
  if (!el._init) {
    el._init = true;
    el.innerHTML = '<div class="subs" id="chsub"></div><div id="chlog"></div><button id="chjump" data-a="chjump" hidden>↓ latest</button>';
    $('#chlog').addEventListener('scroll', () => {
      const lg = $('#chlog');
      const near = lg.scrollHeight - lg.scrollTop - lg.clientHeight < 24;
      if (near !== UI.chat.stick) { UI.chat.stick = near; if (near) $('#chjump').hidden = true; }
    }, {passive: true});
  }
  const lines = S.chat || [];
  const sub = UIS[p.ui || 'chsub'], ui = e(p.ui || 'chsub');
  const cnt = {};
  for (const l of lines) if (l.i > UI.chat.seen && !UI.chat.stick) { const g = chGroup(l); cnt[g] = (cnt[g] || 0) + 1; cnt.all = (cnt.all || 0) + 1; }
  setHTML($('#chsub'), (p.subs || []).map(({v: k, label: n}) => `<button class="${sub === k ? 'on' : ''}" data-a="${ui}" data-v="${e(k)}">${e(n)}${cnt[k] ? `<i>${cnt[k]}</i>` : ''}</button>`).join(''));
  const log = $('#chlog');
  let h;
  const na = (p.unavailable || {})[sub];
  if (na) {
    h = `<div class="na"><b>${e(na.title)}</b>${e(na.text)}</div>`;
  } else {
    const vis = sub === 'all' ? lines : lines.filter(l => chGroup(l) === sub);
    h = vis.length ? vis.map(chLine).join('') : '<div class="empty">no ' + (sub === 'all' ? '' : ((p.subs || []).find(x => x.v === sub) || {label: sub}).label.toLowerCase() + ' ') + 'messages yet</div>';
  }
  const changed = setHTML(log, h);
  const jump = $('#chjump');
  const maxI = lines.length ? Math.max(...lines.map(l => l.i || 0)) : 0;
  if (UI.chat.stick) { UI.chat.seen = maxI; jump.hidden = true; if (changed || log._first !== sub) log.scrollTop = log.scrollHeight; }
  else { const n = cnt[sub] || 0; jump.hidden = false; jump.textContent = n ? `↓ ${n} new` : '↓ latest'; }
  log._first = sub;
}

// ---------------------------------------------------------------- the views this page can draw (SCHEMA.md, renderer-specific)
const VIEWS = {'wow.bags': viewBags, 'wow.character': viewChar, 'wow.actions': viewActions, 'wow.quests': viewQuests,
               'wow.auras': viewAuras, 'wow.party': viewParty, 'wow.social': viewSocial, 'wow.macros': viewMacros};

pollState(); pollHealth();
setInterval(pollState, 1000);
setInterval(pollHealth, 10000);
