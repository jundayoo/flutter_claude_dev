# flutter_claude_dev

> **Claude (or any agentic AI) と一緒に Flutter アプリを開発するための「神経系」パッケージ。**

くまノート (Flutter 製 DAW) の開発で生まれた DevServer + ActionRegistry + DevLogger を切り出し、v0.9 までに観測 / 操作 / 自動エラー解析 / 視覚指示 / 視覚回帰 / MCP / Web ダッシュボード / 「忘れさせない」自動誘導まで備えた本格パッケージに。

```text
v0.1 神経系切り出し       v0.5 自動化 (Incident/WS/VMService)
v0.2 観測力                v0.6 Web ダッシュボード
v0.3 操作力 + シナリオ    v0.7 wait_for / annotation / baseline
v0.4 MCP サーバ           v0.8 anti-forgetting (AGENTS.md + API強制)
                          v0.9 reviewer findings 全対応 ← 現行
```

## 一目で分かる「何ができる？」

| エンドポイント | できること |
|---|---|
| `GET /screenshot` | 実機画面を PNG で返す (adb 不要、auto idle 待ち) |
| `GET /snapshot` | 画面上の要素一覧 (座標 + テキスト) |
| `GET /tree` | Widget の完全階層 |
| `GET /state` | Riverpod (or 任意の) Provider 値 |
| `GET /actions` `POST /action` | 登録 KumaInteractive を一覧 / 操作 |
| `POST /gesture` | 座標指定 tap / swipe / drag / long press / double tap |
| `POST /input` | TextField 直接書き込み (focused/x,y/index) |
| `POST /wait_for` | text/type/id/idle で賢く待つ (sleep の代わり) |
| `POST /scenario` | 複数 step を 1 リクエストで (tap → wait_for → snapshot → assert) |
| `GET /incidents` | エラー時の自動凍結 (screenshot + snapshot + state + logs) |
| `POST /baseline/save` `GET /baseline/diff` | pixel diff PNG で視覚回帰 |
| `POST /annotations` | 人間が画面に描いた指示 (rect/arrow/freehand + note) |
| `GET /help` | 機能カタログ + best practices (自己説明) |
| `ws://.../ws/logs` | ログ realtime stream |
| **MCP サーバ** | Claude Code / Codex 等から 25 tools をネイティブ呼び出し |
| **Dashboard** | `http://127.0.0.1:8765/` でブラウザ可視化 + ペイント注釈 |

## インストール

```yaml
# pubspec.yaml
dependencies:
  flutter_claude_dev:
    git:
      url: https://github.com/jundayoo/flutter_claude_dev.git
  # ↓ Riverpod を使うなら追加 (任意)
  flutter_claude_dev_riverpod:
    git:
      url: https://github.com/jundayoo/flutter_claude_dev_riverpod.git
```

## 最小セットアップ

```dart
import 'package:flutter/material.dart';
import 'package:flutter_claude_dev/flutter_claude_dev.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // 神経系の全部品を 1 行で起動
  await FlutterClaudeDev.init(
    appName: 'my_app',
    appVersion: '1.0.0+1',
  );

  // KumaRoot で包むと /screenshot API が動く
  runApp(const KumaRoot(child: MyApp()));
}
```

Riverpod を使うなら:

```dart
import 'package:flutter_claude_dev_riverpod/flutter_claude_dev_riverpod.dart';

final observer = KumaStateObserver();
await FlutterClaudeDev.init(
  appName: 'my_app',
  appVersion: '1.0.0+1',
  stateObserver: observer,
);
runApp(KumaRoot(
  child: ProviderScope(
    observers: [observer],
    child: const MyApp(),
  ),
));
```

`kDebugMode` でのみ動作。release ビルドでは no-op。

## UI 要素を AI 操作可能にする (KumaInteractive)

