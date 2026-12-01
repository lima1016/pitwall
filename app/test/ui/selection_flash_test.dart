// 선택 표시는 바로 바뀌고, 호버만 부드럽게 (2026-12-02 사용자 보고: 탭을 오가면 사이드바·worktree 줄이
// 클릭한 것처럼 깜빡였다). 바탕색이 바뀐 것은 페이드하지 않는다. 호버 페이드는 그대로 둔다.

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/ui/common.dart' show HoverSurface;
import 'package:pitwall_app/ui/dialog_kit.dart' show PwPressable;

const _a = Color(0xFF112233);
const _b = Color(0xFF445566);

Color? bg(WidgetTester tester) {
  final box = tester.widget<DecoratedBox>(
    find.descendant(of: find.byType(AnimatedContainer), matching: find.byType(DecoratedBox)).first,
  );
  return (box.decoration as BoxDecoration).color;
}

Future<void> host(WidgetTester tester, Widget child) =>
    tester.pumpWidget(MaterialApp(home: Center(child: SizedBox(width: 120, height: 40, child: child))));

void main() {
  for (final (name, build) in <(String, Widget Function(Color))>[
    ('HoverSurface', (c) => HoverSurface(color: c, onTap: () {}, child: const Text('x'))),
    ('PwPressable', (c) => PwPressable(color: c, onPressed: () {}, child: const Text('x'))),
  ]) {
    testWidgets('$name: 바탕색(선택 표시)이 바뀌면 페이드 없이 바로 새 색', (tester) async {
      await host(tester, build(_a));
      expect(bg(tester), _a);
      await host(tester, build(_b));
      await tester.pump(); // 시간은 흐르지 않았다.
      expect(bg(tester), _b);
    });

    // PwPressable의 호버는 FocusableActionDetector의 강조 모드에 따르는데, 테스트 환경에서는 켜지지 않는다.
    if (name != 'HoverSurface') continue;
    testWidgets('$name: 마우스를 올리면 호버 색으로 바뀐다', (tester) async {
      await host(tester, build(_a));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(find.text('x')));
      await tester.pumpAndSettle();
      expect(bg(tester), isNot(_a));
    });
  }
}
