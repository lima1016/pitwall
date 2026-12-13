// 창 한 장 그리기 비용 (lib/ui/frame_cost.dart): raster가 무거운 PC에서만 펫 장 수를 줄인다.

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/ui/frame_cost.dart';
import 'package:pitwall_app/settings/app_settings.dart';

void main() {
  setUp(FrameCost.debugReset);
  tearDown(FrameCost.debugReset);

  void frames(int n, int ms) {
    for (var i = 0; i < n; i++) {
      FrameCost.record(Duration(milliseconds: ms));
    }
  }

  test('그리기 부하에 따라 절전과 균형의 출력 빈도를 낮추고 부하가 풀리면 복구한다', () {
    List<int> delays() => [
      for (final mode in PerformanceMode.values) mode.outputDelay(heavy: FrameCost.heavy).inMicroseconds,
    ];
    expect(delays(), [125000, 83333, 83333]);
    frames(200, 8);
    expect(delays(), [166666, 125000, 83333]);
    frames(200, 2);
    expect(delays(), [125000, 83333, 83333]);
  });

  test('처음에는 가볍다고 본다', () {
    expect(FrameCost.heavy, isFalse);
  });

  test('가벼운 프레임만 그리면 가볍다', () {
    frames(200, 2);
    expect(FrameCost.heavy, isFalse);
  });

  test('평균이 6ms를 넘으면 무겁다 (회사 PC 8~14ms)', () {
    frames(200, 8);
    expect(FrameCost.heavy, isTrue);
  });

  test('튀는 프레임 몇 장으로는 무겁다고 하지 않는다', () {
    frames(100, 2);
    frames(3, 100);
    expect(FrameCost.heavy, isFalse);
  });

  test('무거웠다가 4~6ms 사이로 내려오면 그대로 두고, 4ms 밑으로 가야 가볍다 (오락가락하지 않게)', () {
    frames(200, 10);
    expect(FrameCost.heavy, isTrue);
    frames(300, 5);
    expect(FrameCost.heavy, isTrue);
    frames(300, 2);
    expect(FrameCost.heavy, isFalse);
  });
}
