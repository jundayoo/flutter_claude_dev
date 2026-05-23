# Changelog

すべて Semantic Versioning ベース。

## 1.8.9 — パネル展開時のスクロール / TextField 死亡を修正

v1.8.8 で native drag handler の `onTouch` が `return true` で **全 touch
event を吸う** ように変えた結果、パネル内部の ScrollView / TextField /
ボタン等が動かなくなる重大バグ発覚。CommandCRAFT で「横画面でパネル内
スクロールできない」報告。

### Fixed
- **`KumaOverlay.setDraggable(bool)`** API 追加。native drag handler を
  動的に on/off できる。
- **`KumaOverlayPanel.autoDraggable`** (default `true`) で、state 切替時に
  **collapsed のみ draggable 有効**、expanded では無効化。
- これでパネル展開中は touch event が通常通り Flutter に届く
  = ScrollView / TextField / 内部ボタン全部動く。

### Default `true` の理由
書き忘れによる「パネル内 UI 全死亡」が即体感バグなため、明示 opt-out
しない限り常に整合させる。

### CommandCRAFT 側の対応
`KumaOverlayPanel` を使ってる限り、コード変更不要。flutter run で
v1.8.9 反映 → 自動的にパネル内スクロール等が動くようになる。

`KumaOverlayPanel` を使わず自前で切替してる場合:
```dart
// expand
ctrl.expand();
await KumaOverlay.setDraggable(false);  // 内部 event を Flutter に流す
await KumaOverlay.setFocusable(true);   // IME / コピペ用
await KumaOverlay.resize(Size.infinite);

// collapse
ctrl.collapse();
await KumaOverlay.setDraggable(true);   // バブルドラッグ復活
await KumaOverlay.setFocusable(false);
await KumaOverlay.resize(const Size(64, 64));
```

## 1.8.8 — バブル drag を native 完結に (フィードバックループ解消)

CommandCRAFT 側 Claude の正確な分析: `KumaOverlayBubble._onPointerMove` で
使う `PointerEvent.position` は **FlutterView 内座標**。`KumaOverlay.moveTo`
で view が動くと pointer の見かけ位置が逆シフトし、計算上の delta が
打ち消し合う = **フィードバックループ**で「指の半分しか動かない」
「resize 直後はジャンプ・振動」が発生。

Dart 側でいくら工夫しても `moveTo` が async (MethodChannel 経由) なので
view 移動 timing をコントロールできず破綻。

### Fixed
Native 側 (`OverlayDragHandler`) で **drag + tap + longPress を全部完結**
させる方式に変更:
- `MotionEvent.rawX/rawY` は OS screen 絶対座標 = Window 移動と独立
- フィードバックループが構造的に発生しない
- tap / longPress も native side で判定 (threshold + timer)
- 各 event は Plugin → Dart の MethodChannel で push

### Added — Dart 側
- **`KumaOverlay.bubbleEvents`** Stream:
  - `tap` / `longPress` / `dragStart` / `dragMove` / `dragEnd`
  - `rawX, rawY` は OS 絶対座標 (px)
- **`KumaOverlayBubble.useNativeDrag`** (default `true`):
  - true: native event を listen して callback 発火、Flutter Listener 無し
  - false: legacy Flutter Listener モード (非推奨、フィードバックループあり)

### Changed
- `KumaOverlayBubble.onDragDelta` は native mode では **呼ばれない**
  (互換のため残置するが効果なし)
- Drag 中の位置追従は **native 側で自動更新** (Dart は何もしなくていい)

### CommandCRAFT 側の移行
```dart
// 1. start() に draggable: true を必ず指定
await KumaOverlay.start(
  entryPoint: 'overlayMain',
  size: const Size(64, 64),
  position: const Offset(100, 200),
  draggable: true,  // ← native drag handler を有効化
);

// 2. KumaOverlayBubble は useNativeDrag が default true なので変更不要
KumaOverlayBubble(
  id: 'bubble',
  label: 'バブル',
  onTap: () => panelCtrl.toggle(),
  onLongPress: () => /* メニュー */,
  // onDragDelta は削除して OK (native mode で呼ばれない)
  child: Container(...),
)
```

### Why
これで「resize / collapse / 連続 drag」全部のケースで構造的に正しい挙動。
flutter_overlay_window が同様のアプローチを取っていた (= native MotionEvent
直接処理) のは、これ以外に解決手段がないため。flutter_claude_dev で初めて
**「Flutter overlay の drag 問題」を構造解消した SDK** になる。

## 1.8.7 — landscape で MATCH_PARENT Window が追従しない問題を修正

CommandCRAFT で「縦はフルスクリーンになるが横はならない」報告。

### 原因
`WindowManager.LayoutParams.MATCH_PARENT` (-1) は本来「画面全体に追従」だが、
`FLAG_LAYOUT_NO_LIMITS` と組み合わせると WindowManager の sizing 計算が
画面回転で自動更新されないケースがある。Window は内部で portrait 時の
サイズを保持したまま「形として MATCH_PARENT だが解決サイズが旧 portrait」
になる。

### Fixed
`onConfigurationChanged` で **無条件に `updateViewLayout` を再投** するように
変更。これで Window を新しい画面サイズに reflow させる:
```kotlin
override fun onConfigurationChanged(newConfig: Configuration) {
    super.onConfigurationChanged(newConfig)
    ...
    flutterView?.post {
        wm.updateViewLayout(view, params)  // ← 新規追加
        if (autoClampOnRotation) clampToScreen()
    }
}
```

### Verification
landscape にすると Window が画面全体 (例: 2520x1080) に追従する。
`adb shell dumpsys window windows | grep -A 2 commandcraft` で
mAttrs の幅高さが画面サイズと一致することで確認。

## 1.8.6 — overlay engine への `GeneratedPluginRegistrant` 自動 attach (重要修正)

