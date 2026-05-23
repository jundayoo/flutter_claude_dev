import 'dart:async';

import 'package:flutter/material.dart';

import '../action_registry.dart';
import '../kuma_interactive.dart';
import '../kuma_overlay.dart';

/// フローティングバブルの典型実装。
///
/// (v1.8.8) **デフォルトで native drag モード**。
/// `KumaOverlay.start(draggable: true)` で起動された native handler が
/// `MotionEvent.rawX/Y` (OS 絶対座標) で drag / tap / longPress を判定し、
/// `KumaOverlay.bubbleEvents` Stream 経由でこの widget に通知される。
/// `e.position` 経由のフィードバックループは構造的に発生しない。
///
/// `useNativeDrag: false` にすると旧 Flutter Listener モードに戻る (legacy)。
/// Flutter Listener モードは `KumaOverlay.start(draggable: false)` 必須、
/// `onDragDelta` で呼出側が `KumaOverlay.moveTo` を呼ぶ責務 (これは
/// フィードバックループに陥るため非推奨)。
///
/// ## 典型使い方
/// ```dart
/// KumaOverlayBubble(
///   id: 'main-bubble',
///   label: 'バブル',
///   onTap: () => /* パネルを開く */,
///   onLongPress: () => /* メニュー出す */,
///   onDragDelta: (dx, dy) async {
///     _bubbleX += dx;
///     _bubbleY += dy;
///     await FlutterOverlayWindow.moveOverlay(
///       position: OverlayPosition(_bubbleX, _bubbleY),
///     );
///   },
///   child: Container(width: 64, height: 64,
///     decoration: BoxDecoration(
///       color: Colors.orange, shape: BoxShape.circle,
///     ),
///     child: Icon(Icons.smart_toy, color: Colors.white),
///   ),
/// )
/// ```
///
/// AI 経由でも `tap {id: 'main-bubble'}` で `onTap` を発火可能。
/// `params: {'action': 'longPress'}` で長押し相当。
class KumaOverlayBubble extends StatefulWidget {
  const KumaOverlayBubble({
    super.key,
    required this.id,
    required this.label,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.onDragStart,
    this.onDragDelta,
    this.onDragEnd,
    this.tapMaxDuration = const Duration(milliseconds: 250),
    this.longPressDuration = const Duration(milliseconds: 400),
    this.dragThreshold = 6.0,
    this.useNativeDrag = true,
  });

  final String id;
  final String label;
  final Widget child;

  /// 短いタップで発火 (drag や long press じゃない時のみ)。
  final VoidCallback? onTap;

  /// 長押しで発火 (移動しないまま [longPressDuration] 経過)。
  final VoidCallback? onLongPress;

  /// ドラッグ開始時。座標管理を始めるトリガとして使う。
  final VoidCallback? onDragStart;

  /// ドラッグ中の **差分** (前フレームからの delta) を通知。
  /// 呼び出し側は OS 座標を `+= dx, += dy` してオーバーレイ window を移動する。
  final void Function(double dx, double dy)? onDragDelta;

  /// ドラッグ終了時。snap 等の後処理に使う。
  final VoidCallback? onDragEnd;

  /// この時間内に指を離したら "tap" として扱う。
  final Duration tapMaxDuration;

  /// この時間動かなければ long press として扱う。
  final Duration longPressDuration;

  /// ここまで動いたら drag モードに入る (px、論理座標)。
  /// `useNativeDrag = true` の時は使われない (native 側で判定)。
  final double dragThreshold;

  /// (v1.8.8) **default true**。native drag handler の event を listen して
  /// callback を発火する。`KumaOverlay.start(draggable: true)` が前提。
  /// false にすると旧 Flutter Listener モード (フィードバックループ問題あり)。
  final bool useNativeDrag;

  @override
  State<KumaOverlayBubble> createState() => _KumaOverlayBubbleState();
}

