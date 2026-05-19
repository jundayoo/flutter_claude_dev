import 'dart:async';

import 'dev_logger.dart';
import 'dev_server.dart';
import 'state_observer.dart';

// state_observer.dart now exports the abstract bridge (no Riverpod dep).

/// `flutter_claude_dev` を 1 行で立ち上げるための統合 entry point。
///
/// 散らばっていた init 手順 (`DevServer.start()`、`DevLogger.attachErrorHandlers()`、
/// `DevServer.instance.onRestartRequested = ...` 等) を一箇所にまとめる。
///
/// 使い方:
/// ```dart
/// // main.dart
/// Future<void> main() async {
///   WidgetsFlutterBinding.ensureInitialized();
///   await FlutterClaudeDev.init(
///     appName: 'my_app',
///     appVersion: '1.0.0+1',
///     attachStateObserver: true,    // Riverpod を使うなら
///     onRestartRequested: () async {
///       _restartKey.value = UniqueKey();
///     },
///   );
///   runApp(
///     KumaRoot(
///       child: ProviderScope(
///         observers: [
///           if (FlutterClaudeDev.instance.stateObserver != null)
///             FlutterClaudeDev.instance.stateObserver!,
///         ],
///         child: const MyApp(),
///       ),
///     ),
///   );
/// }
/// ```
///
/// すべて `kDebugMode` でのみ動作する。release ビルドでは no-op。
class FlutterClaudeDev {
  FlutterClaudeDev._();
  static final FlutterClaudeDev instance = FlutterClaudeDev._();

  bool _initialized = false;
  StateObserverBridge? _stateObserver;

  /// `init` 時に `stateObserver:` で渡された bridge をそのまま取り出せる。
  /// Riverpod ユーザーは `flutter_claude_dev_riverpod` の `KumaStateObserver`
  /// を渡し、その同じインスタンスを `ProviderScope(observers: [...])` に
  /// 入れる流れ。
  StateObserverBridge? get stateObserver => _stateObserver;

  /// 1 度だけ呼ぶ。`WidgetsFlutterBinding.ensureInitialized()` の後で。
  ///
  /// - [appName] / [appVersion] は `/health` `/help` に露出する識別子。
  ///   `pubspec.yaml` の name / version を渡すのが王道。
  /// - [attachErrorHandlers] true の時、`FlutterError.onError` /
  ///   `PlatformDispatcher.onError` を捕捉して DevLogger と
  ///   IncidentTracker に流す。
  /// - [captureIncidents] error 時に Incident スナップショットを取るか。
  ///   `attachErrorHandlers=true` の時のみ意味がある。
  /// - [stateObserver] `/state` を動かすための observer。Riverpod ユーザーは
  ///   `flutter_claude_dev_riverpod` の `KumaStateObserver()` を渡す。
  ///   省略すると `/state` は空 Map + hint メッセージを返す。
  /// - [onRestartRequested] `/restart-app` で呼ばれるコールバック。
  ///   典型例は UniqueKey を振り直して MaterialApp 再構築。
  /// - [logBuiltins] 起動時に「初期化したよ」をログするか。
  static Future<void> init({
    required String appName,
    required String appVersion,
    bool attachErrorHandlers = true,
    bool captureIncidents = true,
    StateObserverBridge? stateObserver,
    Future<void> Function()? onRestartRequested,
    bool logBuiltins = true,
  }) async {
    final fcd = instance;
    if (fcd._initialized) {
      if (logBuiltins) {
        DevLogger.instance.warn(
          'FlutterClaudeDev.init called twice; ignoring',
          tag: 'FCD',
        );
      }
      return;
    }
    fcd._initialized = true;

    // 1) DevServer のメタ情報
    final server = DevServer.instance;
    server.appName = appName;
    server.appVersion = appVersion;
    if (onRestartRequested != null) {
      server.onRestartRequested = onRestartRequested;
    }

    // 2) エラーハンドラ
    if (attachErrorHandlers) {
      DevLogger.instance.attachErrorHandlers(
        captureIncidents: captureIncidents,
      );
    }

    // 3) State observer (任意 — Riverpod bridge は別パッケージから)
    if (stateObserver != null) {
      fcd._stateObserver = stateObserver;
      StateObserverRegistry.register(stateObserver);
    }

    // 4) サーバ起動
    await server.start();

    if (logBuiltins) {
      DevLogger.instance.info(
        '🧠 FlutterClaudeDev v${DevServer.packageVersion} initialized '
        'for $appName@$appVersion (port=${server.boundPort})',
        tag: 'FCD',
      );
    }
  }

  /// テスト用: 内部状態をリセットして再 init 可能にする
  static void resetForTesting() {
    instance._initialized = false;
    instance._stateObserver = null;
  }
}
