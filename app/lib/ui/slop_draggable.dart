// 조금 움직여야 시작하는 끌기 (DESIGN.md 8.1 "탭 끌어다 나누기", "세션 그룹" 옮기기).
// `Draggable` 기본(마우스 1px)이면 살짝 흔들린 클릭이 끌기로 바뀌어 탭 전환·×·줄 누르기가 먹지 않는다.

import 'package:flutter/gestures.dart'
    show GestureDisposition, GestureMultiDragStartCallback, MultiDragGestureRecognizer, MultiDragPointerState;
import 'package:material_ui/material_ui.dart';

/// 이만큼 움직여야 끌기가 시작된다. 탭 인식(`kTouchSlop` 18px)보다 작아 끌기를 먼저 알아챈다.
const dragSlop = 6.0;

/// [dragSlop]만큼 움직여야 시작하는 [Draggable].
class SlopDraggable<T extends Object> extends Draggable<T> {
  const SlopDraggable({
    super.key,
    required super.child,
    required super.feedback,
    super.data,
    super.childWhenDragging,
    super.dragAnchorStrategy,
    super.onDragStarted,
    super.onDragUpdate,
    super.onDragEnd,
  });

  @override
  MultiDragGestureRecognizer createRecognizer(GestureMultiDragStartCallback onStart) =>
      _SlopDragRecognizer(allowedButtonsFilter: allowedButtonsFilter)..onStart = onStart;
}

class _SlopDragRecognizer extends MultiDragGestureRecognizer {
  _SlopDragRecognizer({super.allowedButtonsFilter}) : super(debugOwner: null);

  @override
  MultiDragPointerState createNewPointerState(PointerDownEvent event) =>
      _SlopPointerState(event.position, event.kind, gestureSettings);

  @override
  String get debugDescription => 'slop drag';
}

class _SlopPointerState extends MultiDragPointerState {
  _SlopPointerState(super.initialPosition, super.kind, super.gestureSettings);

  @override
  void checkForResolutionAfterMove() {
    if (pendingDelta!.distance > dragSlop) resolve(GestureDisposition.accepted);
  }

  @override
  void accepted(GestureMultiDragStartCallback starter) => starter(initialPosition);
}
