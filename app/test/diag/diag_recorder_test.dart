import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:pitwall_app/diag/report.dart';

import 'dart:typed_data';
import 'dart:ui' show FrameTiming;

import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:flutter/scheduler.dart' show TimingsCallback;
import 'package:pitwall_app/api/types.dart' show Agent, Status;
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
      windowActive: () => true,
      keyboard: () => '',
      displays: () => 1,
      viewDpr: () => 1.5,
      viewSize: () => (1920, 1080),
      hookFrames: (_) => () {},
      watchWindow: (_) => () {},
      hookInput: (_) => () {},
      isolateBeat: (_) => () {},
      cores: () => 8,
    );
  });

  void later(int ms) => now = now.add(Duration(milliseconds: ms));

  test('다른 칸 출력과 미응답을 구분하고 사용자가 찍은 사건을 보존한다', () {
    r.start(_env);
    r.inputSent(pane: 'secret-tag');
    later(3000);
    r.output(Uint8List(1), composing: false, pane: 'other');
    r.mark();
    final s = r.stop()!;
    expect(s.echoMs, isEmpty);
    expect(s.timeline.counts['missing'], 1);
    expect(s.timeline.marks.single.at, 3000);
    expect(s.timeline.events.toString(), isNot(contains('secret-tag')));
  });

  test('표본 한도 이후에도 최신 응답 시간이 반영된다', () {
    r.start(_env);
    for (var i = 0; i < 5010; i++) {
      r.inputSent();
      later(i < 5000 ? 1 : 3100);
      r.output(Uint8List(0), composing: false);
    }
    final s = r.stop()!;
    expect(s.echoMs, contains(3100));
    expect(s.timeline.counts['input'], 10);
  });

  test('진단 묶음에 입력·화면·경로·실제 태그가 들어가지 않는다', () {
    r.traceTerminal = true;
    r.start(_env);
    r.trace!.output(1, utf8.encode('secret-output'));
    r.inputSent(pane: 'secret-tag');
    r.imeCommit('secret-input');
    r.mark(Incident.ime);
    final s = r.stop()!..traceNote = 'secret-path';
    s.timeline.request(1, '/api/projects/secret-project', 20, false);
    final files = ZipDecoder().decodeBytes(encodeReport(s));
    expect(files.length, greaterThanOrEqualTo(7));
    for (final file in files) {
      expect(utf8.decode(file.content), isNot(contains('secret-')));
    }
  });

  test('서버 요청은 고정된 하위 경로까지 나눠 세고 식별자는 남기지 않는다', () {
    final t = Timeline();
    t.request(1, '/api/projects', 10, false);
    t.request(1, '/api/projects/secret-a/git', 1500, false);
    t.request(1, '/api/projects/secret-b/diff/file', 30, false);
    t.request(1, '/api/projects/secret-c', 5, false);
    t.request(1, '/api/sessions/secret-d/pr', 2700, false);
    t.request(1, '/api/sessions/resumable/secret-e/resume', 40, false);
    t.request(1, '/api/projects/secret-f/secret-g', 5, false);
    expect(t.api.keys.toSet(), {
      'projects',
      'projects/git',
      'projects/diff',
      'sessions/pr',
      'sessions/resumable',
    });
    expect(t.api['projects']![0], 3);
    expect(t.api['projects/git']![2], 1500);
  });

  test('ws 메시지는 서버가 정한 종류별로 개수와 바이트를 세고, 그 밖의 글은 other로 묶는다', () {
    final t = Timeline();
    t.wsMessage('{"type":"pty.output","session_id":"secret-a","data":"AAAA"}');
    t.wsMessage('{"type":"pty.output","session_id":"secret-b","data":"BB"}');
    t.wsMessage('{"session":{"id":"secret-c"},"type":"session.upserted"}');
    t.wsMessage('{"type":"Secret Text"}');
    expect(t.wsTypes.keys.toSet(), {'pty.output', 'session.upserted', 'other'});
    expect(t.wsTypes['pty.output']![0], 2);
    expect(t.wsTypesText((b) => '${b}B'), startsWith('pty.output 2 ('));
    expect(t.wsTypesText((b) => '${b}B'), isNot(contains('secret')));
  });

  test('터미널 줄 버퍼 추정치는 가장 컸던 때를 요약에 남긴다', () {
    r.start(_env);
    final s = r.stop()!;
    expect(s.toText(), isNot(contains('term buffers')));
    s
      ..termBufferMaxBytes = 3 * 1024 * 1024
      ..termBufferMaxCount = 2;
    expect(s.toText(), contains('term buffers max 3.0MB'));
    expect(s.toText(), contains('(terms 2)'));
  });

  test('빌드 22000 이상이면 Windows 11로 적는다', () {
    expect(osLabel('"Windows 10 Home" 10.0 (Build 26100)'), '"Windows 11 Home" 10.0 (Build 26100)');
    expect(osLabel('"Windows 10 Enterprise" 10.0 (Build 19045)'), '"Windows 10 Enterprise" 10.0 (Build 19045)');
    expect(osLabel('Version 15.1 (Build 24B83)'), 'Version 15.1 (Build 24B83)');
  });

  test('표시 전 30초부터 이후 15초만 남기고 한도를 지킨다', () {
    final t = Timeline();
    void sample(int ms) => t.sample([ms, ...List.filled(26, 0)]);
    sample(0);
    sample(10000);
    sample(40000);
    t.mark(40000, Incident.manual);
    sample(55000);
    sample(56000);
    expect(t.marks.single.before.map((r) => r.first), [10000, 40000, 55000]);
    for (var i = 0; i < 11000; i++) {
      sample(60000 + i * 5000);
    }
    expect(t.samples.length, 10000);
    expect(t.samples.last.first, 60000 + 10999 * 5000);
  });

  test('빈 프롬프트 백스페이스처럼 답이 없을 수 있는 키는 다음 보냄부터 다시 잰다', () {
    r.start(_env);
    r.inputSent(pane: 1, maySilent: true);
    later(30);
    r.inputSent(pane: 1, maySilent: true);
    later(400);
    r.inputSent(pane: 1); // 글자: 여기서부터
    later(9);
    r.arrived(1);
    final s = r.stop()!;
    expect(s.echoMs, [9]);
    expect(s.timeline.counts['input'] ?? 0, 0);
  });

  test('답이 없을 수 있는 키 뒤 150ms 넘어 온 출력은 그 키의 답으로 세지 않는다', () {
    r.start(_env);
    r.inputSent(pane: 1, maySilent: true);
    later(543);
    r.arrived(1);
    r.inputSent(pane: 1, maySilent: true);
    later(2500);
    final s = r.stop()!;
    expect(s.echoMs, isEmpty);
    expect(s.timeline.counts['input'] ?? 0, 0);
    expect(s.timeline.counts['missing'] ?? 0, 0);
  });

  test('글자를 보내고 답을 기다리는 동안 누른 키는 처음 시각을 지우지 않는다', () {
    r.start(_env);
    r.inputSent(pane: 1);
    later(100);
    r.inputSent(pane: 1, maySilent: true);
    later(100);
    r.arrived(1);
    final s = r.stop()!;
    expect(s.echoMs, [200]);
    expect(s.timeline.counts['input'], 1);
  });

  test('출력 도착을 먼저 세고 포커스가 바뀌어도 이중 집계하지 않는다', () {
    r.start(_env);
    r.inputSent(pane: 1);
    later(25);
    r.arrived(1);
    later(40);
    r.output(Uint8List(3), composing: false, pane: 1);
    expect(r.stop()!.echoMs, [25]);
  });

  test('12시간이 지나도 초반 CPU 최고치와 마지막 표본, 익명 프로세스가 남는다', () async {
    int n = 0;
    r.procSample = () async {
      final i = n++;
      return [0, i * 100, 0, i == 0 ? 0 : 100, i * 1024 * 1024, 0, 0, 0, 0, 0, 1, ...List.filled(11, -1), 1, 1, 5, 9];
    };
    r.start(_env);
    await Future<void>.value();
    for (int i = 0; i < 10002; i++) {
      later(5000);
      r.debugSample();
      await Future<void>.value();
    }
    final s = r.stop()!;
    expect(s.toText(), contains('app avg 0% · max 100%'));
    expect(s.timeline.samples.last[5], 10002);
    expect(s.timeline.sessions[1]![4], 9);
    expect(s.timeline.samples.last.length, Timeline.header.split(',').length);
  });

  test('다른 칸에서 전송한 입력에 이전 키의 대기 시간을 붙이지 않는다', () {
    r.start(_env);
    r.inputStage(1, InputStage.key);
    later(10);
    r.inputSent(pane: 2);
    later(10);
    r.inputStage(1, InputStage.ime);
    later(10);
    r.inputSent(pane: 1);
    final t = r.stop()!.timeline;
    expect(t.stageTimes['keyToSend'], [1, 30000, 30000]);
    expect(t.stageTimes['imeToSend'], [1, 10000, 10000]);
  });

  test('보내지 않은 키(한/영·Shift)의 대기 시간은 다음 입력에 붙이지 않는다', () {
    r.start(_env);
    final at = r.inputStage(1, InputStage.key);
    r.dropInputStage(1, InputStage.key, at);
    later(1500);
    final again = r.inputStage(1, InputStage.key);
    later(5);
    r.dropInputStage(1, InputStage.key, at); // 앞선 키 몫이면 새 키는 지우지 않는다
    r.inputSent(pane: 1);
    expect(again, greaterThan(at));
    expect(r.stop()!.timeline.stageTimes['keyToSend'], [1, 5000, 5000]);
  });

  test('세션 탭 전환마다 프레임 끝까지 ms와 그중 터미널 레이아웃·그리기, 이어 쓴 터미널인지 남긴다', () {
    final frames = <VoidCallback>[];
    final r = DiagRecorder(
      clock: () => now,
      addTimings: (_) {},
      removeTimings: (_) {},
      rss: () => 0,
      windowActive: () => true,
      keyboard: () => '',
      displays: () => 1,
      viewDpr: () => 1.5,
      viewSize: () => (1920, 1080),
      hookFrames: (_) => () {},
      watchWindow: (_) => () {},
      hookInput: (_) => () {},
      isolateBeat: (_) => () {},
      cores: () => 8,
      afterFrame: frames.add,
    );
    r.switchBegin();
    expect(r.switching, isNull, reason: '기록 중이 아니면 재지 않는다');
    r.start(_env);
    later(60000);
    for (final (ms, how) in [(30, 'kept'), (228, 'kept'), (12, 'new')]) {
      r.switchBegin();
      r.switchTerminal(how: how, cols: 226, rows: 68, wide: 750);
      r.switchWork(layoutUs: 2000, paintUs: ms * 500);
      r.switchWork(paintUs: 1000);
      later(ms);
      frames.removeLast()();
      expect(r.switching, isNull);
      later(1000);
    }
    r.switchBegin(); // 팀 채널처럼 터미널이 없는 전환
    later(8);
    frames.removeLast()();
    final lines = r.stop()!.toText().split('\n');
    expect(
      lines,
      containsAllInOrder([
        'switch 4 · p50 30ms · max 228ms',
        'switch 228ms @01:01 · term layout 2ms paint 115ms · other 111ms · kept 226x68 · wide 750',
        'switch 30ms @01:00 · term layout 2ms paint 16ms · other 12ms · kept 226x68 · wide 750',
        'switch 12ms @01:02 · term layout 2ms paint 7ms · other 3ms · new 226x68 · wide 750',
        'switch 8ms @01:03 · no terminal',
      ]),
    );
  });

  test('보고서에 세션 상태 변화와 종료 코드를 남긴다', () {
    r.start(_env);
    final s = r.stop()!;
    s.timeline.sessionEvents.add(SessionMoment(5469005, 3, Agent.codex, Status.failed, 1, false));
    final files = ZipDecoder().decodeBytes(encodeReport(s));
    final incidents = jsonDecode(utf8.decode(files.findFile('incidents.json')!.content)) as Map<String, dynamic>;
    expect(incidents['sessionEvents'], [contains('01:31:09')]);
    expect((incidents['sessionEvents'] as List).single, allOf(contains('Codex #3'), contains('1')));
  });

  test('내보내기 전에는 쓰지 않고 두 번째 저장은 앞선 ZIP을 유지한다', () async {
    final dir = await Directory.systemTemp.createTemp('pitwall-diag-test');
    addTearDown(() => dir.delete(recursive: true));
    r.start(_env);
    r.frame(const Duration(milliseconds: 25));
    later(1000);
    final s = r.stop()!;
    expect(await previousReport(dir, s), isEmpty);
    expect(dir.listSync(), isEmpty);
    final a = await saveReport(dir, s);
    expect(await previousReport(dir, s), contains('0.5.0'));
    final b = await saveReport(dir, s);
    expect(a.path, isNot(b.path));
    expect(a.existsSync(), isTrue);
    expect(ZipDecoder().decodeBytes(await b.readAsBytes()).length, 9);
  });

  group('터미널 출력 기록', () {
    test('끈 채로 시작하면 만들지 않는다', () {
      r.start(_env);
      expect(r.trace, isNull);
      expect(r.stop()!.trace, isNull);
    });

    test('켜고 시작하면 환경을 첫 줄로 만들고, 끝내면 요약에 넘기고 놓는다', () {
      r.traceTerminal = true;
      r.start(_env);
      final t = r.trace!;
      expect(t.toJsonl(), startsWith('{"k":"env","app":"0.5.0","os":"windows","locale":"ko_KR","dpr":1.5}'));
      final s = r.stop()!;
      expect(s.trace, same(t));
      expect(r.trace, isNull);
    });

    test('요약 글에 저장한 곳을 한 줄 붙인다', () {
      r.traceTerminal = true;
      r.start(_env);
      final s = r.stop()!..traceNote = 'terminal trace: C:/x/terminal.jsonl (1KB)';
      expect(s.toText().split('\n').last, 'terminal trace: C:/x/terminal.jsonl (1KB)');
    });
  });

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

  test('줄 튐은 조합 하나에 한 번만 세고, 몇 줄 튀었는지와 그 사이 PTY 출력이 왔는지 남긴다', () {
    r.start(_env);
    // 튄 뒤 다른 행에 머문 프레임들은 더 세지 않는다.
    r.composingFrame(cursorVisible: true, cursorRow: 5);
    r.composingFrame(cursorVisible: true, cursorRow: 6);
    r.composingFrame(cursorVisible: true, cursorRow: 6);
    r.composingFrame(cursorVisible: true, cursorRow: 6);
    r.composingEnd();
    // 조합 중 출력이 온 뒤 3줄 튐.
    r.composingFrame(cursorVisible: true, cursorRow: 2);
    r.output(Uint8List.fromList([0x61]), composing: true);
    r.composingFrame(cursorVisible: true, cursorRow: 5);
    r.composingEnd();
    // 조합 밖 출력은 다음 조합에 이어지지 않는다.
    r.output(Uint8List.fromList([0x61]), composing: false);
    r.composingFrame(cursorVisible: true, cursorRow: 1);
    r.composingFrame(cursorVisible: true, cursorRow: 0);
    final s = r.stop()!;
    expect(s.rowJump, 3);
    expect(
      s.toText().split('\n')[6],
      'composing row-jump 3 (after output 1, rows max 3) · cursor-hidden 0 · at-edge 0',
    );
  });

  test('세션 시작마다 요청부터 응답·첫 출력·첫 hook까지 ms와 동시에 뜨던 수를 남긴다', () {
    expect(r.launchBegin(), -1, reason: '기록 중이 아니면 재지 않는다');
    expect(r.launching, isFalse);
    r.start(_env);
    later(1000);
    final a = r.launchBegin();
    later(100);
    final b = r.launchBegin();
    expect(r.launching, isTrue);
    later(50);
    r.launchOutput('t-b'); // 응답보다 먼저 온 출력
    later(70);
    r.launchEnd(a, 't-a');
    r.launchEnd(b, 't-b');
    later(800);
    r.launchOutput('t-a');
    later(10);
    r.launchOutput('t-a'); // 두 번째부터는 세지 않는다
    later(12990);
    r.launchHook('t-a');
    r.launchHook('t-a');
    final c = r.launchBegin();
    later(300);
    r.launchEnd(c, null);
    final lines = r.stop()!.toText().split('\n');
    expect(
      lines,
      containsAllInOrder([
        'launch @00:01 · resp 220ms · out 1020ms · hook 14020ms · at once 1',
        'launch @00:01 · resp 120ms · out 50ms · hook - · at once 2',
        'launch @00:15 · failed 300ms · at once 1',
      ]),
    );
    expect(r.launching, isFalse);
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

  test('크기 튐: 잠깐 다른 크기로 갔다가 돌아온 것만 한 번 센다', () {
    r.start(_env);
    r.sizeSent('a', from: (247, 74), to: (251, 79));
    later(100);
    r.sizeSent('a', from: (251, 79), to: (247, 73));
    later(100);
    r.sizeSent('a', from: (247, 73), to: (247, 74));
    // 다른 칸은 따로 본다.
    r.sizeSent('b', from: (120, 73), to: (120, 72));
    later(600);
    // 한참 뒤에 돌아온 것(창 크기를 바꿨다 되돌림)은 튐이 아니다.
    r.sizeSent('b', from: (120, 72), to: (120, 73));
    // 처음 알린 크기는 돌아올 곳이 없다.
    r.sizeSent('c', from: null, to: (80, 24));
    r.sizeSent('c', from: (80, 24), to: (80, 24));
    final s = r.stop()!;
    expect(s.sizeBounces, 1);
    expect(s.toText(), contains('size-mismatch 0 · bounce 1 (247x74 → 251x79 @00:00)'));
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
      'output clear 0 (composing 0) · sync 0 (composing 0) · terminal-reset 0 (reconnect 0)\n'
      'size-mismatch 0 · bounce 0\n'
      'frames 0 · slow(>16ms) 0 · max - · stall max - (>100ms 0)\n'
      'memory -\n'
      'raster - · build - · fps 0.0 · beats 0 · heavy -\n'
      'stall work -\n'
      'draw pet 0 · spinner 0 · clock 0 · term 0 · board 0 · input 0 · ime 0 · none 0 · window 1920x1080\n'
      'traffic ws 0 (0B) · term 0B · http 0 (0B)',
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

  test('동기화 시작만 온 경우 첫 출력과 다음 내용의 대기 시간을 칸별로 나눈다', () {
    r.start(_env);
    r.inputSent(pane: 1);
    later(20);
    r.output(Uint8List.fromList(utf8.encode('\x1b[?25l\x1b[?2026h')), composing: false, pane: 1);
    later(15);
    r.output(Uint8List.fromList([65]), composing: false, pane: 2);
    later(150);
    r.output(Uint8List.fromList(utf8.encode('\x1b[?2026h가')), composing: false, pane: 1);
    final s = r.stop()!;
    expect(s.echoMs, [20]);
    expect(s.timeline.stageTimes['sendToNonMarker'], [1, 185000, 185000]);
  });

  test('echo: 보낸 뒤 첫 출력까지 시간의 중간값·상위 5%, 2초 이상도 포함한다', () {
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
    expect(r.stop()!.toText().split('\n')[7], 'echo p50 110ms · p95 200ms (n 21)');
  });

  test('출력: 화면 지우기와 동기화 시작을 세고, 조합 중이었던 것을 따로 센다', () {
    r.start(_env);
    r.output(Uint8List.fromList(utf8.encode('a\x1b[2J\x1b[3J\x1b[H')), composing: false);
    r.output(Uint8List.fromList(utf8.encode('\x1b[?2026h x \x1b[?2026l\x1b[2J')), composing: true);
    r.terminalReset();
    expect(
      r.stop()!.toText().split('\n')[8],
      'output clear 2 (composing 1) · sync 1 (composing 1) · terminal-reset 1 (reconnect 0)',
    );
  });

  testWidgets('멈칫: 250ms 타이머가 100ms 넘게 늦으면 센다', (tester) async {
    var t = DateTime(2026);
    final r = DiagRecorder(
      clock: () => t,
      addTimings: (_) {},
      removeTimings: (_) {},
      rss: () => 0,
      windowActive: () => true,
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
    expect(lines[11], 'memory 180→260@00:00→240MB');
  });

  test('메모리: 가장 컸던 때와, 100MB 오를 때마다 그때 붙어 있던 터미널 수', () {
    const mb = 1024 * 1024;
    var terms = 2;
    r.liveTerminals = () => terms;
    r.start(_env);
    r.memory(300 * mb);
    later(60 * 1000);
    r.memory(390 * mb); // 100MB 안 됨
    later(10 * 1000);
    terms = 5;
    r.memory(410 * mb);
    later(50 * 1000);
    terms = 7;
    r.memory(620 * mb); // 두 칸을 한 번에 올라도 한 번
    later(60 * 1000);
    r.memory(500 * mb);
    final lines = r.stop()!.toText().split('\n');
    expect(lines[11], 'memory 300→620@02:00→500MB · rise 410@01:10 (terms 5) · 620@02:00 (terms 7)');
  });

  test('메모리: 터미널 수를 모르면 오른 값과 때만', () {
    const mb = 1024 * 1024;
    r.start(_env);
    r.memory(300 * mb);
    later(1000);
    r.memory(400 * mb);
    final lines = r.stop()!.toText().split('\n');
    expect(lines[11], 'memory 300→400@00:01→400MB · rise 400@00:01');
  });

  test('raster가 100ms 넘은 프레임은 긴 순으로 5개까지 그 때를 남긴다', () {
    r.start(_env);
    for (final (sec, ms) in [(1, 120), (2, 90), (3, 768), (4, 101), (5, 300), (6, 200), (7, 150)]) {
      now = DateTime(2026, 12, 5, 16, 0, sec);
      r.frame(
        Duration(milliseconds: ms),
        raster: Duration(milliseconds: ms),
      );
    }
    final lines = r.stop()!.toText().split('\n');
    expect(lines[12], endsWith('· heavy 0% · spikes 768@00:03 300@00:05 200@00:06 150@00:07 120@00:01'));
  });

  test('프레임마다 앞 프레임 뒤로 알린 것(그리게 만든 것)을 세고, 알린 것이 없으면 none', () {
    r.start(_env);
    r.cause(DiagCause.pet);
    r.cause(DiagCause.pet);
    r.debugFrameDone(1000); // pet
    r.cause(DiagCause.term);
    r.cause(DiagCause.board);
    r.debugFrameDone(1000); // term + board
    r.debugFrameDone(1000); // none
    r.cause(DiagCause.input);
    r.debugFrameDone(1000);
    r.cause(DiagCause.ime);
    r.debugFrameDone(1000);
    final lines = r.stop()!.toText().split('\n');
    expect(
      lines[14],
      'draw pet 1 · spinner 0 · clock 0 · term 1 · board 1 · input 1 · ime 1 · none 1 · window 1920x1080',
    );
  });

  test('기록 동안 받은 서버 메시지·터미널 출력·REST 응답의 양 전부', () {
    r.start(_env);
    r.work(DiagWork.ws, 10, bytes: 2048);
    r.work(DiagWork.ws, 10, bytes: 1024);
    r.work(DiagWork.term, 10, bytes: 3 * 1024 * 1024);
    r.work(DiagWork.http, 10, bytes: 100);
    final lines = r.stop()!.toText().split('\n');
    expect(lines[15], 'traffic ws 2 (3KB) · term 3.0MB · http 1 (100B)');
  });

  test('런너가 잰 느린 Windows 메시지를 이름·창 종류·보냄과 함께 붙이고, 모양이 틀리면 버린다', () {
    r.start(_env);
    final s = r.stop()!;
    DiagRecorder.attachWinMessages(s, [
      3,
      [
        [188000, 2380, 0xA1, 1, 0],
        [42000, 646, 0xC123, 0, 0],
        [1000, 120, 0x3D, 1, 1],
        ['bad'],
      ],
    ]);
    final lines = s.toText().split('\n');
    expect(
      lines[16],
      'win32 slow 3 · 2380ms WM_NCLBUTTONDOWN win @03:08 · 646ms 0xc123 task @00:42 · 120ms WM_GETOBJECT win sent @00:01',
    );
    // 창 끌기·크기 조절 중(Windows가 메시지 루프를 잡는 동안) 느렸던 것은 따로 센다.
    final dragged = r..start(_env);
    final s3 = dragged.stop()!;
    DiagRecorder.attachWinMessages(s3, [
      1,
      [
        [1000, 120, 0x3D, 1, 1],
      ],
      4,
    ]);
    expect(s3.toText().split('\n')[16], 'win32 slow 1 (drag 4) · 120ms WM_GETOBJECT win sent @00:01');
    final none = r..start(_env);
    final s2 = none.stop()!;
    DiagRecorder.attachWinMessages(s2, null);
    expect(s2.toText().split('\n'), hasLength(16));
  });

  test('창 크기는 기록 동안 가장 넓었던 것', () {
    var size = (1280, 720);
    r = DiagRecorder(
      clock: () => now,
      addTimings: (_) {},
      removeTimings: (_) {},
      rss: () => 0,
      keyboard: () => '',
      displays: () => 1,
      viewDpr: () => 1.5,
      viewSize: () => size,
      hookFrames: (_) => () {},
      watchWindow: (_) => () {},
      hookInput: (_) => () {},
      isolateBeat: (_) => () {},
    );
    r.start(_env);
    size = (3840, 2100);
    r.debugSample();
    size = (1000, 700);
    final lines = r.stop()!.toText().split('\n');
    expect(lines[14], endsWith('· window 3840x2100'));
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

  group('멈춤 원인: 멈춘 250ms 창 안에서 UI 스레드가 한 일', () {
    const ms = 1000;

    test('멈춤 하나에 그 창 안의 일·사건·메모리 변화를 붙인다 (내용 없이 시간·횟수·바이트만)', () {
      var rss = 300 * 1024 * 1024;
      r = DiagRecorder(
        clock: () => now,
        addTimings: (_) {},
        removeTimings: (_) {},
        rss: () => rss,
        windowActive: () => false,
        keyboard: () => '',
        displays: () => 1,
        viewDpr: () => 1.5,
        hookFrames: (_) => () {},
        watchWindow: (_) => () {},
        hookInput: (_) => () {},
        isolateBeat: (_) => () {},
      );
      r.start(_env);
      for (var i = 0; i < 4; i++) {
        later(250);
        r.debugTick();
      }
      r.work(DiagWork.io, 5 * ms); // 평범한 창의 일은 멈춤에 붙지 않는다
      later(250);
      r.debugTick();
      r.work(DiagWork.frame, 300 * ms);
      r.work(DiagWork.term, 50 * ms, bytes: 2 * 1024 * 1024);
      r.work(DiagWork.ws, 10 * ms, bytes: 2048);
      r.work(DiagWork.ws, 5 * ms, bytes: 1024);
      r.event(DiagEvent.drag);
      r.event(DiagEvent.lifecycle);
      rss += 40 * 1024 * 1024;
      later(650); // 400ms 늦게 깼다
      r.debugTick();
      final s = r.stop()!;
      expect(s.stalls, 1);
      expect(s.backgroundStalls, 1);
      expect(s.backgroundMaxMs, 400);
      expect(s.toText(), contains('background 1 (max 400ms)'));
      final lines = s.toText().split('\n');
      expect(
        lines[13],
        'stall work frame 300ms · ws 15ms · term 50ms · http 0ms · io 0ms · input 0ms · native 0ms · other 35ms · iso max 0ms (>100ms 0)',
      );
      expect(
        lines[14],
        'stall 400ms @00:01 · frame 300ms · ws 15ms (2, 3KB) · term 50ms (1, 2.0MB) · drag 1 · focus 1 · other 35ms · mem +40MB',
      );
      expect(lines.length, 17);
    });

    test('잰 일이 멈춤보다 길면 other는 0', () {
      r.start(_env);
      r.debugTick();
      r.work(DiagWork.http, 900 * ms, bytes: 10);
      later(750);
      r.debugTick();
      final lines = r.stop()!.toText().split('\n');
      expect(lines[14], 'stall 500ms @00:00 · http 900ms (1, 10B) · other 0ms');
    });

    test('아무것도 못 잰 멈춤은 other만 (GC·OS·잰 적 없는 곳)', () {
      r.start(_env);
      r.debugTick();
      r.event(DiagEvent.resize);
      r.event(DiagEvent.reset);
      later(400);
      r.debugTick();
      final lines = r.stop()!.toText().split('\n');
      expect(lines[14], 'stall 150ms @00:00 · resize 1 · reset 1 · other 150ms');
    });

    test('하나하나는 가장 긴 10개만, 긴 순서로 남기고 합계는 모두 더한다', () {
      r.start(_env);
      r.debugTick();
      for (var i = 1; i <= 12; i++) {
        r.work(DiagWork.frame, 200 * ms);
        later(250 + 100 + i * 10);
        r.debugTick();
      }
      final s = r.stop()!;
      expect(s.stalls, 12);
      final lines = s.toText().split('\n');
      expect(lines[13], startsWith('stall work frame 2400ms · '));
      expect(lines.length, 14 + 10 + 2);
      expect(lines[14], startsWith('stall 220ms '));
      expect(lines[23], startsWith('stall 130ms '));
    });

    test('기록 중이 아니면 일·사건을 세지 않고, measure는 그냥 부른다', () {
      r.work(DiagWork.frame, 999 * ms);
      r.event(DiagEvent.drag);
      expect(r.measure(DiagWork.io, () => 7), 7);
      r.start(_env);
      r.debugTick();
      expect(r.measure(DiagWork.io, () => 8), 8);
      later(500);
      r.debugTick();
      final lines = r.stop()!.toText().split('\n');
      expect(lines[14], startsWith('stall 250ms @00:00 · io '));
      expect(lines[14], isNot(contains('frame')));
      expect(lines[14], isNot(contains('drag')));
    });

    test('기록 중에만 프레임·창 훅을 건다', () {
      void Function(int us)? onFrame;
      void Function(DiagEvent e)? onWindow;
      var unhooked = 0;
      r = DiagRecorder(
        clock: () => now,
        addTimings: (_) {},
        removeTimings: (_) {},
        rss: () => 0,
        keyboard: () => '',
        displays: () => 1,
        viewDpr: () => 1.5,
        hookFrames: (cb) {
          onFrame = cb;
          return () => unhooked++;
        },
        watchWindow: (cb) {
          onWindow = cb;
          return () => unhooked++;
        },
      );
      expect(onFrame, isNull);
      r.start(_env);
      r.debugTick();
      onFrame!(120 * ms);
      onWindow!(DiagEvent.resize);
      later(500);
      r.debugTick();
      final lines = r.stop()!.toText().split('\n');
      expect(unhooked, 2);
      expect(lines[14], 'stall 250ms @00:00 · frame 120ms · resize 1 · other 130ms');
    });

    test('기록 중에만 입력(마우스·키) 훅을 걸고, 그 처리 시간을 input으로 붙인다', () {
      void Function(int us)? onInput;
      var unhooked = 0;
      r = DiagRecorder(
        clock: () => now,
        addTimings: (_) {},
        removeTimings: (_) {},
        rss: () => 0,
        keyboard: () => '',
        displays: () => 1,
        viewDpr: () => 1.5,
        hookFrames: (_) => () {},
        watchWindow: (_) => () {},
        hookInput: (cb) {
          onInput = cb;
          return () => unhooked++;
        },
      );
      expect(onInput, isNull);
      r.start(_env);
      r.debugTick();
      onInput!(80 * ms);
      onInput!(20 * ms);
      later(500);
      r.debugTick();
      final lines = r.stop()!.toText().split('\n');
      expect(unhooked, 1);
      expect(lines[13], contains('input 100ms'));
      expect(lines[14], 'stall 250ms @00:00 · input 100ms · other 150ms');
    });

    test('Windows 런너 호출(알림·트레이·창)에 걸린 시간을 native로 붙인다', () async {
      r.start(_env);
      r.debugTick();
      final v = await r.measureAsync(DiagWork.native, () async {
        later(300);
        return 7;
      });
      expect(v, 7);
      later(500);
      r.debugTick();
      final lines = r.stop()!.toText().split('\n');
      expect(lines[14], 'stall 550ms @00:00 · native 300ms · other 250ms');
    });
  });

  group('보조 isolate 박자: 같이 늦었으면 GC·프로세스 전체, 아니면 UI 스레드·Windows', () {
    const ms = 1000;
    late void Function(int epochMs, int lagMs) onLag;
    var stopped = 0;

    setUp(() {
      stopped = 0;
      r = DiagRecorder(
        clock: () => now,
        addTimings: (_) {},
        removeTimings: (_) {},
        rss: () => 0,
        keyboard: () => '',
        displays: () => 1,
        viewDpr: () => 1.5,
        hookFrames: (_) => () {},
        watchWindow: (_) => () {},
        hookInput: (_) => () {},
        isolateBeat: (cb) {
          onLag = cb;
          return () => stopped++;
        },
      );
    });

    test('멈춘 창과 겹친 보조 박자 지연을 그 멈춤에 붙이고, 겹치지 않은 것은 붙이지 않는다', () {
      r.start(_env);
      final t0 = now.millisecondsSinceEpoch;
      r.debugTick();
      r.work(DiagWork.frame, 10 * ms);
      later(450); // 200ms 멈춤: t0 ~ t0+450
      r.debugTick();
      onLag(t0 + 100, 180); // 겹침
      onLag(t0 + 5000, 300); // 멈춤 밖
      final s = r.stop()!;
      expect(stopped, 1);
      final lines = s.toText().split('\n');
      expect(lines[13], endsWith('other 190ms · iso max 300ms (>100ms 2)'));
      expect(lines[14], 'stall 200ms @00:00 · frame 10ms · iso 180ms · other 190ms');
    });

    test('보조 박자가 한 번도 늦지 않으면 iso max 0으로 적는다(UI 스레드·Windows 쪽 멈춤)', () {
      r.start(_env);
      r.debugTick();
      later(450);
      r.debugTick();
      final lines = r.stop()!.toText().split('\n');
      expect(lines[13], endsWith('other 200ms · iso max 0ms (>100ms 0)'));
      expect(lines[14], 'stall 200ms @00:00 · other 200ms');
    });
  });

  test('다시 연결로 지운 터미널을 따로 센다', () {
    r.start(_env);
    r.debugTick();
    r.ptyReconnect();
    r.terminalReset();
    r.terminalReset();
    later(400);
    r.debugTick();
    final lines = r.stop()!.toText().split('\n');
    expect(lines[8], endsWith('terminal-reset 2 (reconnect 1)'));
    expect(lines[14], 'stall 150ms @00:00 · reset 2 · reconnect 1 · other 150ms');
  });

  group('CPU·메모리 표본: 멈춤 때 PC가 바빴는지, Windows가 메모리를 회수했는지', () {
    const mb = 1024 * 1024;

    /// 런너 값(누적): 시스템 idle·kernel(idle 포함)·user, 앱 CPU·private·working set·폴트, 서버 CPU,
    /// 서버 아래 프로세스 CPU 증가분, claude 수, 프로세스 수.
    List<int> raw({
      required int idle,
      required int kernel,
      required int user,
      required int app,
      required int priv,
      required int ws,
      required int faults,
      required int server,
      required int tree,
      required int claude,
    }) => [idle, kernel, user, app, priv * mb, ws * mb, faults, server, tree, claude, claude + 3];

    void ticks(int n) {
      for (var i = 0; i < n; i++) {
        later(250);
        r.debugTick();
      }
    }

    test('5초마다 재서 평균·최대를 남긴다', () async {
      final queue = [
        raw(idle: 0, kernel: 0, user: 0, app: 0, priv: 400, ws: 400, faults: 0, server: 0, tree: 0, claude: 2),
        // 5초: 전체 1000 중 idle 500 → 50%, 앱 10%, 서버 2%, 세션 30%
        raw(
          idle: 500,
          kernel: 700,
          user: 300,
          app: 100,
          priv: 420,
          ws: 300,
          faults: 5000,
          server: 20,
          tree: 300,
          claude: 2,
        ),
        // 멈춤 직후 1.15초: 전체 200 중 idle 10 → 95%, 앱 2%, 세션 50%, working set이 줄고 폴트가 몰림
        raw(
          idle: 510,
          kernel: 850,
          user: 350,
          app: 104,
          priv: 420,
          ws: 150,
          faults: 28000,
          server: 20,
          tree: 100,
          claude: 3,
        ),
      ];
      var asked = 0;
      r.procSample = () async {
        asked++;
        return queue.removeAt(0);
      };
      r.start(_env);
      r.debugTick();
      await pumpEventQueue();
      ticks(20);
      r.debugSample();
      await pumpEventQueue();
      ticks(2);
      later(650); // 400ms 늦게 깼다: 5초 표본은 따로 묻지 않는다(멈춤 구간은 procWindow)
      r.debugTick();
      await pumpEventQueue();
      expect(asked, 2);
      r.debugSample();
      await pumpEventQueue();
      expect(asked, 3);
      final lines = r.stop()!.toText().split('\n');
      expect(
        lines,
        containsAll([
          'cpu cores 8 · sys avg 58% · max 95%@00:06 · busy(>80%) 1/2 · app avg 9% · max 10%@00:05'
              ' · server avg 2% · max 2%@00:05 · sessions avg 33% · max 50%@00:06 (claude max 3)',
          'mem private 400→420@00:05→420MB · ws 400→150@00:06→150MB · faults avg 4.6k/s · max 20k/s@00:06',
        ]),
      );
    });

    test('멈춤마다 그 구간만의 CPU·폴트를 런너에 묻는다(5초 평균에 묻히지 않게)', () async {
      final asked = <(int, int)>[];
      var answer = <int>[];
      r.procWindow = (from, to) async {
        asked.add((from, to));
        return answer;
      };
      r.start(_env);
      later(250);
      r.debugTick();
      final from = now.millisecondsSinceEpoch;
      later(650); // 400ms 늦게 깼다
      r.debugTick();
      // 8코어 650ms = 5200ms 중 95% 바쁨, 앱 280ms, 서버 10ms, 폴트 12000.
      answer = [650, 52000000, 49400000, 2800000, 100000, 12000];
      await pumpEventQueue();
      expect(asked, [(from, now.millisecondsSinceEpoch)]);
      later(650);
      r.debugTick();
      answer = [];
      await pumpEventQueue(); // 모양이 틀린 답은 붙이지 않는다
      final lines = r.stop()!.toText().split('\n');
      expect(lines, contains('stall 400ms @00:00 · other 400ms · cpu sys 95% app 280ms srv 10ms · faults 12000'));
      expect(lines, contains('stall 400ms @00:00 · other 400ms'));
    });

    test('런너가 없으면(답이 null) CPU·메모리 줄을 쓰지 않는다', () async {
      r.procSample = () async => null;
      r.start(_env);
      await pumpEventQueue();
      later(5000);
      r.debugSample();
      await pumpEventQueue();
      final text = r.stop()!.toText();
      expect(text, isNot(contains('cpu sys')));
      expect(text, isNot(contains('mem private')));
    });
  });
}
