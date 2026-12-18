// 가운데 diff 리뷰 (M6.2): 줄 표시, 줄 댓글, 범위, 보내기 막힘·보내기, 닫기, 터미널 유지.

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/diff_types.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/state/review.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/common.dart' show PwButton;
import 'package:pitwall_app/ui/diff_review.dart';
import 'package:pitwall_app/ui/terminal_pane.dart';

import 'package:pitwall_app/i18n/strings.dart';

import 'language_test.dart' show expectClean;
import '../widget_test.dart' show FakeController, pumpApp, session;
import 'focus_split_test.dart' show connectFakeSocket, open, owned;

const root = r'C:\git\app';
const ko = KoStrings();

class _C extends FakeController {
  final sent = <(String, String, String)>[];
  bool sendOk = true;

  @override
  Future<bool> sendReview(Session s, String root, String message) async {
    sent.add((s.key, root, message));
    if (sendOk) review.clear(root);
    return sendOk;
  }
}

FileDiff fileDiff() => const FileDiff(
  path: 'src/a.rs',
  hunks: [
    Hunk(
      oldStart: 40,
      oldLines: 2,
      newStart: 40,
      newLines: 4,
      lines: [
        DiffLine(kind: LineKind.ctx, oldNo: 40, newNo: 40, text: 'fn login() {'),
        DiffLine(kind: LineKind.del, oldNo: 41, text: '    old();'),
        DiffLine(kind: LineKind.add, newNo: 41, text: '    let x = 1;'),
        DiffLine(kind: LineKind.add, newNo: 42, text: '    log(pw);'),
        DiffLine(kind: LineKind.add, newNo: 43, text: '    ok()'),
      ],
    ),
  ],
);

DiffList diffList() => const DiffList(
  root: root,
  base: 'origin/develop',
  auto: true,
  files: [DiffEntry(path: 'src/a.rs', status: 'modified', added: 3, removed: 1)],
);

