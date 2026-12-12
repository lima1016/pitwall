// M5.5 메모리/Git 패널 화면.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/client.dart';
import 'package:pitwall_app/api/project_types.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/state/memory_revisions.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/project_panels.dart';
import 'package:pitwall_app/ui/sidebar.dart';

const project = ProjectSummary(id: 'p1', name: 'app', path: r'C:\git\app', sessionCount: 0, waitingCount: 0);

class Save {
  Save(this.path, this.content, this.baseHash);
  final String path;
  final String content;
  final String? baseHash;
}

class FakeSource implements ProjectSource {
  MemoryListing disk = const MemoryListing(
    files: [
      MemoryFile(path: 'CLAUDE.md', content: '# rules', hash: 'h1'),
      MemoryFile(path: '.claude/notes.md', content: 'notes', hash: 'h2'),
    ],
    skipped: [MemorySkipped(path: '.claude/logo.png', reason: 'binary')],
  );
  final saves = <Save>[];
  int memoryLoads = 0;
  int gitLoads = 0;
  Object? gitError;
  bool conflictNext = false;

  GitSummary gitSummary = const GitSummary(
    branch: 'main',
    changedFiles: 3,
    worktrees: [
      Worktree(path: r'C:\git\app', branch: 'main'),
      Worktree(path: r'C:\git\app-feature', detached: true),
    ],
    recentCommits: [
      Commit(hash: 'abcdef1234', shortHash: 'abcdef1', author: 'kim', date: '2026-11-14T09:00:00+09:00', subject: 'feat: first'),
    ],
  );

  @override
  Future<MemoryListing> memory(String projectId) async {
    memoryLoads++;
    return disk;
  }

  @override
  Future<MemorySaved> saveMemory(String projectId, {required String path, required String content, required String? baseHash}) async {
    saves.add(Save(path, content, baseHash));
    if (conflictNext) {
      conflictNext = false;
      throw const ApiException(409, 'file changed since it was read');
    }
    final hash = 'saved-${saves.length}';
    disk = disk.withFile(MemoryFile(path: path, content: content, hash: hash));
    return MemorySaved(path: path, hash: hash);
  }

  @override
  Future<GitSummary> git(String projectId) async {
    gitLoads++;
    final e = gitError;
    if (e != null) throw e;
    return gitSummary;
  }
}

class Harness {
  Harness(this.source, this.revisions, this.watch);
  final FakeSource source;
  final MemoryRevisions revisions;
  final ValueNotifier<bool> watch; // 프로젝트가 아직 있는가
}

