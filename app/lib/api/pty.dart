// owned 세션 터미널 입출력. web/src/api/pty.ts(PtyHub)를 그대로 옮긴다 (DESIGN.md 9장 M5.2).
//
// - 터미널은 owned `tag`로 구분하고, 서버에도 tag로 보낸다 (서버는 id와 tag 둘 다 받는다).
// - 연결마다 tag당 `pty.attach`를 한 번만 보낸다. 서버에는 detach가 없어서
//   다시 attach하면 링버퍼가 또 와서 화면에 두 번 그려진다 (DESIGN.md 8장, 13장).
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
}

class PtyHub {
  PtyHub({this.maxBuffer = 256 * 1024, this.maxPending = 256});

  /// 터미널마다 보관하는 출력 바이트 수. 서버 링버퍼와 같은 256KB.
  final int maxBuffer;

  /// 아직 어느 터미널인지 모르는 id로 온 출력을 몇 개까지 잡아 둘지.
  final int maxPending;

  final _entries = <String, _Entry>{};
  final _idToTag = <String, String>{};
  final _pending = <String, List<Uint8List>>{};
  int _pendingCount = 0;
  PtySend? _send;

  bool get isConnected => _send != null;

  /// 연결이 (다시) 열렸다. 이전 출력은 버리고 보고 있는 터미널만 다시 attach한다.
  void connected(PtySend send) {
    _send = send;
    _pending.clear();
    _pendingCount = 0;
    for (final tag in _entries.keys.toList()) {
      final entry = _entries[tag]!;
      entry.chunks.clear();
      entry.size = 0;
      entry.attached = false;
      if (entry.views.isEmpty) {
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
    for (final chunk in held) {
      _append(origin.tag, chunk);
    }
  }

  void handleOutput(String sessionId, String data) {
    final Uint8List bytes;
    try {
      bytes = base64Decode(data);
    } on FormatException {
      return;
    }
    final tag = _entries.containsKey(sessionId) ? sessionId : _idToTag[sessionId];
    if (tag != null) {
      _append(tag, bytes);
      return;
    }
    if (_pendingCount >= maxPending) return;
    (_pending[sessionId] ??= []).add(bytes);
    _pendingCount++;
  }

  /// 터미널 화면을 붙인다. 보관한 출력을 먼저 그려 준다. 반환값으로 뗀다.
  VoidCallback subscribe(String tag, PtyView view) {
    final entry = _entries.putIfAbsent(tag, _Entry.new);
    entry.views.add(view);
    for (final chunk in entry.chunks) {
      view.write(chunk);
    }
    if (!entry.attached) _attach(tag, entry);
    return () => entry.views.remove(view);
  }

  /// 키 입력. 연결이 없으면 보내지 못하고 false.
  bool input(String tag, String data) =>
      _send?.call({'type': 'pty.input', 'session_id': tag, 'data': data}) ?? false;

  bool resize(String tag, int cols, int rows) {
    _entries[tag]?.lastSize = (cols, rows);
    return _send?.call({'type': 'pty.resize', 'session_id': tag, 'cols': cols, 'rows': rows}) ?? false;
  }

  @visibleForTesting
  int bufferedBytes(String tag) => _entries[tag]?.size ?? 0;

  void _attach(String tag, _Entry entry) {
    final send = _send;
    if (send == null) return;
    entry.attached = send({'type': 'pty.attach', 'session_id': tag});
    final size = entry.lastSize;
    if (entry.attached && size != null) {
      send({'type': 'pty.resize', 'session_id': tag, 'cols': size.$1, 'rows': size.$2});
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
