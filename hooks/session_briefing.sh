#!/bin/bash
#
# flutter_claude_dev: SessionStart hook
#
# 新しい Claude Code セッション開始時に DevServer に問い合わせて、
# 「人間が描いた annotation」「過去 incident」「次にやるべきこと」を
# まとめた briefing を stdout に出す (= Claude のコンテキストに inject される)。
#
# 設計方針:
#   - 健全 (やることなし) なら **何も出力しない** (silent)。
#   - DevServer 未起動 / アプリ未起動なら silent skip。
#   - エラーは飲み込んで exit 0 (hook はアプリ起動を絶対に阻害しない)。
#
# v1.4.5: 複数 DevServer 対応 (フローティングアプリ等で別 engine が
# 立てる別 port の DevServer も並行 briefing する)。
#
#   * cwd の pubspec.name と完全一致する app: メイン engine
#   * `<pubspec.name>-*` で始まる app: サブ engine (例: 'commandcraft-overlay')
#   * 全部の hit を順に briefing に並べる
#
# 環境変数:
#   FLUTTER_CLAUDE_DEV_PORT     - 明示すると探索スキップ、固定 port を 1 つだけ
#   FLUTTER_CLAUDE_DEV_PORT_MIN - 自動探索の下限 (default 8765)
#   FLUTTER_CLAUDE_DEV_PORT_MAX - 自動探索の上限 (default 8775)
#   FLUTTER_CLAUDE_DEV_SKIP     - 1 にすると briefing 自体をスキップ
#

set +e

if [ "${FLUTTER_CLAUDE_DEV_SKIP:-0}" = "1" ]; then
  exit 0
fi

APP_NAME=""
if [ -f "pubspec.yaml" ]; then
  APP_NAME=$(awk '/^name:[[:space:]]/ { sub(/^name:[[:space:]]+/, ""); gsub(/[[:space:]"\47]/, ""); print; exit }' pubspec.yaml 2>/dev/null)
fi

PORT_MIN="${FLUTTER_CLAUDE_DEV_PORT_MIN:-8765}"
PORT_MAX="${FLUTTER_CLAUDE_DEV_PORT_MAX:-8775}"

# 各 engine の情報を集める: port|app の形で 1 行ずつ
ENGINES=""

if [ -n "$FLUTTER_CLAUDE_DEV_PORT" ]; then
  # 明示 port: 1 つだけ
  P="$FLUTTER_CLAUDE_DEV_PORT"
  if command -v adb >/dev/null 2>&1; then
    adb forward "tcp:$P" "tcp:$P" >/dev/null 2>&1 || true
  fi
  HEALTH=$(curl -sf -m 1 "http://127.0.0.1:$P/health" 2>/dev/null)
  if [ -z "$HEALTH" ]; then
    exit 0
  fi
  APP=$(printf '%s' "$HEALTH" | python3 -c "import sys,json; print(json.load(sys.stdin).get('app',''))" 2>/dev/null)
  ENGINES="$P|$APP"
else
  # adb forward は range 全部 best-effort で貼る
  if command -v adb >/dev/null 2>&1; then
    for p in $(seq "$PORT_MIN" "$PORT_MAX"); do
      adb forward "tcp:$p" "tcp:$p" >/dev/null 2>&1 || true
    done
  fi

  for p in $(seq "$PORT_MIN" "$PORT_MAX"); do
    HEALTH=$(curl -sf -m 1 "http://127.0.0.1:$p/health" 2>/dev/null)
    if [ -z "$HEALTH" ]; then
      continue
    fi
    APP=$(printf '%s' "$HEALTH" | python3 -c "import sys,json; print(json.load(sys.stdin).get('app',''))" 2>/dev/null)
    if [ -n "$APP_NAME" ]; then
      # 完全一致 or "<name>-..." で始まる場合のみ採用
      case "$APP" in
        "$APP_NAME"|"$APP_NAME"-*) ENGINES="${ENGINES}${ENGINES:+
}$p|$APP" ;;
      esac
    else
      # pubspec 無し → 全 hit を debug 用に採用
      ENGINES="${ENGINES}${ENGINES:+
}$p|$APP"
    fi
  done

  if [ -z "$ENGINES" ]; then
    exit 0
  fi
