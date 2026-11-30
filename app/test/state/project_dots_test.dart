import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/state/project_dots.dart';

Session s(String id, Status status) => Session(
  id: id,
  projectId: 'p1',
  workspace: 'w',
  branch: null,
  origin: const ObservedOrigin(),
  status: status,
  currentActivity: null,
  lastPrompt: null,
  pending: null,
  stale: false,
  startedAt: null,
  updatedAt: null,
);

void main() {
  test('살아 있는 상태는 정해진 순서로 종류별 하나, 그 뒤 done(ended+stopped)과 failed. 0개는 빼고', () {
    final dots = projectDots([
      s('a', Status.idle),
      s('b', Status.working),
      s('c', Status.working),
      s('d', Status.needsInput),
      s('e', Status.ended),
      s('f', Status.stopped),
      s('g', Status.failed),
      s('h', Status.unknown),
    ]);
    expect(dots.map((d) => (d.kind, d.count)), [
      (DotKind.working, 2),
      (DotKind.needsInput, 1),
      (DotKind.idle, 1),
      (DotKind.done, 2),
      (DotKind.failed, 1),
    ]);
  });

  test('툴팁: 상태별 개수 전체를 " · "로', () {
    final dots = projectDots([s('a', Status.working), s('b', Status.ended), s('c', Status.stopped), s('d', Status.failed)]);
    expect(dotsTitle(dots), '${Ko.status(Status.working)} 1 · ${Ko.projectsDone} 2 · ${Ko.status(Status.failed)} 1');
    expect(dotsTitle(projectDots(const [])), isNull);
  });
}
