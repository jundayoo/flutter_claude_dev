import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_claude_dev/flutter_claude_dev.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('AnnotationStore', () {
    setUp(() {
      AnnotationStore.instance.clear();
    });

    test('add returns sequential ids', () {
      final a = AnnotationStore.instance.add({
        'shape': 'rect',
        'bounds': [0, 0, 10, 10],
        'note': 'first',
      });
      final b = AnnotationStore.instance.add({
        'shape': 'point',
        'bounds': [5, 5, 1, 1],
      });
      // 既存テストで残ってた id があると番号がずれるので、相対関係だけ確認
      expect(b.id, greaterThan(a.id));
      expect(a.note, 'first');
      expect(b.note, isNull);
    });

    test('rejects unknown shape', () {
      expect(
        () => AnnotationStore.instance.add({
          'shape': 'lol',
          'bounds': [0, 0, 1, 1],
        }),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('rejects bounds with wrong length', () {
      expect(
        () => AnnotationStore.instance.add({
          'shape': 'rect',
          'bounds': [0, 0, 1],
        }),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('rejects too-long note', () {
      expect(
        () => AnnotationStore.instance.add({
          'shape': 'rect',
          'bounds': [0, 0, 1, 1],
          'note': 'a' * (AnnotationStore.maxNoteLen + 1),
        }),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('rejects too-many path points', () {
      final tooLong = List.generate(
        AnnotationStore.maxPathPoints + 1,
        (i) => [i.toDouble(), i.toDouble()],
      );
      expect(
        () => AnnotationStore.instance.add({
          'shape': 'freehand',
          'bounds': [0, 0, 100, 100],
          'path': tooLong,
        }),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('remove by id', () {
      final a = AnnotationStore.instance.add({
        'shape': 'rect',
        'bounds': [0, 0, 1, 1],
      });
      expect(AnnotationStore.instance.remove(a.id), isTrue);
      expect(AnnotationStore.instance.remove(a.id), isFalse);
    });

    test('annotation round-trip via JSON', () {
      final a = AnnotationStore.instance.add({
        'shape': 'arrow',
        'bounds': [10, 20, 30, 40],
        'path': [
          [10, 20],
          [40, 60]
        ],
        'note': 'roundtrip',
        'screen': 'HomeScreen',
      });
      final json = a.toJson();
      expect(json['shape'], 'arrow');
      expect(json['bounds'], [10.0, 20.0, 30.0, 40.0]);
      expect(json['note'], 'roundtrip');
      expect(json['screen'], 'HomeScreen');
    });
  });

  group('IncidentTracker', () {
    setUp(() => IncidentTracker.instance.clear());

    test('capture appends with sequential id', () async {
      final a = await IncidentTracker.instance.capture(error: 'e1');
      final b = await IncidentTracker.instance.capture(error: 'e2');
      expect(b.id, greaterThan(a.id));
      expect(IncidentTracker.instance.all, hasLength(2));
    });

    test('ring buffer caps at maxIncidents', () async {
      for (var i = 0; i < IncidentTracker.maxIncidents + 5; i++) {
        await IncidentTracker.instance.capture(error: 'e$i');
      }
      expect(
        IncidentTracker.instance.all.length,
        IncidentTracker.maxIncidents,
      );
    });

    test('byId returns the right one or null', () async {
      final a = await IncidentTracker.instance.capture(error: 'x');
      expect(IncidentTracker.instance.byId(a.id), isNotNull);
      expect(IncidentTracker.instance.byId(999999), isNull);
    });

    test('flush() awaits in-flight captures', () async {
      // ignore: unawaited_futures
      IncidentTracker.instance.capture(error: 'race1');
      // ignore: unawaited_futures
      IncidentTracker.instance.capture(error: 'race2');
      await IncidentTracker.instance.flush();
      expect(IncidentTracker.instance.all, hasLength(2));
    });
  });

  group('BaselineStore', () {
    setUp(() => BaselineStore.instance.clear());

    test('save/get/listing round-trip', () {
      final png = Uint8List.fromList([137, 80, 78, 71]); // 偽 PNG header
      BaselineStore.instance.save('home', png);
      expect(BaselineStore.instance.get('home'), isNotNull);
      expect(BaselineStore.instance.listing(), hasLength(1));
      expect(BaselineStore.instance.remove('home'), isTrue);
      expect(BaselineStore.instance.get('home'), isNull);
    });
  });

  group('ActionRegistry', () {
    setUp(() {
      for (final a in ActionRegistry.instance.all().toList()) {
        ActionRegistry.instance.unregister(a.id);
      }
    });

    test('register / get / invoke', () async {
      final fake = _FakeInteractive('btn-1', 'Button 1');
      ActionRegistry.instance.register(fake);
      expect(ActionRegistry.instance.get('btn-1'), same(fake));
      expect(ActionRegistry.instance.count, 1);
      final r = await ActionRegistry.instance.invoke('btn-1', {});
      expect(r, 'invoked btn-1');
    });

    test('invoke throws ActionNotFound for unknown id', () async {
      expect(
        () => ActionRegistry.instance.invoke('no-such', {}),
        throwsA(isA<ActionNotFound>()),
      );
    });

    // v1.4: Route-aware filtering
    test('routeless registration is always visible', () {
      final fake = _FakeInteractive('btn-x', 'X');
      ActionRegistry.instance.register(fake);
      expect(ActionRegistry.instance.isVisible('btn-x'), isTrue);
      expect(
        ActionRegistry.instance.all(visibleOnly: true).map((a) => a.id),
        contains('btn-x'),
      );
    });

    test('visibleOnly filters out non-current routes', () {
      final current = _FakeInteractive('btn-current', 'C');
      final hidden = _FakeInteractive('btn-hidden', 'H');
      ActionRegistry.instance.register(
        current,
        route: _FakeRoute<void>(fakeCurrent: true),
      );
      ActionRegistry.instance.register(
        hidden,
        route: _FakeRoute<void>(fakeCurrent: false),
      );
      expect(ActionRegistry.instance.count, 2);
      expect(ActionRegistry.instance.countVisible(), 1);
      expect(ActionRegistry.instance.isVisible('btn-current'), isTrue);
      expect(ActionRegistry.instance.isVisible('btn-hidden'), isFalse);

      final visibleIds = ActionRegistry.instance
          .all(visibleOnly: true)
          .map((a) => a.id)
          .toList();
      expect(visibleIds, ['btn-current']);

      // visibleOnly=false (default) returns all.
      final allIds =
          ActionRegistry.instance.all().map((a) => a.id).toSet();
      expect(allIds, {'btn-current', 'btn-hidden'});
    });

    test('re-register same instance updates only route', () {
      final fake = _FakeInteractive('btn-r', 'R');
      ActionRegistry.instance.register(fake);
      ActionRegistry.instance.register(
        fake,
        route: _FakeRoute<void>(fakeCurrent: false),
      );
      expect(ActionRegistry.instance.count, 1);
      expect(ActionRegistry.instance.isVisible('btn-r'), isFalse);
    });

    test('invoke still works regardless of visibility', () async {
      final hidden = _FakeInteractive('btn-h', 'H');
      ActionRegistry.instance.register(
        hidden,
        route: _FakeRoute<void>(fakeCurrent: false),
      );
      final r = await ActionRegistry.instance.invoke('btn-h', {});
      expect(r, 'invoked btn-h');
    });
  });

  _bridgeTests();
  _overlayPanelControllerTests();

  group('StateObserverRegistry', () {
    tearDown(() => StateObserverRegistry.register(null));

    test('latest is empty when no bridge', () {
      StateObserverRegistry.register(null);
      expect(StateObserverRegistry.latest, isEmpty);
    });

    test('bridge.latest is exposed', () {
      StateObserverRegistry.register(_FakeBridge({'k': 1, 'n': 'hi'}));
      expect(StateObserverRegistry.latest['k'], 1);
      expect(StateObserverRegistry.latest['n'], 'hi');
    });
  });
}

class _FakeInteractive implements KumaInteractive {
  _FakeInteractive(this.id, this.label);
  @override
  final String id;
  @override
  final String label;
  @override
  Map<String, dynamic> describe() => {'id': id, 'label': label};
  @override
  Future<dynamic> invoke(Map<String, dynamic> params) async => 'invoked $id';
}

class _FakeBridge implements StateObserverBridge {
  _FakeBridge(this._map);
  final Map<String, dynamic> _map;
  @override
  Map<String, dynamic> get latest => Map.unmodifiable(_map);
}

class _FakeRoute<T> extends Route<T> {
  _FakeRoute({required this.fakeCurrent});
  final bool fakeCurrent;
  @override
  bool get isCurrent => fakeCurrent;
}

// v1.6: KumaOverlayPanelController tests
void _overlayPanelControllerTests() {
  group('KumaOverlayPanelController', () {
    test('default state is collapsed', () {
      final c = KumaOverlayPanelController();
      expect(c.expanded, isFalse);
      expect(c.collapsed, isTrue);
    });

    test('initial expanded=true is respected', () {
      final c = KumaOverlayPanelController(expanded: true);
      expect(c.expanded, isTrue);
    });

    test('expand / collapse / toggle update state and notify', () {
      final c = KumaOverlayPanelController();
      var count = 0;
      c.addListener(() => count++);

      c.expand();
      expect(c.expanded, isTrue);
      expect(count, 1);

      // expand 2 回目は no-op (state 同じなので)
      c.expand();
      expect(count, 1);

      c.collapse();
      expect(c.expanded, isFalse);
      expect(count, 2);

      c.toggle();
      expect(c.expanded, isTrue);
      expect(count, 3);

      c.toggle();
      expect(c.expanded, isFalse);
      expect(count, 4);
    });
  });
}

// v1.5: KumaOverlayBridge tests (in-process handler / publish 配信)
void _bridgeTests() {
  group('KumaOverlayBridge', () {
    setUp(() => KumaOverlayBridge.instance.resetForTesting());

    test('listen + handleIncomingRequest dispatches to handler', () async {
      KumaOverlayBridge.instance.listen('echo', (payload) async {
        return {'received': payload};
      });
      final result = await KumaOverlayBridge.instance
          .handleIncomingRequest('echo', {'hello': 'world'});
      expect(result, {
        'received': {'hello': 'world'}
      });
    });

    test('handleIncomingRequest throws BridgeError for unknown channel', () {
      expect(
        () =>
            KumaOverlayBridge.instance.handleIncomingRequest('nope', null),
        throwsA(isA<BridgeError>()),
      );
    });

    test('unlisten removes handler', () async {
      KumaOverlayBridge.instance.listen('x', (_) async => 1);
      expect(KumaOverlayBridge.instance.hasHandler('x'), isTrue);
      KumaOverlayBridge.instance.unlisten('x');
      expect(KumaOverlayBridge.instance.hasHandler('x'), isFalse);
    });

    test('publish + getOrCreatePublishStream broadcasts to subscribers',
        () async {
      final stream =
          KumaOverlayBridge.instance.getOrCreatePublishStream('pos');
      final received = <dynamic>[];
      final sub = stream.stream.listen(received.add);
      KumaOverlayBridge.instance.publish('pos', {'x': 1});
      KumaOverlayBridge.instance.publish('pos', {'x': 2});
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(received, [
        {'x': 1},
        {'x': 2}
      ]);
      await sub.cancel();
    });

    test('publish on channel with no subscribers does not throw', () {
      // 誰も listen してなくても落ちないこと
      expect(
        () => KumaOverlayBridge.instance.publish('lonely', {'a': 1}),
        returnsNormally,
      );
    });
  });
}
