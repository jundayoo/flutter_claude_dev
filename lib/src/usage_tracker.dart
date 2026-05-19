/// API/MCP tool の呼び出し履歴を追跡する。
///
/// AI が「どの機能を使い忘れてるか」を `/recommend_next` で気づけるように、
/// セッション中の各 endpoint 呼び出しを軽量に記録する。
///
/// メモリのみ、リングバッファ (max 500 件)、PII 含まず（path だけ）。
class UsageTracker {
  UsageTracker._();
  static final UsageTracker instance = UsageTracker._();

  static const int maxEntries = 500;

  final List<UsageEntry> _entries = [];

  /// endpoint 呼び出しを記録 (DevServer の log middleware から呼ぶ)
  void record({
    required String method,
    required String path,
    required int statusCode,
    required int durationMs,
  }) {
    _entries.add(UsageEntry(
      timestamp: DateTime.now(),
      method: method,
      path: path,
      statusCode: statusCode,
      durationMs: durationMs,
    ));
    while (_entries.length > maxEntries) {
      _entries.removeAt(0);
    }
  }

  List<UsageEntry> get all => List.unmodifiable(_entries);

  /// path をキーに集計 (count + 直近呼び出し時刻)
  Map<String, _PathStats> aggregate() {
    final m = <String, _PathStats>{};
    for (final e in _entries) {
      final key = _bucket(e.path);
      final s = m.putIfAbsent(key, () => _PathStats(0, null));
      s.count += 1;
      s.last = e.timestamp;
    }
    return m;
  }

  /// `/incidents/3/screenshot` → `/incidents/*/screenshot` のように
  /// 数値 id 部分を `*` に正規化する。
  static String _bucket(String path) {
    return path
        .replaceAll(RegExp(r'/\d+'), '/*')
        .split('?')
        .first; // クエリ捨てる
  }

  void clear() => _entries.clear();

  /// 直近 N 件 (新しい順)
  List<UsageEntry> recent(int n) {
    final start = _entries.length - n;
    return _entries.sublist(start < 0 ? 0 : start).reversed.toList();
  }

  /// 指定 path-bucket が直近 [withinSec] 秒以内に呼ばれたか
  bool calledRecently(String bucket, {int withinSec = 300}) {
    final cutoff = DateTime.now().subtract(Duration(seconds: withinSec));
    return _entries.any((e) =>
        _bucket(e.path) == bucket && e.timestamp.isAfter(cutoff));
  }

  /// 指定 path-bucket の呼び出し回数 (セッション全体)
  int countOf(String bucket) {
    return _entries.where((e) => _bucket(e.path) == bucket).length;
  }
}

class UsageEntry {
  UsageEntry({
    required this.timestamp,
    required this.method,
    required this.path,
    required this.statusCode,
    required this.durationMs,
  });
  final DateTime timestamp;
  final String method;
  final String path;
  final int statusCode;
  final int durationMs;

  Map<String, dynamic> toJson() => {
        'time': timestamp.toIso8601String(),
        'method': method,
        'path': path,
        'status': statusCode,
        'durationMs': durationMs,
      };
}

class _PathStats {
  _PathStats(this.count, this.last);
  int count;
  DateTime? last;
}
