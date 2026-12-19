// 리더 팀 작업 패널: 머리 "작업 n/m", 작업 칸 상태·결과, 칸을 누르면 담당 팀원 터미널,
// 테마마다 다른 진행 표시(그랑프리 체커기는 다 끝났을 때만), 애니메이션 멈춤.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/team_types.dart';
import 'package:pitwall_app/i18n/ko.dart' show ko;
import 'package:pitwall_app/api/types.dart' show TeamUpserted;
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/beat.dart';
import 'package:pitwall_app/ui/team_task_panel.dart';

import 'team_channel_test.dart' show pumpChat, backChip;

const _ko = ko;

TeamPlan _plan(List<TaskStatus> states, {bool started = true}) => TeamPlan(
  started: started,
  tasks: [
    for (final (i, s) in states.indexed)
      TeamTask(
        id: i + 1,
        title: i == 0 ? '결제 API 응답 형식을 정리하고 오류 코드를 하나로 맞추는 아주 긴 작업 제목' : '작업 제목 ${i + 1}',
        spec: '-',
        assignee: i.isEven ? '아주긴이름의팀원입니다정말로' : 'b-s2',
        deps: i == 0 ? const [] : [i],
        status: s,
        result: switch (s) {
          TaskStatus.failed => '빌드가 깨져서 멈췄어요 로그가 아주 길게 이어지는 실패 이유',
          TaskStatus.done => '테스트 통과',
          _ => null,
        },
      ),
  ],
);

