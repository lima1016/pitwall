// [파일] 탭 [바뀐 것만]의 내보내기 (M6.2-2): 묶음, 고르기, 커밋·푸시·PR, 세션에 맡기기, 테마별 진행 표시줄.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/client.dart' show ApiException;
import 'package:pitwall_app/api/diff_types.dart';
import 'package:pitwall_app/api/pr_types.dart';
import 'package:pitwall_app/api/ship_types.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/state/board_controller.dart' show RightPanelTab;
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/ship_card.dart';

import '../widget_test.dart' show FakeController, session;
import 'focus_split_test.dart' show open;
import 'language_test.dart' show expectClean;
import 'right_panel_test.dart' show pumpWithGit, settle;

const ko = KoStrings();
const root = r'C:\git\app';

DiffList diffList() => const DiffList(
  root: root,
  base: 'origin/develop',
  auto: true,
  files: [
    DiffEntry(path: 'src/a.rs', status: 'modified', added: 4, removed: 1),
    DiffEntry(path: 'new.txt', status: 'added', added: 2),
    DiffEntry(path: 'committed.rs', status: 'added', added: 9),
  ],
);

void main() {
  final s = session('taga1111', tag: 'taga1111', status: Status.idle);

  Future<FakeController> pump(WidgetTester tester, ShipState ship) async {
    ShipCard.pushAfterCommit = false;
    final c = await pumpWithGit(tester, sessions: [s], tab: RightPanelTab.files, changed: const ['src/a.rs']);
    c.onDiff = (_, _) async => diffList();
    c.onShip = (_) async => ship;
    await open(tester, 'taga1111');
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('files-changed-only')));
    await settle(tester);
    return c;
  }

  Finder key(String k) => find.byKey(ValueKey(k));

  testWidgets('커밋 안 함·커밋함으로 묶고, 새 파일은 빼 둔 채 고른 파일만 커밋한다', (tester) async {
    final c = await pump(
      tester,
      const ShipState(branch: 'feat', remote: 'origin', changed: ['src/a.rs', 'new.txt']),
    );
    expect(key('ship-section-uncommitted'), findsOneWidget);
    expect(key('ship-section-committed'), findsOneWidget);
    expect(find.text(ko.shipNewFile), findsOneWidget);
    expect(find.text(ko.shipFiles(1)), findsOneWidget);
    expect(key('ship-rail-dot'), findsOneWidget);

    await tester.enterText(key('ship-message'), 'feat: a');
    await tester.pump();
    await tester.tap(key('ship-commit'));
    await settle(tester);
    final (r, paths, msg) = c.shipCommits.single;
    expect((r, msg), (root, 'feat: a'));
    expect(paths, ['src/a.rs']);
    expect(c.shipPushes, isEmpty);
    expectClean(tester);
  });

  testWidgets('묶음 칸으로 모두 고르고, ▾에서 커밋하고 푸시', (tester) async {
    final c = await pump(
      tester,
      const ShipState(branch: 'feat', remote: 'origin', changed: ['src/a.rs', 'new.txt']),
    );
    await tester.tap(key('ship-pick-all'));
    await settle(tester);
    expect(find.text(ko.shipFiles(2)), findsOneWidget);
    await tester.enterText(key('ship-message'), 'feat: both');
    await tester.pump();
    await tester.tap(key('ship-commit-menu'));
    await settle(tester);
    await tester.tap(key('ship-commit-push'));
    await settle(tester);
    expect(c.shipCommits.single.$2, ['src/a.rs', 'new.txt']);
    expect(c.shipPushes, [root]);
    expect(ShipCard.pushAfterCommit, isTrue, reason: '고른 것을 기억한다');
  });

  testWidgets('푸시는 같은 자리에서 한 번 더 묻는다', (tester) async {
    final c = await pump(
      tester,
      const ShipState(
        branch: 'feat',
        remote: 'origin',
        ahead: 2,
        commits: [ShipCommit(shortHash: 'a41c9e2', subject: 'feat: one'), ShipCommit(shortHash: '7d03b18', subject: 'docs: two')],
      ),
    );
    expect(find.textContaining('feat: one', findRichText: true), findsOneWidget);
    await tester.tap(key('ship-push'));
    await settle(tester);
    expect(c.shipPushes, isEmpty);
    expect(find.text(ko.shipPushAsk('origin/feat')), findsOneWidget);
    await tester.tap(key('ship-push-confirm'));
    await settle(tester);
    expect(c.shipPushes, [root]);
  });

  testWidgets('원격이 앞서 거절되면 세션에 맡긴다', (tester) async {
    final c = await pump(tester, const ShipState(branch: 'feat', remote: 'origin', ahead: 1));
    c.shipPushError = const ApiException(409, 'behind');
    await tester.tap(key('ship-push'));
    await settle(tester);
    await tester.tap(key('ship-push-confirm'));
    await settle(tester);
    expect(find.text(ko.shipBehind(0)), findsOneWidget);
    await tester.tap(key('ship-handoff'));
    await settle(tester);
    expect(c.handOffs.single, ('taga1111', ko.shipHandOffBehind('origin/feat')));
  });

  testWidgets('커밋 실패는 한 줄로, git 출력 끝줄을 보인다', (tester) async {
    final c = await pump(tester, const ShipState(branch: 'feat', remote: 'origin', changed: ['src/a.rs']));
    c.shipCommitError = const ApiException(422, 'failed', {'error': 'failed', 'detail': 'lint\nhook failed'});
    await tester.enterText(key('ship-message'), 'x');
    await tester.pump();
    await tester.tap(key('ship-commit'));
    await settle(tester);
    expect(find.text(ko.shipFailed('commit', 'failed', 'lint\nhook failed')), findsOneWidget);
    expect(find.text('커밋 못 함: hook failed'), findsOneWidget);
  });

  testWidgets('충돌은 맨 위 묶음과 [세션에 맡기기], 커밋 칸은 없다', (tester) async {
    final c = await pump(
      tester,
      const ShipState(
        branch: 'feat',
        remote: 'origin',
        operation: ShipOperation.merge,
        conflicts: ['src/a.rs'],
        changed: ['src/a.rs', 'new.txt'],
      ),
    );
    expect(key('ship-section-conflict'), findsOneWidget);
    expect(key('ship-message'), findsNothing);
    expect(find.text(ko.shipInProgress(ShipOperation.merge, 1)), findsOneWidget);
    await tester.tap(key('ship-handoff'));
    await settle(tester);
    expect(c.handOffs.single.$2, ko.shipHandOffConflict(ShipOperation.merge, ['src/a.rs']));
    expect(c.handOffs.single.$2, contains('- src/a.rs'));
  });

  testWidgets('올렸고 PR이 없으면 마지막 커밋 제목으로 PR, 기준은 비교 기준', (tester) async {
    final c = await pump(
      tester,
      const ShipState(branch: 'feat', remote: 'origin', pushed: true, github: true, subject: 'feat: title'),
    );
    expect(find.text('feat: title'), findsOneWidget);
    expect(find.text(ko.shipPrBase('develop')), findsOneWidget);
    await tester.tap(key('ship-create-pr'));
    await settle(tester);
    expect(c.shipPrs.single, (base: 'develop', title: 'feat: title', draft: false));
  });

  testWidgets('연결된 GitLab이면 [MR 만들기], 열린 MR은 !번호', (tester) async {
    final c = await pump(
      tester,
      const ShipState(branch: 'feat', remote: 'origin', pushed: true, gitlab: true, subject: 'feat: mr'),
    );
    expect(find.text(ko.shipCreateMr), findsOneWidget);
    await tester.tap(key('ship-create-pr'));
    await settle(tester);
    expect(c.shipPrs.single.title, 'feat: mr');
  });

  testWidgets('열린 MR은 !번호, 실패 수 없이 CI 실패', (tester) async {
    final c = await pumpWithGit(tester, sessions: [s], tab: RightPanelTab.files, changed: const []);
    c.pr = const PrChip(
      number: 12,
      title: 'feat: mr',
      url: 'https://gitlab.corp/g/app/-/merge_requests/12',
      state: PrState.open,
      ci: PrCi.fail,
      gitlab: true,
    );
    c.onDiff = (_, _) async => diffList();
    c.onShip = (_) async => const ShipState(branch: 'feat', remote: 'origin', pushed: true, gitlab: true);
    await open(tester, 'taga1111');
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('files-changed-only')));
    await settle(tester);
    expect(find.text('!12'), findsOneWidget);
    expect(find.text(ko.shipCiFail(0)), findsOneWidget);
    expect(ko.shipCiFail(0), isNot(contains('0')));
  });

  testWidgets('열린 PR은 번호와 검사 상태', (tester) async {
    final c = await pumpWithGit(tester, sessions: [s], tab: RightPanelTab.files, changed: const []);
    c.pr = const PrChip(number: 512, title: 'feat: x', url: 'https://github.com/o/r/pull/512', state: PrState.open, ci: PrCi.pending);
    c.onDiff = (_, _) async => diffList();
    c.onShip = (_) async => const ShipState(branch: 'feat', remote: 'origin', pushed: true, github: true);
    await open(tester, 'taga1111');
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('files-changed-only')));
    await settle(tester);
    expect(find.text('#512'), findsOneWidget);
    expect(find.text(ko.shipCiPending), findsOneWidget);
  });

  group('테마마다 다른 진행 표시줄', () {
    for (final (name, palette, style) in [
      ('기본', Palette.dark, 'dot'),
      ('그랑프리', Palette.grandPrixDark, 'sector'),
      ('낙서장', Palette.sketchbookLight, 'stamp'),
      ('숲', Palette.forestDark, 'stone'),
      ('파노라마', Palette.midnight, 'star'),
    ]) {
      testWidgets(name, (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: [palette]),
            home: const Scaffold(body: SizedBox(width: 320, child: ShipRail(step: 1, tone: RailTone.bad))),
          ),
        );
        expect(find.byKey(ValueKey('ship-rail-$style')), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });
}