Future<Harness> pumpHost(WidgetTester tester, {Palette palette = Palette.dark, Size size = const Size(1400, 900)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final h = Harness(FakeSource(), MemoryRevisions(), ValueNotifier(true));
  addTearDown(h.revisions.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(brightness: palette.brightness, extensions: [palette]),
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: TextButton(
              onPressed: () => showProjectPanelSheet(
                context,
                project: project,
                source: h.source,
                revisions: h.revisions,
                watch: h.watch,
                exists: () => h.watch.value,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  return h;
}

Future<void> open(WidgetTester tester) async {
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

Finder get editor => find.byKey(const ValueKey('memory-editor'));

void main() {
  testWidgets('숨은 탭은 TickerMode가 꺼져 있다', (tester) async {
    await pumpHost(tester);
    await open(tester);
    bool ticking(int i) => tester.widget<TickerMode>(find.byKey(ValueKey('pp-tab-ticker-$i'), skipOffstage: false)).enabled;
    expect([ticking(0), ticking(1)], [true, false], reason: '메모리(보임) · git');
  });

  testWidgets('명시적으로 열면 오른쪽 시트에 이름·경로·탭·파일 목록·편집 칸이 보인다', (tester) async {
    final h = await pumpHost(tester);
    expect(find.byType(ProjectPanelSheet), findsNothing);
    await open(tester);
    expect(find.byType(ProjectPanelSheet), findsOneWidget);
    expect(find.text('app'), findsOneWidget);
    expect(find.text(r'C:\git\app'), findsOneWidget);
    expect(find.text(ko.panelMemory), findsOneWidget);
    expect(find.text(ko.panelGit), findsOneWidget);
    expect(find.text('CLAUDE.md'), findsWidgets);
    expect(find.text('.claude/notes.md'), findsOneWidget);
    expect(find.text('.claude/logo.png'), findsOneWidget);
    expect(find.text(ko.memorySkipBinary), findsOneWidget);
    expect(tester.widget<TextField>(editor).controller!.text, '# rules');
    // 시트는 창 오른쪽에 붙는다.
    final rect = tester.getRect(find.byType(ProjectPanelSheet));
    expect(rect.right, 1400);
    expect(rect.height, 900);
    expect(h.source.memoryLoads, 1);
    expect(h.source.gitLoads, 0, reason: 'Git 탭은 처음 열 때 읽는다');
  });

  testWidgets('[저장]은 고치기 전에는 아무것도 보내지 않고, 고친 뒤 한 번 base_hash와 함께 보낸다', (tester) async {
    final h = await pumpHost(tester);
    await open(tester);
    await tester.tap(find.text(ko.memorySave));
    await tester.pump();
    expect(h.source.saves, isEmpty);

    await tester.enterText(editor, '# rules\n- 한글');
    await tester.pump();
    expect(find.text(ko.memoryUnsaved), findsOneWidget);
    await tester.tap(find.text(ko.memorySave));
    await tester.pumpAndSettle();
    expect(h.source.saves.single.baseHash, 'h1');
    expect(h.source.saves.single.content, '# rules\n- 한글');
    expect(find.text(ko.memoryUnsaved), findsNothing);

    // 내 저장이 만든 memory.changed: 표시 없음.
    h.revisions.bump('p1');
    await tester.pumpAndSettle();
    expect(h.source.memoryLoads, 2);
    expect(find.text(ko.memoryChanged), findsNothing);
  });

  testWidgets('Ctrl+S로도 저장한다', (tester) async {
    final h = await pumpHost(tester);
    await open(tester);
    await tester.enterText(editor, 'x');
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(h.source.saves.length, 1);
  });

  testWidgets('macOS는 Cmd+S로 저장하고 안내도 Cmd로 적는다', variant: TargetPlatformVariant.only(TargetPlatform.macOS), (tester) async {
    final h = await pumpHost(tester);
    await open(tester);
    await tester.enterText(editor, 'x');
    await tester.pump();
    expect(find.text('Cmd+S 저장'), findsOneWidget);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pumpAndSettle();
    expect(h.source.saves.length, 1);
  });

  testWidgets('바깥에서 바뀌면 "방금 변경됨"이 붙고 편집 칸이 최신 내용이 된다. 열면 지운다', (tester) async {
    final h = await pumpHost(tester);
    await open(tester);
    h.source.disk = h.source.disk
        .withFile(const MemoryFile(path: 'CLAUDE.md', content: '# new', hash: 'h1b'))
        .withFile(const MemoryFile(path: '.claude/notes.md', content: 'notes 2', hash: 'h2b'));
    h.revisions.bump('p1');
    await tester.pumpAndSettle();
    expect(find.text(ko.memoryChanged), findsNWidgets(2));
    expect(tester.widget<TextField>(editor).controller!.text, '# new');
    await tester.tap(find.text('.claude/notes.md'));
    await tester.pumpAndSettle();
    expect(find.text(ko.memoryChanged), findsOneWidget);
    expect(tester.widget<TextField>(editor).controller!.text, 'notes 2');
  });

  testWidgets('다른 프로젝트의 memory.changed로는 다시 읽지 않는다', (tester) async {
    final h = await pumpHost(tester);
    await open(tester);
    h.revisions.bump('other');
    await tester.pumpAndSettle();
    expect(h.source.memoryLoads, 1);
  });

  testWidgets('편집 중에 바깥에서 바뀌면 내 수정을 두고 표시만', (tester) async {
    final h = await pumpHost(tester);
    await open(tester);
    await tester.enterText(editor, 'mine');
    await tester.pump();
    h.source.disk = h.source.disk.withFile(const MemoryFile(path: 'CLAUDE.md', content: 'theirs', hash: 'h9'));
    h.revisions.bump('p1');
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(editor).controller!.text, 'mine');
    expect(find.text(ko.memoryChanged), findsOneWidget);
  });

  testWidgets('409: 안내와 최신 내용, 두 선택지. [그래도 내 내용으로 저장]은 최신 해시로 다시 저장', (tester) async {
    final h = await pumpHost(tester);
    await open(tester);
    await tester.enterText(editor, 'mine');
    await tester.pump();
    h.source.conflictNext = true;
    h.source.disk = h.source.disk.withFile(const MemoryFile(path: 'CLAUDE.md', content: 'theirs', hash: 'h9'));
    await tester.tap(find.text(ko.memorySave));
    await tester.pumpAndSettle();
    expect(find.text(ko.memoryConflict), findsOneWidget);
    expect(find.text(ko.memoryLatest), findsOneWidget);
    expect(find.text('theirs'), findsOneWidget);
    expect(find.text(ko.memoryLoadLatest), findsOneWidget);
    expect(h.source.saves.length, 1);

    await tester.tap(find.text(ko.memoryOverwrite));
    await tester.pumpAndSettle();
    expect(h.source.saves.map((s) => s.baseHash), ['h1', 'h9']);
    expect(find.text(ko.memoryConflict), findsNothing);
  });

  testWidgets('409: [최신 내용 불러오기]는 아무것도 쓰지 않고 최신 내용으로 바꾼다', (tester) async {
    final h = await pumpHost(tester);
    await open(tester);
    await tester.enterText(editor, 'mine');
    await tester.pump();
    h.source.conflictNext = true;
    h.source.disk = h.source.disk.withFile(const MemoryFile(path: 'CLAUDE.md', content: 'theirs', hash: 'h9'));
    await tester.tap(find.text(ko.memorySave));
    await tester.pumpAndSettle();
    await tester.tap(find.text(ko.memoryLoadLatest));
    await tester.pumpAndSettle();
    expect(h.source.saves.length, 1);
    expect(tester.widget<TextField>(editor).controller!.text, 'theirs');
  });

  testWidgets('수정 중 다른 파일을 고르면 확인한다. [취소]면 그대로', (tester) async {
    await pumpHost(tester);
    await open(tester);
    await tester.enterText(editor, 'mine');
    await tester.pump();
    await tester.tap(find.text('.claude/notes.md'));
    await tester.pumpAndSettle();
    expect(find.text(ko.memoryDiscardConfirm('CLAUDE.md')), findsOneWidget);
    await tester.tap(find.text(ko.permCancel));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(editor).controller!.text, 'mine');

    await tester.tap(find.text('.claude/notes.md'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(ko.memoryDiscard));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(editor).controller!.text, 'notes');
  });

  testWidgets('[닫기]: 수정이 없으면 바로 닫고, 있으면 확인한다', (tester) async {
    await pumpHost(tester);
    await open(tester);
    await tester.tap(find.byTooltip(ko.panelClose));
    await tester.pumpAndSettle();
    expect(find.byType(ProjectPanelSheet), findsNothing);

    await open(tester);
    await tester.enterText(editor, 'mine');
    await tester.pump();
    await tester.tap(find.byTooltip(ko.panelClose));
    await tester.pumpAndSettle();
    expect(find.text(ko.memoryCloseConfirm), findsOneWidget);
    await tester.tap(find.text(ko.permCancel));
    await tester.pumpAndSettle();
    expect(find.byType(ProjectPanelSheet), findsOneWidget);

    await tester.tap(find.byTooltip(ko.panelClose));
    await tester.pumpAndSettle();
    await tester.tap(find.text(ko.memoryDiscard));
    await tester.pumpAndSettle();
    expect(find.byType(ProjectPanelSheet), findsNothing);
  });

  testWidgets('바깥(흐린 배경)을 눌러도, Esc를 눌러도 닫힌다', (tester) async {
    await pumpHost(tester);
    await open(tester);
    await tester.tapAt(const Offset(40, 40));
    await tester.pumpAndSettle();
    expect(find.byType(ProjectPanelSheet), findsNothing);

    await open(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(ProjectPanelSheet), findsNothing);
  });

  testWidgets('열린 프로젝트가 목록에서 사라지면(등록 해제) 시트도 닫힌다', (tester) async {
    final h = await pumpHost(tester);
    await open(tester);
    h.watch.value = false;
    await tester.pumpAndSettle();
    expect(find.byType(ProjectPanelSheet), findsNothing);
  });

  testWidgets('Git 탭: 브랜치, 변경 파일 수, worktree, 최근 커밋, [새로고침]', (tester) async {
    final h = await pumpHost(tester);
    await open(tester);
    await tester.tap(find.text(ko.panelGit));
    await tester.pumpAndSettle();
    expect(h.source.gitLoads, 1);
    expect(find.text('main'), findsWidgets);
    expect(find.text('3'), findsOneWidget);
    expect(find.text(r'C:\git\app-feature'), findsOneWidget);
    expect(find.text(ko.gitDetached), findsOneWidget);
    expect(find.text('abcdef1'), findsOneWidget);
    expect(find.text('feat: first'), findsOneWidget);
    expect(find.text('kim · 2026-11-14 09:00'), findsOneWidget);

    await tester.tap(find.text(ko.gitRefresh));
    await tester.pumpAndSettle();
    expect(h.source.gitLoads, 2);

    // 메모리 탭으로 돌아가도 편집 내용이 남는다.
    await tester.tap(find.text(ko.panelMemory));
    await tester.pumpAndSettle();
    expect(editor, findsOneWidget);
  });

  testWidgets('Git 탭: detached HEAD와 422 오류 문구', (tester) async {
    final h = await pumpHost(tester);
    h.source.gitSummary = const GitSummary(branch: null, changedFiles: 0, worktrees: [], recentCommits: []);
    await open(tester);
    await tester.tap(find.text(ko.panelGit));
    await tester.pumpAndSettle();
    expect(find.text(ko.gitDetached), findsOneWidget);
    expect(find.text(ko.gitNoCommits), findsOneWidget);

    h.source.gitError = const ApiException(422, 'fatal: not a git repository');
    await tester.tap(find.text(ko.gitRefresh));
    await tester.pumpAndSettle();
    expect(find.text(ko.gitFailed('fatal: not a git repository')), findsOneWidget);
  });

  testWidgets('메모리 파일이 없으면 빈 상태', (tester) async {
    final h = await pumpHost(tester);
    h.source.disk = MemoryListing.empty;
    await open(tester);
    expect(find.text(ko.memoryEmptyTitle), findsOneWidget);
    expect(editor, findsNothing);
  });

  for (final (name, palette) in [('다크', Palette.dark), ('라이트', Palette.light)]) {
    for (final size in const [Size(1400, 900), Size(900, 640)]) {
      testWidgets('$name 테마 ${size.width.toInt()}px: 두 탭과 충돌 화면이 넘침 없이 그려진다', (tester) async {
        final h = await pumpHost(tester, palette: palette, size: size);
        await open(tester);
        await tester.enterText(editor, 'mine');
        await tester.pump();
        h.source.conflictNext = true;
        await tester.tap(find.text(ko.memorySave));
        await tester.pumpAndSettle();
        expect(find.text(ko.memoryOverwrite), findsOneWidget);
        await tester.tap(find.text(ko.panelGit));
        await tester.pumpAndSettle();
        expect(find.text('feat: first'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('연결이 없을 때 showProjectPanels는 오류를 보이고 크래시하지 않는다', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = BoardController();
    addTearDown(c.dispose);
    c.board.replace([project], const []);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(extensions: const [Palette.dark]),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(onPressed: () => showProjectPanels(context, c, project), child: const Text('open')),
          ),
        ),
      ),
    );
    await open(tester);
    expect(find.byType(ProjectPanelSheet), findsOneWidget);
    expect(find.text(ko.memoryLoadFailed(ko.notConnected)), findsOneWidget);
  });

  testWidgets('사이드바의 프로젝트를 눌러도(필터) 패널은 열리지 않는다', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = BoardController();
    addTearDown(c.dispose);
    c.board.replace([project], const []);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(extensions: const [Palette.dark]),
        home: Scaffold(body: Row(children: [Sidebar(controller: c), const Expanded(child: SizedBox())])),
      ),
    );
    await tester.tap(find.text('app'));
    await tester.pumpAndSettle();
    expect(find.byType(ProjectPanelSheet), findsNothing);
  });
}
