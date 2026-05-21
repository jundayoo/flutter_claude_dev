import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:web_socket_channel/io.dart';

import 'dev_logger.dart';

/// 同一アプリ内で動く複数 FlutterEngine (例: メイン engine とフローティング
/// オーバーレイ engine) を **DevServer 経由で双方向通信**させるブリッジ。
///
/// 背景: `flutter_overlay_window` 0.5.0 の `shareData` / `overlayListener`
/// は overlay engine 側で `WindowSetup.messenger` が overlay 自身に上書き
/// される構造バグがあり、overlay→main 方向が完全に死ぬ。
/// このクラスは flutter_overlay_window の bridge に依存せず、両 engine が
/// それぞれ立てている DevServer を仲介役にして HTTP/WebSocket で通信する。
///
/// ## セットアップ
/// 各 engine の `main()` (or `overlayMain()`) で:
/// ```dart
/// WidgetsFlutterBinding.ensureInitialized();
/// await FlutterClaudeDev.init(
///   appName: 'commandcraft' /* or 'commandcraft-overlay' */,
///   port: 8765 /* or 8767 */,
/// );
/// // DevServer 起動後、bridge は自動で endpoint を持つようになる
/// ```
///
/// ## 使い方
/// **メイン engine 側** (overlay からの request を受ける場合):
/// ```dart
/// KumaOverlayBridge.instance.listen(
///   'overlay-to-main',
///   (payload) async {
///     // payload は JSON-serializable (Map/List/プリミティブ)
///     final cmd = payload['cmd'] as String;
///     await ServerCubit.instance.sendCommand(cmd);
///     return {'ok': true};
///   },
/// );
/// ```
///
/// **オーバーレイ engine 側** (メインに send):
/// ```dart
/// final result = await KumaOverlayBridge.instance.send(
///   targetPort: 8765,
///   channel: 'overlay-to-main',
///   payload: {'cmd': 'fly'},
/// );
/// // result == {'ok': true}
/// ```
///
/// **継続イベント (publish/subscribe)**:
/// ```dart
/// // overlay 側で publish
/// KumaOverlayBridge.instance.publish('bubble-pos', {'x': 100, 'y': 200});
///
/// // main 側で subscribe
/// KumaOverlayBridge.instance.subscribe(
///   targetPort: 8767, channel: 'bubble-pos',
/// ).listen((event) => print(event));
/// ```
class KumaOverlayBridge {
  KumaOverlayBridge._();
  static final KumaOverlayBridge instance = KumaOverlayBridge._();

  final Map<String, Future<dynamic> Function(dynamic)> _handlers = {};
  final Map<String, StreamController<dynamic>> _streams = {};

  /// このプロセス (engine) で [channel] への request を受ける handler を登録。
  /// 相手 engine が [send] してきた時に呼ばれる。
  void listen(
    String channel,
    Future<dynamic> Function(dynamic payload) handler,
  ) {
    _handlers[channel] = handler;
    DevLogger.instance.info(
      'bridge listen registered: $channel',
      tag: 'OverlayBridge',
    );
  }

  /// 登録した handler を解除。
  void unlisten(String channel) {
    _handlers.remove(channel);
  }

  /// 自分が [channel] で受け付けてる handler を解除。Test 用。
  bool hasHandler(String channel) => _handlers.containsKey(channel);

  /// このプロセス側の [channel] に publish。
  /// [subscribe] でこの channel に接続してる相手 engine 全部にイベントが流れる。
  void publish(String channel, dynamic payload) {
    final s = _streams[channel];
    if (s != null) {
      s.add(payload);
    }
  }

  /// 相手 engine の [channel] に 1-shot request → response。
  /// [targetPort] は相手 engine の DevServer port。
  Future<dynamic> send({
    required int targetPort,
    required String channel,
    required dynamic payload,
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final uri = Uri.parse('http://127.0.0.1:$targetPort/bridge/$channel');
    final client = HttpClient();
    try {
      final req = await client.postUrl(uri).timeout(timeout);
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode({'payload': payload}));
      final resp = await req.close().timeout(timeout);
      final body = await resp.transform(utf8.decoder).join();
      if (resp.statusCode != 200) {
        throw BridgeError(
          'send failed: HTTP ${resp.statusCode} — $body',
        );
      }
      final data = jsonDecode(body) as Map<String, dynamic>;
      if (data['ok'] != true) {
        throw BridgeError('remote handler error: ${data['error']}');
      }
      return data['result'];
    } finally {
      client.close(force: false);
    }
  }

  /// 相手 engine の [channel] を subscribe。
  /// 相手 engine が [publish] したイベントが流れる。
  ///
  /// 接続切断時は自動 reconnect しない (シンプル設計)。必要なら呼び出し側で
  /// `subscribe(...).listen(...)` を try/catch + 再呼び出しする。
  Stream<dynamic> subscribe({
    required int targetPort,
    required String channel,
  }) {
    final controller = StreamController<dynamic>();
    final uri = Uri.parse('ws://127.0.0.1:$targetPort/bridge/$channel/ws');
    late IOWebSocketChannel ws;
    try {
      ws = IOWebSocketChannel.connect(uri);
    } catch (e) {
      controller.addError(e);
      controller.close();
      return controller.stream;
    }
    final sub = ws.stream.listen(
      (data) {
        try {
          final decoded =
              data is String ? jsonDecode(data) : jsonDecode(data.toString());
          controller.add(decoded);
        } catch (e) {
          controller.addError(e);
        }
      },
      onError: controller.addError,
      onDone: () => controller.close(),
    );
    controller.onCancel = () async {
      await sub.cancel();
      try {
        await ws.sink.close();
      } catch (_) {}
    };
    return controller.stream;
  }

  // ---- DevServer から呼ばれる内部 API ----

  /// DevServer が [channel] に request を受信した時に呼ぶ。
  Future<dynamic> handleIncomingRequest(
    String channel,
    dynamic payload,
  ) async {
    final h = _handlers[channel];
    if (h == null) {
      throw BridgeError(
        'no handler for channel "$channel" (call KumaOverlayBridge.listen first)',
      );
    }
    return await h(payload);
  }

  /// DevServer が [channel] への WebSocket 接続を受け取った時に呼ぶ。
  /// 返した StreamController で publish された event を WebSocket に流す。
  StreamController<dynamic> getOrCreatePublishStream(String channel) {
    return _streams.putIfAbsent(
      channel,
      () => StreamController<dynamic>.broadcast(),
    );
  }

  /// Test 用: 内部状態を全リセット
  void resetForTesting() {
    _handlers.clear();
    for (final s in _streams.values) {
      s.close();
    }
    _streams.clear();
  }
}

class BridgeError implements Exception {
  BridgeError(this.message);
  final String message;
  @override
  String toString() => 'BridgeError: $message';
}