v1.8.5 の `autoResizeOverlay` が**実は overlay engine 側で動いていなかった**
構造バグを発見・修正。

### 根本原因
通常の Flutter アプリは `FlutterActivity` 内部で
`GeneratedPluginRegistrant.registerWith(engine)` が呼ばれて、
すべての Plugin が MethodChannel に attach される。
しかし新規 `FlutterEngine` (overlay engine 等) では誰も呼ばないため、
**MethodChannel ベースの plugin (`KumaOverlay` を含む) が一切利用不可**になる。
overlay 側から `KumaOverlay.resize()` を呼んでも no-op で黙殺。

これは `flutter_overlay_window` でも同じ罠を踏みやすい既知問題。

### Fixed
`KumaOverlayService.kt` の `FlutterEngine` 生成直後に、
**reflection 経由で `GeneratedPluginRegistrant.registerWith(engine)`** を
明示呼出。これで overlay engine からも MethodChannel 系 plugin が動く:
```kotlin
val registrantClass = Class.forName(
    "io.flutter.plugins.GeneratedPluginRegistrant"
)
val registerMethod = registrantClass.getMethod(
    "registerWith", FlutterEngine::class.java
)
registerMethod.invoke(null, engine)
```

### 確認方法
ビルド後、`adb logcat -d "KumaOverlay:I"` で:
```
KumaOverlay: GeneratedPluginRegistrant.registerWith(overlayEngine) OK
```
が出れば成功。これで `KumaOverlay.resize()` が overlay 側でも効くようになる
= v1.8.5 の `autoResizeOverlay` も**本当に**動く。

### Note
これが動かないと:
- `KumaOverlay.resize/moveTo/setFocusable/...` 全部 overlay engine 側で no-op
- `KumaOverlayPanel.autoResizeOverlay` が静かに失敗
- 「flutter_overlay_window と何も変わらない」と感じる挙動になる

### Reflection を使う理由
`GeneratedPluginRegistrant` はアプリのビルド時にアプリ側で生成される
クラスで、plugin 自身からは直接 import できない (アプリ依存の存在)。
reflection で「もしあれば呼ぶ」が標準パターン。

## 1.8.5 — `KumaOverlayPanel.autoResizeOverlay` で構造修正

CommandCRAFT の dumpsys で発覚:
```
mAttrs={(367,1207)(1078x2520) ty=APPLICATION_OVERLAY ...
```
Flutter widget が collapsed (バブル) なのに **Window はフルスクリーンのまま**。
= `KumaOverlayPanel.onSizeRequested` 接続漏れで `KumaOverlay.resize()` が
呼ばれず、Window と Flutter tree のサイズが乖離。これでドラッグすると
**Window 全体が動く** (= バブルが画面外にジャンプする現象)。

### Fixed
- `KumaOverlayPanel` に **`autoResizeOverlay: bool`** (default `true`) を追加
  - Android で動いてる時、state 切替時に `KumaOverlay.resize(targetSize)`
    を **自動で呼ぶ**
  - `onSizeRequested` も並行で呼ぶので、両方使ってもいい
  - default true なので CommandCRAFT 側のコード変更不要

### Why default true
書き忘れによる「Window と widget サイズ乖離」が即重バグ
(ドラッグ完全に壊れる) なため、明示的に opt-out しない限り常に整合させる。

### Workaround for non-Panel users
`KumaOverlayPanel` を使わず自前で切替してる場合は、明示的に呼ぶ:
```dart
// expand
ctrl.expand();
await KumaOverlay.resize(Size.infinite);

// collapse
ctrl.collapse();
await KumaOverlay.resize(const Size(64, 64));
```

## 1.8.4 — `Size.infinite` でフルスクリーン Window

CommandCRAFT で報告された「フルスクリーンパネルが画面とズレる」問題を
構造解消。原因は Dart 側で `KumaOverlay.resize()` を呼ばずに Window サイズが
バブル時のまま (= 64x64dp) 残り、`FLAG_LAYOUT_NO_LIMITS` で widget だけが
外にはみ出して描画され、見た目はパネルだが「物理 Window 範囲」が小さい状態。

### Added
- **`Size.infinite` 対応**: `KumaOverlay.start(size: Size.infinite)` /
  `KumaOverlay.resize(Size.infinite)` で **画面全体 (MATCH_PARENT)** Window に
  なる。Status bar / nav bar 含む完全フルスクリーン。
- 個別軸 infinite も可: `Size(double.infinity, 200)` → 幅だけ画面全体、高さ 200dp
- 内部実装: Dart で `isInfinite` を `-2` センチネルに変換 → Kotlin で
  `WindowManager.LayoutParams.MATCH_PARENT` (-1) に置換

### Why
- パネル展開時に明示 size 計算しなくてよくなる (`screenMetrics()` 取得不要)
- density 違いで微妙にズレることもない (OS が画面に fit)
- ステータスバー/ナビバー含むかどうか考えなくていい

### Recommended usage
```dart
// バブル → パネル (フルスクリーン)
KumaOverlayPanel(
  collapsedSize: const Size(64, 64),
  expandedSize: Size.infinite,
  onSizeRequested: KumaOverlay.resize,
  ...
)
```

または手動切替:
```dart
await KumaOverlay.resize(Size.infinite);   // 展開
await KumaOverlay.resize(const Size(64, 64)); // バブルに戻す
```

## 1.8.3 — バブル移動の 3 つの罠を構造解消

「移動でバグらない」を**構造的に保証**するための補強。

### Fixed
- **高 DPI 端末でのバブル位置ズレ**
  - `KumaOverlay.start()` / `resize()` / `moveTo()` の引数を **論理 dp** として扱うよう変更
  - Plugin 内部 (Kotlin) で `displayMetrics.density` を掛けて物理 pixel に自動変換
  - 結果: Flutter widget と同じ単位で扱える、density 違いを意識しなくていい
