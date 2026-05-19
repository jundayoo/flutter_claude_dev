import 'package:flutter/widgets.dart';

import 'kuma_interactive.dart';

/// 画面内の操作可能要素を一元管理するシングルトン。
///
/// 各 Kuma* Widget は initState() で `register()` し、dispose() で
/// `unregister()` する。DevServer はこの registry 経由で全アクションを
/// JSON 化したり、ID 指定で invoke したりできる。
///
/// v1.4: 各エントリに Route を紐付け、Navigator.push で隠れた裏画面の
/// widget を「見えない」状態として扱う。Widget が `didChangeDependencies`
/// で `ModalRoute.of(context)` を取って `register(this, route: r)` する。
class ActionRegistry {
  ActionRegistry._();
  static final ActionRegistry instance = ActionRegistry._();

  final Map<String, _Entry> _entries = {};
  String? _currentScreen;
  String? _currentRoute;

  /// 登録。`route` を渡すと「その Route が current でない時は visibleOnly フィルタで除外」される。
  /// 同じ id で再 register された場合は route のみ更新する設計(initState→didChangeDependencies の 2 段呼び出し用)。
  void register(KumaInteractive a, {Route<dynamic>? route}) {
    final existing = _entries[a.id];
    if (existing != null && identical(existing.action, a)) {
      existing.route = route ?? existing.route;
    } else {
      _entries[a.id] = _Entry(a, route);
    }
  }

  void unregister(String id) {
    _entries.remove(id);
  }

  KumaInteractive? get(String id) => _entries[id]?.action;

  /// [visibleOnly] true なら現在 active な Route 上の要素のみ返す。
  Iterable<KumaInteractive> all({bool visibleOnly = false}) sync* {
    for (final e in _entries.values) {
      if (visibleOnly && e.route != null && !e.route!.isCurrent) {
        continue;
      }
      yield e.action;
    }
  }

  int get count => _entries.length;

  /// 表示中(現在 Route が active)の要素数。
  int countVisible() {
    var n = 0;
    for (final e in _entries.values) {
      if (e.route == null || e.route!.isCurrent) n++;
    }
    return n;
  }

  List<Map<String, dynamic>> describeAll({bool visibleOnly = false}) =>
      all(visibleOnly: visibleOnly).map((a) => a.describe()).toList();

  /// [id] の widget が「現在 active な Route 上にあるか」。
  /// route 未指定で register された古い widget は常に true。
  /// 未登録 id は false。
  bool isVisible(String id) {
    final e = _entries[id];
    if (e == null) return false;
    return e.route == null || e.route!.isCurrent;
  }

  Future<dynamic> invoke(String id, Map<String, dynamic> params) async {
    final e = _entries[id];
    if (e == null) {
      throw ActionNotFound(id);
    }
    return await e.action.invoke(params);
  }

  /// 現在の画面名を記録（DevInspector が `screen` フィールドで返す）。
  void setCurrentScreen(String? name, {String? route}) {
    _currentScreen = name;
    _currentRoute = route;
  }

  String? get currentScreen => _currentScreen;
  String? get currentRoute => _currentRoute;
}

class _Entry {
  _Entry(this.action, this.route);
  final KumaInteractive action;
  Route<dynamic>? route;
}

class ActionNotFound implements Exception {
  final String id;
  ActionNotFound(this.id);
  @override
  String toString() => 'ActionNotFound: $id';
}
