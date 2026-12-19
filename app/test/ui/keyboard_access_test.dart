// 키보드 접근성 (DESIGN.md 2026-12-01): 버튼·탭·카드·인박스 줄이
// Tab으로 포커스를 받고 Enter/Space로 눌리며, 포커스면 ring 테두리가 보인다.

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/common.dart';

import '../widget_test.dart' show answerable, pumpApp, session;

/// [target] 안에 포커스가 올 때까지 Tab을 누른다. 못 닿으면 실패.
Future<void> tabTo(WidgetTester tester, Finder target) async {
  bool inside() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    final targets = target.evaluate().toSet();
    if (targets.contains(ctx)) return true;
    var found = false;
    ctx.visitAncestorElements((a) {
      found = targets.contains(a);
      return !found;
    });
    return found;
  }

  for (var i = 0; i < 80; i++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    if (inside()) return;
  }
  fail('Tab으로 닿지 못했다: $target');
}

Future<void> pumpPlain(WidgetTester tester, Widget child) => tester.pumpWidget(
  MaterialApp(
    theme: ThemeData(extensions: const [Palette.dark]),
    home: Scaffold(body: Center(child: child)),
  ),
);

bool ringShown(WidgetTester tester, Finder within) => tester
    .widgetList<AnimatedContainer>(find.descendant(of: within, matching: find.byType(AnimatedContainer)))
    .any((c) => c.foregroundDecoration != null);

void main() {
  testWidgets('PwButton: Tab으로 포커스, Enter·Space로 누른다, 포커스면 ring', (tester) async {
    var n = 0;
    await pumpPlain(tester, PwButton(key: const ValueKey('b'), label: 'go', onPressed: () => n++));
    await tabTo(tester, find.byKey(const ValueKey('b')));
    expect(ringShown(tester, find.byKey(const ValueKey('b'))), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(n, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(n, 2);
  });

  testWidgets('비활성 PwButton·PwIconButton은 포커스를 받지 않는다', (tester) async {
    await pumpPlain(
      tester,
      const Column(
        children: [
          PwButton(label: 'off', onPressed: null),
          PwIconButton(icon: Icons.close, tooltip: 'x', onPressed: null),
        ],
      ),
    );
    for (var i = 0; i < 4; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    final ctx = FocusManager.instance.primaryFocus?.context;
    expect(ctx == null || ctx.findAncestorWidgetOfExactType<HoverSurface>() == null, isTrue);
  });

  testWidgets('PwIconButton: Enter로 누른다', (tester) async {
    var n = 0;
    await pumpPlain(tester, PwIconButton(key: const ValueKey('i'), icon: Icons.close, tooltip: 'x', onPressed: () => n++));
    await tabTo(tester, find.byKey(const ValueKey('i')));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(n, 1);
  });

  testWidgets('보드 카드: Tab으로 닿고 Enter로 크게 보기를 연다', (tester) async {
    final c = await pumpApp(tester, sessions: [session('abcdef1234')]);
    await tabTo(tester, find.byKey(const ValueKey('card-abcdef1234')));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(c.focusKey, 'abcdef1234');
  });

  testWidgets('카드의 [허용]: 키보드로 눌러야만 allow 1건 (그리기·포커스만으로는 보내지 않는다)', (tester) async {
    final c = await pumpApp(
      tester,
      sessions: [session('abcdef1234', status: Status.needsPermission, pending: answerable)],
    );
    final allow = find.widgetWithText(PwButton, ko.permAllow);
    await tabTo(tester, allow);
    await tester.pump(const Duration(seconds: 1));
    expect(c.answers, isEmpty, reason: '포커스만으로는 보내지 않는다');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(c.answers, [('abcdef1234', Decision.allow, null)]);
    expect(c.focused, isNull, reason: '안쪽 버튼은 카드를 열지 않는다');
  });

  testWidgets('새 권한 요청이 오면 [허용] 포커스가 이어지지 않는다: 그 뒤 Enter는 아무것도 보내지 않는다', (tester) async {
    final c = await pumpApp(
      tester,
      sessions: [session('abcdef1234', status: Status.needsPermission, pending: answerable)],
    );
    await tabTo(tester, find.widgetWithText(PwButton, ko.permAllow));
    const next = PermissionPending(requestId: 'r2', toolName: 'Bash', summary: 'Bash: git push');
    c.board.apply(SessionUpserted(session('abcdef1234', status: Status.needsPermission, pending: next)));
    c.debugSet();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(c.answers, isEmpty);
  });

  testWidgets('인박스 줄: Tab으로 닿고 Enter로 그 세션을 연다', (tester) async {
    final c = await pumpApp(tester, sessions: [session('abcdef1234', status: Status.needsInput)]);
    await tabTo(tester, find.byKey(const ValueKey('inbox-abcdef1234')));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(c.focusKey, 'abcdef1234');
  });

  testWidgets('크게 보기 탭: 키보드로 다른 탭을 고르고, × 누르는 자리는 22px 이상', (tester) async {
    final c = await pumpApp(tester, sessions: [session('obsa1111'), session('obsb2222')]);
    c.openSession(c.board.byKey('obsa1111')!);
    await tester.pump();
    await tester.pump();
    final close = tester.getSize(find.byKey(const ValueKey('focus-tab-close-obsa1111')));
    expect(close.width, greaterThanOrEqualTo(22));
    expect(close.height, greaterThanOrEqualTo(22));
    // 터미널은 Tab을 Claude에 보낸다. 터미널 밖에서 시작해 탭 줄로 간다.
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    await tabTo(tester, find.byKey(const ValueKey('focus-tab-obsb2222')));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(c.focusKey, 'obsb2222');
  });

  testWidgets('대기 카드의 긴 명령: [전체 보기]는 카드를 열지 않고 전체 명령을 보인다', (tester) async {
    final long = 'Bash: ${List.generate(30, (i) => 'step$i').join(' && ')} && git push --force';
    final c = await pumpApp(
      tester,
      sessions: [
        session(
          'abcdef1234',
          status: Status.needsPermission,
          pending: PermissionPending(requestId: 'r1', toolName: 'Bash', summary: long),
        ),
      ],
    );
    await tester.tap(find.text(ko.codeExpand));
    await tester.pump();
    expect(c.focused, isNull);
    expect(tester.widget<SelectableText>(find.byKey(const ValueKey('code-full'))).data, long);
    expect(c.answers, isEmpty);
  });
}
