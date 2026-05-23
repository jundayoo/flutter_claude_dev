import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../action_registry.dart';
import '../kuma_interactive.dart';
import '../kuma_overlay.dart';

/// `KumaOverlayPanel` の状態を外部から制御する controller。
///
/// ```dart
/// final ctrl = KumaOverlayPanelController();
/// ctrl.expand();   // パネル展開
/// ctrl.collapse(); // バブルに戻す
/// ctrl.toggle();
/// ```
class KumaOverlayPanelController extends ChangeNotifier {
  KumaOverlayPanelController({bool expanded = false}) : _expanded = expanded;

  bool _expanded;
  bool get expanded => _expanded;
  bool get collapsed => !_expanded;

  void expand() {
    if (_expanded) return;
    _expanded = true;
    notifyListeners();
  }

  void collapse() {
    if (!_expanded) return;
    _expanded = false;
    notifyListeners();
  }

  void toggle() {
    _expanded = !_expanded;
    notifyListeners();
  }
}

/// 「バブル ↔ パネル」の切替を 1 widget でまとめたコンポーネント。
///
/// - `collapsed`: バブル表示 (タップしたら expand)
/// - `expanded`: パネル表示 (中身は任意の Widget)
/// - 切替は controller か widget 内タップで
/// - サイズ変化は `AnimatedSize` で滑らかに
/// - 「Flutter 内のサイズ変化」と「OS Window サイズ変化」は別。
///   `onSizeRequested` で「いまこのくらいのサイズ欲しい」を expose するので、
///   呼び出し側 (flutter_overlay_window 等) がそれを受けて
///   `OverlayWindow.resizeOverlay(width, height)` を呼ぶ責務。
///
/// ## 典型使い方
/// ```dart
/// final panelCtrl = KumaOverlayPanelController();
///
/// KumaOverlayPanel(
///   id: 'main-panel',
///   label: 'メインパネル',
///   controller: panelCtrl,
///   collapsedSize: const Size(64, 64),
///   expandedSize: const Size(300, 480),
///   collapsed: const BubbleAvatar(),
///   expanded: const PanelBody(),  // ボタン群とか
///   onSizeRequested: (size) async {
///     await FlutterOverlayWindow.resizeOverlay(
///       size.width.toInt(), size.height.toInt(), true,
///     );
///   },
/// )
/// ```
///
/// AI 経由でも `tap {id: 'main-panel'}` で toggle、
/// `params: {'action': 'expand'}` / `'collapse'` で明示制御可。
class KumaOverlayPanel extends StatefulWidget {
  const KumaOverlayPanel({
    super.key,
    required this.id,
    required this.label,
    required this.collapsed,
    required this.expanded,
    required this.collapsedSize,
    required this.expandedSize,
    this.controller,
    this.onSizeRequested,
    this.onStateChanged,
    this.tapToToggle = true,
    this.animationDuration = const Duration(milliseconds: 200),
    this.autoResizeOverlay = true,
    this.autoDraggable = true,
  });

  final String id;
  final String label;
  final Widget collapsed;
  final Widget expanded;
  final Size collapsedSize;
  final Size expandedSize;

  /// 外部から open/close を制御したい場合に渡す。
  final KumaOverlayPanelController? controller;

  /// 「サイズ変えたい」要望が出た時に呼ばれる。
  /// OS Window のリサイズ責務は呼び出し側。
  final Future<void> Function(Size)? onSizeRequested;

  /// expand/collapse 切替時に呼ばれる callback。
  final void Function(bool expanded)? onStateChanged;

  /// collapsed 表示中にタップすると expand するか (default true)。
  final bool tapToToggle;

  /// AnimatedSize のアニメ時間。
  final Duration animationDuration;

  /// (v1.8.5) Android で動いてるとき、state 切替時に **自動で**
  /// `KumaOverlay.resize(targetSize)` を呼ぶ。
  /// これを忘れると Window サイズと Flutter widget tree のサイズが乖離して
  /// 「バブル描画なのに Window はフルスクリーンのまま、ドラッグで Window
  /// 全体が動く」現象が起きるため default true。
  /// `onSizeRequested` も並行で呼ぶので、両方使ってもいい。
  final bool autoResizeOverlay;

  /// (v1.8.9) state 切替時に native drag handler を **collapsed のみ有効**
  /// にする。expanded (パネル展開) ではドラッグ無効 + Flutter event が
  /// 通常通り流れる → ScrollView / TextField / 内部ボタンが動く。
  ///
  /// default `true`。これを false にすると、パネル展開時もバブルドラッグ
  /// handler が touch を全吸いするため、パネル内部のスクロール等が死ぬ。
  /// (`start(draggable: true)` で起動した場合のみ意味がある)
  final bool autoDraggable;