- **画面回転でバブルが画面外に消える**
  - `KumaOverlay.start(autoClampOnRotation: true)` (default) で回転時に自動 clamp
  - 内部で `onConfigurationChanged` を hook、新 config 反映後に画面内に押し戻す
- **`start(draggable: true)` と `KumaOverlayBubble.onDragDelta` 同時利用で倍速移動**
  - ドキュメントで明示「どちらか一方」
  - 推奨は `KumaOverlayBubble` (Flutter 側、カスタマイズ性高い)
  - `start()` doccomment に注意書き

### Added
- **`KumaOverlay.clampToScreen()`** — 手動でも呼べる救済 API
- **`KumaOverlay.screenMetrics()`** — 物理/論理サイズ + density 取得
- **`KumaOverlayScreenMetrics`** クラス (logicalSize / physicalSize / density)

### Breaking?
論理 dp への切替は API シグネチャは同じ (`Size` / `Offset` のまま) なので
**呼び出し側コードの変更不要**。ただし、これまで物理 pixel のつもりで値を
渡してた場合は数値が変わる (例: density=3.0 端末で `Size(192, 192)` を
渡していた場合、v1.8.2 までは 192px、v1.8.3 からは 576px 相当の表示)。
実機テスト前のバージョン (v1.8.0-v1.8.2) で運用してた場合は実害なし。

## 1.8.2 — `POST_NOTIFICATIONS` 取得 + OS 制約ドキュメント

Android 13+ (API 33+) で `POST_NOTIFICATIONS` がランタイム permission に
なり、未取得だと FG service の通知が出ない。これを取得するロジックを
plugin に内蔵。

### Added
- **`KumaOverlay.hasNotificationPermission()`**: 取得状態確認
- **`KumaOverlay.requestNotificationPermission()`**: ランタイム取得
  - API 33+: 標準ダイアログ表示
  - API 32 以下: 即 true (permission 不要)
- Kotlin: `PluginRegistry.RequestPermissionsResultListener` 実装

### Dependencies
- `androidx.core:core-ktx:1.13.1` を plugin に追加 (`ContextCompat` / `ActivityCompat` 用)

### 推奨起動シーケンス
```dart
// 1. notification permission (API 33+)
if (!await KumaOverlay.hasNotificationPermission()) {
  await KumaOverlay.requestNotificationPermission();
}
// 2. overlay permission
if (!await KumaOverlay.hasPermission()) {
  await KumaOverlay.requestPermission();
}
// 3. overlay 起動
await KumaOverlay.start(...);
```

### AGENTS.md
- 「Android OS の制約まとめ」セクション追加
  - POST_NOTIFICATIONS / Background FG service / OEM 自動起動 /
    FLAG_SECURE / Google Play 審査
  - 回避できないものは「対処方針」を明記

## 1.8.1 — `KumaOverlay.setFocusable()`: オーバーレイ内でテキストコピー&ペースト

flutter_overlay_window では「パネル内 TextField のテキストをコピーできない」
「キーボードが出ない」「テキスト選択ハンドルが消える」問題があった。
原因は `FLAG_NOT_FOCUSABLE` を常時セットしてるため。

### Added
- **`KumaOverlay.setFocusable(bool)`**: フラグを動的切替
  - `true`: `FLAG_NOT_FOCUSABLE` を外し `FLAG_ALT_FOCUSABLE_IM` を立てる
    → IME 入力 / テキスト選択 / コピー&ペースト / コンテキストメニュー が
    全部動く
  - `false`: `FLAG_NOT_FOCUSABLE` ON、`FLAG_ALT_FOCUSABLE_IM` OFF
    → タッチは pass-through じゃないがフォーカス取らない (バブル時)
- `KumaOverlay.start()` に `focusable` パラメータ追加 (初期値 false)

### 推奨運用
パネル展開で `focusable: true`、バブルに戻すとき `false`:
```dart
KumaOverlayPanel(
  onStateChanged: (expanded) async {
    await KumaOverlay.setFocusable(expanded);
  },
  ...
)
```

これで:
- バブル時: 軽量、下のアプリに干渉しない
- パネル時: TextField でメッセージ入力 → コピペ自在

## 1.8.0 — 自前 Android overlay plugin (`KumaOverlay`)

`flutter_overlay_window` 0.5.0 の構造バグ (shareData 死亡、orientation 弱、
permission UI 不安定) を構造解消するため、**自前 Kotlin plugin** を組み込み。
パッケージを pure Dart → Flutter plugin に格上げ。

### Plugin 化
- `pubspec.yaml` に `flutter.plugin.platforms.android` 追加
- `android/build.gradle` / `android/settings.gradle` / `AndroidManifest.xml`
- 既存依存元 (yurukone / kuma-note) はビルド影響なし — overlay を使わなければ
  追加 permission 設定も不要

### Added — Native (Kotlin)
- **`KumaOverlayPlugin.kt`** — MethodChannel `flutter_claude_dev/overlay`
  - `hasPermission` / `requestPermission` (SYSTEM_ALERT_WINDOW)
  - `start` / `stop` / `resize` / `moveTo` / `isRunning`
  - `onActivityResult` で permission 結果を Dart に返す
  - Service から `onConfigurationChanged` を受けて Dart に通知
- **`KumaOverlayService.kt`** — Foreground Service
  - 別 `FlutterEngine` を生成し、指定 entrypoint で起動
  - `FlutterEngineCache` に登録 (デバッガ attach 可能に)
  - `WindowManager.addView` で overlay view を出す
  - `TYPE_APPLICATION_OVERLAY` + `FLAG_NOT_FOCUSABLE` 等のフラグを正しく組合せ
  - resize/moveTo を `updateViewLayout` 経由で動的に
  - `OverlayDragHandler` (optional) で WindowManager 座標を追従
  - Android 14+ `foregroundServiceType="specialUse"` 対応
