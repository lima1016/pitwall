import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/team_types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/common.dart' show PwButton;
import 'package:pitwall_app/ui/team_plan_card.dart';

const _plan = TeamPlan(
  tasks: [
    TeamTask(id: 1, title: '재현 테스트', spec: '-', assignee: '테스트'),
    TeamTask(id: 2, title: '빠진 테스트', spec: '-', assignee: 'db', deps: [1]),
    TeamTask(id: 3, title: '고치기', spec: '-', assignee: '리더'),
  ],
  newMembers: [
    NewMember(name: '테스트', face: 2),
    NewMember(name: 'db', face: 5),
  ],
);

Future<List<String>> _pump(
  WidgetTester tester, {
  TeamPlan plan = _plan,
  bool leader = true,
  List<String> members = const ['리더'],
}) async {
  final sent = <String>[];
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(extensions: [Palette.dark]),
      home: Scaffold(
        body: SizedBox(
          width: 700,
          child: TeamPlanCard(
            plan: plan,
            faceOf: (_) => 1,
            memberNames: members,
            onStart: () async {},
            onCancel: () async {},
            onReplan: leader ? (text) async => sent.add(text) : null,
          ),
        ),
      ),
    ),
  );
  return sent;
}

Finder _key(String k) => find.byKey(ValueKey(k));

void main() {
  testWidgets('removing_a_new_member_turns_start_into_replan', (tester) async {
    await _pump(tester);
    expect(_key('team-plan-replan'), findsNothing);
    await tester.tap(_key('team-plan-drop-db'));
    await tester.pump();
    expect(_key('team-plan-start'), findsNothing);
    expect(_key('team-plan-replan'), findsOneWidget);
    final title = tester.widget<Text>(
      find.descendant(of: _key('team-plan-task-2'), matching: find.textContaining('빠진 테스트')),
    );
    expect(title.style?.decoration, TextDecoration.lineThrough);
  });

  testWidgets('undo_brings_start_back', (tester) async {
    await _pump(tester);
    await tester.tap(_key('team-plan-drop-db'));
    await tester.pump();
    await tester.tap(_key('team-plan-undo-db'));
    await tester.pump();
    expect(_key('team-plan-start'), findsOneWidget);
    expect(_key('team-plan-replan'), findsNothing);
  });

  testWidgets('adding_a_member_checks_the_name', (tester) async {
    await _pump(tester);
    await tester.tap(_key('team-plan-add'));
    await tester.pump();
    Future<bool> canAdd(String name) async {
      await tester.enterText(_key('team-plan-add-name'), name);
      await tester.pump();
      return tester.widget<PwButton>(_key('team-plan-add-ok')).onPressed != null;
    }

    expect(await canAdd(''), isFalse);
    expect(await canAdd('a,b'), isFalse);
    expect(await canAdd('all'), isFalse);
    expect(await canAdd('db'), isFalse, reason: '새 팀원과 겹침');
    expect(await canAdd('리더'), isFalse, reason: '지금 팀원과 겹침');
    await canAdd('x' * 41);
    expect(tester.widget<TextField>(_key('team-plan-add-name')).controller!.text.length, 40, reason: '40자에서 막힌다');
    expect(await canAdd('qa'), isTrue);
    await tester.enterText(_key('team-plan-add-duty'), '테스트');
    await tester.tap(_key('team-plan-add-ok'));
    await tester.pump();
    expect(find.text('qa · 테스트'), findsOneWidget);
    expect(_key('team-plan-replan'), findsOneWidget);
  });

  testWidgets('add_hides_at_six_new_members', (tester) async {
    await _pump(tester);
    for (final name in ['a', 'b', 'c', 'd']) {
      await tester.tap(_key('team-plan-add'));
      await tester.pump();
      await tester.enterText(_key('team-plan-add-name'), name);
      await tester.pump();
      await tester.tap(_key('team-plan-add-ok'));
      await tester.pump();
    }
    // 계획의 2명 + 더한 4명 = 6명(서버 한도): 더 넣을 수 없다.
    expect(_key('team-plan-add'), findsNothing);
    await tester.tap(_key('team-plan-drop-db'));
    await tester.pump();
    expect(_key('team-plan-add'), findsOneWidget);
  });

  testWidgets('replan_sends_the_change_to_the_leader', (tester) async {
    final sent = await _pump(tester);
    await tester.tap(_key('team-plan-drop-db'));
    await tester.tap(_key('team-plan-add'));
    await tester.pump();
    await tester.enterText(_key('team-plan-add-name'), 'qa');
    await tester.enterText(_key('team-plan-add-duty'), '테스트');
    await tester.tap(_key('team-plan-add-ok'));
    await tester.pump();
    await tester.tap(_key('team-plan-replan'));
    await tester.pump();
    expect(sent, [
      ko.teamReplanText(const ['db'], const ['qa(테스트)']),
    ]);
    expect(sent.single, '팀원 조정: db 빼고 qa(테스트) 추가. 이 팀원으로 계획을 다시 내라.');
  });

  testWidgets('a_new_plan_clears_the_edits', (tester) async {
    await _pump(tester);
    await tester.tap(_key('team-plan-drop-db'));
    await tester.pump();
    await _pump(
      tester,
      plan: const TeamPlan(
        tasks: [TeamTask(id: 1, title: 't', spec: '-', assignee: 'qa')],
        newMembers: [NewMember(name: 'qa', face: 3)],
      ),
    );
    expect(_key('team-plan-start'), findsOneWidget);
    expect(_key('team-plan-replan'), findsNothing);
  });

  testWidgets('replan_is_disabled_without_a_leader', (tester) async {
    await _pump(tester, leader: false);
    await tester.tap(_key('team-plan-drop-db'));
    await tester.pump();
    expect(tester.widget<PwButton>(_key('team-plan-replan')).onPressed, isNull);
  });

  testWidgets('started_plan_has_no_member_edits', (tester) async {
    await _pump(
      tester,
      plan: const TeamPlan(
        started: true,
        tasks: [TeamTask(id: 1, title: 't', spec: '-', assignee: '리더')],
      ),
    );
    expect(_key('team-plan-add'), findsNothing);
    expect(_key('team-plan-drop-db'), findsNothing);
  });

  test('replan_text_drops_empty_parts', () {
    expect(ko.teamReplanText(const ['db'], const []), '팀원 조정: db 빼기. 이 팀원으로 계획을 다시 내라.');
    expect(ko.teamReplanText(const [], const ['qa']), '팀원 조정: qa 추가. 이 팀원으로 계획을 다시 내라.');
  });
}
