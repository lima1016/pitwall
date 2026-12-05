// M6.0 사이드: "나를 기다리는 세션" 인박스, 프로젝트 섹션 [+],
// 점만 남은 프로젝트 줄, "세션 없음" 줄 없음, 아래쪽 연결 상태 한 줄.

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/en.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/i18n/strings.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/sidebar.dart';

import '../widget_test.dart' as app show pumpApp, session;
import 'language_test.dart' show expectClean;
import 'sidebar_test.dart' show fixedNow, pumpSidebar, row;

Session waiting(String id, Status status, Duration ago, {String? project = 'p1'}) => Session(
  id: id,
  projectId: project,
  workspace: r'C:\git\app',
  branch: null,
  origin: const ObservedOrigin(),
  status: status,
  currentActivity: null,
  lastPrompt: null,
  pending: status == Status.needsPermission
      ? const PermissionPending(requestId: 'r1', toolName: 'Bash', summary: 'Bash: rm -rf x')
      : const InputPending('Which one?'),
  stale: false,
  startedAt: null,
  updatedAt: fixedNow.subtract(ago),
);

Session working(String id, {String? project = 'p1'}) => app.session(id, project: project);

Finder inboxItem(String id) => find.byKey(ValueKey('inbox-$id'));

void main() {
  group('인박스', () {
    testWidgets('대기 세션만, 권한 먼저·오래 기다린 순. 종류 · 프로젝트, 경과 시간', (tester) async {
      await pumpSidebar(
        tester,
        sessions: [
          working('work1111'),
          waiting('inp11111', Status.needsInput, const Duration(minutes: 3), project: 'p2'),
          waiting('per22222', Status.needsPermission, const Duration(seconds: 12)),
          waiting('per11111', Status.needsPermission, const Duration(minutes: 1), project: null),
        ],
      );
      expect(find.text(ko.inboxTitle), findsOneWidget);
      final ys = [
        for (final id in ['per11111', 'per22222', 'inp11111']) tester.getTopLeft(inboxItem(id)).dy,
      ];
      expect(ys, orderedEquals([...ys]..sort()), reason: '권한(오래된 것 먼저) → 입력');
      expect(inboxItem('work1111'), findsNothing);
      String sub(String id) => '${tester.widget<Text>(find.byKey(ValueKey('inbox-sub-$id'))).data}';
      expect(sub('per22222'), '${ko.status(Status.needsPermission)} · app');
      expect(sub('inp11111'), '${ko.status(Status.needsInput)} · web');
      expect(sub('per11111'), '${ko.status(Status.needsPermission)} · ${ko.projectsUnclassified}');
      expect(find.descendant(of: inboxItem('per22222'), matching: find.text('12초')), findsOneWidget);
      expect(find.descendant(of: inboxItem('inp11111'), matching: find.text('3분')), findsOneWidget);
      expect(find.text('Bash: rm -rf x'), findsNothing, reason: '권한 요약은 넣지 않는다');
      // 섹션 제목 옆 개수
      expect(tester.widget<Text>(find.byKey(const ValueKey('inbox-count'))).data, '3');
    });

    testWidgets('누르면 그 세션 크게 보기. 응답은 보내지 않는다', (tester) async {
      final c = await pumpSidebar(
        tester,
        sessions: [waiting('inp11111', Status.needsInput, const Duration(minutes: 3))],
      );
      await tester.tap(inboxItem('inp11111'));
      await tester.pump();
      expect(c.focused?.id, 'inp11111');
    });

    testWidgets('대기가 없으면 섹션째 숨긴다', (tester) async {
      await pumpSidebar(tester, sessions: [working('work1111')]);
      expect(find.text(ko.inboxTitle), findsNothing);
    });

    testWidgets('경과 시간은 1초마다 다시 그린다', (tester) async {
      var now = fixedNow;
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final c = await app.pumpApp(tester);
      c.board.apply(SessionUpserted(waiting('inp11111', Status.needsInput, const Duration(seconds: 58))));
      c.debugSet(status: ConnectionStatus.open);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Row(
              children: [Sidebar(controller: c, now: () => now)],
            ),
          ),
        ),
      );
      expect(find.text('58초'), findsOneWidget);
      now = now.add(const Duration(seconds: 3));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('1분'), findsOneWidget);
    });
  });

  group('프로젝트 섹션', () {
    testWidgets('[+] 아이콘(툴팁 "프로젝트 추가")이 추가 창을 연다', (tester) async {
      await pumpSidebar(tester);
      expect(find.text(ko.projectsAdd), findsNothing, reason: '글자 버튼은 없다');
      await tester.tap(find.byTooltip(ko.projectsAdd));
      await tester.pumpAndSettle();
      expect(find.text(ko.addTitle), findsOneWidget);
    });

    // 2026-12-02 B안: 대기는 점 대신 대기 수 배지 (8.1 "사이드바 개편"). 살아 있는 수 숫자는 여전히 없다.
    testWidgets('프로젝트 줄: 상태 점 + 대기 수 배지. 살아 있는 수는 툴팁·접근성 라벨에', (tester) async {
      await pumpSidebar(tester, sessions: [working('a'), working('b'), waiting('c', Status.needsInput, Duration.zero)]);
      expect(find.descendant(of: row('p1'), matching: find.text('2')), findsNothing);
      expect(find.descendant(of: row('p1'), matching: find.text('3')), findsNothing);
      expect(find.byKey(const ValueKey('dot-p1-working')), findsOneWidget);
      expect(find.byKey(const ValueKey('dot-p1-needsInput')), findsNothing);
      expect(find.descendant(of: find.byKey(const ValueKey('waiting-p1')), matching: find.text('1')), findsOneWidget);
      expect(
        tester.widget<Semantics>(find.byKey(const ValueKey('dot-p1-working'))).properties.label,
        '${ko.status(Status.working)}: 2',
      );
    });

    testWidgets('"전체 세션" 숫자는 0이면 그리지 않는다', (tester) async {
      await pumpSidebar(tester);
      expect(find.descendant(of: row('all'), matching: find.text('0')), findsNothing);
    });

    testWidgets('세션 없는 프로젝트를 펼쳐도 "세션 없음" 줄이 없다', (tester) async {
      await pumpSidebar(tester);
      await tester.tap(find.byKey(const ValueKey('tree-chevron-p2')));
      await tester.pump();
      expect(find.byKey(const ValueKey('tree-empty-p2')), findsNothing);
      // 예전 줄의 문구 (사전에서는 지웠다)
      expect(find.text('세션 없음'), findsNothing);
    });

    testWidgets('[▶] [⋯]는 마우스를 올렸을 때만 보이고 점 자리를 차지한다', (tester) async {
      await pumpSidebar(tester, sessions: [working('a')]);
      double op(String key) => tester.widget<AnimatedOpacity>(find.byKey(ValueKey(key))).opacity;
      expect(op('actions-p1'), 0);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(row('p1')));
      await tester.pumpAndSettle();
      expect(op('actions-p1'), 1);
      expect(op('dots-p1'), 0);
    });
  });

  group('아래쪽 줄: 사용량', () {
    Future<void> pump(WidgetTester tester, ConnectionStatus status, PlanUsage? u) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 240,
            child: ConnectionIndicator(
              status: status,
              usage: ValueNotifier(u),
              now: () => DateTime(2026, 12, 5, 9),
            ),
          ),
        ),
      ),
    );
    String line(WidgetTester tester) =>
        tester.widget<Text>(find.byKey(const ValueKey('sidebar-usage'))).textSpan!.toPlainText();

    testWidgets('연결되면 받은 창만 "5시간 N% · 주간 N%", 툴팁은 초기화 시각(오늘은 시각만)', (tester) async {
      await pump(
        tester,
        ConnectionStatus.open,
        PlanUsage(
          fiveHour: RateWindow(42, resetsAt: DateTime(2026, 12, 5, 15, 40)),
          sevenDay: RateWindow(18, resetsAt: DateTime(2026, 12, 9, 8, 0)),
        ),
      );
      expect(line(tester), '${ko.usageFiveHour} 42%  ·  ${ko.usageWeek} 18%');
      expect(
        find.byTooltip('${ko.usageResets(ko.usageFiveHour, '15:40')} · ${ko.usageResets(ko.usageWeek, '12월 9일 08:00')}'),
        findsOneWidget,
      );
      await pump(tester, ConnectionStatus.open, const PlanUsage(sevenDay: RateWindow(63)));
      expect(line(tester), '${ko.usageWeek} 63%');
    });

    testWidgets('80% 이상 hot, 100% bad', (tester) async {
      await pump(tester, ConnectionStatus.open, const PlanUsage(fiveHour: RateWindow(86), sevenDay: RateWindow(100)));
      final spans = <TextSpan>[];
      tester.widget<Text>(find.byKey(const ValueKey('sidebar-usage'))).textSpan!.visitChildren((s) {
        if (s is TextSpan) spans.add(s);
        return true;
      });
      final pal = tester.element(find.byKey(const ValueKey('sidebar-usage'))).pal;
      expect(spans.firstWhere((s) => s.text == '86%').style!.color, pal.hot);
      expect(spans.firstWhere((s) => s.text == '100%').style!.color, pal.bad);
    });

    testWidgets('사용량이 없으면(API 키, 첫 응답 전) 빈 줄. 끊기면 사용량 대신 연결 상태', (tester) async {
      await pump(tester, ConnectionStatus.open, null);
      expect(find.byKey(const ValueKey('sidebar-usage')), findsNothing);
      await pump(tester, ConnectionStatus.open, const PlanUsage(fields: ['session_id']));
      expect(find.byKey(const ValueKey('sidebar-usage')), findsNothing);
      await pump(tester, ConnectionStatus.reconnecting, const PlanUsage(fiveHour: RateWindow(10)));
      expect(find.byKey(const ValueKey('sidebar-usage')), findsNothing);
      expect(find.text(ko.connReconnecting), findsOneWidget);
    });
  });

  group('넘치지 않는다', () {
    for (final lang in AppLanguage.values) {
      for (final light in [false, true]) {
        for (final size in const [Size(1400, 900), Size(640, 480)]) {
          testWidgets('${lang.name} ${light ? 'light' : 'dark'} ${size.width.toInt()}', (tester) async {
            setLanguage(lang);
            final t = ThemeController(SettingsStore(null));
            await t.setChoice(light ? ThemeChoice.light : ThemeChoice.dark);
            final long = 'x' * 120;
            final c = await app.pumpApp(
              tester,
              theme: t,
              size: size,
              sessions: [
                for (var i = 0; i < 14; i++)
                  i.isEven
                      ? waiting('w${i}abcdefgh$long', Status.values[i % 2 == 0 ? 2 : 3], Duration(hours: i * 7))
                      : working('k$i', project: i % 3 == 0 ? 'p2' : 'p1'),
              ],
            );
            c.debugSet(status: ConnectionStatus.open);
            await tester.pump();
            expectClean(tester);
            final s = lang == AppLanguage.en ? en : ko;
            // 보드의 "나를 기다림" 묶음 제목과 같은 말이라 사이드바 안에서만 찾는다.
            expect(find.descendant(of: find.byType(Sidebar), matching: find.text(s.inboxTitle)), findsOneWidget);
            // 좁은 창에서는 인박스가 길어 프로젝트 줄이 아래에 있다(사이드바가 스크롤된다).
            await tester.dragUntilVisible(
              find.byKey(const ValueKey('tree-chevron-p1')),
              find.descendant(of: find.byType(Sidebar), matching: find.byType(Scrollable)).first,
              const Offset(0, -80),
            );
            await tester.tap(find.byKey(const ValueKey('tree-chevron-p1')));
            await tester.pump();
            expectClean(tester);
            expect(
              Theme.of(tester.element(find.byType(Sidebar))).extension<Palette>(),
              light ? Palette.light : Palette.dark,
            );
          });
        }
      }
    }
  });
}
