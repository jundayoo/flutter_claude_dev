# AGENTS.md — Flutter アプリ開発のとき必ず読む

> このファイルは Claude Code / Codex / Cursor 等の AI コーディング Agent が
> 自動で読み込む位置に置かれる。**Flutter アプリ作業時、最初にこれを参照する**。

## TL;DR

Flutter アプリで作業中、curl や bash で `adb` を叩く前に **MCP `flutter-claude-dev`** の 25 tools が
使えないか考える。ほぼ全部代替がある。具体的には:

| やりたいこと | 使うもの |
|---|---|
| 画面を見たい | `screenshot` |
| 画面に何があるか | `snapshot` |
| 全 Widget 階層 | `tree` |
| Provider 値 | `state` |
| 押せる場所一覧 | `list_actions` |
| 要素を探す | `find_elements`（**`intent:"送信"` 系を使え**） |
| 登録ボタン押す | `tap` |
| 座標タップ / スワイプ | `gesture` |
| テキスト入力 | `input_text` |
| 待つ | `wait_for`（**sleep禁止**） |
| 連続操作 | `scenario`（**1リクエストにまとめる**） |
| クラッシュ調査 | `get_incidents` |
| ログ | `logs`（`tag` でフィルタ） |
| 人間の指示 | `get_annotations`（**毎ターン頭で確認**） |
| 視覚回帰 | `baseline_save` / `baseline_diff` |
| アプリ再起動 | `restart_app`（adb 経由・hard） |
| Hot Reload | `hot_reload`（`flutter run` 必須） |

## 起動チェックリスト（毎セッション最初）

1. **`mcp call flutter-claude-dev/health`** で疎通確認
2. **`mcp call flutter-claude-dev/get_annotations`** で人間の指示が残ってないか確認
3. **`mcp call flutter-claude-dev/get_incidents`** で前回のクラッシュ確認

人間が annotation を残してたら、**何より先にそれを読む**。「ここにボタン追加」が
スクショ + 座標 + 注釈で書かれてる。それを無視して別作業に行くのは最悪パターン。

## 大原則（破ると痛い目を見る）

### ❌ `sleep`/`Future.delayed` を使わない → ✅ `wait_for`

```
❌ "5秒待ってからスクショ" → sleep 5; screenshot
✅ wait_for {idle: true}; screenshot
✅ wait_for {text: "完了"}; screenshot
```

sleep はヤマカン。短すぎると半端な画面、長すぎると無駄時間。`wait_for` は条件を満たした
瞬間に進む。

### ❌ 操作 → 別の curl で確認 → ✅ `scenario` でまとめる

```
❌ tap → curl screenshot → curl snapshot → 別の tap → …
✅ scenario [{tap}, {wait_for}, {snapshot:true}, {tap}, {wait_for}, {snapshot:true}]
```

scenario は 1 リクエストで完結する。ログも結果も全部 1 レスポンス。
ネットワーク往復が減る、状態の取りこぼしも防げる。

### ❌ 座標を勘で叩く → ✅ `find_elements` で取得

```
❌ tap at (200, 400) ← だいたいここ…
✅ find_elements {intent: "送信"} → 返ってきた bounds の中心を tap
```

`intent` には 送信/戻る/保存/削除/追加/再生/停止/設定/次へ/前へ/検索/メニュー の
同義語辞書が入ってる。「送信ボタン押したい」なら `intent: "送信"` で一発。

### ❌ エラー出たら諦める → ✅ `get_incidents` 即見る

FlutterError は **全部自動で捕捉されて凍結保存**されてる。
スクショ + UI snapshot + Provider 値 + 直近 50 ログがセットで残ってる。

```
mcp call get_incidents
→ {incidents: [{id, error, screen, screenshotBytes, logCount, ...}]}
mcp call get_incidents {id: 0, with_screenshot: true}
→ 詳細 + base64 PNG
```

「再現できない」「原因分からない」と諦める前に必ず incident を見る。

### ❌ TextField 入力にキーボードを使う → ✅ `input_text`

```
❌ ソフトキーボード経由でカチカチ
✅ input_text {focused: true, text: "テスト"}
✅ input_text {x: 100, y: 800, text: "..."}
✅ input_text {index: 0, text: "..."}
```

