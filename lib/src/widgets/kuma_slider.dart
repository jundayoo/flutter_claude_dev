import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'package:flutter_claude_dev/flutter_claude_dev.dart';

/// 連続値を操作する要素。BPM、Volume、Pan などに使う。
class KumaSlider extends StatefulWidget {
  final String id;
  final String label;
  final double value;
  final double min;
  final double max;
  final int? divisions;
  final ValueChanged<double> onChanged;
  final Widget Function(
      BuildContext, double current, ValueChanged<double>)? builder;
  final bool enabled;

  const KumaSlider({
    super.key,
    required this.id,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    this.divisions,
    this.builder,
    this.enabled = true,
  });

  @override
  State<KumaSlider> createState() => _KumaSliderState();
}

class _KumaSliderState extends State<KumaSlider> implements KumaInteractive {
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
      'type': 'slider',
      'value': widget.value,
      'min': widget.min,
      'max': widget.max,
      'divisions': widget.divisions,
      'enabled': widget.enabled,
      if (bounds != null) 'bounds': bounds,
    };
  }

  @override
  Future<dynamic> invoke(Map<String, dynamic> params) async {
    if (!widget.enabled) {
      throw 'Slider disabled: $id';
    }
    final raw = params['value'];
    if (raw == null) {
      throw 'Slider invoke requires "value" parameter';
    }
    final v = (raw is int ? raw.toDouble() : raw as double)
        .clamp(widget.min, widget.max);
    widget.onChanged(v);
    await SchedulerBinding.instance.endOfFrame;
    return {'ok': true, 'value': v};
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
  void didUpdateWidget(KumaSlider oldWidget) {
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
      child: widget.builder?.call(
            context,
            widget.value,
            widget.enabled ? widget.onChanged : (_) {},
          ) ??
          Slider(
            value: widget.value,
            min: widget.min,
            max: widget.max,
            divisions: widget.divisions,
            onChanged: widget.enabled ? widget.onChanged : null,
          ),
    );
  }
}
