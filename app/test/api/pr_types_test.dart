// PR·CI 칩 응답 읽기 (M6.5-3). 모르는 값·빠진 값에도 크래시하지 않는다.

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/pr_types.dart';

void main() {
  test('서버 모양을 읽고 체크 주소를 만든다', () {
    final c = PrChip.parse({
      'number': 7,
      'title': 't',
      'url': 'https://github.com/o/r/pull/7',
      'state': 'open',
      'ci': 'fail',
      'failed': 2,
    })!;
    expect((c.number, c.state, c.ci, c.failed), (7, PrState.open, PrCi.fail, 2));
    expect(c.checksUrl, 'https://github.com/o/r/pull/7/checks');
  });

  test('없음·모르는 상태·https가 아닌 주소는 null, 모르는 ci는 체크 없음', () {
    expect(PrChip.parse(null), isNull);
    expect(PrChip.parse({'number': 1, 'url': 'https://x/1', 'state': 'weird'}), isNull);
    expect(PrChip.parse({'number': 1, 'url': 'file:///x', 'state': 'open'}), isNull);
    final c = PrChip.parse({'number': 1, 'url': 'https://x/1', 'state': 'merged', 'ci': 'new'})!;
    expect((c.ci, c.failed, c.title), (null, 0, ''));
  });

  test('GitLab MR은 파이프라인 주소, http는 GitLab만', () {
    final c = PrChip.parse({
      'number': 5,
      'url': 'http://gitlab.corp/g/app/-/merge_requests/5',
      'state': 'draft',
      'gitlab': true,
    })!;
    expect((c.gitlab, c.state), (true, PrState.draft));
    expect(c.checksUrl, 'http://gitlab.corp/g/app/-/merge_requests/5/pipelines');
    expect(PrChip.parse({'number': 5, 'url': 'http://github.com/o/r/pull/5', 'state': 'open'}), isNull);
  });
}
