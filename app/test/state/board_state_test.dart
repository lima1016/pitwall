import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/state/board_state.dart';

Session s(String id, {String? project = 'p1', Status status = Status.working, String? tag, DateTime? started}) =>
    Session(
      id: id,
      projectId: project,
      workspace: r'C:\git\app',
      branch: null,
      origin: tag == null ? const ObservedOrigin() : OwnedOrigin(tag),
      status: status,
      currentActivity: null,
      lastPrompt: null,
      pending: null,
      stale: false,
      startedAt: started,
      updatedAt: null,
    );

const p1 = ProjectSummary(id: 'p1', name: 'app', path: r'C:\git\app', sessionCount: 0, waitingCount: 0);

void main() {
  test('replace는 목록을 통째로 바꾼다', () {
    final b = BoardState()..replace([p1], [s('a'), s('b')]);
    expect(b.sessions.map((x) => x.id), ['a', 'b']);
    b.replace([p1], [s('c')]);
    expect(b.sessions.map((x) => x.id), ['c']);
    expect(b.projects.single.id, 'p1');
  });

  test('upsert: 새 세션 추가, 같은 id는 갱신', () {
    final b = BoardState()..replace([p1], []);
    b.apply(SessionUpserted(s('a')));
    b.apply(SessionUpserted(s('a', status: Status.idle)));
    expect(b.sessions.single.status, Status.idle);
  });

  test('remove: 그 세션만 빠진다. 없는 id는 무시', () {
    final b = BoardState()..replace([p1], [s('a'), s('b')]);
    b.apply(const SessionRemoved('a'));
    b.apply(const SessionRemoved('nope'));
    expect(b.sessions.map((x) => x.id), ['b']);
  });

  test('owned 세션 id 교체: 같은 tag의 옛 항목을 대신한다', () {
    final b = BoardState()..replace([p1], [s('tag-1', tag: 'tag-1')]);
    // 서버는 removed(옛 id)와 upserted(새 id)를 보내지만 순서와 상관없이 하나만 남아야 한다.
    b.apply(SessionUpserted(s('claude-1', tag: 'tag-1')));
    expect(b.sessions.map((x) => x.id), ['claude-1']);
    b.apply(const SessionRemoved('tag-1'));
    expect(b.sessions.map((x) => x.id), ['claude-1']);
    expect(b.byKey('tag-1')!.id, 'claude-1');
  });

  test('모르는 이벤트는 바꾸는 것이 없다', () {
    final b = BoardState()..replace([p1], [s('a')]);
    expect(b.apply(const IgnoredEvent('memory.changed')), isFalse);
    expect(b.sessions.length, 1);
  });

  test('apply는 바뀌었는지 돌려준다', () {
    final b = BoardState()..replace([p1], []);
    expect(b.apply(SessionUpserted(s('a'))), isTrue);
    expect(b.apply(const SessionRemoved('nope')), isFalse);
  });

  test('모르는 project_id의 세션이 오면 needsProjects', () {
    final b = BoardState()..replace([p1], []);
    b.apply(SessionUpserted(s('a')));
    expect(b.unknownProjectIds.isNotEmpty, isFalse);
    b.apply(SessionUpserted(s('b', project: 'p9')));
    expect(b.unknownProjectIds.isNotEmpty, isTrue);
    b.apply(SessionUpserted(s('c', project: null)));
    b.replace([p1], [s('c', project: null)]);
    expect(b.unknownProjectIds.isNotEmpty, isFalse, reason: '미분류(null)는 모르는 프로젝트가 아니다');
  });

  test('정렬: 시작 시각 순, 같으면 id 순, 시각 없는 것은 뒤', () {
    final b = BoardState()
      ..replace([p1], [
        s('z', started: null),
        s('b', started: DateTime.utc(2026, 1, 2)),
        s('a', started: DateTime.utc(2026, 1, 2)),
        s('c', started: DateTime.utc(2026, 1, 1)),
      ]);
    expect(b.sessions.map((x) => x.id), ['c', 'a', 'b', 'z']);
  });

  test('필터와 프로젝트별 개수', () {
    final b = BoardState()
      ..replace([p1], [
        s('a'),
        s('b', status: Status.needsPermission),
        s('c', status: Status.ended),
        s('d', project: null, status: Status.idle),
      ]);
    expect(b.filtered(const AllFilter()).length, 4);
    expect(b.filtered(const ProjectFilter('p1')).map((x) => x.id), ['a', 'b', 'c']);
    expect(b.filtered(const UnclassifiedFilter()).map((x) => x.id), ['d']);
    final c = b.counts(const ProjectFilter('p1'));
    expect(c.live, 2, reason: '끝난 세션은 살아 있는 수에 들지 않는다');
    expect(c.waiting, 1);
    expect(b.counts(const AllFilter()).live, 3);
    expect(b.hasUnclassified, isTrue);
  });

  group('오래 켜 두기 (DESIGN.md M6.7)', () {
    Session changed(
      Session x, {
      String? activity,
      String? prompt,
      DateTime? updated,
      Status? status,
      String? branch,
      bool? stale,
      String? group,
      String? customName,
      String? reply,
    }) =>
        Session(
          id: x.id,
          projectId: x.projectId,
          workspace: x.workspace,
          branch: branch ?? x.branch,
          origin: x.origin,
          status: status ?? x.status,
          currentActivity: activity ?? x.currentActivity,
          lastPrompt: prompt ?? x.lastPrompt,
          pending: x.pending,
          stale: stale ?? x.stale,
          startedAt: x.startedAt,
          updatedAt: updated ?? x.updatedAt,
          group: group ?? x.group,
          customName: customName ?? x.customName,
          lastReply: reply ?? x.lastReply,
        );

    test('활동 글자(current_activity, last_prompt, updated_at)만 바뀐 갱신을 가린다', () {
      final a = s('a');
      expect(onlyActivityChanged(a, changed(a, activity: 'Bash: ls', prompt: 'fix', updated: DateTime(2026))), isTrue);
      expect(onlyActivityChanged(a, changed(a, status: Status.idle)), isFalse);
      expect(onlyActivityChanged(a, changed(a, branch: 'feat')), isFalse);
      expect(onlyActivityChanged(a, changed(a, stale: true)), isFalse);
      // 쉬는 중에 Stop이 또 오면 답 한 줄만 바뀐다: 사이드바 툴팁에 보이므로 가리지 않는다.
      expect(onlyActivityChanged(a, changed(a, reply: '끝')), isFalse);
      expect(onlyActivityChanged(a, s('a', project: 'p2')), isFalse);
      expect(onlyActivityChanged(a, s('a', tag: 'tag-1')), isFalse, reason: 'observed → owned');
      // 2026-12-04 사용자 보고 "그룹에 끌어 놓아도 바로 반영 안 되고 접었다 펴야 들어간다": 그룹·이름은 사이드바에 보인다.
      expect(onlyActivityChanged(a, changed(a, group: 'g1')), isFalse);
      expect(onlyActivityChanged(a, changed(a, customName: '로그인')), isFalse);
    });

    test('대기 중인 세션은 인박스가 시간을 보이므로 활동만 바뀌어도 가리지 않는다', () {
      final w = s('w', status: Status.needsInput);
      expect(onlyActivityChanged(w, changed(w, updated: DateTime(2026))), isFalse);
      final p = s('p', status: Status.needsPermission);
      expect(onlyActivityChanged(p, changed(p, activity: 'x')), isFalse);
    });

    test('byKey와 byId는 목록이 바뀌면 새 내용을 찾는다', () {
      final b = BoardState()..replace([p1], [s('a'), s('tag-1', tag: 'tag-1')]);
      expect(b.byKey('a')!.id, 'a');
      expect(b.byKey('tag-1')!.id, 'tag-1');
      b.apply(SessionUpserted(s('claude-1', tag: 'tag-1')));
      expect(b.byKey('tag-1')!.id, 'claude-1');
      expect(b.byId('tag-1'), isNull);
      b.apply(const SessionRemoved('a'));
      expect(b.byKey('a'), isNull);
      expect(b.byKey(null), isNull);
      b.replace([p1], [s('z')]);
      expect(b.byKey('z')!.id, 'z');
      expect(b.byKey('claude-1'), isNull);
    });
  });
}
