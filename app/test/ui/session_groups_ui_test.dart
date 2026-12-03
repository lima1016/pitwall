// 사이드바 세션 그룹 (DESIGN.md 8.1 "세션 그룹" v2): 그룹 없는 세션이 맨 위, 그룹 폴더, 접기, 끌어 넣기·빼기,
// 그룹 끌어 순서 바꾸기, 오른쪽 클릭 메뉴, 줄 안 이름 입력칸. 그룹이 없는 프로젝트는 예전 모양.

import 'package:flutter/gestures.dart' show kSecondaryMouseButton, PointerDeviceKind;
import 'package:flutter/services.dart' show LogicalKeyboardKey, SystemChannels;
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
  final renamed = <(String, String)>[];
  final groupMoves = <(String, int)>[];
  final renames = <(String, String?)>[];
  final stops = <String>[];

  @override
  Future<bool> renameSession(Session s, String? name) async {
    renames.add((s.id, name));
    return true;
  }

  @override
  Future<bool> stopSession(Session s) async {
    stops.add(s.id);
    return true;
  }

  @override
  Future<bool> renameGroup(String projectId, String groupId, String name) async {
    renamed.add((groupId, name));
    return true;
  }

  @override
  Future<bool> moveGroup(String projectId, String groupId, int position) async {
    groupMoves.add((groupId, position));
    return true;
  }

  @override
  Future<bool> createGroup(String projectId, String name, {Session? move}) async {
    created.add((projectId, name, move?.id));
    return true;
  }

  /// 서버처럼 `session.upserted`로 바뀐 세션을 돌려보낸다 (화면이 그 이벤트로 바뀌는지 본다).
  @override
  Future<bool> moveToGroup(Session s, String? groupId) async {
    moves.add((s.id, groupId));
    debugApplyLive(SessionUpserted(moved(s, groupId)));
    return true;
  }

  @override
  Future<bool> deleteGroup(String projectId, String groupId) async {
    deleted.add('$projectId/$groupId');
    return true;
  }
}

Session moved(Session s, String? group) => Session(
  id: s.id,
  projectId: s.projectId,
  workspace: s.workspace,
  branch: s.branch,
  origin: s.origin,
  status: s.status,
  currentActivity: s.currentActivity,
  lastPrompt: s.lastPrompt,
  pending: s.pending,
  stale: s.stale,
  startedAt: s.startedAt,
  updatedAt: s.updatedAt,
  group: group,
);