- `AndroidManifest.xml` (plugin 側) で Service を宣言

### Added — Dart API (`KumaOverlay`)
```dart
await KumaOverlay.requestPermission();
await KumaOverlay.start(
  entryPoint: 'overlayMain',
  size: Size(64, 64),
  position: Offset(100, 200),
  notificationTitle: 'CommandCRAFT',
);
await KumaOverlay.resize(Size(320, 480));
await KumaOverlay.moveTo(Offset(50, 50));
KumaOverlay.orientationStream.listen((o) => ...); // 1=portrait, 2=landscape
await KumaOverlay.stop();
```

### Setup (使う側のアプリ)
`android/app/src/main/AndroidManifest.xml` に以下を追加:
```xml
<uses-permission android:name="android.permission.SYSTEM_ALERT_WINDOW" />
<uses-permission android:name="android.permission.FOREGROUND_SERVICE" />
<uses-permission android:name="android.permission.FOREGROUND_SERVICE_SPECIAL_USE" />
<uses-permission android:name="android.permission.POST_NOTIFICATIONS" />
```

overlay 側のエントリポイント (lib/main.dart 内、トップレベル関数として):
```dart
@pragma('vm:entry-point')
void overlayMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  await FlutterClaudeDev.init(
    appName: 'commandcraft-overlay',
    port: 8767,
  );
  runApp(const OverlayApp());
}
```

### `flutter_overlay_window` からの移行
| flutter_overlay_window | flutter_claude_dev |
|------------------------|--------------------|
| `FlutterOverlayWindow.isPermissionGranted()` | `KumaOverlay.hasPermission()` |
| `FlutterOverlayWindow.requestPermission()` | `KumaOverlay.requestPermission()` |
| `FlutterOverlayWindow.showOverlay(...)` | `KumaOverlay.start(...)` |
| `FlutterOverlayWindow.resizeOverlay(w, h)` | `KumaOverlay.resize(Size(w, h))` |
| `FlutterOverlayWindow.moveOverlay(pos)` | `KumaOverlay.moveTo(pos)` |
| `FlutterOverlayWindow.closeOverlay()` | `KumaOverlay.stop()` |
| `FlutterOverlayWindow.shareData(...)` (バグ済) | `KumaOverlayBridge.send(...)` (v1.5+) |
| `overlayListener` (バグ済) | `KumaOverlayBridge.listen(...)` (v1.5+) |

flutter_overlay_window への依存を完全に削除可能。pubspec から `flutter_overlay_window`
を抜いてリビルドするだけ。

### Note
v1.8.0 は実機検証ベース。CommandCRAFT で運用しながら v1.8.x で fix する想定。

## 1.7.0 — IDE デバッガ + ネイティブクラッシュ対応 (ラストピース)

「普通の Flutter 並み」評価で残った最後 2 つの差分を埋める。

### Added — MCP tools (2)

**`devtools_urls`**
- 全 engine の VM Service URI を取得
- DevTools 公式 hosted UI (`flutter-devtools.web.app`) の attach URL に変換
- VM Service port の adb forward を自動で貼る
- 返値の `devtoolsUrl` をブラウザで開けば、その engine 専用の
  **Widget Inspector / Timeline / Memory / Logging / Network** タブが全部使える
- オーバーレイ engine 等の追加 isolate も普通の Flutter と同等の
  デバッグ体験になる

**`native_incidents`**
- Dart の `FlutterError.onError` で捕捉できない **Dart 越えのクラッシュ** を取得
- `adb logcat -d -b crash -b main` で AndroidRuntime:E / DEBUG:E / libc:F を pull
- FATAL EXCEPTION / Fatal signal / `*** ***` を境界に block 分割
- type 自動判定 (`java` / `native` / `tombstone`)
- SIGSEGV / OOM kill / Java RuntimeException が `/incidents` に出ない時の
  最終手段

### AGENTS.md
- 「IDE デバッガ接続」セクション追加 (devtools_urls 使い方)
- 「ネイティブクラッシュ」セクション追加 (native_incidents 使い方)

### 「普通の Flutter 並み」評価
| 項目 | v1.6 | v1.7 |
|------|------|------|
| hot reload | ✅ | ✅ |
| screenshot | ✅ | ✅ |
| ログ / state | ✅ | ✅ |
| Dart クラッシュ凍結 | ✅ | ✅ |
| IDE debugger (overlay) | ⚠️ 手順面倒 | ✅ devtools_urls 1 コール |
| ネイティブクラッシュ自動取得 | ❌ | ✅ native_incidents |

これで「普通の Flutter 並み + α (multi-engine bridge / AI 操作 / 過去
incident 凍結 / web Dashboard)」のラインに到達。

## 1.6.0 — Floating-overlay 開発環境フルセット

フローティング表示アプリ (CommandCRAFT 等) の開発体験を構造的に底上げする
大型リリース。4 つの MCP tool + 2 つの widget で「multi-engine 前提の
Flutter 開発」を一級市民にする。

### Added — MCP tools (4)
- **`hot_reload_all`**: port range scan で全 engine 同時 reload。
  メイン + オーバーレイで build/install を 2 回繰り返す苦行から解放。
- **`overlay_status`**: 全 engine の health/actions/incidents/annotations/
  vmService を 1 コールで JSON 集約。新セッション開始時の状況把握用。
- **`engines`**: 軽量 engine 一覧 (port + app + version のみ)。
- **`bridge_call`**: 任意 port の `KumaOverlayBridge` channel に payload 投げて
  応答を見る debug tool。Dart コード書かずに handler を testable に。

