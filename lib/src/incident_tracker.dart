import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'dev_inspector.dart';
import 'dev_logger.dart';
import 'screenshotter.dart';
import 'state_observer.dart';

/// アプリ内で発生したエラーの「現場保存スナップショット」。
///
/// `FlutterError.onError` / `PlatformDispatcher.onError` が発火した瞬間に、
/// 以下を 1 セットで凍結保存する:
///   * スクショ (PNG bytes)
///   * UI snapshot (flat element list)
///   * Riverpod Provider 値
///   * 直近 50 ログエントリ
///   * stack trace
///
/// 後から `GET /incidents` で振り返れる。バグ調査の現場を「もう一度
/// その瞬間に戻る」感覚で再現できる。
class Incident {
  Incident({
    required this.id,
    required this.timestamp,
    required this.error,
    this.stackTrace,
    this.tag,
    this.snapshot,
    this.state,
    this.recentLogs = const [],
    this.screenshotPng,
    this.captureErrors = const [],
  });

  /// アプリ生存期間中ユニークな連番 ID。
  final int id;
  final DateTime timestamp;
  final String error;
  final String? stackTrace;
  final String? tag;

  /// 取得時の UI 構造 (`DevInspector.flatSnapshot`)
  final Map<String, dynamic>? snapshot;

  /// Provider 値の dump (取得時点)
  final Map<String, dynamic>? state;

  /// 直近 N 件のログ (取得時点)
  final List<LogEntry> recentLogs;

  /// 画面の PNG bytes。null の場合 Screenshotter 未初期化または失敗。
  final Uint8List? screenshotPng;

  /// 補助情報: snapshot/state/screenshot 取得時に出たエラー (debug 用)
  final List<String> captureErrors;

  /// 一覧表示用の軽量 JSON (PNG 本体は含めない)
  Map<String, dynamic> toListJson() => {
        'id': id,
        'time': timestamp.toIso8601String(),
        if (tag != null) 'tag': tag,
        'error': error,
        if (snapshot != null) 'screen': snapshot!['screen'],
        if (snapshot != null) 'route': snapshot!['route'],
        'screenshotBytes': screenshotPng?.length ?? 0,
        'logCount': recentLogs.length,
        'captureErrorCount': captureErrors.length,
      };

  /// 詳細 JSON。`includeScreenshotBase64=true` の時のみ PNG を埋め込む
  /// (デフォルトは外して軽量化。生 PNG は別エンドポイント
  /// `/incidents/{id}/screenshot` で取得することを想定)
  Map<String, dynamic> toDetailJson({bool includeScreenshotBase64 = false}) {
    return {
      'id': id,
      'time': timestamp.toIso8601String(),
      if (tag != null) 'tag': tag,
      'error': error,
      if (stackTrace != null) 'stackTrace': stackTrace,
      if (snapshot != null) 'snapshot': snapshot,
      if (state != null) 'state': state,
      'recentLogs': recentLogs.map((l) => l.toJson()).toList(),
      'screenshotBytes': screenshotPng?.length ?? 0,
      if (includeScreenshotBase64 && screenshotPng != null)
        'screenshotBase64': base64Encode(screenshotPng!),
      if (captureErrors.isNotEmpty) 'captureErrors': captureErrors,
    };
  }
}

/// 全 Incident をメモリにリングバッファで保持するシングルトン。
///
/// `DevLogger.attachErrorHandlers()` から自動で `capture()` が呼ばれるため、
/// アプリ側で明示的に呼ぶ必要はない。
class IncidentTracker {
  IncidentTracker._();
  static final IncidentTracker instance = IncidentTracker._();

  /// 保持する最大件数。古いものから捨てる。
  static const int maxIncidents = 50;

  /// 同時 capture を直列化するためのロック (短時間連続発火対策で
  /// snapshot/state が race するのを防ぐ)
  Future<void> _captureLock = Future.value();

  final List<Incident> _incidents = [];
  int _nextId = 0;

  /// 現在保持してる全 Incident (新しい順ではなく古い順)。
  List<Incident> get all => List.unmodifiable(_incidents);

  /// id で 1 件取得
  Incident? byId(int id) {
    for (final inc in _incidents) {
      if (inc.id == id) return inc;
    }
    return null;
  }

  /// エラー発生時の現場保存。
  ///
  /// 例外が起きていても可能な限り情報を集める設計。
  /// snapshot/state/screenshot/logs はそれぞれ独立に try-catch するので、
  /// どれか失敗しても他は記録される。
  Future<Incident> capture({
    required String error,
    String? stackTrace,
    String? tag,
  }) async {
    final completer = Completer<Incident>();
    _captureLock = _captureLock.then((_) async {
      final captureErrors = <String>[];

      Map<String, dynamic>? snapshot;
      try {
        snapshot = DevInspector.instance.flatSnapshot();
      } catch (e) {
        captureErrors.add('snapshot: $e');
      }

      Map<String, dynamic>? state;
      try {
        state = Map<String, dynamic>.from(StateObserverRegistry.latest);
      } catch (e) {
        captureErrors.add('state: $e');
      }

      Uint8List? png;
      try {
        // 全画面でなくサイズ控えめに (incident は数が増える可能性あり)
        png =
            await Screenshotter.instance.capturePng(pixelRatio: 0.6);
      } catch (e) {
        captureErrors.add('screenshot: $e');
      }

      List<LogEntry> logs;
      try {
        logs = DevLogger.instance.getLast(50);
      } catch (e) {
        captureErrors.add('logs: $e');
        logs = const [];
      }

      final inc = Incident(
        id: _nextId++,
        timestamp: DateTime.now(),
        error: error,
        stackTrace: stackTrace,
        tag: tag,
        snapshot: snapshot,
        state: state,
        recentLogs: logs,
        screenshotPng: png,
        captureErrors: captureErrors,
      );

      _incidents.add(inc);
      while (_incidents.length > maxIncidents) {
        _incidents.removeAt(0);
      }

      completer.complete(inc);
    }).catchError((e, st) {
      // capture 自体の失敗も Incident として残す
      final inc = Incident(
        id: _nextId++,
        timestamp: DateTime.now(),
        error: 'IncidentTracker.capture failed: $e',
        stackTrace: st.toString(),
        captureErrors: ['internal: $e'],
      );
      _incidents.add(inc);
      while (_incidents.length > maxIncidents) {
        _incidents.removeAt(0);
      }
      completer.complete(inc);
    });
    return completer.future;
  }

  void clear() {
    _incidents.clear();
  }

  /// in-flight な `capture()` の完了を待つ。
  /// `attachErrorHandlers` 側からは capture が `unawaited` で呼ばれるため、
  /// scenario 終了時 / バッチテスト終了時に **新規 Incident をすべて見える化** したい
  /// 呼び出し側はこれを await することで race を回避できる。
  Future<void> flush() => _captureLock;
}
