// 인박스 경과 시간 글자 (DESIGN.md M6.7 "사이드바 시간"): 표시 단위의 경계에만 자기만 다시 그린다.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/ui/common.dart';

void main() {
  test('다음 표시 경계까지 남은 시간', () {
    expect(untilNextAgoUnit(const Duration(seconds: 58)), const Duration(seconds: 1));
    expect(untilNextAgoUnit(const Duration(milliseconds: 58400)), const Duration(milliseconds: 600));
    expect(untilNextAgoUnit(const Duration(minutes: 3, seconds: 10)), const Duration(seconds: 50));
    expect(untilNextAgoUnit(const Duration(hours: 2, minutes: 45)), const Duration(minutes: 15));
    expect(untilNextAgoUnit(const Duration(days: 1, hours: 23)), const Duration(hours: 1));
    expect(untilNextAgoUnit(const Duration(seconds: -5)), const Duration(seconds: 1), reason: '시계가 어긋나도 돈다');
  });

  testWidgets('분 단위면 다음 분이 될 때까지 다시 그리지 않는다', (tester) async {
    final at = DateTime(2026, 12, 1, 9);
    var now = at.add(const Duration(minutes: 3, seconds: 10));
    var builds = 0;
    DateTime clock() {
      builds++;
      return now;
    }

    await tester.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: AgoText(at: at, clock: clock),
    ));
    expect(find.text('3분'), findsOneWidget);
    expect(builds, 1);

    now = now.add(const Duration(seconds: 49));
    await tester.pump(const Duration(seconds: 49));
    expect(builds, 1, reason: '1초마다 다시 그리지 않는다');

    now = now.add(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(builds, 2);
    expect(find.text('4분'), findsOneWidget);
  });

  testWidgets('1분 미만은 매초 바뀌고, 화면에서 빠지면 타이머가 남지 않는다', (tester) async {
    final at = DateTime(2026, 12, 1, 9);
    var now = at.add(const Duration(seconds: 58));
    await tester.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: AgoText(at: at, clock: () => now),
    ));
    expect(find.text('58초'), findsOneWidget);
    now = now.add(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('59초'), findsOneWidget);
    now = now.add(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('1분'), findsOneWidget);

    // 위젯을 치우면 타이머도 멈춘다 (남아 있으면 testWidgets가 실패한다).
    await tester.pumpWidget(const SizedBox());
  });
}
