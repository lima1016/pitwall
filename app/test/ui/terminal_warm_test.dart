// 탭 칸은 최근 본 탭 몇 개의 터미널 그리기 객체를 뒤에 붙여 둔다. 돌아올 때 글자 모양을 다시 계산하지 않는다.
// 숨은 동안은 그리지 않고 크기도 보내지 않는다.

import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/state/board_controller.dart' show AppView;
import 'package:pitwall_app/ui/terminal_keep.dart';
import 'package:pitwall_app/ui/terminal_pane.dart';
import 'package:xterm2/xterm.dart';

import '../widget_test.dart' show FakeController, pumpApp, session;

Finder _view(String tag) => find.descendant(
  of: find.byWidgetPredicate((w) => w is TerminalPane && w.tag == tag, skipOffstage: false),
  matching: find.byType(TerminalView, skipOffstage: false),
  skipOffstage: false,
);

Future<(FakeController, List<Map<String, Object?>>)> _open(WidgetTester tester) async {
  final c = await pumpApp(
    tester,
    sessions: [session('aaaa1111', tag: 'aaaa1111'), session('bbbb2222', tag: 'bbbb2222')],
  );
  final sent = <Map<String, Object?>>[];
  c.pty.connected((m) {
    sent.add(m);
    return true;
  });
  c.openSession(c.board.byKey('aaaa1111')!);
  await tester.pump();
  c.openSession(c.board.byKey('bbbb2222')!);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  return (c, sent);
}

List<String> _resized(List<Map<String, Object?>> sent, String tag) => [
  for (final m in sent)
    if (m['type'] == 'pty.resize' && m['session_id'] == tag) '${m['cols']}x${m['rows']}',
];

