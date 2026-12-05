import 'dart:ui' show FrameTiming;

import 'package:flutter/scheduler.dart' show TimingsCallback;
import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/diag/diag_recorder.dart';

const _env = DiagEnv(appVersion: '0.5.0', os: 'windows', locale: 'ko_KR', dpr: 1.5);

void main() {
  late DateTime now;
  late DiagRecorder r;

  setUp(() {
    now = DateTime(2026, 12, 5, 16);
    r = DiagRecorder(clock: () => now, addTimings: (_) {}, removeTimings: (_) {}, rss: () => 0);
  });

  void later(int ms) => now = now.add(Duration(milliseconds: ms));

  test('기록 중이 아니면 훅이 아무것도 세지 않는다', () {
    r.imeCommit('가');
    r.backspace(toPty: true);
    r.frame(const Duration(milliseconds: 40));
    r.start(_env);
    final s = r.stop()!;
    expect(s.commits, 0);
    expect(s.bsPty, 0);
    expect(s.frames, 0);
  });

  test('두 번 시작해도 처음 시작이 유지되고, 기록 중이 아닐 때 끝내면 null', () {
    expect(r.stop(), isNull);
    r.start(_env);
    later(5000);
    r.start(_env);
    later(1000);
    expect(r.elapsed, const Duration(seconds: 6));
    expect(r.stop(), isNotNull);
    expect(r.active, isFalse);
    expect(r.stop(), isNull);
  });

  test('키로 보낸 글자를 300ms 안에 IME가 또 보내면 두 번 보냄으로 센다', () {
    r.start(_env);
    r.keyText('a');
    later(100);
    r.imeCommit('a');
    later(1000);
    r.keyText('b');
    later(301);
    r.imeCommit('b');
    r.imeCommit('가나');
    final s = r.stop()!;
    expect(s.commits, 3);
    expect(s.chars, 4);
    expect(s.doubleSend, 1);
  });

  test('어긋남과 Backspace를 갈래별로 센다', () {
    r.start(_env);
    r.imeDiverged(2);
    r.backspace(toPty: true);
    r.backspace(toPty: false);
    r.backspace(toPty: false);
    final s = r.stop()!;
    expect(s.diverged, 1);
    expect(s.bsPty, 1);
    expect(s.bsIme, 2);
  });

  test('조합마다 첫 행과 다른 행에 그리면 줄 튐, 커서가 숨었으면 숨김으로 센다', () {
    r.start(_env);
    r.composingFrame(cursorVisible: true, cursorRow: 5);
    r.composingFrame(cursorVisible: true, cursorRow: 5);
    r.composingFrame(cursorVisible: false, cursorRow: 7);
    r.composingEnd();
    r.composingFrame(cursorVisible: true, cursorRow: 9);
    r.sizeMismatch();
    final s = r.stop()!;
    expect(s.rowJump, 1);
    expect(s.cursorHidden, 1);
    expect(s.sizeMismatch, 1);
  });

  test('16ms를 넘은 프레임만 느린 프레임이다', () {
    r.start(_env);
    r.frame(const Duration(milliseconds: 16));
    r.frame(const Duration(milliseconds: 17));
    r.frame(const Duration(milliseconds: 120));
    final s = r.stop()!;
    expect(s.frames, 3);
    expect(s.slowFrames, 2);
    expect(s.maxFrameMs, 120);
  });

  test('요약 글: 줄 순서가 정해져 있고 표본이 없으면 -', () {
    r.start(_env);
    later(65000);
    r.imeCommit('가');
    final s = r.stop()!;
    expect(
      s.toText(),
      'pitwall diag 0.5.0 · windows · dpr 1.5 · ko_KR · 01:05\n'
      'ime commits 1 · chars 1 · double-send 0 · diverged 0\n'
      'backspace pty 0 · ime 0\n'
      'composing row-jump 0 · cursor-hidden 0\n'
      'size-mismatch 0\n'
      'frames 0 · slow(>16ms) 0 · max -\n'
      'memory -',
    );
  });

  test('요약 글: 메모리는 처음→최대→마지막 MB', () {
    r.start(_env);
    const mb = 1024 * 1024;
    r.memory(180 * mb);
    r.memory(260 * mb);
    r.memory(240 * mb);
    r.frame(const Duration(milliseconds: 30));
    final lines = r.stop()!.toText().split('\n');
    expect(lines[5], 'frames 1 · slow(>16ms) 1 · max 30ms');
    expect(lines[6], 'memory 180→260→240MB');
  });

  testWidgets('기록 중에만 프레임 콜백과 메모리 타이머가 돈다', (tester) async {
    const mb = 1024 * 1024;
    TimingsCallback? cb;
    var adds = 0;
    var removes = 0;
    var rss = 100 * mb;
    final r = DiagRecorder(
      addTimings: (c) {
        adds++;
        cb = c;
      },
      removeTimings: (c) {
        if (c == cb) removes++;
      },
      rss: () => rss,
    );
    r.start(_env);
    expect(adds, 1);
    cb!([
      FrameTiming(
        vsyncStart: 0,
        buildStart: 0,
        buildFinish: 0,
        rasterStart: 0,
        rasterFinish: 40000,
        rasterFinishWallTime: 40000,
      ),
    ]);
    rss = 300 * mb;
    await tester.pump(const Duration(seconds: 5));
    rss = 200 * mb;
    final s = r.stop()!;
    expect(removes, 1);
    expect(s.frames, 1);
    expect(s.maxFrameMs, 40);
    expect([s.memStartMb, s.memMaxMb, s.memEndMb], [100, 300, 200]);
    rss = 900 * mb;
    await tester.pump(const Duration(seconds: 10));
    expect(adds, 1);
  });

  test('끝낸 뒤 다시 시작하면 지난 기록의 키 글자로 두 번 보냄을 세지 않는다', () {
    r.start(_env);
    r.keyText('a');
    r.stop();
    r.start(_env);
    r.imeCommit('a');
    expect(r.stop()!.doubleSend, 0);
  });

  testWidgets('느린 프레임은 build·raster 중 긴 쪽으로 잰다 (겹쳐 도는 정상 프레임을 느리다고 하지 않는다)', (tester) async {
    TimingsCallback? cb;
    final r = DiagRecorder(addTimings: (c) => cb = c, removeTimings: (_) {}, rss: () => 0);
    r.start(_env);
    cb!([
      FrameTiming(
        vsyncStart: 0,
        buildStart: 0,
        buildFinish: 5000,
        rasterStart: 30000,
        rasterFinish: 40000,
        rasterFinishWallTime: 40000,
      ),
    ]);
    final s = r.stop()!;
    expect(s.slowFrames, 0);
    expect(s.maxFrameMs, 10);
  });
}
