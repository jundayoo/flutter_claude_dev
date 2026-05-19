import 'dart:async';
import 'dart:developer' as dev;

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
