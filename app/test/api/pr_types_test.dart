// 세션 PR/MR·CI 응답 해석과 초안·세션 보내기 문구 (DESIGN.md 9장 M6.5-3).

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/pr_types.dart';

void main() {
  test('forge가 없으면 칸 없음, 모르는 값에도 크래시하지 않는다', () {
    expect(SessionPr.fromJson({'forge': null}).forge, isNull);
    expect(SessionPr.fromJson('x').forge, isNull);
    expect(SessionPr.fromJson({'forge': 'bitbucket'}).forge, isNull);
  });

  test('PR·CI 해석과 [PR 만들기] 조건', () {
    final v = SessionPr.fromJson({
      'forge': 'github',
      'host': 'github.com',
      'branch': 'issue-142-login',
      'base': 'main',
      'ahead': 2,
      'pushed': true,
      'commits': ['fix: 재시도', 'test: 재시도', 3],
      'pr': {'number': 9, 'title': 't', 'state': 'open', 'draft': true, 'url': 'https://x/9'},
      'checks': {
        'state': 'fail',
        'jobs': [
          {'id': '2', 'name': 'test', 'bucket': 'fail', 'url': 'https://x/j/2', 'has_log': true},
          {'id': '', 'name': 'ext', 'bucket': 'weird'},
          {'bucket': 'pass'},
        ],
      },
    });
    expect(v.forge, Forge.github);
    expect(v.commits, ['fix: 재시도', 'test: 재시도']);
    expect((v.pr!.number, v.pr!.state, v.pr!.draft), (9, PrState.open, true));
    expect(v.checks!.state, CiState.fail);
    expect(v.checks!.jobs.map((j) => (j.name, j.bucket, j.hasLog)), [
      ('test', CiBucket.fail, true),
      ('ext', CiBucket.pending, false),
    ]);
    expect(v.canCreate, isFalse, reason: 'PR이 이미 있다');

    SessionPr pr({String? branch = 'b', int ahead = 1}) =>
        SessionPr.fromJson({'forge': 'gitlab', 'branch': branch, 'base': 'main', 'ahead': ahead});
    expect(pr().canCreate, isTrue);
    expect(pr(ahead: 0).canCreate, isFalse, reason: '커밋 없음');
    expect(pr(branch: 'main').canCreate, isFalse, reason: '기본 브랜치');
    expect(pr(branch: null).canCreate, isFalse);
  });

  test('초안 기본값: 첫 커밋 제목, 이슈 브랜치면 Closes #번호 + 커밋 목록', () {
    final (t1, b1) = draftText(const SessionPr(forge: Forge.github, branch: 'issue-142-login', commits: ['a', 'b']));
    expect(t1, 'a');
    expect(b1, 'Closes #142\n\n- a\n- b');
    final (t2, b2) = draftText(const SessionPr(forge: Forge.gitlab, branch: 'feat/x'));
    expect(t2, 'feat/x');
    expect(b2, '');
    expect(draftText(const SessionPr(forge: Forge.github, branch: 'issue-7', commits: ['c'])).$2, startsWith('Closes #7'));
    expect(draftText(const SessionPr(forge: Forge.github, branch: 'issue-x', commits: ['c'])).$2, '- c');
  });

  test('세션에 보낼 지시는 제어 문자(ESC, CR)를 지우고 줄바꿈·탭은 남긴다', () {
    expect(ciFixPrompt('fix (test)', 'a\x1b[31m\r\nb\tc'), 'fix (test)\n\na[31m\nb\tc');
  });
}
