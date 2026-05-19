import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// Flutter 内部から座標指定でジェスチャを発火するヘルパー。
///
/// GestureBinding.handlePointerEvent を直接叩いて、tap / long press / swipe
/// などを実機の指タッチと同等にシミュレートする。
///
/// **座標は論理ピクセル (logical pixel)**。`Screenshotter` の screenSize や
/// `DevInspector.flatSnapshot` の bounds と同じ座標系。devicePixelRatio
/// での変換は不要。
///
/// 例: snapshot で `bounds:[71, 487, 77, 18]` だった要素の中心は
///     (71+77/2, 487+18/2) = (109.5, 496) → そのまま tap() に投げる。
///
/// 内部実装: `PointerDownEvent.position` は logical pixel を期待しており、
/// Flutter の Gesture system がそれを RenderObject の hit-test に解決する。
/// adb shell input tap (こちらは **物理ピクセル**) とは異なる点に注意。
class GestureSimulator {
  GestureSimulator._();
  static final GestureSimulator instance = GestureSimulator._();

  int _nextPointer = 1000;

  int _allocatePointer() => _nextPointer++;

  PointerDownEvent _down(Offset pos, int pointer) => PointerDownEvent(
        pointer: pointer,
        position: pos,
        timeStamp: _now(),
      );

  PointerMoveEvent _move(Offset pos, int pointer, Offset delta) =>
      PointerMoveEvent(
        pointer: pointer,
        position: pos,
        delta: delta,
        timeStamp: _now(),
      );

  PointerUpEvent _up(Offset pos, int pointer) => PointerUpEvent(
        pointer: pointer,
        position: pos,
        timeStamp: _now(),
      );

  Duration _now() => SchedulerBinding.instance.currentSystemFrameTimeStamp;

  /// 単発タップ
  Future<void> tap(Offset position) async {
    final p = _allocatePointer();
    GestureBinding.instance.handlePointerEvent(_down(position, p));
    await Future.delayed(const Duration(milliseconds: 60));
    GestureBinding.instance.handlePointerEvent(_up(position, p));
  }

  /// ダブルタップ
  Future<void> doubleTap(Offset position) async {
    await tap(position);
    await Future.delayed(const Duration(milliseconds: 100));
    await tap(position);
  }

  /// 長押し
  Future<void> longPress(
    Offset position, {
    Duration hold = const Duration(milliseconds: 600),
  }) async {
    final p = _allocatePointer();
    GestureBinding.instance.handlePointerEvent(_down(position, p));
    await Future.delayed(hold);
    GestureBinding.instance.handlePointerEvent(_up(position, p));
  }

  /// スワイプ / ドラッグ (steps = 中間点の数、多いほどなめらか)
  Future<void> swipe({
    required Offset from,
    required Offset to,
    Duration duration = const Duration(milliseconds: 300),
    int steps = 20,
  }) async {
    final p = _allocatePointer();
    GestureBinding.instance.handlePointerEvent(_down(from, p));
    final stepMs = duration.inMilliseconds ~/ steps;
    var prev = from;
    for (var i = 1; i <= steps; i++) {
      final t = i / steps;
      final pos = Offset(
        from.dx + (to.dx - from.dx) * t,
        from.dy + (to.dy - from.dy) * t,
      );
      GestureBinding.instance.handlePointerEvent(_move(pos, p, pos - prev));
      prev = pos;
      if (stepMs > 0) {
        await Future.delayed(Duration(milliseconds: stepMs));
      }
    }
    GestureBinding.instance.handlePointerEvent(_up(to, p));
  }

}
