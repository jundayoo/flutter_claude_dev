import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'package:flutter_claude_dev/flutter_claude_dev.dart';

class PickerOption {
  final String id;
  final String label;
  const PickerOption({required this.id, required this.label});

  Map<String, dynamic> toJson() => {'id': id, 'label': label};
}

/// 選択肢から1つを選ぶ要素（楽器選択、テンプレ選択、AIキャラ選択など）。
class KumaPicker extends StatefulWidget {
  final String id;
  final String label;
  final String? selectedId;
  final List<PickerOption> options;
  final ValueChanged<String> onSelected;
  final Widget Function(BuildContext, String? selected,
      ValueChanged<String> onSelect, List<PickerOption> options)? builder;

  const KumaPicker({
    super.key,
    required this.id,
    required this.label,
    required this.options,
    required this.onSelected,
    this.selectedId,
    this.builder,
  });

  @override
  State<KumaPicker> createState() => _KumaPickerState();
}

class _KumaPickerState extends State<KumaPicker> implements KumaInteractive {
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
      'type': 'picker',
      'selectedId': widget.selectedId,
      'options': widget.options.map((o) => o.toJson()).toList(),
      if (bounds != null) 'bounds': bounds,
    };
  }

  @override
  Future<dynamic> invoke(Map<String, dynamic> params) async {
    final selected = params['selected'] as String?;
    if (selected == null) {
      throw 'Picker invoke requires "selected" parameter';
    }
    final exists = widget.options.any((o) => o.id == selected);
    if (!exists) {
      throw 'Picker option not found: $selected';
    }
    widget.onSelected(selected);
    await SchedulerBinding.instance.endOfFrame;
    return {'ok': true, 'selected': selected};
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
  void didUpdateWidget(KumaPicker oldWidget) {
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
            widget.selectedId,
            widget.onSelected,
            widget.options,
          ) ??
          _defaultBuilder(context),
    );
  }

  Widget _defaultBuilder(BuildContext context) {
    return Wrap(
      spacing: 8,
      children: widget.options.map((opt) {
        final selected = opt.id == widget.selectedId;
        return ChoiceChip(
          label: Text(opt.label),
          selected: selected,
          onSelected: (_) => widget.onSelected(opt.id),
        );
      }).toList(),
    );
  }
}
