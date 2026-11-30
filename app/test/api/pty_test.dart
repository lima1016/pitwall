// web/src/api/pty.ts(PtyHub)와 같은 규칙 (DESIGN.md 9장 M5.2).

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/pty.dart';
import 'package:pitwall_app/api/types.dart';

class FakeView implements PtyView {
  final writes = <String>[];
  int resets = 0;

  @override
  void write(Uint8List data) => writes.add(utf8.decode(data, allowMalformed: true));

  @override
  void reset() {
    resets++;
    writes.clear();
  }

  String get text => writes.join();
}

class Wire {
  final sent = <Map<String, Object?>>[];
  bool open = true;
  bool send(Map<String, Object?> msg) {
    if (!open) return false;
    sent.add(msg);
    return true;
  }

  List<Map<String, Object?>> ofType(String type) => sent.where((m) => m['type'] == type).toList();
}

String b64(String s) => base64Encode(utf8.encode(s));

Session owned(String id, String tag) => Session(
  id: id,
  projectId: null,
  workspace: '',
  branch: null,
  origin: OwnedOrigin(tag),
  status: Status.working,
  currentActivity: null,
  lastPrompt: null,
  pending: null,
  stale: false,
  startedAt: null,
  updatedAt: null,
);

void main() {
  test('subscribe는 연결당 tag마다 pty.attach를 한 번만 보낸다', () {
    final hub = PtyHub();
    final wire = Wire();
    hub.connected(wire.send);
    final unsub = hub.subscribe('t1', FakeView());
    hub.subscribe('t1', FakeView());
    unsub();
    hub.subscribe('t1', FakeView());
    expect(wire.ofType('pty.attach'), [
      {'type': 'pty.attach', 'session_id': 't1'},
    ]);
  });

  test('연결 전에 붙은 터미널은 연결될 때 attach한다', () {
    final hub = PtyHub();
    final wire = Wire();
    hub.subscribe('t1', FakeView());
    expect(wire.sent, isEmpty);
    hub.connected(wire.send);
    expect(wire.ofType('pty.attach').length, 1);
  });

  test('출력은 base64를 풀어 tag 터미널에 그리고, 보관했다가 다시 열면 다시 그린다', () {
    final hub = PtyHub();
    hub.connected(Wire().send);
    final v1 = FakeView();
    final unsub = hub.subscribe('t1', v1);
    hub.handleOutput('t1', b64('hello '));
    hub.handleOutput('t1', b64('world'));
    expect(v1.text, 'hello world');
    unsub();
    final v2 = FakeView();
    hub.subscribe('t1', v2);
    expect(v2.text, 'hello world');
  });

  test('깨진 base64는 무시한다', () {
    final hub = PtyHub();
    hub.connected(Wire().send);
    final v = FakeView();
    hub.subscribe('t1', v);
    hub.handleOutput('t1', '!!!not base64');
    expect(v.writes, isEmpty);
  });

  test('session.upserted로 id → tag를 배운다. 그 전에 온 출력은 잡아 뒀다가 흘려보낸다', () {
    final hub = PtyHub();
    hub.connected(Wire().send);
    final v = FakeView();
    hub.subscribe('tag-1', v);
    hub.handleOutput('claude-1', b64('early '));
    expect(v.writes, isEmpty);
    hub.noteSession(owned('claude-1', 'tag-1'));
    expect(v.text, 'early ');
    hub.handleOutput('claude-1', b64('late'));
    expect(v.text, 'early late');
  });

  test('잡아 두는 출력은 maxPending개까지', () {
    final hub = PtyHub(maxPending: 2);
    hub.connected(Wire().send);
    final v = FakeView();
    hub.subscribe('tag-1', v);
    for (final s in ['a', 'b', 'c']) {
      hub.handleOutput('claude-1', b64(s));
    }
    hub.noteSession(owned('claude-1', 'tag-1'));
    expect(v.text, 'ab');
  });

  test('보관 출력은 maxBuffer 바이트를 넘으면 오래된 조각부터 버린다 (마지막 조각은 남는다)', () {
    final hub = PtyHub(maxBuffer: 10);
    hub.connected(Wire().send);
    final unsub = hub.subscribe('t1', FakeView());
    hub.handleOutput('t1', b64('12345'));
    hub.handleOutput('t1', b64('67890'));
    hub.handleOutput('t1', b64('abc'));
    unsub();
    final v = FakeView();
    hub.subscribe('t1', v);
    expect(v.text, '67890abc');
    hub.handleOutput('t1', b64('x' * 50));
    expect(hub.bufferedBytes('t1'), 50);
  });

  test('다시 연결되면 보던 터미널은 reset 후 다시 attach하고 마지막 크기를 보낸다. 안 보던 tag는 버린다', () {
    final hub = PtyHub();
    final w1 = Wire();
    hub.connected(w1.send);
    final v = FakeView();
    hub.subscribe('t1', v);
    final unsub = hub.subscribe('t2', FakeView());
    unsub();
    hub.resize('t1', 120, 40);
    hub.handleOutput('t1', b64('old'));
    hub.handleOutput('tag-x', b64('held'));

    hub.disconnected();
    expect(hub.input('t1', 'x'), isFalse, reason: '연결이 없으면 보내지 못한다');
    final w2 = Wire();
    hub.connected(w2.send);
    expect(v.resets, 1);
    expect(v.text, '');
    expect(w2.sent, [
      {'type': 'pty.attach', 'session_id': 't1'},
      {'type': 'pty.resize', 'session_id': 't1', 'cols': 120, 'rows': 40},
    ]);
    // 서버 링버퍼가 다시 온다.
    hub.handleOutput('t1', b64('restored'));
    expect(v.text, 'restored');
    // 잡아 뒀던 출력도 버렸다.
    hub.subscribe('tag-x', FakeView());
    hub.noteSession(owned('claude-x', 'tag-x'));
    expect(hub.bufferedBytes('tag-x'), 0);
  });

  test('input과 resize는 tag로 보낸다', () {
    final hub = PtyHub();
    final wire = Wire();
    hub.connected(wire.send);
    hub.subscribe('t1', FakeView());
    expect(hub.input('t1', '안녕\r'), isTrue);
    expect(hub.resize('t1', 80, 24), isTrue);
    expect(wire.sent.skip(1), [
      {'type': 'pty.input', 'session_id': 't1', 'data': '안녕\r'},
      {'type': 'pty.resize', 'session_id': 't1', 'cols': 80, 'rows': 24},
    ]);
  });

  test('attach를 못 보냈으면(소켓 닫힘) 다음 연결에서 다시 시도한다', () {
    final hub = PtyHub();
    final closed = Wire()..open = false;
    hub.connected(closed.send);
    hub.subscribe('t1', FakeView());
    final w = Wire();
    hub.connected(w.send);
    expect(w.ofType('pty.attach').length, 1);
  });
}
