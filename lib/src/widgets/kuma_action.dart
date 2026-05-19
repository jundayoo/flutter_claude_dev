import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'package:flutter_claude_dev/flutter_claude_dev.dart';

/// タップ操作可能なボタンの基本。人間にはGestureDetectorとして振る舞い、
/// 同時に AI に対しては HTTP API `POST /action {id}` で発火可能。
///
/// v1.4.1: タップ押下時のスケールアニメーション (touch feedback) を内蔵。
/// デフォで有効。外部で `ScaleOnTap` 等を自前で持っている場合は
/// `pressAnimation: false` で OFF にする。
class KumaAction extends StatefulWidget {
  final String id;
  final String label;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final Widget child;
  final bool enabled;

  /// 押下時にスケール縮みアニメを再生するか (デフォ true)。
  final bool pressAnimation;

  /// 押下中のスケール (デフォ 0.96)。
  final double pressedScale;

  /// スケール遷移の長さ (デフォ 100ms)。
  final Duration pressAnimationDuration;

  const KumaAction({
    super.key,
    required this.id,
    required this.label,
    required this.onTap,
    required this.child,
    this.onLongPress,
    this.enabled = true,
    this.pressAnimation = true,
    this.pressedScale = 0.96,
    this.pressAnimationDuration = const Duration(milliseconds: 100),
  });

  @override
  State<KumaAction> createState() => _KumaActionState();
}

class _KumaActionState extends State<KumaAction> implements KumaInteractive {
  final GlobalKey _boundsKey = GlobalKey();
  bool _pressed = false;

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
      'type': 'button',
      'enabled': widget.enabled,
      'longPressAvailable': widget.onLongPress != null,
      if (bounds != null) 'bounds': bounds,
    };
  }

  @override
  Future<dynamic> invoke(Map<String, dynamic> params) async {
    if (!widget.enabled) {
      throw 'Action disabled: $id';
    }
    final action = params['action'] as String? ?? 'tap';
    switch (action) {
      case 'tap':
        widget.onTap();
        break;
      case 'longPress':
        if (widget.onLongPress != null) {
          widget.onLongPress!();
        } else {
          widget.onTap();
        }
        break;
      default:
        throw 'Unknown action: $action';
    }
    await SchedulerBinding.instance.endOfFrame;
    return {'ok': true, 'action': action};
  }

  @override
  void initState() {
    super.initState();
    ActionRegistry.instance.register(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    ActionRegistry.instance.register(this, route: ModalRoute.of(context));
  }

  @override
  void didUpdateWidget(KumaAction oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id) {
      ActionRegistry.instance.unregister(oldWidget.id);
      ActionRegistry.instance.register(this, route: ModalRoute.of(context));
    }
  }

  @override
  void dispose() {
    ActionRegistry.instance.unregister(id);
    super.dispose();
  }

  void _setPressed(bool v) {
    if (!widget.pressAnimation) return;
    if (_pressed == v) return;
    setState(() => _pressed = v);
  }

  @override
  Widget build(BuildContext context) {
    Widget body = widget.child;
    if (widget.pressAnimation) {
      body = AnimatedScale(
        scale: _pressed ? widget.pressedScale : 1.0,
        duration: widget.pressAnimationDuration,
        curve: Curves.easeOut,
        child: body,
      );
    }
    return KeyedSubtree(
      key: _boundsKey,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: widget.enabled ? (_) => _setPressed(true) : null,
        onTapUp: widget.enabled ? (_) => _setPressed(false) : null,
        onTapCancel: widget.enabled ? () => _setPressed(false) : null,
        onTap: widget.enabled ? widget.onTap : null,
        onLongPressStart:
            widget.enabled ? (_) => _setPressed(true) : null,
        onLongPressEnd: widget.enabled ? (_) => _setPressed(false) : null,
        onLongPress: widget.enabled ? widget.onLongPress : null,
        child: body,
      ),
    );
  }
}
