// 앱 대시보드 위젯: 보드/대시보드 전환, 돌아가기 칩, 다크·라이트·좁은 창에서 넘침 없음,
// M6.9 개편: 큰 숫자 타일 4개와 디스크 패널, 토큰·비용·세션 수·worktree 없음 (9장 M6.9 "앱 화면").

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/client.dart';
import 'package:pitwall_app/api/maintenance.dart';
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/main.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/state/board_state.dart';
import 'package:pitwall_app/state/maintenance_loader.dart';
import 'package:pitwall_app/ui/common.dart' show PwButton, PwIconButton;
import 'package:pitwall_app/ui/dashboard.dart' show StatTile;
import 'package:pitwall_app/ui/race_standings.dart' show raceOrder;


DiskItem disk(DiskItemId id, {int files = 2, int bytes = 2048, int protectedFiles = 0, bool approximate = false}) =>
    DiskItem(
  id: id,
  approximate: approximate,
  root: r'C:\x',
  totalBytes: bytes * 2,
  totalFiles: files * 2,
  removableBytes: bytes,
  removableFiles: files,
  protectedFiles: protectedFiles,
);

/// 네트워크·런너 없이 관리 패널에 답하는 가짜.
class FakeMaintenance implements MaintenanceBackend {
  final calls = <String>[];
  final cleaned = <Set<DiskItemId>>[];
  int? serverMem = 50 * 1024 * 1024;
  int removable = 2;

  /// 정리를 붙잡아 둔다(정리 중 화면 확인용).
  Completer<CleanReport>? cleanHold;
  Object? cleanErr;

  /// 상한에 걸려 멈춘 줄.
  Set<DiskItemId> approximate = {};

  /// 재기를 붙잡아 둔다(재는 중 화면 확인용).
  Completer<void>? diskHold;

  @override
  Future<DiskScan> diskScan(int days, {int historyDays = 7, bool refresh = false}) async {
    calls.add(refresh ? 'disk:$days:refresh' : 'disk:$days');
    if (historyDays != 7) calls.add('history:$historyDays');
    await diskHold?.future;
    return DiskScan(days: days, items: [
      for (final id in DiskItemId.values)
        disk(
          id,
          files: removable,
          protectedFiles: id == DiskItemId.claudeTranscripts ? 4 : 0,
          approximate: approximate.contains(id),
        ),
    ]);
  }

  @override
  Future<CleanReport> cleanDisk(Set<DiskItemId> ids, int days, {int historyDays = 7}) async {
    calls.add('clean:$days');
    if (historyDays != 7) calls.add('clean-history:$historyDays');
    cleaned.add(ids);
    final e = cleanErr;
    if (e != null) throw e;
    final h = cleanHold;
    if (h != null) return h.future;
    return const CleanReport(removedFiles: 5, removedBytes: 5000, skippedInUse: 2, skippedProtected: 0);
  }

  @override
  Future<ServerStatus> status() async {
    calls.add('status');
    return const ServerStatus(
      pid: 77,
      uptimeSecs: 7260,
      sessionsLive: 2,
      sessionsEnded: 1,
      ptysLive: 1,
      ptysExited: 3,
      ringBytes: 4096,
    );
  }

  @override
  Future<int?> serverMemory(int pid) async => serverMem;

  @override
  int appMemory() => 100 * 1024 * 1024;
}

class DashController extends BoardController {
  DashController() : super(loadRuntime: () => const RuntimeMissing());
  final fake = FakeMaintenance();

  @override
  MaintenanceBackend maintenanceBackend() => fake;
}

Session session(String id, {String? project = 'p1', Status status = Status.working}) => Session(
  id: id,
  projectId: project,
  workspace: r'C:\git\app',
  branch: 'feat/x',
  origin: const ObservedOrigin(),
  status: status,
  currentActivity: null,
  lastPrompt: null,
  pending: null,
  stale: false,
  startedAt: null,
  updatedAt: null,
);

const projects = [
  ProjectSummary(id: 'p1', name: 'app', path: r'C:\git\app', sessionCount: 0, waitingCount: 0),
  ProjectSummary(id: 'p2', name: 'web', path: r'C:\git\web', sessionCount: 0, waitingCount: 0),
];

