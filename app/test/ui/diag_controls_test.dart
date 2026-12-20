// 진단 기록: 설정 버전 글자를 10번 눌러야 시작 버튼이 보이고, 기록 중에는 위 줄에 [끝내기], 끝내면 요약.

import 'dart:async';
import 'dart:convert';

import 'package:pitwall_app/api/types.dart' show Session;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/diag/diag_recorder.dart';
import 'package:pitwall_app/diag/terminal_trace.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/main.dart' show themeFor;
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/beat.dart';
import 'package:pitwall_app/ui/diag_controls.dart';

import '../widget_test.dart' show pumpApp;

void main() {
  test('세션 진단은 익명 순번으로 구분하고 같은 실패를 한 번만 표시한다', () {
    final t = Timeline();
    Session event(String tag, String status, [int? code]) => Session.fromJson({
      'id': 'private-id',
      'workspace': 'private-path',
      'last_prompt': 'private-input',
      'origin': {'kind': 'owned', 'tag': tag},
      'agent': 'codex',
      'status': status,
      'exit_code': code,
    })!;
    t.sessionChange(10, event('private-tag', 'working'));
    t.sessionChange(11, event('private-tag', 'failed', 7));
    t.sessionChange(12, event('private-tag', 'failed', 7));
    t.sessionChange(13, event('private-other', 'failed', -1));
    t.sessionChange(14, event('private-stop', 'stopped', 1));
    expect(t.marks.length, 2);
    expect(t.sessionEvents.map((e) => e.number), [1, 1, 2, 3]);
    expect(t.sessionEvents.map((e) => e.label).join(), isNot(contains('private')));
    expect(t.sessionEvents.elementAt(1).label, contains('7'));
    expect(t.sessionEvents.elementAt(2).label, contains(ko.diagWaitFailed));
    expect(t.sessionEvents.last.label, contains(ko.diagStopRequested));
    for (var i = 0; i < 200; i++) {
      t.sessionChange(20 + i, event('private-$i', 'working'));
    }
    expect(t.sessionEvents.length, 100);
  });

  group('DiagUnlock', () {
    final t0 = DateTime(2026, 12, 5);

    test('1초 안에 이어서 10번 눌러야 열린다', () {
      final u = DiagUnlock();
      for (var i = 0; i < 9; i++) {
        expect(u.tap(t0.add(Duration(milliseconds: 900 * i))), isFalse);
      }
      expect(u.tap(t0.add(const Duration(milliseconds: 900 * 9))), isTrue);
    });

    test('누름 사이가 1초를 넘으면 처음부터 다시 센다', () {
      final u = DiagUnlock();
      var t = t0;
      for (var i = 0; i < 5; i++) {
        u.tap(t = t.add(const Duration(milliseconds: 100)));
      }
      t = t.add(const Duration(milliseconds: 1100));
      for (var i = 0; i < 5; i++) {
        expect(u.tap(t = t.add(const Duration(milliseconds: 100))), isFalse);
      }
    });
  });

  testWidgets('버전 10번 → 업데이트 아래 [개발자] 탭 → 진단 기록 시작·끝내기 → 익명 요약과 내보내기 제한', (tester) async {
    addTearDown(() {
      diagUnlock.unlocked = false;
      diag
        ..procSample =
            null // 시작이 런너 표본을 연결한다: 다음 테스트로 새지 않게.
        ..procWindow = null;
    });
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    // 런너: 기록을 시작하면 느린 Windows 메시지 재기를 켜고, 끝내면 받아 요약에 붙인다.
    const desktop = MethodChannel('pitwall/desktop');
    final runner = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(desktop, (call) async {
      runner.add(call.method);
      if (call.method == 'diagMessagesStop') {
        return [
          1,
          [
            [5000, 2380, 0xA1, 1, 0],
          ],
        ];
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(desktop, null));
    Future<void> settle() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    Future<void> openSettings() async {
      await tester.tap(find.byKey(const ValueKey('topbar-settings')));
      await settle();
    }

    await pumpApp(tester);
    await openSettings();
    const devNav = ValueKey('settings-nav-developer');
    final version = find.byKey(const ValueKey('settings-nav-version'));
    for (var i = 0; i < 9; i++) {
      await tester.tap(version);
    }
    await tester.pump();
    expect(find.byKey(devNav), findsNothing);
    await tester.tap(version);
    await settle();
    expect(find.byKey(devNav), findsOneWidget);
    expect(find.text(const KoStrings().settingsDeveloperDesc), findsOneWidget, reason: '열리면 개발자 탭으로 간다');

    // 파일 기능과 화면 확인 도구는 기본 빌드에서도 접지 않고 바로 보인다.
    expect(find.byKey(const ValueKey('diag-trace')), findsOneWidget);
    expect(find.byKey(const ValueKey('diag-launch-timing')), findsOneWidget);
    expect(find.byKey(const ValueKey('diag-notice-test')), findsOneWidget);
    expect(find.byKey(const ValueKey('diag-tools')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('diag-start')));
    await settle();
    expect(diag.active, isTrue);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.f12);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(diag.current!.timeline.marks.length, 1);
    expect(find.byKey(const ValueKey('settings-diag-stop')), findsOneWidget);
    expect(find.byKey(const ValueKey('diag-start')), findsNothing);

    // 설정을 닫으면 위 줄에 [끝내기]. 다시 열어도 개발자 탭이 남아 있다.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle();
    expect(find.byKey(const ValueKey('diag-stop')), findsOneWidget);
    // 경과 시간은 분까지만 보인다(1초마다 창 전체를 다시 그리지 않게). 실제 시계라 모양만 본다.
    expect(find.textContaining(RegExp(r'^\d+m · #1$')), findsOneWidget);
    final mark = find.byKey(const ValueKey('diag-mark'));
    expect(find.descendant(of: mark, matching: find.text(const KoStrings().diagMark)), findsOneWidget);
    await tester.tap(mark);
    await tester.pump();
    expect(diag.current!.timeline.marks.length, 2);
    expect(find.textContaining(RegExp(r'^\d+m · #2$')), findsOneWidget);
    final size = tester.view.physicalSize;
    tester.view.physicalSize = const Size(640, 480);
    await settle();
    await tester.tap(mark);
    await tester.pump();
    expect(diag.current!.timeline.marks.length, 3);
    tester.view.physicalSize = size;
    await settle();
    await openSettings();
    await tester.tap(find.byKey(devNav));
    await settle();

    diag.current!.timeline.sessionChange(
      20,
      Session.fromJson({
        'id': 'private-id',
        'origin': {'kind': 'owned', 'tag': 'private-tag'},
        'agent': 'codex',
        'status': 'failed',
        'exit_code': 17,
        'last_prompt': 'private-input',
        'workspace': 'private-workspace',
      })!,
    );
    await tester.tap(find.byKey(const ValueKey('settings-diag-stop')));
    await settle();
    expect(diag.active, isFalse);
    expect(find.text(const KoStrings().diagSummaryTitle), findsOneWidget);
    expect(find.textContaining('ime commits 0'), findsOneWidget);
    // 세션 목록과, 복사해 붙여 넣는 요약 글(`session @…` 줄) 두 곳.
    expect(find.textContaining('${ko.diagExitCode} 17'), findsNWidgets(2));
    expect(find.textContaining(RegExp('^session @.*${ko.diagExitCode} 17\$', multiLine: true)), findsOneWidget);
    expect(find.textContaining('private-'), findsNothing);
    // 시작하면 바로 CPU·메모리 첫 표본을 잰다.
    expect(
      runner,
      containsAllInOrder(['diagSample', 'diagMessagesStart', 'diagRingStart', 'diagRingStop', 'diagMessagesStop']),
    );
    expect(find.textContaining('win32 slow 1 · 2380ms WM_NCLBUTTONDOWN win @00:05'), findsOneWidget);
    expect(find.byType(ReportActions), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('diag-copy')));
    await tester.pump();
    expect(copied, startsWith('pitwall diag '));
  });

  testWidgets('개발자 탭은 10번 누르기 전에는 없다', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.byKey(const ValueKey('topbar-settings')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('settings-nav-developer')), findsNothing);
    expect(find.byKey(const ValueKey('diag-start')), findsNothing);
  });

  testWidgets('[움직임] 버튼이 박자를 끄고 켠다 (같은 작업을 켜고·끄고 재서 비교)', (tester) async {
    addTearDown(() => Beat.off = false);
    await tester.pumpWidget(
      MaterialApp(
        theme: themeFor(Palette.dark),
        home: const Material(child: BeatSwitch()),
      ),
    );
    const ko = KoStrings();
    expect(find.text(ko.settingsOn), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('diag-beat')));
    await tester.pump();
    expect(Beat.off, isTrue);
    expect(find.text(ko.settingsOff), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('diag-beat')));
    await tester.pump();
    expect(Beat.off, isFalse);
  });
  testWidgets('[세션 시작 시간] 버튼이 서버 상태를 읽고 켜고 끈다. 못 읽으면 눌리지 않는다', (tester) async {
    const ko = KoStrings();
    var server = false;
    final sent = <bool>[];
    Future<void> pump(LaunchTimingSwitch w) => tester.pumpWidget(
      MaterialApp(
        theme: themeFor(Palette.dark),
        home: Material(child: w),
      ),
    );
    await pump(
      LaunchTimingSwitch(
        load: () async => server,
        set: (on) async {
          sent.add(on);
          return server = on;
        },
      ),
    );
    await tester.pump();
    expect(find.text(ko.settingsOff), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('diag-launch-timing')));
    await tester.pump();
    expect(sent, [true]);
    expect(find.text(ko.settingsOn), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('diag-launch-timing')));
    await tester.pump();
    expect(sent, [true, false]);
    expect(find.text(ko.settingsOff), findsOneWidget);

    await pump(
      LaunchTimingSwitch(key: const ValueKey('fail'), load: () async => throw StateError('x'), set: (on) async => on),
    );
    await tester.pump();
    expect(find.text(ko.diagUnknown), findsOneWidget);
    expect(find.text(ko.settingsOff), findsNothing);
  });

  testWidgets('[터미널 출력] 버튼이 다음 기록의 터미널 출력 기록을 켜고 끈다. 기록 중에는 못 바꾼다', (tester) async {
    addTearDown(() {
      diag.stop();
      diag.traceTerminal = false;
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: themeFor(Palette.dark),
        home: const Material(child: TraceSwitch()),
      ),
    );
    const ko = KoStrings();
    expect(find.text(ko.settingsOff), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('diag-trace')));
    await tester.pump();
    expect(diag.traceTerminal, isTrue);
    expect(find.text(ko.settingsOn), findsOneWidget);

    diag.start(const DiagEnv(appVersion: 't', os: 't', locale: 't', dpr: 1));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('diag-trace')));
    await tester.pump();
    expect(diag.traceTerminal, isTrue, reason: '기록 중에는 바뀌지 않는다');
  });

  group('터미널 출력 기록 저장', () {
    late Directory dir;
    final timers = <(Duration, void Function())>[];
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('pitwall-trace-');
      traceFile = () => File('${dir.path}${Platform.pathSeparator}diag${Platform.pathSeparator}terminal.jsonl');
      timers.clear();
      traceTimer = (d, f) {
        timers.add((d, f));
        return Timer(const Duration(days: 365), () {});
      };
    });
    tearDown(() async {
      // 남은 타이머를 끈다. 기록 위치가 없으면 파일은 건드리지 않는다.
      traceFile = () => null;
      await deleteStaleTerminalTrace();
      traceFile = defaultTraceFile;
      traceTimer = Timer.new;
      await dir.delete(recursive: true);
    });

    DiagSummary summaryWith(String out) {
      final r = DiagRecorder(
        addTimings: (_) {},
        removeTimings: (_) {},
        rss: () => 0,
        keyboard: () => '',
        displays: () => 1,
        viewDpr: () => 1,
        hookFrames: (_) => () {},
        watchWindow: (_) => () {},
      )..traceTerminal = true;
      r.start(const DiagEnv(appVersion: 't', os: 'Windows', locale: 'ko', dpr: 1));
      final p = r.trace!.begin(cols: 1, rows: 1, cursorX: 0, cursorY: 0, screen: const []);
      r.trace!.output(p, utf8.encode(out));
      return r.stop()!;
    }

    test('diag 폴더에 파일 하나로 덮어쓰고 요약에 경로와 크기를 적는다', () async {
      await saveTerminalTrace(summaryWith('first'));
      final s = summaryWith('second');
      await saveTerminalTrace(s);
      final f = traceFile()!;
      expect(s.tracePath, f.path);
      expect(s.traceNote, startsWith('terminal trace: ${f.path} ('));
      expect(dir.listSync(recursive: true).whereType<File>(), hasLength(1));
      final text = f.readAsStringSync();
      expect(text, startsWith('{"k":"env"'));
      // 글자는 가려서 남는다: "second" → "xxxxxx"(6자), "first" → "xxxxx".
      final out = [
        for (final l in const LineSplitter().convert(text))
          if ((jsonDecode(l) as Map)['k'] == 'out') utf8.decode(base64Decode((jsonDecode(l) as Map)['d'] as String)),
      ];
      expect(out, ['xxxxxx']);
    });

    test('저장한 진단 기록만 지우고 다른 경로면 거부한다', () async {
      final s = summaryWith('test');
      await saveTerminalTrace(s);
      final path = s.tracePath!;
      s.tracePath = dir.path;
      expect(await deleteTerminalTrace(s), isFalse);
      s.tracePath = path;
      expect(await deleteTerminalTrace(s), isTrue);
      expect(await File(path).exists(), isFalse);
      expect(s.tracePath, isNull);
    });

    test('같은 경로에 새로 쓴 기록은 이전 요약에서 삭제하지 않는다', () async {
      // 글자는 가려지므로 길이가 다른 출력으로 구분한다.
      final old = summaryWith('old');
      await saveTerminalTrace(old);
      await saveTerminalTrace(summaryWith('newer'));
      expect(await deleteTerminalTrace(old), isFalse);
      expect(await traceFile()!.exists(), isTrue);
    });

    test('기록기로 저장한 파일에 원래 글자가 남지 않는다', () async {
      final s = summaryWith('secret-TOKEN-123 한글');
      await saveTerminalTrace(s);
      final text = traceFile()!.readAsStringSync();
      final decoded = [
        for (final l in const LineSplitter().convert(text))
          if ((jsonDecode(l) as Map)['k'] == 'out') utf8.decode(base64Decode((jsonDecode(l) as Map)['d'] as String)),
      ].join();
      for (final word in ['secret', 'TOKEN', '123', '한글']) {
        expect(text, isNot(contains(word)));
        expect(decoded, isNot(contains(word)));
      }
      expect(decoded, 'xxxxxx-xxxxx-xxx 가가');
    });

    test('앱을 켤 때 24시간 지난 기록은 지우고 새 기록은 둔다', () async {
      final f = traceFile()!;
      await f.parent.create(recursive: true);
      await f.writeAsString('{}');
      final now = DateTime.now();
      await f.setLastModified(now.subtract(const Duration(hours: 23)));
      await deleteStaleTerminalTrace(now: now);
      expect(f.existsSync(), isTrue);
      await f.setLastModified(now.subtract(const Duration(hours: 25)));
      await deleteStaleTerminalTrace(now: now);
      expect(f.existsSync(), isFalse);
      // 파일이 없어도 조용히 넘어간다.
      await deleteStaleTerminalTrace(now: now);
    });

    test('앱을 켜 둔 채 24시간이 지나도 지운다: 남은 시간 뒤 한 번 다시 본다', () async {
      final f = traceFile()!;
      await f.parent.create(recursive: true);
      await f.writeAsString('{}');
      await f.setLastModified(DateTime.now().subtract(const Duration(hours: 23)));
      await deleteStaleTerminalTrace();
      expect(f.existsSync(), isTrue);
      final (left, fire) = timers.single;
      expect(left, lessThanOrEqualTo(const Duration(hours: 1)));
      expect(left, greaterThan(const Duration(minutes: 59)));
      // 그 시간이 지났다.
      await f.setLastModified(DateTime.now().subtract(const Duration(hours: 25)));
      fire();
      for (var i = 0; i < 50 && f.existsSync(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(f.existsSync(), isFalse);
      expect(timers, hasLength(1), reason: '지웠으면 다시 걸지 않는다');
    });

    test('기록을 쓰면 24시간 뒤에 지우도록 건다', () async {
      await saveTerminalTrace(summaryWith('x'));
      for (var i = 0; i < 50 && timers.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(timers.single.$1, greaterThan(const Duration(hours: 23)));
    });

    test('기록 위치를 모르거나 그 자리가 폴더면 아무것도 지우지 않는다', () async {
      final f = traceFile()!;
      await Directory(f.path).create(recursive: true);
      await deleteStaleTerminalTrace(now: DateTime.now().add(const Duration(days: 30)));
      expect(Directory(f.path).existsSync(), isTrue);
      traceFile = () => null;
      await deleteStaleTerminalTrace();
    });

    test('기록을 켜지 않았으면 아무것도 쓰지 않는다', () async {
      final s = DiagRecorder(
        addTimings: (_) {},
        removeTimings: (_) {},
        rss: () => 0,
        keyboard: () => '',
        displays: () => 1,
        viewDpr: () => 1,
        hookFrames: (_) => () {},
        watchWindow: (_) => () {},
      );
      s.start(const DiagEnv(appVersion: 't', os: 't', locale: 't', dpr: 1));
      final summary = s.stop()!;
      await saveTerminalTrace(summary);
      expect(summary.traceNote, isNull);
      expect(dir.listSync(), isEmpty);
    });
  });

  testWidgets('요약 창: 터미널 기록을 저장했으면 [폴더 열기]', (tester) async {
    final r = DiagRecorder(
      addTimings: (_) {},
      removeTimings: (_) {},
      rss: () => 0,
      keyboard: () => '',
      displays: () => 1,
      viewDpr: () => 1,
      hookFrames: (_) => () {},
      watchWindow: (_) => () {},
    );
    r.start(const DiagEnv(appVersion: 't', os: 't', locale: 't', dpr: 1));
    final plain = r.stop()!;
    final saved = (r..start(const DiagEnv(appVersion: 't', os: 't', locale: 't', dpr: 1))).stop()!
      ..trace = TerminalTrace(header: const {})
      ..tracePath = r'C:\x\diag\terminal.jsonl'
      ..traceNote = r'terminal trace: C:\x\diag\terminal.jsonl (1KB)';
    await tester.pumpWidget(
      MaterialApp(
        theme: themeFor(Palette.dark),
        home: const Material(child: SizedBox()),
      ),
    );
    final context = tester.element(find.byType(SizedBox));

    unawaited(showDiagSummary(context, plain));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('diag-open-folder')), findsNothing);
    Navigator.of(context).pop();
    await tester.pumpAndSettle();

    unawaited(showDiagSummary(context, saved));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('diag-open-folder')), findsOneWidget);
    expect(find.textContaining('terminal trace: '), findsOneWidget);
  });
}
