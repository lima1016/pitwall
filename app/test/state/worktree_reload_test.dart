import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/state/worktree_reload.dart';

void main() {
  test('작업 폴더 모음이 같으면 바뀐 프로젝트가 없다 (순서·중복 무관)', () {
    expect(changedProjects({'p1': {'a', 'b'}}, {'p1': {'b', 'a'}}), isEmpty);
    expect(changedProjects({}, {}), isEmpty);
  });

  test('모음이 바뀐 프로젝트만', () {
    final before = {'p1': {'a'}, 'p2': {'x'}, 'p3': {'m'}};
    final now = {'p1': {'a'}, 'p2': {'x', 'y'}, 'p3': <String>{}};
    expect(changedProjects(before, now), {'p2', 'p3'});
  });

  test('새로 생기거나 없어진 프로젝트도 바뀐 것이다', () {
    expect(changedProjects({'p1': {'a'}}, {'p2': {'b'}}), {'p1', 'p2'});
    expect(changedProjects({'p1': <String>{}}, {}), isEmpty, reason: '빈 모음과 없음은 같다');
  });
}
