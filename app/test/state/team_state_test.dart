// 팀 상태 (DESIGN.md 4.8, 6.2): 이벤트로 목록·메시지 갱신, 안 읽은 수, 멤버, 스냅샷.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/team_types.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/state/board_state.dart';
import 'package:pitwall_app/state/team_state.dart';

Team team(String id, {String project = 'p1', String name = '팀', bool paused = false}) =>
    Team(id: id, projectId: project, name: name, paused: paused);

Session sess(String id, {String? team, String project = 'p1'}) =>
    Session.fromJson({'id': id, 'project_id': project, 'workspace': r'C:\git\app', 'team': team})!;

TeamMessage msg(
  int id, {
  String team = 't1',
  String? from = 's1',
  String text = 'hi',
  DeliveryState d = DeliveryState.queued,
}) => TeamMessage(
  id: id,
  teamId: team,
  at: DateTime.utc(2026, 12, 9),
  from: from,
  fromName: from,
  to: const ['s2'],
  text: text,
  deliveries: {'s2': d},
);

void main() {
  late BoardState board;
  late TeamState teams;
  late List<TeamMessage> fetched;
  var fetches = 0;

  setUp(() {
    board = BoardState();
    fetched = [];
    fetches = 0;
    teams = TeamState(
      board: board,
      fetchMessages: (id) async {
        fetches++;
        return fetched;
      },
    );
  });

  test('sidebarChanges: 전달 상태만 바뀐 메시지는 안 울리고, 닫힌 팀의 새 메시지(안 읽은 수)는 울린다', () {
    teams.apply(TeamUpserted(team('t1')));
    var side = 0;
    var all = 0;
    teams.sidebarChanges.addListener(() => side++);
    teams.addListener(() => all++);
    teams.apply(TeamMessageEvent(msg(1)));
    expect((side, all), (1, 1));
    teams.apply(TeamMessageEvent(msg(1, d: DeliveryState.delivered)));
    expect((side, all), (1, 2));
    // 사용자 메시지는 안 읽은 수에 안 세므로 사이드바는 그대로.
    teams.apply(TeamMessageEvent(msg(2, from: null)));
    expect((side, all), (1, 3));
    teams.markRead('t1');
    expect(side, 2);
  });

  group('팀 목록', () {
    test('team.upserted: 프로젝트별 목록, 같은 id는 바꾼다, 알림은 바뀔 때만', () {
      var n = 0;
      teams.addListener(() => n++);
      teams.apply(TeamUpserted(team('a', name: '가')));
      teams.apply(TeamUpserted(team('b', project: 'p2')));
      teams.apply(TeamUpserted(team('c', name: '다')));
      expect(teams.teams('p1').map((t) => t.id), ['a', 'c']);
      expect(teams.teams('p2').map((t) => t.id), ['b']);
      expect(teams.teams('none'), isEmpty);
      teams.apply(TeamUpserted(team('a', name: '새')));
      expect(teams.teams('p1').map((t) => t.name), ['새', '다']);
      expect(n, 4);
      teams.apply(TeamUpserted(team('a', name: '새')));
      expect(n, 4, reason: '같은 내용은 알리지 않는다');
    });

    test('team.removed: 팀과 그 메시지·안 읽은 수·마지막 대상을 지운다', () {
      teams.apply(TeamUpserted(team('t1')));
      teams.apply(TeamMessageEvent(msg(1)));
      teams.setLastTarget('t1', ['s2']);
      expect(teams.unread('t1'), 1);
      teams.apply(const TeamRemoved('t1'));
      expect(teams.teams('p1'), isEmpty);
      expect(teams.messages('t1'), isEmpty);
      expect(teams.unread('t1'), 0);
      expect(teams.lastTarget('t1'), isNull);
    });

    test('team.paused: 멈춤 표시, 이어가기(upserted paused=false)로 풀린다', () {
      teams.apply(TeamUpserted(team('t1')));
      expect(teams.paused('t1'), isFalse);
      teams.apply(const TeamPausedEvent('t1'));
      expect(teams.paused('t1'), isTrue);
      expect(teams.teams('p1').single.paused, isTrue);
      teams.apply(TeamUpserted(team('t1')));
      expect(teams.paused('t1'), isFalse);
      teams.apply(const TeamPausedEvent('none'));
      expect(teams.paused('none'), isFalse);
    });

    test('스냅샷: 끝에서 목록을 통째로 바꾼다(끊긴 사이 지워진 팀이 남지 않는다)', () {
      teams.apply(TeamUpserted(team('old')));
      teams.apply(TeamMessageEvent(msg(1, team: 'old')));
      teams.beginSnapshot();
      teams.apply(TeamUpserted(team('new')));
      expect(teams.teams('p1').map((t) => t.id), ['old'], reason: '끝나기 전에는 그대로');
      teams.endSnapshot();
      expect(teams.teams('p1').map((t) => t.id), ['new']);
      expect(teams.messages('old'), isEmpty);
    });
  });

  group('멤버', () {
    test('보드 세션 중 team == id, 보드 순서(시작 순) 그대로', () {
      teams.apply(TeamUpserted(team('t1')));
      board.apply(SessionUpserted(sess('s1', team: 't1')));
      board.apply(SessionUpserted(sess('s2')));
      board.apply(SessionUpserted(sess('s3', team: 't1')));
      board.apply(SessionUpserted(sess('s4', team: 't2')));
      expect(teams.members('t1').map((s) => s.id), board.sessions.where((s) => s.team == 't1').map((s) => s.id));
      expect(teams.members('t1').map((s) => s.id).toSet(), {'s1', 's3'});
    });

    test('세션이 끝나 서버가 team을 지우면(upserted team=null) 멤버에서 빠진다', () {
      board.apply(SessionUpserted(sess('s1', team: 't1')));
      expect(teams.members('t1'), hasLength(1));
      board.apply(SessionUpserted(sess('s1')));
      expect(teams.members('t1'), isEmpty);
      board.apply(SessionUpserted(sess('s2', team: 't1')));
      board.apply(const SessionRemoved('s2'));
      expect(teams.members('t1'), isEmpty);
    });
  });

  group('메시지', () {
    setUp(() => teams.apply(TeamUpserted(team('t1'))));

    test('팀당 300개: 넘으면 오래된 것부터 버린다', () {
      for (var i = 1; i <= 305; i++) {
        teams.apply(TeamMessageEvent(msg(i)));
      }
      final list = teams.messages('t1');
      expect(list, hasLength(300));
      expect((list.first.id, list.last.id), (6, 305));
    });

    test('같은 id는 바꾼다(전달 상태 변경), 순서는 그대로', () {
      teams.apply(TeamMessageEvent(msg(1)));
      teams.apply(TeamMessageEvent(msg(2)));
      teams.apply(TeamMessageEvent(msg(1, d: DeliveryState.delivered)));
      final list = teams.messages('t1');
      expect(list.map((m) => m.id), [1, 2]);
      expect(list.first.deliveries['s2'], DeliveryState.delivered);
    });

    test('loadMessages: 처음 열 때 한 번만 읽고, 그사이 온 이벤트와 합친다', () async {
      teams.apply(TeamMessageEvent(msg(3, text: '이벤트 3')));
      fetched = [msg(1), msg(2), msg(3, text: '읽은 3')];
      await teams.loadMessages('t1');
      await teams.loadMessages('t1');
      expect(fetches, 1);
      expect(teams.messages('t1').map((m) => m.id), [1, 2, 3]);
      teams.apply(TeamMessageEvent(msg(4)));
      expect(teams.messages('t1').map((m) => m.id), [1, 2, 3, 4]);
    });

    test('loadMessages 실패하면 다음에 다시 읽는다', () async {
      var fail = true;
      teams = TeamState(
        board: board,
        fetchMessages: (id) async {
          fetches++;
          if (fail) throw StateError('down');
          return [msg(1)];
        },
      );
      teams.apply(TeamUpserted(team('t1')));
      await teams.loadMessages('t1');
      expect(teams.messages('t1'), isEmpty);
      fail = false;
      await teams.loadMessages('t1');
      expect(fetches, 2);
      expect(teams.messages('t1'), hasLength(1));
    });

    test('다시 연결한 뒤 읽으면 서버 값이 이긴다: 끊긴 사이 바뀐 전달 상태가 옛 값으로 남지 않는다', () async {
      teams.apply(TeamMessageEvent(msg(1)));
      expect(teams.messages('t1').single.deliveries['s2'], DeliveryState.queued);
      fetched = [msg(1, d: DeliveryState.delivered)];
      teams.beginSnapshot();
      teams.apply(TeamUpserted(team('t1')));
      teams.endSnapshot();
      await teams.loadMessages('t1');
      expect(teams.messages('t1').single.deliveries['s2'], DeliveryState.delivered);
    });

    test('읽는 동안 이벤트로 받은 메시지는 서버 값보다 새것이라 이긴다', () async {
      final gate = Completer<List<TeamMessage>>();
      teams = TeamState(board: board, fetchMessages: (_) => gate.future);
      teams.apply(TeamUpserted(team('t1')));
      final done = teams.loadMessages('t1');
      teams.apply(TeamMessageEvent(msg(1, d: DeliveryState.delivered)));
      gate.complete([msg(1)]);
      await done;
      expect(teams.messages('t1').single.deliveries['s2'], DeliveryState.delivered);
    });

    test('읽는 사이 팀이 지워지면 버린다', () async {
      final gate = Completer<List<TeamMessage>>();
      teams = TeamState(board: board, fetchMessages: (_) => gate.future);
      teams.apply(TeamUpserted(team('t1')));
      final done = teams.loadMessages('t1');
      teams.apply(const TeamRemoved('t1'));
      gate.complete([msg(1)]);
      await done;
      expect(teams.messages('t1'), isEmpty);
    });

    test('다시 연결(스냅샷 끝)하면 다음에 열 때 다시 읽는다', () async {
      fetched = [msg(1)];
      await teams.loadMessages('t1');
      teams.beginSnapshot();
      teams.endSnapshot();
      await teams.loadMessages('t1');
      expect(fetches, 2);
    });
  });

  group('안 읽은 수', () {
    test('다른 세션이 보낸 새 메시지만 센다: 사용자 메시지·같은 id 갱신은 안 센다', () {
      teams.apply(TeamMessageEvent(msg(1)));
      teams.apply(TeamMessageEvent(msg(2)));
      teams.apply(TeamMessageEvent(msg(3, from: null)));
      teams.apply(TeamMessageEvent(msg(1, d: DeliveryState.delivered)));
      expect(teams.unread('t1'), 2);
      expect(teams.unread('t2'), 0);
    });

    test('markRead: 0으로, 알림은 바뀔 때만', () {
      teams.apply(TeamMessageEvent(msg(1)));
      var n = 0;
      teams.addListener(() => n++);
      teams.markRead('t1');
      expect(teams.unread('t1'), 0);
      expect(n, 1);
      teams.markRead('t1');
      expect(n, 1);
    });

    test('자기 화면이 열린 팀은 안 센다, 열 때 읽음 처리', () {
      teams.apply(TeamMessageEvent(msg(1)));
      expect(teams.unread('t1'), 1);
      teams.setOpenTeam('t1');
      expect(teams.unread('t1'), 0);
      teams.apply(TeamMessageEvent(msg(2)));
      teams.apply(TeamMessageEvent(msg(3, team: 't2')));
      expect(teams.unread('t1'), 0);
      expect(teams.unread('t2'), 1);
      teams.setOpenTeam(null);
      teams.apply(TeamMessageEvent(msg(4)));
      expect(teams.unread('t1'), 1);
    });

    test('다른 팀으로 옮기면 앞 팀은 다시 센다', () {
      teams.setOpenTeam('t1');
      teams.setOpenTeam('t2');
      teams.apply(TeamMessageEvent(msg(1)));
      expect(teams.unread('t1'), 1);
    });
  });

  test('lastTarget: 기본 전체(null), 메모리에만 기억한다', () {
    expect(teams.lastTarget('t1'), isNull);
    teams.setLastTarget('t1', ['s1', 's2']);
    expect(teams.lastTarget('t1'), ['s1', 's2']);
    expect(teams.lastTarget('t2'), isNull);
    teams.setLastTarget('t1', null);
    expect(teams.lastTarget('t1'), isNull);
  });
}
