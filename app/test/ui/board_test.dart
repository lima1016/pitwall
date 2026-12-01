// M6.0 보드 (DESIGN.md 8.1 "M6.0 UI 개편" 보드): 상태 묶음, 대기 카드(명령·[허용][거부…]), 작업 중 카드(도구·대상·경과),
// 완료 목록 줄, 필터 세그먼트와 카드/목록 전환. 권한 응답은 버튼을 눌렀을 때만 1건.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/en.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/i18n/strings.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/state/board_state.dart';
import 'package:pitwall_app/state/status_groups.dart';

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
  );
}

final mixed = [
  s('done1111', status: Status.ended),
  s('work1111', activity: 'Edit: app/lib/ui/sidebar.dart', startedAgo: const Duration(minutes: 12, seconds: 30)),
  s('perm1111', status: Status.needsPermission, pending: answerable, updatedAgo: const Duration(minutes: 3, seconds: 5)),
  s('idle1111', status: Status.idle),
  s('inpt1111', status: Status.needsInput, pending: const InputPending('Partial refunds too?')),
];

Finder groupHeader(StatusGroup g) => find.byKey(ValueKey('board-group-${g.name}'));

void main() {
  testWidgets('머리줄: "전체 세션", "세션 N개 · 대기 M", 필터 세그먼트 개수', (tester) async {
    await pumpApp(tester, sessions: mixed);
    expect(tester.widget<Text>(find.byKey(const ValueKey('board-title'))).data, ko.boardAllTitle);
    expect(find.text(ko.boardSummary(5, 2)), findsOneWidget);
    String seg(String id) => tester
        .widgetList<Text>(find.descendant(of: find.byKey(ValueKey('board-filter-$id')), matching: find.byType(Text)))
        .map((t) => t.data)
        .join(' ');
    expect(seg('all'), '${ko.filterAll} 5');
    expect(seg('waiting'), '${ko.filterWaiting} 2');
    expect(seg('working'), '${ko.groupWorking} 1');
    expect(seg('done'), '${ko.groupDone} 2');
  });

  testWidgets('묶음: 나를 기다림 → 작업 중 → 완료. 빈 묶음은 숨긴다', (tester) async {
    await pumpApp(tester, sessions: mixed);
    final ys = [for (final g in StatusGroup.values) tester.getTopLeft(groupHeader(g)).dy];
    expect(ys, orderedEquals([...ys]..sort()));
    expect(find.descendant(of: groupHeader(StatusGroup.waiting), matching: find.text(ko.groupWaiting)), findsOneWidget);

    await pumpApp(tester, sessions: [s('work1111')]);
    expect(groupHeader(StatusGroup.waiting), findsNothing);
    expect(groupHeader(StatusGroup.done), findsNothing);
    expect(groupHeader(StatusGroup.working), findsOneWidget);
  });

  testWidgets('대기 카드: 권한 요청 pill, 명령 코드, [허용] [거부…]. 남은 시간 막대는 없다. 누르기 전 0건, 누르면 1건', (tester) async {
    final c = await pumpApp(tester, sessions: mixed);
    final card = find.byKey(const ValueKey('card-perm1111'));
    expect(find.descendant(of: card, matching: find.text(ko.status(Status.needsPermission))), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text('Bash: rm -rf x')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text(ko.ago(const Duration(minutes: 3)))), findsOneWidget);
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

  testWidgets('작업 중 카드: 도구(흐린 mono)와 대상, 메타(프로젝트·브랜치), 경과 "N분째"', (tester) async {
    await pumpApp(tester, sessions: mixed);
    final card = find.byKey(const ValueKey('card-work1111'));
    expect(find.descendant(of: card, matching: find.text('Edit')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text('app/lib/ui/sidebar.dart')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text('app')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text('feat/x')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text(ko.elapsedFor(const Duration(minutes: 12)))), findsOneWidget);
  });

  testWidgets('완료는 목록 줄(카드 아님). 끝난 세션 줄에만 [×] → 지우기 1건. 줄을 누르면 크게 보기', (tester) async {
    final c = await pumpApp(tester, sessions: mixed);
    expect(find.byKey(const ValueKey('card-done1111')), findsNothing);
    expect(find.byKey(const ValueKey('row-done1111')), findsOneWidget);
    expect(find.byKey(const ValueKey('row-idle1111')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('row-idle1111')), matching: find.byTooltip(ko.sessionDismiss)), findsNothing);
    await tester.tap(find.descendant(of: find.byKey(const ValueKey('row-done1111')), matching: find.byTooltip(ko.sessionDismiss)));
    await tester.pump();
    expect(c.dismissals, ['done1111']);
    expect(c.focused, isNull);
    await tester.tap(find.byKey(const ValueKey('row-idle1111')));
    await tester.pump();
    expect(c.focused?.id, 'idle1111');
  });

  testWidgets('필터: [작업 중]을 고르면 그 묶음만. 크게 보기를 다녀와도 남는다', (tester) async {
    final c = await pumpApp(tester, sessions: mixed);
    await tester.tap(find.byKey(const ValueKey('board-filter-working')));
    await tester.pump();
    expect(c.boardGroup, StatusGroup.working);
    expect(groupHeader(StatusGroup.waiting), findsNothing);
    expect(groupHeader(StatusGroup.done), findsNothing);
    expect(find.byKey(const ValueKey('card-work1111')), findsOneWidget);
    c.openSession(c.board.sessions.first);
    await tester.pump();
    c.closeSession();
    await tester.pump();
    expect(groupHeader(StatusGroup.waiting), findsNothing);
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
}
