// Claude Code hook 연결 (#40).
// 카드는 missing/outdated일 때만, 미리 보기를 여는 것만으로는 쓰지 않고 [추가]를 눌러야 설치 1건.
// 설정 창 [연결 해제]는 확인 창에서 눌러야 1건.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/agent.dart';
import 'package:pitwall_app/api/hooks_types.dart';
import 'package:pitwall_app/i18n/ko.dart';

import '../widget_test.dart' show pumpApp;

const _path = r'C:\Users\u\.claude\settings.json';
const _card = ValueKey('hooks-connect-card');

HookPreview _preview({bool update = false}) => HookPreview(
  settingsPath: _path,
  backup: true,
  changes: [
    HookChange(event: 'SessionStart', command: '"C:/pitwall/pitwall.exe" hook SessionStart', update: update),
    HookChange(event: 'Stop', command: '"C:/pitwall/pitwall.exe" hook Stop', update: update),
  ],
);

void main() {
  testWidgets('첫 실행에서 두 도구를 살펴보고 연결을 미뤄도 설정을 쓰지 않는다', (tester) async {
    final c = await pumpApp(tester);
    c.firstRun = true;
    c.hooksPromptEnabled = true;
    c.debugSetHooks(const HookStatus(state: HookState.missing, settingsPath: _path));
    await tester.pumpAndSettle();
    expect(find.text(ko.setupTools), findsOneWidget);
    expect(find.text('Codex'), findsWidgets);
    await tester.tap(find.text(ko.setupLater));
    await tester.pumpAndSettle();
    expect(c.hookWrites, isEmpty);
    expect(find.text(ko.setupTools), findsNothing);
  });

  group('첫 실행이 아니면 연결 창을 자동으로 열지 않는다 (herdr처럼)', () {
    testWidgets('missing·outdated여도 창은 안 열리고 카드만 남는다', (tester) async {
      final c = await pumpApp(tester);
      c.hooksPromptEnabled = true;
      c.hookPreview = _preview();
      for (final state in [HookState.missing, HookState.outdated]) {
        c.debugSetHooks(HookStatus(state: state, settingsPath: _path));
        await tester.pumpAndSettle();
        expect(find.text(ko.hooksPreviewTitle), findsNothing, reason: '$state');
        expect(find.byKey(_card), findsOneWidget, reason: '$state');
      }
      expect(c.hookWrites, isEmpty);
    });

    testWidgets('카드를 눌러 연 창에서 [추가]를 누르면 설치 1건', (tester) async {
      final c = await pumpApp(tester);
      c.hooksPromptEnabled = true;
      c.hookPreview = _preview();
      c.debugSetHooks(const HookStatus(state: HookState.outdated, settingsPath: _path));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('hooks-connect')));
      await tester.pumpAndSettle();
      expect(find.text(ko.hooksPreviewTitle), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('hooks-add')));
      await tester.pumpAndSettle();
      expect(c.hookWrites, ['install']);
    });

    testWidgets('installed나 상태 모름이면 열지 않는다', (tester) async {
      final c = await pumpApp(tester);
      c.hooksPromptEnabled = true;
      c.debugSetHooks(const HookStatus(state: HookState.installed, settingsPath: _path));
      await tester.pumpAndSettle();
      expect(find.text(ko.hooksPreviewTitle), findsNothing);
      c.debugSetHooks(null);
      await tester.pumpAndSettle();
      expect(find.text(ko.hooksPreviewTitle), findsNothing);
    });
  });

  testWidgets('상태를 모르거나 installed면 카드가 없다', (tester) async {
    final c = await pumpApp(tester);
    expect(find.byKey(_card), findsNothing);
    c.debugSetHooks(const HookStatus(state: HookState.installed, settingsPath: _path));
    await tester.pump();
    expect(find.byKey(_card), findsNothing);
  });

  testWidgets('Codex는 outdated일 때만 다시 연결 카드(설치 안 함은 조용히)', (tester) async {
    const codexCard = ValueKey('codex-hooks-connect-card');
    final c = await pumpApp(tester);
    c.debugSetHooks(const HookStatus(state: HookState.installed, settingsPath: _path));
    c.debugSetHooks(const HookStatus(state: HookState.missing, settingsPath: 'h.json'), agent: Agent.codex);
    await tester.pump();
    expect(find.byKey(codexCard), findsNothing);
    c.debugSetHooks(const HookStatus(state: HookState.outdated, settingsPath: 'h.json'), agent: Agent.codex);
    await tester.pump();
    expect(find.byKey(codexCard), findsOneWidget);
    expect(find.text(ko.codexCardTitleOutdated), findsOneWidget);
    expect(find.byKey(_card), findsNothing);
  });

  testWidgets('missing이면 연결 카드, outdated면 다시 연결 제목', (tester) async {
    final c = await pumpApp(tester);
    c.debugSetHooks(const HookStatus(state: HookState.missing, settingsPath: _path));
    await tester.pump();
    expect(find.byKey(_card), findsOneWidget);
    expect(find.text(ko.hooksCardTitle), findsOneWidget);
    c.debugSetHooks(const HookStatus(state: HookState.outdated, settingsPath: _path));
    await tester.pump();
    expect(find.text(ko.hooksCardTitleOutdated), findsOneWidget);
  });

  testWidgets('[연결하기] → 미리 보기만으로는 쓰지 않는다. [취소]면 0건, [추가]면 1건 후 카드가 사라진다', (tester) async {
    final c = await pumpApp(tester);
    c.hookPreview = _preview();
    c.debugSetHooks(const HookStatus(state: HookState.missing, settingsPath: _path));
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('hooks-connect')));
    await tester.pumpAndSettle();
    expect(find.text(ko.hooksPreviewTitle), findsOneWidget);
    expect(find.byKey(const ValueKey('hooks-change-SessionStart')), findsOneWidget);
    expect(find.text(ko.hooksBackupNote), findsOneWidget);
    expect(c.hookWrites, isEmpty);

    await tester.tap(find.text(ko.permCancel));
    await tester.pumpAndSettle();
    expect(c.hookWrites, isEmpty);

    await tester.tap(find.byKey(const ValueKey('hooks-connect')));
    await tester.pumpAndSettle();
    // 카드 버튼과 미리보기 확인 버튼은 같은 이름.
    expect(find.descendant(of: find.byKey(const ValueKey('hooks-add')), matching: find.text(ko.hooksConnect)), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('hooks-add')));
    await tester.pumpAndSettle();
    expect(c.hookWrites, ['install']);
    expect(find.byKey(const ValueKey('hooks-done')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('hooks-close')));
    await tester.pumpAndSettle();
    expect(find.byKey(_card), findsNothing);
  });

  testWidgets('바뀔 것이 없으면 [추가]가 꺼져 있다', (tester) async {
    final c = await pumpApp(tester);
    c.hookPreview = const HookPreview(settingsPath: _path, changes: [], backup: true);
    c.debugSetHooks(const HookStatus(state: HookState.outdated, settingsPath: _path));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('hooks-connect')));
    await tester.pumpAndSettle();
    expect(find.text(ko.hooksNoChanges), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('hooks-add')), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(c.hookWrites, isEmpty);
  });

  testWidgets('설정 창: 상태 줄, [연결 해제]는 확인 창에서 눌러야 1건', (tester) async {
    final c = await pumpApp(tester);
    c.debugSetHooks(const HookStatus(state: HookState.installed, settingsPath: _path));
    await tester.tap(find.byKey(const ValueKey('topbar-settings')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    await tester.tap(find.byKey(const ValueKey('settings-nav-claude')));
    await tester.pump();
    expect(find.byKey(const ValueKey('settings-claude')), findsOneWidget);
    expect(find.text(ko.hooksStateInstalled), findsOneWidget);
    c.debugSetHooks(const HookStatus(state: HookState.installed, settingsPath: _path, otherCopy: true));
    await tester.pump();
    expect(find.text(ko.hooksStateOtherCopy), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('hooks-disconnect')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text(ko.hooksDisconnectConfirm), findsOneWidget);
    await tester.tap(find.text(ko.permCancel).last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(c.hookWrites, isEmpty);

    await tester.tap(find.byKey(const ValueKey('hooks-disconnect')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byKey(const ValueKey('hooks-disconnect-confirm')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(c.hookWrites, ['uninstall']);
    expect(find.text(ko.hooksStateMissing), findsOneWidget);
  });
}
