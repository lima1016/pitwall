// 오래 켜 두어도 천천히 쌓이는 모음이 없다 (DESIGN.md M6.7): 닫은 탭 기억, 크게 보기의 칸 GlobalKey·세션 마지막 모습.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/state/split_layout.dart' show DropEdge;
import 'package:pitwall_app/ui/focus_screen.dart';

import '../widget_test.dart' show FakeController, pumpApp, session;

Session owned(String id) => session(id, tag: id);

void main() {
  test('닫은 탭 기억은 그 세션이 지워지고 id 교체 틈이 지나면 버린다. 그 뒤 다시 나타난 세션은 탭이 보인다', () async {
    final c = FakeController()..ownedSwapGraceOverride = const Duration(milliseconds: 10);
    addTearDown(c.dispose);
    final a = session('aaaa1111'), b = session('bbbb2222');
    c.board.replace(const [], [a, b]);
    c.openSession(a);
    for (var i = 0; i < 20; i++) {
      final s = session('cccc${1000 + i}');
      c.debugApplyLive(SessionUpserted(s));
      c.hideTab(s.key);
      c.debugApplyLive(SessionRemoved(s.id));
    }
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(c.closedTabCount, 0);

    c.hideTab(b.key);
    expect(c.split!.paneOf(b.key), isNull);
    c.debugApplyLive(SessionRemoved(b.id));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    c.debugApplyLive(SessionUpserted(b));
    expect(c.split!.paneOf(b.key), isNotNull);
  });

  testWidgets('칸을 나누고 탭을 빼기를 반복해도 칸 GlobalKey·탭 마지막 모습이 쌓이지 않는다', (tester) async {
    final sessions = [for (var i = 0; i < 12; i++) owned('tttt${1000 + i}')];
    final c = await pumpApp(tester, sessions: sessions);
    c.openSession(sessions.first);
    await tester.pump();
    await tester.pump();

    for (var i = 1; i < sessions.length; i++) {
      c.dropTab(c.split!.paneIds.first, sessions[i], DropEdge.right);
      await tester.pump();
      // 화면의 ×가 아니라 컨트롤러 쪽(세션 지우기·탭 닫기와 같은 길)에서 뺀다.
      c.leaveTab(sessions[i].key);
      await tester.pump();
    }
    final caches = debugFocusScreenCaches(tester.state<State<FocusScreen>>(find.byType(FocusScreen)));
    expect(c.split!.paneIds, hasLength(1));
    expect(caches.paneKeys, 1);
    expect(c.debugTabSeenCount, lessThanOrEqualTo(sessions.length));
  });
}
