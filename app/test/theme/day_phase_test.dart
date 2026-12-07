// 숲 테마의 시간대: PC 시계로 새벽·낮·저녁·밤을 고르고, 경계에서 한 번만 알린다.

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/theme/day_phase.dart';

void main() {
  DateTime at(int h, [int m = 0, int day = 8]) => DateTime(2026, 12, day, h, m);

  test('시각으로 시간대를 고른다: 새벽 5–8, 낮 8–17, 저녁 17–20, 밤 20–5', () {
    expect(DayPhase.at(at(4, 59)), DayPhase.night);
    expect(DayPhase.at(at(5)), DayPhase.dawn);
    expect(DayPhase.at(at(7, 59)), DayPhase.dawn);
    expect(DayPhase.at(at(8)), DayPhase.day);
    expect(DayPhase.at(at(16, 59)), DayPhase.day);
    expect(DayPhase.at(at(17)), DayPhase.dusk);
    expect(DayPhase.at(at(19, 59)), DayPhase.dusk);
    expect(DayPhase.at(at(20)), DayPhase.night);
    expect(DayPhase.at(at(0)), DayPhase.night);
  });

  test('다음 경계: 같은 날 다음 경계, 밤이면 다음 날 새벽 5시', () {
    expect(DayPhase.nextChange(at(6, 30)), at(8));
    expect(DayPhase.nextChange(at(8)), at(17));
    expect(DayPhase.nextChange(at(18)), at(20));
    expect(DayPhase.nextChange(at(21)), at(5, 0, 9));
    expect(DayPhase.nextChange(at(3)), at(5));
  });

  testWidgets('DayClock은 경계에서 한 번 알리고, 다음 경계를 다시 건다', (tester) async {
    var now = at(16, 59);
    final clock = DayClock(now: () => now);
    var told = 0;
    clock.addListener(() => told++);
    expect(clock.phase, DayPhase.day);

    now = DateTime(2026, 12, 8, 16, 59, 59);
    await tester.pump(const Duration(seconds: 59));
    expect(told, 0);

    now = at(17);
    await tester.pump(const Duration(seconds: 1));
    expect(clock.phase, DayPhase.dusk);
    expect(told, 1);

    now = at(20);
    await tester.pump(const Duration(hours: 3));
    expect(clock.phase, DayPhase.night);
    expect(told, 2);
    clock.dispose();
  });

  testWidgets('타이머가 늦게 깨어도(절전 복귀) 그때 시각으로 고른다', (tester) async {
    var now = at(7);
    final clock = DayClock(now: () => now);
    now = at(18);
    await tester.pump(const Duration(hours: 1));
    expect(clock.phase, DayPhase.dusk);
    clock.dispose();
  });
}
