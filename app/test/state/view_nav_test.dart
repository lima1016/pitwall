// 상단 바 [보드]: 크게 보기·프로젝트 빈 화면에서 다시 누르면 보드로 돌아간다 (DESIGN.md 8.1, 2026-12-01).

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/state/board_controller.dart';

import 'open_project_test.dart' show controller, s;

void main() {
  test('크게 보기에서 [보드]를 누르면 보드로 (분할도 버린다)', () {
    final c = controller([s('a'), s('b')]);
    c.openSession(c.board.byKey('a')!);
    expect(c.view, AppView.board);
    expect(c.focusKey, 'a');
    c.setView(AppView.board);
    expect(c.focusKey, isNull);
    expect(c.split, isNull);
    expect(c.view, AppView.board);
  });

  test('프로젝트 빈 화면에서 [보드]를 누르면 보드로', () {
    final c = controller([]);
    c.openProject('p1');
    expect(c.projectHome, 'p1');
    c.setView(AppView.board);
    expect(c.projectHome, isNull);
  });

  test('대시보드에서 [보드]는 보던 크게 보기로 돌아간다 (돌아가기 칩과 같다)', () {
    final c = controller([s('a')]);
    c.openSession(c.board.byKey('a')!);
    c.setView(AppView.dashboard);
    c.setView(AppView.board);
    expect(c.focusKey, 'a');
  });

  test('보드에서 [보드]는 아무 일도 없다 (알림도 없다)', () {
    final c = controller([s('a')]);
    var n = 0;
    c.addListener(() => n++);
    c.setView(AppView.board);
    expect(n, 0);
  });
}
