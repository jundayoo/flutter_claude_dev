import 'dart:async';
import 'dart:developer' as dev;

import 'package:flutter/foundation.dart';

import 'incident_tracker.dart';

/// アプリ内ログをキャプチャして、DevServer 経由で取得できるようにする。
class DevLogger {
  DevLogger._();
  static final DevLogger instance = DevLogger._();

  final List<LogEntry> _logs = [];
  final _streamController = StreamController<LogEntry>.broadcast();
  static const int maxLogs = 10000;

  Stream<LogEntry> get stream => _streamController.stream;

  void log(
    String message, {
    LogLevel level = LogLevel.info,
    Object? error,
    StackTrace? stackTrace,
    String? tag,
  }) {
    final entry = LogEntry(
      timestamp: DateTime.now(),
      level: level,
      message: message,
      error: error?.toString(),
      stackTrace: stackTrace?.toString(),
      tag: tag,
    );
    _logs.add(entry);
    if (_logs.length > maxLogs) {
      _logs.removeAt(0);
    }
    if (!_streamController.isClosed) {
      _streamController.add(entry);
    }

    // dev.log にも流して IDE / DevTools で確認できるように
    dev.log(
      message,
      name: tag ?? 'kuma',
      error: error,
      stackTrace: stackTrace,
      level: switch (level) {
        LogLevel.debug => 500,
        LogLevel.info => 800,
        LogLevel.warn => 900,
        LogLevel.error => 1000,
      },
    );
  }

  void debug(String msg, {String? tag}) =>
      log(msg, level: LogLevel.debug, tag: tag);
  void info(String msg, {String? tag}) =>
      log(msg, level: LogLevel.info, tag: tag);
  void warn(String msg, {String? tag}) =>
      log(msg, level: LogLevel.warn, tag: tag);
  void error(String msg, {Object? error, StackTrace? stackTrace, String? tag}) =>
      log(msg,
          level: LogLevel.error,
          error: error,
          stackTrace: stackTrace,
          tag: tag);

  List<LogEntry> getAll() => List.unmodifiable(_logs);

  List<LogEntry> getSince(DateTime since) =>
      _logs.where((l) => l.timestamp.isAfter(since)).toList();

  List<LogEntry> getLast(int n) =>
      _logs.length <= n ? List.unmodifiable(_logs) : _logs.sublist(_logs.length - n);

  void clear() => _logs.clear();

  bool _errorHandlersAttached = false;

  /// FlutterError.onError と PlatformDispatcher.onError をフックして、
  /// アプリ内で発生する全例外を以下に流す:
  ///   * `DevLogger.error` (ログ)
  ///   * `IncidentTracker.capture` (スクショ + UI snapshot + state + 直近ログを
  ///     まとめて凍結保存。`GET /incidents` で参照可能)
  ///
  /// `captureIncidents=false` の時は `IncidentTracker` への投入は行わない
  /// (DevLogger だけ動く)。
  ///
  /// main.dart で `runApp(...)` の前に 1 度だけ呼ぶ:
  /// ```dart
  /// void main() {
  ///   WidgetsFlutterBinding.ensureInitialized();
  ///   DevLogger.instance.attachErrorHandlers();
  ///   runApp(KumaRoot(child: MyApp()));
  /// }
  /// ```
  void attachErrorHandlers({
    bool presentToFlutterError = true,
    bool captureIncidents = true,
  }) {
    if (_errorHandlersAttached) return;
    _errorHandlersAttached = true;

    // Flutter framework エラー
    final prevFlutterOnError = FlutterError.onError;
    FlutterError.onError = (FlutterErrorDetails details) {
      error(
        'FlutterError: ${details.exceptionAsString()}',
        error: details.exception,
        stackTrace: details.stack,
        tag: 'FlutterError',
      );
      if (captureIncidents) {
        // capture は async だが unawaited (この後の throw を遅らせない)
        unawaited(IncidentTracker.instance.capture(
          error: details.exceptionAsString(),
          stackTrace: details.stack?.toString(),
          tag: 'FlutterError',
        ));
      }
      if (presentToFlutterError) {
        if (prevFlutterOnError != null) {
          prevFlutterOnError(details);
        } else {
          FlutterError.presentError(details);
        }
      }
    };

    // Dart の未捕捉エラー (PlatformDispatcher)
    final prevPlatformOnError = PlatformDispatcher.instance.onError;
    PlatformDispatcher.instance.onError = (Object e, StackTrace st) {
      error(
        'Uncaught: $e',
        error: e,
        stackTrace: st,
        tag: 'UncaughtError',
      );
      if (captureIncidents) {
        unawaited(IncidentTracker.instance.capture(
          error: e.toString(),
          stackTrace: st.toString(),
          tag: 'UncaughtError',
        ));
      }
      if (prevPlatformOnError != null) {
        return prevPlatformOnError(e, st);
      }
      return true;
    };

    info(
      '🛡 attached FlutterError.onError + PlatformDispatcher.onError'
      '${captureIncidents ? ' (+IncidentTracker)' : ''}',
      tag: 'DevLogger',
    );
  }

  /// 任意のエラーを Incident として手動記録するヘルパー。
  /// try-catch ブロックの catch 句から呼ぶ:
  /// ```dart
  /// try { ... } catch (e, st) {
  ///   await DevLogger.instance.reportIncident('payment-flow', e, st);
  /// }
  /// ```
  Future<Incident> reportIncident(
    String tag,
    Object error,
    StackTrace? stackTrace,
  ) {
    this.error('$tag: $error', error: error, stackTrace: stackTrace, tag: tag);
    return IncidentTracker.instance.capture(
      error: error.toString(),
      stackTrace: stackTrace?.toString(),
      tag: tag,
    );
  }
}

enum LogLevel { debug, info, warn, error }

class LogEntry {
  final DateTime timestamp;
  final LogLevel level;
  final String message;
  final String? error;
  final String? stackTrace;
  final String? tag;

  LogEntry({
    required this.timestamp,
    required this.level,
    required this.message,
    this.error,
    this.stackTrace,
    this.tag,
  });

  Map<String, dynamic> toJson() => {
        'time': timestamp.toIso8601String(),
        'level': level.name,
        if (tag != null) 'tag': tag,
        'message': message,
        if (error != null) 'error': error,
        if (stackTrace != null) 'stackTrace': stackTrace,
      };
}
