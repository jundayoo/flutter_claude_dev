/// flutter_claude_dev: Claude (AI) が Flutter アプリの UI を操作・観測できる
/// 「神経系」を提供するローカルパッケージ。
///
/// 使い方:
///   1. pubspec.yaml に依存追加 (path: ../flutter_claude_dev)
///   2. main.dart で DevServer.instance.start()
///   3. 各 Widget で KumaInteractive を実装 + ActionRegistry に register
///   4. Mac から `adb forward tcp:8765 tcp:8765`
///   5. curl http://127.0.0.1:8765/actions で UI 一覧、
///      curl -X POST .../action -d '{"id":"...","params":{...}}' で操作
library flutter_claude_dev;

export 'src/action_registry.dart';
export 'src/flutter_claude_dev_init.dart';
export 'src/annotation_store.dart';
export 'src/baseline_store.dart';
export 'src/dev_inspector.dart';
export 'src/dev_logger.dart';
export 'src/dev_server.dart';
export 'src/kuma_interactive.dart';
export 'src/gesture_simulator.dart';
export 'src/incident_tracker.dart';
export 'src/screenshotter.dart';
export 'src/state_observer.dart';
export 'src/text_input_helper.dart';
