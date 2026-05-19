# flutter_claude_dev — ロードマップ

## ビジョン

**「Claude と一緒に Flutter アプリを開発するための最強の道具箱」**

くまノートで生まれた DevServer の概念を磨き上げ、どの Flutter プロジェクトでも
1 行依存で `Day1 から AI 主導開発` が動く状態を作る。

完成形 (v1.0) では、以下が実現される:

- AI が Flutter 実機の **全状態を観測** (スクショ / UI ツリー / Provider 状態 / ログ)
- AI が Flutter 実機を **完全操作** (tap / swipe / 入力 / シナリオ)
- AI が **MCP 経由で接続** (Claude Code から自然に呼べる)
- AI が **失敗→ロールバック→再試行** を自律的に回せる
- 開発ループは「コード書く→AI が実機テスト→スクショ確認→修正」の 30 秒サイクル

---

## バージョン計画

### v0.1.0 [✅ 完了]
- DevServer (HTTP :8765)
- ActionRegistry + KumaInteractive
- DevLogger / DevInspector
- 各種 Kuma* Widget (action / slider / cell / input / toggle / picker)

### v0.2.0 — 観測力強化
- [ ] **`GET /screenshot`** — Flutter 内部から PNG 取得 (adb 不要)
- [ ] **`GET /snapshot`** — 全 Widget の bounds / label / state を JSON
- [ ] **`GET /state`** — 全 Riverpod Provider の現在値 dump
- [ ] **`GET /widget-tree`** — 画面全体の Widget 階層
- ねらい: AI が「画面に何があるか」を 1 リクエストで完全把握

### v0.3.0 — 操作力強化
- [ ] **ジェスチャ拡張** — swipe / drag / pinch / long press / double tap
- [ ] **`POST /scenario`** — JSON でフロー記述、順次実行
- [ ] **マクロ録画** — 人間操作 → スクリプト化 → リプレイ
- [ ] **複合 action params** — `{"action":"tap","at":{"x":100,"y":200}}` 座標直指定
- ねらい: AI が「テストフロー丸ごと」を実行できる

### v0.4.0 — AI 連携
- [ ] **MCP サーバ化** — Claude Code から `mcp call` で接続
- [ ] **`GET /context`** — スクショ + UI ツリー + 直近ログを 1 レスポンスで
- [ ] **意味的検索** — 「右上の赤いボタン」みたいなクエリ解決
- [ ] **複数アプリ統合** — 1 MCP サーバで複数の Flutter アプリ管理
- ねらい: AI ↔ Flutter の対話が「自然言語的」になる

### v0.5.0 — 自動化
- [ ] **ホットリロード API** — `POST /hot-reload` で即反映
- [ ] **エラー自動収集** — FlutterError onError をログに自動連携
- [ ] **WebSocket イベント push** — 状態変化を realtime stream
- [ ] **ビルド完了 webhook** — ビルド/install 完了通知
- ねらい: 「待つ」「ポーリング」を消す

### v0.6.0 — 開発者体験
- [ ] **Web ダッシュボード** — `http://localhost:8765/` でブラウザ可視化
- [ ] **VS Code 拡張** — エディタから「この Widget を AI で作らせる」
- [ ] **ターミナル TUI** — `claude-dev watch` で実機状態を CLI 監視
- ねらい: 人間も使いやすく

### v1.0.0 — 完成
- [ ] **サンプルアプリ** — todo / カウンタ / 簡易 SNS など
- [ ] **完全ドキュメント** — チュートリアル + API リファレンス
- [ ] **CI/CD** — GitHub Actions でテスト + lint
- [ ] **pub.dev 公開 (任意)** — OSS 化検討

---

## v0.2.0 詳細設計

### スクショ API
- 実装: `Element` の `RenderRepaintBoundary` から `toImage()` → PNG エンコード
- エンドポイント: `GET /screenshot`
- レスポンス: `image/png` の Body
- パラメータ: `?width=1080&quality=80` (オプション)

### UI ツリー snapshot
- 実装: `WidgetsBinding.instance.rootElement` を再帰探索
- エンドポイント: `GET /snapshot`
- 出力:
  ```json
  {
    "screen": "EditorScreen",
    "root": {
      "type": "Scaffold",
      "bounds": [0, 0, 1080, 2520],
      "children": [
        { "type": "AppBar", "bounds": [...], "text": "...", "children": [...] }
      ]
    }
  }
  ```

### Riverpod 状態 dump
- 実装: `ProviderObserver` で全 Provider をトラッキング
- エンドポイント: `GET /state`
- 出力: Provider 名 → 現在値 (JSON-serializable に限る)

---

## 開発方針

1. **後方互換性を最優先**: v0.1 の API は v1.0 まで動く
2. **依存最小**: shelf, shelf_router, flutter のみ
3. **モバイル最適化**: スクショ等は arm64-v8a で軽量
4. **debug only**: 本番ビルドでは DevServer 起動しない
5. **AI ファースト**: 全 API は AI が読みやすい JSON 形式

## くまノートとの関係

くまノートは **v0.1 ベースの参照実装** として扱う。
v0.2 以降の機能をくまノートに導入 → 動作確認 → パッケージ反映、のループ。
