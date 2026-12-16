// M6.0 보: 상태 묶음, 대기 카드(명령·[허용][거부…]), 작업 중 카드(도구·대상·경과),
// 완료 목록 줄, 필터 세그먼트와 카드/목록 전환. 권한 응답은 버튼을 눌렀을 때만 1건.

import 'package:flutter/gestures.dart' show PointerDeviceKind, kSecondaryMouseButton;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/en.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/i18n/strings.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/state/board_state.dart';
import 'package:pitwall_app/state/sidebar_tree.dart';
import 'package:pitwall_app/state/status_groups.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/session_card.dart' show SessionCard;

import '../widget_test.dart' show answerable, pumpApp;
import 'language_test.dart' show expectClean;

Session s(
  String id, {
  Status status = Status.working,
  String? project = 'p1',
  String? branch = 'feat/x',
  String? activity,
  PendingRequest? pending,
  Duration? startedAgo,
  Duration? updatedAgo,
  bool stale = false,
  String? tag,
  int? context,
}) {
  final now = DateTime.now();
  return Session(
    id: id,
    projectId: project,
    workspace: r'C:\git\app',
    branch: branch,
    origin: tag == null ? const ObservedOrigin() : OwnedOrigin(tag),
    status: status,
    currentActivity: activity,
    lastPrompt: null,
    pending: pending,
    stale: stale,
    startedAt: startedAgo == null ? null : now.subtract(startedAgo),
    updatedAt: updatedAgo == null ? null : now.subtract(updatedAgo),
    contextPercent: context,
  );
}

final mixed = [
  s('done1111', status: Status.ended),
  s('work1111', activity: 'Edit: app/lib/ui/sidebar.dart', startedAgo: const Duration(minutes: 12, seconds: 30)),
  s(
    'perm1111',
    status: Status.needsPermission,
    pending: answerable,
    updatedAgo: const Duration(minutes: 3, seconds: 5),
  ),
  s('idle1111', status: Status.idle),
  s('inpt1111', status: Status.needsInput, pending: const InputPending('Partial refunds too?')),
];

/// 프로젝트 묶음 머리줄. 미분류는 '-'.
Finder projectHeader(String id) => find.byKey(ValueKey('board-project-$id'));

