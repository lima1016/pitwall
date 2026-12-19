// 오른쪽 패널 [기록] 탭 (DESIGN.md M6.3-2).

import 'package:flutter/services.dart' show SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/restore_types.dart';
import 'package:pitwall_app/api/types.dart' show Agent;
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/state/board_controller.dart' show RightPanelTab;

import '../widget_test.dart' show session;
import 'focus_split_test.dart' show open;
import 'language_test.dart' show expectClean;
import 'right_panel_test.dart' show pumpWithGit, settle;

const _ko = KoStrings();

HistoryEntry entry(
  String id, {
  String? title,
  bool resumable = true,
  String cwd = r'C:\git\app',
  String? branch = 'main',
  Agent agent = Agent.claude,
}) => HistoryEntry(
      sessionId: id,
      agent: agent,
      projectId: 'p1',
      cwd: cwd,
      firstPrompt: 'prompt of $id',
      resumable: resumable,
      title: title,
      branch: branch,
      lastAt: DateTime.now().toUtc().subtract(const Duration(minutes: 5)),
    );

Finder historyTab() => find.byKey(const ValueKey('right-panel-tab-history'));

void main() {
  group('기록 탭', () {
    testWidgets('한 번 읽고 범위는 앱에서 거른다. 범위 이름은 브랜치·프로젝트 이름, 옆에 개수', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('obsa1111')], tab: RightPanelTab.history);
      c.onHistory = (projectId, path) async => [
        entry('s1', title: '로그인 고치기'),
        entry('s2'),
        entry('s3', title: '하위 폴더', cwd: 'C:/git/app/sub'),
        entry('s4', title: '다른 worktree', cwd: 'C:/git/app-login'),
        HistoryEntry(sessionId: 's5', projectId: 'p2', cwd: r'C:\git\web', firstPrompt: 'web', resumable: true, title: '다른 프로젝트'),
      ];
      await open(tester, 'obsa1111');
      await settle(tester);

      expect(c.historyCalls.toSet(), {(null, null)}, reason: '범위 없이 전체를 읽는다');
      final calls = c.historyCalls.length;
      Finder tab(String id) => find.byKey(ValueKey('history-scope-$id'));
      expect(find.descendant(of: tab('worktree'), matching: find.text('feat/obsa1111')), findsOneWidget, reason: '지금 세션의 브랜치');
      expect(find.descendant(of: tab('worktree'), matching: find.text('3')), findsOneWidget, reason: '하위 폴더 포함');
      expect(find.descendant(of: tab('project'), matching: find.text('app')), findsOneWidget, reason: '프로젝트 이름');
      expect(find.descendant(of: tab('project'), matching: find.text('4')), findsOneWidget);
      expect(find.descendant(of: tab('all'), matching: find.text(_ko.historyScopeAll)), findsOneWidget);
      expect(find.descendant(of: tab('all'), matching: find.text('5')), findsOneWidget);
      expect(find.text(_ko.historyScopeWorktree), findsNothing, reason: '"이 worktree" 말은 쓰지 않는다');

      expect(find.text('로그인 고치기'), findsOneWidget);
      expect(find.text('prompt of s2'), findsOneWidget, reason: '제목이 없으면 첫 프롬프트');
      expect(find.text('하위 폴더'), findsOneWidget);
      expect(find.text('다른 worktree'), findsNothing);

      await tester.tap(tab('project'));
      await settle(tester);
      expect(find.text('다른 worktree'), findsOneWidget);
      expect(find.text('다른 프로젝트'), findsNothing);

      await tester.tap(tab('all'));
      await settle(tester);
      expect(find.text('다른 프로젝트'), findsOneWidget);
      expect(c.historyCalls.length, calls, reason: '범위를 바꿔도 다시 읽지 않는다');
    });

    testWidgets('브랜치 이름이 길어도 넘치지 않고 말줄임, 전체 이름은 툴팁', (tester) async {
      final long = 'feat/${'a-very-long-branch-name-' * 5}';
      final c = await pumpWithGit(tester, sessions: [session('obsa1111', branch: long)], tab: RightPanelTab.history, size: const Size(1400, 700));
      c.onHistory = (_, _) async => [entry('s1')];
      await open(tester, 'obsa1111', name: long);
      await settle(tester);
      final tab = find.byKey(const ValueKey('history-scope-worktree'));
      expect(find.ancestor(of: tab, matching: find.byWidgetPredicate((w) => w is Tooltip && w.message == long)), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('history-scope-all')), matching: find.text(_ko.historyScopeAll)), findsOneWidget,
          reason: '전체는 줄지 않고 보인다');
      expectClean(tester);
    });

    testWidgets('펼치면 제목이 없어도 첫 프롬프트를 다 보인다', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('obsa1111')], tab: RightPanelTab.history);
      c.onHistory = (_, _) async => [entry('s2')];
      await open(tester, 'obsa1111');
      await settle(tester);
      expect(find.text('prompt of s2'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('history-row-s2')));
      await tester.pump();
      expect(find.text('prompt of s2'), findsNWidgets(2), reason: '줄(한 줄로 잘림)과 펼친 칸(전문)');
    });

    testWidgets('검색은 받은 목록을 거른다 (서버를 다시 부르지 않는다)', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('obsa1111')], tab: RightPanelTab.history);
      c.onHistory = (_, _) async => [entry('s1', title: '로그인 고치기'), entry('s2', branch: 'feat/api')];
      await open(tester, 'obsa1111');
      await settle(tester);
      final calls = c.historyCalls.length;

      await tester.enterText(find.byKey(const ValueKey('history-search')), 'feat/api');
      await tester.pump();
      expect(find.text('로그인 고치기'), findsNothing);
      expect(find.text('prompt of s2'), findsOneWidget);
      expect(c.historyCalls.length, calls);
    });

    testWidgets('펼쳐서 [이어서]를 누르면 그 세션만 이어서 열고 목록에서 뺀다. 실패하면 한 줄', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('obsa1111')], tab: RightPanelTab.history);
      c.onHistory = (_, _) async => [entry('s1'), entry('s2')];
      var fail = true;
      c.onResumeHistory = (e) async => fail ? '이어서 열지 못했습니다: boom' : null;
      await open(tester, 'obsa1111');
      await settle(tester);

      await tester.tap(find.byKey(const ValueKey('history-row-s1')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('history-resume-s1')));
      await settle(tester);
      expect(c.historyResumed, ['s1']);
      expect(find.text('이어서 열지 못했습니다: boom'), findsOneWidget);
      expect(find.byKey(const ValueKey('history-s1')), findsOneWidget);

      fail = false;
      await tester.tap(find.byKey(const ValueKey('history-resume-s1')));
      await settle(tester);
      expect(c.historyResumed, ['s1', 's1']);
      expect(find.byKey(const ValueKey('history-s1')), findsNothing);
      expect(find.byKey(const ValueKey('history-s2')), findsOneWidget);
    });

    testWidgets('폴더가 없으면 [이어서]가 꺼져 있고 명령은 복사할 수 있다', (tester) async {
      final copied = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      final c = await pumpWithGit(tester, sessions: [session('obsa1111')], tab: RightPanelTab.history);
      c.onHistory = (_, _) async => [entry('sub1', resumable: false, cwd: r'C:\git\app\gone')];
      await open(tester, 'obsa1111');
      await settle(tester);

      await tester.tap(find.byKey(const ValueKey('history-row-sub1')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('history-resume-sub1')));
      await settle(tester);
      expect(c.historyResumed, isEmpty);

      await tester.tap(find.byKey(const ValueKey('history-copy-command-sub1')));
      await tester.tap(find.byKey(const ValueKey('history-copy-id-sub1')));
      await tester.pump();
      expect(copied, ['claude --resume sub1', 'sub1']);
    });

    testWidgets('줄마다 에이전트 로고, Codex 대화는 codex 명령을 복사한다', (tester) async {
      final copied = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      final c = await pumpWithGit(tester, sessions: [session('obsa1111')], tab: RightPanelTab.history);
      c.onHistory = (_, _) async => [entry('cl1'), entry('cx1', agent: Agent.codex)];
      await open(tester, 'obsa1111');
      await settle(tester);

      expect(find.byKey(const ValueKey('history-agent-cl1-claude')), findsOneWidget);
      expect(find.byKey(const ValueKey('history-agent-cx1-codex')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('history-row-cx1')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('history-copy-command-cx1')));
      await tester.pump();
      expect(copied, ['codex resume cx1']);
    });

    testWidgets('못 읽으면 한 줄, 비어 있으면 [기록 없음]', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('obsa1111')], tab: RightPanelTab.history);
      c.onHistory = (_, _) async => [];
      await open(tester, 'obsa1111');
      await settle(tester);
      expect(find.text(_ko.historyEmpty), findsOneWidget);

      c.onHistory = (_, _) async => throw StateError('down');
      await tester.tap(find.byKey(const ValueKey('right-panel-refresh')));
      await settle(tester);
      expect(find.textContaining('기록을 읽지 못했습니다'), findsOneWidget);
      expect(historyTab(), findsOneWidget);
    });
  });

  group('끊긴 세션 (M6.3, 사이드바 [이어서 하기]를 옮김)', () {
    Resumable cut(String id, {String project = 'p1', String workspace = r'C:\git\app', String? branch = 'feat/cut'}) => Resumable(
      sessionId: id,
      projectId: project,
      workspace: workspace,
      location: 'worktree',
      lastStatus: 'idle',
      branch: branch,
      lastAt: DateTime.now().toUtc().subtract(const Duration(hours: 3)),
    );

    testWidgets('맨 위에 [끊김] 표시로 보인다. 기록에 같은 id가 있으면 한 줄로, 제목은 기록 것', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('obsa1111')], tab: RightPanelTab.history);
      c.onHistory = (_, _) async => [entry('s1', title: '새 기록'), entry('cut2', title: '끊긴 대화')];
      c.debugSetResumable([cut('cut1'), cut('cut2')]);
      await open(tester, 'obsa1111');
      await settle(tester);

      final rows = tester.widgetList<Container>(find.byWidgetPredicate((w) => w is Container && w.key is ValueKey<String> &&
          RegExp(r'^history-[^-]+$').hasMatch((w.key! as ValueKey<String>).value)));
      expect(rows.map((w) => (w.key! as ValueKey<String>).value).toList(), ['history-cut1', 'history-cut2', 'history-s1'],
          reason: '끊긴 세션이 맨 위, 같은 id는 한 줄');
      expect(find.text('끊긴 대화'), findsOneWidget);
      expect(find.text('feat/cut'), findsWidgets, reason: '기록에 없으면 브랜치 이름');
      expect(find.descendant(of: find.byKey(const ValueKey('history-cut1')), matching: find.text(_ko.historyInterrupted)), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('history-s1')), matching: find.text(_ko.historyInterrupted)), findsNothing);
      expect(find.descendant(of: find.byKey(const ValueKey('history-scope-worktree')), matching: find.text('3')), findsOneWidget,
          reason: '개수에 끊긴 세션도 든다');
    });

    testWidgets('[이어서]는 같은 위치 복원 API, 실패하면 한 줄. [지우기]는 목록에서만 뺀다', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('obsa1111')], tab: RightPanelTab.history);
      c.debugSetResumable([cut('cut1'), cut('cut2')]);
      var fail = true;
      c.onResume = (r) async => fail ? '이어서 열지 못했습니다: boom' : null;
      await open(tester, 'obsa1111');
      await settle(tester);

      await tester.tap(find.byKey(const ValueKey('history-row-cut1')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('history-resume-cut1')));
      await settle(tester);
      expect(c.resumed, ['cut1']);
      expect(c.historyResumed, isEmpty, reason: '기록 복원(cwd)이 아니라 끊긴 세션 복원');
      expect(find.text('이어서 열지 못했습니다: boom'), findsOneWidget);

      fail = false;
      await tester.tap(find.byKey(const ValueKey('history-resume-cut1')));
      await settle(tester);
      expect(c.resumed, ['cut1', 'cut1']);

      await tester.tap(find.byKey(const ValueKey('history-row-cut2')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('history-forget-cut2')));
      await settle(tester);
      expect(c.forgotten, ['cut2']);
      expect(find.byKey(const ValueKey('history-cut2')), findsNothing);
    });

    testWidgets('펼친 끊긴 줄의 버튼 4개가 패널 폭에서 한 줄에 든다', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('obsa1111')], tab: RightPanelTab.history);
      c.debugSetResumable([cut('cut1')]);
      await open(tester, 'obsa1111');
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('history-row-cut1')));
      await tester.pump();
      final keys = ['history-resume-cut1', 'history-forget-cut1', 'history-copy-id-cut1', 'history-copy-command-cut1'];
      final ys = {for (final k in keys) tester.getCenter(find.byKey(ValueKey(k))).dy.round()};
      expect(ys, hasLength(1), reason: '두 줄로 넘어가지 않는다');
    });

    testWidgets('범위·검색이 끊긴 줄에도 같다', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('obsa1111')], tab: RightPanelTab.history);
      c.debugSetResumable([
        cut('here'),
        cut('other-wt', workspace: r'C:\git\app-login', branch: 'feat/login'),
        cut('other-pr', project: 'p2', workspace: r'C:\git\web'),
      ]);
      await open(tester, 'obsa1111');
      await settle(tester);
      Finder row(String id) => find.byKey(ValueKey('history-$id'));
      expect(row('here'), findsOneWidget);
      expect(row('other-wt'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('history-scope-project')));
      await settle(tester);
      expect(row('other-wt'), findsOneWidget);
      expect(row('other-pr'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('history-scope-all')));
      await settle(tester);
      expect(row('other-pr'), findsOneWidget);

      await tester.enterText(find.byKey(const ValueKey('history-search')), 'login');
      await tester.pump();
      expect(row('other-wt'), findsOneWidget);
      expect(row('here'), findsNothing);
    });
  });
}