final liveSessions = [
  session('s1', status: Status.needsPermission),
  session('s2', status: Status.working),
  session('s3', status: Status.starting, project: 'p2'),
  session('s4', status: Status.idle),
  session('s5', status: Status.failed),
];

Future<DashController> pump(
  WidgetTester tester, {
  List<Session> sessions = const [],
  ConnectionStatus status = ConnectionStatus.open,
  ThemeChoice theme = ThemeChoice.dark,
  ThemeController? styles,
  Size size = const Size(1400, 1400),
  void Function(DashController c)? setup,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final c = DashController();
  addTearDown(c.dispose);
  c.board.replace(projects, sessions);
  c.debugSet(status: status);
  setup?.call(c);
  final t = styles ?? ThemeController(SettingsStore(null));
  await t.setChoice(theme);
  await tester.pumpWidget(PitwallApp(controller: c, theme: t));
  return c;
}

Future<void> openDashboard(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('view-dashboard')));
  await tester.pumpAndSettle();
}

final head = find.byKey(const ValueKey('dash-head'));

String textOf(WidgetTester tester, String key) {
  final f = find.byKey(ValueKey(key));
  final w = tester.widget(f);
  if (w is Text) return w.data ?? w.textSpan!.toPlainText();
  final t = tester.widget<Text>(find.descendant(of: f, matching: find.byType(Text)).first);
  return t.data ?? t.textSpan!.toPlainText();
}

bool checked(WidgetTester tester, DiskItemId id) =>
    tester.widget<Checkbox>(find.byKey(ValueKey('disk-check-${id.wire}'))).value == true;