class _KumaOverlayBubbleState extends State<KumaOverlayBubble>
    implements KumaInteractive {
  final GlobalKey _boundsKey = GlobalKey();

  // ジェスチャ状態
  int? _trackedPointerId;
  Offset? _downPosition;
  Offset? _lastPosition;
  DateTime? _downTime;
  bool _isDragging = false;
  Timer? _longPressTimer;
  bool _longPressFired = false;

  @override
  String get id => widget.id;

  @override
  String get label => widget.label;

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
      'type': 'overlayBubble',
      'isDragging': _isDragging,
      if (bounds != null) 'bounds': bounds,
    };
  }

  @override
  Future<dynamic> invoke(Map<String, dynamic> params) async {
    final action = (params['action'] as String?) ?? 'tap';
    switch (action) {
      case 'tap':
        widget.onTap?.call();
        break;
      case 'longPress':
        (widget.onLongPress ?? widget.onTap)?.call();
        break;
      default:
        throw 'Unknown action for KumaOverlayBubble: $action';
    }
    return {'ok': true, 'action': action};
  }

  StreamSubscription<KumaOverlayBubbleEvent>? _bubbleEventSub;

  @override
  void initState() {
    super.initState();
    ActionRegistry.instance.register(this);
    if (widget.useNativeDrag) {
      _bubbleEventSub = KumaOverlay.bubbleEvents.listen(_onNativeBubbleEvent);
    }
  }

  void _onNativeBubbleEvent(KumaOverlayBubbleEvent ev) {
    switch (ev.type) {
      case KumaOverlayBubbleEventType.tap:
        widget.onTap?.call();
        break;
      case KumaOverlayBubbleEventType.longPress:
        (widget.onLongPress ?? widget.onTap)?.call();
        break;
      case KumaOverlayBubbleEventType.dragStart:
        widget.onDragStart?.call();
        break;
      case KumaOverlayBubbleEventType.dragMove:
        // native は位置を直接更新済み。Dart 側で再計算する必要なし。
        // 互換のため onDragDelta があれば (0,0) で呼ばない (誤動作の元)。
        break;
      case KumaOverlayBubbleEventType.dragEnd:
        widget.onDragEnd?.call();
        break;
      case KumaOverlayBubbleEventType.unknown:
        break;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    ActionRegistry.instance.register(this, route: ModalRoute.of(context));
  }

  @override
  void didUpdateWidget(KumaOverlayBubble oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id) {
      ActionRegistry.instance.unregister(oldWidget.id);
      ActionRegistry.instance.register(this, route: ModalRoute.of(context));
    }
  }

  @override
  void dispose() {
    ActionRegistry.instance.unregister(id);
    _longPressTimer?.cancel();
    _bubbleEventSub?.cancel();
    super.dispose();
  }

  void _resetState() {
    _trackedPointerId = null;
    _downPosition = null;
    _lastPosition = null;
    _downTime = null;
    _isDragging = false;
    _longPressFired = false;
    _longPressTimer?.cancel();
    _longPressTimer = null;
  }

  void _onPointerDown(PointerDownEvent e) {
    if (_trackedPointerId != null) return; // 既に別指で追跡中 → ignore
    _trackedPointerId = e.pointer;
    _downPosition = e.position;
    _lastPosition = e.position;
    _downTime = DateTime.now();
    _isDragging = false;
    _longPressFired = false;
    if (widget.onLongPress != null) {
      _longPressTimer = Timer(widget.longPressDuration, () {
        if (!_isDragging &&
            _trackedPointerId == e.pointer &&
            !_longPressFired) {
          _longPressFired = true;
          widget.onLongPress?.call();
        }
      });
    }
  }

  void _onPointerMove(PointerMoveEvent e) {
    if (e.pointer != _trackedPointerId) return;
    final last = _lastPosition;
    if (last == null) return;
    final delta = e.position - last;
    _lastPosition = e.position;

    if (!_isDragging) {
      final totalMove = (e.position - (_downPosition ?? e.position)).distance;
      if (totalMove >= widget.dragThreshold) {
        _isDragging = true;
        _longPressTimer?.cancel();
        widget.onDragStart?.call();
      }
    }

    if (_isDragging) {
      widget.onDragDelta?.call(delta.dx, delta.dy);
    }
  }

  void _onPointerUp(PointerUpEvent e) {
    if (e.pointer != _trackedPointerId) return;
    final wasDragging = _isDragging;
    final downTime = _downTime;
    final duration =
        downTime != null ? DateTime.now().difference(downTime) : Duration.zero;

    _longPressTimer?.cancel();

    if (wasDragging) {
      widget.onDragEnd?.call();
    } else if (!_longPressFired && duration <= widget.tapMaxDuration) {
      widget.onTap?.call();
    }
    _resetState();
  }

  void _onPointerCancel(PointerCancelEvent e) {
    if (e.pointer != _trackedPointerId) return;
    if (_isDragging) {
      widget.onDragEnd?.call();
    }
    _resetState();
  }

  @override
  Widget build(BuildContext context) {
    // (v1.8.8) native drag モードでは Flutter Listener を一切付けない。
    // native の OnTouchListener が全ての event を吸う (return true)。
    if (widget.useNativeDrag) {
      return KeyedSubtree(key: _boundsKey, child: widget.child);
    }
    // legacy: Flutter Listener モード (フィードバックループ問題あり、非推奨)
    return KeyedSubtree(
      key: _boundsKey,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _onPointerDown,
        onPointerMove: _onPointerMove,
        onPointerUp: _onPointerUp,
        onPointerCancel: _onPointerCancel,
        child: widget.child,
      ),
    );
  }
}
