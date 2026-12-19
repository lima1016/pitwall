// 새 팀 창의 "리더 두기" (DESIGN.md 4.9): Claude 팀에만 보이고, 켜면 팀을 만든 뒤 리더 세션을 띄운다.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/client.dart' show ApiException;
import 'package:pitwall_app/api/launch_types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/ui/team_face.dart';

import 'team_sidebar_test.dart' show pumpApp, rightClick, sessions;

Future<void> openDialog(WidgetTester tester) async {
  await rightClick(tester, find.text('app').first);
  await tester.tap(find.text(ko.teamNew));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('leader_switch_hidden_for_codex', (tester) async {
    final c = await pumpApp(tester, sessions);
    await openDialog(tester);
    final sw = find.byKey(const ValueKey('team-leader-switch'));
    expect(sw, findsOneWidget);
    await tester.tap(find.descendant(of: sw, matching: find.byType(Switch)));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('team-leader-name')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('new-agent-codex')));
    await tester.pumpAndSettle();
    expect(sw, findsNothing);
    expect(find.byKey(const ValueKey('team-leader-name')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('new-agent-claude')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('team-leader-name')), findsNothing, reason: 'Codex로 갔다 오면 꺼져 있다');
    await tester.enterText(find.byKey(const ValueKey('team-name-field')), '온보딩');
    await tester.tap(find.byKey(const ValueKey('team-name-save')));
    await tester.pumpAndSettle();
    expect(c.requests, isEmpty);
  });

  testWidgets('leader_switch_sends_leader_member', (tester) async {
    final c = await pumpApp(tester, sessions);
    await openDialog(tester);
    await tester.tap(
      find.descendant(of: find.byKey(const ValueKey('team-leader-switch')), matching: find.byType(Switch)),
    );
    await tester.pumpAndSettle();
    final name = find.byKey(const ValueKey('team-leader-name'));
    expect(
      tester.widget<EditableText>(find.descendant(of: name, matching: find.byType(EditableText))).controller.text,
      ko.teamLeaderName,
    );
    await tester.tap(find.byKey(const ValueKey('team-face-2')));
    await tester.pumpAndSettle();
    expect(find.byType(TeamFacePicker), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('team-name-field')), '온보딩');
    await tester.tap(find.byKey(const ValueKey('team-name-save')));
    await tester.pumpAndSettle();
    expect(c.created, [('p1', '온보딩')]);
    final req = c.requests.single;
    expect(req.team, 'new');
    expect(req.location, LaunchLocation.mainFolder);
    expect(req.member, const TeamMemberSpec(name: '리더', face: 2, leader: true));
  });

  testWidgets('leader_launch_failure_keeps_team', (tester) async {
    final c = await pumpApp(tester, sessions);
    c.createError = const ApiException(409, 'leader_taken');
    await openDialog(tester);
    await tester.tap(
      find.descendant(of: find.byKey(const ValueKey('team-leader-switch')), matching: find.byType(Switch)),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('team-name-field')), '온보딩');
    await tester.tap(find.byKey(const ValueKey('team-name-save')));
    await tester.pumpAndSettle();
    expect(c.created, [('p1', '온보딩')]);
    expect(find.textContaining(ko.teamFailed('').trim()), findsOneWidget);
    expect(find.byKey(const ValueKey('team-name-save')), findsOneWidget, reason: '창은 남는다');
  });
}
