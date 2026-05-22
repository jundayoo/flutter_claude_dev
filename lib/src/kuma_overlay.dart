import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show Size, Offset;

/// Android のシステムオーバーレイ (フローティングバブル / 半透明パネル) を
/// **flutter_claude_dev 自前の Kotlin plugin** 経由で操作する Dart API。
///
/// `flutter_overlay_window` 0.5.0 の構造バグに依存しない。permission /
/// FG service / WindowManager / 画面回転 listener / リサイズ / 移動を
/// 全部この 1 つの class で完結させる。
///
/// ## 使い方 (メイン engine 側)
/// ```dart
/// // 1. permission
/// if (!await KumaOverlay.hasPermission()) {
///   await KumaOverlay.requestPermission(); // 設定画面が開く
/// }
///
/// // 2. 起動 (overlay engine が別プロセスで立ち上がる)
/// await KumaOverlay.start(
///   entryPoint: 'overlayMain',
///   size: const Size(64, 64),
///   position: const Offset(100, 200),
///   notificationTitle: 'CommandCRAFT',
///   notificationBody: 'バブル稼働中',
/// );
///
/// // 3. リサイズ (パネル展開時)
/// await KumaOverlay.resize(const Size(320, 480));
///
/// // 4. 位置移動
/// await KumaOverlay.moveTo(const Offset(50, 50));
///
/// // 5. 停止
/// await KumaOverlay.stop();
///
/// // 6. 画面回転を listen (orientationAware=true で auto resize したい場合等)
/// KumaOverlay.orientationStream.listen((orientation) {
///   // 1 = portrait, 2 = landscape
/// });
/// ```
///
/// ## overlay engine 側のエントリポイント
/// `lib/main.dart` の **トップレベル関数** として:
/// ```dart
/// @pragma('vm:entry-point')
/// void overlayMain() async {
///   WidgetsFlutterBinding.ensureInitialized();
///   await FlutterClaudeDev.init(
///     appName: 'commandcraft-overlay',
///     port: 8767,
///   );
///   runApp(const OverlayApp());
/// }
/// ```
///
/// ## 必要な AndroidManifest 設定
/// アプリ側 `android/app/src/main/AndroidManifest.xml`:
/// ```xml
/// <uses-permission android:name="android.permission.SYSTEM_ALERT_WINDOW" />
/// <uses-permission android:name="android.permission.FOREGROUND_SERVICE" />
/// <uses-permission android:name="android.permission.FOREGROUND_SERVICE_SPECIAL_USE" />
/// <uses-permission android:name="android.permission.POST_NOTIFICATIONS" />
/// ```
class KumaOverlay {
  KumaOverlay._();

  static const _channel = MethodChannel('flutter_claude_dev/overlay');

  static final _orientationController =
      StreamController<int>.broadcast(onListen: _ensureHandlerInstalled);
  static bool _handlerInstalled = false;

