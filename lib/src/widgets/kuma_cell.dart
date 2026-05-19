import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'package:flutter_claude_dev/flutter_claude_dev.dart';

/// LoopGrid の1セルなど、状態を持ったタップ可能要素。
class KumaCell extends StatefulWidget {
  final String id;
  final String label;
  final String state; // "empty" / "playing" / "queued" / "stopped"
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final Widget child;
  final Map<String, dynamic> extras;

  const KumaCell({
    super.key,
    required this.id,
    required this.label,
    required this.state,
    required this.onTap,
    required this.child,
    this.onLongPress,
    this.extras = const {},
  });

  @override
  State<KumaCell> createState() => _KumaCellState();
}

class _KumaCellState extends State<KumaCell> implements KumaInteractive {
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
      'type': 'cell',
      'state': widget.state,
      'longPressAvailable': widget.onLongPress != null,
      ...widget.extras,
      if (bounds != null) 'bounds': bounds,
    };
  }

  @override
  Future<dynamic> invoke(Map<String, dynamic> params) async {
    final action = params['action'] as String? ?? 'tap';
    switch (action) {
      case 'tap':
        widget.onTap();
        break;
      case 'longPress':
        (widget.onLongPress ?? widget.onTap)();
        break;
      default:
        throw 'Unknown cell action: $action';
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
  void didUpdateWidget(KumaCell oldWidget) {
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
        onTap: widget.onTap,
        onLongPress: widget.onLongPress,
        behavior: HitTestBehavior.opaque,
        child: widget.child,
      ),
    );
  }
}
