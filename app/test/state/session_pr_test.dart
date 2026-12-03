// PR/MR 칸 상태: 탭을 열 때(1분 안이면 묻지 않음)·↻만 묻고, 만들기는 한 번만 (DESIGN.md 9장 M6.5-3).

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/client.dart';
import 'package:pitwall_app/api/pr_types.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/state/session_pr.dart';

import '../widget_test.dart' show session;

/// 부른 횟수를 세는 가짜 백엔드. [next]로 응답을, [fail]로 오류를 정한다.
class FakePr implements PrBackend {
  @override
  bool ready = true;
  int loads = 0;
  final creates = <(String, String, String, bool)>[];
  final inputs = <String>[];
  SessionPr next = const SessionPr(forge: null);
  Object? fail;
  Object? createFail;
  Completer<SessionPr>? hold;
  String logText = 'boom';

  @override
  Future<SessionPr> load(Session s) async {
    loads++;
    if (hold != null) return hold!.future;
    if (fail != null) throw fail!;
    return next;
  }

  @override
  Future<SessionPr> create(Session s, {required String base, required String title, required String body, required bool draft}) async {
    creates.add((base, title, body, draft));
    if (createFail != null) throw createFail!;
    return next;
  }

  @override
  Future<String> log(Session s, String job) async => logText;

  @override
  bool input(Session s, String data) {
    inputs.add(data);
    return true;
  }
}

void main() {
  final s = session('aaaa1111', tag: 'tttt1111');

  test('1분 안에 같은 탭을 다시 열면 묻지 않고, ↻는 언제든 묻는다', () async {
    var now = DateTime(2026, 12, 4, 10);
    final f = FakePr()..next = const SessionPr(forge: Forge.github);
    final store = PrStore(f, now: () => now);
    store.ensure(s);
    await pumpEventQueue();
    expect(f.loads, 1);
    expect(store.entry(s.key)!.value!.forge, Forge.github);

    now = now.add(const Duration(seconds: 59));
    store.ensure(s);
    await pumpEventQueue();
    expect(f.loads, 1);

    await store.refresh(s);
    expect(f.loads, 2);

    now = now.add(const Duration(minutes: 1));
    store.ensure(s);
    await pumpEventQueue();
    expect(f.loads, 3);
  });

  test('묻는 중이면 겹쳐 묻지 않고, 연결이 없으면 묻지 않는다', () async {
    final f = FakePr()..hold = Completer();
    final store = PrStore(f);
    store.ensure(s);
    store.ensure(s);
    await store.refresh(s);
    expect(f.loads, 1);
    expect(store.entry(s.key)!.loading, isTrue);
    f.hold!.complete(const SessionPr(forge: null));
    await pumpEventQueue();
    expect(store.entry(s.key)!.loading, isFalse);

    final off = FakePr()..ready = false;
    final store2 = PrStore(off);
    store2.ensure(s);
    await pumpEventQueue();
    expect(off.loads, 0);
    expect(store2.entry(s.key), isNull);
  });

  test('묻기 실패는 오류로 남긴다(처음이면 값 없음)', () async {
    final f = FakePr()..fail = const ApiException(502, 'gh: auth');
    final store = PrStore(f);
    await store.refresh(s);
    expect(store.entry(s.key)!.error, 'gh: auth');
    expect(store.entry(s.key)!.value, isNull);
  });

  test('만들기는 한 번만 보낸다. 실패하면 문구, 결과를 모르면(504) 찾기만 다시', () async {
    final f = FakePr()..next = const SessionPr(forge: Forge.github);
    final store = PrStore(f);
    f.createFail = const ApiException(409, '! [rejected] (fetch first)');
    expect(await store.create(s, base: 'main', title: 't', body: 'b', draft: true), '! [rejected] (fetch first)');
    expect((f.creates.length, f.loads), (1, 0));

    f.createFail = const ApiException(504, 'timeout');
    expect(await store.create(s, base: 'main', title: 't', body: 'b', draft: false), 'timeout');
    await pumpEventQueue();
    expect((f.creates.length, f.loads), (2, 1));

    f.createFail = null;
    expect(await store.create(s, base: 'dev', title: 't', body: '', draft: false), isNull);
    expect(f.creates.last, ('dev', 't', '', false));
    expect(store.entry(s.key)!.value!.forge, Forge.github);
  });

  test('[세션에 보내기]: CR을 LF로 바꿔 붙여 넣고, 잠시 뒤 Enter(CR) 한 번', () async {
    final f = FakePr();
    final store = PrStore(f);
    await store.sendToSession(s, 'a\r\nb\rc');
    expect(f.inputs, ['a\nb\nc', '\r']);
  });
}