IME を経由しないので絵文字も日本語も即入る。

### ❌ 「変化してないつもり」を信じる → ✅ `baseline_diff`

UI を直したつもりがない時、こっそり別画面が壊れてることがある。
変更前に `baseline_save {name: "home_v1"}` → 変更後に `baseline_diff {name: "home_v1"}`
で違う pixel が赤くハイライトされた PNG が返る。`X-Diff-Ratio` ヘッダで定量比較。

## シーン別レシピ

### A. 「画面遷移して何が起きたか確認したい」

```
scenario:
  - tap: ボタンID
  - wait_for: {idle: true}      ← アニメーション収まるまで
  - snapshot: true              ← 画面構造取得
```

screenshot は **必ず** wait_for {idle:true} の後に。アニメ中だと半端な絵が取れる。

### B. 「フォーム入力して送信」

```
scenario:
  - tap: {id: input-field}      ← focus を当てる
  - input_text: {focused: true, text: "メールアドレス"}
  - tap: {id: submit-button}
  - wait_for: {text: "送信完了"}
  - assert: {screen: "ThankYouScreen"}
```

### C. 「人間が annotation 残してた」

```
1. get_annotations →  [{bounds:[50,200,100,80], note:"ここにロックボタン"}]
2. 該当画面に遷移
3. その bounds 周辺の Widget を find_elements で探す
4. 注釈の意図に従って実装
5. baseline_diff で視覚変化を確認
6. 完了したら delete_annotation {id: 0} で消す
```

### D-native-caveats. Android OS の制約まとめ ★v1.8.2★

`KumaOverlay` でも回避できない Android OS / OEM レイヤの制約:

| 制約 | 影響 | 対処 |
|------|------|------|
| `POST_NOTIFICATIONS` (API 33+) | FG service の通知が出ない | v1.8.2 で `KumaOverlay.requestNotificationPermission()` 追加。`start()` 前に必ず取る |
| Background からの FG service 起動禁止 (API 31+) | アプリが非フォアグラウンド時に `start()` 不可 | フォアグラウンドから起動する。Boot Receiver 自動起動は別 path 必要 |
| OEM 自動起動制限 (Xiaomi/OPPO/Huawei/Honor) | アプリ kill 後の再起動が独自設定で制限 | Android API では取得不可。アプリ側でデバイス検知 → 案内表示 |
| `FLAG_SECURE` のアプリ上に overlay 出せない | 銀行アプリ / Netflix / DRM コンテンツ上に表示されない | 仕様、対処不可。CommandCRAFT (Minecraft) は問題なし |
| Google Play 審査 | `SYSTEM_ALERT_WINDOW` 使用アプリは詳細説明必須、規則違反でリジェクト | アプリ側責務、SDK 範囲外 |

`KumaOverlay` v1.8.3 で対応済みの **移動の罠**:
- 高 DPI ズレ → `Size`/`Offset` はすべて **論理 dp** で受ける (内部で density 自動変換)
- 画面外行きでバブル取り戻せない → `autoClampOnRotation: true` (default) で
  画面回転時に自動 clamp、手動でも `KumaOverlay.clampToScreen()` 可能
- `start(draggable: true)` と `KumaOverlayBubble.onDragDelta` の併用 → どちらか
  一方のみ。推奨は `KumaOverlayBubble` (Flutter 側、カスタマイズ性高い)

### D-native. 「フローティング自体を flutter_claude_dev で完結させたい」 ★v1.8★

`flutter_overlay_window` の代わりに **`KumaOverlay`** を使う (自前 Kotlin plugin)。

```dart
// 1. permission
if (!await KumaOverlay.hasPermission()) {
  await KumaOverlay.requestPermission();
}

// 2. 起動 (overlay engine + FG service + WindowManager)
await KumaOverlay.start(
  entryPoint: 'overlayMain',
  size: const Size(64, 64),
  position: const Offset(100, 200),
);

// 3. リサイズ (KumaOverlayPanel の onSizeRequested で呼ぶ)
await KumaOverlay.resize(const Size(320, 480));

// 4. 画面回転 listen
KumaOverlay.orientationStream.listen((o) { ... });

// 5. 停止
await KumaOverlay.stop();
```