Session session(
  String id, {
  String project = 'p1',
  String? group,
  Status status = Status.working,
  bool owned = false,
}) => Session(
  id: id,
  projectId: project,
  workspace: 'C:\\git\\app-$id',
  branch: 'b-$id',
  origin: owned ? OwnedOrigin(id) : const ObservedOrigin(),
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
Finder header(String key) => find.byKey(ValueKey('group-head-$key'));
Finder folder(String key) => find.byKey(ValueKey('tree-group-$key'));

Future<void> rightClick(WidgetTester tester, Finder f) async {
  await tester.tap(f, buttons: kSecondaryMouseButton, kind: PointerDeviceKind.mouse);
  await tester.pumpAndSettle();
}

Future<void> dragTo(WidgetTester tester, Finder from, Offset to) async {
  final g = await tester.startGesture(tester.getCenter(from), kind: PointerDeviceKind.mouse);
  await tester.pump(const Duration(milliseconds: 50));
  final start = tester.getCenter(from);
  for (var i = 1; i <= 10; i++) {
    await g.moveTo(Offset.lerp(start, to, i / 10)!);
    await tester.pump(const Duration(milliseconds: 16));
  }
  await g.up();
  await tester.pumpAndSettle();
}

Future<void> expand(WidgetTester tester, String id) async {
  await tester.tap(find.byKey(ValueKey('tree-chevron-$id')));
  await tester.pumpAndSettle();
}

double top(WidgetTester tester, Finder f) => tester.getTopLeft(f).dy;

final sessions = [session('s1', group: 'g2'), session('s2'), session('s3', group: 'g1'), session('w1', project: 'p2')];

void main() {
  testWidgets('그룹 없는 세션이 맨 위(제목 줄 없음), 그다음 저장 순서 그룹 폴더. 그룹 없는 프로젝트는 예전 모양', (tester) async {
    await pumpApp(tester, sessions);
    await expand(tester, 'p1');
    await expand(tester, 'p2');
    expect(find.text('그룹 없음'), findsNothing);
    expect(find.descendant(of: header('p1-g1'), matching: find.text('대응')), findsOneWidget);
    expect(find.descendant(of: header('p1-g1'), matching: find.byIcon(Icons.folder_open_outlined)), findsOneWidget);
    // 그룹 없음 s2 → 대응 s3 → 개발 s1
    final order = [row('s2'), header('p1-g1'), row('s3'), header('p1-g2'), row('s1')];
    for (var i = 1; i < order.length; i++) {
      expect(top(tester, order[i - 1]), lessThan(top(tester, order[i])), reason: '$i');
    }
    // 그룹 안 세션은 한 단계 들어간다.
    double left(String id) => tester.getTopLeft(find.descendant(of: row(id), matching: find.text('b-$id'))).dx;
    expect(left('s3'), greaterThan(left('s2')));
    expect(row('w1'), findsOneWidget);
    expect(find.byKey(const ValueKey('tree-loose-p2')), findsNothing);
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

  testWidgets('세션을 그룹 폴더 아무 데나(그 그룹 세션 줄 위) 놓으면 그 그룹으로, 그냥 누르면 열기', (tester) async {
    final c = await pumpApp(tester, sessions);
    await expand(tester, 'p1');
    await dragTo(tester, row('s2'), tester.getCenter(row('s3')));
    expect(c.moves, [('s2', 'g1')]);
    // 접었다 펴지 않아도 곧바로 그 그룹 안에 보인다.
    expect(top(tester, row('s2')), greaterThan(top(tester, header('p1-g1'))));
    expect(top(tester, row('s2')), lessThan(top(tester, header('p1-g2'))));
    await tester.tap(row('s1'));
    await tester.pumpAndSettle();
    expect(c.moves, hasLength(1));
  });

  testWidgets('그룹 세션을 프로젝트 줄이나 그룹 없는 세션 줄에 놓으면 그룹에서 뺀다. 다른 프로젝트는 받지 않는다', (tester) async {
    final c = await pumpApp(tester, sessions);
    await expand(tester, 'p1');
    await expand(tester, 'p2');
    await dragTo(tester, row('s1'), tester.getCenter(find.text('app').first));
    await dragTo(tester, row('s3'), tester.getCenter(row('s2')));
    await dragTo(tester, row('s3'), tester.getCenter(row('w1')));
    expect(c.moves, [('s1', null), ('s3', null)]);
  });

  testWidgets('그룹 줄을 끌어 다른 그룹 위쪽 절반에 놓으면 그 앞으로 옮긴다', (tester) async {
    final c = await pumpApp(tester, sessions);
    await expand(tester, 'p1');
    await dragTo(tester, header('p1-g2'), tester.getTopLeft(folder('p1-g1')) + const Offset(60, 4));
    expect(c.groupMoves, [('g2', 0)]);
    await dragTo(tester, header('p1-g1'), tester.getBottomLeft(folder('p1-g2')) + const Offset(60, -4));
    expect(c.groupMoves, [('g2', 0), ('g1', 1)]);
  });

  testWidgets('세션 오른쪽 클릭 → 그룹으로 옮기기: 지금 그룹은 막힘, 그룹에서 빼기는 그룹에 있을 때만', (tester) async {
    final c = await pumpApp(tester, sessions);
    await expand(tester, 'p1');
    await rightClick(tester, row('s1'));
    await tester.tap(find.text(ko.groupMoveTo));
    await tester.pumpAndSettle();
    expect(tester.widget<MenuItemButton>(find.widgetWithText(MenuItemButton, '개발')).onPressed, isNull);
    await tester.tap(find.widgetWithText(MenuItemButton, ko.groupOut));
    await tester.pumpAndSettle();
    expect(c.moves, [('s1', null)]);
    await rightClick(tester, row('s2'));
    await tester.tap(find.text(ko.groupMoveTo));
    await tester.pumpAndSettle();
    expect(find.text(ko.groupOut), findsNothing);
    await tester.tap(find.widgetWithText(MenuItemButton, '대응'));
    await tester.pumpAndSettle();
    expect(c.moves.last, ('s2', 'g1'));
  });

  testWidgets('그룹 줄 오른쪽 클릭 → 그룹 풀기. [⋯]는 없다', (tester) async {
    final c = await pumpApp(tester, sessions);
    await expand(tester, 'p1');
    expect(find.descendant(of: header('p1-g2'), matching: find.byIcon(Icons.more_horiz)), findsNothing);
    await rightClick(tester, header('p1-g2'));
    await tester.tap(find.text(ko.groupUngroup));
    await tester.pumpAndSettle();
    expect(c.deleted, ['p1/g2']);
  });

  testWidgets('그룹 줄 오른쪽 클릭 → 이름 바꾸기: 그 줄이 입력칸, Enter 저장, Esc 취소', (tester) async {
    final c = await pumpApp(tester, sessions);
    await expand(tester, 'p1');
    await rightClick(tester, header('p1-g1'));
    await tester.tap(find.text(ko.tabRename));
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('group-name-field'));
    expect(find.descendant(of: header('p1-g1'), matching: field), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(field, findsNothing);
    expect(c.renamed, isEmpty);
    await rightClick(tester, header('p1-g1'));
    await tester.tap(find.text(ko.tabRename));
    await tester.pumpAndSettle();
    await tester.enterText(field, ' CS ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(c.renamed, [('g1', 'CS')]);
    expect(field, findsNothing);
  });

  testWidgets('세션 오른쪽 클릭 → 새 그룹… → 그룹들 아래 입력칸 → 만들고 그 세션을 넣는다. 40자에서 잘린다', (tester) async {
    final c = await pumpApp(tester, sessions);
    await expand(tester, 'p1');
    await rightClick(tester, row('s2'));
    await tester.tap(find.text(ko.groupMoveTo));
    await tester.pumpAndSettle();
    await tester.tap(find.text(ko.groupNewEllipsis));
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('group-name-field'));
    expect(field, findsOneWidget);
    expect(top(tester, field), greaterThan(top(tester, row('s1'))), reason: '그룹들 맨 아래');
    await tester.enterText(field, '가' * 41);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(c.created, [('p1', '가' * 40, 's2')]);
  });

  testWidgets('프로젝트 [⋯] 새 그룹: 빈 이름이면 아무것도 만들지 않는다', (tester) async {
    final c = await pumpApp(tester, sessions);
    await expand(tester, 'p2');
    await rightClick(tester, find.text('web').first);
    await tester.tap(find.text(ko.groupNew));
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('group-name-field'));
    expect(field, findsOneWidget);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(field, findsNothing);
    expect(c.created, isEmpty);
  });

  // 2026-12-04 사용자 요청 "세션 줄 메뉴에 세항목 넣자": 이름 바꾸기 · 작업 위치 경로 복사 · 세션 중지.
  testWidgets('세션 줄 오른쪽 클릭 → 이름 바꾸기: 탭과 같은 이름 창, 저장하면 보낸다', (tester) async {
    final c = await pumpApp(tester, sessions);
    await expand(tester, 'p1');
    await rightClick(tester, row('s2'));
    await tester.tap(find.text(ko.tabRename));
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('session-rename-field'));
    expect(field, findsOneWidget);
    await tester.enterText(field, ' 결제 ');
    await tester.tap(find.byKey(const ValueKey('session-rename-save')));
    await tester.pumpAndSettle();
    expect(c.renames, [('s2', '결제')]);
  });

  testWidgets('세션 줄 오른쪽 클릭 → 작업 위치 경로 복사: 그 세션의 작업 폴더', (tester) async {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await pumpApp(tester, sessions);
    await expand(tester, 'p1');
    await rightClick(tester, row('s3'));
    await tester.tap(find.text(ko.tabCopyPath));
    await tester.pumpAndSettle();
    expect(copied, [r'C:\git\app-s3']);
  });

  testWidgets('세션 중지는 살아 있는 owned 세션에만 있고, 확인창에서 [중지]를 눌러야 보낸다', (tester) async {
    final c = await pumpApp(tester, [
      session('o1', owned: true),
      session('o2', owned: true, status: Status.ended),
      session('w2'),
    ]);
    await expand(tester, 'p1');
    await rightClick(tester, row('w2'));
    expect(find.text(ko.sessionStop), findsNothing, reason: 'observed는 중지할 수 없다');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await rightClick(tester, row('o1'));
    await tester.tap(find.text(ko.sessionStop));
    await tester.pumpAndSettle();
    expect(c.stops, isEmpty, reason: '확인 전');
    await tester.tap(find.text(ko.stopConfirmButton));
    await tester.pumpAndSettle();
    expect(c.stops, ['o1']);
  });
}
