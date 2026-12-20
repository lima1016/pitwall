// 사이드바 팀 (DESIGN.md 4.9): 프로젝트 안 팀 줄, 그 아래 팀원, [+ 팀원] → 새 세션 창(팀 채움),
// 새 팀 창, 끌어 넣기(다른 에이전트·끝난 세션은 거부), 팀원 메뉴 "팀에서 빼기", 팀 넣기 실패 알림.

import 'package:flutter/gestures.dart' show kSecondaryMouseButton, PointerDeviceKind;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/client.dart' show ApiException;
import 'package:pitwall_app/api/launch_types.dart';
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/api/team_types.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/main.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/dashed.dart';
import 'package:pitwall_app/ui/sidebar_tree.dart' show SidebarGroupHeader;
import 'package:pitwall_app/ui/team_plan_card.dart';
import 'package:pitwall_app/ui/dialog_kit.dart' show PwTextField;
import 'package:pitwall_app/ui/team_sidebar.dart' show canJoinTeam;
import 'package:pitwall_app/ui/team_mark.dart';

class TeamController extends BoardController {
  TeamController() : super(loadRuntime: () => const RuntimeMissing());

  final added = <(String, String)>[];
  final removed = <(String, String)>[];
  final created = <(String, String)>[];
  final requests = <CreateSessionRequest>[];
  Object? createTeamError;
  Object? createError;
  String readiness = 'ready';

  @override
  Future<String> checkCodex() async => readiness;

  @override
  Future<Team> createTeam(String projectId, String name, {Agent agent = Agent.claude}) async {
    if (createTeamError case final e?) throw e;
    created.add((projectId, name));
    final t = Team(id: 'new', projectId: projectId, name: name, agent: agent);
    teams.apply(TeamUpserted(t));
    return t;
  }

  @override
  Future<void> addTeamMember(String teamId, Session s) async => added.add((teamId, s.key));

  @override
  Future<void> removeTeamMember(String teamId, Session s) async => removed.add((teamId, s.key));

  /// 201이지만 팀에 못 넣었다(`team: null`).
  @override
  Future<Session> createSession(CreateSessionRequest req, {int? intoPane}) async {
    requests.add(req);
    if (createError case final e?) throw e;
    return session('n1');
  }
}

Session session(String id, {String project = 'p1', String? team, Status status = Status.working, Agent agent = Agent.claude}) =>
    Session(
      id: id,
      projectId: project,
      workspace: 'C:\\git\\app-$id',
      branch: 'b-$id',
      origin: OwnedOrigin(id),
      status: status,
      currentActivity: null,
      lastPrompt: null,
      pending: null,
      startedAt: null,
      updatedAt: null,
      team: team,
      agent: agent,
    );

const projects = [
  ProjectSummary(
    id: 'p1',
    name: 'app',
    path: r'C:\git\app',
    sessionCount: 0,
    waitingCount: 0,
    groups: [SessionGroup(id: 'g1', name: '대응')],
  ),
];