flutter_overlay_window の構造バグ (shareData 死亡 / orientation 弱) なし。
`KumaOverlayBridge` (v1.5) と組み合わせれば overlay→main 通信も無問題。

### D-bridge. 「オーバーレイ → メイン engine にイベント送りたい (state 共有)」 ★v1.5★

`flutter_overlay_window` 0.5.0 の `shareData` / `overlayListener` は
overlay→main 方向が構造バグで死んでる (overlay engine の onAttachedToEngine が
WindowSetup.messenger を上書きしてループバック)。

これを回避するため **`KumaOverlayBridge`** を使う。両 engine がそれぞれ
立てる DevServer を仲介役に HTTP/WebSocket で通信する。flutter_overlay_window
の bridge には依存しない。

**メイン engine (port 8765) でハンドラ登録:**
```dart
KumaOverlayBridge.instance.listen('overlay-to-main', (payload) async {
  final cmd = payload['cmd'] as String;
  await ServerCubit.instance.sendCommand(cmd);
  return {'ok': true};
});
```

**オーバーレイ engine (port 8767) から send:**
```dart
final result = await KumaOverlayBridge.instance.send(
  targetPort: 8765,
  channel: 'overlay-to-main',
  payload: {'cmd': 'fly'},
);
```

**継続イベント (overlay の bubble 座標を main にストリーム):**
```dart
// overlay 側
KumaOverlayBridge.instance.publish('bubble-pos', {'x': 100, 'y': 200});

// main 側
KumaOverlayBridge.instance.subscribe(
  targetPort: 8767, channel: 'bubble-pos',
).listen((event) => ...);
```

副次効果: 全ての bridge 通信は DevLogger に乗るので、`curl /logs?last=50`
で「何が来た / 何を送った」が両 engine で完全に追える。
flutter_overlay_window の bridge と違って **デバッグが激ラク**。

### D-overlay. 「フローティング / オーバーレイアプリの中身を見たい」

`flutter_overlay_window` 等は **別の FlutterEngine** で描画される。
flutter_claude_dev はデフォではメイン engine しか観測できない (port 8765)。
オーバーレイ側も観測したいなら、オーバーレイ entry point でも init する:

```dart
@pragma('vm:entry-point')
void overlayMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  await FlutterClaudeDev.init(
    appName: 'commandcraft-overlay',  // ← pubspec.name に suffix で命名
    port: 8767,                        // ← メインと別 port
  );
  runApp(const OverlayApp());
}
```

v1.4.5 以降の `session_briefing.sh` は `pubspec.name` と `<pubspec.name>-*`
で始まる app を全部 hit するので、両方の DevServer が briefing に並ぶ。

それぞれの DevServer を叩く時:
```bash
curl http://127.0.0.1:8766/snapshot   # メイン engine
curl http://127.0.0.1:8767/snapshot   # オーバーレイ engine
```

OS レベル (= Flutter の外側まで) のスクショは `screenshot_device` (v1.4.4) で。

### D. 「ホットリロードしたい」

```
mcp call hot_reload
```

ただし **`flutter run -d <device>` でアプリを起動してる時のみ** 動く。
`adb install apk` で立てたアプリには Kernel daemon が居ないので失敗する
（"Error while starting Kernel isolate task" が返る）。失敗したら
`restart_app` で hard restart に切り替え。

## アンチパターン集

