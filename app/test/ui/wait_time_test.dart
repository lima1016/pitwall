// 대기 시간 글: 대기 중인 줄이 모두 같이 듣는 30초 시계 하나.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/ui/wait_time.dart';

Session _s(String id, Status status, {DateTime? since, DateTime? updated}) => Session(
  id: id,
  projectId: 'p1',
  workspace: r'C:\git\app',
  branch: null,
  origin: const ObservedOrigin(),
  status: status,
  currentActivity: null,
  lastPrompt: null,
  pending: null,
  stale: false,
  startedAt: null,
  updatedAt: updated,
  statusSince: since,
);

void main() {
  final t0 = DateTime.utc(2026, 12, 16, 9);

  Widget host(List<Session> sessions, DateTime Function() clock) => Directionality(
    textDirection: TextDirection.ltr,
    child: Column(
      children: [for (final s in sessions) WaitTime(session: s, clock: clock)],
    ),
  );

  testWidgets('status_since 기준. 없으면 updated_at, 대기가 아니면 그리지 않는다', (tester) async {
    final now = t0.add(const Duration(hours: 1, minutes: 5));
    await tester.pumpWidget(
      host([
        _s('a', Status.needsPermission, since: t0, updated: now),
        _s('b', Status.needsInput, updated: now.subtract(const Duration(minutes: 3))),
        _s('c', Status.working, since: t0),
      ], () => now),
    );
    expect(find.text('1시간 5분'), findsOneWidget);
    expect(find.text('3분'), findsOneWidget);
    expect(find.byType(Text), findsNWidgets(2));
    expect(WaitTime.debugListeners, 2);
    await tester.pumpWidget(const SizedBox());
    expect(WaitTime.debugListeners, 0);
    expect(WaitTime.debugRunning, isFalse);
  });

  testWidgets('시계 하나가 30초마다 모든 줄을 다시 그리고, 대기가 없으면 멈춘다', (tester) async {
    var now = t0.add(const Duration(seconds: 50));
    final sessions = [_s('a', Status.needsPermission, since: t0), _s('b', Status.needsInput, since: t0)];
    await tester.pumpWidget(host(sessions, () => now));
    expect(find.text('방금'), findsNWidgets(2));
    expect(WaitTime.debugRunning, isTrue);

    now = now.add(const Duration(seconds: 30));
    await tester.pump(const Duration(seconds: 30));
    expect(find.text('1분'), findsNWidgets(2));

    await tester.pumpWidget(host([_s('c', Status.working, since: t0)], () => now));
    expect(WaitTime.debugRunning, isFalse);
  });
}
