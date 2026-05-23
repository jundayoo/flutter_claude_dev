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
  static final _bubbleEventsController =
      StreamController<KumaOverlayBubbleEvent>.broadcast(
    onListen: _ensureHandlerInstalled,
  );
  static bool _handlerInstalled = false;

  static void _ensureHandlerInstalled() {
    if (_handlerInstalled) return;
    _handlerInstalled = true;
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'onOrientationChanged':
          final args = (call.arguments as Map?)?.cast<String, dynamic>();
          final o = args?['orientation'] as int? ?? 0;
          _orientationController.add(o);
          break;
        case 'onBubbleEvent':
          final args = (call.arguments as Map?)?.cast<String, dynamic>();
          if (args != null) {
            final typeStr = args['type'] as String? ?? 'unknown';
            final type = KumaOverlayBubbleEventType.values.firstWhere(
              (t) => t.name == typeStr,
              orElse: () => KumaOverlayBubbleEventType.unknown,
            );
            _bubbleEventsController.add(KumaOverlayBubbleEvent(
              type: type,
              rawX: (args['rawX'] as num?)?.toDouble(),
              rawY: (args['rawY'] as num?)?.toDouble(),
            ));
          }
          break;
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

  /// (v1.8.8) Native drag handler から push される bubble event の Stream。
  /// `start(draggable: true)` で起動した時のみ流れる。
  /// type: `tap` / `longPress` / `dragStart` / `dragMove` / `dragEnd`
  ///
  /// 重要: Flutter Listener の `e.position` は **FlutterView 内座標**で、
  /// `KumaOverlay.moveTo` で view が動くと pointer 座標が逆シフトする
  /// フィードバックループに陥る。native event は `MotionEvent.rawX/rawY`
  /// (= OS screen 絶対座標) で取得するためこの問題が構造的に発生しない。
  static Stream<KumaOverlayBubbleEvent> get bubbleEvents {
    _ensureHandlerInstalled();
    return _bubbleEventsController.stream;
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
  /// **重要**: [size] / [position] の値はすべて **論理 pixel (dp)**。
  /// 物理 pixel は plugin 内部で `density` を掛けて自動変換する。
  /// → Flutter の通常 widget と同じ単位で扱える、高 DPI 端末でズレない。
  ///
  /// [size] に **`Size.infinite`** を渡すと **フルスクリーン**
  /// (`WindowManager.LayoutParams.MATCH_PARENT`) として扱われる。
  /// 個別軸だけ infinite (例: `Size(double.infinity, 200)`) も可。
  ///
  /// [draggable] と `KumaOverlayBubble.onDragDelta` を **両方有効にすると
  /// 移動量が二重になる**ので、どちらか一方だけにする。推奨は
  /// `KumaOverlayBubble` (Flutter 側、widget でカスタマイズ可能)。
  ///
  /// [autoClampOnRotation] true (default) で画面回転時に自動で画面内 clamp。
  /// バブルが画面外に消えて取り戻せなくなる事故を防ぐ。
  static Future<bool> start({
    String entryPoint = 'overlayMain',
    Size size = const Size(64, 64),
    Offset position = const Offset(100, 200),
    bool draggable = false,
    bool clickable = true,
    bool focusable = false,
    bool autoClampOnRotation = true,
    String notificationTitle = 'Overlay running',
    String notificationBody = 'Tap to return to app',
  }) async {
    if (!Platform.isAndroid) {
      throw UnsupportedError('KumaOverlay is Android-only');
    }
    final r = await _channel.invokeMethod<bool>('start', {
      'entryPoint': entryPoint,
      'width': _sizeAxisToWire(size.width),
      'height': _sizeAxisToWire(size.height),
      'x': position.dx.toInt(),
      'y': position.dy.toInt(),
      'draggable': draggable,
      'clickable': clickable,
      'focusable': focusable,
      'autoClampOnRotation': autoClampOnRotation,
      'notificationTitle': notificationTitle,
      'notificationBody': notificationBody,
    });
    return r ?? false;
  }

  /// `Size.infinite` の各軸を MATCH_PARENT のセンチネル (-2) に変換。
  /// 通常値はそのまま int 化して渡す。
  static int _sizeAxisToWire(double v) {
    if (v.isInfinite || v.isNaN) return -2;
    return v.toInt();
  }

  /// (v1.8.9) オーバーレイの native drag handler を **動的に** on/off。
  /// - `true`: バブル時用。native side で drag + tap + longPress を全部吸い、
  ///   `bubbleEvents` Stream に通知。ただし**内部の Flutter widget の
  ///   GestureDetector / ScrollView / TextField は動かない** (event 全吸い)。
  /// - `false`: パネル展開時用。native handler 外して Flutter に event が
  ///   届く。スクロール / TextField / 内部ボタン全部正常動作。
  ///
  /// `KumaOverlayPanel.autoDraggable` (default true) が state 切替時に
  /// 自動で切替えるので、典型運用では直接呼ばなくていい。
  ///
  /// `start(draggable: true)` で立ち上げた場合のみ意味がある。
  static Future<bool> setDraggable(bool enabled) async {
    if (!Platform.isAndroid) return false;
    final r = await _channel.invokeMethod<bool>('setDraggable', {
      'enabled': enabled,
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
  ///
  /// [size] に `Size.infinite` を渡すと **フルスクリーン**
  /// (`MATCH_PARENT`) になる。Status bar / nav bar 含む全画面に追従。
  /// パネル展開時のフルスクリーン UI に最適。
  static Future<bool> resize(Size size) async {
    if (!Platform.isAndroid) return false;
    final r = await _channel.invokeMethod<bool>('resize', {
      'width': _sizeAxisToWire(size.width),
      'height': _sizeAxisToWire(size.height),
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

  /// バブルを画面内に強制的に押し戻す (画面外に消えた時の救済)。
  /// 画面回転時は `autoClampOnRotation: true` で自動的に呼ばれる。
  static Future<bool> clampToScreen() async {
    if (!Platform.isAndroid) return false;
    final r = await _channel.invokeMethod<bool>('clampToScreen');
    return r ?? false;
  }

  /// 画面の物理サイズ・論理サイズ・density を取得。
  /// バブル位置計算 (画面右端 / 中央寄せなど) に使う。
  static Future<KumaOverlayScreenMetrics?> screenMetrics() async {
    if (!Platform.isAndroid) return null;
    final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>('screenMetrics');
    if (raw == null) return null;
    final m = raw.cast<String, dynamic>();
    return KumaOverlayScreenMetrics(
      widthPx: (m['widthPx'] as num).toInt(),
      heightPx: (m['heightPx'] as num).toInt(),
      density: (m['density'] as num).toDouble(),
      widthDp: (m['widthDp'] as num).toInt(),
      heightDp: (m['heightDp'] as num).toInt(),
    );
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

/// (v1.8.8) Native side で生成される bubble event。
enum KumaOverlayBubbleEventType {
  tap,
  longPress,
  dragStart,
  dragMove,
  dragEnd,
  unknown,
}

class KumaOverlayBubbleEvent {
  const KumaOverlayBubbleEvent({
    required this.type,
    this.rawX,
    this.rawY,
  });

  final KumaOverlayBubbleEventType type;

  /// OS screen 絶対座標 (px)。Window 位置と独立。
  final double? rawX;
  final double? rawY;

  @override
  String toString() =>
      'KumaOverlayBubbleEvent($type, rawX=$rawX, rawY=$rawY)';
}

/// 端末の物理サイズ / 論理サイズ / density をまとめた値。
class KumaOverlayScreenMetrics {
  const KumaOverlayScreenMetrics({
    required this.widthPx,
    required this.heightPx,
    required this.density,
    required this.widthDp,
    required this.heightDp,
  });

  final int widthPx;
  final int heightPx;
  final double density;
  final int widthDp;
  final int heightDp;

  /// 論理 pixel での画面サイズ。`KumaOverlay.start(position: ...)` 等の
  /// 値計算に使う。
  Size get logicalSize => Size(widthDp.toDouble(), heightDp.toDouble());

  /// 物理 pixel での画面サイズ。
  Size get physicalSize => Size(widthPx.toDouble(), heightPx.toDouble());

  @override
  String toString() =>
      'KumaOverlayScreenMetrics(${widthDp}x${heightDp}dp / '
      '${widthPx}x${heightPx}px / density=$density)';
}
