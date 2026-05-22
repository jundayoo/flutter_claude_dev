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
library;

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
export 'src/overlay_bridge.dart';
export 'src/screenshotter.dart';
export 'src/state_observer.dart';
export 'src/text_input_helper.dart';
export 'src/usage_tracker.dart';

// v1.1: Kuma* widget collection (kuma_note から昇格)
// `mcp call tap {id: "..."}` で意味的に操作可能な Widget 群。
// 通常の Material widget を 1 行で wrap するだけで AI から見えるようになる。
export 'src/widgets/kuma_action.dart';
export 'src/widgets/kuma_cell.dart';
export 'src/widgets/kuma_input.dart';
export 'src/widgets/kuma_picker.dart';
export 'src/widgets/kuma_slider.dart';
export 'src/widgets/kuma_toggle.dart';

// v1.4: NavigationBar の見た目維持で各タブを id 化する Widget。
export 'src/widgets/kuma_navigation_bar.dart';

// v1.6: フローティングオーバーレイアプリ向け widget セット。
// KumaOverlayBubble: ドラッグ・タップ・長押しを multi-touch 安全に。
// KumaOverlayPanel: バブル ↔ パネル切替 + AnimatedSize リサイズ。
export 'src/widgets/kuma_overlay_bubble.dart';
export 'src/widgets/kuma_overlay_panel.dart';

// v1.8: 自前 overlay plugin (Android)。
// flutter_overlay_window 0.5.0 のバグを構造的に回避するため自前実装。
// WindowManager + FG service + 別 FlutterEngine + permission + 画面回転 listener。
export 'src/kuma_overlay.dart';
