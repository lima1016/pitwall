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
// - 큰 출력(다시 붙을 때 오는 링버퍼 최대 256KB, 화면 다시 열 때 보관 출력)은 [sliceBytes]씩 잘라 이벤트 루프를
//   한 번씩 돌려 가며 화면에 넘긴다. 한 번에 넘기면 터미널 해석이 한 프레임을 길게 막는다. 화면마다 차례를 지켜,
//   잘린 조각을 넘기는 동안 온 출력은 그 뒤에 붙는다.
// 입력 내용은 로그에 남기지 않는다.

import 'dart:async';
import 'dart:collection';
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

/// 화면 하나로 가는 출력 줄. 큰 조각은 잘라서 이벤트 루프를 돌려 가며 넘기고, 그동안 온 출력은 뒤에 붙인다.
class _Feed {
  _Feed(this.view, this.slice, this.defer);
  final PtyView view;
  final int slice;
  final void Function(void Function()) defer;
  final _queue = ListQueue<Uint8List>();
  bool _scheduled = false;
  bool _closed = false;

  void add(Uint8List bytes) => addAll([bytes]);

  /// 여러 조각(화면을 다시 열 때의 보관 출력)을 한 묶음으로. 합이 [slice] 이하이고 줄이 비어 있으면 바로 넘긴다.
  void addAll(List<Uint8List> chunks) {
    if (_closed || chunks.isEmpty) return;
    final total = chunks.fold<int>(0, (n, c) => n + c.length);
    if (_queue.isEmpty && !_scheduled && total <= slice) {
      for (final c in chunks) {
        view.write(c);
      }
      return;
    }
    for (final bytes in chunks) {
      for (var i = 0; i < bytes.length; i += slice) {
        _enqueue(Uint8List.sublistView(bytes, i, i + slice < bytes.length ? i + slice : bytes.length));
      }
    }
    _pump();
  }

  /// 작은 조각은 앞 조각에 붙여 한 차례에 [slice]까지 넘긴다(작은 조각 수천 개를 한 차례씩 넘기지 않게).
  void _enqueue(Uint8List piece) {
    if (_queue.isNotEmpty && _queue.last.length + piece.length <= slice) {
      final last = _queue.removeLast();
      _queue.add(
        Uint8List(last.length + piece.length)
          ..setRange(0, last.length, last)
          ..setRange(last.length, last.length + piece.length, piece),
      );
    } else {
      _queue.add(piece);
    }
  }

  void _pump() {
    if (_scheduled || _closed || _queue.isEmpty) return;
    _scheduled = true;
    defer(() {
      _scheduled = false;
      if (_closed || _queue.isEmpty) return;
      view.write(_queue.removeFirst());
      _pump();
    });
  }

  /// 아직 넘기지 않은 출력을 버린다 (화면을 지울 때, 뗄 때).
  void clear() => _queue.clear();

  void close() {
    _closed = true;
    _queue.clear();
  }

  int get queuedChunks => _queue.length;
}

