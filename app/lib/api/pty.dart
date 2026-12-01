// owned 세션 터미널 입출력. web/src/api/pty.ts(PtyHub)를 그대로 옮긴다 (DESIGN.md 9장 M5.2).
//
// - 터미널은 owned `tag`로 구분하고, 서버에도 tag로 보낸다 (서버는 id와 tag 둘 다 받는다).
// - 연결마다 tag당 `pty.attach`를 한 번만 보낸다. 다시 attach하면 링버퍼가 또 와서
//   화면에 두 번 그려지기 때문이다 (DESIGN.md 8장, 13장).
// - 화면이 하나도 남지 않은 지 [detachAfter]가 지난 tag는 `pty.detach`를 보내고 보관 출력을 버린다.
//   안 보는 세션의 출력이 계속 오지 않게 한다. 다시 보면 새로 attach해서 서버 링버퍼로 복원한다
//   (DESIGN.md M6.7 오래 켜 두기). 타이머 없이 출력이 오거나 화면이 붙을 때 한꺼번에 정리한다:
//   출력이 오지 않는 터미널은 비용도 없고, 위젯이 사라진 뒤 남는 타이머도 없다.
// - `pty.output`의 `session_id`는 첫 hook 뒤에 tag에서 Claude session_id로 바뀐다.
//   `session.upserted`로 id → tag를 배우고, 아직 모르는 id의 출력은 잠깐 잡아 둔다.
// 입력 내용은 로그에 남기지 않는다.

import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'types.dart';

/// 터미널 하나를 그리는 쪽.
abstract interface class PtyView {
  void write(Uint8List data);

  /// 화면을 지운다. 다시 연결해서 서버 링버퍼부터 다시 받을 때 부른다.
  void reset();

  /// 키 입력 포커스를 잡는다 (파일 탭 [@ 세션에 넣기] 뒤, DESIGN.md 8.1 "오른쪽 패널 파일 탭").
  void focus();
}

/// 열린 소켓으로 메시지 하나를 보낸다. 보냈으면 true.
typedef PtySend = bool Function(Map<String, Object?> msg);

class _Entry {
  final views = <PtyView>{};

  /// 이 연결에서 받은 출력. 화면을 다시 열 때 다시 그린다.
  final chunks = <Uint8List>[];
  int size = 0;
  bool attached = false;
  (int, int)? lastSize;

  /// 화면이 모두 떨어진 때. 화면이 있으면 null.
  DateTime? idleSince;
}