Future<void> _pump(
  WidgetTester tester,
  Palette palette,
  TeamPlan? plan, {
  Look look = Look.basic,
  bool still = false,
  double height = 640,
  void Function(String)? onOpen,
}) async {
  Look.current = look;
  addTearDown(() => Look.current = Look.basic);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(extensions: [palette]),
      // 팔레트를 바꿔 다시 펌프할 때 섞이는 중간 테마 없이.
      themeAnimationDuration: Duration.zero,
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: still),
        child: Scaffold(
          body: Align(
            alignment: Alignment.topRight,
            child: SizedBox(
              width: 250,
              height: height,
              child: TeamTaskPanel(
                plan: plan,
                faceOf: (_) => 2,
                onOpen: (name) => name == 'b-s2' && onOpen != null ? () => onOpen(name) : null,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// 화면에서 떼어 박자 타이머를 남기지 않는다.
Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump();
}

const _all = [
  TaskStatus.done,
  TaskStatus.running,
  TaskStatus.asking,
  TaskStatus.failed,
  TaskStatus.ready,
  TaskStatus.pending,
];

void main() {
  testWidgets('shows_count_and_status_per_task', (tester) async {
    await _pump(tester, Palette.dark, null);
    expect(find.text(_ko.teamTasks), findsOneWidget);
    expect(find.text(_ko.teamTasksEmpty), findsOneWidget);
    expect(find.byKey(const ValueKey('team-task-1')), findsNothing);

    // 제안 중인 계획도 시작 전이다.
    await _pump(tester, Palette.dark, _plan(_all, started: false));
    expect(find.text(_ko.teamTasksEmpty), findsOneWidget);
    expect(find.byKey(const ValueKey('team-task-1')), findsNothing);

    await _pump(tester, Palette.dark, _plan(_all));
    expect(find.text(_ko.teamTasksEmpty), findsNothing);
    expect(find.text('1/6'), findsOneWidget);
    for (var id = 1; id <= 6; id++) {
      expect(find.byKey(ValueKey('team-task-$id')), findsOneWidget);
    }
    expect(find.text(_ko.teamTaskDone), findsOneWidget);
    expect(find.text(_ko.teamTaskRunning), findsOneWidget);
    expect(find.text(_ko.teamTaskAsking), findsOneWidget);
    expect(find.text(_ko.teamTaskFailed), findsOneWidget);
    // 실패 이유와 끝난 결과는 한 줄.
    final reason = tester.widget<Text>(find.textContaining('빌드가 깨져서'));
    expect(reason.maxLines, 1);
    expect(reason.overflow, TextOverflow.ellipsis);
    expect(find.text('테스트 통과'), findsOneWidget);
    // 먼저 끝나야 할 작업.
    expect(find.textContaining('← 1', findRichText: true), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('tap_opens_member_terminal', (tester) async {
    final c = await pumpChat(tester);
    c.teams.apply(
      TeamUpserted(
        Team(
          id: 't1',
          projectId: 'p1',
          name: '결제 개편',
          leader: 's1',
          plan: TeamPlan(
            started: true,
            tasks: const [
              TeamTask(id: 1, title: '응답 형식', spec: '-', assignee: '없는팀원', status: TaskStatus.done),
              TeamTask(id: 2, title: '통합 테스트', spec: '-', assignee: 'b-s2', status: TaskStatus.running),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // 리더 팀은 오른쪽이 작업 패널, 팀원 목록은 머리줄 버튼 뒤.
    expect(find.byType(TeamTaskPanel), findsOneWidget);
    expect(find.byKey(const ValueKey('team-roster')), findsNothing);
    expect(tester.getSize(find.byType(TeamTaskPanel)).width, 250);

    // 빠진 팀원의 작업은 눌러도 아무 일 없다.
    await tester.tap(find.byKey(const ValueKey('team-task-1')));
    await tester.pumpAndSettle();
    expect(c.focused, isNull);

    await tester.tap(find.byKey(const ValueKey('team-task-2')));
    await tester.pumpAndSettle();
    expect(c.focused?.key, 's2');
    expect(backChip, findsOneWidget);
  });

  testWidgets('roster_button_shows_members_with_leader_badge', (tester) async {
    final c = await pumpChat(tester);
    c.teams.apply(const TeamUpserted(Team(id: 't1', projectId: 'p1', name: '결제 개편', leader: 's1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('team-roster')), findsNothing);
    await tester.tap(find.byTooltip(_ko.teamRoster));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('team-roster')), findsOneWidget);
    expect(find.byKey(const ValueKey('team-leader-badge')), findsOneWidget);
    expect(
      find.descendant(of: find.byKey(const ValueKey('team-leader-badge')), matching: find.text(_ko.teamLeaderName)),
      findsOneWidget,
    );
  });

  testWidgets('team_without_leader_keeps_roster_panel', (tester) async {
    await pumpChat(tester);
    expect(find.byType(TeamTaskPanel), findsNothing);
    expect(find.byKey(const ValueKey('team-roster')), findsOneWidget);
    expect(find.byKey(const ValueKey('team-leader-badge')), findsNothing);
  });

  group('each_look_builds_without_overflow', () {
    final looks = {
      'basic_dark': (Palette.dark, Look.basic, 'basic'),
      'basic_light': (Palette.light, Look.basic, 'basic'),
      'grandPrix_dark': (Palette.grandPrixDark, Look.grandPrix, 'grandPrix'),
      'grandPrix_light': (Palette.grandPrixLight, Look.grandPrix, 'grandPrix'),
      'sketchbook_light': (Palette.sketchbookLight, Look.sketchbook, 'sketchbook'),
      'sketchbook_dark': (Palette.sketchbookDark, Look.sketchbook, 'sketchbook'),
      'forest_dark': (Palette.forestDark, Look.forest, 'forest'),
      'forest_light': (Palette.forestLight, Look.forest, 'forest'),
      'panorama_midnight': (Palette.midnight, Look.basic, 'panorama'),
      'panorama_aurora': (Palette.aurora, Look.basic, 'panorama'),
      'panorama_sunset': (Palette.sunset, Look.basic, 'panorama'),
    };
    for (final MapEntry(key: name, value: (palette, look, kind)) in looks.entries) {
      testWidgets(name, (tester) async {
        // 작업 수가 적을 때·많을 때, 낮은 높이까지.
        for (final states in [
          _all,
          [for (var i = 0; i < 14; i++) _all[i % _all.length]],
        ]) {
          for (final height in [640.0, 220.0]) {
            await _pump(tester, palette, _plan(states), look: look, height: height, still: true);
            expect(tester.takeException(), isNull);
            expect(find.byKey(ValueKey('team-task-progress-$kind')), findsOneWidget);
          }
        }
        await _pump(tester, palette, null, look: look, still: true);
        expect(tester.takeException(), isNull);
        await _unmount(tester);
      });
    }
  });

  testWidgets('checkered_flag_only_when_all_done', (tester) async {
    await _pump(tester, Palette.grandPrixDark, _plan([TaskStatus.done, TaskStatus.running]), look: Look.grandPrix);
    expect(find.textContaining('S1 ', findRichText: true), findsOneWidget);
    expect(find.textContaining('S2 ', findRichText: true), findsOneWidget);
    expect(tester.widget<CheckeredFlag>(find.byType(CheckeredFlag)).win, isFalse);

    await _pump(tester, Palette.grandPrixDark, _plan([TaskStatus.done, TaskStatus.done]), look: Look.grandPrix);
    expect(tester.widget<CheckeredFlag>(find.byType(CheckeredFlag)).win, isTrue);

    // 다른 테마에는 체커기가 없다.
    await _pump(tester, Palette.dark, _plan([TaskStatus.done, TaskStatus.done]));
    expect(find.byType(CheckeredFlag), findsNothing);
    await _unmount(tester);
  });

  testWidgets('animation_pauses_when_reduced_or_hidden', (tester) async {
    final running = _plan([TaskStatus.running, TaskStatus.asking]);
    // 애니메이션 줄이기: 반짝임도 고리도 박자를 듣지 않는다.
    await _pump(tester, Palette.midnight, running, still: true);
    await tester.pump(const Duration(milliseconds: 300));
    expect(TaskTwinkle.debugClockRunning, isFalse);
    expect(Beat.debugListeners, 0);
    await _pump(tester, Palette.dark, running, still: true);
    await tester.pump(const Duration(milliseconds: 300));
    expect(Beat.debugListeners, 0);

    // 켜면 파노라마 반짝임이 돈다.
    await _pump(tester, Palette.midnight, running);
    await tester.pump(const Duration(milliseconds: 300));
    expect(TaskTwinkle.debugClockRunning, isTrue);

    // 창이 숨으면 멈추고, 다시 보이면 돈다.
    addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    expect(TaskTwinkle.debugClockRunning, isFalse);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(TaskTwinkle.debugClockRunning, isTrue);

    // 작업이 다 끝나면 반짝일 것이 없다.
    await _pump(tester, Palette.midnight, _plan([TaskStatus.done]));
    await tester.pump(const Duration(milliseconds: 300));
    expect(TaskTwinkle.debugClockRunning, isFalse);
    await _unmount(tester);
  });
}
