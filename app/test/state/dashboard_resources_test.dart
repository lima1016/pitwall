import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/state/dashboard_resources.dart';

void main() {
  testWidgets('단발 측정은 반복하지 않고 실시간 측정만 주기적으로 갱신한다', (tester) async {
    int count = 0;
    final monitor = DashboardResources(
      read: () async {
        count++;
        return (cpu: 0.0, gpu: null);
      },
      readMemory: () async => (123, 45),
    );
    await monitor.measure();
    await tester.pump(const Duration(seconds: 20));
    expect(count, 1);
    expect(monitor.current, (cpu: 0.0, gpu: null));
    monitor.setLive(true);
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    expect(count, 3);
    expect(monitor.history.last.memory, 168);
    monitor.hide();
    await tester.pump(const Duration(seconds: 20));
    expect(count, 3);
    expect(monitor.history, isEmpty);
    monitor.dispose();
  });

  testWidgets('겹치는 요청과 화면을 떠난 뒤 도착한 응답을 무시한다', (tester) async {
    final response = Completer<Utilization>();
    var count = 0;
    final monitor = DashboardResources(
      read: () {
        count++;
        return response.future;
      },
      readMemory: () async => (0, null),
    );
    monitor.setLive(true);
    await monitor.measure();
    await tester.pump(const Duration(seconds: 10));
    expect(count, 1);
    monitor.dispose();
    response.complete((cpu: 4.5, gpu: 2.0));
    await tester.pump(const Duration(seconds: 10));
    expect(monitor.current.cpu, isNull);
    expect(count, 1);
  });
}
