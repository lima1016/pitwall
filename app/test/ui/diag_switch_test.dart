// 진단 기록: 세션 탭 전환을 재고, 사람이 치지 않은 포커스 알림은 입력으로 세지 않는다.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/pty.dart';
import 'package:pitwall_app/diag/diag_recorder.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/terminal_pane.dart';
import 'package:xterm2/xterm.dart';

import '../widget_test.dart' show pumpApp, session;

const _env = DiagEnv(appVersion: '1.1.0', os: 'windows', locale: 'ko_KR', dpr: 1);

void main() {
  tearDown(() => diag.stop());

  testWidgets('탭을 바꾸면 그 프레임과 터미널 몫을 한 번씩 남긴다', (tester) async {
    final c = await pumpApp(
      tester,
      sessions: [session('aaaa1111', tag: 'aaaa1111'), session('bbbb2222', tag: 'bbbb2222')],
    );
    c.openSession(c.board.byKey('aaaa1111')!);
    await tester.pump();
    diag.start(_env);
    c.openSession(c.board.byKey('bbbb2222')!);
    expect(diag.switching, isNotNull);
    await tester.pump();
    expect(diag.switching, isNull, reason: '그 프레임이 끝나면 닫는다');
    c.openSession(c.board.byKey('bbbb2222')!); // 같은 세션: 전환이 아니다
    await tester.pump();
    final s = diag.stop()!;
    expect(s.switchCount, 1);
    final w = s.slowSwitches.single;
    expect(w.how, 'new');
    expect(w.cols, greaterThan(0));
    expect(w.paintUs, greaterThan(0), reason: '새 터미널의 첫 그리기를 쟀다');
  });

  testWidgets('앞서 본 탭으로 돌아오면 붙여 둔 그리기 객체를 쓴다(warm)', (tester) async {
    final c = await pumpApp(
      tester,
      sessions: [session('aaaa1111', tag: 'aaaa1111'), session('bbbb2222', tag: 'bbbb2222')],
    );
    c.openSession(c.board.byKey('aaaa1111')!);
    await tester.pump();
    c.openSession(c.board.byKey('bbbb2222')!);
    await tester.pump();
    diag.start(_env);
    c.openSession(c.board.byKey('aaaa1111')!);
    await tester.pump();
    final w = diag.stop()!.slowSwitches.single;
    expect(w.how, 'warm');
    expect(w.cols, greaterThan(0));
  });

  testWidgets('터미널 포커스 알림(ESC[I)은 보내지만 입력 대기·미응답으로 세지 않는다', (tester) async {
    final sent = <Map<String, Object?>>[];
    final hub = PtyHub()..connected((msg) {
      sent.add(msg);
      return true;
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(extensions: const [Palette.dark]),
        home: Scaffold(body: TerminalPane(hub: hub, tag: 't1', readOnly: false)),
      ),
    );
    await tester.pump(const Duration(milliseconds: 150));
    diag.start(_env);
    final terminal = tester.widget<TerminalView>(find.byType(TerminalView)).terminal;
    terminal.write('\x1b[?1004h');
    sent.clear();
    terminal.focusInput(true);
    expect(sent.map((m) => m['data']), ['\x1b[I']);
    // 입력으로 셌다면 다음 출력이 "보낸 뒤 첫 출력"으로 잡힌다.
    hub.handleOutput('t1', base64Encode(utf8.encode('x')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(diag.stop()!.timeline.stageTimes['sendToFirstOutput'], isNull);
  });
}
