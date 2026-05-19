import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'package:flutter_claude_dev/flutter_claude_dev.dart';

/// ON/OFF を切り替える要素。Switch / Checkbox / カスタムトグルどれでもラップ可。
class KumaToggle extends StatefulWidget {
  final String id;
  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;
  final Widget Function(BuildContext, bool current, ValueChanged<bool>) builder;
  final bool enabled;

  const KumaToggle({
    super.key,
    required this.id,
    required this.label,
    required this.value,
    required this.onChanged,
    required this.builder,
    this.enabled = true,
  });

  @override
  State<KumaToggle> createState() => _KumaToggleState();
}

class _KumaToggleState extends State<KumaToggle> implements KumaInteractive {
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
      'type': 'toggle',
      'value': widget.value,
      'enabled': widget.enabled,
      if (bounds != null) 'bounds': bounds,
    };
  }

  @override
  Future<dynamic> invoke(Map<String, dynamic> params) async {
    if (!widget.enabled) {
      throw 'Toggle disabled: $id';
    }
    final newValue = params.containsKey('value')
        ? params['value'] as bool
        : !widget.value;
    widget.onChanged(newValue);
    await SchedulerBinding.instance.endOfFrame;
    return {'ok': true, 'value': newValue};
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
  void didUpdateWidget(KumaToggle oldWidget) {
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
      child: widget.builder(
          context, widget.value, widget.enabled ? widget.onChanged : (_) {}),
    );
  }
}