Future<TeamController> pumpApp(WidgetTester tester, List<Session> sessions) async {
  tester.view.physicalSize = const Size(1400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final c = TeamController();
  addTearDown(c.dispose);
  c.board.replace(projects, sessions);
  c.teams.apply(const TeamUpserted(Team(id: 't1', projectId: 'p1', name: '결제 개편')));
  c.debugSet(status: ConnectionStatus.open);
  final themes = ThemeController(SettingsStore(null));
  await themes.setChoice(ThemeChoice.dark);
  await tester.pumpWidget(PitwallApp(controller: c, theme: themes));
  await tester.tap(find.byKey(const ValueKey('tree-chevron-p1')));
  await tester.pumpAndSettle();
  return c;
}

Finder row(String id) => find.byKey(ValueKey('tree-session-$id'));
final teamHead = find.byKey(const ValueKey('team-head-t1'));

double top(WidgetTester tester, Finder f) => tester.getTopLeft(f).dy;

Future<void> rightClick(WidgetTester tester, Finder f) async {
  await tester.tap(f, buttons: kSecondaryMouseButton, kind: PointerDeviceKind.mouse);
  await tester.pumpAndSettle();
}

Future<void> dragTo(WidgetTester tester, Finder from, Offset to, {Future<void> Function()? whileOver}) async {
  final g = await tester.startGesture(tester.getCenter(from), kind: PointerDeviceKind.mouse);
  await tester.pump(const Duration(milliseconds: 50));
  final start = tester.getCenter(from);
  for (var i = 1; i <= 10; i++) {
    await g.moveTo(Offset.lerp(start, to, i / 10)!);
    await tester.pump(const Duration(milliseconds: 16));
  }
  await whileOver?.call();
  await g.up();
  await tester.pumpAndSettle();
}

final sessions = [
  session('s1', team: 't1'),
  session('s2', team: 't1'),
  session('s3'),
  session('g1s'),
];

void main() {
  testWidgets('macOS에서 Control 클릭과 보조 클릭으로 팀과 세션 메뉴를 연다', (tester) async {
    final c = await pumpApp(tester, sessions);
    final before = (c.teamChannel, c.focusKey);
    for (final target in [(teamHead, ko.teamDelete), (row('s3'), ko.sessionStop)]) {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.tap(target.$1, kind: PointerDeviceKind.mouse);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect((c.teamChannel, c.focusKey), before);
      expect(find.text(target.$2), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await rightClick(tester, target.$1);
      expect(find.text(target.$2), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('team_members_render_under_team_not_in_groups', (tester) async {
    await pumpApp(tester, sessions);
    expect(find.descendant(of: teamHead, matching: find.text('결제 개편')), findsOneWidget);
    expect(find.descendant(of: teamHead, matching: find.byType(TeamMark)), findsOneWidget);
    // 팀원은 팀 줄 아래 한 번만, 그룹·그룹 없음 묶음에는 없다.
    expect(row('s1'), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('tree-loose-p1')), matching: row('s1')), findsNothing);
    expect(find.descendant(of: find.byKey(const ValueKey('tree-team-t1')), matching: row('s1')), findsOneWidget);
    expect(top(tester, row('s1')), greaterThan(top(tester, teamHead)));
    expect(top(tester, row('s2')), greaterThan(top(tester, row('s1'))));
    final add = find.byKey(const ValueKey('team-add-t1'));
    expect(top(tester, add), greaterThan(top(tester, row('s2'))));
    // 팀원 줄은 팀 줄과 같은 높이 줄, 한 단계 들인다.
    double left(String id) => tester.getTopLeft(find.descendant(of: row(id), matching: find.text('b-$id'))).dx;
    expect(left('s1'), greaterThan(left('s3')));
    expect(tester.getSize(add).height, tester.getSize(teamHead).height);
    // 화살표로 접으면 팀원과 [+ 팀원]이 숨는다(줄을 누르면 채널이 열린다).
    await tester.tap(find.descendant(of: teamHead, matching: find.byIcon(Icons.chevron_right_rounded)));
    await tester.pumpAndSettle();
    expect(row('s1'), findsNothing);
    expect(add, findsNothing);
  });

  testWidgets('member_activity_updates_on_activity_only_change', (tester) async {
    final c = await pumpApp(tester, sessions);
    final s1 = sessions.first;
    Session withActivity(String a) => Session(
      id: s1.id,
      projectId: s1.projectId,
      workspace: s1.workspace,
      branch: s1.branch,
      origin: s1.origin,
      status: s1.status,
      currentActivity: a,
      lastPrompt: null,
      pending: null,
      startedAt: null,
      updatedAt: null,
      team: s1.team,
    );
    c.debugApplyLive(SessionUpserted(withActivity('Edit a.rs')));
    await tester.pumpAndSettle();
    expect(find.descendant(of: row('s1'), matching: find.text('Edit a.rs')), findsOneWidget);
    c.debugApplyLive(SessionUpserted(withActivity('Bash cargo test')));
    await tester.pumpAndSettle();
    expect(find.descendant(of: row('s1'), matching: find.text('Bash cargo test')), findsOneWidget);
  });

  testWidgets('member_of_other_team_drop_is_refused', (tester) async {
    final c = await pumpApp(tester, [...sessions, session('x1', team: 't2')]);
    c.teams.apply(const TeamUpserted(Team(id: 't2', projectId: 'p1', name: '온보딩')));
    await tester.pumpAndSettle();
    // t2 팀원 줄은 끌 수 없으므로 판정 함수로 확인한다.
    expect(
      canJoinTeam(const Team(id: 't1', projectId: 'p1', name: '결제 개편'), session('x1', team: 't2')),
      isFalse,
    );
    expect(canJoinTeam(const Team(id: 't1', projectId: 'p1', name: '결제 개편'), session('s3')), isTrue);
  });

  testWidgets('team_head_stands_out_with_accent_bar_and_chat_mark', (tester) async {
    await pumpApp(tester, sessions);
    final bar = find.descendant(of: teamHead, matching: find.byKey(const ValueKey('team-head-accent')));
    expect(bar, findsOneWidget);
    final box = tester.widget<DecoratedBox>(bar).decoration as BoxDecoration;
    final p = tester.element(teamHead).pal;
    expect((box.border! as Border).left.color, p.brand);
    expect(box.color, isNotNull);
    // 말풍선 + #: 말풍선은 강조색, #는 그 위 글자색.
    expect(find.descendant(of: teamHead, matching: find.byKey(const ValueKey('team-mark-hash'))), findsOneWidget);
  });

  testWidgets('unread_badge_shows_count', (tester) async {
    final c = await pumpApp(tester, sessions);
    final badge = find.byKey(const ValueKey('team-unread-t1'));
    expect(badge, findsNothing);
    for (var i = 1; i <= 3; i++) {
      c.teams.apply(
        TeamMessageEvent(
          TeamMessage(
            id: i,
            teamId: 't1',
            at: null,
            from: 's1',
            fromName: 's1',
            to: const ['s2'],
            text: 'x',
            deliveries: const {},
          ),
        ),
      );
    }
    await tester.pump();
    expect(find.descendant(of: badge, matching: find.text('3')), findsOneWidget);
  });

  testWidgets('other_agent_drop_is_refused', (tester) async {
    final c = await pumpApp(tester, [...sessions, session('o1', agent: Agent.codex)]);
    final block = find.byKey(const ValueKey('tree-team-t1'));
    await dragTo(
      tester,
      row('o1'),
      tester.getCenter(teamHead),
      whileOver: () async => expect(find.byKey(const ValueKey('team-drop-refused-t1')), findsOneWidget),
    );
    expect(c.added, isEmpty);
    expect(find.byKey(const ValueKey('team-drop-refused-t1')), findsNothing);
    // 같은 에이전트의 살아 있는 세션은 넣는다.
    await dragTo(tester, row('s3'), tester.getCenter(teamHead));
    expect(c.added, [('t1', 's3')]);
    expect(block, findsOneWidget);
  });

  testWidgets('팀원 추가에서 기존 세션을 고르면 새로 띄우지 않는다', (tester) async {
    final c = await pumpApp(tester, sessions);
    await tester.tap(find.byKey(const ValueKey('team-add-t1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('team-existing')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('team-existing-s3')));
    await tester.pumpAndSettle();
    expect(c.added, [('t1', 's3')]);
    expect(c.requests, isEmpty);
  });

  testWidgets('new_session_dialog_carries_team', (tester) async {
    final c = await pumpApp(tester, sessions);
    c.rememberAgent(Agent.codex);
    c.rememberLocation(LaunchLocation.newWorktree);
    await tester.tap(find.byKey(const ValueKey('team-add-t1')));
    await tester.pumpAndSettle();
    expect(find.text('${ko.teamMemberTitle} · 결제 개편'), findsOneWidget);
    expect(find.byKey(const ValueKey('new-prompt')), findsNothing);
    expect(find.byKey(const ValueKey('new-agent-codex')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('team-role-2')));
    await tester.tap(find.byKey(const ValueKey('team-face-5')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(ko.teamMemberAdd));
    await tester.pumpAndSettle();
    expect(c.teamChannel, 't1', reason: '팀 채널에 머문다');
    expect(c.focused, isNull);
    expect(c.requests.single.team, 't1');
    expect(c.requests.single.agent, Agent.claude);
    expect(c.lastAgent, Agent.codex, reason: '사용자가 고른 것은 그대로');
    final (name, duty) = ko.teamRoles[2];
    expect(c.requests.single.member!.toJson(), {'name': name, 'duty': duty, 'face': 5});
    expect(c.requests.single.projectId, 'p1');
    expect(c.requests.single.location, LaunchLocation.mainFolder, reason: '일반 세션의 마지막 위치를 따르지 않는다');
    // 201인데 team이 비었다: 알림 한 줄.
    expect(find.text(ko.teamJoinFailed), findsOneWidget);
  });

  testWidgets('role_keeps_what_the_user_typed_and_bad_name_is_blocked', (tester) async {
    final c = await pumpApp(tester, sessions);
    await tester.tap(find.byKey(const ValueKey('team-add-t1')));
    await tester.pumpAndSettle();
    String text(String key) =>
        tester.widget<PwTextField>(find.byKey(ValueKey(key))).controller.text;
    expect((text('team-member-name'), text('team-member-duty')), ko.teamRoles[0]);
    await tester.enterText(find.byKey(const ValueKey('team-member-duty')), '결제 화면만');
    await tester.tap(find.byKey(const ValueKey('team-role-1')));
    await tester.pumpAndSettle();
    expect(text('team-member-name'), ko.teamRoles[1].$1);
    expect(text('team-member-duty'), '결제 화면만');
    for (final (bad, message) in [('a,b', ko.teamMemberNameInvalid), ('b-s1', ko.teamMemberNameDuplicate)]) {
      await tester.enterText(find.byKey(const ValueKey('team-member-name')), bad);
      await tester.tap(find.text(ko.teamMemberAdd));
      await tester.pumpAndSettle();
      expect(find.text(message), findsOneWidget);
    }
    expect(c.requests, isEmpty);
  });

  testWidgets('delete_names_only_members_that_will_end', (tester) async {
    final c = await pumpApp(tester, sessions);
    c.teams.apply(
      const TeamUpserted(
        Team(
          id: 't1',
          projectId: 'p1',
          name: '결제 개편',
          profiles: {'s1': TeamProfile(face: 0, spawned: true), 's2': TeamProfile(face: 1)},
        ),
      ),
    );
    await tester.pumpAndSettle();
    await rightClick(tester, teamHead);
    await tester.tap(find.text(ko.teamDelete));
    await tester.pumpAndSettle();
    expect(find.text(ko.teamDeleteConfirm('결제 개편', ['b-s1'])), findsOneWidget);
  });

  testWidgets('new_team_dialog_shows_server_error_in_one_line', (tester) async {
    final c = await pumpApp(tester, sessions);
    c.createTeamError = const ApiException(409, 'duplicate_name');
    await rightClick(tester, find.text('app').first);
    await tester.tap(find.text(ko.teamNew));
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('team-name-field'));
    await tester.enterText(field, '결제 개편');
    await tester.tap(find.byKey(const ValueKey('team-name-save')));
    await tester.pumpAndSettle();
    expect(find.text(ko.teamNameDuplicate), findsOneWidget);
    expect(field, findsOneWidget);
    // 41자는 보내지 않는다.
    c.createTeamError = null;
    await tester.enterText(field, '가' * 41);
    await tester.tap(find.byKey(const ValueKey('team-name-save')));
    await tester.pumpAndSettle();
    expect(find.text(ko.teamNameInvalid), findsOneWidget);
    expect(c.created, isEmpty);
    c.readiness = 'login';
    await tester.tap(find.byKey(const ValueKey('new-agent-codex')));
    await tester.pumpAndSettle();
    expect(find.text(ko.codexLogin), findsOneWidget);
    expect(find.text(ko.codexStartSetup), findsOneWidget);
    await tester.enterText(field, ' 온보딩 ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(c.created, isEmpty);
    c.readiness = 'ready';
    await tester.tap(find.text(ko.codexRecheck));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('team-name-save')));
    await tester.pumpAndSettle();
    expect(c.created, [('p1', '온보딩')]);
    expect(c.teams.team('new')?.agent, Agent.codex);
    expect(field, findsNothing);
    expect(c.teamChannel, 'new', reason: '만들면 바로 채널');
    await tester.tap(find.byKey(const ValueKey('team-chat-add')));
    await tester.pumpAndSettle();
    expect(find.text('${ko.teamMemberTitle} · 온보딩'), findsOneWidget);
    expect(find.byKey(const ValueKey('new-agent-claude')), findsNothing);
    expect(find.byKey(const ValueKey('team-existing')), findsNothing);
    await tester.tap(find.text(ko.teamMemberAdd));
    await tester.pumpAndSettle();
    expect(c.requests.single.agent, Agent.codex);
  });

  testWidgets('member_context_menu_removes_from_team', (tester) async {
    final c = await pumpApp(tester, sessions);
    await rightClick(tester, row('s2'));
    await tester.tap(find.text(ko.teamLeave));
    await tester.pumpAndSettle();
    expect(c.removed, [('t1', 's2')]);
    // 팀 밖 세션 메뉴에는 없다.
    await rightClick(tester, row('s3'));
    expect(find.text(ko.teamLeave), findsNothing);
  });

  group('팀 줄 테마', () {
    tearDown(() => Look.current = Look.basic);
    final looks = {
      'basic': (Palette.dark, Look.basic),
      'grandPrix': (Palette.grandPrixDark, Look.grandPrix),
      'sketchbook': (Palette.sketchbookLight, Look.sketchbook),
      'forest': (Palette.forestDark, Look.forest),
      'panorama': (Palette.aurora, Look.basic),
    };
    for (final MapEntry(key: name, value: (palette, look)) in looks.entries) {
      testWidgets('team_head_accent_and_add_chip_follow_$name', (tester) async {
        Look.current = look;
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: [palette]),
            home: Scaffold(
              body: SizedBox(
                width: 260,
                child: Column(
                  children: [
                    SidebarGroupHeader(label: '결제 개편', live: 0, guideColor: palette.line, accent: true, icon: const TeamMark()),
                    TeamPlanCard(
                      plan: const TeamPlan(tasks: [TeamTask(id: 1, title: 't', spec: '-', assignee: 'ui')], newMembers: [NewMember(name: 'ui', face: 1)]),
                      faceOf: (_) => 1,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull);
        final accent = find.byKey(const ValueKey('team-head-accent'));
        final box = tester.widget<DecoratedBox>(accent).decoration as BoxDecoration;
        final dashed = find.descendant(of: find.byType(SidebarGroupHeader), matching: find.byWidgetPredicate((w) => w is CustomPaint && w.foregroundPainter is DashedLeftLine));
        final chipDashed = find.descendant(of: find.byKey(const ValueKey('team-plan-add')), matching: find.byWidgetPredicate((w) => w is CustomPaint && w.foregroundPainter is DashedBorder));
        final bubble = tester.widgetList<SvgPicture>(find.descendant(of: find.byType(TeamMark), matching: find.byType(SvgPicture))).first;
        final asset = (bubble.bytesLoader as SvgAssetLoader).assetName;
        expect(asset, switch (name) {
          'grandPrix' => 'assets/team_bubble_gp.svg',
          'sketchbook' => 'assets/team_bubble_sketch.svg',
          'forest' => 'assets/team_bubble_forest.svg',
          _ => 'assets/team_bubble.svg',
        });
        switch (name) {
          case 'forest':
            // 돌: 막대 없이 둥근 바탕.
            expect(box.border, isNull);
            expect(box.borderRadius, isNotNull);
          case 'sketchbook':
            expect(dashed, findsOneWidget, reason: '연필 점선 막대');
            expect(chipDashed, findsOneWidget);
          case 'grandPrix':
            expect(box.gradient, isNotNull, reason: '피트 레인처럼 왼쪽에서 옅어지는 바탕');
            expect((box.border! as Border).left.width, 3);
          case 'panorama':
            expect(box.boxShadow, isNotEmpty, reason: '별빛');
          default:
            expect((box.border! as Border).left.color, palette.brand);
        }
        if (name != 'sketchbook') {
          expect(dashed, findsNothing);
          expect(chipDashed, findsNothing);
        }
      });
    }
  });
}
