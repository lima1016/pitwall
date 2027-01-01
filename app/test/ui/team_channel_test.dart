// 가운데 팀 채널 (DESIGN.md 4.9): 사이드바 팀 줄로 열기, 팀원 터미널 잠깐 열기와 [← 채널], 받는 사람(@멘션),
// 멈춤·이어가기, 전달 요약, `team.paused` 알림.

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
import 'package:pitwall_app/state/team_state.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/common.dart' show PwButton;
import 'package:pitwall_app/ui/dialog_kit.dart' show InlineError;
import 'package:pitwall_app/ui/focus_screen.dart' show FocusScreen;
import 'package:pitwall_app/ui/team_channel.dart';
import 'package:pitwall_app/ui/team_ask_card.dart';
import 'package:pitwall_app/ui/team_face.dart';
import 'package:pitwall_app/ui/team_message_row.dart' show TeamMemberEvent, TeamMemberLine;
import 'package:pitwall_app/ui/team_plan_card.dart';

import '../widget_test.dart' show FakeController;

class ChatController extends FakeController {
  @override
  TeamState get teams => _chatTeams;
  late final _chatTeams = TeamState(board: board, fetchMessages: (_) async => []);
  final queued = <QueueEntry>[];
  @override
  Future<List<QueueEntry>> teamQueue(String id) async => queued.toList();
  @override
  Future<void> cancelTeam(String id, QueueEntry item) async {
    queued.remove(item);
  }

  final duties = <String>[];
  @override
  Future<void> setDuty(String id, Session s, String duty) async {
    duties.add(duty);
  }

  final sends = <(String, List<String>?, String)>[];
  final teamResumes = <String>[];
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
  Future<void> resumeTeam(String teamId) async => teamResumes.add(teamId);

  final faces = <(String, String, int)>[];

  @override
  Future<void> setMemberFace(String teamId, Session s, int face) async => faces.add((teamId, s.key, face));

  final planStarts = <(String, ClaudePermission?)>[];
  final planCancels = <String>[];
  Object? planError;

  @override
  Future<void> startTeamPlan(String teamId, {ClaudePermission? permission}) async {
    if (planError case final e?) throw e;
    planStarts.add((teamId, permission));
  }

  @override
  Future<void> cancelTeamPlan(String teamId) async => planCancels.add(teamId);

  final askAnswers = <(String, int, String)>[];
  Object? askError;

  @override
  Future<void> answerTeamAsk(String teamId, int messageId, String text) async {
    if (askError case final e?) throw e;
    askAnswers.add((teamId, messageId, text));
  }
}

Session member(String id, {String? team = 't1', Status status = Status.idle}) => Session(
  id: id,
  projectId: 'p1',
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
);

const projects = [ProjectSummary(id: 'p1', name: 'app', path: r'C:\git\app', sessionCount: 0, waitingCount: 0)];

final sessions = [member('s1'), member('s2'), member('s3'), member('x1', team: null), member('y1', team: 't2')];

