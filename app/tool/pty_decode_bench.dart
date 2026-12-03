// 터미널 출력 한 조각을 앱이 받는 비용을 잰다 (DESIGN.md 6.2, 13장 2026-12-04).
// 배포하지 않는 측정 도구다. 앱 코드와 테스트는 이 파일을 쓰지 않는다.
//
//   cd app
//   flutter pub run tool/pty_decode_bench.dart   # JIT
//   <flutter>\bin\cache\dart-sdk\bin\dart.exe compile exe tool/pty_decode_bench.dart -o <임시>\bench.exe
//   <임시>\bench.exe   # AOT (릴리스 앱과 같은 방식)
//
// 비교하는 것:
// - json: 소켓이 받은 텍스트 프레임 바이트 → UTF-8 문자열(dart:io WebSocket이 한다) → jsonDecode → base64Decode
// - binary: 바이너리 프레임 바이트 → 머리(종류 1바이트 + id 길이 1바이트 + id) 읽기 → 나머지 바이트 view
// - terminal: 같은 바이트를 화면 쪽이 하는 대로 UTF-8 이어 풀기 + xterm Terminal.write (그리기 전 해석 비용)
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:xterm2/core.dart';

const _id = '0b7c5f0e-3f7e-4b1a-9a57-6c1d2e3f4a5b';

/// 빌드 로그 같은 출력: 색 바꾸기, 경로, 가끔 한글, 줄바꿈.
Uint8List _terminalBytes(int size) {
  final out = BytesBuilder(copy: false);
  var i = 0;
  while (out.length < size) {
    final line = switch (i % 5) {
      0 => '\x1b[32m   Compiling\x1b[0m pitwall-core v0.4.0 (C:\\git\\pitwall\\crates\\pitwall-core) [$i]\r\n',
      1 => '\x1b[1m\x1b[33mwarning\x1b[0m: unused variable `x` --> src/session/state.rs:$i:17\r\n',
      2 => 'test session::state::tests::case_$i ... \x1b[32mok\x1b[0m\r\n',
      3 => '빌드 로그 줄 $i: 파일을 처리했습니다 \x1b[90m(${i * 7} ms)\x1b[0m\r\n',
      _ => '    Finished `dev` profile [unoptimized + debuginfo] target(s) in ${i / 10}s\r\n',
    };
    out.add(utf8.encode(line));
    i++;
  }
  return Uint8List.sublistView(out.takeBytes(), 0, size);
}

/// 서버가 보내는 텍스트 프레임 그대로 (ws.rs `output_json`).
Uint8List _jsonFrame(Uint8List payload) =>
    utf8.encode(jsonEncode({'type': 'pty.output', 'session_id': _id, 'data': base64Encode(payload)}));

/// 바이너리 프레임 후보: [종류][id 길이][id][바이트].
Uint8List _binaryFrame(Uint8List payload) {
  final id = utf8.encode(_id);
  return Uint8List(2 + id.length + payload.length)
    ..[0] = 1
    ..[1] = id.length
    ..setRange(2, 2 + id.length, id)
    ..setRange(2 + id.length, 2 + id.length + payload.length, payload);
}

int _sink = 0;

void _viaJson(Uint8List frame) {
  final text = utf8.decode(frame); // dart:io WebSocket이 텍스트 프레임에 하는 일
  final m = jsonDecode(text) as Map<String, Object?>;
  final bytes = base64Decode(m['data']! as String);
  _sink += bytes.length + (m['session_id']! as String).length;
}

void _viaBinary(Uint8List frame) {
  final n = frame[1];
  final id = utf8.decode(Uint8List.sublistView(frame, 2, 2 + n));
  final bytes = Uint8List.sublistView(frame, 2 + n);
  _sink += bytes.length + id.length;
}

/// [run]을 최소 [minMs] 동안 돌려 MB/s(페이로드 기준)와 조각당 µs를 낸다.
(double, double) _measure(int payloadBytes, void Function() run, {int minMs = 1500}) {
  for (var i = 0; i < 20; i++) {
    run(); // 데우기
  }
  final sw = Stopwatch()..start();
  var n = 0;
  while (sw.elapsedMilliseconds < minMs) {
    run();
    n++;
  }
  sw.stop();
  final secs = sw.elapsedMicroseconds / 1e6;
  return (payloadBytes * n / secs / 1e6, sw.elapsedMicroseconds / n);
}

void main() {
  stdout.writeln('size\twire_json\twire_bin\tjson MB/s\tjson us/chunk\tbin MB/s\tbin us/chunk\tterm MB/s\tterm us/chunk');
  for (final size in [128, 1024, 4 * 1024, 8 * 1024, 16 * 1024, 64 * 1024, 256 * 1024]) {
    final payload = _terminalBytes(size);
    final jf = _jsonFrame(payload);
    final bf = _binaryFrame(payload);
    final (jm, ju) = _measure(size, () => _viaJson(jf));
    final (bm, bu) = _measure(size, () => _viaBinary(bf));
    final terminal = Terminal(maxLines: 10000);
    // 화면 쪽과 같은 경로: 바이트 → UTF-8 이어 풀기 → Terminal.write
    final dec = const Utf8Decoder(allowMalformed: true);
    final (tm, tu) = _measure(size, () => terminal.write(dec.convert(payload)));
    stdout.writeln(
      '${size < 1024 ? '${size}B' : '${size ~/ 1024}KB'}\t${jf.length}\t${bf.length}\t'
      '${jm.toStringAsFixed(0)}\t${ju.toStringAsFixed(1)}\t'
      '${bm.toStringAsFixed(0)}\t${bu.toStringAsFixed(2)}\t'
      '${tm.toStringAsFixed(1)}\t${tu.toStringAsFixed(0)}',
    );
  }
  stdout.writeln('sink $_sink');
}
