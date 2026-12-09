// 오른쪽 패널 [팀] 탭 (DESIGN.md 4.8): 팀원 세션일 때만 보이는 팀 대화, 받는 사람, 멈춤·이어가기, 전달 요약,
// 접힌 띠의 안 읽은 수, `team.paused` 알림.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/client.dart' show ApiException;
import 'package:pitwall_app/api/team_types.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/main.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/state/notices.dart';
import 'package:pitwall_app/ui/common.dart' show PwIconButton;

import '../widget_test.dart' show FakeController;

class ChatController extends FakeController {
  final sends = <(String, List<String>?, String)>[];
  final resumes = <String>[];
  Object? sendError;
  int _next = 100;

  /// 있으면 보내기 응답을 이것이 끝날 때까지 미룬다.
  Future<void>? gate;

  @override
  Future<TeamMessage> sendTeamMessage(String teamId, List<String>? to, String text) async {
    if (sendError case final e?) throw e;
    if (gate case final g?) await g;
    sends.add((teamId, to, text));
    final m = TeamMessage(
      id: _next++,
      teamId: teamId,
      at: null,
      from: null,
      fromName: null,
      to: to ?? const [],
      text: text,
      deliveries: const {},
    );
    teams.apply(TeamMessageEvent(m));
    return m;
  }

  @override
  Future<void> resumeTeam(String teamId) async => resumes.add(teamId);
}

Session member(String id, {String? team = 't1'}) => Session(
  id: id,
  projectId: 'p1',
  workspace: 'C:\\git\\app-$id',
  branch: 'b-$id',
  origin: OwnedOrigin(id),
  status: Status.idle,
  currentActivity: null,
  lastPrompt: null,
  pending: null,
  stale: false,
  startedAt: null,
  updatedAt: null,
  team: team,
);

const projects = [ProjectSummary(id: 'p1', name: 'app', path: r'C:\git\app', sessionCount: 0, waitingCount: 0)];

final sessions = [member('s1'), member('s2'), member('s3'), member('x1', team: null), member('y1', team: 't2')];

TeamMessage msg(
  int id, {
  String? from = 's2',
  List<String> to = const ['s1'],
  String text = '환불은 7일 안',
  Map<String, DeliveryState> deliveries = const {},
}) => TeamMessage(
  id: id,
  teamId: 't1',
  at: null,
  from: from,
  fromName: from == null ? null : 'b-$from',
  to: to,
  text: text,
  deliveries: deliveries,
);