class PtyHub {
  PtyHub({
    this.maxBuffer = 256 * 1024,
    this.maxPending = 256,
    this.detachAfter = const Duration(seconds: 5),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  /// 터미널마다 보관하는 출력 바이트 수. 서버 링버퍼와 같은 256KB.
  final int maxBuffer;

  /// 아직 어느 터미널인지 모르는 id로 온 출력을 몇 개까지 잡아 둘지.
  final int maxPending;

  /// 화면이 모두 떨어진 터미널을 detach하기까지 기다리는 시간. 분할·탭 전환으로
  /// 위젯이 떨어졌다 바로 다시 붙는 경우에는 detach하지 않는다.
  final Duration detachAfter;
  final DateTime Function() _clock;

  /// 마지막으로 정리한 때. 출력마다 훑지 않게 [detachAfter]의 1/5 간격으로만 훑는다.
  DateTime? _lastSweep;

  final _entries = <String, _Entry>{};
  final _idToTag = <String, String>{};
  final _pending = <String, List<Uint8List>>{};

  /// 잡아 둔 출력이 `reset`으로 시작하는 id. 흘려보낼 때 그 터미널을 먼저 지운다.
  final _pendingReset = <String>{};

  /// 이 연결에서 detach한 tag. 서버가 detach를 받기 전에 보낸 출력을 잡아 두지 않고 버린다.
  final _detached = <String>{};
  int _pendingCount = 0;
  PtySend? _send;

  bool get isConnected => _send != null;

  /// 연결이 (다시) 열렸다. 이전 출력은 버리고 보고 있는 터미널만 다시 attach한다.
  void connected(PtySend send) {
    _send = send;
    _pending.clear();
    _pendingReset.clear();
    _detached.clear();
    _pendingCount = 0;
    for (final tag in _entries.keys.toList()) {
      final entry = _entries[tag]!;
      entry.chunks.clear();
      entry.size = 0;
      entry.attached = false;
      if (entry.views.isEmpty) {
        // 새 연결에서는 attach한 적이 없으니 detach도 필요 없다.
        _entries.remove(tag);
        continue;
      }
      for (final v in entry.views.toList()) {
        v.reset();
      }
      _attach(tag, entry);
    }
  }

  void disconnected() {
    _send = null;
    for (final e in _entries.values) {
      e.attached = false;
    }
  }

  /// 세션 스냅샷에서 id → tag를 배운다. 잡아 둔 출력이 있으면 흘려보낸다.
  void noteSession(Session s) {
    final origin = s.origin;
    if (origin is! OwnedOrigin) return;
    _idToTag[s.id] = origin.tag;
    final held = _pending.remove(s.id);
    if (held == null) return;
    _pendingCount -= held.length;
    if (_pendingReset.remove(s.id)) _clear(origin.tag);
    for (final chunk in held) {
      _append(origin.tag, chunk);
    }
  }

  /// [reset]이면 서버가 링버퍼부터 다시 보낸 것이다. 그 터미널의 화면과 보관 출력을 먼저 지운다.
  void handleOutput(String sessionId, String data, {bool reset = false}) {
    final Uint8List bytes;
    try {
      bytes = base64Decode(data);
    } on FormatException {
      return;
    }
    _sweep();
    final tag = _entries.containsKey(sessionId) ? sessionId : _idToTag[sessionId];
    if (tag != null) {
      if (reset) _clear(tag);
      _append(tag, bytes);
      return;
    }
    if (_detached.contains(sessionId)) return;
    if (reset) {
      final held = _pending.remove(sessionId);
      if (held != null) _pendingCount -= held.length;
      _pendingReset.add(sessionId);
    }
    if (_pendingCount >= maxPending) return;
    (_pending[sessionId] ??= []).add(bytes);
    _pendingCount++;
  }

  /// 터미널 화면을 붙인다. 보관한 출력을 먼저 그려 준다. 반환값으로 뗀다.
  VoidCallback subscribe(String tag, PtyView view) {
    _detached.remove(tag);
    final entry = _entries.putIfAbsent(tag, _Entry.new);
    entry.idleSince = null;
    entry.views.add(view);
    for (final chunk in entry.chunks) {
      view.write(chunk);
    }
    if (!entry.attached) _attach(tag, entry);
    _sweep(force: true);
    return () {
      entry.views.remove(view);
      if (entry.views.isEmpty) entry.idleSince ??= _clock();
    };
  }

  /// 키 입력. 연결이 없으면 보내지 못하고 false.
  bool input(String tag, String data) =>
      _send?.call({'type': 'pty.input', 'session_id': tag, 'data': data}) ?? false;

  /// 그 터미널 화면에 포커스를 옮긴다. 화면이 없으면 아무것도 하지 않는다.
  void focus(String tag) {
    for (final v in [...?_entries[tag]?.views]) {
      v.focus();
    }
  }

  bool resize(String tag, int cols, int rows) {
    _entries[tag]?.lastSize = (cols, rows);
    return _send?.call({'type': 'pty.resize', 'session_id': tag, 'cols': cols, 'rows': rows}) ?? false;
  }

  @visibleForTesting
  int bufferedBytes(String tag) => _entries[tag]?.size ?? 0;

  /// 보관 중인 터미널 수 (화면이 있거나 detach를 기다리는 것).
  @visibleForTesting
  int get entryCount => _entries.length;

  /// 화면이 없는 채로 [detachAfter]가 지난 터미널을 detach하고 보관 출력을 버린다.
  /// 연결이 없으면 보내지 않고 버리기만 한다(다음 연결에서는 attach한 적이 없다).
  void _sweep({bool force = false}) {
    final now = _clock();
    final last = _lastSweep;
    if (!force && last != null && now.difference(last) < detachAfter ~/ 5) return;
    _lastSweep = now;
    for (final tag in _entries.keys.toList()) {
      final entry = _entries[tag]!;
      final idle = entry.idleSince;
      if (idle == null || now.difference(idle) < detachAfter) continue;
      _entries.remove(tag);
      if (entry.attached && (_send?.call({'type': 'pty.detach', 'session_id': tag}) ?? false)) {
        _detached.add(tag);
        // 다시 열지 않는 세션의 tag가 끝없이 쌓이지 않게 오래된 것부터 잊는다.
        if (_detached.length > maxPending) _detached.remove(_detached.first);
      }
    }
  }

  void _attach(String tag, _Entry entry) {
    final send = _send;
    if (send == null) return;
    entry.attached = send({'type': 'pty.attach', 'session_id': tag});
    final size = entry.lastSize;
    if (entry.attached && size != null) {
      send({'type': 'pty.resize', 'session_id': tag, 'cols': size.$1, 'rows': size.$2});
    }
  }

  void _clear(String tag) {
    final entry = _entries[tag];
    if (entry == null) return;
    entry.chunks.clear();
    entry.size = 0;
    for (final v in entry.views.toList()) {
      v.reset();
    }
  }

  void _append(String tag, Uint8List bytes) {
    final entry = _entries[tag];
    if (entry == null) return;
    entry.chunks.add(bytes);
    entry.size += bytes.length;
    while (entry.size > maxBuffer && entry.chunks.length > 1) {
      entry.size -= entry.chunks.removeAt(0).length;
    }
    for (final v in entry.views.toList()) {
      v.write(bytes);
    }
  }
}
