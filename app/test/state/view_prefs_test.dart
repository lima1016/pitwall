// 보드 목록 보기·오른쪽 패널 열림을 기억한다 (app_settings.json).

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/state/view_prefs.dart';

class MemViewPrefs implements ViewPrefsStore {
  bool boardList = false;
  bool? rightPanel;
  int saves = 0;

  @override
  bool loadBoardList() => boardList;
  @override
  Future<void> saveBoardList(bool v) async {
    saves++;
    boardList = v;
  }

  @override
  bool? loadRightPanel() => rightPanel;
  @override
  Future<void> saveRightPanel(bool? v) async {
    saves++;
    rightPanel = v;
  }
}

BoardController controller(MemViewPrefs store) {
  final c = BoardController(loadRuntime: () => const RuntimeMissing())..viewPrefs = store;
  addTearDown(c.dispose);
  return c;
}

void main() {
  test('저장된 값으로 시작하고, 바꾸면 저장한다. 같은 값이면 쓰지 않는다', () {
    final store = MemViewPrefs()
      ..boardList = true
      ..rightPanel = false;
    final c = controller(store);
    expect(c.boardList, isTrue);
    expect(c.rightPanel, isFalse);

    c.setBoardList(true);
    c.setRightPanel(false);
    expect(store.saves, 0);

    c.setBoardList(false);
    c.setRightPanel(true);
    expect(store.boardList, isFalse);
    expect(store.rightPanel, isTrue);
    expect(store.saves, 2);
  });

  test('저장소가 없으면(테스트) 기본값: 카드 보기, 패널은 자동', () {
    final c = BoardController(loadRuntime: () => const RuntimeMissing());
    addTearDown(c.dispose);
    expect(c.boardList, isFalse);
    expect(c.rightPanel, isNull);
  });
}
