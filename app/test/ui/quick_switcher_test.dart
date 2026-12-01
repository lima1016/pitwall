// Ctrl+K 빠른 이동 (DESIGN.md 8.1 "빠른 이동", 2026-12-01).
// 터미널에 포커스가 있으면 Ctrl+K를 가로채지 않는다(Claude Code의 "줄 끝까지 지우기").

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/state/quick_switch.dart';

import '../widget_test.dart' show projects, pumpApp, session;
import 'focus_split_test.dart' show connectFakeSocket, inputs, open, owned, windows;

Finder get query => find.byKey(const ValueKey('quick-query'));

Future<void> ctrlK(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyK, platform: 'windows');
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pumpAndSettle();
}

void main() {
  group('흐린 찾기', () {
    test('순서대로 들어 있으면 맞고, 이어 붙거나 단어 첫 글자면 점수가 높다', () {
      expect(fuzzyScore('lgn', 'feat/login'), isNotNull);
      expect(fuzzyScore('xyz', 'feat/login'), isNull);
      expect(fuzzyScore('', 'anything'), 0);
      expect(fuzzyScore('log', 'feat/login')!, greaterThan(fuzzyScore('lgn', 'feat/login')!));
      expect(fuzzyScore('LOG', 'feat/login'), fuzzyScore('log', 'feat/login'), reason: '대소문자 무시');
    });

    test('후보: 대기 세션 먼저, 프로젝트, 브랜치(같은 브랜치는 하나). 제목 일치가 부제 일치보다 앞', () {
      final sessions = [
        session('work1111', branch: 'feat/login'),
        session('wait2222', status: Status.needsInput, branch: 'feat/login'),
        session('webc3333', project: 'p2', workspace: r'C:\work\web', branch: 'main'),
      ];
      String name(String? id) => id == 'p1' ? 'app' : 'web';
      final all = quickSwitchItems(sessions: sessions, projects: projects, projectName: name, query: '');
      expect(all.first.session?.id, 'wait2222');
      expect(all.where((i) => i.kind == QuickKind.project).map((i) => i.title), ['app', 'web']);
      expect(all.where((i) => i.kind == QuickKind.branch).map((i) => i.title), ['feat/login', 'main']);

      final web = quickSwitchItems(sessions: sessions, projects: projects, projectName: name, query: 'web');
      expect(web.first.kind, QuickKind.project, reason: '"web" 프로젝트 제목이 가장 잘 맞는다');
      expect(quickSwitchItems(sessions: sessions, projects: projects, projectName: name, query: 'zzzz'), isEmpty);
    });
  });

  testWidgets('보드에서 Ctrl+K → 질의 → Enter로 그 세션 크게 보기', (tester) async {
    final c = await pumpApp(
      tester,
      sessions: [session('obsa1111', prompt: '로그인 버그'), session('webc3333', project: 'p2', workspace: r'C:\work\web')],
    );
    await ctrlK(tester);
    expect(query, findsOneWidget);
    await tester.enterText(query, 'webc');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(query, findsNothing);
    expect(c.focusKey, 'webc3333');
  });

  testWidgets('누르기: 프로젝트 항목은 그 프로젝트를 연다(openProject)', (tester) async {
    final c = await pumpApp(tester, sessions: [session('obsa1111')]);
    await ctrlK(tester);
    await tester.enterText(query, 'web');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('quick-item-0')));
    await tester.pumpAndSettle();
    expect(c.projectHome, 'p2', reason: '살아 있는 세션이 없는 프로젝트는 빈 화면');
  });

  testWidgets('↓·↑로 고른 항목을 Enter로 연다', (tester) async {
    final c = await pumpApp(tester, sessions: [session('obsa1111'), session('obsb2222')]);
    await ctrlK(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(c.focusKey, 'obsb2222');
  });

  testWidgets('Esc로 닫으면 아무 일도 없다', (tester) async {
    final c = await pumpApp(tester, sessions: [session('obsa1111')]);
    await ctrlK(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(query, findsNothing);
    expect(c.focusKey, isNull);
  });

  testWidgets('터미널에 포커스가 있으면 Ctrl+K를 가로채지 않는다(터미널로 간다)', (tester) async {
    windows();
    final c = await pumpApp(tester, sessions: [owned('taga1111')]);
    final sent = connectFakeSocket(c);
    await open(tester, 'taga1111');
    expect(tester.testTextInput.hasAnyClients, isTrue);
    await ctrlK(tester);
    expect(query, findsNothing);
    expect(inputs(sent, 'taga1111').join(), contains('\x0b'), reason: 'Ctrl+K(0x0B)는 claude로 간다');
  });
}