### Added — Widgets (2)
- **`KumaOverlayBubble`**:
  - `Listener` で raw pointer event を扱う → multi-touch で暴れない
  - 最初の指 ID だけ追跡、他指は ignore
  - tap / longPress / drag を tap timeout + threshold で正しく切り分け
  - `onDragDelta(dx, dy)` で OS Window 移動責務を呼び出し側に expose
  - `KumaInteractive` 実装 (AI から `tap {id}` で発火可)
- **`KumaOverlayPanel`** + **`KumaOverlayPanelController`**:
  - collapsed ↔ expanded を `AnimatedSize` で滑らかリサイズ
  - `onSizeRequested(Size)` で OS Window リサイズ責務を expose
  - `expand()` / `collapse()` / `toggle()` API
  - `tapToToggle: true` でバブル時タップ自動 expand
  - `KumaInteractive` (AI から `expand` / `collapse` / `toggle` 可)

### Tests
- `KumaOverlayPanelController` の state 遷移 + notify 確認 3 件 / total 28

### AGENTS.md
- アンチパターン表に 4 行追加 (drag 自作 / panel 自作 / 1 engine reload /
  engine 個別 curl)

### Why
CommandCRAFT のような multi-engine app の開発で、これまで:
- 毎回 `flutter build apk && adb install` で 5 秒 × N 回
- バブルのドラッグが multi-touch で暴れる罠を毎度踏む
- パネルサイズ変更のたび手動で WindowManager.LayoutParams 計算
- engine ごとに `curl /health` を打って状態確認
…全部 1 行 wrap / 1 コールで済むようになった。

## 1.5.0 — `KumaOverlayBridge`: cross-engine messaging

CommandCRAFT で報告された **flutter_overlay_window 0.5.0 の overlay→main
bridge 完全死亡バグ**を構造回避する。両 engine が立てる DevServer を仲介役
にして、HTTP/WebSocket で双方向メッセージング。flutter_overlay_window の
shareData/overlayListener には一切依存しない。

### Added
- **`KumaOverlayBridge`** クラス (new):
  - `listen(channel, handler)` — 自 engine 側で request を受け付ける
  - `unlisten(channel)` — handler 解除
  - `send(targetPort, channel, payload)` — 別 engine に 1-shot request/response
  - `publish(channel, payload)` — 自 engine 側で event を発火
  - `subscribe(targetPort, channel)` — 別 engine の publish を Stream で受ける
- **DevServer 新 endpoint**:
  - `POST /bridge/<channel>` — handleIncomingRequest を呼ぶ
  - `WebSocket /bridge/<channel>/ws` — publish stream を購読
- 全 bridge 操作は DevLogger に乗るので `curl /logs?last=50` でデバッグ可能

### Setup
両 engine とも `FlutterClaudeDev.init(port: ...)` を呼んで DevServer を
立てる前提 (v1.4.5 で multi-engine 構造は既に完成済み)。

### Use case
```dart
// メイン engine (port 8765) でハンドラ登録
KumaOverlayBridge.instance.listen('overlay-to-main', (p) async {
  await ServerCubit.instance.sendCommand(p['cmd']);
  return {'ok': true};
});

// オーバーレイ engine (port 8767) から呼ぶ
await KumaOverlayBridge.instance.send(
  targetPort: 8765,
  channel: 'overlay-to-main',
  payload: {'cmd': 'fly'},
);
```

### Tests
5 件追加 (handler 登録 / dispatch / unknown channel error / publish 配信 /
no subscriber)、total 25 tests passing。

### Why it matters
- flutter_overlay_window のバグに依存しない安全な通信路
- 両 engine の通信ログが全部 DevServer に出るので **デバッグが激ラク**
- 副問題 D (別 engine のクラッシュ/ログが見えない) も「両 engine が独立 DevServer
  を持つ」設計のおかげで自然に解消 (overlay 側で `curl 127.0.0.1:8767/logs` 可能)

## 1.4.6 — Dashboard に engine 切替セレクタ

v1.4.5 で session_briefing は multi-engine 対応したが、Web Dashboard は
開いてる port の DevServer しか見えなかった (= オーバーレイ engine の
Dashboard 操作には別タブで `http://127.0.0.1:8767/` を手動で開く必要)。

### Added (dashboard_html)
- ヘッダーに **engine 切替セレクタ** (`<select id="engine-select">`)
  - 起動時 + 10 秒間隔で port 8765-8775 を scan
  - 自分の app 名 prefix と一致 (`<name>` or `<name>-*`) する全 engine を列挙
  - 切替時は `location.href` で対象 port の `/` に redirect
  - 候補が 1 つだけの時はセレクタ自体を非表示
- すべて相対パス fetch なので JS 側の baseUrl 変更は不要
- 既存 CORS 設定 (127.0.0.1:任意 port 許可) で cross-port `/health` も通る

### UX
```
[🧠 flutter_claude_dev]  [commandcraft@8766 (current) ▼]  screen: ...
                          commandcraft@8766 (current)
                          commandcraft-overlay@8767
```

選んだ瞬間にそっちの DevServer のダッシュボードに切り替わる。
フローティング系アプリでメイン UI / オーバーレイ UI を 1 ブラウザ
タブで往復可能。

## 1.4.5 — 複数 DevServer 対応 (multi-engine briefing)

フローティング / オーバーレイ系アプリは `flutter_overlay_window` 等で
**別の FlutterEngine** を立てる。これまで session_briefing は 1 port
1 engine しか見ていなかったため、オーバーレイ側の状態は briefing 不可だった。

### Changed (hooks/session_briefing.sh)
- port range の scan で「pubspec.name と完全一致 OR `<pubspec.name>-*`」
  の全 hit を集める設計に変更
- 各 engine 毎に独立して `/recommend_next` / `/annotations` /
  `/incidents` を取得
- briefing 出力を **engine 別セクション** で並列表示:
  ```
  ### `commandcraft` (port 8766)
  🖊 Pending annotations: 2
  ...
  ### `commandcraft-overlay` (port 8767)
  ⚠ Past incidents: 1
  ...
  ```