TeamMessage msg(
  int id, {
  String? from = 's2',
  List<String> to = const ['s1'],
  String text = '환불은 7일 안',
  TeamMessageKind kind = TeamMessageKind.message,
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
  kind: kind,
);

Future<ChatController> pumpChat(
  WidgetTester tester, {
  Size size = const Size(1400, 900),
  bool paused = false,
  List<Session>? initial,
  String? focus,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final c = ChatController();
  addTearDown(c.dispose);
  c.board.replace(projects, initial ?? sessions);
  c.teams.apply(TeamUpserted(Team(id: 't1', projectId: 'p1', name: '결제 개편', paused: paused)));
  c.teams.apply(const TeamUpserted(Team(id: 't2', projectId: 'p1', name: '온보딩')));
  c.debugSet(status: ConnectionStatus.open);
  final themes = ThemeController(SettingsStore(null));
  await themes.setChoice(ThemeChoice.dark);
  await tester.pumpWidget(PitwallApp(controller: c, theme: themes));
  c.openTeamChannel('t1');
  if (focus != null) c.openSession(c.board.byKey(focus)!);
  await tester.pumpAndSettle();
  return c;
}

Session waiting(String id, Status status, PendingRequest? pending, {String? activity}) => Session(
  id: id,
  projectId: 'p1',
  workspace: 'C:\\git\\app-$id',
  branch: 'b-$id',
  origin: OwnedOrigin(id),
  status: status,
  currentActivity: activity,
  lastPrompt: null,
  pending: pending,
  startedAt: null,
  updatedAt: null,
  team: 't1',
);

final teamTab = find.byKey(const ValueKey('right-panel-tab-team'));
final backChip = find.byKey(const ValueKey('channel-back-chip'));
final chat = find.byKey(const ValueKey('team-chat'));
final input = find.byKey(const ValueKey('team-chat-input'));
final sendButton = find.byKey(const ValueKey('team-chat-send'));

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
  testWidgets('채널 전용 전송과 고정 수신자', (tester) async {
    final c = await pumpChat(tester);
    final target = find.byKey(const ValueKey('team-target'));
    await tester.tap(target);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('target-selected-auto')), findsOneWidget);
    await tester.tap(find.text(ko.routeNote).last);
    await tester.pumpAndSettle();
    await tester.enterText(input, '회의 메모');
    await pressEnter(tester);
    expect(c.sends.last.$2, isEmpty);
    await tester.tap(target);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('target-selected-note')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('target-option-s1')));
    await tester.pumpAndSettle();
    await tester.enterText(input, '검토해줘');
    c.openTeamChannel('t2');
    await tester.pumpAndSettle();
    c.openTeamChannel('t1');
    await tester.pumpAndSettle();
    await tester.tap(input);
    await pressEnter(tester);
    expect(c.sends.last.$2, ['s1']);
  });
  testWidgets('같은 파일을 동시에 수정할 때만 경고', (tester) async {
    final c = await pumpChat(tester);
    c.debugApplyLive(SessionUpserted(waiting('s1', Status.working, null, activity: 'Edit: C:/git/app/a.dart')));
    c.debugApplyLive(SessionUpserted(waiting('s2', Status.working, null, activity: 'Write: c:/git/app/A.dart')));
    await tester.pumpAndSettle();
    expect(find.textContaining(ko.teamConflict), findsOneWidget);
    c.debugApplyLive(SessionUpserted(waiting('s2', Status.working, null, activity: 'Read: c:/git/app/A.dart')));
    await tester.pumpAndSettle();
    expect(find.textContaining(ko.teamConflict), findsNothing);
  });
  testWidgets('대기 취소는 선택한 수신자만 적용한다', (tester) async {
    final c = await pumpChat(tester);
    for (final s in ['s1', 's2']) {
      c.queued.add((id: 1, session: s, text: '지시', held: false));
    }
    await tester.tap(find.byKey(const ValueKey('team-queue')));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.cancel_outlined).first);
    await tester.pumpAndSettle();
    expect(c.queued.single.session, 's2');
    expect(find.text('지시'), findsOneWidget);
  });
  testWidgets('팀원 역할을 바꾼다', (tester) async {
    final c = await pumpChat(tester);
    await tester.tap(find.byTooltip(ko.teamRoleEdit).first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '회귀 테스트');
    await tester.tap(find.text(ko.tabRenameSave));
    await tester.pumpAndSettle();
    expect(c.duties, ['회귀 테스트']);
  });
  testWidgets('미확인 멘션 차단', (tester) async {
    final c = await pumpChat(tester);
    for (final line in ['@b-s1은 확인', '@b-s1 @오타 확인']) {
      await tester.enterText(input, line);
      await pressEnter(tester);
      expect(c.sends, isEmpty);
    }
  });
  testWidgets('팀원별 비율 대신 실제 전달 대기 건수만 보인다', (tester) async {
    final c = await pumpChat(tester, size: const Size(1700, 950));
    final roster = find.byKey(const ValueKey('team-roster'));
    expect(find.descendant(of: roster, matching: find.text('0 / 0')), findsNothing);
    c.teams.apply(TeamMessageEvent(msg(1, deliveries: const {'s1': DeliveryState.queued})));
    await tester.pumpAndSettle();
    expect(find.descendant(of: roster, matching: find.text(ko.teamWaitingCount(1))), findsOneWidget);
    c.teams.apply(TeamMessageEvent(msg(1, deliveries: const {'s1': DeliveryState.delivered})));
    await tester.pumpAndSettle();
    expect(find.descendant(of: roster, matching: find.text(ko.teamWaitingCount(1))), findsNothing);
  });

  testWidgets('팀 상태와 검색', (tester) async {
    final c = await pumpChat(tester, size: const Size(1700, 950));
    expect(find.byKey(const ValueKey('team-roster')), findsOneWidget);
    c.teams.apply(TeamMessageEvent(msg(1, text: '검색할 내용')));
    c.teams.apply(TeamMessageEvent(msg(2, text: '숨길 내용')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('team-search')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('team-query')), '검색할');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('team-msg-2')), findsNothing);
    expect(find.byKey(const ValueKey('team-msg-1')), findsOneWidget);
  });

  testWidgets('paused_event_notifies_once_without_text', (tester) async {
    final c = await pumpChat(tester, focus: 'x1');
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

  testWidgets('send_uses_mentions', (tester) async {
    final c = await pumpChat(tester);
    expect(chat, findsOneWidget);
    await tester.enterText(input, '@b-s2 hi');
    await pressEnter(tester);
    expect(c.sends.last.$2, ['s2']);
    expect((c.sends.last.$1, c.sends.last.$3), ('t1', '@b-s2 hi'));
    expect(tester.widget<TextField>(input).controller!.text, '');
    await tester.enterText(input, '멘션 없는 지시');
    await pressEnter(tester);
    expect(c.sends.last.$2, isNull, reason: '멘션이 없으면 모두에게');
    expect(c.sends.last.$3, '멘션 없는 지시');
    await tester.enterText(input, '@all 다들 결제 쪽부터');
    await pressEnter(tester);
    expect(c.sends.last.$2, isNull);
    expect(c.sends.last.$3, '@all 다들 결제 쪽부터');
  });

  testWidgets('shift_enter_does_not_send', (tester) async {
    final c = await pumpChat(tester);
    await tester.enterText(input, '첫 줄');
    await pressEnter(tester, shift: true);
    expect(c.sends, isEmpty);
  });

  testWidgets('paused_row_resume_calls_api', (tester) async {
    final c = await pumpChat(tester, paused: true);
    expect(find.descendant(of: chat, matching: find.text(ko.teamPaused)), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('team-chat-resume')));
    await tester.pumpAndSettle();
    expect(c.teamResumes, ['t1']);
    // 멈춰 있어도 보내기는 된다 (서버가 받아 이어가기 뒤에 넣는다).
    await tester.enterText(input, '이어서');
    await pressEnter(tester);
    expect(c.sends, hasLength(1));
  });

  testWidgets('reply_collapses_past_six_lines', (tester) async {
    final c = await pumpChat(tester);
    c.teams.apply(
      TeamMessageEvent(
        msg(1, to: const [], kind: TeamMessageKind.reply, text: List.generate(8, (i) => 'line$i').join('\n')),
      ),
    );
    await tester.pumpAndSettle();
    SelectableText body() => tester.widget<SelectableText>(
      find.descendant(of: find.byKey(const ValueKey('team-msg-1')), matching: find.byType(SelectableText)),
    );
    expect(body().maxLines, 6);
    await tester.tap(find.byKey(const ValueKey('team-expand-1')));
    await tester.pumpAndSettle();
    expect(body().maxLines, isNull);
    expect(find.text(ko.teamCollapse), findsOneWidget);
  });

  testWidgets('expanded_reply_stays_open_when_new_message_arrives', (tester) async {
    final c = await pumpChat(tester);
    c.teams.apply(
      TeamMessageEvent(
        msg(1, to: const [], kind: TeamMessageKind.reply, text: List.generate(8, (i) => 'line$i').join('\n')),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('team-expand-1')));
    await tester.pumpAndSettle();
    c.teams.apply(TeamMessageEvent(msg(2, from: null, to: const [], text: '고마워')));
    await tester.pumpAndSettle();
    expect(find.text(ko.teamCollapse), findsOneWidget);
  });

  testWidgets('consecutive_messages_share_one_name', (tester) async {
    final c = await pumpChat(tester);
    c.teams.apply(TeamMessageEvent(msg(1, from: null, to: const [], text: '하나')));
    c.teams.apply(TeamMessageEvent(msg(2, from: null, to: const [], text: '둘')));
    await tester.pumpAndSettle();
    expect(find.descendant(of: chat, matching: find.text(ko.teamMe)), findsOneWidget);
    c.teams.apply(TeamMessageEvent(msg(3, to: const [], kind: TeamMessageKind.reply, text: '네')));
    c.teams.apply(TeamMessageEvent(msg(4, from: null, to: const [], text: '셋')));
    await tester.pumpAndSettle();
    expect(find.descendant(of: chat, matching: find.text(ko.teamMe)), findsNWidgets(2));
  });

  testWidgets('join_is_one_centered_line_and_next_reply_keeps_its_name', (tester) async {
    final c = await pumpChat(tester, focus: 'x1');
    c.teams.apply(TeamMessageEvent(msg(1, to: const [], kind: TeamMessageKind.join, text: '')));
    expect(c.teams.unread('t1'), 0, reason: '내가 넣은 팀원이다');
    c.openTeamChannel('t1');
    c.teams.apply(TeamMessageEvent(msg(2, to: const [], kind: TeamMessageKind.reply, text: '네')));
    await tester.pumpAndSettle();
    expect(find.text(ko.teamJoined('b-s2')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('team-msg-2')), matching: find.text('b-s2')), findsOneWidget);
  });

  testWidgets('leave_is_one_line_with_struck_name', (tester) async {
    final c = await pumpChat(tester, focus: 'x1');
    c.teams.apply(TeamMessageEvent(msg(1, to: const [], kind: TeamMessageKind.leave, text: 'removed')));
    expect(c.teams.unread('t1'), 0, reason: '나감 줄은 안 읽음으로 세지 않는다');
    c.openTeamChannel('t1');
    c.teams.apply(TeamMessageEvent(msg(2, from: 's3', to: const [], kind: TeamMessageKind.leave, text: 'ended')));
    await tester.pumpAndSettle();
    expect(find.text(ko.teamLeft('b-s2')), findsOneWidget);
    expect(find.text(ko.teamMemberEnded('b-s3')), findsOneWidget);
    final line = tester.widget<Text>(find.text(ko.teamLeft('b-s2')));
    expect(line.style?.decoration, TextDecoration.lineThrough);
  });

  testWidgets('long_message_uses_the_full_chat_width', (tester) async {
    final c = await pumpChat(tester, size: const Size(2400, 1000));
    c.teams.apply(TeamMessageEvent(msg(1, to: const [], kind: TeamMessageKind.reply, text: '긴 글 ' * 300)));
    await tester.pumpAndSettle();
    final body = find.descendant(of: find.byKey(const ValueKey('team-msg-1')), matching: find.textContaining('긴 글'));
    expect(tester.getSize(body.first).width, greaterThan(1000));
  });

  testWidgets('left_member_keeps_their_face', (tester) async {
    final c = await pumpChat(tester);
    c.teams.apply(
      const TeamUpserted(Team(id: 't1', projectId: 'p1', name: '결제 개편', profiles: {'s2': TeamProfile(face: 9)})),
    );
    // 빠졌다: 서버 팀에서 프로필이 없어지고 보드에서도 세션이 지워졌다.
    c.teams.apply(const TeamUpserted(Team(id: 't1', projectId: 'p1', name: '결제 개편')));
    c.board.replace(projects, [member('s1'), member('s3')]);
    c.teams.apply(TeamMessageEvent(msg(1, to: const [], kind: TeamMessageKind.leave, text: 'removed')));
    await tester.pumpAndSettle();
    final face = tester.widget<TeamFace>(
      find.descendant(of: find.byKey(const ValueKey('team-msg-1')), matching: find.byType(TeamFace)),
    );
    expect(face.face, 9);
  });

  testWidgets('tapping_a_face_changes_it', (tester) async {
    final c = await pumpChat(tester);
    c.teams.apply(
      const TeamUpserted(Team(id: 't1', projectId: 'p1', name: '결제 개편', profiles: {'s2': TeamProfile(face: 4)})),
    );
    c.teams.apply(TeamMessageEvent(msg(1, to: const [], kind: TeamMessageKind.reply, text: '네')));
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey('team-msg-1'));
    expect(tester.widget<TeamFace>(find.descendant(of: row, matching: find.byType(TeamFace))).face, 4);
    await tester.tap(find.descendant(of: row, matching: find.byKey(const ValueKey('team-avatar'))));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('team-face-11')));
    await tester.pumpAndSettle();
    expect(c.faces, [('t1', 's2', 11)]);
  });

  testWidgets('narrow_channel_does_not_overflow', (tester) async {
    final c = await pumpChat(tester, size: const Size(760, 600));
    c.debugApplyLive(
      SessionUpserted(
        waiting(
          's2',
          Status.needsPermission,
          const PermissionPending(requestId: 'r1', toolName: 'Bash', summary: 'cargo test'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  test('activity_text_is_plain', () {
    expect(teamActivityText('Read: /a/b.rs'), ko.teamReading('b.rs'));
    expect(teamActivityText('Bash: rm -rf a/b'), ko.teamRunning);
    expect(teamActivityText('Edit'), ko.teamWorkingNow);
    expect(teamActivityText(null), ko.teamWorkingNow);
  });

  testWidgets('short_reply_has_no_expand', (tester) async {
    final c = await pumpChat(tester);
    c.teams.apply(TeamMessageEvent(msg(1, to: const [], kind: TeamMessageKind.reply, text: 'a\nb')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('team-expand-1')), findsNothing);
  });

  testWidgets('member_to_member_shows_recipients', (tester) async {
    final c = await pumpChat(tester);
    c.teams.apply(TeamMessageEvent(msg(1, from: 's1', to: const ['s2'], text: '봐줘')));
    await tester.pumpAndSettle();
    expect(find.textContaining('@b-s2', findRichText: true), findsOneWidget);
  });

  testWidgets('receipts_group_members_by_state', (tester) async {
    final c = await pumpChat(tester);
    c.teams.apply(
      TeamMessageEvent(
        msg(
          1,
          from: null,
          to: const ['s2', 's3'],
          deliveries: {'s2': DeliveryState.delivered, 's3': DeliveryState.queued},
        ),
      ),
    );
    await tester.pumpAndSettle();
    final got = find.byKey(const ValueKey('team-receipt-1-delivered'));
    expect(find.descendant(of: got, matching: find.text('제출 완료')), findsOneWidget);
    expect(find.descendant(of: got, matching: find.byType(TeamFace)), findsOneWidget);
    expect(find.byTooltip('b-s2'), findsOneWidget);
    expect(
      find.descendant(of: find.byKey(const ValueKey('team-receipt-1-queued')), matching: find.text('대기')),
      findsOneWidget,
    );
  });

  testWidgets('empty_to_user_message_has_no_receipts', (tester) async {
    final c = await pumpChat(tester);
    c.teams.apply(TeamMessageEvent(msg(1, from: null, to: const [], text: '메모')));
    await tester.pumpAndSettle();
    expect(find.text('제출 완료'), findsNothing);
  });

  testWidgets('mention_text_is_highlighted', (tester) async {
    final c = await pumpChat(tester);
    c.teams.apply(TeamMessageEvent(msg(1, from: null, to: const ['s2'], text: '@b-s2 봐줘')));
    await tester.pumpAndSettle();
    final accent = tester.element(chat).pal.accent;
    final st = tester.widget<SelectableText>(
      find.descendant(of: find.byKey(const ValueKey('team-msg-1')), matching: find.byType(SelectableText)),
    );
    final colors = [
      for (final s in st.textSpan!.children!.whereType<TextSpan>())
        if (s.text == '@b-s2') s.style?.color,
    ];
    expect(colors, [accent]);
  });

  testWidgets('head_dot_peeks_member', (tester) async {
    final c = await pumpChat(tester);
    expect(find.byKey(const ValueKey('team-channel-head')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('team-dot-s1')));
    await tester.pumpAndSettle();
    expect(c.focused?.key, 's1');
    expect(backChip, findsOneWidget);
  });

  testWidgets('message_text_keeps_newlines_without_markdown', (tester) async {
    final c = await pumpChat(tester);
    c.teams.apply(TeamMessageEvent(msg(1, from: null, to: const [], text: '**굵게**\n둘째 줄')));
    await tester.pumpAndSettle();
    expect(find.descendant(of: chat, matching: find.text('**굵게**\n둘째 줄')), findsOneWidget);
    expect(find.descendant(of: chat, matching: find.text(ko.teamMe)), findsOneWidget);
  });

  testWidgets('visible_channel_marks_read_and_counts_nothing_while_open', (tester) async {
    final c = await pumpChat(tester, focus: 'x1');
    c.teams.apply(TeamMessageEvent(msg(1)));
    expect(c.teams.unread('t1'), 1);
    c.openTeamChannel('t1');
    await tester.pumpAndSettle();
    expect(c.teams.unread('t1'), 0);
    c.teams.apply(TeamMessageEvent(msg(2)));
    expect(c.teams.unread('t1'), 0);
    c.openSession(c.board.byKey('x1')!);
    await tester.pumpAndSettle();
    c.teams.apply(TeamMessageEvent(msg(3)));
    expect(c.teams.unread('t1'), 1);
  });

  testWidgets('team_head_opens_channel_in_center', (tester) async {
    final c = await pumpChat(tester, focus: 'x1');
    expect(chat, findsNothing);
    final head = find.byKey(const ValueKey('team-head-t1'));
    if (head.evaluate().isEmpty) {
      await tester.tap(find.byKey(const ValueKey('tree-chevron-p1')));
      await tester.pumpAndSettle();
    }
    await tester.tap(head);
    await tester.pumpAndSettle();
    expect(chat, findsOneWidget);
    expect(c.focused, isNull);
    expect(c.teamChannel, 't1');
    // 터미널 탭 줄도 오른쪽 패널도 없다.
    expect(find.byKey(const ValueKey('right-panel')), findsNothing);
    expect(find.byKey(const ValueKey('right-panel-rail')), findsNothing);
    // 화살표는 팀원 줄만 접는다(채널은 그대로).
    c.openSession(c.board.byKey('x1')!);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('tree-session-s1')), findsOneWidget);
    await tester.tap(find.descendant(of: head, matching: find.byIcon(Icons.chevron_right_rounded)));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('tree-session-s1')), findsNothing);
    expect(c.teamChannel, isNull);
    expect(c.focused?.key, 'x1');
  });

  testWidgets('member_row_peeks_terminal_with_back_chip', (tester) async {
    final c = await pumpChat(tester);
    c.peekMember(c.board.byKey('s1')!);
    await tester.pumpAndSettle();
    expect(find.byType(FocusScreen), findsOneWidget);
    expect(chat, findsNothing);
    expect(c.channelBack, 't1');
    expect(backChip, findsOneWidget);
    expect(find.descendant(of: backChip, matching: find.text(ko.teamBackToChannel)), findsOneWidget);
    await tester.tap(backChip);
    await tester.pumpAndSettle();
    expect(c.teamChannel, 't1');
    expect(c.focused, isNull);
    expect(chat, findsOneWidget);
    // 잠깐 연 탭은 배치에서 빠진다.
    expect(c.split?.paneOf('s1'), isNull);
    expect(c.tagHasTab('s1'), isFalse);
    expect(c.channelBack, isNull);
  });

  testWidgets('peeking_several_members_leaves_no_tabs', (tester) async {
    final c = await pumpChat(tester);
    // 프로젝트를 처음 열면 모든 세션에 탭이 생긴다. 새 팀원처럼 탭이 없는 상태에서 시작한다.
    c.openSession(c.board.byKey('x1')!);
    c.leaveTab('s1');
    c.leaveTab('s2');
    c.openTeamChannel('t1');
    expect((c.tagHasTab('s1'), c.tagHasTab('s2')), (false, false));
    for (final id in ['s1', 's2', 's1']) {
      c.peekMember(c.board.byKey(id)!);
      await tester.pumpAndSettle();
    }
    await tester.tap(backChip);
    await tester.pumpAndSettle();
    expect((c.tagHasTab('s1'), c.tagHasTab('s2')), (false, false));
  });

  testWidgets('draft_survives_peeking_a_member', (tester) async {
    final c = await pumpChat(tester);
    await tester.enterText(input, '쓰다 만 글');
    c.peekMember(c.board.byKey('s1')!);
    await tester.pumpAndSettle();
    await tester.tap(backChip);
    await tester.pumpAndSettle();
    expect(find.text('쓰다 만 글'), findsOneWidget);
    // 보낸 글은 남지 않는다.
    await tester.tap(sendButton);
    await tester.pumpAndSettle();
    expect(c.teams.draft('t1'), '');
  });

  testWidgets('member_can_be_added_from_the_channel_head', (tester) async {
    await pumpChat(tester);
    expect(find.byKey(const ValueKey('team-chat-add')), findsNothing, reason: '팀원이 있다');
    await tester.tap(find.byKey(const ValueKey('team-head-add')));
    await tester.pumpAndSettle();
    expect(find.text('${ko.teamMemberTitle} · 결제 개편'), findsOneWidget);
  });

  testWidgets('member_row_tap_peeks', (tester) async {
    final c = await pumpChat(tester);
    final row = find.byKey(const ValueKey('tree-session-s1'));
    if (row.evaluate().isEmpty) {
      await tester.tap(find.byKey(const ValueKey('tree-chevron-p1')));
      await tester.pumpAndSettle();
    }
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(c.focused?.key, 's1');
    expect(backChip, findsOneWidget);
  });

  testWidgets('opening_non_member_hides_back_chip', (tester) async {
    final c = await pumpChat(tester);
    c.peekMember(c.board.byKey('s1')!);
    await tester.pumpAndSettle();
    expect(backChip, findsOneWidget);
    c.openSession(c.board.byKey('x1')!);
    await tester.pumpAndSettle();
    expect(backChip, findsNothing);
    expect(c.channelBack, isNull);
  });

  testWidgets('left_member_hides_channel_back_chip', (tester) async {
    final c = await pumpChat(tester);
    c.peekMember(c.board.byKey('s1')!);
    await tester.pumpAndSettle();
    expect(backChip, findsOneWidget);
    c.debugApplyLive(SessionUpserted(member('s1', team: null)));
    await tester.pumpAndSettle();
    expect(backChip, findsNothing);
    expect(c.channelBack, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('removed_team_falls_back_to_board', (tester) async {
    final c = await pumpChat(tester);
    expect(chat, findsOneWidget);
    c.teams.apply(const TeamRemoved('t1'));
    await tester.pumpAndSettle();
    expect(chat, findsNothing);
    expect(c.teamChannel, isNull);
    expect(find.byKey(const ValueKey('board-head')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('removed_team_hides_back_chip', (tester) async {
    final c = await pumpChat(tester);
    c.peekMember(c.board.byKey('s1')!);
    await tester.pumpAndSettle();
    c.teams.apply(const TeamRemoved('t1'));
    await tester.pumpAndSettle();
    expect(backChip, findsNothing);
    expect(c.focused?.key, 's1');
  });

  testWidgets('focus_member_keeps_right_panel_tab', (tester) async {
    final c = await pumpChat(tester, focus: 'x1');
    c.setRightPanelTab(RightPanelTab.history);
    await focusSession(tester, c, 's1');
    expect(c.rightPanelTab, RightPanelTab.history);
    expect(teamTab, findsNothing);
    expect(chat, findsNothing);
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
    expect(tester.widget<PwButton>(sendButton).onPressed, isNull);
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
    c.openTeamChannel('t2');
    await tester.pumpAndSettle();
    expect(chat, findsOneWidget);
    expect(tester.widget<TextField>(input).controller!.text, '');
  });

  const permPending = PermissionPending(requestId: 'r1', toolName: 'Bash', summary: 'cargo test');

  testWidgets('permission_card_answers_only_on_click', (tester) async {
    final c = await pumpChat(tester);
    c.debugApplyLive(SessionUpserted(waiting('s2', Status.needsPermission, permPending)));
    await tester.pumpAndSettle();
    final card = find.byKey(const ValueKey('team-perm-s2'));
    final popup = find.byKey(const ValueKey('approval-popup'));
    expect(card, findsOneWidget);
    expect(find.descendant(of: card, matching: find.textContaining('Bash')), findsOneWidget);
    expect(c.answers, isEmpty);
    expect(find.descendant(of: card, matching: find.textContaining(ko.permAllow)), findsNothing, reason: '답은 팝업 한 곳');
    await tester.tap(find.descendant(of: popup, matching: find.textContaining(ko.permAllow)));
    await tester.pumpAndSettle();
    expect(c.answers, [('s2', Decision.allow, null)]);
  });

  testWidgets('long_permission_summary_can_be_expanded_and_actions_keyed_by_request', (tester) async {
    final c = await pumpChat(tester);
    final long = List.generate(10, (i) => 'line$i').join('\n');
    c.debugApplyLive(
      SessionUpserted(
        waiting('s2', Status.needsPermission, PermissionPending(requestId: 'r9', toolName: 'Bash', summary: long)),
      ),
    );
    await tester.pumpAndSettle();
    final card = find.byKey(const ValueKey('approval-popup'));
    expect(find.descendant(of: card, matching: find.byKey(const ValueKey('code-toggle'))), findsOneWidget);
    expect(find.descendant(of: card, matching: find.byKey(const ValueKey('r9'))), findsWidgets);
    await tester.tap(find.descendant(of: card, matching: find.byKey(const ValueKey('code-toggle'))));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('code-full')), findsOneWidget);
    expect(c.answers, isEmpty);
  });

  testWidgets('permission_without_request_offers_terminal', (tester) async {
    final c = await pumpChat(tester);
    c.debugApplyLive(
      SessionUpserted(
        waiting(
          's2',
          Status.needsPermission,
          const PermissionPending(requestId: null, toolName: 'Bash', summary: 'ls'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final card = find.byKey(const ValueKey('team-perm-s2'));
    expect(find.descendant(of: card, matching: find.text(ko.permAllow)), findsNothing);
    await tester.tap(find.descendant(of: card, matching: find.text(ko.teamAnswerInTerminal)));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('team-terminal-s2')), findsOneWidget);
    expect(c.answers, isEmpty);
  });

  testWidgets('question_row_opens_terminal', (tester) async {
    final c = await pumpChat(tester);
    c.debugApplyLive(SessionUpserted(waiting('s2', Status.needsInput, const InputPending('어느 쪽?'))));
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey('team-ask-s2'));
    expect(row, findsOneWidget);
    expect(find.descendant(of: row, matching: find.textContaining(ko.teamAsking)), findsOneWidget);
    await tester.tap(find.descendant(of: row, matching: find.text(ko.teamAnswerInTerminal)));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('team-terminal-s2')), findsOneWidget);
  });

  testWidgets('working_member_shows_what_it_is_doing', (tester) async {
    final c = await pumpChat(tester);
    c.debugApplyLive(
      SessionUpserted(waiting('s1', Status.working, null, activity: r'Edit: C:\git\app\pay_button.dart')),
    );
    c.teams.apply(TeamMessageEvent(msg(1, from: null, to: const ['s1'], deliveries: {'s1': DeliveryState.delivered})));
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey('team-working-s1'));
    expect(row, findsOneWidget);
    expect(tester.widget<Text>(row).data, ko.teamEditing('pay_button.dart'));
    // 하는 일만 바뀐 소식에도 따라간다.
    c.debugApplyLive(SessionUpserted(waiting('s1', Status.working, null, activity: r'Read: C:\git\app\cart.dart')));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(row).data, ko.teamReading('cart.dart'));
    c.teams.apply(TeamMessageEvent(msg(2, from: 's1', to: const [], kind: TeamMessageKind.reply)));
    await tester.pumpAndSettle();
    expect(row, findsNothing);
  });

  testWidgets('no_live_rows_when_all_idle', (tester) async {
    await pumpChat(tester);
    expect(find.byKey(const ValueKey('team-perm-s2')), findsNothing);
    expect(find.byKey(const ValueKey('team-ask-s2')), findsNothing);
    expect(find.byKey(const ValueKey('team-live-s1')), findsNothing);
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

  final mentionList = find.byKey(const ValueKey('team-mention-list'));
  Finder mentionItem(String id) => find.byKey(ValueKey('team-mention-$id'));
  String inputText(WidgetTester tester) => tester.widget<TextField>(input).controller!.text;

  testWidgets('at_opens_list_and_tab_inserts_name', (tester) async {
    final c = await pumpChat(tester);
    await tester.enterText(input, '좋아 @');
    await tester.pump();
    expect(mentionList, findsOneWidget);
    for (final id in ['s1', 's2', 's3']) {
      expect(mentionItem(id), findsOneWidget);
    }
    expect(mentionItem('all'), findsNothing, reason: '모두에게는 멘션 없이 보낸다');
    await tester.enterText(input, '좋아 @b-s2');
    await tester.pump();
    expect(mentionItem('s2'), findsOneWidget);
    expect(mentionItem('s1'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(inputText(tester), '좋아 @b-s2 ');
    expect(mentionList, findsNothing);
    expect(c.sends, isEmpty);
  });

  testWidgets('arrow_down_then_enter_picks_second', (tester) async {
    final c = await pumpChat(tester);
    await tester.enterText(input, '@');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(inputText(tester), '@b-s2 ');
    expect(c.sends, isEmpty);
  });

  testWidgets('list_sits_right_above_input', (tester) async {
    for (final size in const [Size(1400, 900), Size(820, 500)]) {
      await pumpChat(tester, size: size);
      await tester.enterText(input, '@');
      await tester.pumpAndSettle();
      final list = tester.getRect(mentionList), field = tester.getRect(input);
      expect(field.top - list.bottom, inInclusiveRange(0, 8), reason: '$size');
      expect(list.left, moreOrLessEquals(field.left, epsilon: 1));
      expect(list.width, moreOrLessEquals(field.width, epsilon: 1));
      expect(list.top, greaterThanOrEqualTo(0));
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('escape_closes_list_keeps_text', (tester) async {
    await pumpChat(tester);
    await tester.enterText(input, '@b');
    await tester.pump();
    expect(mentionList, findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(mentionList, findsNothing);
    expect(inputText(tester), '@b');
    await tester.enterText(input, '@b-');
    await tester.pump();
    expect(mentionList, findsNothing, reason: '같은 단어를 이어 쳐도 다시 열지 않는다');
    await tester.enterText(input, '@b- @');
    await tester.pump();
    expect(mentionList, findsOneWidget);
  });

  testWidgets('list_closes_when_input_loses_focus', (tester) async {
    await pumpChat(tester);
    await tester.enterText(input, '@');
    await tester.pump();
    expect(mentionList, findsOneWidget);
    FocusManager.instance.primaryFocus!.unfocus();
    await tester.pumpAndSettle();
    expect(mentionList, findsNothing);
  });

  testWidgets('click_item_inserts_name', (tester) async {
    await pumpChat(tester);
    await tester.enterText(input, '@');
    await tester.pump();
    await tester.tap(mentionItem('s3'));
    await tester.pumpAndSettle();
    expect(inputText(tester), '@b-s3 ');
    expect(mentionList, findsNothing);
  });

  testWidgets('enter_sends_when_list_closed', (tester) async {
    final c = await pumpChat(tester);
    await tester.enterText(input, '@b-s2 봐줘');
    await tester.pump();
    expect(mentionList, findsNothing);
    await pressEnter(tester);
    expect(c.sends.last.$2, ['s2']);
    expect(c.sends.last.$3, '@b-s2 봐줘');
  });

  testWidgets('ime_composing_enter_with_list_open_is_ignored', (tester) async {
    final c = await pumpChat(tester);
    await tester.enterText(input, '@b');
    final ctl = tester.widget<TextField>(input).controller!;
    ctl.value = const TextEditingValue(
      text: '@b',
      selection: TextSelection.collapsed(offset: 2),
      composing: TextRange(start: 1, end: 2),
    );
    await tester.pump();
    expect(mentionList, findsOneWidget);
    await pressEnter(tester);
    expect(inputText(tester), '@b');
    expect(c.sends, isEmpty);
  });

  testWidgets('첫 훅을 받기 전에는 전달 대기와 터미널 이동을 안내한다', (tester) async {
    await pumpChat(tester, initial: [member('s1', status: Status.starting)]);
    expect(find.byKey(const ValueKey('team-starting-s1')), findsOneWidget);
  });

  testWidgets('list_does_not_resize_terminal_or_feed', (tester) async {
    await pumpChat(tester);
    final feed = find.byKey(const ValueKey('team-chat-list'));
    expect(find.ancestor(of: feed, matching: find.byKey(const ValueKey('team-reading-surface'))), findsOneWidget);
    final before = tester.getSize(feed);
    await tester.enterText(input, '@');
    await tester.pump();
    expect(mentionList, findsOneWidget);
    expect(tester.getSize(feed), before);
  });

  group('리더 팀 카드', () {
    const plan = TeamPlan(
      tasks: [
        TeamTask(id: 1, title: '응답 형식 정리', spec: '-', assignee: 'api'),
        TeamTask(id: 2, title: '통합 테스트', spec: '-', assignee: 'b-s2', deps: [1]),
      ],
      newMembers: [NewMember(name: 'api', face: 3)],
    );

    void lead(ChatController c, {TeamPlan? plan = plan}) =>
        c.teams.apply(TeamUpserted(Team(id: 't1', projectId: 'p1', name: '결제 개편', leader: 's1', plan: plan)));

    TeamMessage special(
      int id,
      TeamMessageKind kind,
      String text, {
      List<String> options = const [],
      int? task,
      String? answer,
    }) => TeamMessage(
      id: id,
      teamId: 't1',
      at: null,
      from: 's1',
      fromName: 'b-s1',
      to: const [],
      text: text,
      deliveries: const {},
      kind: kind,
      options: options,
      task: task,
      answer: answer,
    );

    testWidgets('plan_card_replan_goes_to_the_leader_only', (tester) async {
      final c = await pumpChat(tester);
      lead(c);
      c.teams.apply(TeamMessageEvent(special(1, TeamMessageKind.plan, '작업 2개 · 새 팀원 1명')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('team-plan-drop-api')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('team-plan-replan')));
      await tester.pumpAndSettle();
      expect(c.sends.last.$2, ['s1']);
      expect(c.sends.last.$3, ko.teamReplanText(const ['api'], const []));
      expect(c.planStarts, isEmpty);
    });

    testWidgets('leader_face_carries_a_mark_everywhere', (tester) async {
      final c = await pumpChat(tester);
      lead(c, plan: const TeamPlan(tasks: [TeamTask(id: 1, title: '고치기', spec: '-', assignee: 'b-s1')]));
      c.teams.apply(TeamMessageEvent(msg(1, from: 's1', to: const [], kind: TeamMessageKind.reply, text: '리더 말')));
      c.teams.apply(TeamMessageEvent(msg(2, from: 's2', to: const [], kind: TeamMessageKind.reply, text: '팀원 말')));
      c.teams.apply(TeamMessageEvent(special(3, TeamMessageKind.plan, '작업 1개')));
      await tester.pumpAndSettle();
      final mark = find.byKey(const ValueKey('team-face-leader'));
      expect(find.descendant(of: find.byKey(const ValueKey('team-msg-1')), matching: mark), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('team-msg-2')), matching: mark), findsNothing);
      expect(find.descendant(of: find.byKey(const ValueKey('team-dot-s1')), matching: mark), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('team-plan-task-1')), matching: mark), findsOneWidget);
      // 머리줄 알약은 가로로 넘기는 칸 안이라 밖으로 나간 부분이 잘린다: 표시는 알약 안에 있어야 한다.
      final pill = tester.getRect(find.byKey(const ValueKey('team-dot-s1')));
      final badge = tester.getRect(find.descendant(of: find.byKey(const ValueKey('team-dot-s1')), matching: mark));
      expect(badge.top, greaterThanOrEqualTo(pill.top));
      expect(badge.left, greaterThanOrEqualTo(pill.left));
    });

    testWidgets('plan_card_edits_survive_scrolling_away', (tester) async {
      final c = await pumpChat(tester);
      lead(c);
      c.teams.apply(TeamMessageEvent(special(1, TeamMessageKind.plan, '작업 2개 · 새 팀원 1명')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('team-plan-drop-api')));
      await tester.pumpAndSettle();
      for (var i = 2; i < 60; i++) {
        c.teams.apply(TeamMessageEvent(msg(i, to: const [], kind: TeamMessageKind.reply, text: List.filled(6, '줄 $i').join('\n'))));
      }
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('team-plan-card')), findsNothing, reason: '카드가 화면 밖(목록에서 빠짐)');
      final list = find.byKey(const ValueKey('team-chat-list'));
      await tester.scrollUntilVisible(find.byKey(const ValueKey('team-plan-card')), 400, scrollable: find.descendant(of: list, matching: find.byType(Scrollable)).first);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('team-plan-replan')), findsOneWidget);
    });

    testWidgets('plan_card_edits_survive_moving_to_the_pinned_slot', (tester) async {
      final c = await pumpChat(tester);
      lead(c);
      c.teams.apply(TeamMessageEvent(special(1, TeamMessageKind.plan, '작업 2개 · 새 팀원 1명')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('team-plan-drop-api')));
      await tester.pumpAndSettle();
      // 계획 메시지가 읽은 300개 밖으로 밀린다: 카드가 고정 자리로 옮겨 간다.
      for (var i = 2; i < maxTeamMessages + 2; i++) {
        c.teams.apply(TeamMessageEvent(msg(i, to: const [], kind: TeamMessageKind.reply, text: '줄 $i')));
      }
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('team-plan-pinned')), findsOneWidget);
      expect(find.byKey(const ValueKey('team-plan-undo-api')), findsOneWidget, reason: '뺀 팀원이 남는다');
      await tester.tap(find.byKey(const ValueKey('team-plan-replan')));
      await tester.pumpAndSettle();
      expect(c.sends.last.$3, ko.teamReplanText(const ['api'], const []));
    });

    testWidgets('plan_card_start_calls_startPlan_with_project_permission', (tester) async {
      final c = await pumpChat(tester);
      await c.setPermission('p1', ClaudePermission.acceptEdits);
      lead(c);
      c.teams.apply(TeamMessageEvent(special(1, TeamMessageKind.plan, '작업 1개')));
      c.teams.apply(TeamMessageEvent(special(2, TeamMessageKind.plan, '작업 2개 · 새 팀원 1명')));
      await tester.pumpAndSettle();
      // 옛 계획 메시지는 한 줄, 최신 것만 버튼.
      expect(find.byKey(const ValueKey('team-plan-start')), findsOneWidget);
      expect(find.text('작업 1개'), findsOneWidget);
      expect(find.text(ko.teamPlanNew), findsOneWidget);
      expect(find.textContaining('← 1', findRichText: true), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('team-plan-start')));
      await tester.pumpAndSettle();
      expect(c.planStarts, [('t1', ClaudePermission.acceptEdits)]);
      await tester.tap(find.byKey(const ValueKey('team-plan-cancel')));
      await tester.pumpAndSettle();
      expect(c.planCancels, ['t1']);

      c.planError = const ApiException(409, 'team_paused');
      await tester.tap(find.byKey(const ValueKey('team-plan-start')));
      await tester.pumpAndSettle();
      expect(find.text(ko.teamPaused), findsWidgets);

      lead(c, plan: TeamPlan(started: true, tasks: plan.tasks));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('team-plan-start')), findsNothing);
      expect(find.text(ko.teamPlanStarted), findsOneWidget);
    });

    testWidgets('ask_option_sends_answer', (tester) async {
      final c = await pumpChat(tester);
      lead(c);
      c.teams.apply(
        TeamMessageEvent(special(5, TeamMessageKind.ask, '버튼을 뺄까요?', options: ['빼기', '두기'], task: 3)),
      );
      await tester.pumpAndSettle();
      expect(find.text('${ko.teamTaskNo(3)} · 버튼을 뺄까요?'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('team-ask-5-1')));
      await tester.pumpAndSettle();
      expect(c.askAnswers, [('t1', 5, '두기')]);

      await tester.enterText(find.byKey(const ValueKey('team-ask-5-text')), '주문 상세로');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(c.askAnswers.last, ('t1', 5, '주문 상세로'));

      // 이미 답한 질문: 오류 줄 없이 지나간다.
      c.askError = const ApiException(409, 'already_answered');
      await tester.tap(find.byKey(const ValueKey('team-ask-5-0')));
      await tester.pumpAndSettle();
      expect(find.byType(InlineError), findsNothing);

      c.teams.apply(
        TeamMessageEvent(special(5, TeamMessageKind.ask, '버튼을 뺄까요?', options: ['빼기', '두기'], task: 3, answer: '두기')),
      );
      await tester.pumpAndSettle();
      expect(find.text('${ko.teamMe}: 두기'), findsOneWidget);
      expect(find.byKey(const ValueKey('team-ask-5-0')), findsNothing);
      expect(find.byKey(const ValueKey('team-ask-5-text')), findsNothing);
    });

    testWidgets('permission_line_has_no_tool_input', (tester) async {
      final c = await pumpChat(tester);
      lead(c);
      c.teams.apply(TeamMessageEvent(special(7, TeamMessageKind.permission, 'b-s2 · Bash\n{"command":"rm -rf build"}')));
      c.teams.apply(TeamMessageEvent(special(8, TeamMessageKind.task, '작업 2 끝: 테스트 통과', task: 2)));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('team-line-7')), findsOneWidget);
      expect(find.textContaining('b-s2 · Bash'), findsOneWidget);
      expect(find.textContaining('rm -rf'), findsNothing);
      expect(find.byKey(const ValueKey('team-line-8')), findsOneWidget);
      expect(find.textContaining('테스트 통과'), findsOneWidget);
    });

    testWidgets('composer_defaults_to_leader', (tester) async {
      final c = await pumpChat(tester);
      lead(c);
      c.openTeamChannel('t2');
      await tester.pumpAndSettle();
      c.openTeamChannel('t1');
      await tester.pumpAndSettle();
      await tester.enterText(input, '나눠줘');
      await pressEnter(tester);
      expect(c.sends.last.$2, ['s1']);
    });

    testWidgets('leader_not_in_members_does_not_block_send', (tester) async {
      final c = await pumpChat(tester, initial: [member('s2'), member('s3')]);
      lead(c);
      c.openTeamChannel('t2');
      await tester.pumpAndSettle();
      c.openTeamChannel('t1');
      await tester.pumpAndSettle();
      expect(find.text(ko.routeInvalid), findsNothing);
      await tester.enterText(input, '나눠줘');
      await pressEnter(tester);
      expect(c.sends.last.$2, isNull);
    });

    testWidgets('proposed_plan_without_message_still_shows_card', (tester) async {
      final c = await pumpChat(tester);
      // 시작한 계획은 메시지가 없으면 따로 보이지 않는다.
      lead(c, plan: TeamPlan(started: true, tasks: plan.tasks));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('team-plan-pinned')), findsNothing);
      // 제안 중인 계획의 메시지가 300개 밖으로 밀려도 [시작]·[취소]는 남는다.
      lead(c);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('team-plan-pinned')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('team-plan-start')));
      await tester.pumpAndSettle();
      expect(c.planStarts, hasLength(1));
      // 계획 메시지가 있으면 그 자리에 하나만.
      c.teams.apply(TeamMessageEvent(special(3, TeamMessageKind.plan, '작업 2개')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('team-plan-start')), findsOneWidget);
      expect(find.byKey(const ValueKey('team-plan-pinned')), findsNothing);
    });
  });

  group('카드 테마', () {
    tearDown(() => Look.current = Look.basic);
    const plan = TeamPlan(
      tasks: [
        TeamTask(id: 1, title: '결제 API 응답 형식을 정리하고 오류 코드를 하나로 맞춘다', spec: '-', assignee: '아주긴이름의팀원입니다'),
        TeamTask(id: 12, title: '통합 테스트', spec: '-', assignee: 'test', deps: [1, 3, 5, 7]),
      ],
      newMembers: [NewMember(name: 'test')],
    );
    final looks = {
      'basic': (Palette.dark, Look.basic),
      'grandPrix': (Palette.grandPrixLight, Look.grandPrix),
      'sketchbook': (Palette.sketchbookDark, Look.sketchbook),
      'forest': (Palette.forestLight, Look.forest),
      'panorama': (Palette.midnight, Look.basic),
    };
    for (final MapEntry(key: name, value: (palette, look)) in looks.entries) {
      testWidgets('plan_and_ask_cards_render_in_$name', (tester) async {
        Look.current = look;
        for (final width in [280.0, 700.0]) {
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData(extensions: [palette]),
              home: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: width,
                    child: Column(
                      children: [
                        TeamPlanCard(plan: plan, faceOf: (_) => 1, onStart: () async {}, onCancel: () async {}),
                        for (final e in TeamMemberEvent.values) TeamMemberLine(name: '아주긴이름의팀원입니다', face: 2, event: e),
                        const TeamFace(1, leader: true),
                        const TeamFace(2, size: 16, leader: true),
                        TeamAskCard(
                          message: TeamMessage(
                            id: 1,
                            teamId: 't1',
                            at: null,
                            from: 's1',
                            fromName: 'b-s1',
                            to: const [],
                            text: '버튼을 뺄까요?',
                            deliveries: const {},
                            kind: TeamMessageKind.ask,
                            options: const ['빼기', '두기', '주문 상세로 옮기기', '그대로'],
                            task: 3,
                          ),
                          onAnswer: (_) async {},
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
          expect(tester.takeException(), isNull);
          expect(find.byKey(const ValueKey('team-plan-start')), findsOneWidget);
          // 테마 컨셉: 그랑프리 번호판은 기울인 글씨, 낙서장 카드는 기울어 있다.
          final number = tester.widget<Text>(find.text('12'));
          expect(number.style?.fontStyle == FontStyle.italic, look == Look.grandPrix);
          final tilted = find.descendant(
            of: find.byKey(const ValueKey('team-plan-card')),
            matching: find.byType(Transform),
          );
          // 회전만 센다(그랑프리 칩의 기울임 skew는 아님): 회전 행렬은 위아래 sin 두 칸이 모두 0이 아니다.
          final rotated = tester.widgetList<Transform>(tilted).where((t) => t.transform.storage[1] != 0);
          expect(rotated.isNotEmpty, look == Look.sketchbook);
        }
      });
    }
  });
}
