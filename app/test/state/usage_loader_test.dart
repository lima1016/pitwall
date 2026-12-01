// 프로젝트마다 사용량을 불러오는 상태 (웹 useUsages와 같은 규칙, DESIGN.md 8.1 "M5.4 대시보드").

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/client.dart';
import 'package:pitwall_app/api/usage.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/state/usage_loader.dart';

ProjectUsage u(double c) => ProjectUsage(totalCostUsd: c, byModel: const [], sessions: const []);

void main() {
  test('프로젝트마다 한 번씩 부르고, 오기 전에는 불러오는 중', () async {
    final pending = <String, Completer<ProjectUsage>>{};
    final calls = <String>[];
    final l = UsageLoader((id) {
      calls.add(id);
      return (pending[id] = Completer()).future;
    });
    addTearDown(l.dispose);
    l.load(['a', 'b']);
    expect(calls, ['a', 'b']);
    expect(l.of('a'), isA<UsageLoading>());
    pending['a']!.complete(u(2));
    await Future<void>.delayed(Duration.zero);
    expect((l.of('a') as UsageLoaded).usage.totalCostUsd, 2);
    expect(l.of('b'), isA<UsageLoading>());
  });

  test('같은 id 목록이면 다시 부르지 않고, 바뀌면 다시 부른다', () {
    final calls = <String>[];
    final l = UsageLoader((id) {
      calls.add(id);
      return Completer<ProjectUsage>().future;
    });
    addTearDown(l.dispose);
    l.load(['a']);
    l.load(['a']);
    expect(calls, ['a']);
    l.load(['a', 'b']);
    expect(calls, ['a', 'a', 'b']);
  });

  test('id 목록이 같아도 연결 번호(epoch)가 바뀌면 다시 부른다 (다시 연결)', () {
    final calls = <String>[];
    final l = UsageLoader((id) {
      calls.add(id);
      return Completer<ProjectUsage>().future;
    });
    addTearDown(l.dispose);
    l.load(['a'], epoch: 1);
    l.load(['a'], epoch: 1);
    expect(calls, ['a']);
    l.load(['a'], epoch: 2);
    expect(calls, ['a', 'a']);
  });

  test('reload 뒤에 늦게 온 옛 응답은 버린다', () async {
    final all = <Completer<ProjectUsage>>[];
    final l = UsageLoader((id) {
      final c = Completer<ProjectUsage>();
      all.add(c);
      return c.future;
    });
    addTearDown(l.dispose);
    l.load(['a']);
    l.reload();
    expect(all, hasLength(2));
    all[1].complete(u(9));
    await Future<void>.delayed(Duration.zero);
    all[0].complete(u(1));
    await Future<void>.delayed(Duration.zero);
    expect((l.of('a') as UsageLoaded).usage.totalCostUsd, 9);
  });

  test('실패: ApiException은 서버 문구, 그 밖은 고정 문구', () async {
    final l = UsageLoader((id) async {
      if (id == 'a') throw const ApiException(422, 'git failed');
      if (id == 'b') throw const ApiException(500);
      if (id == 'c') throw StateError('not connected');
      throw Exception('socket secret-token');
    });
    addTearDown(l.dispose);
    l.load(['a', 'b', 'c', 'd']);
    await Future<void>.delayed(Duration.zero);
    expect((l.of('a') as UsageFailed).message, 'git failed');
    expect((l.of('b') as UsageFailed).message, 'HTTP 500');
    expect((l.of('c') as UsageFailed).message, ko.notConnected);
    // 예외 문자열을 그대로 보이지 않는다
    expect((l.of('d') as UsageFailed).message, ko.reasonUnreachable);
  });

  test('dispose 뒤에 온 응답은 무시한다', () async {
    final c = Completer<ProjectUsage>();
    final l = UsageLoader((_) => c.future);
    l.load(['a']);
    l.dispose();
    c.complete(u(1));
    await Future<void>.delayed(Duration.zero);
  });
}