- 検出 engine 一覧を冒頭に表示 (`DevServers detected: ...`)

### Setup pattern (AGENTS.md にも記載)
```dart
// main.dart — メイン engine
await FlutterClaudeDev.init(appName: 'commandcraft', port: 8766);

// overlayMain — オーバーレイ engine
@pragma('vm:entry-point')
void overlayMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  await FlutterClaudeDev.init(
    appName: 'commandcraft-overlay',  // suffix で命名
    port: 8767,                        // 別 port
  );
  runApp(const OverlayApp());
}
```

### Why
Claude が 1 セッションでメイン UI とオーバーレイ UI の両方を完全観測できる。
フローティングバブルの状態が「snapshot で取れない / find_elements で見えない」
構造的盲点が解消。

## 1.4.4 — `screenshot_device` MCP tool (フローティングアプリ対応)

CommandCRAFT (フローティング表示アプリ) で発覚した「ダッシュボードに
オーバーレイ部分が映らない」問題への対応。

### 背景
- `screenshot` は Flutter の RenderRepaintBoundary 経由で撮影
- = Flutter view 内しか撮れない
- フローティングアプリ (SYSTEM_ALERT_WINDOW) / システム dialog /
  通知バー / アクセシビリティ UI は Flutter の外側で描画される
  → Flutter からは存在自体見えない

### Added
- **MCP tool `screenshot_device`** (新規 28 番目の tool)
  - Mac 側 Python から `adb exec-out screencap -p` を叩く
  - OS レベルの画面全体を PNG で取得
  - フローティングオーバーレイ / システム dialog / 通知 etc 全部含む
  - 複数デバイス時は `device: "<serial>"` で指定可能
  - adb 不在 / 接続失敗 / timeout は丁寧なエラーメッセージ
- 既存 `screenshot` tool description に LIMITATION を追記:
  「フローティングオーバーレイは含まない、`screenshot_device` を使え」

### AGENTS.md
- アンチパターン表に「フローティングアプリで `screenshot` を使う」追加

### 使い分け
| アプリの種類 | 推奨 |
|------|------|
| 通常の Flutter アプリ | `screenshot` (高速、Flutter context つき) |
| フローティング / オーバーレイ / システム dialog 系 | `screenshot_device` |
| ネイティブクラッシュ直後の画面凍結 | `screenshot_device` (Flutter 死亡時のため) |

## 1.4.3 — Dashboard に Incidents セクション + 過去ログ初期表示

「アプリがクラッシュするのにダッシュボードログにエラーが出ない」
報告の構造解消。

### 背景
ダッシュボードに incident 表示 UI が完全に欠落していた。
- ログは WebSocket `/ws/logs` の **live のみ** = 開く前のエラーは見えない
- IncidentTracker (v0.7) の凍結 snapshot は `/incidents` で取れるが
  ダッシュボードからは表示されない

### Added (dashboard_html)
- 🚨 **Incidents セクション** (右カラム、actions と logs の間)
  - 3 秒間隔で `/incidents` を polling
  - 一覧は新しい順、各行に `#id` / 時刻 / `[tag]` / error 1 行目
  - 行クリックで詳細展開 (アコーディオン):
    - 凍結時スクショ (`/incidents/{id}/screenshot`)
    - error / stackTrace
    - snapshot 概要 (screen, element数, action数)
    - 直近 30 件のログ (時刻 + level + tag + message)
    - state dump (JSON)
  - `clear` ボタンで `/incidents/clear` POST
- 📋 logs セクションを **"live" → "recent + live"** に変更:
  - 初期ロードで `/logs?last=200` を fetch して過去ログを表示
  - その後 WebSocket で live push

### Why it matters
- クラッシュ → ダッシュボード開く → 何が起きたか視覚的に即把握可能 (スクショ付き)
- 過去のエラーログも初回でロードされるので「いつクラッシュしたか」が見える

## 1.4.2 — session_briefing 自動 port 探索 + アプリ名照合

複数アプリ (yurukone / commandcraft 等) を並行開発する時の
「port 衝突」「ユーザーが port を覚えて env var に書く」運用問題を構造解消。

### 変更点
- `hooks/session_briefing.sh` を「app 名ベース自動探索」に書き換え
  - cwd の `pubspec.yaml` から `name:` を抽出
  - port range `8765..8775` (env で可変) を /health で scan
  - レスポンスの `app` フィールドが pubspec name と一致した port を採用
  - `adb forward` も該当 port で自動で貼る
- `FLUTTER_CLAUDE_DEV_PORT` を明示すると探索スキップ (固定 port)
- 新 env var: `FLUTTER_CLAUDE_DEV_PORT_MIN` / `FLUTTER_CLAUDE_DEV_PORT_MAX`
- briefing 出力に「どの app のどの port を見たか」を 1 行追記

### 効果
- アプリ側 main.dart で port を明示する必要が消える (DevServer の自動 fallback と組合せ動作)
- `.claude/settings.json` の env var も基本不要 (v1.3 で書いた env-var-渡し snippet が不要に)
- ユーザーが port を意識しなくていい

### Migration
既存の `.claude/settings.json` に `FLUTTER_CLAUDE_DEV_PORT=8766` を書いていた場合、
**消してよい** (探索の方が正しい port に辿り着く)。明示が必要なケースは「port 範囲外で
固定したい」「探索コストを省きたい」だけ。

## 1.4.1 — KumaAction press feedback animation

yurukone セッションで「KumaAction 化したらタップ時の縮みアニメ
(ScaleOnTap 0.95倍) が消えた」報告。人間向けの触感フィードバックは
KumaAction が標準で持つべき責務、と判断して v1.4.1 で内蔵化。

