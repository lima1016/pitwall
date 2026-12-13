// `/ws` 메시지 풀기. 다시 붙을 때 오는 그려 둔 화면(1 MiB 남짓, base64로 1.4MB쯤)은 jsonDecode·base64Decode를
// 한 번에 하면 한 프레임을 길게 막는다. [bigWsMessage]보다 긴 메시지는 다른 isolate에서 푼다.
// 큰 메시지를 푸는 동안 온 메시지는 그 뒤에 넘긴다: 차례가 바뀌면 출력 순서나 id → tag 학습이 어긋난다.

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'types.dart';

/// 이보다 긴 메시지(글자 수)는 다른 isolate에서 푼다.
const bigWsMessage = 256 * 1024;

/// 푼 메시지. `pty.output`이면 [bytes]에 base64를 푼 바이트가 있다(깨졌으면 null).
typedef DecodedWs = ({BoardEvent event, Uint8List? bytes});

/// 메시지 하나를 푼다. 깨진 메시지는 null.
DecodedWs? decodeWsMessage(String text) {
  final e = BoardEvent.parse(text);
  if (e == null) return null;
  if (e is! PtyOutputEvent) return (event: e, bytes: null);
  try {
    return (event: e, bytes: base64Decode(e.data));
  } on FormatException {
    return (event: e, bytes: null);
  }
}

Future<DecodedWs?> _decodeInIsolate(String text) => Isolate.run(() => decodeWsMessage(text));

/// 받은 차례대로 [onDecoded]에 넘긴다. 큰 메시지만 [offThread]로 풀고, 그동안 온 작은 메시지는 바로 풀어 두었다가
/// 큰 메시지 뒤에 넘긴다. 연결마다 하나 만들고, 연결이 끝나면 [close]해서 아직 푸는 중인 것은 버린다.
class OrderedWsDecoder {
  OrderedWsDecoder(this.onDecoded, {this.threshold = bigWsMessage, Future<DecodedWs?> Function(String)? offThread})
    : _offThread = offThread ?? _decodeInIsolate;

  final void Function(DecodedWs decoded) onDecoded;
  final int threshold;
  final Future<DecodedWs?> Function(String) _offThread;
  final _queue = Queue<_Slot>();
  final _jobs = Queue<(_Slot, String)>();
  int _running = 0;
  int _pendingChars = 0;
  bool get congested => _pendingChars >= 4 * 1024 * 1024 || waiting >= 128;
  void Function()? onDrained;
  bool _closed = false;

  /// 아직 넘기지 못한 메시지 수(테스트용).
  int get waiting => _queue.length;

  void add(String text) {
    if (_closed) return;
    final big = text.length > threshold;
    if (!big && _queue.isEmpty) {
      if (decodeWsMessage(text) case final d?) onDecoded(d);
      return;
    }
    final slot = _Slot(text.length);
    _pendingChars += text.length;
    _queue.add(slot);
    if (!big) {
      slot.finish(decodeWsMessage(text));
      return;
    }
    _jobs.add((slot, text));
    _startJobs();
  }

  void _startJobs() {
    while (!_closed && _running < 2 && _jobs.isNotEmpty) {
      final (slot, text) = _jobs.removeFirst();
      _running++;
      Future.sync(() => _offThread(text)).then((d) => _finish(slot, d), onError: (Object _) => _finish(slot, null));
    }
  }

  void _finish(_Slot slot, DecodedWs? d) {
    _running--;
    if (_closed) return;
    final wasFull = congested;
    slot.finish(d);
    while (!_closed && _queue.isNotEmpty && _queue.first.done) {
      final next = _queue.removeFirst();
      _pendingChars -= next.size;
      final v = next.value;
      if (v == null) continue;
      // 하나가 던져도 뒤의 메시지는 넘긴다. 오류는 지금 zone에 알린다.
      try {
        onDecoded(v);
      } catch (e, st) {
        Zone.current.handleUncaughtError(e, st);
      }
    }
    _startJobs();
    if (!_closed && wasFull && !congested) onDrained?.call();
  }

  void close() {
    _closed = true;
    onDrained = null;
    _pendingChars = 0;
    _jobs.clear();
    _queue.clear();
  }
}

class _Slot {
  _Slot(this.size);
  final int size;
  bool done = false;
  DecodedWs? value;

  void finish(DecodedWs? v) {
    value = v;
    done = true;
  }
}
