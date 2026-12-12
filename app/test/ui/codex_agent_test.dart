// 새 세션 창 에이전트 고르기, Codex 배지, 설정의 Codex 연결 칸 (DESIGN.md 4.8).

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/hooks_types.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/ui/new_session_dialog.dart';

import '../widget_test.dart' show pumpApp, session;

Session _codex(Session s) => Session(
  id: s.id,
  projectId: s.projectId,
  workspace: s.workspace,
  branch: s.branch,
  origin: s.origin,
  status: s.status,
  currentActivity: null,
  lastPrompt: null,
  pending: null,
  stale: false,
  startedAt: null,
  updatedAt: null,
  agent: Agent.codex,
);

void main() {
  testWidgets('new_session_dialog_sends_codex_agent: Codex를 고르고 시작하면 요청에 agent=codex', (tester) async {
    final c = await pumpApp(tester);
    c.onCreate = (req) => session('new', tag: 'tag-new');
    showNewSessionDialog(tester.element(find.byType(Scaffold).first), c, projectId: 'p1');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('new-agent-codex')));
    await tester.pumpAndSettle();
    expect(find.textContaining('codex'), findsWidgets, reason: '명령 미리 보기가 codex로 바뀐다');
    await tester.tap(find.text(ko.newSubmit));
    await tester.pumpAndSettle();
    expect(c.creates.single.$1.agent, Agent.codex);
  });

  testWidgets('Codex가 설치되어 있지 않으면 Codex 칸을 눌러도 Claude Code 그대로, 한 줄 안내', (tester) async {
    final c = await pumpApp(tester);
    c.onCreate = (req) => session('new', tag: 'tag-new');
    c.debugSetHooks(
      const HookStatus(state: HookState.unavailable, settingsPath: ''),
      agent: Agent.codex,
    );
    showNewSessionDialog(tester.element(find.byType(Scaffold).first), c, projectId: 'p1');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('new-agent-codex')));
    await tester.pumpAndSettle();
    expect(find.text(ko.newCodexMissing), findsOneWidget);
    await tester.tap(find.text(ko.newSubmit));
    await tester.pumpAndSettle();
    expect(c.creates.single.$1.agent, Agent.claude);
  });

  testWidgets('quick_start_uses_default_agent: 기본 에이전트가 Codex면 바로 시작도 Codex', (tester) async {
    final c = await pumpApp(tester);
    expect(c.quickRequest('p1').agent, Agent.claude);
    c.setDefaultAgent(Agent.codex);
    expect(c.quickRequest('p1').agent, Agent.codex);
  });

  testWidgets('새 세션 창의 처음 값은 기본 에이전트', (tester) async {
    final c = await pumpApp(tester);
    c.onCreate = (req) => session('new', tag: 'tag-new');
    c.setDefaultAgent(Agent.codex);
    showNewSessionDialog(tester.element(find.byType(Scaffold).first), c, projectId: 'p1');
    await tester.pumpAndSettle();
    await tester.tap(find.text(ko.newSubmit));
    await tester.pumpAndSettle();
    expect(c.creates.single.$1.agent, Agent.codex);
  });

  testWidgets('codex_badge_only_on_codex_sessions', (tester) async {
    await pumpApp(tester, sessions: [session('a'), _codex(session('b'))]);
    await tester.pump();
    expect(find.byKey(const ValueKey('agent-badge-b')), findsWidgets);
    expect(find.byKey(const ValueKey('agent-badge-a')), findsNothing);
  });

  testWidgets('codex_connect_shows_trust_line: 승인 전이면 /hooks 안내 한 줄', (tester) async {
    final c = await pumpApp(tester);
    c.debugSetHooks(
      const HookStatus(state: HookState.installed, settingsPath: r'C:\u\.codex\hooks.json', needsTrust: true),
      agent: Agent.codex,
    );
    await tester.tap(find.byKey(const ValueKey('topbar-settings')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byKey(const ValueKey('settings-nav-claude')));
    await tester.pump();
    expect(find.byKey(const ValueKey('settings-codex')), findsOneWidget);
    expect(find.text(ko.codexTrustLine), findsOneWidget);
    c.debugSetHooks(
      const HookStatus(state: HookState.installed, settingsPath: r'C:\u\.codex\hooks.json'),
      agent: Agent.codex,
    );
    await tester.pump();
    expect(find.text(ko.codexTrustLine), findsNothing);
  });
}