void main() {
  testWidgets('다른 탭으로 가도 앞 탭의 그리기 객체가 남고, 돌아오면 그것을 그대로 쓴다', (tester) async {
    final (c, _) = await _open(tester);
    expect(find.byType(TerminalView), findsOneWidget, reason: '보이는 것은 지금 탭 하나');
    expect(_view('aaaa1111'), findsOneWidget);
    final hidden = tester.renderObject(_view('aaaa1111'));

    c.openSession(c.board.byKey('aaaa1111')!);
    await tester.pump();
    expect(tester.renderObject(_view('aaaa1111')), same(hidden));
    expect(find.byType(TerminalView), findsOneWidget);
  });

  testWidgets('숨은 탭에 온 출력은 화면을 다시 그리지 않고, 돌아오면 보인다', (tester) async {
    final (c, _) = await _open(tester);
    await tester.pumpAndSettle();
    c.pty.handleOutput('aaaa1111', base64Encode(utf8.encode('hidden-out')));
    await tester.pump(const Duration(milliseconds: 300));
    final parked = tester.widget<TerminalView>(_view('aaaa1111')).terminal;
    expect(parked.buffer.lines[0].toString(), isNot(contains('hidden-out')), reason: '화면은 빈 터미널을 물고 있다');

    c.openSession(c.board.byKey('aaaa1111')!);
    await tester.pump();
    final shown = tester.widget<TerminalView>(_view('aaaa1111')).terminal;
    expect(shown.buffer.lines[0].toString(), contains('hidden-out'));
  });

  testWidgets('숨은 동안 진짜 터미널을 듣는 화면이 없다(출력이 와도 다시 그리지 않는다)', (tester) async {
    final c = await pumpApp(
      tester,
      sessions: [session('aaaa1111', tag: 'aaaa1111'), session('bbbb2222', tag: 'bbbb2222')],
    );
    c.openSession(c.board.byKey('aaaa1111')!);
    await tester.pump();
    final real = tester.widget<TerminalView>(_view('aaaa1111')).terminal;
    expect(real.listeners, isNotEmpty);
    c.openSession(c.board.byKey('bbbb2222')!);
    await tester.pump();
    expect(real.listeners, isEmpty);
    c.openSession(c.board.byKey('aaaa1111')!);
    await tester.pump();
    expect(real.listeners, isNotEmpty);
  });

  testWidgets('숨은 탭은 창 크기가 바뀌어도 크기를 보내지 않고, 보일 때 보낸다', (tester) async {
    final (c, sent) = await _open(tester);
    sent.clear();
    tester.view.physicalSize = const Size(1200, 800);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(_resized(sent, 'aaaa1111'), isEmpty);
    expect(_resized(sent, 'bbbb2222'), isNotEmpty);

    c.openSession(c.board.byKey('aaaa1111')!);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(_resized(sent, 'aaaa1111'), [_resized(sent, 'bbbb2222').last]);
  });

  testWidgets('숨은 동안 다시 그려야 할 일(reset)을 만나면 돌아올 때 새로 받는다', (tester) async {
    final (c, sent) = await _open(tester);
    c.pty.handleOutput('aaaa1111', base64Encode(utf8.encode('old')));
    await tester.pump();
    sent.clear();
    c.pty.handleOutput('aaaa1111', '', reset: true);
    await tester.pump();
    final hidden = tester.renderObject(_view('aaaa1111'));

    c.openSession(c.board.byKey('aaaa1111')!);
    await tester.pump();
    expect(
      sent.where((m) => m['type'] == 'pty.attach' && m['session_id'] == 'aaaa1111'),
      isNotEmpty,
      reason: '다시 붙어서 서버 화면을 받는다',
    );
    expect(tester.renderObject(_view('aaaa1111')), same(hidden), reason: '그리기 객체는 그대로');    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('붙여 두는 수는 숨은 탭 유지 개수를 따른다', (tester) async {
    final c = await pumpApp(
      tester,
      sessions: [for (final t in ['aaaa1111', 'bbbb2222', 'cccc3333']) session(t, tag: t)],
    );
    TerminalKeep.of(c.pty).capacity = 1;
    addTearDown(() => TerminalKeep.of(c.pty).capacity = 4);
    for (final t in ['aaaa1111', 'bbbb2222', 'cccc3333']) {
      c.openSession(c.board.byKey(t)!);
      await tester.pump();
    }
    expect(_view('aaaa1111'), findsNothing);
    expect(_view('bbbb2222'), findsOneWidget);
    expect(_view('cccc3333'), findsOneWidget);
  });

  testWidgets('15분 넘게 안 본 숨은 탭은 터미널과 그리기 객체를 버리고, 다시 열면 새로 만든다', (tester) async {
    final (c, _) = await _open(tester);
    final before = tester.renderObject(_view('aaaa1111'));
    await tester.pump(const Duration(minutes: 14));
    expect(_view('aaaa1111'), findsOneWidget, reason: '15분 전에는 그대로');

    await tester.pump(const Duration(minutes: 1, seconds: 1));
    await tester.pump();
    expect(_view('aaaa1111'), findsNothing);
    expect(TerminalKeep.of(c.pty).keptTags, isNot(contains('aaaa1111')), reason: '뒤 보관에도 남기지 않는다');

    c.openSession(c.board.byKey('aaaa1111')!);
    await tester.pump();
    expect(_view('aaaa1111'), findsOneWidget);
    expect(tester.renderObject(_view('aaaa1111')), isNot(same(before)));

    c.openSession(c.board.byKey('bbbb2222')!);
    await tester.pump();
    await tester.pump(const Duration(minutes: 14));
    expect(_view('aaaa1111'), findsOneWidget, reason: '다시 숨기면 처음부터 15분');
    await tester.pump(const Duration(minutes: 2));
    expect(_view('aaaa1111'), findsNothing);
  });

  testWidgets('크게 보기를 떠나도 숨은 시간은 이어서 재고, 15분이 지나면 남겨 둔 터미널을 뗀다', (tester) async {
    final (c, _) = await _open(tester);
    final keep = TerminalKeep.of(c.pty);
    await tester.pump(const Duration(minutes: 10));
    c.setView(AppView.dashboard);
    await tester.pump();
    expect(find.byType(TerminalView), findsNothing);
    expect(_view('aaaa1111'), findsOneWidget, reason: '화면 뒤 선반에 붙여 둔다');
    expect(_view('bbbb2222'), findsOneWidget);

    await tester.pump(const Duration(minutes: 5, seconds: 1));
    await tester.pump();
    expect(_view('aaaa1111'), findsNothing, reason: '칸 뒤에 숨어 있던 10분을 이어서 잰다');
    expect(_view('bbbb2222'), findsOneWidget);
    expect(keep.isExpired('aaaa1111'), isTrue);

    await tester.pump(const Duration(minutes: 10));
    await tester.pump();
    expect(_view('bbbb2222'), findsNothing, reason: '보고 있던 탭은 칸이 사라진 때부터 15분');
    expect(keep.keptTags, isEmpty);

    c.setView(AppView.board);
    c.openSession(c.board.byKey('aaaa1111')!);
    await tester.pump();
    expect(_view('aaaa1111'), findsOneWidget, reason: '다시 열면 새로 만든다');
    expect(keep.isExpired('aaaa1111'), isFalse);
  });

  testWidgets('대시보드에 갔다 와도 모든 탭의 그리기 객체를 그대로 쓴다', (tester) async {
    final (c, sent) = await _open(tester);
    final a = tester.renderObject(_view('aaaa1111')), b = tester.renderObject(_view('bbbb2222'));
    sent.clear();
    c.setView(AppView.dashboard);
    await tester.pump();
    expect(find.byType(TerminalView), findsNothing);
    tester.view.physicalSize = const Size(1200, 800);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(sent.where((m) => m['type'] == 'pty.resize'), isEmpty, reason: '선반에 있는 동안 크기를 보내지 않는다');

    c.setView(AppView.board);
    c.openSession(c.board.byKey('bbbb2222')!);
    await tester.pump();
    expect(tester.renderObject(_view('bbbb2222')), same(b));
    expect(tester.renderObject(_view('aaaa1111')), same(a), reason: '보이지 않는 탭도 칸이 이어받는다');
    c.openSession(c.board.byKey('aaaa1111')!);
    await tester.pump();
    expect(tester.renderObject(_view('aaaa1111')), same(a));
    expect(sent.where((m) => m['type'] == 'pty.attach'), isEmpty, reason: '새로 붙지 않는다');
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('다른 프로젝트에 갔다 와도 그리기 객체를 그대로 쓰고, 합쳐서 상한만큼만 붙여 둔다', (tester) async {
    final c = await pumpApp(
      tester,
      sessions: [
        session('aaaa1111', tag: 'aaaa1111', project: 'p1'),
        session('bbbb2222', tag: 'bbbb2222', project: 'p2'),
        session('cccc3333', tag: 'cccc3333', project: 'p2'),
      ],
    );
    Future<void> open(String t) async {
      c.openSession(c.board.byKey(t)!);
      await tester.pump();
    }

    await open('aaaa1111');
    final a = tester.renderObject(_view('aaaa1111'));
    await open('bbbb2222');
    expect(tester.renderObject(_view('aaaa1111')), same(a));
    expect(find.byType(TerminalView), findsOneWidget);
    await open('aaaa1111');
    expect(tester.renderObject(_view('aaaa1111')), same(a));
    expect(_view('bbbb2222'), findsOneWidget);

    TerminalKeep.of(c.pty).capacity = 1;
    addTearDown(() => TerminalKeep.of(c.pty).capacity = 4);
    await open('bbbb2222');
    await open('cccc3333');
    expect(_view('bbbb2222'), findsOneWidget);
    expect(_view('aaaa1111'), findsNothing);
  });

  testWidgets('숨은 시간이 다 된 직후 탭을 눌러도, 그 탭을 다시 숨기면 남긴다', (tester) async {
    final (c, _) = await _open(tester);
    final keep = TerminalKeep.of(c.pty);
    await tester.pump(const Duration(minutes: 14, seconds: 59));
    // 누른 뒤 다음 빌드 전에 시간이 다 된다.
    c.openSession(c.board.byKey('aaaa1111')!);
    await tester.pump(const Duration(seconds: 2));
    expect(keep.isExpired('aaaa1111'), isFalse, reason: '보이는 탭은 지난 시간을 지운다');

    c.openSession(c.board.byKey('bbbb2222')!);
    await tester.pump();
    expect(_view('aaaa1111'), findsOneWidget, reason: '다시 숨기면 바로 버리지 않는다');
    await tester.pump(const Duration(minutes: 14));
    expect(_view('aaaa1111'), findsOneWidget);
    await tester.pump(const Duration(minutes: 2));
    await tester.pump();
    expect(_view('aaaa1111'), findsNothing);
  });

  testWidgets('화면이 사라지면 숨은 탭 시계도 멈춘다(남는 타이머 없음)', (tester) async {
    final (c, _) = await _open(tester);
    await tester.pumpWidget(const SizedBox());
    expect(TerminalKeep.of(c.pty).keptTags, isNotEmpty);
    // 남은 타이머가 있으면 테스트 끝에서 실패한다.
  });
}