### Added
- `KumaAction.pressAnimation`: 押下中の縮みアニメ on/off (default `true`)
- `KumaAction.pressedScale`: 押下中のスケール倍率 (default `0.96`)
- `KumaAction.pressAnimationDuration`: 遷移時間 (default 100ms)

### Behavior
- `onTapDown` / `onTapUp` / `onTapCancel` / `onLongPressStart` /
  `onLongPressEnd` をフックして `AnimatedScale` で滑らかに切替
- 外側で自前のスケールアニメを持つ場合は `pressAnimation: false`
- AI 経由 invoke ではアニメは走らない (どうせ見えないため)

### Why default true
ScaleOnTap 相当のフィードバックは「タップしたかどうか」のヒューマン
インタラクションを支える基本中の基本。「KumaAction にしたら見た目が
退化した」を防ぐためデフォを true に。

## 1.4.0 — Route-aware visibility + KumaNavigationBar

「裏画面の id が叩けてしまう」「NavigationBar の見た目を維持しつつ id 化したい」
の 2 つを同時に解決。

### Added
- **Route-aware ActionRegistry**: 各 KumaInteractive を `Route` と紐付け。
  - `register(KumaInteractive a, {Route<dynamic>? route})`
  - `all({bool visibleOnly = false})`: 現在 active な Route 上の要素のみ返す
  - `countVisible()`: 表示中の数
  - `isVisible(String id)`: 個別判定
  - 各 Kuma* widget の `didChangeDependencies` で `ModalRoute.of(context)` を取って自動更新
- **`/snapshot`**: `registeredActions` をデフォで visible のみに絞る (`hiddenActionCount` で隠れ数を併記)。
  - `?all=true` で全件 (debug 用)
- **`/actions`**: 同上、`?all=true` で全件取得可能
- **`/action` invoke**: 裏画面の id を叩いた時 `wasHiddenAtInvoke: true` と hint を返す (ブロックはしない)
- **`KumaNavigationBar` + `KumaNavDestination`** (新規 widget):
  - Material 3 の `NavigationBar` を見た目そのままラップ
  - 各タブを `KumaInteractive` として登録 (`tap {id: 'tab-...'}` 経由で切替可能)
  - 各タブの bounds は NavigationBar 全体幅を等分して算出
  - 例:
    ```dart
    KumaNavigationBar(
      selectedIndex: _index,
      onDestinationSelected: (i) => setState(() => _index = i),
      destinations: [
        KumaNavDestination(id: 'tab-feed', label: 'フィード', icon: Icon(Icons.home)),
        // ...
      ],
    )
    ```

### Fixed
- Navigator.push 後、裏画面に残った `KumaAction` が `tap {id: ...}` で
  当たってしまう問題 (yurukone で発覚した v1.3 までの既知バグ)

### Tests
- ActionRegistry の Route フィルタテスト 4 件を追加 (total 20)

## 1.3.0 — SessionStart auto-trigger (anti-forgetting reinforcement v3)

「機能を呼ぶの自体を忘れる」を構造的に解決。v1.2 で `recommend_next` を
追加したが、AI が「そもそも呼ぶ」習慣がないと使われない問題があった。
v1.3 では **セッション開始時に hook が自動で叩いて結果を context に inject**
することで、AI が「呼ぶ呼ばない」を判断する必要すらなくす。

### Added
- `hooks/session_briefing.sh`: SessionStart hook 用 shell スクリプト
  - `/health` 疎通確認 (NG なら silent skip)
  - `/recommend_next` + `/annotations` + `/incidents` を叩く
  - 整形済み briefing を stdout に出力 → Claude のコンテキストに inject される
  - 「何も保留無し」の時は **何も出力しない**（ノイズゼロ設計）
  - 失敗は飲み込む (`set +e` + 必ず `exit 0`)、アプリ起動を阻害しない

### Setup
アプリの `.claude/settings.json` に追加 (詳細は `hooks/README.md`):
```json
{
  "hooks": {
    "SessionStart": [{
      "matcher": "startup|resume",
      "hooks": [{
        "type": "command",
        "command": "bash /path/to/flutter_claude_dev/hooks/session_briefing.sh",
        "timeout": 10
      }]
    }]
  }
}
```

kuma-note / yurukone は既にこの設定を入れた状態で commit 済み
(両 repo の `.claude/settings.json` を参照)。

### 完成形: 5 層防御
1. AGENTS.md (auto-load)
2. MCP tool descriptions
3. API デフォルト挙動 (after / suggestedGesture)
4. `recommend_next` / `usage_stats` (v1.2 proactive)
5. **SessionStart hook auto-trigger (v1.3 ← AI が呼ばなくても勝手に走る)**

これで「AI が機能を忘れる」確率は 2-3% 程度まで下がる想定。

### 環境変数
- `FLUTTER_CLAUDE_DEV_PORT` (default 8765)
- `FLUTTER_CLAUDE_DEV_SKIP=1` で hook 完全 skip

## 1.2.0 — proactive hint system (anti-forgetting reinforcement v2)

「機能を全部把握できないかも」を構造的に解決する追加。
v0.8 の「忘れさせない 3 層防御」が読まれる/受動型だったのに対し、
こちらは **AI の使用パターンを観察して能動的にサジェストする**。

### Added
- `UsageTracker` — 全 API 呼び出しを軽量にリングバッファで記録 (500 件)
- `GET /recommend_next` — 状況を見て「次にやるべき TOP 3」をルールベースで返す
  - 未読 annotation (人間の指示) → highest priority
  - 未確認 incident → highest priority
  - screenshot 多すぎ + snapshot 0 → 「画面把握不足」を指摘
  - tap バラ + scenario 0 → 「scenario でまとめろ」
  - baseline 系 0 → 「視覚回帰未活用」
- `GET /usage_stats` — top-used + never-used 機能リスト
- MCP tools `recommend_next` / `usage_stats` を追加 (計 27 tools)

