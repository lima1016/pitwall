// 크게 보기 정보 줄의 PR/MR 칸, 초안 창, CI 실패 상자 (DESIGN.md 9장 M6.5-3, 목업 github-pr.html).

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/pr_types.dart';
import 'package:pitwall_app/i18n/ko.dart';

import '../state/session_pr_test.dart' show FakePr;
import '../widget_test.dart' show pumpApp, session;
import 'focus_split_test.dart' show open;

Finder byKey(String k) => find.byKey(ValueKey(k));

Future<FakePr> pumpFocus(WidgetTester tester, SessionPr next) async {
  final f = FakePr()..next = next;
  await pumpApp(
    tester,
    sessions: [session('aaaa1111', tag: 'tttt1111'), session('bbbb2222', tag: 'tttt2222', workspace: r'C:\git\app2')],
    setup: (c) => c.prFake = f,
  );
  return f;
}

const _pr = PrInfo(number: 9, title: '로그인 재시도', state: PrState.open, draft: true, url: 'https://github.com/a/b/pull/9');

void main() {
  testWidgets('크게 보기를 열지 않으면 묻지 않는다. 연결된 저장소가 아니면 칸이 없다', (tester) async {
    final f = await pumpFocus(tester, const SessionPr(forge: null));
    expect(f.loads, 0);
    await open(tester, 'aaaa1111');
    await tester.pump();
    expect(f.loads, 1);
    expect(byKey('pr-create'), findsNothing);
    expect(byKey('pr-number'), findsNothing);
    expect(byKey('pr-refresh'), findsNothing);
  });

  testWidgets('PR이 없고 커밋이 있으면 [PR 만들기] → 초안 창 → [푸시하고 올리기] 한 번', (tester) async {
    final f = await pumpFocus(
      tester,
      const SessionPr(forge: Forge.github, branch: 'issue-142-login', base: 'main', ahead: 1, commits: ['fix: 재시도']),
    );
    await open(tester, 'aaaa1111');
    await tester.pump();
    expect(find.text(ko.prCreate(false)), findsOneWidget);

    await tester.tap(byKey('pr-create'));
    await tester.pumpAndSettle();
    expect(find.text(ko.prDialogTitle(false)), findsOneWidget);
    expect(find.text(ko.prCommits(1, false)), findsOneWidget);
    expect(tester.widget<TextField>(find.descendant(of: byKey('pr-title'), matching: find.byType(TextField))).controller!.text, 'fix: 재시도');

    f.next = const SessionPr(forge: Forge.github, branch: 'issue-142-login', base: 'main', ahead: 1, pushed: true, pr: _pr);
    await tester.tap(find.text(ko.prPushAndCreate));
    await tester.pumpAndSettle();
    expect(f.creates, [('main', 'fix: 재시도', 'Closes #142\n\n- fix: 재시도', true)]);
    expect(find.text(ko.prDialogTitle(false)), findsNothing);
    expect(find.text('#9 · ${ko.prDraft}'), findsOneWidget);
  });

  testWidgets('만들기 실패는 창 안 한 줄, 다시 보내지 않는다', (tester) async {
    final f = await pumpFocus(tester, const SessionPr(forge: Forge.gitlab, branch: 'b', base: 'main', ahead: 2, pushed: true));
    f.createFail = Exception('push rejected');
    await open(tester, 'aaaa1111');
    await tester.pump();
    await tester.tap(find.text(ko.prCreate(true)));
    await tester.pumpAndSettle();
    await tester.tap(find.text(ko.prCreateOnly));
    await tester.pumpAndSettle();
    expect(find.textContaining('push rejected'), findsOneWidget);
    expect(f.creates.length, 1);
    expect(find.text(ko.prDialogTitle(true)), findsOneWidget);
  });

  testWidgets('CI가 없는 저장소는 번호만, 통과면 초록 칩', (tester) async {
    final f = await pumpFocus(tester, const SessionPr(forge: Forge.github, branch: 'b', base: 'main', ahead: 1, pr: _pr, checks: CiChecks(state: CiState.none, jobs: [])));
    await open(tester, 'aaaa1111');
    await tester.pump();
    expect(byKey('pr-number'), findsOneWidget);
    expect(byKey('pr-ci'), findsNothing);

    f.next = const SessionPr(forge: Forge.github, branch: 'b', base: 'main', ahead: 1, pr: _pr, checks: CiChecks(state: CiState.pass, jobs: []));
    await tester.tap(byKey('pr-refresh'));
    await tester.pump();
    await tester.pump();
    expect(f.loads, 2);
    expect(find.text(ko.ciPass), findsOneWidget);
  });

  testWidgets('CI 실패 칩 → 상자: 실패 job 로그, [세션에 보내기]는 지시 + 로그 뒤 Enter', (tester) async {
    final f = await pumpFocus(
      tester,
      const SessionPr(
        forge: Forge.github,
        branch: 'b',
        base: 'main',
        ahead: 1,
        pr: _pr,
        checks: CiChecks(
          state: CiState.fail,
          jobs: [
            CiJob(id: '2', name: 'test', bucket: CiBucket.fail, hasLog: true),
            CiJob(id: '1', name: 'lint', bucket: CiBucket.pass),
          ],
        ),
      ),
    );
    f.logText = 'assert failed';
    await open(tester, 'aaaa1111');
    await tester.pump();
    expect(byKey('ci-box'), findsNothing);
    await tester.tap(find.text(ko.ciFail));
    await tester.pumpAndSettle();
    expect(byKey('ci-box'), findsOneWidget);
    expect(find.text('assert failed'), findsOneWidget);

    await tester.tap(byKey('ci-send'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(f.inputs, ['CI가 실패했어. 고쳐 줘 (test)\n\nassert failed', '\r']);
    expect(find.text(ko.ciSent), findsOneWidget);
    // 한 번만: 보낸 뒤에는 버튼이 막힌다.
    await tester.tap(byKey('ci-send'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(f.inputs.length, 2);
  });
}
