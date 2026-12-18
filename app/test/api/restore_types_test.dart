// M6.3 세션 복원 목록 (`GET /api/sessions/resumable`) 파싱.

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/restore_types.dart';
import 'package:pitwall_app/api/types.dart' show Agent;

Map<String, Object?> item({String? sessionId = 'abc', String? projectId = 'p1', String? branch = 'feat/login', String workspace = r'C:\git\app-wt\login'}) => {
  'session_id': sessionId,
  'project_id': projectId,
  'workspace': workspace,
  'location': 'worktree',
  'branch': branch,
  'started_at': '2026-12-01T01:00:00Z',
  'last_at': '2026-12-01T03:30:00Z',
  'last_status': 'idle',
};

void main() {
  test('항목 하나: 모든 필드, 시각은 UTC, 이름은 브랜치', () {
    final r = Resumable.fromJson(item())!;
    expect(r.sessionId, 'abc');
    expect(r.projectId, 'p1');
    expect(r.workspace, r'C:\git\app-wt\login');
    expect(r.location, 'worktree');
    expect(r.branch, 'feat/login');
    expect(r.lastStatus, 'idle');
    expect(r.startedAt, DateTime.utc(2026, 12, 1, 1));
    expect(r.lastAt, DateTime.utc(2026, 12, 1, 3, 30));
    expect(r.lastAt!.isUtc, isTrue);
    expect(r.label, 'feat/login');
  });

  test('tag: 분할 배치의 옛 탭 key. 없거나 비었으면 null', () {
    expect(Resumable.fromJson({...item(), 'tag': 'tag-1'})!.tag, 'tag-1');
    expect(Resumable.fromJson(item())!.tag, isNull);
    expect(Resumable.fromJson({...item(), 'tag': ''})!.tag, isNull);
  });

  test('브랜치가 없으면 이름은 작업 폴더의 마지막 조각', () {
    expect(Resumable.fromJson(item(branch: null))!.label, 'login');
  });

  test('목록: 못 읽는 항목(빈 객체, 숫자, 빈 session_id, project_id 없음)은 건너뛴다', () {
    final list = parseResumable([item(), {}, 3, item(sessionId: ''), item(projectId: null)]);
    expect(list.map((r) => r.sessionId), ['abc']);
  });

  test('목록이 아니면 빈 목록', () {
    expect(parseResumable(null), isEmpty);
    expect(parseResumable({'x': 1}), isEmpty);
  });

  test('에이전트: 없으면 Claude, codex면 이어서 여는 명령도 codex', () {
    expect(Resumable.fromJson(item())!.agent, Agent.claude);
    expect(Resumable.fromJson({...item(), 'agent': 'codex'})!.agent, Agent.codex);
    final h = {'session_id': 'x1', 'project_id': 'p1', 'first_prompt': 'hi', 'cwd': r'C:\w'};
    expect(HistoryEntry.fromJson(h)!.agent, Agent.claude);
    expect(HistoryEntry.fromJson(h)!.resumeCommand, 'claude --resume x1');
    final cx = HistoryEntry.fromJson({...h, 'agent': 'codex'})!;
    expect(cx.agent, Agent.codex);
    expect(cx.resumeCommand, 'codex resume x1');
  });
}