  @override
  State<KumaOverlayPanel> createState() => _KumaOverlayPanelState();
}

class _KumaOverlayPanelState extends State<KumaOverlayPanel>
    implements KumaInteractive {
  final GlobalKey _boundsKey = GlobalKey();
  late KumaOverlayPanelController _controller;
  bool _ownsController = false;

  @override
  String get id => widget.id;

  @override
  String get label => widget.label;

  @override
  void initState() {
    super.initState();
    _controller = widget.controller ?? KumaOverlayPanelController();
    _ownsController = widget.controller == null;
    _controller.addListener(_onControllerChange);
    ActionRegistry.instance.register(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    ActionRegistry.instance.register(this, route: ModalRoute.of(context));
  }

  @override
  void didUpdateWidget(KumaOverlayPanel old) {
    super.didUpdateWidget(old);
    if (old.id != widget.id) {
      ActionRegistry.instance.unregister(old.id);
      ActionRegistry.instance.register(this, route: ModalRoute.of(context));
    }
    if (old.controller != widget.controller) {
      old.controller?.removeListener(_onControllerChange);
      _controller.removeListener(_onControllerChange);
      if (_ownsController) _controller.dispose();
      _controller = widget.controller ?? KumaOverlayPanelController();
      _ownsController = widget.controller == null;
      _controller.addListener(_onControllerChange);
    }
  }

  void _onControllerChange() {
    setState(() {});
    widget.onStateChanged?.call(_controller.expanded);
    final target = _controller.expanded
        ? widget.expandedSize
        : widget.collapsedSize;

    // (v1.8.5) Android で動いてるなら KumaOverlay.resize を自動で呼ぶ。
    // Window と widget tree のサイズ乖離を構造的に防ぐ。
    if (widget.autoResizeOverlay && Platform.isAndroid) {
      unawaited(Future.microtask(() async {
        try {
          await KumaOverlay.resize(target);
        } catch (_) {}
      }));
    }

    // (v1.8.9) collapsed のみ draggable 有効。expanded では Flutter に
    // event を流して内部 ScrollView / TextField を動かす。
    if (widget.autoDraggable && Platform.isAndroid) {
      unawaited(Future.microtask(() async {
        try {
          await KumaOverlay.setDraggable(!_controller.expanded);
        } catch (_) {}
      }));
    }

    final cb = widget.onSizeRequested;
    if (cb != null) {
      // OS Window リサイズは async、エラーは握り潰さず再 throw しない (UI 阻害しない)
      unawaited(Future.microtask(() async {
        try {
          await cb(target);
        } catch (_) {}
      }));
    }
  }

  @override
  void dispose() {
    ActionRegistry.instance.unregister(id);
    _controller.removeListener(_onControllerChange);
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  @override
  Map<String, dynamic> describe() {
    Map<String, dynamic>? bounds;
    final ctx = _boundsKey.currentContext;
    if (ctx != null) {
      final ro = ctx.findRenderObject();
      if (ro is RenderBox && ro.hasSize) {
        final pos = ro.localToGlobal(Offset.zero);
        bounds = {
          'x': pos.dx,
          'y': pos.dy,
          'w': ro.size.width,
          'h': ro.size.height,
        };
      }
    }
    return {
      'id': id,
      'label': label,
      'type': 'overlayPanel',
      'expanded': _controller.expanded,
      if (bounds != null) 'bounds': bounds,
    };
  }

  @override
  Future<dynamic> invoke(Map<String, dynamic> params) async {
    final action = (params['action'] as String?) ?? 'toggle';
    switch (action) {
      case 'expand':
        _controller.expand();
        break;
      case 'collapse':
        _controller.collapse();
        break;
      case 'toggle':
      case 'tap':
        _controller.toggle();
        break;
      default:
        throw 'Unknown action for KumaOverlayPanel: $action';
    }
    return {'ok': true, 'action': action, 'expanded': _controller.expanded};
  }

  @override
  Widget build(BuildContext context) {
    final isExpanded = _controller.expanded;
    Widget body = AnimatedSize(
      duration: widget.animationDuration,
      curve: Curves.easeInOut,
      child: SizedBox(
        width: isExpanded ? widget.expandedSize.width : widget.collapsedSize.width,
        height: isExpanded ? widget.expandedSize.height : widget.collapsedSize.height,
        child: isExpanded ? widget.expanded : widget.collapsed,
      ),
    );
    if (widget.tapToToggle && !isExpanded) {
      body = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _controller.toggle,
        child: body,
      );
    }
    return KeyedSubtree(key: _boundsKey, child: body);
  }
}
