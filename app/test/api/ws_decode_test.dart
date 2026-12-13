// `/ws` 메시지 풀기: 큰 메시지는 다른 isolate에서 풀고, 그동안 온 메시지가 앞지르지 않는다.

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/api/ws_decode.dart';

String out(String id, List<int> bytes, {bool reset = false}) =>
    jsonEncode({'type': 'pty.output', 'session_id': id, 'data': base64Encode(bytes), 'reset': reset});

String removed(String id) => jsonEncode({'type': 'session.removed', 'session_id': id});

String label(DecodedWs d) => switch (d.event) {
  PtyOutputEvent(:final sessionId) => '$sessionId:${d.bytes!.length}',
  SessionRemoved(:final sessionId) => 'removed:$sessionId',
  _ => '?',
};

void main() {
  test('큰 메시지 뒤에 줄이 밀리면 수신을 멈추고 순서대로 처리한 뒤 재개한다', () async {
    final first = Completer<DecodedWs?>();
    final got = <String>[];
    final d = OrderedWsDecoder((x) => got.add(label(x)), threshold: 100, offThread: (_) => first.future);
    var resumed = 0;
    d.onDrained = () => resumed++;
    d.add(out('s', List.filled(200, 1)));
    for (var i = 0; i < 127; i++) {
      d.add(removed('s$i'));
    }
    expect(d.congested, isTrue);
    first.complete(null);
    await pumpEventQueue();
    expect(d.congested, isFalse);
    expect(resumed, 1);
    expect(got, List.generate(127, (i) => 'removed:s$i'));
  });

  test('큰 메시지는 둘씩만 처리하고 닫은 뒤 대기 중인 해석을 시작하지 않는다', () async {
    final jobs = <Completer<DecodedWs?>>[];
    final d = OrderedWsDecoder((_) {}, threshold: 1, offThread: (_) {
      final job = Completer<DecodedWs?>();
      jobs.add(job);
      return job.future;
    });
    for (var i = 0; i < 6; i++) {
      d.add(removed('s$i'));
    }
    expect(jobs, hasLength(2));
    jobs.first.complete(null);
    await pumpEventQueue();
    expect(jobs, hasLength(3));
    d.close();
    for (final j in jobs.skip(1)) {
      j.complete(null);
    }
    await pumpEventQueue();
    expect(jobs, hasLength(3));
    expect(d.waiting, 0);
  });

  test('작은 메시지는 바로 풀어 넘기고 pty.output은 바이트까지 푼다', () {
    final got = <DecodedWs>[];
    final d = OrderedWsDecoder(got.add, offThread: (_) => fail('작은 메시지는 다른 isolate로 보내지 않는다'));
    d.add(out('s1', [1, 2, 3]));
    d.add('not json');
    expect(got.map(label), ['s1:3']);
    expect(got.single.bytes, [1, 2, 3]);
  });

  test('큰 메시지를 푸는 동안 온 메시지는 그 뒤에 차례대로 넘긴다', () async {
    final got = <String>[];
    final pending = <Completer<DecodedWs?>>[];
    final d = OrderedWsDecoder(
      (x) => got.add(label(x)),
      threshold: 100,
      offThread: (text) {
        final c = Completer<DecodedWs?>();
        pending.add(c);
        return c.future.then((_) => decodeWsMessage(text));
      },
    );
    d.add(out('s1', List.filled(200, 7), reset: true));
    d.add(out('s1', [1]));
    d.add(removed('s2'));
    d.add(out('s1', List.filled(300, 8)));
    d.add(out('s1', [1, 2]));
    expect(got, isEmpty, reason: '큰 메시지가 끝나기 전에는 아무것도 앞지르지 않는다');
    expect(d.waiting, 5);

    pending[1].complete(null); // 두 번째 큰 메시지가 먼저 끝나도 차례를 지킨다.
    await pumpEventQueue();
    expect(got, isEmpty);

    pending[0].complete(null);
    await pumpEventQueue();
    expect(got, ['s1:200', 's1:1', 'removed:s2', 's1:300', 's1:2']);
    expect(d.waiting, 0);

    d.add(out('s1', [9, 9, 9]));
    expect(got.last, 's1:3', reason: '줄이 비면 다시 바로 넘긴다');
  });

  test('다른 isolate에서 실패하면 그 메시지만 버리고 뒤는 넘긴다', () async {
    final got = <String>[];
    final d = OrderedWsDecoder((x) => got.add(label(x)), threshold: 100, offThread: (_) async => throw StateError('x'));
    d.add(out('s1', List.filled(200, 7)));
    d.add(out('s1', [1]));
    await pumpEventQueue();
    expect(got, ['s1:1']);
  });

  test('close하면 아직 푸는 중인 메시지는 넘기지 않는다', () async {
    final got = <String>[];
    final c = Completer<DecodedWs?>();
    final d = OrderedWsDecoder((x) => got.add(label(x)), threshold: 100, offThread: (_) => c.future);
    d.add(out('s1', List.filled(200, 7)));
    d.add(out('s1', [1]));
    d.close();
    c.complete(decodeWsMessage(out('s1', List.filled(200, 7))));
    await pumpEventQueue();
    d.add(out('s1', [2]));
    expect(got, isEmpty);
  });

  test('기본은 실제 isolate에서 1 MiB 화면을 푼다', () async {
    final big = List.generate(1024 * 1024, (i) => i % 251);
    final got = <DecodedWs>[];
    final d = OrderedWsDecoder(got.add);
    d.add(out('s1', big, reset: true));
    d.add(out('s1', [1]));
    expect(got, isEmpty);
    await Future.doWhile(() async {
      await Future<void>.delayed(const Duration(milliseconds: 5));
      return got.length < 2;
    }).timeout(const Duration(seconds: 10));
    expect((got[0].event as PtyOutputEvent).reset, isTrue);
    expect(got[0].bytes, big);
    expect(got[1].bytes, [1]);
  });
}