void main() {
  testWidgets('보드 카드를 오른쪽 클릭하면 사이드바 세션 메뉴와 같은 이름 바꾸기·경로 복사·중지가 뜬다', (t) async {
    await pumpApp(t, size: const Size(1400, 960), sessions: [s('own11111', tag: 'own1')]);
    final card = find.byType(SessionCard);
    expect(card, findsOneWidget);
    await t.tap(card, buttons: kSecondaryMouseButton, kind: PointerDeviceKind.mouse);
    await t.pumpAndSettle();
    expect(find.text(ko.tabRename), findsOneWidget);
    expect(find.text(ko.tabCopyPath), findsOneWidget);
    expect(find.text(ko.sessionStop), findsOneWidget);
  });

  testWidgets('좁은 보드에서 더보기로 보기 방식을 바꾸고 종료 세션 정리에 접근한다', (t) async {
    final controller = await pumpApp(t, size: const Size(560, 960), sessions: mixed);
    await t.tap(find.byKey(const ValueKey('board-more')));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('clear-finished')).hitTestable(), findsOneWidget);
    await t.tap(find.text(ko.viewList).last);
    await t.pumpAndSettle();
    expect(controller.boardList, isTrue);
  });

  for (final width in [480.0, 540.0, 617.0]) {
    testWidgets('세로 창 $width에서 사이드바를 열어도 본문 너비를 유지하고 선택하면 닫는다', (t) async {
      final tree = SidebarTree(SettingsStore(null));
      await pumpApp(t, tree: tree, size: Size(width, 960), sessions: mixed);
      final header = find.byKey(const ValueKey('board-head'));
      final before = t.getRect(header);
      await t.tap(find.byKey(const ValueKey('topbar-sidebar')));
      await t.pumpAndSettle();
      expect(t.getRect(header), before);
      await t.tap(find.byKey(const ValueKey('project-all')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('sidebar-rail')), findsOneWidget);
      expect(find.byKey(const ValueKey('clear-finished')).hitTestable(), findsOneWidget);
      expect(tree.collapsed, isFalse);
    });
  }
  testWidgets('좁은 창 자동 접기와 수동 펼치기는 기존 설정을 보존한다', (tester) async {
    final tree = SidebarTree(SettingsStore(null));
    await pumpApp(tester, tree: tree, size: const Size(640, 540), sessions: mixed);
    expect(find.byKey(const ValueKey('sidebar-rail')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('topbar-sidebar')));
    await tester.pumpAndSettle();
    expect(tree.collapsed, isFalse);
    expect(find.byKey(const ValueKey('project-all')), findsOneWidget);
    expect(find.byKey(const ValueKey('board-filter-done')).hitTestable(), findsOneWidget);
    tester.view.physicalSize = const Size(1200, 760);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('sidebar-rail')), findsNothing);
  });

  testWidgets('전체 수에 종료를 포함하고 목록의 상태 열을 정렬한다', (tester) async {
    await pumpApp(tester, sessions: mixed);
    expect(find.descendant(of: find.byKey(const ValueKey('project-all')), matching: find.text('5')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('board-view-list')));
    await tester.pump();
    expect(find.text('Edit: app/lib/ui/sidebar.dart'), findsOneWidget);
    double x(String id) => tester.getTopLeft(find.byKey(ValueKey('row-status-${id}1111'))).dx;
    expect(x('done'), x('work'));
    expect(x('perm'), x('work'));
    tester.view.physicalSize = const Size(800, 540);
    await tester.pumpAndSettle();
    expect(find.text('Edit: app/lib/ui/sidebar.dart'), findsOneWidget);
    expect(x('done'), x('work'));
  });

  testWidgets('작업 중인 외부 세션에는 응답 안내를 숨긴다', (tester) async {
    await pumpApp(tester, sessions: [s('work1111')]);
    await tester.tap(find.byKey(const ValueKey('card-work1111')));
    await tester.pumpAndSettle();
    expect(find.text(ko.focusObserved), findsOneWidget);
    expect(find.text(ko.answerInIde), findsNothing);
  });

  testWidgets('머리줄: "전체 세션"(세션 수 요약은 없다, 2026-12-08), 필터 세그먼트 개수', (tester) async {
    await pumpApp(tester, sessions: mixed);
    expect(tester.widget<Text>(find.byKey(const ValueKey('board-title'))).data, ko.boardAllTitle);
    expect(find.textContaining('세션 5개'), findsNothing);
    String seg(String id) => tester
        .widgetList<Text>(find.descendant(of: find.byKey(ValueKey('board-filter-$id')), matching: find.byType(Text)))
        .map((t) => t.data)
        .join(' ');
    expect(seg('all'), '${ko.filterAll} 5');
    expect(seg('waiting'), '${ko.filterWaiting} 2');
    expect(seg('working'), '${ko.groupWorking} 1');
    expect(seg('ready'), '${ko.groupReady} 0');
    expect(seg('done'), '${ko.groupDone} 2');
  });

  testWidgets('세션이 많으면 보이는 줄의 카드만 만든다. 내리면 아래 카드가 생긴다 (#199)', (tester) async {
    final many = [for (var i = 0; i < 60; i++) s('work${i.toString().padLeft(4, '0')}')];
    await pumpApp(tester, sessions: many);
    Set<Key?> cards() => {for (final e in find.byType(SessionCard).evaluate()) e.widget.key};
    final first = cards();
    expect(first, isNotEmpty);
    expect(first.length, lessThan(60), reason: '화면 밖 카드는 만들지 않는다');
    final board = find.ancestor(of: find.byType(SessionCard).first, matching: find.byType(Scrollable)).first;
    await tester.drag(board, const Offset(0, -20000));
    await tester.pumpAndSettle();
    expect(cards().difference(first), isNotEmpty, reason: '내리면 아래 카드가 생긴다');
  });

  testWidgets('준비됨(starting): 작업 중과 따로 센다. 작업 중 뒤·완료 앞의 카드, [준비됨] 필터, 머리줄 점은 ready', (tester) async {
    final c = await pumpApp(
      tester,
      sessions: [
        s('done1111', status: Status.idle),
        s('redy1111', status: Status.starting),
        s('work1111'),
      ],
    );
    String seg(String id) => tester
        .widgetList<Text>(find.descendant(of: find.byKey(ValueKey('board-filter-$id')), matching: find.byType(Text)))
        .map((t) => t.data)
        .join(' ');
    expect(seg('working'), '${ko.groupWorking} 1');
    expect(seg('ready'), '${ko.groupReady} 1');
    expect(ko.groupReady, '준비됨');
    expect(en.groupReady, 'Ready');
    final ready = find.byKey(const ValueKey('card-redy1111'));
    expect(ready, findsOneWidget, reason: '준비됨은 카드');
    final work = tester.getTopLeft(find.byKey(const ValueKey('card-work1111')));
    final rdy = tester.getTopLeft(ready);
    expect(rdy.dy > work.dy || (rdy.dy == work.dy && rdy.dx > work.dx), isTrue, reason: '작업 중 다음');
    await tester.tap(find.byKey(const ValueKey('board-filter-ready')));
    await tester.pump();
    expect(c.boardGroup, StatusGroup.ready);
    expect(find.byKey(const ValueKey('card-work1111')), findsNothing);
    expect(find.byKey(const ValueKey('row-done1111')), findsNothing);
    expect(ready, findsOneWidget);
    // 준비됨만 남은 프로젝트 머리줄의 점은 ready 색.
    final pal = tester.element(projectHeader('p1')).pal;
    final dot = tester.widget<Container>(
      find.descendant(of: projectHeader('p1'), matching: find.byType(Container)).first,
    );
    expect((dot.decoration! as BoxDecoration).color, pal.ready);
  });

  testWidgets('프로젝트별 묶음: 대기가 있는 프로젝트 먼저, 미분류는 끝. 안은 대기 → 작업 중 카드, 완료는 아래 줄 목록', (tester) async {
    await pumpApp(
      tester,
      sessions: [
        s('apwk1111', project: 'p1'),
        s('apdn1111', project: 'p1', status: Status.idle),
        s('webw1111', project: 'p2', status: Status.needsInput, pending: const InputPending('?')),
        s('unc11111', project: null, status: Status.needsPermission, pending: answerable),
      ],
    );
    final ys = [
      for (final id in ['p2', 'p1', '-']) tester.getTopLeft(projectHeader(id)).dy,
    ];
    expect(ys, orderedEquals([...ys]..sort()), reason: 'web(대기) → app → 미분류');
    expect(find.descendant(of: projectHeader('p1'), matching: find.text('app')), findsOneWidget);
    expect(find.descendant(of: projectHeader('-'), matching: find.text(ko.projectsUnclassified)), findsOneWidget);
    expect(find.byKey(const ValueKey('card-apwk1111')), findsOneWidget);
    expect(find.byKey(const ValueKey('row-apdn1111')), findsOneWidget, reason: '완료는 줄');
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('card-apwk1111'))).dy,
      lessThan(tester.getTopLeft(find.byKey(const ValueKey('row-apdn1111'))).dy),
    );
    final appY = tester.getTopLeft(projectHeader('p1')).dy;
    expect(tester.getTopLeft(find.byKey(const ValueKey('card-apwk1111'))).dy, greaterThan(appY));
  });

  testWidgets('상태 필터를 고르면 그 상태 세션만 남고, 그 세션이 없는 프로젝트는 묶음째 숨긴다', (tester) async {
    await pumpApp(
      tester,
      sessions: [
        s('apwk1111', project: 'p1'),
        s('webd1111', project: 'p2', status: Status.idle),
      ],
    );
    await tester.tap(find.byKey(const ValueKey('board-filter-working')));
    await tester.pump();
    expect(projectHeader('p1'), findsOneWidget);
    expect(projectHeader('p2'), findsNothing);
  });

  testWidgets('대기 카드: 권한 요청 pill, 명령 코드, [허용] [거부…]. 남은 시간 막대는 없다. 누르기 전 0건, 누르면 1건', (tester) async {
    final c = await pumpApp(tester, sessions: mixed);
    final card = find.byKey(const ValueKey('card-perm1111'));
    expect(find.descendant(of: card, matching: find.text(ko.status(Status.needsPermission))), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text('Bash: rm -rf x')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text(ko.waitFor(const Duration(minutes: 3)))), findsOneWidget);
    expect(find.byKey(const ValueKey('card-deadline-perm1111')), findsNothing);
    await tester.pump(const Duration(seconds: 1));
    expect(c.answers, isEmpty);
    await tester.tap(find.descendant(of: card, matching: find.text(ko.permAllow)));
    await tester.pump();
    expect(c.answers, [('perm1111', Decision.allow, null)]);
    expect(c.focused, isNull, reason: '카드 안 버튼은 크게 보기를 열지 않는다');
  });

  testWidgets('입력 대기 카드: 메시지와 어디서 답할지 안내', (tester) async {
    await pumpApp(tester, sessions: mixed);
    final card = find.byKey(const ValueKey('card-inpt1111'));
    expect(find.descendant(of: card, matching: find.text(ko.status(Status.needsInput))), findsOneWidget);
    expect(find.descendant(of: card, matching: find.textContaining('Partial refunds too?')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text(ko.answerInIde)), findsOneWidget);
  });

  testWidgets('작업 중 카드: 현재 활동과 상태 표시·컨텍스트 게이지, 메타, 경과 "N분째"', (tester) async {
    await pumpApp(
      tester,
      sessions: [
        s(
          'work1111',
          tag: 'work1111',
          activity: 'Edit: app/lib/ui/sidebar.dart',
          context: 42,
          startedAgo: const Duration(minutes: 12, seconds: 30),
        ),
      ],
    );
    final card = find.byKey(const ValueKey('card-work1111'));
    expect(find.descendant(of: card, matching: find.text('Edit: app/lib/ui/sidebar.dart')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text('app/lib/ui/sidebar.dart')), findsNothing);
    expect(find.descendant(of: card, matching: find.text(ko.status(Status.working))), findsNothing);
    expect(find.descendant(of: card, matching: find.byKey(const ValueKey('card-mark-work1111'))), findsOneWidget);
    expect(find.descendant(of: card, matching: find.byKey(const ValueKey('context-work1111'))), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text('42%')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text('app')), findsNothing);
    expect(find.descendant(of: card, matching: find.text('feat/x')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text(ko.elapsedFor(const Duration(minutes: 12)))), findsOneWidget);
  });

  testWidgets('준비됨 카드도 상태 글자가 없다. observed는 게이지 없이 점과 이름만', (tester) async {
    await pumpApp(tester, sessions: [s('redy1111', status: Status.starting)]);
    final card = find.byKey(const ValueKey('card-redy1111'));
    expect(find.descendant(of: card, matching: find.text(ko.status(Status.starting))), findsNothing);
    expect(find.descendant(of: card, matching: find.byKey(const ValueKey('card-mark-redy1111'))), findsOneWidget);
    expect(find.descendant(of: card, matching: find.textContaining('%')), findsNothing);
  });

  testWidgets('완료는 목록 줄(카드 아님). 끝난 세션 줄에만 [×] → 지우기 1건. 줄을 누르면 크게 보기', (tester) async {
    final c = await pumpApp(tester, sessions: mixed);
    expect(find.byKey(const ValueKey('card-done1111')), findsNothing);
    expect(find.byKey(const ValueKey('row-done1111')), findsOneWidget);
    expect(find.byKey(const ValueKey('row-idle1111')), findsOneWidget);
    expect(
      find.descendant(of: find.byKey(const ValueKey('row-idle1111')), matching: find.byTooltip(ko.sessionDismiss)),
      findsNothing,
    );
    await tester.tap(
      find.descendant(of: find.byKey(const ValueKey('row-done1111')), matching: find.byTooltip(ko.sessionDismiss)),
    );
    await tester.pump();
    expect(c.dismissals, ['done1111']);
    expect(c.focused, isNull);
    await tester.tap(find.byKey(const ValueKey('row-idle1111')));
    await tester.pump();
    expect(c.focused?.id, 'idle1111');
  });

  testWidgets('끝나지 않은 stale observed 카드에도 [×] → 지우기 1건. stale owned 카드에는 없다', (tester) async {
    final c = await pumpApp(
      tester,
      sessions: [
        s('gone1111', stale: true),
        s('ownd1111', tag: 'ownd1111', stale: true),
        s('work1111'),
      ],
    );
    Finder x(String id) =>
        find.descendant(of: find.byKey(ValueKey('card-$id')), matching: find.byTooltip(ko.sessionDismiss));
    expect(x('ownd1111'), findsNothing);
    expect(x('work1111'), findsNothing);
    await tester.tap(x('gone1111'));
    await tester.pump();
    expect(c.dismissals, ['gone1111']);
    expect(c.focused, isNull);
  });

  testWidgets('필터: [작업 중]을 고르면 그 묶음만. 크게 보기를 다녀와도 남는다', (tester) async {
    final c = await pumpApp(tester, sessions: mixed);
    await tester.tap(find.byKey(const ValueKey('board-filter-working')));
    await tester.pump();
    expect(c.boardGroup, StatusGroup.working);
    expect(find.byKey(const ValueKey('card-perm1111')), findsNothing);
    expect(find.byKey(const ValueKey('row-done1111')), findsNothing);
    expect(find.byKey(const ValueKey('card-work1111')), findsOneWidget);
    c.openSession(c.board.sessions.first);
    await tester.pump();
    c.closeSession();
    await tester.pump();
    expect(find.byKey(const ValueKey('card-perm1111')), findsNothing);
  });

  testWidgets('목록 보기: 대기·작업 중도 목록 줄. 목록 줄에는 권한 버튼이 없다', (tester) async {
    final c = await pumpApp(tester, sessions: mixed);
    await tester.tap(find.byKey(const ValueKey('board-view-list')));
    await tester.pump();
    expect(c.boardList, isTrue);
    expect(find.byKey(const ValueKey('card-perm1111')), findsNothing);
    expect(find.byKey(const ValueKey('row-perm1111')), findsOneWidget);
    expect(find.byKey(const ValueKey('row-work1111')), findsOneWidget);
    expect(find.text(ko.permAllow), findsNothing);
  });

  testWidgets('프로젝트 범위: 제목이 프로젝트 이름', (tester) async {
    final c = await pumpApp(tester, sessions: mixed);
    c.setFilter(const ProjectFilter('p1'));
    await tester.pump();
    expect(tester.widget<Text>(find.byKey(const ValueKey('board-title'))).data, 'app');
  });

  group('넘치지 않는다', () {
    final long = 'x' * 200;
    List<Session> many() => [
      for (var i = 0; i < 12; i++)
        s(
          's$i${'abcdefgh'}',
          project: i.isEven ? 'p1' : 'p2',
          branch: i == 0 ? long : 'feat/x$i',
          activity: i == 1 ? '$long: $long' : 'Bash: ./gradlew test',
          status: Status.values[i % Status.values.length],
          pending: i.isEven ? answerable : InputPending(i == 3 ? long : 'Which option?'),
          startedAgo: Duration(minutes: i * 13),
          updatedAgo: Duration(hours: i),
          stale: i == 5,
          tag: i % 3 == 0 ? 't$i' : null,
        ),
    ];
    for (final lang in AppLanguage.values) {
      for (final light in [false, true]) {
        for (final size in const [Size(1400, 900), Size(1100, 700), Size(640, 480)]) {
          testWidgets('${lang.name} ${light ? 'light' : 'dark'} ${size.width.toInt()}', (tester) async {
            setLanguage(lang);
            final t = ThemeController(SettingsStore(null));
            await t.setChoice(light ? ThemeChoice.light : ThemeChoice.dark);
            final c = await pumpApp(tester, sessions: many(), theme: t, size: size);
            expectClean(tester, reason: 'cards');
            final str = lang == AppLanguage.en ? en : ko;
            expect(tester.widget<Text>(find.byKey(const ValueKey('board-title'))).data, str.boardAllTitle);
            c.setBoardList(true);
            await tester.pump();
            expectClean(tester, reason: 'list');
            c.setBoardGroup(StatusGroup.done);
            await tester.pump();
            expectClean(tester, reason: 'done only');
          });
        }
      }
    }
  });

  testWidgets('끝난 observed 세션 줄에만 [pitwall로 가져오기]. 누르면 가져오기 1건, 크게 보기는 열지 않는다', (tester) async {
    final c = await pumpApp(
      tester,
      sessions: [
        s('done1111', status: Status.ended),
        s('work1111'),
        s('ownd1111', status: Status.ended, tag: 'ownd1111'),
        s('lose1111', status: Status.ended, project: null),
      ],
    );
    expect(find.byKey(const ValueKey('adopt-done1111')), findsOneWidget);
    expect(find.byKey(const ValueKey('adopt-ownd1111')), findsNothing, reason: 'owned');
    expect(find.byKey(const ValueKey('adopt-lose1111')), findsNothing, reason: '미분류');
    expect(find.byKey(const ValueKey('adopt-work1111')), findsNothing, reason: '돌고 있음');
    await tester.tap(find.byKey(const ValueKey('adopt-done1111')));
    await tester.pump();
    expect(c.adopts, ['done1111']);
    expect(c.focused, isNull);
  });

  testWidgets('끝난 owned 세션 줄에 [이어서]. 대화가 묶이기 전에 끝났거나 돌고 있으면 없다', (tester) async {
    final c = await pumpApp(
      tester,
      sessions: [
        s('done1111', status: Status.ended, tag: 'tag-done'),
        s('tag-none', status: Status.failed, tag: 'tag-none'),
        s('work1111', tag: 'tag-work'),
        s('obsv1111', status: Status.ended),
      ],
    );
    expect(find.byKey(const ValueKey('resume-tag-none')), findsNothing);
    expect(find.byKey(const ValueKey('resume-tag-work')), findsNothing);
    expect(find.byKey(const ValueKey('resume-obsv1111')), findsNothing, reason: 'observed는 [가져오기]');
    await tester.tap(find.byKey(const ValueKey('resume-tag-done')));
    await tester.pump();
    expect(c.resumes, ['done1111']);
    expect(c.focused, isNull, reason: '줄 열기로 새지 않는다');
  });

  testWidgets('끝난 observed 세션 크게 보기에 [pitwall로 가져오기], 돌고 있으면 없다', (tester) async {
    final c = await pumpApp(
      tester,
      sessions: [
        s('done1111', status: Status.ended),
        s('work1111'),
      ],
    );
    c.openSession(c.board.sessions.firstWhere((x) => x.id == 'work1111'));
    await tester.pump();
    expect(find.byKey(const ValueKey('focus-adopt-work1111')), findsNothing);
    c.openSession(c.board.sessions.firstWhere((x) => x.id == 'done1111'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('focus-adopt-done1111')));
    await tester.pump();
    expect(c.adopts, ['done1111']);
  });
}
