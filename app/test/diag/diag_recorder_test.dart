import 'dart:convert';
import 'dart:typed_data';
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
    r = DiagRecorder(
      clock: () => now,
      addTimings: (_) {},
      removeTimings: (_) {},
      rss: () => 0,
      keyboard: () => '',
      displays: () => 1,
      viewDpr: () => 1.5,
    );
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
      'keyboard - · displays 1 · dpr-changes 0 · term - · resizes 0\n'
      'ime commits 1 · chars 1 · double-send 0 · diverged 0\n'
      'ime shrink 0 (0 chars) · attach 0 · detach 0 · dropped 0\n'
      'ime updates 0 · composing-mid 0 · composing-multi 0 · caret-not-end 0\n'
      'backspace pty 0 · ime 0\n'
      'composing row-jump 0 · cursor-hidden 0 · at-edge 0\n'
      'echo - (n 0)\n'
      'output clear 0 (composing 0) · sync 0 (composing 0) · terminal-reset 0\n'
      'size-mismatch 0\n'
      'frames 0 · slow(>16ms) 0 · max - · stall max - (>100ms 0)\n'
      'memory -\n'
      'raster - · build - · fps 0.0 · beats 0 · heavy -',
    );
  });

  test('환경: 키보드 배열은 본 것을 모두, 배율이 바뀐 횟수, 마지막 터미널 크기와 크기 변경 수', () {
    var kb = '04120412';
    var dpr = 1.5;
    final r = DiagRecorder(
      clock: () => now,
      addTimings: (_) {},
      removeTimings: (_) {},
      rss: () => 0,
      keyboard: () => kb,
      displays: () => 2,
      viewDpr: () => dpr,
    );
    r.start(_env);
    kb = 'E0010412';
    dpr = 1.25;
    r.terminalSize(80, 24);
    r.terminalSize(120, 40);
    final lines = r.stop()!.toText().split('\n');
    expect(lines[1], 'keyboard 04120412/E0010412 · displays 2 · dpr-changes 1 · term 120x40 · resizes 2');
  });

  test('IME: 줄어듦·연결·값 모양을 센다', () {
    r.start(_env);
    r.imeShrink(2);
    r.imeShrink(1);
    r.imeAttach();
    r.imeDetach();
    r.imeDropped();
    r.imeValue(composingMid: true, composingMulti: false, caretNotEnd: true);
    r.imeValue(composingMid: false, composingMulti: true, caretNotEnd: false);
    final lines = r.stop()!.toText().split('\n');
    expect(lines[3], 'ime shrink 2 (3 chars) · attach 1 · detach 1 · dropped 1');
    expect(lines[4], 'ime updates 2 · composing-mid 1 · composing-multi 1 · caret-not-end 1');
  });

  test('조합 글자가 줄 끝 두 칸 안에 있으면 at-edge로 센다', () {
    r.start(_env);
    r.composingFrame(cursorVisible: true, cursorRow: 1, cursorCol: 78, cols: 80);
    r.composingFrame(cursorVisible: true, cursorRow: 1, cursorCol: 77, cols: 80);
    expect(r.stop()!.toText().split('\n')[6], 'composing row-jump 0 · cursor-hidden 0 · at-edge 1');
  });

  test('echo: 보낸 뒤 첫 출력까지 시간의 중간값·상위 5%, 2초가 넘으면 버린다', () {
    r.start(_env);
    for (var i = 1; i <= 20; i++) {
      r.inputSent();
      later(10);
      r.inputSent(); // 답이 오기 전 두 번째 보냄은 첫 보냄 시각을 지우지 않는다
      later(i * 10 - 10);
      r.output(Uint8List(0), composing: false);
    }
    r.inputSent();
    later(2500);
    r.output(Uint8List(0), composing: false);
    r.output(Uint8List(0), composing: false); // 보낸 것이 없으면 재지 않는다
    expect(r.stop()!.toText().split('\n')[7], 'echo p50 110ms · p95 190ms (n 20)');
  });

  test('출력: 화면 지우기와 동기화 시작을 세고, 조합 중이었던 것을 따로 센다', () {
    r.start(_env);
    r.output(Uint8List.fromList(utf8.encode('a\x1b[2J\x1b[3J\x1b[H')), composing: false);
    r.output(Uint8List.fromList(utf8.encode('\x1b[?2026h x \x1b[?2026l\x1b[2J')), composing: true);
    r.terminalReset();
    expect(
      r.stop()!.toText().split('\n')[8],
      'output clear 2 (composing 1) · sync 1 (composing 1) · terminal-reset 1',
    );
  });

  testWidgets('멈칫: 250ms 타이머가 100ms 넘게 늦으면 센다', (tester) async {
    var t = DateTime(2026);
    final r = DiagRecorder(
      clock: () => t,
      addTimings: (_) {},
      removeTimings: (_) {},
      rss: () => 0,
      keyboard: () => '',
      displays: () => 1,
      viewDpr: () => 1.5,
    );
    r.start(_env);
    t = t.add(const Duration(milliseconds: 250));
    await tester.pump(const Duration(milliseconds: 250));
    t = t.add(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 250));
    final lines = r.stop()!.toText().split('\n');
    expect(lines[10], 'frames 0 · slow(>16ms) 0 · max - · stall max 150ms (>100ms 1)');
  });

  test('요약 글: 메모리는 처음→최대→마지막 MB', () {
    r.start(_env);
    const mb = 1024 * 1024;
    r.memory(180 * mb);
    r.memory(260 * mb);
    r.memory(240 * mb);
    r.frame(const Duration(milliseconds: 30));
    final lines = r.stop()!.toText().split('\n');
    expect(lines[10], 'frames 1 · slow(>16ms) 1 · max 30ms · stall max - (>100ms 0)');
    expect(lines[11], 'memory 180→260→240MB');
  });

  test('요약 글: GPU 그리기(raster)·UI 스레드(build) 평균·최대, 기록 동안 초당 프레임과 박자 수', () {
    r.start(_env);
    for (var i = 0; i < 12; i++) {
      r.frame(
        const Duration(milliseconds: 3),
        raster: Duration(microseconds: i == 0 ? 9400 : 1400),
        build: Duration(microseconds: i == 0 ? 6000 : 600),
      );
      r.beat();
    }
    later(1000);
    final lines = r.stop()!.toText().split('\n');
    expect(lines[12], 'raster avg 2.1ms · max 9.4ms · build avg 1.1ms · max 6.0ms · fps 12.0 · beats 12 · heavy 0%');
  });

  test('무거운 PC로 본(펫 장 수를 줄인) 프레임 비율', () {
    r.start(_env);
    for (var i = 0; i < 4; i++) {
      r.frame(const Duration(milliseconds: 3), heavy: i > 0);
    }
    final lines = r.stop()!.toText().split('\n');
    expect(lines[12], endsWith('· heavy 75%'));
  });

  test('기록 중이 아닐 때 박자는 세지 않는다', () {
    r.beat();
    r.start(_env);
    r.beat();
    expect(r.stop()!.beats, 1);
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
      keyboard: () => '',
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
    final r = DiagRecorder(addTimings: (c) => cb = c, removeTimings: (_) {}, rss: () => 0, keyboard: () => '');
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
