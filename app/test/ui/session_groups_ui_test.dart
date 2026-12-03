// 사이드바 세션 그룹 (DESIGN.md 8.1 "세션 그룹"): 그룹 줄과 그 아래 세션, 접기, 끌어 옮기기,
// 오른쪽 클릭 메뉴로 옮기기, 그룹 풀기. 그룹이 없는 프로젝트는 예전 모양.

import 'package:flutter/gestures.dart' show kSecondaryMouseButton, PointerDeviceKind;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/main.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/state/board_controller.dart';

class GroupController extends BoardController {
  GroupController() : super(loadRuntime: () => const RuntimeMissing());

  final moves = <(String, String?)>[];
  final deleted = <String>[];
  final created = <(String, String, String?)>[];

  @override
  Future<bool> createGroup(String projectId, String name, {Session? move}) async {
    created.add((projectId, name, move?.id));
    return true;
  }

  @override
  Future<bool> moveToGroup(Session s, String? groupId) async {
    moves.add((s.id, groupId));
    return true;
  }

  @override
  Future<bool> deleteGroup(String projectId, String groupId) async {
    deleted.add('$projectId/$groupId');
    return true;
  }
}

Session session(String id, {String project = 'p1', String? group, Status status = Status.working}) => Session(
  id: id,
  projectId: project,
  workspace: r'C:\git\app',
  branch: 'b-$id',
  origin: const ObservedOrigin(),
  status: status,
  currentActivity: null,
  lastPrompt: null,
  pending: null,
  stale: false,
  startedAt: null,
  updatedAt: null,
  group: group,
);

const projects = [
  ProjectSummary(
    id: 'p1',
    name: 'app',
    path: r'C:\git\app',
    sessionCount: 0,
    waitingCount: 0,
    groups: [
      SessionGroup(id: 'g1', name: '대응'),
      SessionGroup(id: 'g2', name: '개발'),
    ],
  ),
  ProjectSummary(id: 'p2', name: 'web', path: r'C:\git\web', sessionCount: 0, waitingCount: 0),
];

