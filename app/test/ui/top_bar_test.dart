// 상단 바 구성 (DESIGN.md 8.1 "M6.0 UI 개편" 상단 바 구성): 보드/대시보드 탭, 찾기 자리(동작 없음),
// [+ 새 세션](N), 대기 인박스 버튼. 라이트·다크, 한·영, 좁은 창에서 넘치지 않는다.

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/en.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/i18n/strings.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/state/board_controller.dart';

import '../widget_test.dart' show answerable, pumpApp, session;
import 'language_test.dart' show expectClean;

void main() {
  final t0 = DateTime.now().toUtc();
  Session waiting(String id, Status status, Duration ago) {
    final s = session(id, status: status, pending: status == Status.needsPermission ? answerable : const InputPending('?'));
    return Session(
      id: s.id,
      projectId: s.projectId,
      workspace: s.workspace,
      branch: s.branch,
      origin: s.origin,
      status: s.status,
      currentActivity: null,
      lastPrompt: null,
      pending: s.pending,
      stale: false,
      startedAt: null,
      updatedAt: t0.subtract(ago),
    );
  }

  testWidgets('탭: [보드] [대시보드]가 보기를 바꾼다', (tester) async {
    final c = await pumpApp(tester);
    expect(find.text(ko.viewBoard), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('view-dashboard')));
    await tester.pump();
    expect(c.view, AppView.dashboard);
    await tester.tap(find.byKey(const ValueKey('view-board')));
    await tester.pump();
    expect(c.view, AppView.board);
  });

  testWidgets('찾기 자리: Ctrl K 표시, 눌러도 아무 일 없고 "곧 지원" 툴팁', (tester) async {
    final c = await pumpApp(tester);
    expect(find.text(ko.searchPlaceholder), findsOneWidget);
    expect(find.text('Ctrl K'), findsOneWidget);
    expect(find.byTooltip(ko.soon), findsWidgets);
    await tester.tap(find.text(ko.searchPlaceholder));
    await tester.pumpAndSettle();
    expect(c.view, AppView.board);
    expect(find.byType(Dialog), findsNothing);
  });

  testWidgets('[+ 새 세션]은 새 세션 창을 연다', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.byKey(const ValueKey('topbar-new-session')));
    await tester.pumpAndSettle();
    expect(find.text(ko.newTitle), findsOneWidget);
  });

  testWidgets('프로젝트가 없으면 [+ 새 세션]은 프로젝트 추가 창을 연다', (tester) async {
    final c = await pumpApp(tester);
    c.board.replace(const [], const []);
    c.debugSet(status: ConnectionStatus.open);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('topbar-new-session')));
    await tester.pumpAndSettle();
    expect(find.descendant(of: find.byType(Dialog), matching: find.text(ko.addTitle)), findsOneWidget);
    expect(find.text(ko.newTitle), findsNothing);
  });

  testWidgets('N 키: 새 세션 창. 입력칸에 포커스가 있으면 양보한다', (tester) async {
    await pumpApp(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.pumpAndSettle();
    expect(find.text(ko.newTitle), findsOneWidget);
    // 창 안(입력칸)에서 n을 쳐도 창이 하나 더 뜨지 않는다.
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.pumpAndSettle();
    expect(find.text(ko.newTitle), findsOneWidget);
  });

  testWidgets('수식키와 함께 누른 N은 무시한다', (tester) async {
    await pumpApp(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.text(ko.newTitle), findsNothing);
  });

  testWidgets('연결되지 않았으면 탭이 없고 [+ 새 세션]은 막힌다', (tester) async {
    await pumpApp(tester, status: ConnectionStatus.serverDown);
    expect(find.byKey(const ValueKey('view-board')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('topbar-new-session')), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.text(ko.newTitle), findsNothing);
  });

  testWidgets('인박스 버튼: 대기 수 배지, 누르면 인박스 맨 위(권한 먼저) 세션 크게 보기', (tester) async {
    final c = await pumpApp(
      tester,
      sessions: [
        session('work1111'),
        waiting('input111', Status.needsInput, const Duration(minutes: 9)),
        waiting('perm1111', Status.needsPermission, const Duration(seconds: 5)),
      ],
    );
    expect(find.byKey(const ValueKey('topbar-inbox-badge')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('topbar-inbox-badge')), matching: find.text('2')), findsOneWidget);
    expect(find.byTooltip(ko.inboxOpenTip(2)), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('topbar-inbox')));
    await tester.pump();
    expect(c.focused?.id, 'perm1111');
    expect(c.answers, isEmpty, reason: '여는 것만, 응답은 버튼을 눌렀을 때만');
  });

  testWidgets('대기가 없으면 배지가 없고 인박스 버튼은 막힌다', (tester) async {
    final c = await pumpApp(tester, sessions: [session('work1111')]);
    expect(find.byKey(const ValueKey('topbar-inbox-badge')), findsNothing);
    expect(find.byTooltip(ko.inboxEmpty), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('topbar-inbox')), warnIfMissed: false);
    await tester.pump();
    expect(c.focused, isNull);
  });

  group('넘치지 않는다', () {
    for (final lang in AppLanguage.values) {
      for (final light in [false, true]) {
        for (final size in const [Size(1400, 900), Size(1100, 700), Size(900, 600), Size(640, 480)]) {
          testWidgets('${lang.name} ${light ? 'light' : 'dark'} ${size.width.toInt()}', (tester) async {
            setLanguage(lang);
            final t = ThemeController(SettingsStore(null));
            await t.setChoice(light ? ThemeChoice.light : ThemeChoice.dark);
            await pumpApp(
              tester,
              theme: t,
              size: size,
              sessions: [for (var i = 0; i < 12; i++) waiting('w$i', Status.needsInput, Duration(minutes: i))],
            );
            expectClean(tester);
            final s = lang == AppLanguage.en ? en : ko;
            // 좁으면 [+ 새 세션]은 아이콘만(이름은 툴팁), 찾기 자리는 숨긴다.
            if (size.width < 800) {
              expect(find.text(s.newSession), findsNothing);
              expect(find.byTooltip(s.newSessionTip), findsOneWidget);
            } else {
              expect(find.text(s.newSession), findsOneWidget);
            }
            expect(find.text(s.searchPlaceholder), size.width < 1000 ? findsNothing : findsOneWidget);
          });
        }
      }
    }
  });
}
