import 'kuma_interactive.dart';

/// 画面内の操作可能要素を一元管理するシングルトン。
///
/// 各 Kuma* Widget は initState() で `register()` し、dispose() で
/// `unregister()` する。DevServer はこの registry 経由で全アクションを
/// JSON 化したり、ID 指定で invoke したりできる。
class ActionRegistry {
  ActionRegistry._();
  static final ActionRegistry instance = ActionRegistry._();

  final Map<String, KumaInteractive> _actions = {};
  String? _currentScreen;
  String? _currentRoute;

  void register(KumaInteractive a) {
    _actions[a.id] = a;
  }

  void unregister(String id) {
    _actions.remove(id);
  }

  KumaInteractive? get(String id) => _actions[id];

  Iterable<KumaInteractive> all() => _actions.values;

  int get count => _actions.length;

  List<Map<String, dynamic>> describeAll() =>
      _actions.values.map((a) => a.describe()).toList();

  Future<dynamic> invoke(String id, Map<String, dynamic> params) async {
    final a = _actions[id];
    if (a == null) {
      throw ActionNotFound(id);
    }
    return await a.invoke(params);
  }

  /// 現在の画面名を記録（DevInspector が `screen` フィールドで返す）。
  void setCurrentScreen(String? name, {String? route}) {
    _currentScreen = name;
    _currentRoute = route;
  }

  String? get currentScreen => _currentScreen;
  String? get currentRoute => _currentRoute;
}

class ActionNotFound implements Exception {
  final String id;
  ActionNotFound(this.id);
  @override
  String toString() => 'ActionNotFound: $id';
}