Future<GroupController> pumpApp(WidgetTester tester, List<Session> sessions) async {
  tester.view.physicalSize = const Size(1400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final c = GroupController();
  addTearDown(c.dispose);
  c.board.replace(projects, sessions);
  c.debugSet(status: ConnectionStatus.open);
  final themes = ThemeController(SettingsStore(null));
  await themes.setChoice(ThemeChoice.dark);
  await tester.pumpWidget(PitwallApp(controller: c, theme: themes));
  return c;
}

Finder row(String id) => find.byKey(ValueKey('tree-session-$id'));
Finder header(String key) => find.byKey(ValueKey('tree-group-$key'));

Future<void> expand(WidgetTester tester, String id) async {
  await tester.tap(find.byKey(ValueKey('tree-chevron-$id')));
  await tester.pumpAndSettle();
}

double top(WidgetTester tester, Finder f) => tester.getTopLeft(f).dy;

final sessions = [session('s1', group: 'g2'), session('s2'), session('s3', group: 'g1'), session('w1', project: 'p2')];

void main() {
  testWidgets('그룹 줄(만든 순서) 아래 그 세션, "그룹 없음"은 마지막. 그룹 없는 프로젝트는 예전 모양', (tester) async {
    await pumpApp(tester, sessions);
    await expand(tester, 'p1');
    await expand(tester, 'p2');
    expect(header('p1-g1'), findsOneWidget);
    expect(header('p1-g2'), findsOneWidget);
    expect(header('p1-none'), findsOneWidget);
    expect(find.descendant(of: header('p1-g1'), matching: find.text('대응')), findsOneWidget);
    expect(find.descendant(of: header('p1-none'), matching: find.text(ko.groupNone)), findsOneWidget);
    // 대응 → s3, 개발 → s1, 그룹 없음 → s2
    final order = [header('p1-g1'), row('s3'), header('p1-g2'), row('s1'), header('p1-none'), row('s2')];
    for (var i = 1; i < order.length; i++) {
      expect(top(tester, order[i - 1]), lessThan(top(tester, order[i])), reason: '$i');
    }
    // p2는 그룹이 없어 그룹 줄이 없다.
    expect(row('w1'), findsOneWidget);
    expect(header('p2-none'), findsNothing);
  });

  testWidgets('그룹 줄을 누르면 그 그룹 세션만 접힌다', (tester) async {
    await pumpApp(tester, sessions);
    await expand(tester, 'p1');
    await tester.tap(find.text('대응'));
    await tester.pumpAndSettle();
    expect(row('s3'), findsNothing);
    expect(row('s1'), findsOneWidget);
    await tester.tap(find.text('대응'));
    await tester.pumpAndSettle();
    expect(row('s3'), findsOneWidget);
  });

  testWidgets('세션 줄을 끌어 그룹 줄에 놓으면 옮긴다. 다른 프로젝트 세션은 받지 않는다', (tester) async {
    final c = await pumpApp(tester, sessions);
    await expand(tester, 'p1');
    await tester.timedDrag(
      row('s2'),
      tester.getCenter(header('p1-g1')) - tester.getCenter(row('s2')),
      const Duration(milliseconds: 400),
    );
    await tester.pumpAndSettle();
    expect(c.moves, [('s2', 'g1')]);
    // 그냥 누르면 끌기가 아니라 열기.
    await tester.tap(row('s1'));
    await tester.pumpAndSettle();
    expect(c.moves, hasLength(1));
  });

  testWidgets('오른쪽 클릭 → 그룹으로 옮기기 → 그룹 / 그룹 없음 (지금 그룹은 막힘)', (tester) async {
    final c = await pumpApp(tester, sessions);
    await expand(tester, 'p1');
    await tester.tap(row('s1'), buttons: kSecondaryMouseButton, kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    await tester.tap(find.text(ko.groupMoveTo));
    await tester.pumpAndSettle();
    expect(find.text(ko.groupNewEllipsis), findsOneWidget);
    final current = tester.widget<MenuItemButton>(find.widgetWithText(MenuItemButton, '개발'));
    expect(current.onPressed, isNull, reason: '지금 그룹');
    await tester.tap(find.widgetWithText(MenuItemButton, ko.groupNone));
    await tester.pumpAndSettle();
    expect(c.moves, [('s1', null)]);
  });

  testWidgets('그룹 [⋯] → 그룹 풀기', (tester) async {
    final c = await pumpApp(tester, sessions);
    await expand(tester, 'p1');
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: tester.getCenter(header('p1-g2')));
    addTearDown(gesture.removePointer);
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: header('p1-g2'), matching: find.byIcon(Icons.more_horiz)));
    await tester.pumpAndSettle();
    await tester.tap(find.text(ko.groupUngroup));
    await tester.pumpAndSettle();
    expect(c.deleted, ['p1/g2']);
  });

  testWidgets('세션 오른쪽 클릭 → 새 그룹… → 이름 → 만들고 그 세션을 넣는다. 40자 넘으면 창 안 한 줄', (tester) async {
    final c = await pumpApp(tester, sessions);
    await expand(tester, 'p1');
    await tester.tap(row('s2'), buttons: kSecondaryMouseButton, kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    await tester.tap(find.text(ko.groupMoveTo));
    await tester.pumpAndSettle();
    await tester.tap(find.text(ko.groupNewEllipsis));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('group-name-field')), '가' * 41);
    await tester.tap(find.byKey(const ValueKey('group-name-save')));
    await tester.pumpAndSettle();
    expect(find.text(ko.tabRenameTooLong), findsOneWidget);
    expect(c.created, isEmpty);
    await tester.enterText(find.byKey(const ValueKey('group-name-field')), '  리뷰 ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(c.created, [('p1', '리뷰', 's2')]);
  });
}
