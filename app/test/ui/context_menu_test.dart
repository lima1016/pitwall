// 오른쪽 클릭 메뉴: macOS는 누르는 순간 연다(기본 앱과 같다). 트랙패드 두 손가락 탭은 누름·뗌이 붙어 오거나
// 취소로 끝나 탭으로 잡히지 않을 수 있다. Windows는 지금처럼 뗄 때 연다.

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/pet/pet_grip.dart' show PetGrip;
import 'package:pitwall_app/pet/pet_overlay.dart' show PetGripArea;
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/context_menu.dart';

Future<void> _pump(WidgetTester tester, {VoidCallback? onRow}) => tester.pumpWidget(
  MaterialApp(
    theme: ThemeData(extensions: const [Palette.dark]),
    home: Scaffold(
      body: Center(
        child: ContextMenuRegion(
          menuChildren: [MenuItemButton(onPressed: () {}, child: const Text('메뉴 항목'))],
          child: GestureDetector(
            onTap: onRow,
            child: const SizedBox(key: ValueKey('row'), width: 200, height: 40),
          ),
        ),
      ),
    ),
  ),
);

Future<TestGesture> _press(WidgetTester tester, int buttons) async {
  final g = await tester.createGesture(kind: PointerDeviceKind.mouse, buttons: buttons);
  await g.down(tester.getCenter(find.byKey(const ValueKey('row'))));
  await tester.pump();
  return g;
}

void main() {
  testWidgets('macOS: 오른쪽 버튼을 누르는 순간 열리고, 그 클릭이 취소돼도 닫히지 않는다', (tester) async {
    await _pump(tester);
    final g = await _press(tester, kSecondaryMouseButton);
    expect(find.text('메뉴 항목'), findsOneWidget);
    await g.cancel();
    await tester.pump();
    expect(find.text('메뉴 항목'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('macOS: Control+클릭도 누르는 순간 열고 행은 누르지 않는다', (tester) async {
    var rowTaps = 0;
    await _pump(tester, onRow: () => rowTaps++);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    final g = await _press(tester, kPrimaryMouseButton);
    expect(find.text('메뉴 항목'), findsOneWidget);
    await g.up();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.text('메뉴 항목'), findsOneWidget);
    expect(rowTaps, 0);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('Windows: 오른쪽 버튼을 뗄 때 연다', (tester) async {
    await _pump(tester);
    final g = await _press(tester, kSecondaryMouseButton);
    expect(find.text('메뉴 항목'), findsNothing);
    await g.up();
    await tester.pumpAndSettle();
    expect(find.text('메뉴 항목'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('macOS: 펫도 오른쪽 버튼·Control+클릭을 누르는 순간 받는다', (tester) async {
    var opened = 0;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            width: 80,
            height: 80,
            child: PetGripArea(grip: PetGrip(), onSecondaryTap: () => opened++),
          ),
        ),
      ),
    );
    final at = tester.getCenter(find.byType(PetGripArea));
    final g = await tester.createGesture(kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
    await g.down(at);
    await tester.pump();
    expect(opened, 1);
    await g.cancel();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    final c = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await c.down(at);
    await tester.pump();
    await c.up();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(opened, 2);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
}
