import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:image/image.dart' as img;

/// 名前付きでスクショの「基準画像」を保持し、現在画面との pixel diff を取れる。
///
/// 用途: ビジュアル回帰テスト。
///   1. UI が正しい状態で `POST /baseline/save?name=home_initial`
///   2. コード変更後、`GET /baseline/diff?name=home_initial` で
///      変化のある pixel が赤くハイライトされた PNG が返る
///   3. 想定外の見た目変化を一目で検出できる
class BaselineStore {
  BaselineStore._();
  static final BaselineStore instance = BaselineStore._();

  final Map<String, _BaselineEntry> _baselines = {};

  void save(String name, Uint8List png) {
    _baselines[name] = _BaselineEntry(
      png: png,
      savedAt: DateTime.now(),
    );
  }

  Uint8List? get(String name) => _baselines[name]?.png;

  bool remove(String name) => _baselines.remove(name) != null;

  void clear() => _baselines.clear();

  List<Map<String, dynamic>> listing() => _baselines.entries
      .map((e) => {
            'name': e.key,
            'bytes': e.value.png.length,
            'savedAt': e.value.savedAt.toIso8601String(),
          })
      .toList();

  /// **非同期版** baseline と現在 PNG の pixel diff を生成 (別 isolate で実行)。
  /// 250万 pixel 級のスクショでも UI スレッドをブロックしない。
  Future<Map<String, dynamic>?> diffAsync(
    String name,
    Uint8List currentPng, {
    int threshold = 30,
  }) async {
    final baseline = get(name);
    if (baseline == null) return null;
    return await compute(
      _runDiffInIsolate,
      _DiffArgs(baseline, currentPng, threshold),
    );
  }

  /// 同期版 (旧 API、互換のため残す)。
  /// UI スレッドで走るので大きい画像では避ける。新規コードは [diffAsync] を使え。
  ///
  /// 同じ pixel: 元画像をグレースケール半透明で表示
  /// 違う pixel: 赤でハイライト
  ///
  /// [threshold]: RGB 合計の差がこの値を超えたら「違う」と判定 (0-765)
  ///   default 30 (微小なアンチエイリアス差を許容)
  ///
  /// 戻り値: { 'png': Uint8List, 'diffPixels': int, 'totalPixels': int,
  ///          'diffRatio': double, 'sizeChanged': bool }
  Map<String, dynamic>? diff(
    String name,
    Uint8List currentPng, {
    int threshold = 30,
  }) {
    final baselinePng = get(name);
    if (baselinePng == null) return null;

    final a = img.decodePng(baselinePng);
    final b0 = img.decodePng(currentPng);
    if (a == null || b0 == null) return null;

    final width = a.width;
    final height = a.height;
    final sizeChanged = b0.width != width || b0.height != height;
    final b = sizeChanged
        ? img.copyResize(b0, width: width, height: height)
        : b0;

    final out = img.Image(width: width, height: height);
    var diffCount = 0;
    final totalCount = width * height;

    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final pa = a.getPixel(x, y);
        final pb = b.getPixel(x, y);
        final dr = (pa.r - pb.r).abs();
        final dg = (pa.g - pb.g).abs();
        final db = (pa.b - pb.b).abs();
        final delta = dr + dg + db;

        if (delta > threshold) {
          // 違う pixel: 赤でハイライト (元画像を背景にして半透明赤を重ねる)
          final avg = ((pa.r + pa.g + pa.b) / 3).round();
          // 元のグレースケールに赤チャンネルだけ強める
          out.setPixelRgba(x, y, 255, (avg * 0.3).round(),
              (avg * 0.3).round(), 255);
          diffCount++;
        } else {
          // 同じ: 元画像のグレースケールを薄く
          final avg = ((pa.r + pa.g + pa.b) / 3).round();
          final dim = (avg * 0.5).round();
          out.setPixelRgba(x, y, dim, dim, dim, 255);
        }
      }
    }

    final pngBytes = Uint8List.fromList(img.encodePng(out));
    return {
      'png': pngBytes,
      'diffPixels': diffCount,
      'totalPixels': totalCount,
      'diffRatio': diffCount / totalCount,
      'sizeChanged': sizeChanged,
      'baselineSize': [width, height],
      'currentSize': [b0.width, b0.height],
    };
  }
}

class _BaselineEntry {
  _BaselineEntry({required this.png, required this.savedAt});
  final Uint8List png;
  final DateTime savedAt;
}

/// `compute()` で別 isolate に渡すための args (top-level でないと shipping できない)
class _DiffArgs {
  _DiffArgs(this.baseline, this.current, this.threshold);
  final Uint8List baseline;
  final Uint8List current;
  final int threshold;
}

/// 別 isolate で実行される diff 本体。
/// 戻り値の Map は 'png' を Uint8List で含む (sendable)。
Map<String, dynamic>? _runDiffInIsolate(_DiffArgs args) {
  final a = img.decodePng(args.baseline);
  final b0 = img.decodePng(args.current);
  if (a == null || b0 == null) return null;

  final width = a.width;
  final height = a.height;
  final sizeChanged = b0.width != width || b0.height != height;
  final b = sizeChanged
      ? img.copyResize(b0, width: width, height: height)
      : b0;

  final out = img.Image(width: width, height: height);
  var diffCount = 0;
  final totalCount = width * height;
  final threshold = args.threshold;

  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final pa = a.getPixel(x, y);
      final pb = b.getPixel(x, y);
      final dr = (pa.r - pb.r).abs();
      final dg = (pa.g - pb.g).abs();
      final db = (pa.b - pb.b).abs();
      final delta = dr + dg + db;
      if (delta > threshold) {
        final avg = ((pa.r + pa.g + pa.b) / 3).round();
        out.setPixelRgba(x, y, 255, (avg * 0.3).round(),
            (avg * 0.3).round(), 255);
        diffCount++;
      } else {
        final avg = ((pa.r + pa.g + pa.b) / 3).round();
        final dim = (avg * 0.5).round();
        out.setPixelRgba(x, y, dim, dim, dim, 255);
      }
    }
  }

  return {
    'png': Uint8List.fromList(img.encodePng(out)),
    'diffPixels': diffCount,
    'totalPixels': totalCount,
    'diffRatio': diffCount / totalCount,
    'sizeChanged': sizeChanged,
    'baselineSize': [width, height],
    'currentSize': [b0.width, b0.height],
  };
}
