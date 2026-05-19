/// `GET /` で返す Web ダッシュボードの HTML。
/// 単一ファイル (HTML+CSS+JS) で、依存ライブラリなし。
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
  header h1 {
    margin: 0;
    font-size: 14px;
    color: var(--accent);
  }
  header .meta { color: var(--muted); font-size: 11px; }
  header .stat { margin-left: auto; font-size: 11px; }
  .grid {
    display: grid;
    grid-template-columns: 360px 1fr 380px;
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
  /* スクショ */
  #shot-wrap {
    background: #000;
    border-radius: 8px;
    padding: 8px;
    text-align: center;
    border: 1px solid var(--border);
  }
  #shot {
    max-width: 100%;
    max-height: calc(100vh - 200px);
    border-radius: 4px;
  }
  /* 要素リスト */
  .elem {
    padding: 6px 8px;
    border-bottom: 1px solid var(--border);
    font-size: 11px;
    display: flex;
    gap: 8px;
    cursor: default;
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
  /* 切り替えタブ */
  .tabs { display: flex; gap: 4px; margin-bottom: 8px; }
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
</style>
</head>
<body>
<header>
  <h1>🧠 flutter_claude_dev</h1>
  <span class="meta" id="meta-screen">screen: …</span>
  <span class="meta" id="meta-route">route: …</span>
  <span class="stat" id="stat-ws"><span class="status-dot" id="ws-dot"></span><span id="ws-state">connecting…</span></span>
  <span class="stat" id="stat-fps"></span>
</header>
<div class="grid">

  <!-- 左: スクショ -->
  <div class="col">
    <h2>🖼 screen <span style="color:var(--muted)" id="shot-info"></span></h2>
    <div id="shot-wrap">
      <img id="shot" alt="screenshot" />
    </div>
    <div class="tabs" style="margin-top:12px">
      <div class="tab active" data-rate="500">2 fps</div>
      <div class="tab" data-rate="1000">1 fps</div>
      <div class="tab" data-rate="2500">0.4 fps</div>
      <div class="tab" data-rate="0">manual</div>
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
    <h2 style="margin-top:16px">📋 logs (live)</h2>
    <div id="logs"></div>
  </div>

</div>

<script>
const $ = sel => document.querySelector(sel);
const $$ = sel => document.querySelectorAll(sel);

let shotIntervalMs = 500;
let shotTimer = null;
let shotInflight = false;

async function refreshShot() {
  if (shotInflight) return;
  shotInflight = true;
  try {
    const t0 = performance.now();
    const r = await fetch('/screenshot?ratio=0.6&t=' + Date.now(), { cache: 'no-store' });
    const blob = await r.blob();
    $('#shot').src = URL.createObjectURL(blob);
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
  if (ms > 0) {
    shotTimer = setInterval(refreshShot, ms);
  }
  refreshShot();
}
$$('.tab').forEach(t => t.addEventListener('click', () => {
  $$('.tab').forEach(x => x.classList.remove('active'));
  t.classList.add('active');
  setShotRate(parseInt(t.dataset.rate, 10));
}));

async function refreshSnapshot() {
  try {
    const r = await fetch('/snapshot', { cache: 'no-store' });
    const d = await r.json();
    $('#meta-screen').textContent = 'screen: ' + (d.screen || '—');
    $('#meta-route').textContent = 'route: ' + (d.route || '—');
    $('#snap-info').textContent = `${d.elementCount} elements`;

    const list = $('#elements');
    list.innerHTML = '';
    for (const e of d.elements) {
      const row = document.createElement('div');
      row.className = 'elem';
      const t = e.text || '';
      row.innerHTML =
        `<span class="type">${e.type}</span>` +
        `<span class="text">${t ? escapeHtml(t.slice(0, 60)) : '·'}</span>` +
        `<span class="bounds">${e.bounds ? `[${e.bounds.join(',')}]` : ''}</span>`;
      list.appendChild(row);
    }
  } catch (e) {
    $('#snap-info').textContent = 'error: ' + e.message;
  }
}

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
  return s.replace(/[&<>"']/g, c =>
    ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
}

// WebSocket でログ stream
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
      // 最大 300 行
      while ($('#logs').childElementCount > 300) {
        $('#logs').lastElementChild.remove();
      }
    } catch (_) {}
  };
}

// 初期化
setShotRate(500);
refreshSnapshot();
refreshActions();
connectWS();
setInterval(refreshSnapshot, 1500);
setInterval(refreshActions, 3000);
</script>
</body>
</html>
''';
