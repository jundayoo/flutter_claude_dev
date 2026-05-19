import 'package:flutter/material.dart';

import '../action_registry.dart';
import '../kuma_interactive.dart';

/// Material 3 の [NavigationBar] を「見た目はそのまま、各タブに id を振る」
/// 形でラップした Widget。
///
/// AI 側からは `tap {id: 'tab-feed'}` のように `KumaInteractive` 経由で
/// タブ切り替えが可能。人間のタップは通常通り [NavigationBar] が処理する。
///
/// ```dart
/// KumaNavigationBar(
///   selectedIndex: _index,
///   onDestinationSelected: (i) => setState(() => _index = i),
///   destinations: const [
///     KumaNavDestination(id: 'tab-feed',    label: 'フィード',     icon: Icon(Icons.home)),
///     KumaNavDestination(id: 'tab-compose', label: '投稿',         icon: Icon(Icons.add_box)),
///     KumaNavDestination(id: 'tab-replies', label: '返信',         icon: Icon(Icons.reply)),
///     KumaNavDestination(id: 'tab-graph',   label: 'グラフ',       icon: Icon(Icons.show_chart)),
///     KumaNavDestination(id: 'tab-profile', label: 'プロフィール', icon: Icon(Icons.person)),
///   ],
/// )
/// ```
class KumaNavigationBar extends StatefulWidget {
  const KumaNavigationBar({
    super.key,
    required this.destinations,
    required this.selectedIndex,
    required this.onDestinationSelected,
    this.backgroundColor,
    this.elevation,
    this.shadowColor,
    this.surfaceTintColor,
    this.indicatorColor,
    this.indicatorShape,
    this.height,
    this.labelBehavior,
  });

  final List<KumaNavDestination> destinations;
  final int selectedIndex;
  final ValueChanged<int> onDestinationSelected;

  /// NavigationBar 透過プロパティ。
  final Color? backgroundColor;
  final double? elevation;
  final Color? shadowColor;
  final Color? surfaceTintColor;
  final Color? indicatorColor;
  final ShapeBorder? indicatorShape;
  final double? height;
  final NavigationDestinationLabelBehavior? labelBehavior;

  @override
  State<KumaNavigationBar> createState() => _KumaNavigationBarState();
}

/// [KumaNavigationBar] の各タブを表す。[NavigationDestination] の値ホルダ +
/// AI 側に公開するための `id`。
class KumaNavDestination {
  const KumaNavDestination({
    required this.id,
    required this.label,
    required this.icon,
    this.selectedIcon,
    this.tooltip,
  });

  final String id;
  final String label;
  final Widget icon;
  final Widget? selectedIcon;
  final String? tooltip;
}

class _KumaNavigationBarState extends State<KumaNavigationBar> {
  final GlobalKey _barKey = GlobalKey();
  final List<_TabAction> _actions = [];

  @override
  void initState() {
    super.initState();
    _syncActions();
    for (final a in _actions) {
      ActionRegistry.instance.register(a);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    for (final a in _actions) {
      ActionRegistry.instance.register(a, route: route);
    }
  }

  @override
  void didUpdateWidget(KumaNavigationBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldIds = oldWidget.destinations.map((d) => d.id).toSet();
    final newIds = widget.destinations.map((d) => d.id).toSet();
    for (final id in oldIds.difference(newIds)) {
      ActionRegistry.instance.unregister(id);
    }
    _syncActions();
    final route = ModalRoute.of(context);
    for (final a in _actions) {
      ActionRegistry.instance.register(a, route: route);
    }
  }

  @override
  void dispose() {
    for (final a in _actions) {
      ActionRegistry.instance.unregister(a.id);
    }
    super.dispose();
  }

  void _syncActions() {
    _actions
      ..clear()
      ..addAll(List.generate(widget.destinations.length, (i) {
        final d = widget.destinations[i];
        return _TabAction(
          id: d.id,
          label: d.label,
          index: i,
          totalCount: widget.destinations.length,
          isSelected: () => widget.selectedIndex == i,
          boundsResolver: _boundsForIndex,
          onSelected: (idx) => widget.onDestinationSelected(idx),
        );
      }));
  }

  Map<String, double>? _boundsForIndex(int i) {
    final ctx = _barKey.currentContext;
    if (ctx == null) return null;
    final ro = ctx.findRenderObject();
    if (ro is! RenderBox || !ro.hasSize) return null;
    final pos = ro.localToGlobal(Offset.zero);
    final perWidth = ro.size.width / widget.destinations.length;
    return {
      'x': pos.dx + perWidth * i,
      'y': pos.dy,
      'w': perWidth,
      'h': ro.size.height,
    };
  }

  @override
  Widget build(BuildContext context) {
    return KeyedSubtree(
      key: _barKey,
      child: NavigationBar(
        selectedIndex: widget.selectedIndex,
        onDestinationSelected: widget.onDestinationSelected,
        backgroundColor: widget.backgroundColor,
        elevation: widget.elevation,
        shadowColor: widget.shadowColor,
        surfaceTintColor: widget.surfaceTintColor,
        indicatorColor: widget.indicatorColor,
        indicatorShape: widget.indicatorShape,
        height: widget.height,
        labelBehavior: widget.labelBehavior,
        destinations: [
          for (final d in widget.destinations)
            NavigationDestination(
              icon: d.icon,
              label: d.label,
              selectedIcon: d.selectedIcon,
              tooltip: d.tooltip,
            ),
        ],
      ),
    );
  }
}

class _TabAction implements KumaInteractive {
  _TabAction({
    required this.id,
    required this.label,
    required this.index,
    required this.totalCount,
    required this.isSelected,
    required this.boundsResolver,
    required this.onSelected,
  });

  @override
  final String id;
  @override
  final String label;
  final int index;
  final int totalCount;
  final bool Function() isSelected;
  final Map<String, double>? Function(int) boundsResolver;
  final ValueChanged<int> onSelected;

  @override
  Map<String, dynamic> describe() {
    final b = boundsResolver(index);
    return {
      'id': id,
      'label': label,
      'type': 'tab',
      'index': index,
      'totalCount': totalCount,
      'selected': isSelected(),
      if (b != null) 'bounds': b,
    };
  }

  @override
  Future<dynamic> invoke(Map<String, dynamic> params) async {
    onSelected(index);
    return {'ok': true, 'selectedIndex': index};
  }
}
