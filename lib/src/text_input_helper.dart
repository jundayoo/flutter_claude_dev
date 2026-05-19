import 'package:flutter/widgets.dart';

/// アプリ内の `EditableText` (TextField の中身) を発見・操作するヘルパー。
///
/// 通常 Flutter ではキーボードを介して入力するが、AI 主導テストでは
/// `controller.value` を直接書き換えるのが一番確実かつ高速。
/// IME を経由しないので絵文字も日本語も即入る。
class TextInputHelper {
  TextInputHelper._();

  /// 画面上のすべての EditableText を集める。
  /// [at] が指定された場合は、その論理座標に bounds が重なる要素のみを返す。
  static List<EditableText> findAll({Offset? at}) {
    final result = <EditableText>[];
    final root = WidgetsBinding.instance.rootElement;
    if (root == null) return result;

    void visit(Element e) {
      if (e.widget is EditableText) {
        final w = e.widget as EditableText;
        final ro = e.renderObject;
        if (at != null) {
          if (ro is RenderBox && ro.hasSize) {
            final pos = ro.localToGlobal(Offset.zero);
            final rect = Rect.fromLTWH(
                pos.dx, pos.dy, ro.size.width, ro.size.height);
            if (rect.contains(at)) {
              result.add(w);
            }
          }
        } else {
          result.add(w);
        }
      }
      e.visitChildren(visit);
    }

    root.visitChildren(visit);
    return result;
  }

  /// 現在 focus が当たっている EditableText を返す。
  /// TextField 等にタップで focus を当てた後に呼ぶ想定。
  static EditableText? focused() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return null;
    EditableText? hit;
    ctx.visitAncestorElements((e) {
      if (e.widget is EditableText) {
        hit = e.widget as EditableText;
        return false; // stop
      }
      return true;
    });
    return hit;
  }

  /// EditableText に text を設定する。
  /// [append]=true なら末尾追加、false (デフォルト) なら全置換。
  /// caret は末尾に移動する。
  static void setText(
    EditableText editable,
    String text, {
    bool append = false,
  }) {
    final controller = editable.controller;
    final newText = append ? controller.text + text : text;
    controller.value = TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(offset: newText.length),
    );
  }

  /// EditableText の bounds を取得 (見つからない場合 null)
  static Rect? boundsOf(EditableText editable) {
    final root = WidgetsBinding.instance.rootElement;
    if (root == null) return null;
    Rect? hit;
    void visit(Element e) {
      if (e.widget == editable) {
        final ro = e.renderObject;
        if (ro is RenderBox && ro.hasSize) {
          final pos = ro.localToGlobal(Offset.zero);
          hit = Rect.fromLTWH(pos.dx, pos.dy, ro.size.width, ro.size.height);
        }
      } else {
        e.visitChildren(visit);
      }
    }
    root.visitChildren(visit);
    return hit;
  }
}
