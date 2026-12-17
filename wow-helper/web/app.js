/* WoW companion — bottom-screen web pane. Talks to wow_helper.py:
   /state.json (merged snapshot, 1 s poll), /health (10 s poll).
   Taps go through the app's input bridge: window.bridge.tap(JSON string) — the page never
   clicks the game itself (spec 4.2). Without a bridge, taps are inert. */
'use strict';

const $ = s => document.querySelector(s);
const e = s => String(s ?? '').replace(/[&<>"]/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]));
const C = {DRUID:'#ff7c0a',PRIEST:'#ffffff',WARRIOR:'#c69b6d',MAGE:'#3fc7eb',ROGUE:'#fff468',
           HUNTER:'#aad372',PALADIN:'#f48cba',SHAMAN:'#0070dd',WARLOCK:'#8788ee',DEATHKNIGHT:'#c41f3b'};
const Q = ['#9d9d9d','#ffffff','#1eff00','#0070dd','#a335ee','#ff8000'];   // item quality colours
const dur = s => s == null ? '' : s < 0 ? '0s' : s >= 3600 ? Math.round(s/3600)+'h' : s >= 60 ? Math.round(s/60)+'m' : s+'s';

let S = null, H = null, tab = 'map', fetchErr = null, fetchedAt = 0;
window.__wcState = () => S;   // test hook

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
  } catch (x) { fetchErr = x; }
  renderTop(); renderTab();
}
async function pollHealth() {
  try { H = await (await fetch('health', {cache:'no-store'})).json(); } catch (x) { H = null; }
  renderTop();
}
pollState(); pollHealth();
setInterval(pollState, 1000);
setInterval(pollHealth, 10000);

// ---------------------------------------------------------------- tabs
document.querySelectorAll('#tabs button').forEach(b => b.onclick = () => {
  tab = b.dataset.t;
  document.querySelectorAll('#tabs button').forEach(x => x.classList.toggle('on', x === b));
  for (const id of ['map','bags','char','bar','quests','info','chat'])
    document.getElementById('t-' + id).hidden = id !== tab;
  renderTab();
});
function renderTab() {
  if (!S) return;
  ({map: renderMap, bags: renderBags, char: renderChar, bar: renderBar,
    quests: renderQuests, info: renderInfo, chat: renderChat}[tab])();
}

// ---------------------------------------------------------------- top bar
function renderTop() {
  const z = $('#zone'), chip = $('#chip'), off = $('#off'), badges = $('#badges');
  if (fetchErr) { z.textContent = 'helper not reachable'; chip.textContent = ''; off.hidden = false;
    off.textContent = 'The helper is not reachable from here. Check it is running on the stream host (port 8744) and the address in the pane gear.'; return; }
  const m = S.map || {};
  const live = S.gameLive, out = S.loggedOut;
  const stale = out || (!live && ((S.ages && (S.ages.beat == null || S.ages.beat > 30) && (S.ages.auras == null || S.ages.auras > 120))));
  document.body.style.opacity = stale ? 0.55 : 1;
  z.textContent = out ? 'Not in game' : (e(m.zone || '—') + (m.subzone ? ' · ' + e(m.subzone) : '') +
      (m.x != null ? `  ${(m.x*100).toFixed(1)}, ${(m.y*100).toFixed(1)}` : ''));
  const bs = [];
  if (m.indoors) bs.push('indoors');
  if (m.inst) bs.push('instance');
  if (m.onTaxi) bs.push('in flight');
  if (S.dungeon && S.dungeon.dn) bs.push('⚔ ' + e(S.dungeon.dn));
  badges.innerHTML = bs.map(b => `<span class="dim">· ${b}</span>`).join('');
  chip.innerHTML = out ? '<span class="bad">logged out</span>'
    : S.gameLive ? '<span class="ok">live</span>' : '<span class="dim">waiting for data…</span>';
  off.hidden = !out;
  off.textContent = out ? 'WoW is not running or logged out — the last data is kept dimmed below.' : '';
}

