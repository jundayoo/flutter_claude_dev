import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 実機の現在画面を PNG として取得するためのヘルパー。
///
/// アプリ側で root Widget を [KumaRoot] でラップするか、
/// 任意の [GlobalKey] を [rootKey] に登録する必要がある。
///
/// ```dart
/// // main.dart
/// runApp(KumaRoot(child: MyApp()));
/// ```
///
/// ```bash
/// # Mac 側
/// curl http://127.0.0.1:8765/screenshot > shot.png
/// ```
class Screenshotter {
  Screenshotter._();
  static final Screenshotter instance = Screenshotter._();

  /// アプリ側で渡してもらう RepaintBoundary の GlobalKey。
  GlobalKey? rootKey;

  bool get isReady => rootKey?.currentContext != null;

  /// 現在の画面を PNG bytes で返す。未初期化なら null。
  ///
  /// [pixelRatio] 1.0 で論理ピクセル、2.0 等で高解像度。
  /// ファイルサイズと AI 入力コストのトレードオフ。
  Future<Uint8List?> capturePng({double pixelRatio = 1.0}) async {
    final key = rootKey;
    if (key == null) return null;
    final ctx = key.currentContext;
    if (ctx == null) return null;
    final ro = ctx.findRenderObject();
    if (ro is! RenderRepaintBoundary) return null;
    final image = await ro.toImage(pixelRatio: pixelRatio);
    try {
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      return byteData?.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  }
}

/// アプリ root を RepaintBoundary でラップしつつ [Screenshotter] に GlobalKey 登録。
///
/// ```dart
/// runApp(KumaRoot(child: MyApp()));
/// ```
class KumaRoot extends StatefulWidget {
  const KumaRoot({super.key, required this.child});
  final Widget child;

  @override
  State<KumaRoot> createState() => _KumaRootState();
}

class _KumaRootState extends State<KumaRoot> {
  final GlobalKey _boundaryKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    Screenshotter.instance.rootKey = _boundaryKey;
  }

  @override
  void dispose() {
    if (Screenshotter.instance.rootKey == _boundaryKey) {
      Screenshotter.instance.rootKey = null;
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      key: _boundaryKey,
      child: widget.child,
    );
  }
}
