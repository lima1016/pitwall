// 사이드바 연결 줄의 "hook 미연결 · 연결하기" (DESIGN.md 2026-12-01).
// 보드 카드가 안 보이는 크게 보기에서도 보이고, 누르면 같은 미리 보기 대화상자. 여는 것만으로는 쓰지 않는다.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/hooks_types.dart';
import 'package:pitwall_app/i18n/ko.dart';

import '../widget_test.dart' show pumpApp, session;

const _path = r'C:\Users\u\.claude\settings.json';
const _line = ValueKey('sidebar-hooks-connect');

void main() {
  testWidgets('상태를 모르거나 installed면 없다. missing이면 크게 보기에서도 보인다', (tester) async {
    final c = await pumpApp(tester, sessions: [session('obsa1111')]);
    expect(find.byKey(_line), findsNothing);
    c.debugSetHooks(const HookStatus(state: HookState.installed, settingsPath: _path));
    await tester.pump();
    expect(find.byKey(_line), findsNothing);

    c.openSession(c.board.byKey('obsa1111')!);
    c.debugSetHooks(const HookStatus(state: HookState.missing, settingsPath: _path));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('hooks-connect-card')), findsNothing, reason: '보드 카드는 크게 보기에 없다');
    expect(find.byKey(_line), findsOneWidget);
    expect(find.byTooltip('${ko.hooksSidebarMissing} · ${ko.hooksConnect}'), findsOneWidget);

    c.debugSetHooks(const HookStatus(state: HookState.outdated, settingsPath: _path));
    await tester.pump();
    expect(find.byTooltip('${ko.hooksSidebarOutdated} · ${ko.hooksConnect}'), findsOneWidget);
  });

  testWidgets('누르면 미리 보기 대화상자. 여는 것만으로는 쓰지 않는다', (tester) async {
    final c = await pumpApp(tester);
    c.hookPreview = const HookPreview(
      settingsPath: _path,
      backup: true,
      changes: [HookChange(event: 'Stop', command: '"C:/pitwall/pitwall.exe" hook Stop', update: false)],
    );
    c.debugSetHooks(const HookStatus(state: HookState.missing, settingsPath: _path));
    await tester.pump();
    await tester.tap(find.byKey(_line));
    await tester.pumpAndSettle();
    expect(find.text(ko.hooksPreviewTitle), findsOneWidget);
    expect(c.hookWrites, isEmpty);
  });
}