// ---------------------------------------------------------------- map tab
const LAYERS = ['n','lt','rt','lr','fr','ho','sc'];
function renderMap() {
  const cv = $('#map'), wrap = $('#mapwrap');
  const availW = wrap.clientWidth || 600;
  const availH = Math.max(160, window.innerHeight - 130);
  let w = Math.min(availW - 8, availH * 1.5);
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

// ---------------------------------------------------------------- bags tab
function renderBags() {
  const el = $('#t-bags'), b = S.bags;
  if (!b) { el.innerHTML = '<div class="row dim">no bag data yet — enable the WowCompanion core add-on (T1/P0)</div>'; return; }
  const money = (S.player && S.player.money) || 0;
  const g = Math.floor(money / 10000), s = Math.floor((money % 10000) / 100), cop = money % 100;
  let html = `<h2>Bags ${b.total - b.free}/${b.total}</h2><div id="money">`;
  if (g + s + cop > 0) html += `${g} <span style="color:#c9c2b6">g</span> ${s} <span style="color:#c0c0c0">s</span> ${cop} <span style="color:#b87333">c</span>`;
  html += '</div>';
  const items = b.items || [];
  const byBag = {};
  for (const it of items) (byBag[it.bag ?? 0] = byBag[it.bag ?? 0] || []).push(it);
  for (const bag of (b.bags || [])) {
    const its = (byBag[bag.bag] || []).sort((x, y) => (x.slot ?? 0) - (y.slot ?? 0));
    html += `<div class="baghead">${e(bag.name || ('Bag ' + bag.bag))} · ${bag.slots - (bag.free ?? 0)}/${bag.slots}</div><div class="g">`;
    for (const it of its) {
      const marks = (it.quest ? '<b class="q">!</b>' : '') + (it.locked ? '<b class="l">⚿</b>' : '') + (it.bound ? '<b class="l">∞</b>' : '');
      html += `<div class="it" style="border-color:${Q[it.quality] || '#3a3022'}" title="${e(it.name || '#' + it.id)}${it.ilvl ? ' · ilvl ' + it.ilvl : ''}${it.itype ? ' · ' + e(it.itype) + (it.isub ? ' / ' + e(it.isub) : '') : ''}">` +
              marks + e((it.name || '#' + it.id).slice(0, 13)) + (it.count > 1 ? `<i>${it.count}</i>` : '') + '</div>';
    }
    html += '</div>';
  }
  el.innerHTML = html;
}

// ---------------------------------------------------------------- character tab
function renderChar() {
  const el = $('#t-char');
  const who = (S.char && S.char.who) || {};
  const pl = S.player || {};
  const name = who.name || pl.name || '—';
  const cls = who.cls || pl.class || '';
  const lvl = who.lvl || pl.level || '';
  const clsColor = C[(who.clsFile || cls || '').toUpperCase()] || '#f2c75c';
  let html = `<div id="theader"><div class="who" style="color:${clsColor}">${e(who.title || name)}</div>` +
    `<div class="dim">${[lvl && (lvl + ' ' + (who.spec || '')), cls, who.race, who.faction].filter(x => x && String(x).trim()).map(e).join(' · ')}</div>` +
    `<div class="dim">${pl.hpMax ? 'HP ' + pl.hpMax : ''}${pl.powerMax ? ' · Power ' + pl.powerMax : ''}${(who.elvl && who.elvl !== lvl) ? ' · effective ' + who.elvl : ''}</div></div>`;

  const eq = S.equipped;
  if (eq && eq.length) {
    html += '<h2>Equipment</h2><div id="doll">';
    for (const row of eq) {
      const q = Q[row.quality] || '';
      const item = row.item || '';   // row.name is the SLOT name, row.item the item worn
      const cls2 = row.alert === 2 ? 'bad' : row.alert === 1 ? 'q' : '';
      const extra = [row.ilvl && ('i' + row.ilvl), row.dur != null && (row.dur + '%'), row.use && '✦'].filter(Boolean).join(' ');
      html += `<div class="slot"><span class="sn">${e(row.name || ('slot ' + row.slot))}</span>` +
              `<span class="item ${cls2}" style="${q ? 'color:' + q : 'color:#4a4438'}">${e(item || '—')}</span>` +
              `<span class="dim">${e(extra)}</span></div>`;
    }
    html += '</div>';
  } else html += '<div class="row dim">no equipment data yet</div>';

  const st = S.char && S.char.st;
  if (st && st.length) {
    html += '<h2>Statistics</h2><div class="statsec">';
    for (const sec of st) {
      html += `<h3>${e(sec.h || '')}</h3>`;
      for (const r of (sec.r || [])) html += `<div class="row"><span>${e(r.k)}</span><span>${e(r.v)}</span></div>`;
    }
    html += '</div>';
  }
  const rep = S.char && S.char.rep, sk = S.char && S.char.sk, cur = S.char && S.char.cur;
  for (const [title, part] of [['Reputation', rep], ['Skills', sk], ['Currency', cur]]) {
    if (!part) continue;
    html += `<h2>${title}</h2>`;
    const list = Array.isArray(part) ? part : (part.l || part.list || []);
    for (const x of list) {
      const n = x.n || x.name || x.k, v = x.v != null ? x.v : (x.max != null ? `${x.v ?? 0}/${x.max}` : x.level);
      html += `<div class="row"><span>${e(n ?? '')}</span><span class="dim">${e(v ?? '')}</span></div>`;
    }
  }
  if (!S.char) html += '<div class="row dim">no character document yet — enable WowCompanionCharacter</div>';
  el.innerHTML = html;
}

// ---------------------------------------------------------------- action bar tab
function renderBar() {
  const el = $('#t-bar');
  const ab = S.actionbar || {};
  const hud = ab.hud, hudS = ab.hudS;
  if (!hud && !hudS) { el.innerHTML = '<div class="row dim">no action bar data yet — enable the WowCompanion core add-on</div>'; return; }
  const gNow = hudS && hudS.g != null ? hudS.g + (S.barAge || 0) + (Date.now() - fetchedAt) / 1000 : null;
  let html = '';

  // cast bar
  const cs = hudS && hudS.cs;
  if (cs && cs.s != null && cs.e != null && gNow != null) {
    const p = Math.max(0, Math.min(1, (gNow - cs.s) / Math.max(0.01, cs.e - cs.s)));
    html += `<div id="castbar"><div class="fill" style="width:${(p*100).toFixed(0)}%"></div>` +
            `<div class="lbl">${e(cs.nm || '')}${cs.k === 'h' ? ' (channel)' : ''}</div></div>`;
  } else html += '<div id="castbar" hidden></div>';
  // gcd strip
  const gd = hudS && hudS.gd;
  if (gd && gd.s != null && gd.d > 0 && gNow != null) {
    const p = Math.max(0, Math.min(1, 1 - (gd.s + gd.d - gNow) / gd.d));
    html += `<div id="gcdline"><div class="fill" style="width:${(p*100).toFixed(0)}%"></div></div>`;
  }
  const meta = [];
  if (hudS) {
    if (hudS.aa) meta.push('auto-attack');
    if (hudS.bu === 0) meta.push('bars unusable');
    if (hudS.sw) meta.push('swinging');
  }
  if (hud && hud.ov) for (const k of LAYERS) if (hud.ov[k]) meta.push('overlay ' + hud.ov[k]);
  html += `<div id="barmeta">${meta.map(m => e(m)).join(' · ')}</div>`;

  const L = hud && hud.L, SL = hudS && hudS.L;
  for (let li = 0; li < LAYERS.length; li++) {
    const k = LAYERS[li];
    const cells = L && L[k], states = SL && SL[k];
    if (!cells || !cells.length) continue;
    const head = (hud.ov && hud.ov[k]) ? `${k} · ${hud.ov[k]}` : k;
    html += `<div class="layer"><h4>${e(head)}</h4><div class="cells">`;
    for (let j = 0; j < cells.length; j++) {
      const b = cells[j] || {}, s = (states && states[j]) || {};
      let sweep = '', cdtxt = '';
      const cd = s.cd === 1;
      if (cd && s.st != null && s.du > 0 && gNow != null) {
        const left = s.st + s.du - gNow;
        if (left > 0) sweep = `<div class="sweep" style="height:${Math.min(100, left / s.du * 100).toFixed(0)}%"></div>`;
      }
      if (s.ch >= 0 && s.cnt >= 0) cdtxt = `<span class="cdtxt">${s.cnt}${s.ch > 1 ? '/' + s.ch : ''}</span>`;
      else if (cd) {
        const left = (s.st != null && s.du > 0 && gNow != null) ? Math.max(0, s.st + s.du - gNow) : null;
        cdtxt = `<span class="cdtxt">${left != null && left > 0.5 ? Math.ceil(left) : ''}</span>`;
      }
      const cls = ['cell']
        .concat(s.u === 0 ? 'dis' : [])
        .concat(s.m ? 'mana' : [])
        .concat(s.r === 0 ? 'range' : [])
        .concat(s.eq ? 'eq' : [])
        .concat(b.c >= 0 ? 'tap' : []).join(' ');
      const label = b.n || (b.k ? b.k : '·');
      html += `<div class="${cls}" data-row="${k}" data-p="${b.p ?? (j+1)}" data-cell="${b.c}" data-id="${b.id || ''}" data-k="${e(b.k || '')}">` +
              `<div class="nm">${e(label)}</div>${cdtxt}${sweep}<span class="kd">${e(b.k || '')}</span></div>`;
    }
    html += '</div></div>';
  }
  el.innerHTML = html;
  // taps through the bridge (spec 4.2): the page itself never clicks the game
  el.querySelectorAll('.cell.tap').forEach(cell => cell.onclick = () => {
    bridgeTap({t: 'castCell', row: cell.dataset.row, p: +cell.dataset.p,
               cell: +cell.dataset.cell, id: +cell.dataset.id, k: cell.dataset.k});
  });
}

// ---------------------------------------------------------------- quests tab
function renderQuests() {
  const el = $('#t-quests');
  const qs = S.quests || [];
  el.innerHTML = qs.length ? qs.map(q =>
    `<div class="q"><b class="${q.ready || q.done ? 'ok' : q.failed ? 'bad' : ''}">${e(q.title)}</b>` +
    ` <span class="dim">${q.lv || ''}${q.zone ? ' · ' + e(q.zone) : ''}</span>` +
    (q.ready ? ' <span class="ok">ready</span>' : q.done ? ' <span class="ok">complete</span>' : '') +
    (q.obj || []).map(o => `<div class="o">${e(o)}</div>`).join('') + '</div>').join('')
    : '<div class="row dim">no quests — enable WowCompanionQuests (P0)</div>';
  if (S.questFocus) {
    const f = typeof S.questFocus === 'object' ? (S.questFocus.title || S.questFocus.q || '') : S.questFocus;
    $('#t-quests').insertAdjacentHTML('beforeend', `<div class="row dim">focused: ${e(f)}</div>`);
  }
}

// ---------------------------------------------------------------- info tab
function renderInfo() {
  const el = $('#t-info');
  let html = '';
  html += '<h2>Buffs</h2>' + ((S.buffs || []).map(x =>
    `<div class="row"><span>${e(x.n)}</span><span class="dim">${dur(x.left == null ? null : x.left - Math.round(S.aurasAge || 0))}</span></div>`).join('')
    || '<div class="row dim">none</div>');
  html += '<h2>Debuffs</h2>' + ((S.debuffs || []).map(x =>
    `<div class="row bad"><span>${e(x.n)}</span><span>${dur(x.left)}</span></div>`).join('') || '<div class="row dim">none</div>');
  html += '<h2>Party</h2>' + ((S.party || []).map(x =>
    `<div class="row"><span style="color:${C[x.c] || '#fff'}">${e(x.n)}${x.off ? ' <span class="dim">(offline)</span>' : ''}${x.dead ? ' <span class="bad">dead</span>' : ''}</span>` +
    `<span class="dim">${e(x.role || '')} ${x.lv || ''}</span></div>`).join('') || '<div class="row dim">solo</div>');
  if (S.dungeon) {
    html += `<h2>Dungeon</h2><div class="row"><span>${e(S.dungeon.dn || '')}</span><span class="dim">${(S.dungeon.k || []).map(kk => e(kk.n)).join(', ')}</span></div>`;
  }
  el.innerHTML = html;
}

// ---------------------------------------------------------------- chat tab
function renderChat() {
  const el = $('#t-chat');
  const lines = S.chat || [];
  el.innerHTML = lines.map(l => `<div class="ch">${e(typeof l === 'string' ? l
    : (l.hm ? l.hm + ' ' : '') + (l.ch && l.ch !== 'info' && l.ch !== 'xp' ? '[' + l.ch + '] ' : '')
      + (l.text || l.m || JSON.stringify(l)))}</div>`).join('') || '<div class="row dim">no chat yet</div>';
  el.scrollTop = el.scrollHeight;
}