void main() {
  late _C c;
  final s = session('taga1111', tag: 'taga1111', status: Status.idle, workspace: root);

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    c = _C();
    addTearDown(c.dispose);
    c.board.replace(const [], [s]);
    c.onDiff = (_, _) async => diffList();
    c.onFileDiff = (_, _, _) async => fileDiff();
    c.pty.connected((_) => true);
    c.openReview(s, root, 'src/a.rs');
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(extensions: const [Palette.dark]),
        home: Scaffold(
          body: DiffReview(controller: c, session: s, projectId: 'p1', target: c.reviewOf(s.key)!),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder line(String side, int no) => find.byKey(ValueKey('diff-line-$side-$no'));
  Finder add(String side, int no) => find.byKey(ValueKey('diff-add-$side-$no'));
  final input = find.byKey(const ValueKey('diff-comment-input'));
  final save = find.byKey(const ValueKey('diff-comment-save'));
  final send = find.byKey(const ValueKey('review-send'));

  Future<void> comment(WidgetTester tester, String side, int no, String text) async {
    await tester.tap(add(side, no));
    await tester.pumpAndSettle();
    await tester.enterText(input, text);
    await tester.tap(save);
    await tester.pumpAndSettle();
  }

  testWidgets('shows hunk lines with numbers', (tester) async {
    await pump(tester);
    expect(find.descendant(of: line('new', 41), matching: find.text('    let x = 1;')), findsOneWidget);
    expect(line('old', 41), findsOneWidget);
    expect(find.descendant(of: line('new', 41), matching: find.text('41')), findsOneWidget);
    expect(find.text('src/a.rs'), findsWidgets);
    expect(find.text(ko.diffVsBase('origin/develop')), findsOneWidget);
  });

  testWidgets('plus adds comment under line', (tester) async {
    await pump(tester);
    await comment(tester, 'new', 41, 'unwrap 말고 ?');
    expect(c.review.count(root), 1);
    final r = c.review.comments(root).single;
    expect((r.start, r.end, r.side, r.quoted), (41, 41, Side.added, '    let x = 1;'));
    expect(find.text('unwrap 말고 ?'), findsOneWidget);
    expect(find.text(ko.reviewCount(1, 1)), findsOneWidget);
  });

  testWidgets('comment on deleted line uses old number', (tester) async {
    await pump(tester);
    await comment(tester, 'old', 41, 'keep it');
    final r = c.review.comments(root).single;
    expect((r.start, r.side), (41, Side.removed));
  });

  testWidgets('shift click makes range', (tester) async {
    await pump(tester);
    await tester.tap(add('new', 42));
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.tap(add('new', 43));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    await tester.enterText(input, 'range');
    await tester.tap(save);
    await tester.pumpAndSettle();
    final r = c.review.comments(root).single;
    expect((r.start, r.end), (42, 43));
  });

  testWidgets('edit and delete a comment', (tester) async {
    await pump(tester);
    await comment(tester, 'new', 41, 'first');
    await tester.tap(find.byKey(const ValueKey('diff-comment-edit')));
    await tester.pumpAndSettle();
    await tester.enterText(input, 'second');
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(c.review.comments(root).single.text, 'second');
    await tester.tap(find.byKey(const ValueKey('diff-comment-delete')));
    await tester.pumpAndSettle();
    expect(c.review.count(root), 0);
  });

  testWidgets('send disabled with reason when typing or empty', (tester) async {
    await pump(tester);
    expect(tester.widget<PwButton>(send).onPressed, isNull);
    await comment(tester, 'new', 41, 'x');
    c.pty.input('taga1111', 'a');
    c.review.edit(root, c.review.comments(root).single, 'x'); // 다시 그리기
    await tester.pumpAndSettle();
    expect(find.text(ko.reviewTyping), findsOneWidget);
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(c.sent, isEmpty);
  });

  testWidgets('send calls controller and closes', (tester) async {
    await pump(tester);
    await comment(tester, 'new', 42, '비밀번호 로그 지워줘');
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(c.sent.single.$1, 'taga1111');
    expect(c.sent.single.$3, contains('src/a.rs:42'));
    expect(c.sent.single.$3, contains('  >     log(pw);'));
    expect(c.sent.single.$3, startsWith(ko.reviewHeader));
    expect(c.reviewOf('taga1111'), isNull);
  });

  testWidgets('close returns to terminal', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const ValueKey('review-close')));
    await tester.pumpAndSettle();
    expect(c.reviewOf('taga1111'), isNull);
  });

  testWidgets('reopen marks comments whose line changed', (tester) async {
    await pump(tester);
    await comment(tester, 'new', 41, 'x');
    c.onFileDiff = (_, _, _) async => const FileDiff(
      path: 'src/a.rs',
      hunks: [
        Hunk(
          oldStart: 40,
          oldLines: 0,
          newStart: 41,
          newLines: 1,
          lines: [DiffLine(kind: LineKind.add, newNo: 41, text: '    let x = 2;')],
        ),
      ],
    );
    await tester.tap(find.byKey(const ValueKey('review-file-src/a.rs')));
    await tester.pumpAndSettle();
    expect(c.review.comments(root).single.stale, isTrue);
    expect(find.text(ko.reviewStale), findsOneWidget);
  });

  testWidgets('terminal stays mounted under review', (tester) async {
    final app = await pumpApp(tester, sessions: [owned('taga1111', status: Status.idle)]);
    connectFakeSocket(app);
    app.onDiff = (_, _) async => diffList();
    app.onFileDiff = (_, _, _) async => fileDiff();
    await open(tester, 'taga1111');
    await tester.pumpAndSettle();
    expect(find.byType(TerminalPane), findsOneWidget);
    app.openReview(app.board.byKey('taga1111')!, root, 'src/a.rs');
    await tester.pumpAndSettle();
    expect(find.byType(DiffReview), findsOneWidget);
    expect(find.byType(TerminalPane), findsOneWidget);
    app.closeReview('taga1111');
    await tester.pumpAndSettle();
    expect(find.byType(DiffReview), findsNothing);
  });

  for (final lang in AppLanguage.values) {
    testWidgets('narrow pane does not overflow ${lang.name}', (tester) async {
      setLanguage(lang);
      addTearDown(() => setLanguage(AppLanguage.ko));
      await pump(tester);
      await comment(tester, 'new', 41, 'x');
      c.pty.input('taga1111', 'a');
      tester.view.physicalSize = const Size(560, 500);
      c.review.edit(root, c.review.comments(root).single, 'y');
      await tester.pumpAndSettle();
      expectClean(tester);
    });
  }
}
