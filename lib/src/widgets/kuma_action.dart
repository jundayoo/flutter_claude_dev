import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'package:flutter_claude_dev/flutter_claude_dev.dart';

/// タップ操作可能なボタンの基本。人間にはGestureDetectorとして振る舞い、
/// 同時に AI に対しては HTTP API `POST /action {id}` で発火可能。
class KumaAction extends StatefulWidget {
  final String id;
  final String label;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final Widget child;
  final bool enabled;

  const KumaAction({
    super.key,
    required this.id,
    required this.label,
    required this.onTap,
    required this.child,
    this.onLongPress,
    this.enabled = true,
  });

  @override
  State<KumaAction> createState() => _KumaActionState();
}

class _KumaActionState extends State<KumaAction> implements KumaInteractive {
  final GlobalKey _boundsKey = GlobalKey();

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

  @override
  Widget build(BuildContext context) {
    return KeyedSubtree(
      key: _boundsKey,
      child: GestureDetector(
        onTap: widget.enabled ? widget.onTap : null,
        onLongPress: widget.enabled ? widget.onLongPress : null,
        behavior: HitTestBehavior.opaque,
        child: widget.child,
      ),
    );
  }
}