### Usage
```bash
# 困った時、新セッション開始時に呼ぶ
mcp call flutter-claude-dev/recommend_next
→ TOP 3 が priority 付きで返る

# セッション中盤の自己 audit
mcp call flutter-claude-dev/usage_stats
→ 「baseline 系まだ未使用」みたいなリマインダー
```

## 1.1.0 — Kuma widget collection promoted

kuma_note のローカル実装だった **Kuma* widget 群** を本体パッケージに昇格。
複数アプリで再利用可能になり、KumaInteractive の手書きボイラープレートが
1 行 wrap で済むようになった。

### Added (新規 export)
- `KumaAction`: タップ可能ボタン (1 行 wrap で AI から見える)
- `KumaCell`: 状態を持つタップ可能要素 (グリッドのセル等)
- `KumaInput`: テキスト入力 (AI が `{text: "..."}` で値設定可)
- `KumaPicker`: 選択肢から 1 つ選ぶ要素
- `KumaSlider`: 連続値操作 (BPM, Volume 等)
- `KumaToggle`: ON/OFF 切り替え

### Migration
- `kuma_note/lib/core/widgets/kuma_*.dart` を削除済
- 16 ファイルの import を一括で `package:flutter_claude_dev/flutter_claude_dev.dart`
  に書き換え
- ビルド・実行に影響なし

### 使い方
```dart
// Before (KumaInteractive 手書き 30 行)
class _MyButtonState extends State<MyButton> implements KumaInteractive { ... }

// After (1 行 wrap)
KumaAction(
  id: 'submit',
  label: '送信',
  onTap: _submit,
  child: ElevatedButton(...),
)
```

## 1.0.0

v0.9 から内容変更なし。テスト + example + ドキュメントを揃え、`pub.dev` 公開可能水準に到達したマイルストーンとして 1.0 リリース。

- 16 unit tests 全パス
- `example/` フル動作アプリ
- README / CHANGELOG / LICENSE 整備
- `analyze` clean

## 0.9.0 — anti-review-finding

v0.8 への code review で指摘された全項目を解消。

### Breaking
- `KumaStateObserver` が本体パッケージから消えた。Riverpod ユーザーは新規 sibling パッケージ **`flutter_claude_dev_riverpod`** を依存に追加。
- `FlutterClaudeDev.init` の `attachStateObserver: bool` → `stateObserver: StateObserverBridge?`。

### Added
- **`FlutterClaudeDev.init(appName, appVersion, ...)`**: 散らばっていたセットアップを 1 行に統合。
- `IncidentTracker.flush()`: scenario の `newIncidents` race を解消。
- `action` レスポンスに `newIncidents` 追加 (scenario と一貫)。
- `screenshot` に `addPostFrameCallback` 持ち越し。
- `AnnotationStore.add` 入力検証 (shape allow-list / bounds / note size / path 長さ)。
- `BaselineStore.diffAsync()`: pixel-walk を別 isolate で。
- `StateObserverBridge` 抽象 (Riverpod 以外も実装可能)。
- 公式 `example/` (最小デモアプリ)。
- 公式 `test/` (16 unit tests)。

### Fixed
- `/health` `/help` のハードコード `'kuma_note'` 撤廃。
- CORS `*` → localhost / 127.0.0.1 / null の allow-list。
- `GestureSimulator` doc を「logical pixel」に修正。

### Removed
- `flutter_riverpod` を必須依存から削除。

## 0.8.0 — anti-forgetting reinforcement

AI が 25 tools を使い忘れない 3 層防御。

### Added
- `AGENTS.md` (Claude Code が auto-load)。
- `GET /help` (機械可読 cheatsheet)。
- MCP tool description に BEST PRACTICE 注記。
- API 自体がベストプラクティスを強制:
  - `screenshot` デフォで idle 待ち
  - `action` レスポンスに `after` 自動同梱
  - `scenario` 終了時に新規 Incident `newIncidents` 同梱
  - `find_elements` レスポンスに `suggestedGesture`

## 0.7.0 — smart-loop & visual-feedback

7 新機能 + MCP 14 新 tools (計 25)。

### Added
- `POST /wait_for` (text/type/id/idle で賢く待つ)
- `POST /input` (TextField 直接書き込み)
- `POST /restart-app` + MCP `restart_app` (adb 経由 hard)
- scenario `{assert: {...}}` step
- `find` の `intent` + `near`
- `POST /annotations` (人間→AI 視覚指示)
- `POST /baseline/save` + `GET /baseline/diff`
- `GET /incidents` (FlutterError 自動凍結)

## 0.6.1 — MCP tools polish

- `tree` tool 追加 / scenario の description 詳細化

## 0.6.0 — web dashboard

- `GET /` で単一ファイル HTML/JS のダッシュボード。

## 0.5.1 — MCP hot_reload + gesture

- MCP `hot_reload` (adb forward + VM Service reloadSources)
- MCP `gesture`

## 0.5.0 — automation

- `DevLogger.attachErrorHandlers()` で全例外フック
- `GET /vm-service` で Dart VM Service URI 露出
- `WebSocket /ws/logs` 追加

## 0.4.0 — MCP server

- `mcp/server.py` (Python MCP server, 11 tools)
- Claude Code に `claude mcp add` で登録可能

## 0.3.0 — gesture & scenario

- `POST /gesture`: tap / double_tap / long_press / swipe / drag
- `POST /scenario`: 複数 step 順次実行

## 0.2.0 — observation

- `GET /screenshot` (adb 不要)
- `GET /snapshot` (軽量 UI フラットリスト)
- `GET /state` (Provider 値)
- `KumaRoot` helper

## 0.1.0 — initial

- DevServer / ActionRegistry / KumaInteractive / DevLogger / DevInspector を切り出し
- GitHub 初プッシュ
