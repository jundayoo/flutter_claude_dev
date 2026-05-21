/// `GET /` で返す Web ダッシュボードの HTML。
/// 単一ファイル (HTML+CSS+JS) で、依存ライブラリなし。
///
/// v0.7 追加: スクショ上に SVG overlay を重ねて、矩形 / 矢印 / 自由線 / 点で
/// 注釈を描ける。描き終わったらメモを入れて `/annotations` に POST する。
/// 既存 annotation は半透明で重ね描画される。
const dashboardHtml = r'''
<!DOCTYPE html>
<html lang="ja">
<head>
<meta charset="utf-8" />
<title>flutter_claude_dev dashboard</title>
<style>
  :root {
    --bg: #0e1117;
    --panel: #161b22;
    --border: #30363d;
    --text: #e6edf3;
    --muted: #8b949e;
    --accent: #ff7b54;
    --info: #36b5c7;
    --good: #55c57a;
    --warn: #ffc53d;
    --err: #e74c3c;
  }
  * { box-sizing: border-box; }
  body {
    margin: 0;
    font: 13px/1.5 -apple-system, BlinkMacSystemFont, "Segoe UI",
          "Helvetica Neue", "Hiragino Sans", "Noto Sans JP", sans-serif;
    background: var(--bg);
    color: var(--text);
    height: 100vh;
    overflow: hidden;
  }
  header {
    height: 44px;
    background: var(--panel);
    border-bottom: 1px solid var(--border);
    display: flex;
    align-items: center;
    padding: 0 16px;
    gap: 16px;
  }
  header h1 { margin: 0; font-size: 14px; color: var(--accent); }
  header .meta { color: var(--muted); font-size: 11px; }
  header .stat { margin-left: auto; font-size: 11px; }
  .grid {
    display: grid;
    grid-template-columns: 380px 1fr 380px;
    gap: 1px;
    background: var(--border);
    height: calc(100vh - 44px);
  }
  .col { background: var(--bg); overflow: auto; padding: 12px; }
  .col h2 {
    margin: 0 0 8px;
    font-size: 11px;
    color: var(--muted);
    text-transform: uppercase;
    letter-spacing: 0.1em;
  }
  /* ツールバー */
  .tools {
    display: flex;
    flex-wrap: wrap;
    gap: 4px;
    margin-bottom: 8px;
  }
  .tools button {
    background: var(--panel);
    color: var(--text);
    border: 1px solid var(--border);
    border-radius: 4px;
    padding: 4px 8px;
    font-size: 11px;
    cursor: pointer;
    font-family: ui-monospace, monospace;
  }
  .tools button:hover { border-color: var(--accent); }
  .tools button.active {
    background: var(--accent);
    color: #fff;
    border-color: var(--accent);
  }
  .tools .sep { width: 1px; background: var(--border); margin: 0 4px; }
  /* スクショ + overlay */
  #shot-stage {
    position: relative;
    background: #000;
    border-radius: 8px;
    overflow: hidden;
    border: 1px solid var(--border);
    line-height: 0; /* img の下余白を消す */
  }
  #shot {
    display: block;
    width: 100%;
    height: auto;
    user-select: none;
  }
  #ann-svg {
    position: absolute;
    inset: 0;
    width: 100%;
    height: 100%;
    cursor: crosshair;
  }
  #ann-svg.select-mode { cursor: default; }
  .ann-shape {
    fill: rgba(255, 123, 84, 0.12);
    stroke: var(--accent);
    stroke-width: 2;
    vector-effect: non-scaling-stroke;
  }
  .ann-shape.preview {
    fill: rgba(255, 123, 84, 0.06);
    stroke-dasharray: 4 3;
  }
  .ann-label {
    fill: var(--accent);
    font-size: 10px;
    font-weight: 700;
    paint-order: stroke;
    stroke: #000;
    stroke-width: 3;
    stroke-linejoin: round;
  }
  .ann-shape.point {
    fill: var(--accent);
    stroke: #fff;
    stroke-width: 1.5;
  }
  /* 注釈一覧 */
  .ann-list {
    margin-top: 12px;
    max-height: 180px;
    overflow: auto;
    border-top: 1px solid var(--border);
    padding-top: 8px;
  }
  .ann-item {
    padding: 6px 8px;
    border-bottom: 1px solid var(--border);
    font-size: 11px;
    display: flex;
    gap: 8px;
    align-items: center;
  }
  .ann-item .badge {
    background: var(--accent);
    color: #fff;
    border-radius: 3px;
    padding: 1px 4px;
    font-size: 10px;
    font-family: ui-monospace, monospace;
    flex-shrink: 0;
  }
  .ann-item .note { flex: 1; word-break: break-word; }
  .ann-item .del {
    background: transparent;
    color: var(--muted);
    border: 1px solid var(--border);
    border-radius: 3px;
    padding: 1px 6px;
    font-size: 10px;
    cursor: pointer;
  }
  .ann-item .del:hover { color: var(--err); border-color: var(--err); }
  /* 要素リスト */
  .elem {
    padding: 6px 8px;
    border-bottom: 1px solid var(--border);
    font-size: 11px;
    display: flex;
    gap: 8px;
  }
  .elem:hover { background: var(--panel); }
  .elem .type {
    color: var(--info);
    min-width: 60px;
    font-family: ui-monospace, monospace;
  }
  .elem .text { color: var(--text); flex: 1; }
  .elem .bounds { color: var(--muted); font-family: ui-monospace, monospace; font-size: 10px; }
  /* アクションボタン */
  .actions {
    display: grid;
    grid-template-columns: 1fr 1fr;
    gap: 6px;
    margin-bottom: 16px;
  }
  .actions button {
    background: var(--panel);
    color: var(--text);
    border: 1px solid var(--border);
    border-radius: 6px;
    padding: 8px 10px;
    font-size: 11px;
    cursor: pointer;
    text-align: left;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
    font-family: ui-monospace, monospace;
  }
  .actions button:hover { background: #1f2530; border-color: var(--accent); }
  /* ログ */
  #logs {
    font-family: ui-monospace, "SF Mono", Consolas, monospace;
    font-size: 11px;
    line-height: 1.4;
  }
  .log {
    padding: 2px 6px;
    border-radius: 3px;
    margin-bottom: 1px;
    word-break: break-all;
  }
  .log.debug { color: var(--muted); }
  .log.info { color: var(--text); }
  .log.warn { color: var(--warn); }
  .log.error { color: var(--err); }
  .log .ts { color: var(--muted); margin-right: 6px; font-size: 10px; }
  .log .tag { color: var(--info); margin-right: 6px; }
  /* インシデント */
  #incidents {
    font-family: ui-monospace, "SF Mono", Consolas, monospace;
    font-size: 11px;
  }
  .incident {
    border: 1px solid var(--err);
    border-radius: 4px;
    margin-bottom: 6px;
    overflow: hidden;
  }
  .incident-head {
    padding: 6px 8px;
    background: rgba(231, 76, 60, 0.08);
    display: flex;
    align-items: center;
    gap: 8px;
    cursor: pointer;
  }
  .incident-head:hover { background: rgba(231, 76, 60, 0.15); }
  .incident-head .id { color: var(--muted); font-size: 10px; }
  .incident-head .tag { color: var(--warn); font-size: 10px; }
  .incident-head .msg {
    flex: 1;
    color: var(--err);
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .incident-detail {
    padding: 8px;
    border-top: 1px solid var(--border);
    background: var(--bg);
    display: none;
    max-height: 360px;
    overflow-y: auto;
  }
  .incident.open .incident-detail { display: block; }
  .incident-detail pre {
    margin: 0;
    font-size: 10px;
    line-height: 1.4;
    color: var(--muted);
    white-space: pre-wrap;
    word-break: break-all;
  }
  .incident-detail .sect-title {
    color: var(--accent);
    font-weight: bold;
    margin: 6px 0 4px;
    font-size: 10px;
    text-transform: uppercase;
  }
  .incident-detail .shot {
    max-width: 100%;
    border: 1px solid var(--border);
    border-radius: 4px;
    margin-bottom: 4px;
  }
  /* スクショ更新レート */
  .tabs { display: flex; gap: 4px; margin-top: 8px; }
  .tab {
    padding: 4px 10px;
    background: var(--panel);
    border: 1px solid var(--border);
    border-radius: 4px;
    font-size: 10px;
    color: var(--muted);
    cursor: pointer;
  }
  .tab.active { color: var(--accent); border-color: var(--accent); }
  .status-dot {
    display: inline-block;
    width: 8px;
    height: 8px;
    border-radius: 50%;
    background: var(--err);
    margin-right: 6px;
  }
  .status-dot.live { background: var(--good); }
  /* 注釈入力ダイアログ */
  .dialog-bg {
    position: fixed;
    inset: 0;
    background: rgba(0,0,0,0.6);
    display: none;
    align-items: center;
    justify-content: center;
    z-index: 100;
  }
  .dialog-bg.open { display: flex; }
  .dialog {
    background: var(--panel);
    border: 1px solid var(--border);
    border-radius: 8px;
    padding: 16px;
    width: 360px;
  }
  .dialog h3 { margin: 0 0 8px; font-size: 14px; color: var(--accent); }
  .dialog textarea {
    width: 100%;
    background: var(--bg);
    color: var(--text);
    border: 1px solid var(--border);
    border-radius: 4px;
    padding: 8px;
    font: 13px ui-monospace, monospace;
    resize: vertical;
    min-height: 80px;
  }
  .dialog .row {
    display: flex;
    gap: 8px;
    margin-top: 8px;
    justify-content: flex-end;
  }
  .dialog button {
    background: var(--panel);
    color: var(--text);
    border: 1px solid var(--border);
    border-radius: 4px;
    padding: 6px 14px;
    font-size: 12px;
    cursor: pointer;
  }
  .dialog button.primary {
    background: var(--accent);
    color: #fff;
    border-color: var(--accent);
  }
</style>
</head>
<body>
<header>
  <h1>🧠 flutter_claude_dev</h1>
  <select id="engine-select" style="background:var(--panel);color:var(--text);border:1px solid var(--border);border-radius:4px;padding:3px 8px;font-size:11px;font-family:ui-monospace,monospace" title="DevServer engine (multi-engine apps の切替用)"></select>
  <span class="meta" id="meta-screen">screen: …</span>
  <span class="meta" id="meta-route">route: …</span>
  <span class="stat" id="stat-ws"><span class="status-dot" id="ws-dot"></span><span id="ws-state">connecting…</span></span>
  <span class="stat" id="stat-fps"></span>
</header>
<div class="grid">

  <!-- 左: スクショ + 注釈 -->
  <div class="col">
    <h2>🖼 screen <span style="color:var(--muted)" id="shot-info"></span></h2>
    <div class="tools">
      <button data-tool="select" class="active" title="表示のみ">↖</button>
      <button data-tool="rect" title="矩形">▭</button>
      <button data-tool="arrow" title="矢印">↗</button>
      <button data-tool="freehand" title="自由線">✎</button>
      <button data-tool="point" title="点">⊙</button>
      <span class="sep"></span>
      <button id="ann-clear" title="全消去">🗑</button>
    </div>
    <div id="shot-stage">
      <img id="shot" alt="screenshot" />
      <svg id="ann-svg" class="select-mode"
           preserveAspectRatio="none" viewBox="0 0 411 960"></svg>
    </div>
    <div class="tabs">
      <div class="tab active" data-rate="500">2 fps</div>
      <div class="tab" data-rate="1000">1 fps</div>
      <div class="tab" data-rate="2500">0.4 fps</div>
      <div class="tab" data-rate="0">manual</div>
    </div>
    <div class="ann-list">
      <h2 style="margin-bottom:6px">🖊 annotations <span style="color:var(--muted)" id="ann-info"></span></h2>
      <div id="ann-items"></div>
    </div>
  </div>

  <!-- 中央: UI 要素一覧 -->
  <div class="col">
    <h2>🌳 UI elements <span style="color:var(--muted)" id="snap-info"></span></h2>
    <div id="elements"></div>
  </div>

  <!-- 右: アクション + ログ -->
  <div class="col">
    <h2>🎯 actions <span style="color:var(--muted)" id="act-info"></span></h2>
    <div class="actions" id="actions"></div>
    <h2 style="margin-top:16px">
      🚨 incidents
      <span style="color:var(--muted)" id="inc-info"></span>
      <button id="inc-clear" style="margin-left:8px;font-size:10px;padding:2px 6px;background:var(--panel);color:var(--muted);border:1px solid var(--border);border-radius:3px;cursor:pointer">clear</button>
    </h2>
    <div id="incidents"></div>
    <h2 style="margin-top:16px">📋 logs (recent + live)</h2>
    <div id="logs"></div>
  </div>

</div>

<!-- 注釈テキスト入力ダイアログ -->
<div class="dialog-bg" id="note-dlg">
  <div class="dialog">
    <h3>🖊 ここに何をしてほしい？</h3>
    <textarea id="note-text" placeholder="例: ここにロックボタンを追加 / この色を赤に / フォントもっと太く"></textarea>
    <div class="row">
      <button id="note-cancel">キャンセル</button>
      <button class="primary" id="note-ok">送信</button>
    </div>
  </div>
</div>

<script>
const $ = sel => document.querySelector(sel);
const $$ = sel => document.querySelectorAll(sel);

// --------- 状態 ---------
let shotIntervalMs = 500;
let shotTimer = null;
let shotInflight = false;
let screenSize = { w: 411, h: 960, pixelRatio: 2.625 };
let currentScreen = null;
let currentRoute = null;

let tool = 'select';
let drawing = null; // {shape, start:{x,y}, points:[[x,y],...], previewEl}

const svg = $('#ann-svg');
const shotImg = $('#shot');

// --------- スクショ自動更新 ---------
async function refreshShot() {
  if (shotInflight) return;
  shotInflight = true;
  try {
    const t0 = performance.now();
    const r = await fetch('/screenshot?ratio=0.6&t=' + Date.now(), { cache: 'no-store' });
    const blob = await r.blob();
    shotImg.src = URL.createObjectURL(blob);
    const dt = (performance.now() - t0).toFixed(0);
    $('#shot-info').textContent = `${(blob.size/1024).toFixed(0)}KB / ${dt}ms`;
  } catch (e) {
    $('#shot-info').textContent = 'error: ' + e.message;
  } finally {
    shotInflight = false;
  }
}
function setShotRate(ms) {
  shotIntervalMs = ms;
  if (shotTimer) clearInterval(shotTimer);
  if (ms > 0) shotTimer = setInterval(refreshShot, ms);
  refreshShot();
}
$$('.tab').forEach(t => t.addEventListener('click', () => {
  $$('.tab').forEach(x => x.classList.remove('active'));
  t.classList.add('active');
  setShotRate(parseInt(t.dataset.rate, 10));
}));

// --------- snapshot 取得 ---------
async function refreshSnapshot() {
  try {
    const r = await fetch('/snapshot', { cache: 'no-store' });
    const d = await r.json();
    currentScreen = d.screen;
    currentRoute = d.route;
    $('#meta-screen').textContent = 'screen: ' + (d.screen || '—');
    $('#meta-route').textContent = 'route: ' + (d.route || '—');
    $('#snap-info').textContent = `${d.elementCount} elements`;

    if (d.screenSize) {
      screenSize = d.screenSize;
      svg.setAttribute('viewBox', `0 0 ${screenSize.w} ${screenSize.h}`);
    }

    const list = $('#elements');
    list.innerHTML = '';
    for (const e of d.elements) {
      const row = document.createElement('div');
      row.className = 'elem';
      const t = e.text || '';
      row.innerHTML =
        `<span class="type">${escapeHtml(e.type)}</span>` +
        `<span class="text">${t ? escapeHtml(t.slice(0, 60)) : '·'}</span>` +
        `<span class="bounds">${e.bounds ? `[${e.bounds.join(',')}]` : ''}</span>`;
      list.appendChild(row);
    }
  } catch (e) {
    $('#snap-info').textContent = 'error: ' + e.message;
  }
}

// --------- アクション一覧 ---------
async function refreshActions() {
  try {
    const r = await fetch('/actions', { cache: 'no-store' });
    const d = await r.json();
    $('#act-info').textContent = `${d.count} registered`;
    const box = $('#actions');
    box.innerHTML = '';
    for (const a of d.actions) {
      const btn = document.createElement('button');
      btn.textContent = a.label || a.id;
      btn.title = a.id;
      btn.addEventListener('click', () => invokeAction(a.id));
      box.appendChild(btn);
    }
  } catch (_) {}
}
async function invokeAction(id) {
  try {
    await fetch('/action', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ id }),
    });
    setTimeout(refreshSnapshot, 200);
    setTimeout(refreshShot, 200);
  } catch (e) { console.error(e); }
}

function escapeHtml(s) {
  return String(s).replace(/[&<>"']/g, c =>
    ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
}

// --------- ツール選択 ---------
$$('.tools button[data-tool]').forEach(b => b.addEventListener('click', () => {
  tool = b.dataset.tool;
  $$('.tools button[data-tool]').forEach(x => x.classList.remove('active'));
  b.classList.add('active');
  svg.classList.toggle('select-mode', tool === 'select');
}));

// --------- 注釈描画 ---------
function svgPoint(evt) {
  const pt = svg.createSVGPoint();
  pt.x = evt.clientX;
  pt.y = evt.clientY;
  const ctm = svg.getScreenCTM();
  if (!ctm) return { x: 0, y: 0 };
  const p = pt.matrixTransform(ctm.inverse());
  return { x: p.x, y: p.y };
}

function el(tag, attrs) {
  const e = document.createElementNS('http://www.w3.org/2000/svg', tag);
  for (const k in attrs) e.setAttribute(k, attrs[k]);
  return e;
}

function startDrawing(p) {
  drawing = { shape: tool, start: p, points: [[p.x, p.y]], previewEl: null };
  let prev;
  if (tool === 'rect') {
    prev = el('rect', { x: p.x, y: p.y, width: 1, height: 1, class: 'ann-shape preview' });
  } else if (tool === 'arrow') {
    prev = el('line', { x1: p.x, y1: p.y, x2: p.x, y2: p.y, class: 'ann-shape preview' });
  } else if (tool === 'freehand') {
    prev = el('polyline', { points: `${p.x},${p.y}`, fill: 'none', class: 'ann-shape preview' });
  } else if (tool === 'point') {
    prev = el('circle', { cx: p.x, cy: p.y, r: 6, class: 'ann-shape point' });
  }
  if (prev) svg.appendChild(prev);
  drawing.previewEl = prev;
}
function updateDrawing(p) {
  if (!drawing) return;
  drawing.points.push([p.x, p.y]);
  const e = drawing.previewEl;
  if (!e) return;
  if (drawing.shape === 'rect') {
    const x = Math.min(drawing.start.x, p.x);
    const y = Math.min(drawing.start.y, p.y);
    const w = Math.abs(p.x - drawing.start.x);
    const h = Math.abs(p.y - drawing.start.y);
    e.setAttribute('x', x); e.setAttribute('y', y);
    e.setAttribute('width', w); e.setAttribute('height', h);
  } else if (drawing.shape === 'arrow') {
    e.setAttribute('x2', p.x); e.setAttribute('y2', p.y);
  } else if (drawing.shape === 'freehand') {
    const pts = drawing.points.map(([x,y]) => `${x},${y}`).join(' ');
    e.setAttribute('points', pts);
  }
}
function endDrawing(p) {
  if (!drawing) return;
  if (drawing.previewEl) svg.removeChild(drawing.previewEl);

  // bounds 計算
  const xs = drawing.points.map(p => p[0]);
  const ys = drawing.points.map(p => p[1]);
  const x = Math.min(...xs), y = Math.min(...ys);
  const w = Math.max(...xs) - x, h = Math.max(...ys) - y;
  const annData = {
    shape: drawing.shape,
    bounds: [x, y, Math.max(w, 1), Math.max(h, 1)],
    path: drawing.shape === 'freehand' || drawing.shape === 'arrow' ? drawing.points : [],
    screen: currentScreen,
    route: currentRoute,
  };
  drawing = null;
  promptAndPost(annData);
}

svg.addEventListener('mousedown', evt => {
  if (tool === 'select') return;
  evt.preventDefault();
  startDrawing(svgPoint(evt));
});
svg.addEventListener('mousemove', evt => {
  if (!drawing) return;
  updateDrawing(svgPoint(evt));
});
window.addEventListener('mouseup', evt => {
  if (!drawing) return;
  endDrawing(svgPoint(evt));
});

// --------- 注釈ダイアログ ---------
let pendingAnn = null;
function promptAndPost(annData) {
  pendingAnn = annData;
  $('#note-text').value = '';
  $('#note-dlg').classList.add('open');
  setTimeout(() => $('#note-text').focus(), 50);
}
$('#note-ok').addEventListener('click', async () => {
  const note = $('#note-text').value.trim();
  if (!pendingAnn) return;
  if (note) pendingAnn.note = note;
  try {
    await fetch('/annotations', {
      method: 'POST',
      headers: {'Content-Type': 'application/json'},
      body: JSON.stringify(pendingAnn),
    });
    refreshAnnotations();
  } catch (e) { console.error(e); }
  pendingAnn = null;
  $('#note-dlg').classList.remove('open');
});
$('#note-cancel').addEventListener('click', () => {
  pendingAnn = null;
  $('#note-dlg').classList.remove('open');
});
$('#note-text').addEventListener('keydown', evt => {
  if (evt.key === 'Enter' && (evt.metaKey || evt.ctrlKey)) {
    $('#note-ok').click();
  } else if (evt.key === 'Escape') {
    $('#note-cancel').click();
  }
});

// --------- 注釈描画 (既存) ---------
async function refreshAnnotations() {
  try {
    const r = await fetch('/annotations', { cache: 'no-store' });
    const d = await r.json();
    renderAnnotations(d.annotations || []);
    renderAnnList(d.annotations || []);
    $('#ann-info').textContent = `${d.count} pinned`;
  } catch (_) {}
}
function renderAnnotations(items) {
  // 既存 (drawing 中 preview 以外) を消す
  [...svg.querySelectorAll('[data-ann-id]')].forEach(n => n.remove());
  for (const a of items) {
    const id = a.id;
    if (a.shape === 'rect') {
      const r = el('rect', {
        'data-ann-id': id,
        x: a.bounds[0], y: a.bounds[1],
        width: a.bounds[2], height: a.bounds[3],
        class: 'ann-shape',
      });
      svg.appendChild(r);
    } else if (a.shape === 'arrow' && a.path?.length >= 2) {
      const p0 = a.path[0], p1 = a.path[a.path.length - 1];
      const line = el('line', {
        'data-ann-id': id,
        x1: p0[0], y1: p0[1], x2: p1[0], y2: p1[1],
        class: 'ann-shape',
      });
      svg.appendChild(line);
      // 矢じり
      const ang = Math.atan2(p1[1]-p0[1], p1[0]-p0[0]);
      const ah = 8;
      const aw = 5;
      const tipR = el('polygon', {
        'data-ann-id': id,
        points: [
          [p1[0], p1[1]],
          [p1[0] - ah*Math.cos(ang) + aw*Math.sin(ang), p1[1] - ah*Math.sin(ang) - aw*Math.cos(ang)],
          [p1[0] - ah*Math.cos(ang) - aw*Math.sin(ang), p1[1] - ah*Math.sin(ang) + aw*Math.cos(ang)],
        ].map(p => p.join(',')).join(' '),
        class: 'ann-shape',
      });
      svg.appendChild(tipR);
    } else if (a.shape === 'freehand' && a.path?.length) {
      const poly = el('polyline', {
        'data-ann-id': id,
        points: a.path.map(([x,y]) => `${x},${y}`).join(' '),
        fill: 'none',
        class: 'ann-shape',
      });
      svg.appendChild(poly);
    } else if (a.shape === 'point') {
      const c = el('circle', {
        'data-ann-id': id,
        cx: a.bounds[0], cy: a.bounds[1], r: 6,
        class: 'ann-shape point',
      });
      svg.appendChild(c);
    }
    // ラベル
    const lx = a.bounds[0] + 2;
    const ly = Math.max(a.bounds[1] - 4, 10);
    const lbl = el('text', {
      'data-ann-id': id,
      x: lx, y: ly, class: 'ann-label',
    });
    lbl.textContent = `#${id}` + (a.note ? `: ${a.note.slice(0, 24)}` : '');
    svg.appendChild(lbl);
  }
}
function renderAnnList(items) {
  const box = $('#ann-items');
  box.innerHTML = '';
  if (!items.length) {
    box.innerHTML = '<div style="color:var(--muted);padding:6px;font-size:11px">なし — 上のスクショに描いて指示を残せます</div>';
    return;
  }
  for (const a of items.slice().reverse()) {
    const row = document.createElement('div');
    row.className = 'ann-item';
    row.innerHTML = `
      <span class="badge">#${a.id} ${a.shape}</span>
      <span class="note">${escapeHtml(a.note || '(no note)')}</span>
      <button class="del" data-id="${a.id}">delete</button>
    `;
    row.querySelector('.del').addEventListener('click', async () => {
      await fetch(`/annotations/${a.id}`, { method: 'DELETE' });
      refreshAnnotations();
    });
    box.appendChild(row);
  }
}

$('#ann-clear').addEventListener('click', async () => {
  if (!confirm('全 annotation を消去しますか？')) return;
  await fetch('/annotations/clear', { method: 'POST' });
  refreshAnnotations();
});

// --------- インシデント (v1.4.3) ---------
async function refreshIncidents() {
  try {
    const r = await fetch('/incidents', { cache: 'no-store' });
    const data = await r.json();
    const list = data.incidents || [];
    $('#inc-info').textContent =
      list.length === 0 ? '(none)' : list.length + ' captured';
    const cont = $('#incidents');
    // 既に展開済みの id を維持
    const openIds = new Set();
    cont.querySelectorAll('.incident.open').forEach(el =>
      openIds.add(el.dataset.id));
    cont.innerHTML = '';
    if (list.length === 0) return;
    // 新しい順
    list.sort((a, b) => (b.id||0) - (a.id||0));
    for (const i of list) {
      const div = document.createElement('div');
      div.className = 'incident' + (openIds.has(String(i.id)) ? ' open' : '');
      div.dataset.id = i.id;
      const t = (i.time||'').slice(11, 19);
      const tag = i.tag || '?';
      const msg = (i.error||'(no message)').split('\n')[0];
      div.innerHTML =
        '<div class="incident-head">' +
          '<span class="id">#' + i.id + ' ' + t + '</span>' +
          '<span class="tag">[' + escapeHtml(tag) + ']</span>' +
          '<span class="msg">' + escapeHtml(msg) + '</span>' +
        '</div>' +
        '<div class="incident-detail" data-loaded="0"></div>';
      cont.appendChild(div);
      div.querySelector('.incident-head').addEventListener('click', async () => {
        const isOpen = div.classList.toggle('open');
        const detail = div.querySelector('.incident-detail');
        if (isOpen && detail.dataset.loaded !== '1') {
          detail.dataset.loaded = '1';
          detail.innerHTML = '<pre>loading...</pre>';
          try {
            const dr = await fetch('/incidents/' + i.id, { cache: 'no-store' });
            const d = await dr.json();
            renderIncidentDetail(detail, i.id, d);
          } catch (e) {
            detail.innerHTML = '<pre>error: ' + escapeHtml(e.message) + '</pre>';
          }
        }
      });
    }
  } catch (e) {
    $('#inc-info').textContent = 'error: ' + e.message;
  }
}

function renderIncidentDetail(el, id, d) {
  let html = '';
  // スクショ
  html += '<img class="shot" src="/incidents/' + id + '/screenshot?t=' + Date.now() + '" onerror="this.style.display=\'none\'">';
  // エラー
  if (d.error) {
    html += '<div class="sect-title">error</div><pre>' + escapeHtml(d.error) + '</pre>';
  }
  if (d.stackTrace) {
    html += '<div class="sect-title">stack</div><pre>' + escapeHtml(d.stackTrace) + '</pre>';
  }
  // snapshot
  if (d.snapshot) {
    const sn = d.snapshot;
    html += '<div class="sect-title">snapshot</div>';
    html += '<pre>screen=' + escapeHtml(sn.screen || '?') +
            ' / elements=' + (sn.elementCount || 0) +
            ' / actions=' + ((sn.registeredActions||[]).length) + '</pre>';
  }
  // 直近ログ
  if (d.logs && d.logs.length) {
    html += '<div class="sect-title">recent logs (' + d.logs.length + ')</div>';
    html += '<pre>' + d.logs.slice(-30).map(l =>
      (l.time||'').slice(11,19) + ' [' + (l.level||'') + '] ' +
      (l.tag ? '[' + l.tag + '] ' : '') + (l.message||'')
    ).map(escapeHtml).join('\n') + '</pre>';
  }
  // state
  if (d.state && Object.keys(d.state).length) {
    html += '<div class="sect-title">state</div><pre>' +
      escapeHtml(JSON.stringify(d.state, null, 2)) + '</pre>';
  }
  el.innerHTML = html;
}

$('#inc-clear').addEventListener('click', async () => {
  if (!confirm('全 incident を消去しますか？')) return;
  try {
    await fetch('/incidents/clear', { method: 'POST' });
  } catch (_) {}
  refreshIncidents();
});

// --------- 過去ログ初期読み込み (v1.4.3) ---------
async function loadInitialLogs() {
  try {
    const r = await fetch('/logs?last=200', { cache: 'no-store' });
    const data = await r.json();
    const logs = data.logs || [];
    // 古い順に並べ替え (WebSocket と同じく prepend で新しいのが上に来るように)
    for (const e of logs) {
      const div = document.createElement('div');
      div.className = 'log ' + (e.level || 'info');
      const t = (e.time||'').slice(11, 19);
      div.innerHTML =
        '<span class="ts">' + t + '</span>' +
        (e.tag ? '<span class="tag">[' + escapeHtml(e.tag) + ']</span>' : '') +
        escapeHtml(e.message || '');
      $('#logs').appendChild(div);
    }
  } catch (_) {}
}

// --------- WebSocket でログ stream ---------
function connectWS() {
  const proto = location.protocol === 'https:' ? 'wss:' : 'ws:';
  const ws = new WebSocket(`${proto}//${location.host}/ws/logs`);
  ws.onopen = () => {
    $('#ws-state').textContent = 'live';
    $('#ws-dot').classList.add('live');
  };
  ws.onclose = () => {
    $('#ws-state').textContent = 'reconnecting';
    $('#ws-dot').classList.remove('live');
    setTimeout(connectWS, 1500);
  };
  ws.onmessage = (m) => {
    try {
      const e = JSON.parse(m.data);
      const div = document.createElement('div');
      div.className = 'log ' + e.level;
      const t = (e.time||'').slice(11, 19);
      div.innerHTML =
        `<span class="ts">${t}</span>` +
        (e.tag ? `<span class="tag">[${escapeHtml(e.tag)}]</span>` : '') +
        escapeHtml(e.message);
      $('#logs').prepend(div);
      while ($('#logs').childElementCount > 300) {
        $('#logs').lastElementChild.remove();
      }
    } catch (_) {}
  };
}

// --------- multi-engine 切替 (v1.4.6) ---------
// 自分の /health.app の prefix (例 commandcraft) に一致する他 port を探して
// engine セレクタに並べる。切替時はその port にページごと redirect。
async function discoverEngines() {
  const sel = $('#engine-select');
  if (!sel) return;
  // 自分の app と現在 port を取得
  let myApp = '';
  let myPort = location.port || (location.protocol === 'https:' ? '443' : '80');
  try {
    const r = await fetch('/health', { cache: 'no-store' });
    const d = await r.json();
    myApp = d.app || '';
  } catch (_) { return; }
  // app の prefix を計算 (suffix `-...` を落とす)
  const idx = myApp.indexOf('-');
  const appPrefix = idx > 0 ? myApp.slice(0, idx) : myApp;
  // 探索範囲 (今の port を中心に上下を多少 scan)
  const myPortNum = parseInt(myPort, 10);
  const candidates = new Set();
  for (let p = 8765; p <= 8775; p++) candidates.add(p);
  candidates.add(myPortNum);
  const found = [];
  await Promise.all([...candidates].map(async (p) => {
    if (p === myPortNum) {
      found.push({ port: p, app: myApp, self: true });
      return;
    }
    try {
      const r = await fetch(`http://127.0.0.1:${p}/health`, {
        cache: 'no-store',
        signal: AbortSignal.timeout(800),
      });
      if (!r.ok) return;
      const d = await r.json();
      const a = d.app || '';
      if (a === appPrefix || a.startsWith(appPrefix + '-')) {
        found.push({ port: p, app: a, self: false });
      }
    } catch (_) {}
  }));
  found.sort((a, b) => a.port - b.port);
  // セレクタに反映
  sel.innerHTML = '';
  for (const e of found) {
    const opt = document.createElement('option');
    opt.value = String(e.port);
    opt.textContent = `${e.app}@${e.port}${e.self ? ' (current)' : ''}`;
    if (e.self) opt.selected = true;
    sel.appendChild(opt);
  }
  if (found.length <= 1) {
    sel.style.display = 'none';  // 1 つしか無ければ隠す
  }
  sel.addEventListener('change', () => {
    const newPort = sel.value;
    if (newPort && newPort !== String(myPortNum)) {
      location.href = `http://${location.hostname}:${newPort}/`;
    }
  });
}

// --------- 初期化 ---------
setShotRate(500);
discoverEngines();
refreshSnapshot();
refreshActions();
refreshAnnotations();
refreshIncidents();
loadInitialLogs();
connectWS();
setInterval(refreshSnapshot, 1500);
setInterval(refreshActions, 3000);
setInterval(refreshAnnotations, 2000);
setInterval(refreshIncidents, 3000);
setInterval(discoverEngines, 10000);  // 後から起動した engine も拾う
</script>
</body>
</html>
''';
