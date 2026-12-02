// 상세의 담당자 바꾸기 (M6.5-J3, spec 2026-12-02-jira-easy §8): 열 때 빈 글자로 한 번(Server), 300ms 디바운스,
// 늦은 응답 버림, 고르면 한 번만 보내고 잠근다, 403·결과 모름 안내, 재시도 없음.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/client.dart';
import 'package:pitwall_app/api/jira_types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/i18n/strings.dart';

import '../state/jira_fake.dart';
import 'jira_workspace_view_test.dart' show pumpJira;
import 'language_test.dart' show expectClean;

/// 내 담당 목록에서 PW-1 상세를 연다.
Future<FakeWorkspaceApi> openDetail(WidgetTester tester, {Size size = const Size(1280, 800), bool light = false}) async {
  final (api, _) = await pumpJira(tester, size: size, light: light);
  await tester.tap(find.byKey(const ValueKey('jira-row-PW-1')));
  await tester.pumpAndSettle();
  return api;
}

void main() {
  tearDown(() => setLanguage(AppLanguage.ko));

  testWidgets('열면 빈 글자로 한 번 묻고, 칠 때는 300ms 뒤 한 번, 늦은 응답은 버린다', (tester) async {
    final api = await openDetail(tester);
    final first = Completer<List<JiraUser>>();
    api.pendingAssignable.add(first);
    await tester.tap(find.byKey(const ValueKey('jira-assignee')));
    await tester.pump();
    expect(api.calls.where((c) => c.startsWith('assignable:')), ['assignable:PW-1:']);
    await tester.enterText(find.byKey(const ValueKey('jira-assign-search')), 'ki');
    await tester.pump(const Duration(milliseconds: 100));
    expect(api.count('assignable:'), 1);
    await tester.pump(const Duration(milliseconds: 250));
    expect(api.calls.last, 'assignable:PW-1:ki');
    await tester.pump();
    expect(find.byKey(const ValueKey('jira-assign-acc:1')), findsOneWidget);
    first.complete(const [JiraUser(id: 'old', name: 'Old')]);
    await tester.pump();
    expect(find.byKey(const ValueKey('jira-assign-old')), findsNothing, reason: '늦은 응답은 버린다');
    expect(find.byKey(const ValueKey('jira-assign-acc:1')), findsOneWidget);
  });

  testWidgets('고르면 확인 없이 한 번 보내고, 보내는 동안 잠그고, 성공하면 상세를 다시 받는다', (tester) async {
    final api = await openDetail(tester);
    final gate = api.assignPending = Completer<void>();
    await tester.tap(find.byKey(const ValueKey('jira-assignee')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('jira-assign-acc:1')));
    await tester.pump();
    expect(api.calls.where((c) => c.startsWith('assign:')), ['assign:PW-1:acc:1']);
    expect(find.byKey(const ValueKey('jira-assign-busy')), findsOneWidget);
    final asks = api.count('assignable:');
    await tester.tap(find.byKey(const ValueKey('jira-assignee')));
    await tester.pump();
    expect(api.count('assignable:'), asks, reason: '잠겨 있으면 고르기 창이 열리지 않는다');
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-assign-busy')), findsNothing);
    expect(api.count('issue:PW-1'), 2);
    expect(api.count('assign:'), 1);
  });

  testWidgets('403이면 권한 없음, 결과를 모르면 확인 안내. 어느 쪽도 다시 보내지 않는다', (tester) async {
    final api = await openDetail(tester);
    api.assignError = const ApiException(403, 'forbidden');
    await tester.tap(find.byKey(const ValueKey('jira-assignee')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('jira-assign-acc:1')));
    await tester.pumpAndSettle();
    expect(find.text(ko.jiraAssignNoPerm), findsOneWidget);
    expect(api.count('assign:'), 1);
    expect(api.count('issue:PW-1'), 1);

    api.assignError = unknownResult;
    await tester.tap(find.byKey(const ValueKey('jira-assignee')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('jira-assign-acc:1')));
    await tester.pumpAndSettle();
    expect(find.text(ko.jiraAssignUnknown), findsOneWidget);
    expect(api.count('assign:'), 2);
    expect(api.count('issue:PW-1'), 2, reason: '결과를 모르면 상세만 다시 받는다');
  });

  for (final size in const [Size(1280, 800), Size(900, 700)]) {
    for (final light in [false, true]) {
      for (final lang in AppLanguage.values) {
        testWidgets('담당자 넘치지 않는다 ${size.width.toInt()} ${light ? 'light' : 'dark'} ${lang.name}', (tester) async {
          setLanguage(lang);
          final api = await openDetail(tester, size: size, light: light);
          api.assignError = const ApiException(403, 'forbidden');
          await tester.tap(find.byKey(const ValueKey('jira-assignee')));
          await tester.pumpAndSettle();
          expectClean(tester, reason: 'picker');
          await tester.tap(find.byKey(const ValueKey('jira-assign-acc:1')));
          await tester.pumpAndSettle();
          expectClean(tester, reason: 'error');
        });
      }
    }
  }
}
