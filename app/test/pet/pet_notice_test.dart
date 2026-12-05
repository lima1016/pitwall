// 앱 알림 말풍선을 펫 머리 위에 (#273): 대기 말풍선 위에 쌓기, 펫이 위쪽이면 아래로 뒤집기, 펫을 끄면 그리지 않음.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/pet/pet_settings.dart';
import 'package:pitwall_app/state/notices.dart';

import 'fakes.dart';
import 'pet_widget_test.dart' show bubble, figure, pumpLayer, screen;

/// 말풍선 바꿈 애니메이션(160ms)이 끝나고 옛 말풍선이 빠질 때까지. 펫은 계속 움직여 pumpAndSettle을 못 쓴다.
Future<void> settle(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  final notice = find.byKey(const ValueKey('notice-n1'));

  Future<NoticeCenter> show(WidgetTester tester) async {
    final c = NoticeCenter();
    addTearDown(c.dispose);
    return c;
  }

  testWidgets('펫을 켜면 알림이 펫 머리 위에, 꼬리 하나', (tester) async {
    final c = await show(tester);
    await pumpLayer(tester, notices: c);
    c.show(AppNotice(id: 'n1', title: '정리 가능', actions: [NoticeAction('지우기', () {})]));
    await settle(tester);
    final n = tester.getRect(notice);
    final f = tester.getRect(figure);
    expect(n.bottom, lessThanOrEqualTo(f.top));
    expect(n.right, lessThanOrEqualTo(screen.width));
  });

  testWidgets('대기 말풍선과 같이 있으면 알림이 위, 대기가 펫 쪽', (tester) async {
    final c = await show(tester);
    await pumpLayer(tester, notices: c, sessions: [session('a', Status.needsPermission)]);
    c.show(AppNotice(id: 'n1', title: '업데이트했습니다'));
    await settle(tester);
    final n = tester.getRect(notice);
    final w = tester.getRect(find.byKey(const ValueKey('pet-bubble-view')));
    expect(n.bottom, lessThanOrEqualTo(w.top));
    expect(w.bottom, lessThanOrEqualTo(tester.getRect(figure).top));
    expect(find.byKey(const ValueKey('pet-bubble-tail')), findsOneWidget, reason: '꼬리는 펫에 가까운 대기 말풍선만');
  });

  testWidgets('펫이 창 위쪽에 있으면 말풍선을 펫 아래로 뒤집어 창 안에 둔다', (tester) async {
    final c = await show(tester);
    await pumpLayer(tester, notices: c, settings: const PetSettings(x: 0.5, y: 1), sessions: [session('a', Status.needsPermission)]);
    c.show(AppNotice(id: 'n1', title: '정리 가능', actions: [NoticeAction('지우기', () {})]));
    await settle(tester);
    final f = tester.getRect(figure);
    expect(f.top, 0);
    final n = tester.getRect(notice);
    expect(n.top, greaterThanOrEqualTo(f.bottom));
    expect(n.bottom, lessThanOrEqualTo(screen.height));
    expect(tester.getRect(bubble).top, greaterThanOrEqualTo(f.bottom));
  });

  testWidgets('알림 버튼을 누르면 동작하고 말풍선이 내려간다', (tester) async {
    final c = await show(tester);
    var pressed = 0;
    await pumpLayer(tester, notices: c);
    c.show(AppNotice(id: 'n1', title: '정리 가능', actions: [NoticeAction('지우기', id: 'go', () => pressed++)]));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('notice-n1-go')));
    await settle(tester);
    expect(pressed, 1);
    expect(notice, findsNothing);
  });

  testWidgets('펫을 끄면 펫 오버레이는 알림을 그리지 않는다(사이드바 자리가 그린다)', (tester) async {
    final c = await show(tester);
    await pumpLayer(tester, notices: c, settings: const PetSettings(enabled: false));
    c.show(AppNotice(id: 'n1', title: '정리 가능'));
    await settle(tester);
    expect(notice, findsNothing);
    expect(c.current?.id, 'n1', reason: '알림은 목록에 남는다');
  });
}