Future<ChatController> pumpChat(
  WidgetTester tester, {
  Size size = const Size(1400, 900),
  bool paused = false,
  String focus = 's1',
  bool teamTab = true,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final c = ChatController();
  addTearDown(c.dispose);
  c.board.replace(projects, sessions);
  c.teams.apply(TeamUpserted(Team(id: 't1', projectId: 'p1', name: '결제 개편', paused: paused)));
  c.teams.apply(const TeamUpserted(Team(id: 't2', projectId: 'p1', name: '온보딩')));
  c.debugSet(status: ConnectionStatus.open);
  if (teamTab) c.setRightPanelTab(RightPanelTab.team);
  final themes = ThemeController(SettingsStore(null));
  await themes.setChoice(ThemeChoice.dark);
  await tester.pumpWidget(PitwallApp(controller: c, theme: themes));
  c.openSession(c.board.byKey(focus)!);
  // 팀원에 포커스하면 [팀]이 골라진다: 다른 탭에서 시작하는 테스트는 [파일]로 되돌린다.
  if (!teamTab) c.setRightPanelTab(RightPanelTab.files);
  await tester.pumpAndSettle();
  return c;
}

final teamTab = find.byKey(const ValueKey('right-panel-tab-team'));
final chat = find.byKey(const ValueKey('team-chat'));
final input = find.byKey(const ValueKey('team-chat-input'));
final sendButton = find.byKey(const ValueKey('team-chat-send'));
final target = find.byKey(const ValueKey('team-chat-target'));

Future<void> focusSession(WidgetTester tester, ChatController c, String id) async {
  c.openSession(c.board.byKey(id)!);
  await tester.pumpAndSettle();
}

Future<void> pressEnter(WidgetTester tester, {bool shift = false}) async {
  if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('paused_event_notifies_once_without_text', (tester) async {
    final c = await pumpChat(tester, teamTab: false);
    c.teams.apply(TeamMessageEvent(msg(1, text: '비밀 본문')));
    c.teams.apply(const TeamPausedEvent('t1'));
    c.teams.apply(const TeamPausedEvent('t1'));
    await tester.pump();
    final notices = NoticeScope.read(tester.element(find.byType(Scaffold).first))!;
    expect(notices.pending, 1);
    expect(notices.current!.title, ko.teamPausedNotice('결제 개편'));
    expect(notices.current!.title.contains('비밀'), isFalse);
    expect(notices.current!.subtitle, isNull);
    // 일반 메시지는 알림 없음.
    notices.close(notices.current!.id);
    c.teams.apply(TeamMessageEvent(msg(2)));
    await tester.pump();
    expect(notices.pending, 0);
  });

  testWidgets('default_target_is_all_with_count', (tester) async {
    final c = await pumpChat(tester);
    expect(chat, findsOneWidget);
    expect(find.descendant(of: target, matching: find.text(ko.teamTargetLabel(ko.teamAllCount(3)))), findsOneWidget);
    await tester.enterText(input, '다들 결제 쪽부터');
    await pressEnter(tester);
    expect(c.sends, [('t1', null, '다들 결제 쪽부터')]);
    expect(tester.widget<TextField>(input).controller!.text, '');
    // 보낸 메시지는 "나 → 전체"로 보인다.
    expect(find.descendant(of: chat, matching: find.text('${ko.teamMe} → ${ko.teamAll}')), findsOneWidget);
  });

  testWidgets('shift_enter_does_not_send', (tester) async {
    final c = await pumpChat(tester);
    await tester.enterText(input, '첫 줄');
    await pressEnter(tester, shift: true);
    expect(c.sends, isEmpty);
  });

  testWidgets('last_target_is_remembered', (tester) async {
    final c = await pumpChat(tester);
    await tester.tap(target);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('team-chat-target-s2')));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(c.teams.lastTarget('t1'), ['s2']);
    expect(find.descendant(of: target, matching: find.text(ko.teamTargetLabel('b-s2'))), findsOneWidget);
    await tester.enterText(input, '너만');
    await pressEnter(tester);
    expect(c.sends.single.$2, ['s2']);
    // 다른 팀원으로 옮겨도 같은 대상.
    await focusSession(tester, c, 's3');
    expect(find.descendant(of: target, matching: find.text(ko.teamTargetLabel('b-s2'))), findsOneWidget);
  });

  testWidgets('paused_row_resume_calls_api', (tester) async {
    final c = await pumpChat(tester, paused: true);
    expect(find.descendant(of: chat, matching: find.text(ko.teamPaused)), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('team-chat-resume')));
    await tester.pumpAndSettle();
    expect(c.resumes, ['t1']);
    // 멈춰 있어도 보내기는 된다 (서버가 받아 이어가기 뒤에 넣는다).
    await tester.enterText(input, '이어서');
    await pressEnter(tester);
    expect(c.sends, hasLength(1));
  });

  testWidgets('delivery_summary_counts', (tester) async {
    final c = await pumpChat(tester);
    const d = DeliveryState.delivered;
    c.teams.apply(
      TeamMessageEvent(
        msg(
          1,
          from: null,
          to: ['a', 'b', 'c', 'd', 'e'],
          deliveries: {'a': d, 'b': d, 'c': d, 'd': DeliveryState.queued, 'e': DeliveryState.held},
        ),
      ),
    );
    c.teams.apply(
      TeamMessageEvent(msg(2, to: ['a', 'b'], deliveries: {'a': DeliveryState.dropped, 'b': DeliveryState.dropped})),
    );
    await tester.pumpAndSettle();
    expect(find.text('${ko.teamDelivered(3)} · ${ko.teamQueued(1)} · ${ko.teamHeld(1)}'), findsOneWidget);
    // 0인 조각은 빼고, dropped는 "못 보냄".
    expect(find.text(ko.teamDropped(2)), findsOneWidget);
    expect(find.textContaining(ko.teamDelivered(0)), findsNothing);
  });

  testWidgets('message_text_keeps_newlines_without_markdown', (tester) async {
    final c = await pumpChat(tester);
    c.teams.apply(TeamMessageEvent(msg(1, text: '**굵게**\n둘째 줄')));
    await tester.pumpAndSettle();
    expect(find.descendant(of: chat, matching: find.text('**굵게**\n둘째 줄')), findsOneWidget);
    expect(find.descendant(of: chat, matching: find.text('b-s2 → b-s1')), findsOneWidget);
  });

  testWidgets('focus_member_selects_team_tab', (tester) async {
    final c = await pumpChat(tester, focus: 'x1', teamTab: false);
    expect(c.rightPanelTab, RightPanelTab.files);
    // 팀원에 포커스하면 [팀]을 고른 채로 보인다.
    await focusSession(tester, c, 's1');
    expect(c.rightPanelTab, RightPanelTab.team);
    expect(chat, findsOneWidget);
    // 그 세션에서 고른 다른 탭은 그대로 둔다.
    c.setRightPanelTab(RightPanelTab.files);
    await focusSession(tester, c, 's1');
    expect(c.rightPanelTab, RightPanelTab.files);
    // 팀원 아닌 세션은 고른 탭을 바꾸지 않는다.
    await focusSession(tester, c, 'x1');
    expect(c.rightPanelTab, RightPanelTab.files);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tab_only_for_team_members', (tester) async {
    final c = await pumpChat(tester, focus: 'x1', teamTab: false);
    expect(teamTab, findsNothing);
    await focusSession(tester, c, 's1');
    expect(teamTab, findsOneWidget);
    await tester.tap(teamTab);
    await tester.pumpAndSettle();
    expect(chat, findsOneWidget);
    expect(c.rightPanelTab, RightPanelTab.team);
    // 팀원이 아닌 세션: [팀] 탭이 없고 기본 탭으로 보인다.
    await focusSession(tester, c, 'x1');
    expect(teamTab, findsNothing);
    expect(chat, findsNothing);
    expect(tester.takeException(), isNull);
    // 다시 팀원에 포커스하면 [팀] 탭이 그대로 골라져 있다.
    await focusSession(tester, c, 's2');
    expect(chat, findsOneWidget);
  });

  testWidgets('visible_tab_marks_read_and_counts_nothing_while_open', (tester) async {
    final c = await pumpChat(tester, teamTab: false);
    c.teams.apply(TeamMessageEvent(msg(1)));
    expect(c.teams.unread('t1'), 1);
    await tester.tap(teamTab);
    await tester.pumpAndSettle();
    expect(c.teams.unread('t1'), 0);
    c.teams.apply(TeamMessageEvent(msg(2)));
    expect(c.teams.unread('t1'), 0);
    await tester.tap(find.byKey(const ValueKey('right-panel-tab-files')));
    await tester.pumpAndSettle();
    c.teams.apply(TeamMessageEvent(msg(3)));
    expect(c.teams.unread('t1'), 1);
  });

  testWidgets('rail_shows_unread', (tester) async {
    // 좁은 창: 패널은 접혀 있고 띠만 보인다.
    final c = await pumpChat(tester, size: const Size(900, 800));
    final badge = find.byKey(const ValueKey('rail-team-unread'));
    expect(find.byKey(const ValueKey('right-panel-rail')), findsOneWidget);
    expect(badge, findsNothing);
    c.teams.apply(TeamMessageEvent(msg(1)));
    c.teams.apply(TeamMessageEvent(msg(2)));
    await tester.pump();
    expect(find.descendant(of: badge, matching: find.text('2')), findsOneWidget);
  });

  testWidgets('ime_composing_enter_is_not_sent', (tester) async {
    final c = await pumpChat(tester);
    await tester.enterText(input, '안녕');
    final ctl = tester.widget<TextField>(input).controller!;
    ctl.value = const TextEditingValue(
      text: '안녕',
      selection: TextSelection.collapsed(offset: 2),
      composing: TextRange(start: 1, end: 2),
    );
    await pressEnter(tester);
    expect(c.sends, isEmpty);
  });

  testWidgets('over_limit_disables_send', (tester) async {
    final c = await pumpChat(tester);
    // '가'는 UTF-8 3바이트: 2731자 = 8193바이트.
    await tester.enterText(input, '가' * 2731);
    await tester.pump();
    expect(find.text(ko.teamTooLong(8193)), findsOneWidget);
    expect(tester.widget<PwIconButton>(sendButton).onPressed, isNull);
    await pressEnter(tester);
    expect(c.sends, isEmpty);
    // 한도 안이면 한도 글자가 없다.
    await tester.enterText(input, '가' * 2730);
    await tester.pump();
    expect(find.textContaining('8192'), findsNothing);
  });

  testWidgets('send_failure_shows_one_line', (tester) async {
    final c = await pumpChat(tester);
    c.sendError = const ApiException(400, 'invalid_text');
    await tester.enterText(input, '보내기');
    await pressEnter(tester);
    expect(find.text(ko.teamSendInvalid), findsOneWidget);
    // 실패하면 글은 남는다.
    expect(tester.widget<TextField>(input).controller!.text, '보내기');
  });

  testWidgets('draft_does_not_carry_to_another_team', (tester) async {
    final c = await pumpChat(tester);
    await tester.enterText(input, '결제 팀에게만');
    await focusSession(tester, c, 'y1');
    expect(chat, findsOneWidget);
    expect(tester.widget<TextField>(input).controller!.text, '');
  });

  testWidgets('text_edited_while_sending_is_kept', (tester) async {
    final c = await pumpChat(tester);
    final gate = Completer<void>();
    c.gate = gate.future;
    await tester.enterText(input, '첫 메시지');
    await pressEnter(tester);
    await tester.enterText(input, '다음 글');
    gate.complete();
    await tester.pumpAndSettle();
    expect(c.sends.single.$3, '첫 메시지');
    expect(tester.widget<TextField>(input).controller!.text, '다음 글');
  });
}
