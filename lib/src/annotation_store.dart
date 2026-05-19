/// 「画面のここに何かしてほしい」を人間が絵で AI に伝えるためのデータモデル。
///
/// Web ダッシュボードでスクショ上にマウスで描いた図形 + テキスト注釈を保存する。
/// AI 側 (MCP) は `get_annotations` で取得し、自分の実装計画に反映する。
///
/// 座標系は **論理ピクセル** (snapshot / gesture と同じ)。スクショの表示倍率に
/// 関係なく解釈できる。
class Annotation {
  Annotation({
    required this.id,
    required this.createdAt,
    required this.shape,
    required this.bounds,
    this.path = const [],
    this.note,
    this.color,
    this.screen,
    this.route,
  });

  /// アプリ生存期間中ユニークな連番 ID。
  final int id;
  final DateTime createdAt;

  /// 'rect' / 'arrow' / 'freehand' / 'point' / 'circle'
  final String shape;

  /// バウンディングボックス [x, y, w, h] (論理ピクセル)
  final List<double> bounds;

  /// 自由線 / 矢印用の経路。各点は [x, y]
  final List<List<double>> path;

  /// 人間が書き添えた指示文 ("ここにロックボタン" 等)
  final String? note;

  /// 描画色 (例 "#ff7b54")
  final String? color;

  /// 撮影時の screen / route。後で「どの画面に対する指示か」を辿れる。
  final String? screen;
  final String? route;

  Map<String, dynamic> toJson() => {
        'id': id,
        'createdAt': createdAt.toIso8601String(),
        'shape': shape,
        'bounds': bounds,
        if (path.isNotEmpty) 'path': path,
        if (note != null) 'note': note,
        if (color != null) 'color': color,
        if (screen != null) 'screen': screen,
        if (route != null) 'route': route,
      };

  factory Annotation.fromJson(Map<String, dynamic> j, int assignedId) {
    return Annotation(
      id: assignedId,
      createdAt: DateTime.now(),
      shape: (j['shape'] as String?) ?? 'rect',
      bounds: ((j['bounds'] as List?) ?? const [0, 0, 0, 0])
          .map((e) => (e as num).toDouble())
          .toList(),
      path: ((j['path'] as List?) ?? const [])
          .map<List<double>>((p) => (p as List)
              .map<double>((e) => (e as num).toDouble())
              .toList())
          .toList(),
      note: j['note'] as String?,
      color: j['color'] as String?,
      screen: j['screen'] as String?,
      route: j['route'] as String?,
    );
  }
}

/// 全 Annotation を保持するシングルトン。
/// Web ダッシュボードから POST されたものをここに溜め、`/annotations` と
/// MCP `get_annotations` で AI が取得する。
class AnnotationStore {
  AnnotationStore._();
  static final AnnotationStore instance = AnnotationStore._();

  /// 同時に保持する上限 (古いものから捨てる)
  static const int maxItems = 200;

  final List<Annotation> _items = [];
  int _nextId = 0;

  List<Annotation> get all => List.unmodifiable(_items);

  Annotation? byId(int id) {
    for (final a in _items) {
      if (a.id == id) return a;
    }
    return null;
  }

  /// 許容する shape (それ以外は ArgumentError)
  static const allowedShapes = {
    'rect', 'arrow', 'freehand', 'point', 'circle'
  };

  /// note の最大文字数 (UTF-16 単位)。これ以上は ArgumentError。
  static const int maxNoteLen = 2000;

  /// path 点数の上限 (freehand で「永遠にドラッグ」を防ぐ)
  static const int maxPathPoints = 2000;

  Annotation add(Map<String, dynamic> json) {
    _validate(json);
    final a = Annotation.fromJson(json, _nextId++);
    _items.add(a);
    while (_items.length > maxItems) {
      _items.removeAt(0);
    }
    return a;
  }

  /// 入力検証。問題があれば ArgumentError を投げる (DevServer 側で 400 を返す)。
  static void _validate(Map<String, dynamic> json) {
    final shape = json['shape'] as String?;
    if (shape == null) {
      throw ArgumentError('"shape" is required');
    }
    if (!allowedShapes.contains(shape)) {
      throw ArgumentError(
          '"shape" must be one of $allowedShapes, got "$shape"');
    }

    final bounds = json['bounds'];
    if (bounds is! List || bounds.length != 4) {
      throw ArgumentError('"bounds" must be [x, y, w, h]');
    }
    for (final v in bounds) {
      if (v is! num) {
        throw ArgumentError('"bounds" elements must be number');
      }
    }

    final note = json['note'];
    if (note != null) {
      if (note is! String) {
        throw ArgumentError('"note" must be string');
      }
      if (note.length > maxNoteLen) {
        throw ArgumentError(
            '"note" too long (max $maxNoteLen chars, got ${note.length})');
      }
    }

    final path = json['path'];
    if (path != null) {
      if (path is! List) {
        throw ArgumentError('"path" must be array of [x,y] points');
      }
      if (path.length > maxPathPoints) {
        throw ArgumentError(
            '"path" too long (max $maxPathPoints points, got ${path.length})');
      }
      for (final p in path) {
        if (p is! List || p.length != 2) {
          throw ArgumentError('each path point must be [x, y]');
        }
        for (final v in p) {
          if (v is! num) {
            throw ArgumentError('path coords must be number');
          }
        }
      }
    }
  }

  bool remove(int id) {
    final before = _items.length;
    _items.removeWhere((a) => a.id == id);
    return _items.length < before;
  }

  void clear() {
    _items.clear();
  }
}
