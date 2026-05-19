/// Provider/State 系の値を観測する抽象。
///
/// Riverpod の具体実装は **`flutter_claude_dev_riverpod` パッケージ** に分離されている。
/// 本体パッケージは Riverpod に依存しない。
///
/// 別の状態管理ライブラリ (BLoC / GetX 等) からも、これを implements した
/// クラスを `FlutterClaudeDev.init(stateObserver: ...)` に渡せば `/state`
/// エンドポイントが動く。
abstract class StateObserverBridge {
  /// 現在の全 Provider 値 (JSON-serializable な形)。
  /// 観測対象がなければ空 Map を返す。
  Map<String, dynamic> get latest;
}

/// `FlutterClaudeDev.init` で登録された [StateObserverBridge] をグローバルに保持する。
/// `/state` ハンドラはここから参照する。
class StateObserverRegistry {
  StateObserverRegistry._();

  static StateObserverBridge? _bridge;

  static StateObserverBridge? get bridge => _bridge;

  static void register(StateObserverBridge? observer) {
    _bridge = observer;
  }

  static Map<String, dynamic> get latest =>
      _bridge?.latest ?? const <String, dynamic>{};
}
