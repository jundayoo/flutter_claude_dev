import 'package:flutter/widgets.dart';

import 'action_registry.dart';

/// Widget Tree や Render Tree のスナップショットを JSON で吐き出す。
/// DevServer 経由で `GET /tree` `GET /find` 用に使う。
class DevInspector {
  DevInspector._();
  static final DevInspector instance = DevInspector._();

  /// 現在の Widget Tree を JSON にダンプ。
  /// 階層が深くなりすぎないよう `maxDepth` で制限。
  Map<String, dynamic> dumpTree({int maxDepth = 32}) {
    final root = WidgetsBinding.instance.rootElement;
    if (root == null) {
      return {'error': 'No root element'};
    }
    return {
      'screen': ActionRegistry.instance.currentScreen,
      'route': ActionRegistry.instance.currentRoute,
      'tree': _walk(root, 0, maxDepth),
    };
  }

  Map<String, dynamic> _walk(Element element, int depth, int maxDepth) {
    final widget = element.widget;
    final result = <String, dynamic>{
      'type': widget.runtimeType.toString(),
    };

    if (widget.key != null) {
      result['key'] = widget.key.toString();
    }

    // テキスト内容
    if (widget is Text) {
      if (widget.data != null) result['text'] = widget.data;
      if (widget.style?.fontSize != null) {
        result['fontSize'] = widget.style!.fontSize;
      }
      final color = widget.style?.color;
      if (color != null) {
        result['color'] = _colorToHex(color);
      }
    }
    if (widget is RichText) {
      result['text'] = widget.text.toPlainText();
    }

    // RenderBox 座標・サイズ
    final ro = element.renderObject;
    if (ro is RenderBox && ro.hasSize) {
      final pos = ro.localToGlobal(Offset.zero);
      result['bounds'] = {
        'x': pos.dx,
        'y': pos.dy,
        'w': ro.size.width,
        'h': ro.size.height,
      };
    }

    // Container/ColoredBox の色
    if (widget is ColoredBox) {
      result['backgroundColor'] = _colorToHex(widget.color);
    }
    if (widget is Container && widget.color != null) {
      result['backgroundColor'] = _colorToHex(widget.color!);
    }
    if (widget is DecoratedBox) {
      final dec = widget.decoration;
      if (dec is BoxDecoration && dec.color != null) {
        result['backgroundColor'] = _colorToHex(dec.color!);
      }
    }

    // Icon
    if (widget is Icon) {
      result['icon'] = widget.icon?.codePoint.toRadixString(16);
      if (widget.color != null) result['color'] = _colorToHex(widget.color!);
    }

    // Image asset
    if (widget is Image) {
      final image = widget.image;
      if (image is AssetImage) {
        result['assetName'] = image.assetName;
      }
    }

    // 子要素（最大深さ制限）
    if (depth < maxDepth) {
      final children = <Map<String, dynamic>>[];
      element.visitChildren((child) {
        children.add(_walk(child, depth + 1, maxDepth));
      });
      if (children.isNotEmpty) {
        result['children'] = children;
      }
    } else {
      // 切り詰め通知
      result['truncated'] = true;
    }

    return result;
  }

  /// テキストやWidget typeで要素を検索。`text`や`type`、`keyContains`で指定。
  List<Map<String, dynamic>> find({
    String? text,
    String? type,
    String? keyContains,
  }) {
    final results = <Map<String, dynamic>>[];
    final root = WidgetsBinding.instance.rootElement;
    if (root == null) return results;

    void visit(Element e) {
      final widget = e.widget;
      bool match = false;

      if (text != null) {
        if (widget is Text && widget.data == text) match = true;
        if (widget is Text && widget.data?.contains(text) == true) match = true;
      }
      if (type != null && widget.runtimeType.toString() == type) match = true;
      if (keyContains != null &&
          widget.key?.toString().contains(keyContains) == true) {
        match = true;
      }

      if (match) {
        final dump = _walk(e, 0, 2);
        results.add(dump);
      }

      e.visitChildren(visit);
    }

    root.visitChildren(visit);
    return results;
  }

  String _colorToHex(Color c) {
    final int r = (c.r * 255).round();
    final int g = (c.g * 255).round();
    final int b = (c.b * 255).round();
    final int a = (c.a * 255).round();
    if (a == 255) {
      return '#${r.toRadixString(16).padLeft(2, '0')}'
          '${g.toRadixString(16).padLeft(2, '0')}'
          '${b.toRadixString(16).padLeft(2, '0')}';
    }
    return '#${r.toRadixString(16).padLeft(2, '0')}'
        '${g.toRadixString(16).padLeft(2, '0')}'
        '${b.toRadixString(16).padLeft(2, '0')}'
        '${a.toRadixString(16).padLeft(2, '0')}';
  }
}