```dart
class MyButton extends StatefulWidget { ... }

class _MyButtonState extends State<MyButton> implements KumaInteractive {
  @override String get id => 'my-button';
  @override String get label => 'マイボタン';
  @override Map<String, dynamic> describe() => {'id': id, 'label': label};
  @override Future<dynamic> invoke(Map<String, dynamic> p) async { /* tap */ }

  @override
  void initState() {
    super.initState();
    ActionRegistry.instance.register(this);
  }
  @override
  void dispose() {
    ActionRegistry.instance.unregister(id);
    super.dispose();
  }
  // ...
}
```

座標タップなら `KumaInteractive` 登録は不要 (`/gesture`/`POST /input` で座標直指定)。

## Mac 側から触る

```bash
adb forward tcp:8765 tcp:8765

curl :8765/health                                   # 疎通確認
curl :8765/snapshot | jq                            # 画面に何があるか
curl :8765/screenshot > shot.png                    # スクショ
curl -X POST :8765/scenario -d '{                   # 複数操作を1リクエスト
  "steps": [
    {"id":"submit-btn"},
    {"wait_for":{"text":"完了"}},
    {"snapshot":true},
    {"assert":{"screen":"ThankYouScreen"}}
  ]
}'
```

ブラウザで `http://127.0.0.1:8765/` を開けば全てが見える Web ダッシュボード。
矩形 / 矢印 / 自由線で画面上に指示を描き、AI に `mcp call get_annotations` で取得させる流れもサポート。

## MCP セットアップ (Claude Code から呼ぶ)

```bash
claude mcp add flutter-claude-dev \
  -- /path/to/python /path/to/flutter_claude_dev/mcp/server.py
```

25 tools が即使えるようになる。詳細は `AGENTS.md` 参照。

## 主要構成

```
lib/src/
  flutter_claude_dev_init.dart  ← FlutterClaudeDev.init() 統合 entry
  dev_server.dart               ← HTTP + WS の入口
  action_registry.dart          ← KumaInteractive レジストリ
  kuma_interactive.dart         ← 抽象 (実装側に居る)
  dev_inspector.dart            ← UI ツリー / snapshot / find
  dev_logger.dart               ← ログ + attachErrorHandlers
  screenshotter.dart            ← RenderRepaintBoundary 経由
  gesture_simulator.dart        ← 座標指定 tap/swipe (logical px)
  text_input_helper.dart        ← TextField 直接書き込み
  state_observer.dart           ← StateObserverBridge (Riverpod は別 pkg)
  incident_tracker.dart         ← エラー自動凍結
  annotation_store.dart         ← 人間→AI 視覚指示
  baseline_store.dart           ← 視覚回帰 diff (isolate 実行)
  dashboard_html.dart           ← Web UI (HTML+JS 一枚)
mcp/
  server.py                     ← Python MCP server, 25 tools
example/
  lib/main.dart                 ← 最小デモアプリ
AGENTS.md                       ← AI が必ず読むチートシート
Plans.md                        ← ロードマップ
```

## 「忘れさせない」設計 (v0.8〜)

1. **AGENTS.md auto-load**: Claude Code がプロジェクト開始時に必ず読む
2. **MCP tool description に BEST PRACTICE 明記**: ツール選択時に毎回参照される
3. **API 自体が誘導**:
   - `screenshot` はデフォで idle 待ち + post-frame
   - `tap` レスポンスに `after` (snapshot + newIncidents) 同梱
   - `scenario` に `newIncidents` 自動添え
   - `find` レスポンスに `suggestedGesture` (コピペで `/gesture` に貼れる)

ルールを忘れても、API が正しい方向に流す。

## ドキュメント

- [`AGENTS.md`](./AGENTS.md) — AI 向けチートシート (auto-load 対象)
- [`Plans.md`](./Plans.md) — v0.1→v1.0 ロードマップ
- [`CHANGELOG.md`](./CHANGELOG.md) — リリース履歴
- [`example/`](./example/) — 最小デモアプリ
- 関連: [`flutter_claude_dev_riverpod`](../flutter_claude_dev_riverpod/) (Riverpod bridge)

## ライセンス

MIT. 詳細は [`LICENSE`](./LICENSE).
