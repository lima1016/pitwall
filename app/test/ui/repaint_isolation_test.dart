// 다시 칠하기 범위 (DESIGN.md 13장 2026-12-01 "앱 성능 2차").
// 무언가 움직이면 Flutter는 가장 가까운 RepaintBoundary까지 다시 칠한다. 펫·작업 중 고리·사이드바·상단 바·
// 가운데 영역이 서로의 경계 안에 들어 있으면 펫 한 프레임에 터미널 옆 모든 글자를 다시 칠한다.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/state/board_controller.dart' show ConnectionStatus;
import 'package:pitwall_app/main.dart';
import 'package:pitwall_app/pet/pet_controller.dart';
import 'package:pitwall_app/pet/pet_settings.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/ui/board_view.dart' show MainArea;
import 'package:pitwall_app/ui/common.dart';
import 'package:pitwall_app/ui/session_card.dart' show SessionCard;
import 'package:pitwall_app/ui/sidebar.dart';
import 'package:pitwall_app/ui/top_bar.dart';

import '../pet/pet_widget_test.dart' show MemoryStore;
import '../widget_test.dart' show FakeController, projects, session;

/// [r]을 다시 칠하면 함께 다시 칠해지는 범위(가장 가까운 repaint boundary).
RenderObject boundaryOf(RenderObject r) {
  RenderObject? o = r;
  while (o != null && !o.isRepaintBoundary) {
    o = o.parent;
  }
  return o!;
}

bool contains(RenderObject ancestor, RenderObject child) {
  RenderObject? o = child;
  while (o != null) {
    if (identical(o, ancestor)) return true;
    o = o.parent;
  }
  return false;
}

RenderObject ro(WidgetTester tester, Finder f) => tester.renderObject(f.first);

void main() {
  testWidgets('펫·고리·사이드바·상단 바·가운데 영역은 서로 다른 칠하기 범위', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = FakeController();
    final pet = PetController(board: c, store: MemoryStore(const PetSettings()));
    addTearDown(() {
      pet.dispose();
      c.dispose();
    });
    c.board.replace(projects, [session('w1', status: Status.working)]);
    c.debugSet(status: ConnectionStatus.open);
    await tester.pumpWidget(PitwallApp(controller: c, theme: ThemeController(SettingsStore(null)), pet: pet));
    await tester.pump();

    final petFig = ro(tester, find.byKey(const ValueKey('pet-figure')));
    final spinner = ro(tester, find.descendant(of: find.byType(RunSpinner), matching: find.byType(CustomPaint)));
    final sidebar = ro(tester, find.byType(Sidebar));
    final main = ro(tester, find.byType(MainArea));
    final top = ro(tester, find.byType(AppTopBar));
    final others = {'sidebar': sidebar, 'main': main, 'top': top};

    for (final MapEntry(:key, :value) in others.entries) {
      expect(contains(boundaryOf(petFig), value), isFalse, reason: '펫이 움직여도 $key는 다시 칠하지 않는다');
      expect(contains(boundaryOf(spinner), value), isFalse, reason: '고리가 돌아도 $key는 다시 칠하지 않는다');
    }
    expect(contains(boundaryOf(sidebar), main), isFalse, reason: '사이드바 1초 시계가 가운데를 칠하지 않는다');
    expect(contains(boundaryOf(main), sidebar), isFalse);
    expect(contains(boundaryOf(top), main), isFalse);
    // 고리 경계는 고리만 담는다(옆 카드 제목을 다시 칠하지 않는다).
    final label = ro(tester, find.descendant(of: find.byType(SessionCard), matching: find.byType(Text)));
    expect(contains(boundaryOf(spinner), label), isFalse);
  });
}