fi

# 各 engine の payload を JSON array に集めて Python に渡す
PAYLOAD="["
FIRST=1
while IFS='|' read -r PORT APP; do
  [ -z "$PORT" ] && continue
  REC=$(curl -sf -m 3 "http://127.0.0.1:$PORT/recommend_next" 2>/dev/null || echo '{}')
  ANN=$(curl -sf -m 3 "http://127.0.0.1:$PORT/annotations" 2>/dev/null || echo '{}')
  INC=$(curl -sf -m 3 "http://127.0.0.1:$PORT/incidents" 2>/dev/null || echo '{}')
  ENTRY=$(PORT="$PORT" APP="$APP" REC="$REC" ANN="$ANN" INC="$INC" python3 -c "
import json, os
print(json.dumps({
    'port': os.environ['PORT'],
    'app':  os.environ['APP'],
    'recommend_next': json.loads(os.environ['REC'] or '{}'),
    'annotations':    json.loads(os.environ['ANN'] or '{}'),
    'incidents':      json.loads(os.environ['INC'] or '{}'),
}))" 2>/dev/null)
  [ -z "$ENTRY" ] && continue
  if [ $FIRST -eq 1 ]; then
    PAYLOAD="$PAYLOAD$ENTRY"
    FIRST=0
  else
    PAYLOAD="$PAYLOAD,$ENTRY"
  fi
done <<EOF
$ENGINES
EOF
PAYLOAD="$PAYLOAD]"

PAYLOAD="$PAYLOAD" APP_NAME="$APP_NAME" python3 - <<'PY' || exit 0
import json
import os
import sys

try:
    engines = json.loads(os.environ.get("PAYLOAD", "[]"))
except Exception:
    sys.exit(0)

if not engines:
    sys.exit(0)


def is_noteworthy(eng):
    rec = eng.get("recommend_next") or {}
    ann = eng.get("annotations") or {}
    inc = eng.get("incidents") or {}
    top = rec.get("top3") or []
    has_hi_med = any(s.get("priority") in ("high", "medium") for s in top)
    return (ann.get("count") or 0) > 0 or (inc.get("count") or 0) > 0 or has_hi_med


noteworthy = [e for e in engines if is_noteworthy(e)]
if not noteworthy:
    sys.exit(0)

print("## 🧠 flutter_claude_dev — Session briefing")
print()
detected = ", ".join(f"`{e['app']}` @ :{e['port']}" for e in engines)
print(f"_DevServers detected: {detected}_")
print()

for eng in noteworthy:
    app = eng.get("app") or "?"
    port = eng.get("port") or "?"
    rec = eng.get("recommend_next") or {}
    ann = eng.get("annotations") or {}
    inc = eng.get("incidents") or {}
    top = rec.get("top3") or []
    ann_count = ann.get("count") or 0
    inc_count = inc.get("count") or 0

    print(f"### `{app}` (port {port})")
    if ann_count > 0:
        print(
            f"🖊  **Pending annotations: {ann_count}** "
            "(human-drawn instructions on the screen — "
            "`mcp call flutter-claude-dev/get_annotations` first)"
        )
    if inc_count > 0:
        print(
            f"⚠️  **Past incidents: {inc_count}** "
            "(uncaught errors captured with full context — "
            "`mcp call flutter-claude-dev/get_incidents` to inspect)"
        )

    if top:
        print()
        print("Recommended next actions:")
        for s in top:
            p = s.get("priority", "?")
            emoji = {"high": "🔥", "medium": "⚠", "low": "💡", "info": "ℹ️"}.get(p, "·")
            reason = s.get("reason", "")
            print(f"  {emoji} **[{p}]** {reason}")
            cmd = s.get("mcp") or s.get("action") or ""
            if cmd:
                print(f"     → `{cmd}`")
    print()

print(
    "_(Auto-generated by flutter_claude_dev/hooks/session_briefing.sh. "
    "Set FLUTTER_CLAUDE_DEV_SKIP=1 to disable.)_"
)
PY
