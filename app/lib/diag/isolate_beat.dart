// 진단 기록의 보조 isolate 박자. 앱이 멈춘 원인을 둘로 가른다.
// 같은 isolate 그룹은 GC 때 함께 멈추므로, 앱(UI)이 멈춘 때 이 박자도 늦었으면 GC나 프로세스 전체가 멈춘 것이다.
// 이 박자는 제때 뛰었는데 앱만 멈췄으면 UI 스레드가 바빴거나 Windows가 창 메시지 루프를 잡은 것이다.
// 기록 중에만 돈다. 늦은 박자만 (늦기 시작한 때 epoch ms, 늦은 ms)로 알린다.

import 'dart:async';
import 'dart:isolate';

import 'package:flutter/foundation.dart' show VoidCallback;

const _every = Duration(milliseconds: 50);

/// 이만큼 넘게 늦은 박자만 알린다.
const _over = 50;

/// 보조 isolate를 띄운다. 돌려준 함수를 부르면 멈춘다.
VoidCallback startIsolateBeat(void Function(int epochMs, int lagMs) onLag) {
  final port = ReceivePort();
  Isolate? isolate;
  var stopped = false;
  port.listen((m) {
    if (m is List && m.length == 2) onLag(m[0] as int, m[1] as int);
  });
  Isolate.spawn(_beat, port.sendPort, debugName: 'pitwall diag beat', errorsAreFatal: false).then((i) {
    if (stopped) {
      i.kill(priority: Isolate.immediate);
    } else {
      isolate = i;
    }
  }, onError: (Object _) {});
  return () {
    stopped = true;
    isolate?.kill(priority: Isolate.immediate);
    port.close();
  };
}

void _beat(SendPort out) {
  var last = DateTime.now().millisecondsSinceEpoch;
  Timer.periodic(_every, (_) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final lag = now - last - _every.inMilliseconds;
    if (lag > _over) out.send([last, lag]);
    last = now;
  });
}
