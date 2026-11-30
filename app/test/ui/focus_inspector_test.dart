// M6.0 크게 보기 검사 패널 (DESIGN.md 8.1 "M6.0 UI 개편" 크게 보기): 넓으면 오른쪽 340px 패널에 권한 요청과 세션 정보.
// 권한 버튼은 한 벌만(패널이 보이면 터미널 위 상자는 없다). 누르기 전 요청 0건, 누르면 1건. 변경 파일·리뷰·합치기는 없다.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/i18n/strings.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/ui/focus_inspector.dart';

import '../widget_test.dart' show answerable, pumpApp;
import 'language_test.dart' show expectClean;

final _started = DateTime.now().subtract(const Duration(minutes: 14, seconds: 10));

Session s(String id, {Status status = Status.working, PendingRequest? pending, String? tag, String? project = 'p1'}) => Session(
  id: id,
  projectId: project,
  workspace: r'C:\git\pitwall-wt-en',
  branch: 'feat/app-english',
  origin: tag == null ? const ObservedOrigin() : OwnedOrigin(tag),
  status: status,
  currentActivity: null,
  lastPrompt: null,
  pending: pending,
  stale: false,
  startedAt: _started,
  updatedAt: null,
);

Finder get inspector => find.byKey(const ValueKey('focus-inspector'));

void main() {
  testWidgets('넓은 창: 오른쪽 검사 패널에 세션 정보(kv)', (tester) async {
    final c = await pumpApp(tester, sessions: [s('tag-1', tag: 'tag-1')]);
    c.openSession(c.board.sessions.single);
    await tester.pump();
    expect(inspector, findsOneWidget);
    expect(tester.getSize(inspector).width, FocusInspector.width);
    String? kv(String key) => tester.widget<Text>(find.byKey(ValueKey('kv-$key'))).data;
    expect(kv('project'), 'app');
    expect(kv('worktree'), r'C:\git\pitwall-wt-en');
    expect(kv('branch'), 'feat/app-english');
    expect(kv('origin'), ko.originOwned);
    expect(kv('status'), ko.status(Status.working));
    final hm = '${_started.hour.toString().padLeft(2, '0')}:${_started.minute.toString().padLeft(2, '0')}';
    expect(kv('started'), '$hm · ${ko.elapsedFor(const Duration(minutes: 14))}');
    expect(find.byKey(const ValueKey('inspector-permission')), findsNothing);
    expect(find.byKey(const ValueKey('inspector-changes')), findsNothing, reason: '변경 파일은 M6.1/M6.2');
  });

  testWidgets('권한 요청: 패널에만 [허용] [거부…] 한 벌. 누르기 전 0건, 누르면 1건', (tester) async {
    final c = await pumpApp(tester, sessions: [s('tag-2', tag: 'tag-2', status: Status.needsPermission, pending: answerable)]);
    c.openSession(c.board.sessions.single);
    await tester.pump();
    final perm = find.byKey(const ValueKey('inspector-permission'));
    expect(perm, findsOneWidget);
    expect(find.descendant(of: perm, matching: find.text('Bash: rm -rf x')), findsOneWidget);
    expect(find.text(ko.permAllow), findsOneWidget, reason: '터미널 위 상자와 겹치지 않는다');
    await tester.pump(const Duration(seconds: 1));
    expect(c.answers, isEmpty);
    await tester.tap(find.descendant(of: perm, matching: find.text(ko.permAllow)));
    await tester.pump();
    expect(c.answers, [('tag-2', Decision.allow, null)]);
  });

  testWidgets('좁은 창: 패널 없이 예전처럼 터미널 위에 권한 상자', (tester) async {
    final c = await pumpApp(
      tester,
      size: const Size(1000, 700),
      sessions: [s('tag-3', tag: 'tag-3', status: Status.needsPermission, pending: answerable)],
    );
    c.openSession(c.board.sessions.single);
    await tester.pump();
    expect(inspector, findsNothing);
    expect(find.text(ko.permAllow), findsOneWidget);
  });

  testWidgets('분할 중: 패널은 활성 칸 세션 정보만, 권한 버튼은 칸 안에 한 벌', (tester) async {
    final c = await pumpApp(tester, sessions: [
      s('tag-4', tag: 'tag-4', status: Status.needsPermission, pending: answerable),
      s('tag-5', tag: 'tag-5'),
    ]);
    c.openSession(c.board.sessions.first);
    await tester.pump();
    await tester.tap(find.byTooltip(ko.splitRight));
    await tester.pump();
    expect(inspector, findsOneWidget);
    expect(find.byKey(const ValueKey('inspector-permission')), findsNothing);
    expect(find.text(ko.permAllow), findsOneWidget);
  });

  group('넘치지 않는다', () {
    for (final lang in AppLanguage.values) {
      for (final light in [false, true]) {
        for (final size in const [Size(1400, 900), Size(1200, 700)]) {
          testWidgets('${lang.name} ${light ? 'light' : 'dark'} ${size.width.toInt()}', (tester) async {
            setLanguage(lang);
            final t = ThemeController(SettingsStore(null));
            await t.setChoice(light ? ThemeChoice.light : ThemeChoice.dark);
            final long = 'x' * 200;
            final c = await pumpApp(tester, theme: t, size: size, sessions: [
              Session(
                id: 'obs1',
                projectId: 'p1',
                workspace: 'C:\\$long',
                branch: long,
                origin: const ObservedOrigin(),
                status: Status.needsPermission,
                currentActivity: long,
                lastPrompt: long,
                pending: PermissionPending(requestId: 'r', toolName: 'Bash', summary: 'Bash: $long'),
                stale: false,
                startedAt: _started,
                updatedAt: null,
              ),
            ]);
            c.openSession(c.board.sessions.single);
            await tester.pump();
            expect(inspector, findsOneWidget);
            expectClean(tester);
          });
        }
      }
    }
  });
}
