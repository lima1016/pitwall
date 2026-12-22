// 가운데 diff 리뷰 (M6.2): 줄 표시, 줄 댓글, 범위, 보내기 막힘·보내기, 닫기, 터미널 유지.

import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey, rootBundle;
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
import 'focus_split_test.dart' show connectFakeSocket, inputs, open, owned;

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
  // 넘침 검사는 실제 글꼴 폭으로 본다. 테스트를 나눠 돌리거나(CI shard) 하나만 돌려도 같게 처음에 불러온다.
  setUpAll(() async {
    final loader = FontLoader('Pitwall Sans');
    for (final weight in ['Regular', 'Medium', 'SemiBold']) {
      loader.addFont(rootBundle.load('assets/fonts/PitwallSans-$weight.otf'));
    }
    await loader.load();
    await (FontLoader('JetBrains Mono')..addFont(rootBundle.load('assets/fonts/JetBrainsMono-Regular.ttf'))).load();
  });

  late _C c;
  final s = session('taga1111', tag: 'taga1111', status: Status.idle, workspace: root);

  Future<void> pump(WidgetTester tester, {DiffList? list}) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    c = _C();
    addTearDown(c.dispose);
    c.board.replace(const [], [s]);
    c.onDiff = (_, _) async => list ?? diffList();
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

  testWidgets('댓글 수정 중에는 전송과 전체 삭제를 막고 저장한 뒤 새 문구를 보낸다', (tester) async {
    await pump(tester);
    await comment(tester, 'new', 41, '저장한 원문');
    await tester.tap(find.byKey(const ValueKey('diff-comment-edit')));
    await tester.pumpAndSettle();
    await tester.enterText(input, '수정 중인 내용');
    await tester.pump();
    expect(find.text(ko.reviewFinishEdit), findsOneWidget);
    expect(tester.widget<PwButton>(find.byKey(const ValueKey('review-clear'))).onPressed, isNull);
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(c.sent, isEmpty);
    expect(tester.widget<TextField>(input).controller!.text, '수정 중인 내용');
    expect(c.review.count(root), 1);
    await tester.tap(save);
    await tester.pumpAndSettle();
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(c.sent.single.$3, contains('수정 중인 내용'));
    expect(c.sent.single.$3, isNot(contains('저장한 원문')));
  });

  testWidgets('분할 최소 크기에서 두 대상과 입력 중 안내를 표시해도 넘치지 않는다', (tester) async {
    await pump(tester);
    c.board.replace(const [], [
      s,
      session('tagb2222', tag: 'tagb2222', name: '동료', status: Status.idle, workspace: root),
    ]);
    c.pty.input(s.key, 'a');
    tester.view.physicalSize = const Size(240, 140);
    c.review.add(root, ReviewComment(path: 'src/a.rs', start: 41, end: 41, side: Side.added, text: '내용', quoted: '줄'));
    await tester.pumpAndSettle();
    expectClean(tester);
    expect(find.byKey(const ValueKey('review-send-to')).hitTestable(), findsOneWidget);
    expect(find.byKey(const ValueKey('review-reason')).hitTestable(), findsOneWidget);
    expect(send.hitTestable(), findsOneWidget);
  });

  testWidgets('좁은 분할 칸에서도 같은 작업 폴더의 두 세션 중에서 선택할 수 있다', (tester) async {
    await pump(tester);
    c.board.replace(const [], [
      s,
      session('tagb2222', tag: 'tagb2222', name: '팀원B', status: Status.idle, workspace: root),
    ]);
    c.review.add(root, ReviewComment(path: 'src/a.rs', start: 41, end: 41, side: Side.added, text: '내용', quoted: '줄'));
    for (final width in [320.0, 240.0]) {
      tester.view.physicalSize = Size(width, 500);
      await tester.pumpAndSettle();
      expectClean(tester);
      expect(find.byKey(const ValueKey('review-send-to')).hitTestable(), findsOneWidget);
      expect(send.hitTestable(), findsOneWidget);
    }
  });
  testWidgets('선택한 수신자가 종료되면 사용자가 다시 선택하기 전까지 전송 안 함', (tester) async {
    await pump(tester);
    final second = session('tagb2222', tag: 'tagb2222', name: '팀원B', status: Status.idle, workspace: root);
    c.board.replace(const [], [s, second]);
    await comment(tester, 'new', 41, 'B에게');
    await tester.tap(find.byKey(const ValueKey('review-send-to')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('팀원B').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('팀원B'), findsOneWidget);
    c.board.replace(const [], [
      s,
      session('tagb2222', tag: 'tagb2222', name: '팀원B', status: Status.ended, workspace: root),
    ]);
    c.review.edit(root, c.review.comments(root).single, 'B에게만');
    await tester.pumpAndSettle();
    expect(tester.widget<PwButton>(send).onPressed, isNull);
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(c.sent, isEmpty);
    await tester.tap(find.byKey(const ValueKey('review-send-to')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(s.name).last);
    await tester.pumpAndSettle();
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(c.sent.single.$1, s.key);
  });

  testWidgets('같은 탭에서 대화가 바뀌면 전송하지 않는다', (tester) async {
    await pump(tester);
    await comment(tester, 'new', 41, '원래 대화에만');
    c.board.replace(const [], [session('other', tag: s.key, status: Status.idle, workspace: root)]);
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(c.sent, isEmpty);
    expect(c.review.count(root), 1);
  });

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

  testWidgets('shift click upward quotes the first line', (tester) async {
    await pump(tester);
    await tester.tap(add('new', 43));
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.tap(add('new', 41));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    await tester.enterText(input, 'range');
    await tester.tap(save);
    await tester.pumpAndSettle();
    final r = c.review.comments(root).single;
    expect((r.start, r.end, r.quoted), (41, 43, '    let x = 1;'));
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

  testWidgets('[터미널로]와 [세션에 보내기]는 오른쪽 끝에 붙는다', (tester) async {
    await pump(tester);
    final right = tester.getTopRight(find.byType(DiffReview)).dx;
    // 머리 줄 오른쪽 여백(S.s2)과 아래 줄 여백(S.s3) 안쪽에 붙는다.
    expect(right - tester.getTopRight(find.byKey(const ValueKey('review-close'))).dx, lessThanOrEqualTo(16));
    expect(right - tester.getTopRight(send).dx, lessThanOrEqualTo(16));
  });

  testWidgets('close returns to terminal', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const ValueKey('review-close')));
    await tester.pumpAndSettle();
    expect(c.reviewOf('taga1111'), isNull);
  });

  testWidgets('reloads when the session finishes working', (tester) async {
    await pump(tester);
    await comment(tester, 'new', 41, 'x');
    Future<void> rebuild(Status st) => tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(extensions: const [Palette.dark]),
        home: Scaffold(
          body: DiffReview(
            controller: c,
            session: session('taga1111', tag: 'taga1111', status: st, workspace: root),
            projectId: 'p1',
            target: c.reviewOf('taga1111')!,
          ),
        ),
      ),
    );
    await rebuild(Status.working);
    await tester.pumpAndSettle();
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
    await rebuild(Status.idle);
    await tester.pumpAndSettle();
    expect(find.text('    let x = 2;'), findsOneWidget);
    expect(c.review.comments(root).single.stale, isTrue);
  });

  testWidgets('renamed file asks with its old path and the listed base', (tester) async {
    await pump(
      tester,
      list: const DiffList(
        root: root,
        base: 'origin/develop',
        auto: true,
        files: [
          DiffEntry(path: 'src/a.rs', status: 'modified', added: 3, removed: 1),
          DiffEntry(path: 'src/new.rs', oldPath: 'src/old.rs', status: 'renamed', added: 1, removed: 1),
        ],
      ),
    );
    expect(c.fileDiffCalls.first.base, isNull, reason: '목록이 오기 전에는 서버가 고른다');
    await tester.tap(find.byKey(const ValueKey('review-file-src/new.rs')));
    await tester.pumpAndSettle();
    expect(c.fileDiffCalls.last, (path: 'src/new.rs', oldPath: 'src/old.rs', base: 'origin/develop'));
    expect(c.diffCalls, hasLength(1), reason: '같은 root면 목록을 다시 읽지 않는다');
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
      tester.view.physicalSize = const Size(240, 550);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('diff-comment-edit')));
      await tester.tap(find.byKey(const ValueKey('diff-comment-edit')));
      await tester.pumpAndSettle();
      expect(input, findsOneWidget);
      expectClean(tester);
    });
  }

  testWidgets('esc closes review instead of reaching the terminal', (tester) async {
    final app = await pumpApp(tester, sessions: [owned('taga1111', status: Status.idle)]);
    final sent = connectFakeSocket(app);
    app.onDiff = (_, _) async => diffList();
    app.onFileDiff = (_, _, _) async => fileDiff();
    await open(tester, 'taga1111');
    await tester.pumpAndSettle();
    app.openReview(app.board.byKey('taga1111')!, root, 'src/a.rs');
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(app.reviewOf('taga1111'), isNull);
    expect(inputs(sent, 'taga1111'), isEmpty);
  });

  testWidgets('review of a hidden tab is not drawn', (tester) async {
    final app = await pumpApp(
      tester,
      sessions: [
        owned('taga1111', status: Status.idle),
        owned('tagb2222', status: Status.idle),
      ],
    );
    connectFakeSocket(app);
    app.onDiff = (_, _) async => diffList();
    app.onFileDiff = (_, _, _) async => fileDiff();
    await open(tester, 'taga1111');
    app.openReview(app.board.byKey('taga1111')!, root, 'src/a.rs');
    await tester.pumpAndSettle();
    expect(find.byType(DiffReview), findsOneWidget);
    await open(tester, 'tagb2222');
    await tester.pumpAndSettle();
    expect(find.byType(TerminalPane, skipOffstage: false), findsNWidgets(2), reason: 'A는 숨겨 둔 채 붙어 있다');
    expect(find.byType(DiffReview, skipOffstage: false), findsNothing);
    expect(app.reviewOf('taga1111'), isNotNull, reason: '돌아오면 다시 보인다');
  });
}
