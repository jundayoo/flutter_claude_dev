import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'package:flutter_claude_dev/flutter_claude_dev.dart';

/// テキスト入力フィールド。AI からは `{ "text": "..." }` で値を設定可能。
class KumaInput extends StatefulWidget {
  final String id;
  final String label;
  final String value;
  final ValueChanged<String> onChanged;
  final String? placeholder;
  final InputDecoration? decoration;
  final bool multiline;
  final bool enabled;

  const KumaInput({
    super.key,
    required this.id,
    required this.label,
    required this.value,
    required this.onChanged,
    this.placeholder,
    this.decoration,
    this.multiline = false,
    this.enabled = true,
  });

  @override
  State<KumaInput> createState() => _KumaInputState();
}

class _KumaInputState extends State<KumaInput> implements KumaInteractive {
  final GlobalKey _boundsKey = GlobalKey();
  late TextEditingController _controller;

  @override
  String get id => widget.id;

  @override
  String get label => widget.label;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.value);
    ActionRegistry.instance.register(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    ActionRegistry.instance.register(this, route: ModalRoute.of(context));
  }

  @override
  void didUpdateWidget(KumaInput oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id) {
      ActionRegistry.instance.unregister(oldWidget.id);
      ActionRegistry.instance.register(this, route: ModalRoute.of(context));
    }
    if (oldWidget.value != widget.value && _controller.text != widget.value) {
      _controller.text = widget.value;
    }
  }

  @override
  void dispose() {
    ActionRegistry.instance.unregister(id);
    _controller.dispose();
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
      'type': 'input',
      'value': _controller.text,
      'placeholder': widget.placeholder,
      'multiline': widget.multiline,
      'enabled': widget.enabled,
      if (bounds != null) 'bounds': bounds,
    };
  }

  @override
  Future<dynamic> invoke(Map<String, dynamic> params) async {
    if (!widget.enabled) {
      throw 'Input disabled: $id';
    }
    final text = params['text'] as String?;
    if (text == null) {
      throw 'Input invoke requires "text" parameter';
    }
    _controller.text = text;
    widget.onChanged(text);
    await SchedulerBinding.instance.endOfFrame;
    return {'ok': true, 'text': text};
  }

  @override
  Widget build(BuildContext context) {
    return KeyedSubtree(
      key: _boundsKey,
      child: TextField(
        controller: _controller,
        onChanged: widget.onChanged,
        enabled: widget.enabled,
        maxLines: widget.multiline ? null : 1,
        decoration: widget.decoration ??
            InputDecoration(
              hintText: widget.placeholder,
              labelText: widget.label,
            ),
      ),
    );
  }
}
