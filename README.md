# flutter_claude_dev

**Claude (AI) と一緒に Flutter アプリを開発するための「神経系」パッケージ。**

くまノート開発で生まれた DevServer + ActionRegistry + DevLogger を切り出した。
新しい Flutter アプリに 1 行で導入できる。

## 何ができる？

- AI が `curl` で **UI を直接操作** できる (タップ、入力、長押し)
- AI が **UI 状態を JSON で観測** できる (要素一覧、座標、値)
- AI が **アプリのログを取得** できる (Mac 側で `curl /logs`)
- AI 主導で「実装 → ビルド → 実機テスト → スクショ確認 → 修正」のループが回せる

## インストール

```yaml
# pubspec.yaml
dependencies:
  flutter_claude_dev:
    path: ../flutter_claude_dev
    # または GitHub から:
    # git:
    #   url: https://github.com/jundayoo/flutter_claude_dev.git
```

## 使い方

```dart
import 'package:flutter_claude_dev/flutter_claude_dev.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await DevServer.instance.start();  // ← 神経系起動 (kDebugMode のみ)
  runApp(...);
}
```

各 Widget で:
```dart
class MyButton extends StatefulWidget { ... }
class _MyButtonState extends State<MyButton> implements KumaInteractive {
  @override String get id => 'my-button';
  @override String get label => 'マイボタン';
  @override Map<String, dynamic> describe() => { ... };
  @override Future<dynamic> invoke(Map<String, dynamic> params) async { ... }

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
}
```

## Mac 側から操作

```bash
# 1. ポート転送
adb forward tcp:8765 tcp:8765

# 2. UI 一覧取得
curl http://127.0.0.1:8765/actions

# 3. ボタンを押す
curl -X POST http://127.0.0.1:8765/action -d '{"id":"my-button"}'

# 4. ログ取得
curl http://127.0.0.1:8765/logs?last=50
```

## 構成

- `DevServer`: HTTP サーバ (port 8765)、`/actions` `/action` `/logs` 提供
- `ActionRegistry`: 全 KumaInteractive 要素の中央レジストリ
- `KumaInteractive`: AI 操作可能 Widget が実装する抽象クラス
- `DevLogger`: タグ付きログ、Mac 側で取得可能
- `DevInspector`: 画面ツリー観測

## ライセンス

個人プロジェクト用。