void main() {
  testWidgets('실시간 측정은 기본 꺼짐이고 디스크를 다시 재지 않으며 화면을 떠나면 해제된다', (tester) async {
    final c = await pump(tester);
    await openDashboard(tester);
    final toggle = find.byKey(const ValueKey('resource-live'));
    expect(tester.widget<Switch>(toggle).value, isFalse);
    await tester.tap(toggle);
    await tester.pump();
    await tester.pump(const Duration(seconds: 6));
    expect(tester.widget<Switch>(toggle).value, isTrue);
    expect(c.fake.calls.where((v) => v.startsWith('disk:')), hasLength(1));
    await tester.tap(find.byKey(const ValueKey('view-sessions')));
    await tester.pumpAndSettle();
    await openDashboard(tester);
    expect(tester.widget<Switch>(toggle).value, isFalse);
    await tester.tap(toggle);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(tester.widget<Switch>(toggle).value, isFalse);
  });

  testWidgets('Codex 상세는 기간별 파일 수를 보이고 선택을 바꾸지 않는다', (tester) async {
    await pump(tester);
    await openDashboard(tester);
    await tester.tap(find.byKey(const ValueKey('disk-detail-codex_cache')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('disk-breakdown-codex_cache')), findsOneWidget);
    expect(checked(tester, DiskItemId.codexCache), isFalse);
  });

  testWidgets('세로 창의 대시보드에서 세션과 정리 옵션이 넘치지 않는다', (t) async {
    await pump(t, size: const Size(480, 960), sessions: liveSessions);
    await openDashboard(t);
    expect(find.byKey(const ValueKey('dashboard')), findsOneWidget);
  });

  for (final mode in [ThemeChoice.dark, ThemeChoice.light]) {
    testWidgets('숲 ${mode.name}에서 상태별 목록과 두 열 디스크 패널을 보이고 좁으면 한 열로 돌아간다', (tester) async {
      final styles = ThemeController(SettingsStore(null));
      await styles.setPalette(PaletteChoice.forest);
      await pump(tester, styles: styles, sessions: liveSessions, theme: mode);
      expect(find.byKey(const ValueKey('forest-group-waiting')), findsOneWidget);
      expect(find.byKey(const ValueKey('race-number-s1')), findsNothing);
      await openDashboard(tester);
      expect(find.byKey(const ValueKey('grand-prix-standings')), findsNothing);
      expect(find.byType(StatTile), findsNWidgets(4));
      final temp = find.byKey(const ValueKey('disk-days-group'));
      final history = find.byKey(const ValueKey('disk-history-days-group'));
      expect(tester.getTopLeft(temp).dy, tester.getTopLeft(history).dy);
      tester.view.physicalSize = const Size(680, 810);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(temp).dy, lessThan(tester.getTopLeft(history).dy));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('무궁화 대시보드는 넓으면 두 묶음을 나란히, 좁으면 위아래로 배치한다', (tester) async {
    final styles = ThemeController(SettingsStore(null));
    await styles.setPalette(PaletteChoice.mugunghwa);
    await pump(tester, styles: styles, size: const Size(1440, 900));
    await openDashboard(tester);
    final temp = find.byKey(const ValueKey('disk-days-group'));
    final history = find.byKey(const ValueKey('disk-history-days-group'));
    expect(tester.getTopLeft(temp).dy, tester.getTopLeft(history).dy);
    expect(tester.getTopLeft(temp).dx, lessThan(tester.getTopLeft(history).dx));
    tester.view.physicalSize = const Size(790, 900);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(temp).dy, lessThan(tester.getTopLeft(history).dy));
    expect(tester.takeException(), isNull);
  });

  test('그랑프리 순위는 응답 대기와 오래된 갱신 순이며 세션을 지워도 다른 번호는 유지한다', () {
    final board = BoardState();
    Session waiting(String key, int day) => Session.fromJson({
      'id': key,
      'status': 'needs_input',
      'updated_at': '2026-12-0${day}T00:00:00Z',
    })!;
    final a = session('a'), b = waiting('b', 2), c = waiting('c', 1);
    board.replace(projects, [a, b, c]);
    expect(raceOrder(board, byNumber: false), [c, b, a]);
    expect(raceOrder(board, byNumber: true), [a, b, c]);
    final number = board.raceNumber(c);
    board.replaceSessions([c, session('d')]);
    expect(board.raceNumber(c), number);
  });

  testWidgets('작은 창에서도 순위표를 정렬하고 상태에 따라 거른다', (tester) async {
    final styles = ThemeController(SettingsStore(null));
    await styles.setPalette(PaletteChoice.grandPrix);
    await pump(tester, styles: styles, sessions: liveSessions, size: const Size(640, 820));
    await openDashboard(tester);
    await tester.tap(find.byKey(const ValueKey('race-sort-number')));
    await tester.pumpAndSettle();
    final filter = find.byKey(const ValueKey('race-filter-working'));
    await tester.ensureVisible(filter);
    await tester.pumpAndSettle();
    await tester.tap(filter);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('race-s1')), findsNothing);
    expect(find.byKey(const ValueKey('race-s2')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('그랑프리에서만 번호판·차량·순위표를 보이고 다른 스타일로 돌아가면 없앤다', (tester) async {
    final styles = ThemeController(SettingsStore(null));
    final c = await pump(tester, styles: styles, sessions: liveSessions);
    final car = find.byKey(const ValueKey('circuit-scenery'));
    final race = find.byKey(const ValueKey('grand-prix-standings'));
    final number = find.byKey(const ValueKey('race-number-s1'));
    expect(car, findsNothing);
    expect(number, findsNothing);
    await styles.setPalette(PaletteChoice.grandPrix);
    await tester.pumpAndSettle();
    expect(number, findsOneWidget);
    expect(find.byKey(const ValueKey('race-group-waiting')), findsOneWidget);
    expect(find.byKey(const ValueKey('board-project-p1')), findsNothing);
    expect(car, findsOneWidget);
    await openDashboard(tester);
    for (final choice in [ThemeChoice.dark, ThemeChoice.light]) {
      await styles.setChoice(choice);
      await tester.pumpAndSettle();
      expect(race, findsOneWidget);
      expect(find.byKey(const ValueKey('race-s1')), findsOneWidget);
      expect(find.byType(StatTile), findsNWidgets(4));
      expect(tester.takeException(), isNull);
    }
    for (final style in [PaletteChoice.basic, PaletteChoice.mugunghwa, PaletteChoice.forest]) {
      await styles.setPalette(style);
      await tester.pumpAndSettle();
      expect(car, findsNothing);
      expect(race, findsNothing);
    }
    await styles.setPalette(PaletteChoice.grandPrix);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('race-s1')));
    await tester.pumpAndSettle();
    expect(c.focusKey, 's1');
    expect(race, findsNothing);
  });

  testWidgets('사이드바 메뉴 [대시보드]·[세션]으로 오간다. 열 때 한 번만 잰다(타이머 없음)', (tester) async {
    final c = await pump(tester);
    expect(head, findsNothing);
    expect(c.fake.calls, isEmpty, reason: '대시보드를 열지 않으면 아무것도 돌지 않는다');

    await openDashboard(tester);
    expect(c.view, AppView.dashboard);
    expect(head, findsOneWidget);
    expect(c.fake.calls, unorderedEquals(['disk:1', 'status']));
    await tester.pump(const Duration(minutes: 5));
    expect(c.fake.calls.length, 2, reason: '저절로 다시 재지 않는다');

    await tester.tap(find.byKey(const ValueKey('view-sessions')));
    await tester.pumpAndSettle();
    expect(c.view, AppView.board);
    expect(head, findsNothing);
  });

  testWidgets('연결되지 않았으면 화면 메뉴가 없다', (tester) async {
    await pump(tester, status: ConnectionStatus.serverDown);
    expect(find.byKey(const ValueKey('view-dashboard')), findsNothing);
  });

  testWidgets('토큰·비용·세션 수·worktree가 없고 큰 숫자 타일 넷이 있다', (tester) async {
    await pump(tester, sessions: liveSessions);
    await openDashboard(tester);
    for (final word in ['토큰', '비용', 'token', 'Token', 'cost', 'Cost', r'$', 'worktree']) {
      expect(find.textContaining(word), findsNothing, reason: word);
    }
    // 기본 체크 세 항목 × 2 KB = 6 KB, 일곱 항목 전체 × 4 KB = 28 KB.
    expect(textOf(tester, 'tile-removable'), '6.0 KB');
    expect(find.text(ko.tileRemovableSub(6)), findsOneWidget);
    expect(textOf(tester, 'tile-disk'), '28.0 KB');
    expect(textOf(tester, 'tile-memory'), '150.0 MB');
    expect(find.text(ko.tileMemorySub('100.0 MB', '50.0 MB')), findsOneWidget);
    expect(textOf(tester, 'tile-terminals'), '1');
    expect(find.text(ko.tileTerminalsSub(3, ko.pwUptimeValue(7260))), findsOneWidget);
  });

  testWidgets('체크를 바꾸면 지울 수 있음 타일과 정리 버튼 크기가 따라 바뀐다', (tester) async {
    await pump(tester);
    await openDashboard(tester);
    expect(find.text(ko.diskCleanSized('6.0 KB')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('disk-check-claude_transcripts')));
    await tester.pumpAndSettle();
    expect(textOf(tester, 'tile-removable'), '8.0 KB');
    expect(find.text(ko.diskCleanSized('8.0 KB')), findsOneWidget);
  });

  testWidgets('디스크 줄의 이름·숫자·설명은 잘리지 않는다(좁은 창에서는 줄을 바꾼다)', (tester) async {
    for (final size in const [Size(1400, 1400), Size(820, 1400)]) {
      await pump(tester, size: size);
      await openDashboard(tester);
      for (final id in DiskItemId.values) {
        for (final key in ['disk-value-${id.wire}', 'disk-hint-${id.wire}']) {
          final text = tester.widget<Text>(find.byKey(ValueKey(key)));
          expect(text.overflow, isNot(TextOverflow.ellipsis), reason: key);
          expect(text.maxLines, isNull, reason: key);
        }
      }
      expect(find.text(ko.diskItemHint(DiskItemId.temp)), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('다시 연결되면(끊긴 동안 실패했을 수 있다) 다시 잰다. 끊긴 동안과 다른 변화에는 재지 않는다', (tester) async {
    final c = await pump(tester);
    await openDashboard(tester);
    expect(c.fake.calls, hasLength(2));
    c.debugSet(status: ConnectionStatus.reconnecting);
    await tester.pumpAndSettle();
    expect(c.fake.calls, hasLength(2), reason: '끊긴 동안은 부르지 않는다');
    c.debugSet(status: ConnectionStatus.open);
    await tester.pumpAndSettle();
    expect(c.fake.calls, hasLength(4));
    c.setBoardList(true);
    await tester.pumpAndSettle();
    expect(c.fake.calls, hasLength(4));
  });

  testWidgets('디스크 막대는 전체 대비 지울 수 있는 몫이고 옆에 "지울 수 있음 / 전체"', (tester) async {
    await pump(tester);
    await openDashboard(tester);
    final bar = tester.widget<FractionallySizedBox>(find.byKey(const ValueKey('disk-bar-temp')));
    expect(bar.widthFactor, 0.5);
    expect(textOf(tester, 'disk-value-temp'), '2.0 KB / 4.0 KB');
    expect(textOf(tester, 'disk-value-claude_transcripts'), '2.0 KB / 4.0 KB · ${ko.diskProtected(4)}');
  });

  testWidgets('디스크: 일곱 줄과 기본 체크(캐시·임시·백업), 보호 수는 체크포인트·대화 기록만', (tester) async {
    await pump(tester);
    await openDashboard(tester);
    for (final id in DiskItemId.values) {
      expect(find.byKey(ValueKey('disk-row-${id.wire}')), findsOneWidget);
    }
    expect(checked(tester, DiskItemId.claudeCache), isTrue);
    expect(checked(tester, DiskItemId.temp), isTrue);
    expect(checked(tester, DiskItemId.pitwallBackups), isTrue);
    expect(checked(tester, DiskItemId.claudeCheckpoints), isFalse);
    expect(checked(tester, DiskItemId.claudeTranscripts), isFalse);
  });

  testWidgets('기간을 바꾸면 그 기간으로 다시 잰다', (tester) async {
    final c = await pump(tester);
    await openDashboard(tester);
    await tester.tap(find.byKey(const ValueKey('disk-days-5-option')));
    await tester.pumpAndSettle();
    expect(c.fake.calls, contains('disk:5'));
  });

  testWidgets('두 묶음, 묶음마다 기간: 임시 파일 1/3/5, 대화·되돌리기 1/3/5/7(기본 7). 고르면 그 기간으로 잰다', (tester) async {
    final c = await pump(tester);
    await openDashboard(tester);
    Finder group(String k) => find.byKey(ValueKey('$k-group'));
    expect(find.descendant(of: group('disk-days'), matching: find.text(ko.diskGroupTemp)), findsOneWidget);
    expect(find.descendant(of: group('disk-history-days'), matching: find.text(ko.diskGroupHistory)), findsOneWidget);
    for (final d in [1, 3, 5]) {
      expect(find.byKey(ValueKey('disk-days-$d-option')), findsOneWidget);
    }
    expect(find.byKey(const ValueKey('disk-days-7-option')), findsNothing);
    for (final d in [1, 3, 5, 7]) {
      expect(find.byKey(ValueKey('disk-history-days-$d-option')), findsOneWidget);
    }
    // 각 항목은 해당 기간 선택기 아래에 둔다.
    double top(Finder f) => tester.getTopLeft(f).dy;
    final historyHead = top(group('disk-history-days'));
    expect(historyHead, top(group('disk-days')));
    final cache = find.byKey(const ValueKey('disk-check-codex_cache'));
    expect(tester.widget<Checkbox>(cache).value, isFalse);
    await tester.tap(cache);
    await tester.pumpAndSettle();
    expect(textOf(tester, 'tile-removable'), '8.0 KB');
    expect(tester.widget<Checkbox>(find.byKey(const ValueKey('disk-check-codex_transcripts'))).value, isFalse);
    for (final id in DiskItemId.values) {
      final row = top(find.byKey(ValueKey('disk-row-${id.wire}')));
      if (id.usesHistory) {
        expect(row, greaterThan(historyHead), reason: id.wire);
      } else {
        expect(row, greaterThan(top(group('disk-days'))), reason: id.wire);
      }
    }
    final three = find.byKey(const ValueKey('disk-history-days-3-option'));
    await tester.ensureVisible(three);
    await tester.tap(three);
    await tester.pumpAndSettle();
    expect(c.fake.calls, contains('history:3'));
  });

  testWidgets('[선택 항목 정리]는 디스크 줄들 아래 오른쪽', (tester) async {
    await pump(tester);
    await openDashboard(tester);
    final clean = tester.getCenter(find.byKey(const ValueKey('disk-clean')));
    final lastRow = tester.getBottomLeft(find.byKey(ValueKey('disk-row-${DiskItemId.claudeTranscripts.wire}')));
    expect(clean.dy, greaterThan(lastRow.dy));
    expect(clean.dx, greaterThan(tester.getCenter(find.byKey(const ValueKey('disk-panel'))).dx));
  });

  testWidgets('정리: 확인 창(크기·파일 수·되돌릴 수 없음) → 결과 줄 → 다시 잰다. 취소하면 아무것도 안 지운다', (tester) async {
    final c = await pump(tester);
    await openDashboard(tester);
    final clean = find.byKey(const ValueKey('disk-clean'));
    await tester.ensureVisible(clean);
    await tester.tap(clean);
    await tester.pumpAndSettle();
    // 체크한 세 항목 × 파일 2개 = 6개, 2 KB씩.
    final body = find.textContaining(ko.diskConfirm('6.0 KB', 6));
    expect(body, findsOneWidget);
    final summary = tester.widget<Text>(body).data!;
    expect(summary, contains(ko.diskItem(DiskItemId.claudeCache)));
    expect(summary, isNot(contains(ko.diskItem(DiskItemId.codexTranscripts))));
    await tester.tap(find.text(ko.permCancel));
    await tester.pumpAndSettle();
    expect(c.fake.cleaned, isEmpty);

    await tester.tap(clean);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirm-ok')));
    await tester.pumpAndSettle();
    expect(c.fake.cleaned.single, {DiskItemId.claudeCache, DiskItemId.temp, DiskItemId.pitwallBackups});
    // 가짜는 5개 지움(5000 B), 2개 사용 중. 버튼 자리가 초록 "비움", 왼쪽에 자세히.
    expect(find.byKey(const ValueKey('disk-clean')), findsNothing);
    expect(find.descendant(of: find.byKey(const ValueKey('disk-result')), matching: find.text(ko.diskFreed('4.9 KB'))), findsOneWidget);
    expect(find.text(ko.diskFreedDetail(5, 2)), findsOneWidget);
    expect(c.fake.calls.where((x) => x.startsWith('disk:')).length, 2);
    // 고른 줄에만 "비움", 지울 수 있음 타일은 초록 테두리.
    expect(find.byKey(const ValueKey('disk-mark-temp')), findsOneWidget);
    expect(find.byKey(const ValueKey('disk-mark-claude_transcripts')), findsNothing);
    expect(tester.widget<StatTile>(find.ancestor(of: find.byKey(const ValueKey('tile-removable')), matching: find.byType(StatTile))).highlight, isTrue);

    // 체크를 바꾸면 평소 버튼으로 돌아온다.
    await tester.tap(find.byKey(const ValueKey('disk-check-claude_transcripts')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('disk-result')), findsNothing);
    expect(find.byKey(const ValueKey('disk-mark-temp')), findsNothing);
    expect(find.byKey(const ValueKey('disk-clean')), findsOneWidget);
  });

  testWidgets('정리 중: 버튼은 "정리하는 중…"(잠김), 고른 줄은 "정리 중…", 나머지는 흐림, 기간 잠김, 움직임 없음', (tester) async {
    final hold = Completer<CleanReport>();
    final c = await pump(tester, setup: (c) => c.fake.cleanHold = hold);
    await openDashboard(tester);
    final clean = find.byKey(const ValueKey('disk-clean'));
    await tester.ensureVisible(clean);
    await tester.tap(clean);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirm-ok')));
    await tester.pump();
    await tester.pump();

    expect(tester.widget<PwButton>(find.byKey(const ValueKey('disk-cleaning'))).onPressed, isNull);
    expect(textOf(tester, 'disk-value-temp'), ko.diskRowCleaning);
    expect(tester.widget<Opacity>(find.byKey(const ValueKey('disk-row-claude_transcripts'))).opacity, lessThan(1));
    expect(tester.widget<Opacity>(find.byKey(const ValueKey('disk-row-temp'))).opacity, 1);
    expect(
      tester.widget<IgnorePointer>(find.ancestor(of: find.byKey(const ValueKey('disk-days-3-option')), matching: find.byType(IgnorePointer)).first).ignoring,
      isTrue,
    );
    await tester.pump(const Duration(seconds: 1));
    expect(tester.binding.hasScheduledFrame, isFalse, reason: '정리하는 동안 다시 그리지 않는다');

    hold.complete(const CleanReport(removedFiles: 1, removedBytes: 10, skippedInUse: 0, skippedProtected: 0));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('disk-result')), findsOneWidget);
    expect(c.fake.cleaned, hasLength(1));
  });

  testWidgets('정리 실패: 버튼 자리가 "실패 · 다시 시도", 이유 한 줄, 고른 줄은 "못 지움"', (tester) async {
    final c = await pump(tester, setup: (c) => c.fake.cleanErr = TimeoutException('x'));
    await openDashboard(tester);
    final clean = find.byKey(const ValueKey('disk-clean'));
    await tester.ensureVisible(clean);
    await tester.tap(clean);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirm-ok')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('disk-retry')), findsOneWidget);
    expect(find.text(ko.diskTimedOut), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('disk-mark-temp')), matching: find.text(ko.diskRowFailed)), findsOneWidget);
    // 다시 시도도 확인 창을 거친다.
    c.fake.cleanErr = null;
    await tester.tap(find.byKey(const ValueKey('disk-retry')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirm-ok')));
    await tester.pumpAndSettle();
    expect(c.fake.cleaned, hasLength(2));
    expect(find.byKey(const ValueKey('disk-result')), findsOneWidget);
  });

  testWidgets('아무것도 체크하지 않으면 [선택 항목 정리]가 꺼진다', (tester) async {
    await pump(tester);
    await openDashboard(tester);
    for (final id in [DiskItemId.claudeCache, DiskItemId.temp, DiskItemId.pitwallBackups]) {
      await tester.tap(find.byKey(ValueKey('disk-check-${id.wire}')));
    }
    await tester.pumpAndSettle();
    expect(tester.widget<PwButton>(find.byKey(const ValueKey('disk-clean'))).onPressed, isNull);
    expect(find.text(ko.diskNothingChecked), findsOneWidget, reason: '꺼진 이유를 보인다');
  });

  testWidgets('체크한 항목에 지울 파일이 없으면 버튼이 꺼지고 그 이유를 보인다', (tester) async {
    await pump(tester, setup: (c) => c.fake.removable = 0);
    await openDashboard(tester);
    expect(tester.widget<PwButton>(find.byKey(const ValueKey('disk-clean'))).onPressed, isNull);
    expect(find.text(ko.diskNothingOld(1)), findsOneWidget);
    // 줄에는 "0 B / …" 대신 왜 0인지.
    expect(textOf(tester, 'disk-value-temp'), ko.diskNoneOld(1, '4.0 KB'));
  });

  testWidgets('서버 메모리를 못 재면 "알 수 없음"', (tester) async {
    await pump(tester, setup: (c) => c.fake.serverMem = null);
    await openDashboard(tester);
    expect(find.text(ko.tileMemorySub('100.0 MB', ko.pwUnknown)), findsOneWidget);
  });

  testWidgets('[다시 재기]는 디스크(서버 캐시 건너뜀)와 상태를 다시 잰다', (tester) async {
    final c = await pump(tester);
    await openDashboard(tester);
    c.fake.calls.clear();
    await tester.tap(find.byKey(const ValueKey('dash-remeasure')));
    await tester.pumpAndSettle();
    expect(c.fake.calls, unorderedEquals(['disk:1:refresh', 'status']));
  });

  testWidgets('재는 동안 [다시 재기]는 꺼져 있고 눌러도 보내지 않는다', (tester) async {
    final c = await pump(tester, setup: (c) => c.fake.diskHold = Completer<void>());
    await openDashboard(tester);
    final button = find.byKey(const ValueKey('dash-remeasure'));
    expect(tester.widget<PwIconButton>(button).onPressed, isNull);
    await tester.tap(button, warnIfMissed: false);
    await tester.pump();
    expect(c.fake.calls.where((x) => x.startsWith('disk')), ['disk:1']);
    c.fake.diskHold!.complete();
    await tester.pumpAndSettle();
    expect(tester.widget<PwIconButton>(button).onPressed, isNotNull);
  });

  testWidgets('상한에 걸려 멈춘 줄(approximate)은 크기·수 앞에 "~", 그 줄이 든 합계도 "~"', (tester) async {
    await pump(tester, setup: (c) => c.fake.approximate = {DiskItemId.temp});
    await openDashboard(tester);
    expect(find.text('~2.0 KB / ~4.0 KB'), findsOneWidget, reason: '임시 폴더 줄');
    expect(find.textContaining('2.0 KB / 4.0 KB'), findsNWidgets(DiskItemId.values.length - 1), reason: '나머지 줄은 그대로');
    String tile(String key) => tester.widget<StatTile>(find.byWidgetPredicate((w) => w is StatTile && w.valueKey == key)).value;
    expect(textOf(tester, 'tile-disk'), startsWith('~'));
    expect(tile('tile-removable'), startsWith('~'), reason: '임시 폴더는 기본 체크');
    expect(find.textContaining(ko.tileRemovableSub(6, approx: true)), findsOneWidget);
  });

  testWidgets('돌아가기 칩: 크게 보기 중 대시보드에 오면 보이고, 누르면 그 세션 크게 보기', (tester) async {
    final s = session('abcdef1234', status: Status.idle);
    final c = await pump(tester, sessions: [s]);
    await openDashboard(tester);
    expect(find.byKey(const ValueKey('resume-chip')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('view-sessions')));
    await tester.pumpAndSettle();
    c.openSession(s);
    await tester.pumpAndSettle();
    expect(find.byKey(ValueKey('focus-tab-${s.key}')), findsOneWidget);

    await openDashboard(tester);
    expect(head, findsOneWidget);
    final chip = find.byKey(const ValueKey('resume-chip'));
    expect(chip, findsOneWidget);
    expect(find.descendant(of: chip, matching: find.text(ko.resume(s.name))), findsOneWidget);

    await tester.tap(chip);
    await tester.pumpAndSettle();
    expect(c.view, AppView.board);
    expect(find.byKey(ValueKey('focus-tab-${s.key}')), findsOneWidget);
  });

  testWidgets('범위를 고르거나 세션을 열면 보드로 돌아간다', (tester) async {
    final s = session('s1');
    final c = await pump(tester, sessions: [s]);
    await openDashboard(tester);
    c.setFilter(const ProjectFilter('p1'));
    await tester.pumpAndSettle();
    expect(c.view, AppView.board);
    expect(head, findsNothing);

    c.setView(AppView.dashboard);
    c.openSession(s);
    await tester.pumpAndSettle();
    expect(c.view, AppView.board);
    expect(find.byKey(ValueKey('focus-tab-${s.key}')), findsOneWidget);
  });

  for (final theme in [ThemeChoice.dark, ThemeChoice.light]) {
    for (final size in [const Size(1400, 900), const Size(820, 640), const Size(640, 480)]) {
      testWidgets('${theme.name} ${size.width.toInt()}px: 넘침·오류 없이 그린다', (tester) async {
        await pump(tester, sessions: liveSessions, theme: theme, size: size);
        await openDashboard(tester);
        expect(find.byKey(const ValueKey('disk-panel')), findsOneWidget);
        await tester.ensureVisible(find.byKey(const ValueKey('disk-clean')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('연결이 끊겨 있으면 패널에 이유를 보이고 던지지 않는다', (tester) async {
    final c = BoardController(loadRuntime: () => const RuntimeMissing());
    addTearDown(c.dispose);
    tester.view.physicalSize = const Size(1400, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    c.board.replace(projects, const []);
    c.debugSet(status: ConnectionStatus.open);
    await tester.pumpWidget(PitwallApp(controller: c, theme: ThemeController(SettingsStore(null))));
    await openDashboard(tester);
    expect(find.textContaining(ko.notConnected), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  test('ApiException 문구는 서버 메시지 그대로 (토큰 없음)', () {
    expect(MaintenanceLoader.describe(const ApiException(409, 'busy')), 'busy');
  });
}