  static void _ensureHandlerInstalled() {
    if (_handlerInstalled) return;
    _handlerInstalled = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onOrientationChanged') {
        final args = (call.arguments as Map?)?.cast<String, dynamic>();
        final o = args?['orientation'] as int? ?? 0;
        _orientationController.add(o);
      }
      return null;
    });
  }

  /// 画面回転通知 stream。1=portrait, 2=landscape, 0=undefined。
  /// Android 側で `onConfigurationChanged` が呼ばれる度に push される。
  static Stream<int> get orientationStream {
    _ensureHandlerInstalled();
    return _orientationController.stream;
  }

  /// `SYSTEM_ALERT_WINDOW` permission が既に許可されているか。
  static Future<bool> hasPermission() async {
    if (!Platform.isAndroid) return false;
    final r = await _channel.invokeMethod<bool>('hasPermission');
    return r ?? false;
  }

  /// permission 取得用の設定画面を開く。
  /// ユーザーが許可して戻ってきたら true、未許可で戻ったら false。
  static Future<bool> requestPermission() async {
    if (!Platform.isAndroid) return false;
    final r = await _channel.invokeMethod<bool>('requestPermission');
    return r ?? false;
  }

  /// オーバーレイを起動 (別 FlutterEngine + FG service + WindowManager add)。
  ///
  /// - [entryPoint] overlay engine の Dart `@pragma('vm:entry-point')` 関数名
  /// - [size] 初期サイズ (論理 px ではなく **px**、=device pixel)
  /// - [position] 左上原点での座標 (px)
  /// - [draggable] true なら native 側でも WindowManager 座標を追従させる
  ///   (Flutter 側で `KumaOverlayBubble` を使うなら false 推奨)
  /// - [clickable] false にすると pass-through (タップが下のアプリに通る)
  static Future<bool> start({
    String entryPoint = 'overlayMain',
    Size size = const Size(64, 64),
    Offset position = const Offset(100, 200),
    bool draggable = false,
    bool clickable = true,
    bool focusable = false,
    String notificationTitle = 'Overlay running',
    String notificationBody = 'Tap to return to app',
  }) async {
    if (!Platform.isAndroid) {
      throw UnsupportedError('KumaOverlay is Android-only');
    }
    final r = await _channel.invokeMethod<bool>('start', {
      'entryPoint': entryPoint,
      'width': size.width.toInt(),
      'height': size.height.toInt(),
      'x': position.dx.toInt(),
      'y': position.dy.toInt(),
      'draggable': draggable,
      'clickable': clickable,
      'focusable': focusable,
      'notificationTitle': notificationTitle,
      'notificationBody': notificationBody,
    });
    return r ?? false;
  }

  /// オーバーレイのフォーカス可否を **動的に** 切替。
  /// - `true`: IME 入力 / テキスト選択 / コピー&ペーストが有効。
  ///   その代わり下のアプリへの透過操作はできなくなる。
  /// - `false`: タッチは透過しないがフォーカスは取らない (バブル時の典型)。
  ///
  /// パネル展開時に `true`、バブルに戻すとき `false` にするのが定番運用。
  /// ```dart
  /// KumaOverlayPanel(
  ///   onStateChanged: (expanded) async {
  ///     await KumaOverlay.setFocusable(expanded);
  ///   },
  ///   ...
  /// )
  /// ```
  static Future<bool> setFocusable(bool focusable) async {
    if (!Platform.isAndroid) return false;
    final r = await _channel.invokeMethod<bool>('setFocusable', {
      'focusable': focusable,
    });
    return r ?? false;
  }

  /// オーバーレイを停止。FlutterEngine も destroy されるので状態は揮発する。
  static Future<bool> stop() async {
    if (!Platform.isAndroid) return false;
    final r = await _channel.invokeMethod<bool>('stop');
    return r ?? false;
  }

  /// Window サイズを変更。collapsed↔expanded 切替時に呼ぶ。
  static Future<bool> resize(Size size) async {
    if (!Platform.isAndroid) return false;
    final r = await _channel.invokeMethod<bool>('resize', {
      'width': size.width.toInt(),
      'height': size.height.toInt(),
    });
    return r ?? false;
  }

  /// Window 位置を絶対座標で指定。
  static Future<bool> moveTo(Offset position) async {
    if (!Platform.isAndroid) return false;
    final r = await _channel.invokeMethod<bool>('moveTo', {
      'x': position.dx.toInt(),
      'y': position.dy.toInt(),
    });
    return r ?? false;
  }

  /// オーバーレイ Service が起動中か。
  static Future<bool> isRunning() async {
    if (!Platform.isAndroid) return false;
    final r = await _channel.invokeMethod<bool>('isRunning');
    return r ?? false;
  }

  /// `POST_NOTIFICATIONS` permission (API 33+ で必須) を取得済みか。
  /// API 32 以下では常時 true (permission 不要)。
  static Future<bool> hasNotificationPermission() async {
    if (!Platform.isAndroid) return false;
    final r = await _channel.invokeMethod<bool>('hasNotificationPermission');
    return r ?? false;
  }

  /// `POST_NOTIFICATIONS` permission をランタイム取得 (API 33+)。
  /// ユーザー許可ダイアログを出して、結果を bool で返す。
  /// API 32 以下では即 true。
  ///
  /// FG service の通知を表示するために実質必須なので、
  /// `start()` 呼ぶ前に取っておくのが定石。
  static Future<bool> requestNotificationPermission() async {
    if (!Platform.isAndroid) return false;
    final r =
        await _channel.invokeMethod<bool>('requestNotificationPermission');
    return r ?? false;
  }
}
