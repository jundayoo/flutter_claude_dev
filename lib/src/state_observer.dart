import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Riverpod の全 Provider 値を観測・記録する ProviderObserver 実装。
///
/// アプリ側で:
/// ```dart
/// runApp(
///   ProviderScope(
///     observers: [KumaStateObserver.instance],
///     child: KumaRoot(child: MyApp()),
///   ),
/// );
/// ```
///
/// DevServer 経由で `GET /state` を叩くと現在値が JSON で取れる。
final class KumaStateObserver extends ProviderObserver {
  KumaStateObserver._();
  static final KumaStateObserver instance = KumaStateObserver._();

  final Map<String, dynamic> _latest = {};

  Map<String, dynamic> get latest => Map.unmodifiable(_latest);

  @override
  void didAddProvider(
    ProviderObserverContext context,
    Object? value,
  ) {
    _latest[_key(context)] = _safeSerialize(value);
  }

  @override
  void didUpdateProvider(
    ProviderObserverContext context,
    Object? previousValue,
    Object? newValue,
  ) {
    _latest[_key(context)] = _safeSerialize(newValue);
  }

  @override
  void didDisposeProvider(
    ProviderObserverContext context,
  ) {
    _latest.remove(_key(context));
  }

  String _key(ProviderObserverContext context) {
    final base = context.provider.name ?? context.provider.runtimeType.toString();
    final arg = context.provider.argument;
    return arg != null ? '$base($arg)' : base;
  }

  /// JSON-serialize 可能な形に変換。複雑な型は toString() に落とす。
  dynamic _safeSerialize(Object? v) {
    if (v == null) return null;
    if (v is num || v is bool || v is String) return v;
    if (v is List) return v.map(_safeSerialize).toList();
    if (v is Map) {
      return v.map((k, val) => MapEntry(k.toString(), _safeSerialize(val)));
    }
    try {
      // toJson メソッドがあるオブジェクトはそれを使う
      final dyn = v as dynamic;
      // ignore: avoid_dynamic_calls
      final json = dyn.toJson();
      return _safeSerialize(json);
    } catch (_) {
      return v.toString();
    }
  }
}
