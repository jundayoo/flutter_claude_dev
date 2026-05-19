/// Claude (AI) が UI を完全に把握・操作するための共通インタフェース。
///
/// 全 Kuma* Widget はこのインタフェースを実装し、ActionRegistry に
/// 自動登録される。DevServer 経由で list / invoke される。
abstract class KumaInteractive {
  /// 画面内ユニークID。AI が指定するキー。
  String get id;

  /// 人間/AI 双方が読める説明（例: "再生", "BPMスライダー"）。
  String get label;

  /// この要素の現在状態（座標・サイズ・値など）を JSON 化可能な形で返す。
  Map<String, dynamic> describe();

  /// 任意のパラメータでこの要素を「操作」する。
  ///
  /// - KumaAction: `{}` でタップ実行
  /// - KumaSlider: `{ "value": 0.5 }`
  /// - KumaInput:  `{ "text": "夏の海" }`
  /// - KumaToggle: `{ "value": true }`
  /// - KumaCell:   `{ "action": "tap" | "longPress" }`
  /// - KumaPicker: `{ "selected": "id" }`
  Future<dynamic> invoke(Map<String, dynamic> params);
}
