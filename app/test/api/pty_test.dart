// web/src/api/pty.ts(PtyHub)와 같은 규칙 (DESIGN.md 9장 M5.2).

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/pty.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/diag/diag_recorder.dart';

class FakeView implements PtyView {
  final writes = <String>[];
  int resets = 0;

  /// 쓰기와 다시 그리기 크기 변경을 차례대로 (`w:글자`, `size:열x행`, `done`).
  final log = <String>[];

  @override
  void write(Uint8List data) {
    final s = utf8.decode(data, allowMalformed: true);
    writes.add(s);
    log.add('w:$s');
  }

  @override
  void reset() {
    resets++;
    writes.clear();
    log.clear();
  }

  @override
  void replaySize(int cols, int rows) => log.add('size:${cols}x$rows');

  @override
  void replayDone() => log.add('done');

  int focuses = 0;

  @override
  void focus() => focuses++;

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

/// 손으로 돌리는 시계. PtyHub의 detach 대기(5초)를 시험한다.
class FakeClock {
  DateTime now = DateTime(2026, 12, 1);
  DateTime call() => now;
  void advance(Duration d) => now = now.add(d);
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
  startedAt: null,
  updatedAt: null,
);

void main() {
  test('답이 없을 수 있는 키: 글자 없는 제어 키와 ESC 키. 글자·Enter·붙여넣기는 아니다', () {
    for (final k in ['\x7f', '\x08', '\t', '\x1b', '\x1b[A', '\x1b[3~', '\x15']) {
      expect(PtyHub.maySilent(k), isTrue, reason: jsonEncode(k));
    }
    for (final k in ['', 'a', '가', '\r', '\x7fa', '\x1b[200~x\x1b[201~']) {
      expect(PtyHub.maySilent(k), isFalse, reason: jsonEncode(k));
    }
  });

  test('복원 데이터가 바이트 상한을 초과해도 화면 초기화는 잊지 않는다', () {
    final hub = PtyHub(maxPendingBytes: 4);
    hub.connected(Wire().send);
    final view = FakeView();
    hub.subscribe('tag-1', view);
    hub.handleOutput('tag-1', b64('old'));
    hub.handleOutput('claude-1', b64('12345'), reset: true);
    hub.handleOutput('claude-1', b64('new'));
    hub.noteSession(owned('claude-1', 'tag-1'));
    expect(view.resets, 1);
    expect(view.text, 'new');
  });

  test('빈 출력은 쌓이지 않고 초기화와 크기만 있는 복원은 유지한다', () {
    final hub = PtyHub();
    final view = FakeView();
    hub.subscribe('t1', view);
    hub.handleOutput('t1', b64('old'));
    hub.handleOutputBytes('t1', Uint8List(0), reset: true);
    for (var i = 0; i < 100; i++) {
      hub.handleOutputBytes('t1', Uint8List(0));
    }
    expect(view.resets, 1);
    expect(view.log, isEmpty);
    expect(hub.bufferedChunks('t1'), 0);
    hub.handleOutputBytes('t1', Uint8List(0), sizes: [SizeMark(offset: 0, cols: 90, rows: 30)]);
    expect(view.log, ['size:90x30', 'done']);
  });

  test('화면 복구는 해당 세션 크기를 먼저 보내고 서버가 새 화면을 보낼 때까지 기존 화면을 보존한다', () {
    final hub = PtyHub();
    final wire = Wire();
    final view = FakeView();
    hub.connected(wire.send);
    hub.subscribe('t1', view);
    hub.subscribe('t2', FakeView());
    hub.resize('t1', 79, 68);
    hub.handleOutput('t1', b64('old'));
    wire.sent.clear();
    hub.refreshScreen('t1');
    expect(wire.sent, [
      {'type': 'pty.resize', 'session_id': 't1', 'cols': 79, 'rows': 68},
      {'type': 'pty.attach', 'session_id': 't1'},
    ]);
    expect(view.text, 'old');
    hub.handleOutput('t1', b64('restored'), reset: true);
    expect(view.text, 'restored');
    expect(view.resets, 1);
    wire.sent.clear();
    hub.refreshScreen('missing');
    hub.disconnected();
    hub.refreshScreen('t1');
    expect(wire.sent, isEmpty);
  });

  test('전달 대기량이 높을 때 입력을 늦추고 비워지거나 구독이 끝나면 해제한다', () {
    final tasks = <void Function()>[];
    final changes = <bool>[];
    final hub = PtyHub(defer: tasks.add, onPressure: changes.add);
    final stop = hub.subscribe('t', FakeView());
    final block = Uint8List(64 * 1024);
    for (var i = 0; i < 32; i++) {
      hub.handleOutputBytes('t', block);
    }
    expect(changes, [true]);
    while (tasks.isNotEmpty) {
      tasks.removeAt(0)();
    }
    expect(changes, [true, false]);
    for (var i = 0; i < 32; i++) {
      hub.handleOutputBytes('t', block);
    }
    stop();
    expect(changes, [true, false, true, false]);
  });

  test('붙어 있는 터미널 화면 수를 센다 (뗀 것은 빼고)', () {
    final hub = PtyHub();
    expect(hub.liveViews, 0);
    final a = hub.subscribe('t1', FakeView());
    hub.subscribe('t1', FakeView());
    hub.subscribe('t2', FakeView());
    expect(hub.liveViews, 3);
    a();
    expect(hub.liveViews, 2);
  });

  test('화면이 남아 있는 동안은 pty.attach를 다시 보내지 않는다', () {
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

  test('화면이 모두 떨어졌다 다시 열면 pty.attach를 다시 보내고 보관 출력은 그리지 않는다 (서버가 그려 둔 화면을 받는다)', () {
    final hub = PtyHub();
    final wire = Wire();
    hub.connected(wire.send);
    final unsub = hub.subscribe('t1', FakeView());
    hub.resize('t1', 100, 30);
    hub.handleOutput('t1', b64('old tail'));
    unsub();
    final v = FakeView();
    hub.subscribe('t1', v);
    expect(wire.ofType('pty.attach').length, 2);
    expect(wire.sent.last, {'type': 'pty.resize', 'session_id': 't1', 'cols': 100, 'rows': 30});
    expect(v.text, '');
    hub.handleOutput('t1', b64('all history'), reset: true, sizes: [const SizeMark(offset: 0, cols: 100, rows: 30)]);
    expect(v.text, 'all history');
  });

  test('연결이 없을 때 다시 열면 보관 출력을 다시 그린다', () {
    final hub = PtyHub();
    final wire = Wire();
    hub.connected(wire.send);
    final unsub = hub.subscribe('t1', FakeView());
    hub.handleOutput('t1', b64('kept'));
    unsub();
    hub.disconnected();
    final v = FakeView();
    hub.subscribe('t1', v);
    expect(v.text, 'kept');
  });

  test('연결 전에 붙은 터미널은 연결될 때 attach한다', () {
    final hub = PtyHub();
    final wire = Wire();
    hub.subscribe('t1', FakeView());
    expect(wire.sent, isEmpty);
    hub.connected(wire.send);
    expect(wire.ofType('pty.attach').length, 1);
  });

  test('출력은 base64를 풀어 tag 터미널에 그리고, 보관했다가 화면을 하나 더 열면 다시 그린다', () {
    final hub = PtyHub();
    hub.connected(Wire().send);
    final v1 = FakeView();
    hub.subscribe('t1', v1);
    hub.handleOutput('t1', b64('hello '));
    hub.handleOutput('t1', b64('world'));
    expect(v1.text, 'hello world');
    final v2 = FakeView();
    hub.subscribe('t1', v2);
    expect(v2.text, 'hello world');
  });

  group('크기 기록 (DESIGN.md 4.5): 다시 그릴 때 그때 크기로 그린다', () {
    const sizes = [SizeMark(offset: 0, cols: 120, rows: 30), SizeMark(offset: 4, cols: 120, rows: 41)];

    test('sizes가 붙은 출력(그려 둔 화면)은 구간마다 그 크기로 그리고 끝을 알린다', () {
      final hub = PtyHub();
      hub.connected(Wire().send);
      final v = FakeView();
      hub.subscribe('t1', v);
      hub.handleOutput('t1', b64('aaaabb'), sizes: sizes);
      expect(v.log, ['size:120x30', 'w:aaaa', 'size:120x41', 'w:bb', 'done']);
    });

    test('실시간 출력은 크기를 바꾸지 않고 쓰기만 한다', () {
      final hub = PtyHub();
      hub.connected(Wire().send);
      final v = FakeView();
      hub.subscribe('t1', v);
      hub.handleOutput('t1', b64('live'));
      expect(v.log, ['w:live']);
    });

    test('화면을 하나 더 열면 보관 출력의 크기와 그 뒤 자기가 보낸 resize 지점을 따라 다시 그린다', () {
      final hub = PtyHub();
      final wire = Wire();
      hub.connected(wire.send);
      final v1 = FakeView();
      hub.subscribe('t1', v1);
      hub.handleOutput('t1', b64('aaaabb'), sizes: sizes);
      hub.handleOutput('t1', b64('cc'));
      hub.resize('t1', 100, 50);
      hub.handleOutput('t1', b64('dd'));
      expect(v1.log.last, 'w:dd', reason: '보고 있는 화면에는 자기 resize를 다시 적용하지 않는다');
      expect(v1.log.where((e) => e == 'size:100x50'), isEmpty);

      final v2 = FakeView();
      hub.subscribe('t1', v2);
      expect(v2.log, ['size:120x30', 'w:aaaa', 'size:120x41', 'w:bbcc', 'size:100x50', 'w:dd', 'done']);
      expect(wire.ofType('pty.resize').length, 1, reason: '다시 그리기는 서버에 크기를 보내지 않는다');
    });

    test('보관 출력이 넘쳐 앞이 잘려도 맨 앞 시점의 크기로 시작한다', () {
      final hub = PtyHub(maxBuffer: 4);
      hub.connected(Wire().send);
      hub.subscribe('t1', FakeView());
      hub.handleOutput('t1', b64('aaaabb'), sizes: sizes);
      hub.resize('t1', 90, 20);
      hub.handleOutput('t1', b64('cccc'));
      final v = FakeView();
      hub.subscribe('t1', v);
      expect(v.log, ['size:90x20', 'w:cccc', 'done']);
    });

    test('조각이 많아도 크기 구간마다 이어 붙여 다시 그린다 (연이은 크기는 마지막 것만)', () {
      final hub = PtyHub(sliceBytes: 1 << 20);
      hub.connected(Wire().send);
      hub.subscribe('t1', FakeView());
      hub.handleOutput('t1', b64('a'), sizes: [const SizeMark(offset: 0, cols: 80, rows: 24)]);
      for (var i = 0; i < 1999; i++) {
        hub.handleOutput('t1', b64('a'));
      }
      hub.resize('t1', 100, 40);
      for (var i = 0; i < 2000; i++) {
        hub.handleOutput('t1', b64('b'));
      }
      hub.resize('t1', 90, 30);
      hub.resize('t1', 70, 20);
      for (var i = 0; i < 500; i++) {
        hub.handleOutput('t1', b64('c'));
      }
      final v = FakeView();
      hub.subscribe('t1', v);
      expect(v.log, [
        'size:80x24',
        'w:${'a' * 2000}',
        'size:100x40',
        'w:${'b' * 2000}',
        'size:70x20',
        'w:${'c' * 500}',
        'done',
      ]);
    });

    test('작은 조각이 많이 넘쳐도 maxBuffer만큼 마지막 출력을 남긴다', () {
      final hub = PtyHub(maxBuffer: 100);
      hub.connected(Wire().send);
      hub.subscribe('t1', FakeView());
      for (var i = 0; i < 1000; i++) {
        hub.handleOutput('t1', b64(String.fromCharCode(48 + i % 10)));
      }
      expect(hub.bufferedBytes('t1'), 100);
      final v = FakeView();
      hub.subscribe('t1', v);
      expect(v.text, '0123456789' * 10);
    });

    test('크기 표시가 없는 서버(예전 버전)면 예전처럼 쓰기만 한다', () {
      final hub = PtyHub();
      hub.connected(Wire().send);
      final v1 = FakeView();
      hub.subscribe('t1', v1);
      hub.handleOutput('t1', b64('old'));
      final v2 = FakeView();
      hub.subscribe('t1', v2);
      expect(v2.log, ['w:old']);
    });

    test('모르는 id로 온 그려 둔 화면도 크기 표시를 잃지 않는다', () {
      final hub = PtyHub();
      hub.connected(Wire().send);
      final v = FakeView();
      hub.subscribe('t1', v);
      hub.handleOutput('s1', b64('aaaabb'), sizes: sizes);
      hub.noteSession(owned('s1', 't1'));
      expect(v.log, ['size:120x30', 'w:aaaa', 'size:120x41', 'w:bb', 'done']);
    });

    test('pty.output의 sizes를 읽는다. 이상한 값은 건너뛴다', () {
      final e = BoardEvent.parse(
        jsonEncode({
          'type': 'pty.output',
          'session_id': 's1',
          'data': b64('x'),
          'sizes': [
            {'offset': 0, 'cols': 80, 'rows': 24},
            {'offset': 'x'},
            {'offset': 1, 'cols': 0, 'rows': 5},
          ],
        }),
      );
      expect((e! as PtyOutputEvent).sizes, [const SizeMark(offset: 0, cols: 80, rows: 24)]);
      final live = BoardEvent.parse(jsonEncode({'type': 'pty.output', 'session_id': 's1', 'data': b64('x')}));
      expect((live! as PtyOutputEvent).sizes, isEmpty);
    });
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

  testWidgets('진단 기록 중이면 시작한 세션의 첫 출력과 첫 hook(id가 claude id로 바뀜)을 알린다', (tester) async {
    addTearDown(diag.stop);
    final hub = PtyHub();
    hub.connected(Wire().send);
    diag.start(const DiagEnv(appVersion: 't', os: 't', locale: 't', dpr: 1));
    diag.launchEnd(diag.launchBegin(), 'tag-1');
    hub.handleOutput('tag-1', b64('hi'));
    hub.noteSession(owned('tag-1', 'tag-1')); // 아직 hook 전
    expect(diag.launching, isTrue);
    hub.noteSession(owned('claude-1', 'tag-1'));
    expect(diag.launching, isFalse);
    final l = diag.stop()!.launches.single;
    expect(l.outMs, isNotNull);
    expect(l.hookMs, isNotNull);
  });

  test('reset 출력은 화면과 보관 출력을 지우고 새 data부터 그린다', () {
    final hub = PtyHub();
    hub.connected(Wire().send);
    final v = FakeView();
    hub.subscribe('tag-1', v);
    hub.noteSession(owned('claude-1', 'tag-1'));
    hub.handleOutput('claude-1', b64('old'));
    hub.handleOutput('claude-1', b64('SNAP'), reset: true);
    expect(v.resets, 1);
    expect(v.text, 'SNAP');
    final late = FakeView();
    hub.subscribe('tag-1', late);
    expect(late.text, 'SNAP');
  });

  test('모르는 id의 reset 출력은 잡아 둔 것을 버리고, 흘려보낼 때 화면을 지운다', () {
    final hub = PtyHub();
    hub.connected(Wire().send);
    final v = FakeView();
    hub.subscribe('tag-1', v);
    hub.handleOutput('tag-1', b64('before '));
    hub.handleOutput('claude-1', b64('early'));
    hub.handleOutput('claude-1', b64('SNAP'), reset: true);
    hub.noteSession(owned('claude-1', 'tag-1'));
    expect(v.resets, 1);
    expect(v.text, 'SNAP');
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

  test('잡아 두는 출력은 maxPendingBytes 바이트까지 (개수 상한 안이어도)', () {
    final hub = PtyHub(maxPendingBytes: 5);
    hub.connected(Wire().send);
    final v = FakeView();
    hub.subscribe('tag-1', v);
    for (final s in ['abc', 'de', 'fgh']) {
      hub.handleOutput('claude-1', b64(s));
    }
    hub.noteSession(owned('claude-1', 'tag-1'));
    expect(v.text, 'abcde');
  });

  test('흘려보내거나 잊은 출력은 바이트 상한에서 빠진다', () {
    final hub = PtyHub(maxPendingBytes: 4);
    hub.connected(Wire().send);
    final v = FakeView();
    hub.subscribe('tag-1', v);
    hub.handleOutput('claude-1', b64('abcd'));
    hub.forgetSession('claude-1');
    hub.handleOutput('claude-2', b64('wxyz'));
    hub.noteSession(owned('claude-2', 'tag-1'));
    expect(v.text, 'wxyz');
  });

  test('보관 출력은 maxBuffer 바이트를 넘으면 오래된 조각부터 버린다 (마지막 조각은 남는다)', () {
    final hub = PtyHub(maxBuffer: 10);
    hub.connected(Wire().send);
    hub.subscribe('t1', FakeView());
    hub.handleOutput('t1', b64('12345'));
    hub.handleOutput('t1', b64('67890'));
    hub.handleOutput('t1', b64('abc'));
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
    // 서버가 그려 둔 화면이 다시 온다.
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
      {'type': 'pty.input', 'session_id': 't1', 'input_id': 1, 'data': '안녕\r'},
      {'type': 'pty.resize', 'session_id': 't1', 'cols': 80, 'rows': 24},
    ]);
  });

  test('거절된 Enter와 Esc는 이전에 작성 중이던 글을 지우지 않는다', () {
    final hub = PtyHub()..connected((_) => true);
    hub.input('t', '본문');
    hub.input('t', '\r');
    hub.handleInputFailed('t', inputId: 2);
    expect(hub.lineDirty('t'), isTrue);
    hub.input('t', '\x1b');
    hub.input('t', '\x1b');
    hub.handleInputFailed('t', inputId: 3);
    expect(hub.lineDirty('t'), isTrue);
  });

  test('연결이 닫혀 보내지 못한 키는 작성 중인 글을 바꾸지 않는다', () {
    final hub = PtyHub();
    expect(hub.input('t', 'x'), isFalse);
    expect(hub.lineDirty('t'), isFalse);
    hub.connected((_) => true);
    hub.input('t', 'y');
    hub.connected((_) => false);
    expect(hub.input('t', '\r'), isFalse);
    expect(hub.lineDirty('t'), isTrue);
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

  test('pty.input_failed: 버린 입력을 화면을 새로 받을 때(reset)까지 기억한다', () {
    var changes = 0;
    final hub = PtyHub(onInputLost: () => changes++);
    hub.connected(Wire().send);
    hub.subscribe('tag-1', FakeView());
    hub.noteSession(owned('claude-1', 'tag-1'));
    expect(hub.inputLost('tag-1'), isFalse);

    hub.handleInputFailed('tag-1');
    hub.handleInputFailed('tag-1');
    expect(hub.inputLost('tag-1'), isTrue);
    expect(changes, 1, reason: '같은 터미널은 한 번만 알린다');

    hub.handleOutput('claude-1', b64('x'));
    expect(hub.inputLost('tag-1'), isTrue, reason: '살아 있는 프로세스의 출력으로는 지우지 않는다');
    hub.handleOutput('claude-1', b64('screen'), reset: true);
    expect(hub.inputLost('tag-1'), isFalse);
    expect(changes, 2);

    hub.handleInputFailed('claude-1');
    expect(hub.inputLost('tag-1'), isTrue, reason: 'claude id로 와도 tag로 찾는다');
    hub.connected(Wire().send);
    expect(hub.inputLost('tag-1'), isFalse, reason: '다시 연결하면 지운다');
  });

  group('detach (DESIGN.md M6.7 오래 켜 두기)', () {
    const wait = Duration(seconds: 5);

    test('화면이 모두 떨어진 지 5초가 지난 tag는 다음 출력 때 pty.detach를 보내고 보관 출력을 버린다', () {
      final clock = FakeClock();
      final hub = PtyHub(clock: clock.call);
      final wire = Wire();
      hub.connected(wire.send);
      final unsub = hub.subscribe('t1', FakeView());
      hub.handleOutput('t1', b64('hello'));
      unsub();
      clock.advance(const Duration(seconds: 4));
      hub.handleOutput('t1', b64(' still'));
      expect(wire.ofType('pty.detach'), isEmpty, reason: '5초 전에는 떼지 않는다');
      expect(hub.bufferedBytes('t1'), 11);

      clock.advance(const Duration(seconds: 1));
      hub.handleOutput('t1', b64(' late'));
      expect(wire.ofType('pty.detach'), [
        {'type': 'pty.detach', 'session_id': 't1'},
      ]);
      expect(hub.bufferedBytes('t1'), 0, reason: '늦게 온 출력도 버린다');
      expect(hub.entryCount, 0);
      // 잡아 두지도 않는다: id를 배워도 흘려보낼 것이 없다.
      final v = FakeView();
      hub.subscribe('t1', v);
      hub.noteSession(owned('claude-1', 't1'));
      expect(v.text, '');
    });

    test('5초 안에 다시 붙으면 detach하지 않고 다시 attach해서 그려 둔 화면을 받는다', () {
      final clock = FakeClock();
      final hub = PtyHub(clock: clock.call);
      final wire = Wire();
      hub.connected(wire.send);
      final unsub = hub.subscribe('t1', FakeView());
      hub.handleOutput('t1', b64('kept'));
      unsub();
      clock.advance(const Duration(seconds: 3));
      final v = FakeView();
      hub.subscribe('t1', v);
      hub.handleOutput('t1', b64('kept'), reset: true);
      clock.advance(const Duration(minutes: 1));
      hub.handleOutput('t1', b64('!'));
      expect(wire.ofType('pty.detach'), isEmpty);
      expect(wire.ofType('pty.attach').length, 2);
      expect(v.text, 'kept!');
    });

    test('화면이 하나라도 남아 있으면 detach하지 않는다', () {
      final clock = FakeClock();
      final hub = PtyHub(clock: clock.call);
      final wire = Wire();
      hub.connected(wire.send);
      final unsub = hub.subscribe('t1', FakeView());
      hub.subscribe('t1', FakeView());
      unsub();
      clock.advance(const Duration(minutes: 1));
      hub.handleOutput('t1', b64('x'));
      expect(wire.ofType('pty.detach'), isEmpty);
    });

    test('다른 터미널을 열 때도 오래 쉰 터미널을 정리한다 (출력이 없어도)', () {
      final clock = FakeClock();
      final hub = PtyHub(clock: clock.call);
      final wire = Wire();
      hub.connected(wire.send);
      hub.subscribe('quiet', FakeView())();
      clock.advance(wait);
      hub.subscribe('other', FakeView());
      expect(wire.ofType('pty.detach'), [
        {'type': 'pty.detach', 'session_id': 'quiet'},
      ]);
      expect(hub.entryCount, 1);
    });

    test('detach 뒤 다시 보면 새로 attach하고 서버가 그려 둔 화면으로 복원한다', () {
      final clock = FakeClock();
      final hub = PtyHub(clock: clock.call);
      final wire = Wire();
      hub.connected(wire.send);
      hub.noteSession(owned('claude-1', 't1'));
      hub.subscribe('t1', FakeView())();
      clock.advance(wait);
      hub.handleOutput('claude-1', b64('late'));
      expect(hub.entryCount, 0);

      final v = FakeView();
      hub.subscribe('t1', v);
      expect(wire.ofType('pty.attach').length, 2);
      expect(v.text, '', reason: '늦게 온 출력은 그리지 않는다');
      hub.handleOutput('claude-1', b64('ring buffer'));
      expect(v.text, 'ring buffer');
    });

    test('연결이 바뀌면 화면 없는 터미널은 detach 없이 버린다 (새 연결에서는 attach한 적이 없다)', () {
      final clock = FakeClock();
      final hub = PtyHub(clock: clock.call);
      final w1 = Wire();
      hub.connected(w1.send);
      hub.subscribe('t1', FakeView())();
      final w2 = Wire();
      hub.connected(w2.send);
      clock.advance(wait);
      hub.handleOutput('t1', b64('x'));
      expect(w1.ofType('pty.detach'), isEmpty);
      expect(w2.sent, isEmpty);
      expect(hub.entryCount, 0);
    });

    test('연결이 끊긴 동안 시간이 다 되면 보내지 않고 항목만 버린다', () {
      final clock = FakeClock();
      final hub = PtyHub(clock: clock.call);
      final wire = Wire();
      hub.connected(wire.send);
      hub.subscribe('t1', FakeView())();
      hub.disconnected();
      clock.advance(wait);
      hub.subscribe('t2', FakeView());
      expect(wire.ofType('pty.detach'), isEmpty);
      expect(hub.entryCount, 1);
    });

    test('터미널을 붙였다 떼기를 오래 반복해도 항목·보관 바이트가 남지 않고 attach마다 detach가 한 번', () {
      final clock = FakeClock();
      final hub = PtyHub(clock: clock.call);
      final wire = Wire();
      hub.connected(wire.send);
      for (var i = 0; i < 200; i++) {
        final tag = 'tag-${i % 20}';
        final unsub = hub.subscribe(tag, FakeView());
        hub.handleOutput(tag, b64('x' * 1000));
        unsub();
        clock.advance(Duration(seconds: i % 3 == 0 ? 6 : 1));
      }
      clock.advance(wait);
      hub.handleOutput('nobody', b64('tick'));
      expect(hub.entryCount, 0);
      expect(wire.ofType('pty.detach').length, wire.ofType('pty.attach').length);
    });
  });

  group('창이 숨은 지 오래되면 모두 뗀다 (사용자 결정 2026-12-19)', () {
    const after = Duration(seconds: 60);

    testWidgets('60초 전에 다시 보이면 아무것도 떼지 않는다', (tester) async {
      final hub = PtyHub(hiddenDetachAfter: after);
      final wire = Wire();
      hub.connected(wire.send);
      final view = FakeView();
      hub.subscribe('t1', view);
      hub.setHidden(true);
      await tester.pump(after - const Duration(seconds: 1));
      hub.setHidden(false);
      await tester.pump(after * 2);
      expect(wire.ofType('pty.detach'), isEmpty);
      expect(wire.ofType('pty.attach'), hasLength(1));
      expect(view.resets, 0);
      hub.handleOutput('t1', b64('a'));
      expect(view.text, 'a');
    });

    testWidgets('숨은 채로 60초가 지나면 모두 detach하고 해석하지 않는다', (tester) async {
      final hub = PtyHub(hiddenDetachAfter: after);
      final wire = Wire();
      hub.connected(wire.send);
      final a = FakeView(), b = FakeView();
      hub.subscribe('t1', a);
      hub.subscribe('t2', b);
      hub.handleOutput('t1', b64('old'));
      hub.setHidden(true);
      hub.setHidden(true); // 같은 상태가 다시 와도 타이머를 새로 걸지 않는다.
      await tester.pump(after);
      expect(wire.ofType('pty.detach'), [
        {'type': 'pty.detach', 'session_id': 't1'},
        {'type': 'pty.detach', 'session_id': 't2'},
      ]);
      expect(a.resets, 1, reason: '숨은 동안 화면을 비운다');
      expect(hub.bufferedBytes('t1'), 0);
      // 서버가 detach를 받기 전에 보낸 출력도 그리지 않는다.
      hub.handleOutput('t1', b64('late'));
      await tester.pump(after);
      expect(a.writes, isEmpty);
      expect(wire.ofType('pty.attach'), hasLength(2), reason: '숨은 동안 다시 붙이지 않는다');
    });

    testWidgets('뒤 박자로 모아 둔 출력도 버리고, 뗀 뒤에는 타이머가 남지 않는다', (tester) async {
      final hub = PtyHub(hiddenDetachAfter: after, outputInterval: const Duration(milliseconds: 40));
      hub.connected(Wire().send);
      final view = FakeView();
      hub.subscribe('t1', view);
      hub
        ..setForeground(false)
        ..setHidden(true);
      await tester.pump(after - const Duration(milliseconds: 100));
      hub.handleOutput('t1', b64('held'));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(hub.backgroundOutputInterval * 2);
      expect(view.writes, isEmpty);
      expect(hub.queuedChunks('t1'), 0);
      // testWidgets는 끝날 때 남은 타이머가 있으면 실패한다.
    });

    testWidgets('다시 보이면 화면이 남은 터미널만 attach하고 reset으로 다시 그린다', (tester) async {
      final hub = PtyHub(hiddenDetachAfter: after);
      final wire = Wire();
      hub.connected(wire.send);
      final shown = FakeView();
      hub.subscribe('t1', shown);
      hub.resize('t1', 80, 24);
      // 숨은 탭: 화면을 비우라는 요청을 받으면 스스로 구독을 뗀다(TerminalRelay가 숨었을 때와 같다).
      late final void Function() unsub;
      final kept = _DropOnReset(() => unsub());
      unsub = hub.subscribe('t2', kept);
      hub.setHidden(true);
      await tester.pump(after);
      wire.sent.clear();

      hub.setHidden(false);
      expect(wire.sent, [
        {'type': 'pty.attach', 'session_id': 't1'},
        {'type': 'pty.resize', 'session_id': 't1', 'cols': 80, 'rows': 24},
      ]);
      hub.handleOutput('t1', b64('screen'), reset: true);
      expect(shown.text, 'screen');
      hub.handleOutput('t1', b64('!'));
      expect(shown.text, 'screen!');
      expect(hub.input('t1', 'x'), isTrue);
      hub.focus('t1');
      expect(shown.focuses, 1);

      // 숨은 탭은 다시 열 때 새로 붙는다.
      hub.subscribe('t2', FakeView());
      expect(wire.ofType('pty.attach').last, {'type': 'pty.attach', 'session_id': 't2'});
    });

    testWidgets('뗀 동안 연 화면은 다시 보일 때 attach한다', (tester) async {
      final hub = PtyHub(hiddenDetachAfter: after);
      final wire = Wire();
      hub.connected(wire.send);
      final view = FakeView();
      hub.subscribe('t1', view);
      hub.setHidden(true);
      await tester.pump(after);
      final unsub = hub.subscribe('t1', view);
      hub.subscribe('t3', FakeView());
      expect(wire.ofType('pty.attach'), hasLength(1), reason: '숨은 동안에는 attach하지 않는다');
      unsub();
      hub.setHidden(false);
      expect(wire.ofType('pty.attach').skip(1), [
        {'type': 'pty.attach', 'session_id': 't3'},
      ]);
    });

    testWidgets('59초에 돌아왔다 다시 숨으면 60초를 처음부터 다시 잰다', (tester) async {
      final hub = PtyHub(hiddenDetachAfter: after);
      final wire = Wire();
      hub.connected(wire.send);
      hub.subscribe('t1', FakeView());
      hub.setHidden(true);
      await tester.pump(after - const Duration(seconds: 1));
      hub
        ..setHidden(false)
        ..setHidden(true);
      await tester.pump(after - const Duration(seconds: 1));
      expect(wire.ofType('pty.detach'), isEmpty);
      await tester.pump(const Duration(seconds: 1));
      expect(wire.ofType('pty.detach'), hasLength(1));
    });

    testWidgets('뗀 동안 다시 연결되면 attach하지 않고, 다시 보일 때 새 연결로 attach한다', (tester) async {
      final hub = PtyHub(hiddenDetachAfter: after);
      final first = Wire();
      hub.connected(first.send);
      final view = FakeView();
      hub.subscribe('t1', view);
      hub.setHidden(true);
      await tester.pump(after);
      hub.disconnected();
      final second = Wire();
      hub.connected(second.send);
      expect(second.sent, isEmpty);
      hub.resize('t1', 100, 30);
      expect(second.sent, isEmpty, reason: '뗀 동안은 크기도 보내지 않는다');
      hub.setHidden(false);
      expect(second.sent, [
        {'type': 'pty.attach', 'session_id': 't1'},
        {'type': 'pty.resize', 'session_id': 't1', 'cols': 100, 'rows': 30},
      ]);
      hub.handleOutput('t1', b64('screen'), reset: true);
      expect(view.text, 'screen');
    });

    testWidgets('연결이 끊긴 채로 다시 보이면 연결될 때 attach한다', (tester) async {
      final hub = PtyHub(hiddenDetachAfter: after);
      hub.connected(Wire().send);
      final view = FakeView();
      hub.subscribe('t1', view);
      hub.setHidden(true);
      await tester.pump(after);
      hub
        ..disconnected()
        ..setHidden(false);
      final wire = Wire();
      hub.connected(wire.send);
      expect(wire.ofType('pty.attach'), [
        {'type': 'pty.attach', 'session_id': 't1'},
      ]);
      hub.handleOutput('t1', b64('back'), reset: true);
      expect(view.text, 'back');
    });

    testWidgets('뗄 때 아직 모르는 id로 잡아 둔 출력도 버린다', (tester) async {
      final hub = PtyHub(hiddenDetachAfter: after);
      hub.connected(Wire().send);
      final view = FakeView();
      hub.subscribe('tag', view);
      hub.handleOutput('claude-1', b64('pending'));
      hub.setHidden(true);
      await tester.pump(after);
      hub.setHidden(false);
      hub.noteSession(owned('claude-1', 'tag'));
      expect(view.text, isEmpty);
    });

    testWidgets('뗄 때의 화면 지우기는 진단에서 reset으로 세지 않는다', (tester) async {
      final hub = PtyHub(hiddenDetachAfter: after);
      hub.connected(Wire().send);
      hub.subscribe('t1', _DiagResetView());
      diag.start(const DiagEnv(appVersion: '0.0.0', os: 'test', locale: 'ko_KR', dpr: 1));
      hub.setHidden(true);
      await tester.pump(after);
      final s = diag.stop()!;
      expect(s.terminalResets, 0);
      expect(s.hiddenDetaches, 1);
    });

    testWidgets('dispose하면 숨은 뒤 걸어 둔 타이머가 남지 않는다', (tester) async {
      final hub = PtyHub(hiddenDetachAfter: after);
      final wire = Wire();
      hub.connected(wire.send);
      hub.subscribe('t1', FakeView());
      hub
        ..setHidden(true)
        ..dispose();
      await tester.pump(after * 2);
      expect(wire.ofType('pty.detach'), isEmpty);
    });

    testWidgets('포커스만 잃은 창(inactive)은 떼지 않는다', (tester) async {
      final hub = PtyHub(hiddenDetachAfter: after);
      final wire = Wire();
      hub.connected(wire.send);
      final view = FakeView();
      hub.subscribe('t1', view);
      hub
        ..setForeground(false)
        ..setHidden(false);
      await tester.pump(after * 2);
      expect(wire.ofType('pty.detach'), isEmpty);
      hub.handleOutput('t1', b64('a'));
      await tester.pump(const Duration(seconds: 1));
      expect(view.text, 'a');
    });
  });

  group('큰 출력은 잘라서 이벤트 루프를 돌려 가며 넘긴다 (다시 붙을 때 그려 둔 화면)', () {
    /// 손으로 돌리는 "다음 차례".
    final turns = <void Function()>[];
    void runTurn() => turns.removeAt(0)();
    void runAll() {
      while (turns.isNotEmpty) {
        runTurn();
      }
    }

    setUp(turns.clear);

    PtyHub make() => PtyHub(sliceBytes: 4, defer: turns.add);

    test('작은 출력은 바로 넘긴다', () {
      final hub = make()..connected(Wire().send);
      final view = FakeView();
      hub.subscribe('t1', view);
      hub.handleOutput('t1', b64('abc'));
      expect(view.text, 'abc');
      expect(turns, isEmpty);
    });

    test('큰 출력은 한 차례에 한 조각씩, 그 사이 온 출력은 뒤에 붙는다(순서 유지)', () {
      final hub = make()..connected(Wire().send);
      final view = FakeView();
      hub.subscribe('t1', view);
      hub.handleOutput('t1', b64('0123456789'));
      expect(view.text, '', reason: '한 번에 그리지 않는다');
      hub.handleOutput('t1', b64('ab'));
      expect(view.text, '', reason: '앞 조각보다 먼저 그리지 않는다');
      runTurn();
      expect(view.text, '0123');
      runAll();
      expect(view.text, '0123456789ab');
      expect(hub.queuedChunks('t1'), 0);
      hub.handleOutput('t1', b64('z'));
      expect(view.text, '0123456789abz', reason: '줄이 비면 다시 바로 넘긴다');
    });

    test('화면을 하나 더 열 때 보관 출력도 잘라서 넘긴다', () {
      final hub = make()..connected(Wire().send);
      hub.subscribe('t1', FakeView());
      hub.handleOutput('t1', b64('0123'));
      hub.handleOutput('t1', b64('4567'));
      runAll();
      final again = FakeView();
      hub.subscribe('t1', again);
      expect(again.text, '', reason: '보관 출력 합이 한 조각보다 크면 한 번에 그리지 않는다');
      runTurn();
      expect(again.text, '0123');
      runAll();
      expect(again.text, '01234567');
    });

    test('다시 연결되면 남은 조각을 버리고 화면을 지운다. 떼면 남은 조각을 그리지 않는다', () {
      final hub = make();
      final wire = Wire();
      hub.connected(wire.send);
      final view = FakeView();
      final unsub = hub.subscribe('t1', view);
      hub.handleOutput('t1', b64('old-old-old'));
      runTurn();
      hub.connected(wire.send);
      expect(view.resets, 1);
      runAll();
      expect(view.text, '', reason: '지우기 전 연결의 조각을 새 화면에 그리지 않는다');

      hub.handleOutput('t1', b64('new-new-new'));
      unsub();
      runAll();
      expect(view.text, '');
    });
  });

  test('출력 없이 크기만 여러 번 바꾸면 크기 표시는 마지막 하나만 남는다 (보관 출력이 쌓이지 않는다)', () {
    final hub = PtyHub();
    hub.connected(Wire().send);
    final a = FakeView();
    hub.subscribe('t1', a);
    hub.handleOutput('t1', b64('x'));
    for (var i = 0; i < 500; i++) {
      hub.resize('t1', 80 + i % 7, 24);
    }
    hub.resize('t1', 100, 30);
    expect(hub.bufferedChunks('t1'), 2, reason: '출력 하나 + 크기 표시 하나');
    final b = FakeView();
    hub.subscribe('t1', b);
    expect(b.log.where((l) => l.startsWith('size:')).toList(), ['size:100x30']);
    expect(b.text, 'x');
  });

  group('출력 박자 (2026-12-05: 출력 조각마다 그리지 않는다)', () {
    const tick = Duration(milliseconds: 40);
    test('예정된 화면 갱신과 출력을 합치고 이전 콜백은 다음 묶음을 건드리지 않는다', () async {
      final clock = FakeClock();
      final frames = <void Function()>[];
      final hub = PtyHub(
        clock: clock.call,
        outputInterval: const Duration(seconds: 1),
        windowActive: () => true,
        onFrame: frames.add,
      );
      final view = FakeView();
      hub.subscribe('t', view);
      hub.handleOutput('t', b64('a'));
      clock.advance(const Duration(milliseconds: 600));
      frames.first();
      await pumpEventQueue();
      expect(view.text, 'a');
      hub.handleOutput('t', b64('b'));
      clock.advance(const Duration(milliseconds: 600));
      frames.first();
      await pumpEventQueue();
      expect(view.text, 'a');
      frames.last();
      await pumpEventQueue();
      expect(view.text, 'ab');
    });

    testWidgets('백그라운드 출력은 한 번에 모으고 복귀 즉시 변경된 세션만 보낸다', (tester) async {
      final hub = PtyHub(outputInterval: tick, windowActive: () => true);
      hub.connected(Wire().send);
      final a = FakeView(), b = FakeView();
      hub.subscribe('t1', a);
      hub.subscribe('t2', b);
      hub.setForeground(false);
      hub.handleOutput('t1', b64('aa'));
      await tester.pump(tick * 3);
      hub.handleOutput('t1', b64('bb'));
      expect(a.writes, isEmpty);
      hub.setForeground(true);
      await tester.pump(Duration.zero);
      expect(a.writes, ['aabb']);
      expect(b.writes, isEmpty);
      await tester.pump(const Duration(seconds: 1));
      expect(a.writes, hasLength(1));
    });

    testWidgets('출력이 많아 간격이 늘어도 키 입력과 응답은 즉시 전달한다', (tester) async {
      final hub = PtyHub(outputInterval: tick, windowActive: () => true)
        ..nextOutputInterval = () => tick * 3;
      hub.connected(Wire().send);
      final a = FakeView();
      hub.subscribe('t', a);
      hub.handleOutput('t', b64('before'));
      await tester.pump(tick * 2);
      expect(a.writes, isEmpty);
      hub.input('t', 'a');
      await tester.pump(Duration.zero);
      hub.handleOutput('t', b64('a'));
      expect(a.text, 'beforea');
      await tester.pump(tick * 4);
      expect(a.text, 'beforea');
    });

    // 실제 시간으로 기다리면 느린 CI에서 잠깐 멈출 때 출력이 전달되기 전에 검사한다. 아래는 모두 가짜 시간으로 돈다.

    testWidgets('평소 출력은 모았다가 박자에 한 번에 넘긴다, 분할 칸이 여럿이어도 한 박자', (tester) async {
      final hub = PtyHub(outputInterval: tick, windowActive: () => true, clock: tester.binding.clock.now);
      hub.connected(Wire().send);
      final a = FakeView(), b = FakeView();
      hub.subscribe('t1', a);
      hub.subscribe('t2', b);
      for (final s in ['a', 'b', 'c']) {
        hub.handleOutput('t1', b64(s));
        hub.handleOutput('t2', b64(s.toUpperCase()));
      }
      expect(a.writes, isEmpty, reason: '박자 전에는 넘기지 않는다');
      expect(b.writes, isEmpty);
      await tester.pump(tick * 2);
      expect(a.writes, ['abc'], reason: '모은 것을 한 번에');
      expect(b.writes, ['ABC']);
    });

    testWidgets('늦은 응답도 동기화 시작과 첫 본문까지는 출력 박자를 기다리지 않는다', (tester) async {
      var now = DateTime(2026);
      final hub = PtyHub(outputInterval: tick, windowActive: () => true, clock: () => now);
      hub.connected(Wire().send);
      final view = FakeView();
      hub.subscribe('t1', view);
      hub.input('t1', 'a');
      now = now.add(const Duration(milliseconds: 1300));
      hub.handleOutput('t1', b64('\x1b[?2026h'));
      expect(view.writes, hasLength(1));
      hub.handleOutput('t1', b64('a\x1b[?2026l'));
      expect(view.writes, hasLength(2));
      hub.handleOutput('t1', b64('more'));
      expect(view.writes, hasLength(2));
      await tester.pump(tick * 2);
      expect(view.text, endsWith('more'));
    });

    testWidgets('터미널 자동 응답은 대기 중인 출력을 비우거나 입력 우선 처리를 켜지 않는다', (tester) async {
      final hub = PtyHub(outputInterval: tick, windowActive: () => true, clock: tester.binding.clock.now);
      hub.connected(Wire().send);
      final view = FakeView();
      hub.subscribe('t1', view);
      hub.handleOutput('t1', b64('a'));
      expect(hub.reply('t1', 'reply'), isTrue);
      hub.handleOutput('t1', b64('b'));
      expect(view.writes, isEmpty);
      await tester.pump(tick * 2);
      expect(view.text, 'ab');
    });

    testWidgets('키를 누른 터미널의 출력은 바로 넘기고, 모아 둔 것도 그때 먼저 넘긴다', (tester) async {
      final hub = PtyHub(outputInterval: tick, windowActive: () => true, clock: tester.binding.clock.now);
      hub.connected(Wire().send);
      final a = FakeView(), b = FakeView();
      hub.subscribe('t1', a);
      hub.subscribe('t2', b);
      hub.handleOutput('t1', b64('old '));
      hub.handleOutput('t2', b64('other'));
      hub.input('t1', 'x');
      await tester.pump(Duration.zero);
      expect(a.text, 'old ', reason: '입력 전에 모아 둔 출력이 먼저');
      hub.handleOutput('t1', b64('x'));
      expect(a.text, 'old x', reason: '입력 직후 출력(글자 되돌림)은 바로');
      expect(b.writes, isEmpty, reason: '다른 터미널은 그대로 박자를 기다린다');
      await tester.pump(tick * 2);
      expect(b.text, 'other');
    });

    test('PC 시각이 뒤로 가도 지난 시간은 줄지 않는다', () {
      var wall = DateTime(2026, 12, 25, 12);
      final clock = PtyHub.steadyClock(() => wall);
      final before = clock();
      wall = wall.subtract(const Duration(hours: 1));
      expect(clock().isBefore(before), isFalse);
    });

    testWidgets('창이 뒤에 있으면 더 느린 박자', (tester) async {
      const ms = Duration(milliseconds: 1);
      var active = false;
      final hub = PtyHub(
        outputInterval: tick,
        backgroundOutputInterval: tick * 4,
        windowActive: () => active,
        clock: tester.binding.clock.now,
      );
      hub.connected(Wire().send);
      final a = FakeView();
      hub.subscribe('t1', a);
      hub.handleOutput('t1', b64('bg'));
      await tester.pump(tick * 4 - ms);
      expect(a.writes, isEmpty);
      await tester.pump(ms);
      expect(a.text, 'bg');
      active = true;
      hub.handleOutput('t1', b64('!'));
      await tester.pump(tick - ms);
      expect(a.text, 'bg');
      await tester.pump(ms);
      expect(a.text, 'bg!');
    });

    testWidgets('뒤 창에서 모으다가 창이 앞으로 오면 다음 박자에 바로 넘긴다', (tester) async {
      var active = false;
      final hub = PtyHub(outputInterval: tick, backgroundOutputInterval: tick * 20, windowActive: () => active, clock: tester.binding.clock.now);
      hub.connected(Wire().send);
      final a = FakeView();
      hub.subscribe('t1', a);
      hub.handleOutput('t1', b64('bg'));
      await tester.pump(tick * 2);
      expect(a.writes, isEmpty);
      active = true;
      await tester.pump(tick * 2);
      expect(a.text, 'bg', reason: '긴 뒤 창 간격을 다 기다리지 않는다');
    });

    test('기본값(0)은 지금처럼 바로 넘긴다', () {
      final hub = PtyHub();
      hub.connected(Wire().send);
      final a = FakeView();
      hub.subscribe('t1', a);
      hub.handleOutput('t1', b64('now'));
      expect(a.text, 'now');
    });

    testWidgets('모으는 중에 화면을 지우면(reset) 모아 둔 옛 출력은 그리지 않는다', (tester) async {
      final hub = PtyHub(outputInterval: tick, windowActive: () => true, clock: tester.binding.clock.now);
      hub.connected(Wire().send);
      final a = FakeView();
      hub.subscribe('t1', a);
      hub.handleOutput('t1', b64('stale'));
      hub.handleOutput('t1', b64('fresh'), reset: true);
      await tester.pump(tick * 2);
      expect(a.text, 'fresh');
    });
  });

  test('지워진 세션의 입력 기록은 정리 두 번 뒤 잊는다 (id 교체 틈에는 남긴다)', () {
    final clock = FakeClock();
    final hub = PtyHub(clock: clock.call)..connected(Wire().send);
    void sweep() {
      clock.advance(const Duration(seconds: 2));
      hub.handleOutput('other', b64('x'));
    }

    hub.noteSession(owned('t1', 't1'));
    hub.input('t1', 'abc');
    expect(hub.lineDirty('t1'), isTrue);
    expect(hub.inputCount('t1'), 1);

    // 첫 hook으로 id가 tag → claude id로 바뀌는 틈(옛 id 지움 → 새 id)에 정리가 돌아도 남긴다.
    hub.forgetSession('t1');
    sweep();
    hub.noteSession(owned('claude-1', 't1'));
    sweep();
    sweep();
    expect(hub.lineDirty('t1'), isTrue);
    expect(hub.inputCount('t1'), 1);

    // 세션이 정말 사라지면 두 번째 정리에서 잊는다.
    hub.forgetSession('claude-1');
    sweep();
    expect(hub.inputCount('t1'), 1, reason: '한 번으로는 지우지 않는다');
    sweep();
    expect(hub.inputCount('t1'), 0);
    expect(hub.lineDirty('t1'), isFalse);
    expect(hub.tagStateCount, 0);
  });

  test('지워진 세션의 id → tag는 잊는다 (오래 켜 두어도 쌓이지 않는다)', () {
    final hub = PtyHub()..connected(Wire().send);
    for (var i = 0; i < 100; i++) {
      hub.noteSession(owned('id-$i', 'tag-$i'));
    }
    expect(hub.knownIdCount, 100);
    for (var i = 0; i < 100; i++) {
      hub.forgetSession('id-$i');
    }
    expect(hub.knownIdCount, 0);

    // 다시 받은 목록에 없는 id도 잊는다 (끊긴 사이 지워진 세션).
    hub.noteSession(owned('keep', 't1'));
    hub.noteSession(owned('gone', 't2'));
    hub.retainSessions({'keep'});
    expect(hub.knownIdCount, 1);
    final view = FakeView();
    hub.subscribe('t1', view);
    hub.handleOutput('keep', b64('still mapped'));
    expect(view.text, 'still mapped');
  });
}

/// 숨은 탭 화면: 지우라는 요청을 받으면 구독을 뗀다.
class _DropOnReset extends FakeView {
  _DropOnReset(this.drop);
  final void Function() drop;

  @override
  void reset() {
    super.reset();
    drop();
  }
}

/// 실제 칸처럼 지울 때 진단에 reset을 남긴다.
class _DiagResetView extends FakeView {
  @override
  void reset() {
    super.reset();
    diag.terminalReset();
  }
}
