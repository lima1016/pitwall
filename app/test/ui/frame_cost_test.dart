// 창 한 장 그리기 비용 (lib/ui/frame_cost.dart): raster가 무거운 PC에서만 펫 장 수를 줄인다.

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/ui/frame_cost.dart';

void main() {
  setUp(FrameCost.debugReset);
  tearDown(FrameCost.debugReset);

  void frames(int n, int ms) {
    for (var i = 0; i < n; i++) {
      FrameCost.record(Duration(milliseconds: ms));
    }
  }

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