class _Entry {
  final views = <PtyView, _Feed>{};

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
    this.maxPendingBytes = 1024 * 1024,
    this.detachAfter = const Duration(seconds: 5),
    this.sliceBytes = 16 * 1024,
    DateTime Function()? clock,
    void Function(void Function())? defer,
  }) : _clock = clock ?? DateTime.now,
       _defer = defer ?? _nextTurn;

  static void _nextTurn(void Function() f) => Timer.run(f);

  /// 화면에 한 번에 넘기는 최대 바이트 수. 이보다 큰 출력은 잘라 이벤트 루프를 돌려 가며 넘긴다.
  final int sliceBytes;
  final void Function(void Function()) _defer;

  /// 터미널마다 보관하는 출력 바이트 수. 서버 링버퍼와 같은 256KB.
  final int maxBuffer;

  /// 아직 어느 터미널인지 모르는 id로 온 출력을 몇 개까지 잡아 둘지.
  final int maxPending;

  /// 잡아 둔 출력의 바이트 합 상한. 조각 하나가 링버퍼(256KB)만큼 클 수 있어 개수만으로는 막지 못한다.
  final int maxPendingBytes;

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
  int _pendingBytes = 0;
  PtySend? _send;

  /// [_pending]에서 [id]의 출력을 꺼내고 개수·바이트 합에서 뺀다.
  List<Uint8List>? _takePending(String id) {
    final held = _pending.remove(id);
    if (held == null) return null;
    _pendingCount -= held.length;
    for (final c in held) {
      _pendingBytes -= c.length;
    }
    return held;
  }

  bool get isConnected => _send != null;

  /// 연결이 (다시) 열렸다. 이전 출력은 버리고 보고 있는 터미널만 다시 attach한다.
  void connected(PtySend send) {
    _send = send;
    _pending.clear();
    _pendingReset.clear();
    _detached.clear();
    _pendingCount = 0;
    _pendingBytes = 0;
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
      for (final feed in entry.views.values.toList()) {
        feed.clear(); // 지우기 전 연결의 남은 조각을 새 화면에 그리지 않는다.
        feed.view.reset();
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
    final held = _takePending(s.id);
    if (held == null) return;
    if (_pendingReset.remove(s.id)) _clear(origin.tag);
    for (final chunk in held) {
      _append(origin.tag, chunk);
    }
  }

  /// `session.removed`: 그 id → tag를 잊는다 (오래 켜 두어도 지워진 세션 id가 쌓이지 않게).
  /// owned 세션의 id 교체(옛 id 지움 → 새 id upsert)에서도 옛 id만 잊으므로 출력은 그대로 이어진다.
  void forgetSession(String sessionId) {
    _idToTag.remove(sessionId);
    _takePending(sessionId);
    _pendingReset.remove(sessionId);
  }

  /// REST로 목록을 통째로 다시 받았을 때: 목록에 없는 id(끊긴 사이 지워진 세션)를 잊는다.
  void retainSessions(Set<String> ids) => _idToTag.removeWhere((id, _) => !ids.contains(id));

  @visibleForTesting
  int get knownIdCount => _idToTag.length;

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
      _takePending(sessionId);
      _pendingReset.add(sessionId);
    }
    if (_pendingCount >= maxPending || _pendingBytes + bytes.length > maxPendingBytes) return;
    (_pending[sessionId] ??= []).add(bytes);
    _pendingCount++;
    _pendingBytes += bytes.length;
  }

  /// 터미널 화면을 붙인다. 보관한 출력을 먼저 그려 준다. 반환값으로 뗀다.
  VoidCallback subscribe(String tag, PtyView view) {
    _detached.remove(tag);
    final entry = _entries.putIfAbsent(tag, _Entry.new);
    entry.idleSince = null;
    final feed = _Feed(view, sliceBytes, _defer);
    entry.views[view]?.close();
    entry.views[view] = feed;
    feed.addAll(entry.chunks);
    if (!entry.attached) _attach(tag, entry);
    _sweep(force: true);
    return () {
      if (identical(entry.views[view], feed)) entry.views.remove(view);
      feed.close();
      if (entry.views.isEmpty) entry.idleSince ??= _clock();
    };
  }

  /// 키 입력. 연결이 없으면 보내지 못하고 false.
  bool input(String tag, String data) =>
      _send?.call({'type': 'pty.input', 'session_id': tag, 'data': data}) ?? false;

  /// 그 터미널 화면에 포커스를 옮긴다. 화면이 없으면 아무것도 하지 않는다.
  void focus(String tag) {
    for (final v in [...?_entries[tag]?.views.keys]) {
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
    for (final feed in entry.views.values.toList()) {
      feed.clear(); // 아직 넘기지 않은 옛 조각을 지운 화면에 그리지 않는다.
      feed.view.reset();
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
    for (final feed in entry.views.values.toList()) {
      feed.add(bytes);
    }
  }

  /// 아직 화면에 넘기지 않은 조각 수 (테스트).
  @visibleForTesting
  int queuedChunks(String tag) => _entries[tag]?.views.values.fold<int>(0, (n, f) => n + f.queuedChunks) ?? 0;
}