| やりがち | 直すべき |
|------|------|
| `adb shell screencap → adb pull` | `mcp screenshot`（10倍速い、PNG返却） |
| `adb shell input tap` | `mcp gesture {type:"tap"}` or `mcp tap` |
| `logcat` で頑張る | `mcp logs {tag:"AI"}` |
| `Future.delayed(Duration(seconds:5))` | `wait_for {idle:true}` or `wait_for {text:...}` |
| 「動いたっぽいから OK」 | `assert` で機械判定する |
| エラー黙殺 | `get_incidents` で確認 |
| README を見ずに API 探検 | この AGENTS.md と `health` 叩け |
| Navigator.push 後に裏画面の id を叩く | v1.4 で `wasHiddenAtInvoke: true` が返る。`/snapshot` の `registeredActions` を信じろ |
| NavigationBar の各タブを自前 Row に置換 | `KumaNavigationBar` を使う (v1.4)、見た目維持で id 付く |
| フローティングアプリで `screenshot` 使う | Flutter 内しか撮れない。`screenshot_device` (v1.4.4) で OS レベル取得 |
| バブルのドラッグを `GestureDetector` で自作 | `KumaOverlayBubble` (v1.6) を使う。multi-touch 暴れない |
| バブル↔パネル切替を手書きで | `KumaOverlayPanel` (v1.6)、AnimatedSize + onSizeRequested |
| `hot_reload` で 1 engine しか reload しない | `hot_reload_all` (v1.6)、両 engine 同時 |
| `/health` `/actions` `/incidents` を engine ごとに別 curl | `overlay_status` (v1.6)、1 コールで全部 |

## IDE デバッガ接続 (overlay engine 含む) — v1.7

普通の `flutter run` だと VS Code が自動 attach するのはメイン engine だけ。
オーバーレイ engine 等の **追加 isolate** を IDE デバッガ (breakpoint /
step / call stack) で見たい場合は:

```
mcp call flutter-claude-dev/devtools_urls
```

→ 各 engine 用の DevTools URL が返る:
```json
{
  "engines": [
    { "port": 8765, "app": "commandcraft",
      "devtoolsUrl": "https://flutter-devtools.web.app/?uri=ws://..." },
    { "port": 8767, "app": "commandcraft-overlay",
      "devtoolsUrl": "https://flutter-devtools.web.app/?uri=ws://..." }
  ]
}
```

各 URL を Mac のブラウザで開けば、それぞれの engine に **Widget Inspector /
Timeline / Memory / Logging / Network** タブが全部使える。adb forward も
自動で貼られる。

## ネイティブクラッシュ — v1.7

Dart の `FlutterError.onError` は **Dart 越えのクラッシュは捕捉できない**。
SIGSEGV / Java RuntimeException / OOM kill 等は `/incidents` に出ない。

そういう時は:

```
mcp call flutter-claude-dev/native_incidents
```

→ `adb logcat -b crash` + main buffer から FATAL を抽出して block 化:

```json
{
  "incidents": [
    { "type": "java", "headline": "FATAL EXCEPTION: main",
      "raw": "...AndroidRuntime: FATAL EXCEPTION...Caused by..." },
    { "type": "native", "headline": "Fatal signal 11 (SIGSEGV)...",
      "raw": "..." },
    { "type": "tombstone", "headline": "*** *** *** *** ***",
      "raw": "..." }
  ]
}
```

type の意味:
- `java` — AndroidRuntime FATAL EXCEPTION (Java/Kotlin 側例外)
- `native` — Fatal signal 11 等の C++ クラッシュ
- `tombstone` — `/data/tombstones/` 同等の native crash full trace

## 困ったときの最終手段

1. **`mcp call flutter-claude-dev/health`** — まず疎通確認
2. **`mcp call flutter-claude-dev/recommend_next`** — **「次にやるべき TOP 3」を返す proactive アドバイザー** (v1.2 追加)
3. **`mcp call flutter-claude-dev/usage_stats`** — 自分が使ってない機能をチェック (v1.2 追加)
4. **`/help` エンドポイント (GET)** — 全機能と使い分けが返る
5. **Dashboard を開く** — `http://127.0.0.1:8765/` でブラウザ可視化
6. **AGENTS.md を再読** — それがこのファイル

## セッション初動チェックリスト (推奨フロー)

```
mcp call flutter-claude-dev/health           ← 疎通確認 (必須)
mcp call flutter-claude-dev/get_annotations  ← 人間の絵指示確認 (必ず)
mcp call flutter-claude-dev/get_incidents    ← 過去クラッシュ確認
mcp call flutter-claude-dev/recommend_next   ← 状況把握 + 次推奨 (v1.2)
```

この 4 つを叩けば、状況を 99% 把握できる。
