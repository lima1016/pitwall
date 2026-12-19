// 크게 보기 오른쪽 worktree 패널.
//
// 탭: [파일](지금 세션 worktree의 폴더 트리, files_tab.dart), [worktree](그 프로젝트의 worktree 줄 목록:
// 지금 칸 · 메인 폴더 · 작업 중 · 정리 가능.
// [기록](pitwall 밖에서 시작한 것까지 Claude 대화 기록, history_tab.dart, M6.3-2).
// Jira 탭은 두지 않는다 (DESIGN.md M6.5-J2, 2026-12-04).
// 보드에서는 세션이 없어 [worktree]만 보인다. "전체 세션"이면 모든 프로젝트를 묶어 보인다 (M6.1 "모든 프로젝트 보기").
// worktree 탭은 이미 있는 git 요약(`GET /api/projects/:id/git`)만 쓴다. 탭은 고른 것만 읽는다.

import 'dart:async';

import 'dart:io' show Platform, Process;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import '../api/client.dart' show ApiException, changedLines, ignoredFiles, isWorktreeGone, linkPaths;
import '../api/launch_types.dart';
import '../api/project_types.dart';
import '../api/types.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../state/memory_editor.dart' show describeApiError;
import '../state/notices.dart';
import '../state/worktree_reload.dart';
import '../theme/tokens.dart';
import 'common.dart';
import 'context_chip.dart';
import 'context_menu.dart';
import 'files_tab.dart';
import 'history_tab.dart';
import 'dialog_kit.dart' show showConfirm, showConfirmWithCheck;
import 'new_session_dialog.dart';
import 'sidebar_tree.dart' show MainFolderBadge;
import 'system_open.dart' show exploreFolder;
import 'stop_confirm.dart';

/// worktree 폴더를 탐색기로 연다. 경로는 서버 git 목록의 worktree 경로뿐이다.
/// 테스트는 바꿔 끼운다.
Future<void> Function(String path) openInExplorer = _systemExplorer;

/// explorer.exe에 명령줄 인자로 넘기면 쉼표를 스위치 구분으로 읽어 `C:,b`를 잘못 연다.
/// 셸에 경로 문자열을 그대로 넘긴다(ShellExecuteW "explore").
Future<void> _systemExplorer(String path) async {
  if (Platform.isMacOS) {
    final r = await Process.run('/usr/bin/open', ['--', path]);
    if (r.exitCode != 0) throw StateError('open ${r.exitCode}');
    return;
  }
  if (!Platform.isWindows) return;
  exploreFolder(path);
}

/// 펼친 패널 폭과 접힌 줄 폭.
const rightPanelWidth = 300.0;
const rightRailWidth = 28.0;

/// 이 너비(크게 보기 전체) 이상이면 "자동"일 때 패널을 연다. 좁으면 펴도 칸 위에 겹친다.
const rightPanelAutoMin = 980.0;

/// 오른쪽 줄. 접혀 있으면 누를 때 편다([<]). 좁은 창에서 패널이 칸 위에 겹쳐 펴져 있으면([opened])
/// 화살표가 [>]로 바뀌고 누르면 접는다. 그때 패널 머리줄의 [>]는 숨겨 접기 버튼이 하나만 보인다.
class RightPanelRail extends StatelessWidget {
  const RightPanelRail({super.key, required this.onExpand, this.opened = false});
  final VoidCallback onExpand;
  final bool opened;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final label = opened ? L.rpCollapse : L.rpExpand;
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        label: label,
        child: HoverSurface(
          key: const ValueKey('right-panel-rail'),
          onTap: onExpand,
          color: p.panelFill ?? const Color(0x00000000),
          noBorder: true,
          radius: 0,
          child: Container(
            width: rightRailWidth,
            decoration: BoxDecoration(border: Border(left: BorderSide(color: p.line))),
            padding: const EdgeInsets.only(top: S.s2),
            alignment: Alignment.topCenter,
            child: Column(
              children: [
                Icon(opened ? Icons.chevron_right : Icons.chevron_left, size: 16, color: p.muted),
                const SizedBox(height: S.s2),
                Icon(Icons.account_tree_outlined, size: 15, color: p.muted),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 펼친 패널. [projectId]가 null이면(미분류 세션) 안내 한 줄. [allProjects]면 [projectId] 대신 모든 프로젝트.
class RightPanel extends StatefulWidget {
  const RightPanel({
    super.key,
    required this.controller,
    required this.projectId,
    required this.session,
    required this.onCollapse,
    this.header,
    this.showCollapse = true,
    this.allProjects = false,
  });
  final BoardController controller;
  final String? projectId;

  /// 보드 "전체 세션": 모든 프로젝트의 worktree를 프로젝트별 묶음으로.
  final bool allProjects;

  /// 활성 칸 세션. [파일] 탭의 root는 이 세션의 작업 위치다. null이면(보드) [worktree]만.
  final Session? session;
  final VoidCallback onCollapse;

  /// 탭 자리에 둘 위젯(보드의 제목). 없으면 [파일]·[worktree] 탭.
  final Widget? header;

  /// 머리줄의 [>](접기). 좁은 창에서 겹쳐 펼 때는 오른쪽 줄이 접기를 맡으므로 false.
  final bool showCollapse;

  @override
  State<RightPanel> createState() => _RightPanelState();
}

class _RightPanelState extends State<RightPanel> {
  /// 프로젝트별 git 요약과 읽기 오류. 프로젝트 하나면 그 하나만 든다.
  Map<String, GitSummary> _gits = const {};
  Map<String, String> _errors = const {};
  bool _loading = false;
  int _gen = 0;

  /// 모든 프로젝트 보기에서 접은 묶음 (앱 메모리에만).
  final _collapsed = <String>{};

  /// 마지막으로 본 프로젝트별 세션 작업 폴더 모음. 바뀐 프로젝트만 [_reloadDelay] 뒤 다시 읽는다.
  Map<String, Set<String>>? _readFor;

  /// 세션이 몰려 생기거나 끝날 때 git을 몰아 부르지 않게 모으는 시간.
  static const _reloadDelay = Duration(milliseconds: 1500);
  Timer? _reloadTimer;
  final _reloadIds = <String>{};

  /// 마지막으로 읽은 대상(`*` = 모든 프로젝트)과 그때의 프로젝트 id들.
  String? _readKey;
  List<String> _readIds = const [];
  String? _startError;
  final _starting = <String>{};

  /// 줄마다 같은 State를 쓰게 하는 키. 줄이 지금 칸과 목록 사이를 옮겨도 포커스·마우스 올림이 남는다.
  final _rowKeys = <String, GlobalKey>{};

  /// 이번에 보이는 worktree 키만 남긴다 (지운 worktree의 키를 들고 있지 않게).
  void _pruneRowKeys(Iterable<Worktree> shown) {
    final keep = {for (final w in shown) pathKey(w.path)};
    _rowKeys.removeWhere((k, _) => !keep.contains(k));
  }

  /// [파일] 탭 [새로고침] 횟수.
  int _filesReload = 0;

  /// [기록] 탭 [새로고침] 횟수.
  int _historyReload = 0;

  /// [파일] 탭을 한 번이라도 그렸다.
  bool _filesOpened = false;

  bool get _onHistory => c.rightPanelTab == RightPanelTab.history;

  bool get _onWorktrees => !_onHistory && (widget.session == null || c.rightPanelTab == RightPanelTab.worktrees);

  /// [기록] 탭을 한 번이라도 그렸다.
  bool _historyOpened = false;

  /// 합치기·정리 중인 worktree 경로 키. 그 카드 버튼을 끈다.
  final _working = <String>{};

  /// 프로젝트별 정리 가능 worktree 경로 (서버가 준 순서). 못 읽으면 비어 있다.
  Map<String, List<String>> _cleanables = const {};

  /// 프로젝트별 정리 못 하는 worktree의 이유 (경로 키 → 이유). 이름 툴팁 둘째 줄.
  Map<String, Map<String, CleanBlock>> _blocked = const {};

  /// 프로젝트별 안 합친 worktree의 기준에 없는 커밋 수 (경로 키 → 수). 정리 확인 창에 보인다.
  Map<String, Map<String, int>> _unmerged = const {};

  /// 프로젝트별 보관됨 브랜치 (worktree 없는 안 합친 브랜치, 서버가 준 순서).
  Map<String, List<String>> _archived = const {};

  /// 되살리는 중인 브랜치. 그 줄 버튼을 끈다.
  final _restoring = <String>{};

  /// [모두 정리] 중. [모두 정리]와 카드 정리 버튼을 모두 끈다.
  bool _cleaningAll = false;

  /// [모두 정리]가 지우는 worktree 경로 키. 도는 표시는 이 줄에만.
  Set<String> _cleaningPaths = const {};

  /// 마지막으로 읽을 때의 [BoardController.worktreesRevision].
  int _readRevision = 0;

  BoardController get c => widget.controller;

  /// 읽을 대상: 모든 프로젝트면 `*`, 아니면 프로젝트 id (없으면 null).
  String? get _key => widget.allProjects ? '*' : widget.projectId;

  /// 보일 프로젝트 id들.
  List<String> _ids() => widget.allProjects ? [for (final p in c.board.projects) p.id] : [?widget.projectId];

  bool _shown(String? projectId) => projectId != null && (widget.allProjects || projectId == widget.projectId);

  Map<String, Set<String>> _workspaces() {
    final m = <String, Set<String>>{};
    for (final s in c.board.sessions) {
      if (_shown(s.projectId)) (m[s.projectId!] ??= {}).add(pathKey(s.workspace));
    }
    return m;
  }

  /// 마지막으로 그린 세션 줄의 재료. 같으면 다시 그리지 않는다(다른 프로젝트·활동 글자만의 변화).
  List<Object?>? _drawn;

  List<Object?> _signature() => [
    c.rightPanelTab,
    c.board.projects,
    c.focused?.key,
    for (final s in c.board.sessions)
      if (_shown(s.projectId)) (s.key, s.workspace, s.status, s.canStop, c.isStopping(s)),
  ];

  @override
  void initState() {
    super.initState();
    // 활동 글자만 바뀐 갱신은 이 패널에 보이지 않는다: content만 듣는다 (DESIGN.md M6.7).
    c.content.addListener(_onBoard);
    if (_onWorktrees) _load();
  }

  @override
  void didUpdateWidget(RightPanel old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.content.removeListener(_onBoard);
      widget.controller.content.addListener(_onBoard);
    }
    if (old.projectId != widget.projectId || old.allProjects != widget.allProjects) {
      _gits = const {};
      _errors = const {};
      _startError = null;
      _readKey = null;
      _cleanables = const {};
      _blocked = const {};
      _unmerged = const {};
      _archived = const {};
      _reloadTimer?.cancel();
      _reloadIds.clear();
      if (_onWorktrees) _load();
    }
  }

  @override
  void dispose() {
    _reloadTimer?.cancel();
    c.content.removeListener(_onBoard);
    super.dispose();
  }

  void _onBoard() {
    if (!mounted) return;
    final key = _key;
    if (_onWorktrees && key != null && (_readKey != key || !listEquals(_ids(), _readIds))) {
      _load(); // [worktree] 탭으로 처음 왔거나 프로젝트(목록)가 바뀐 뒤 처음 본다.
      return;
    }
    if (key == null || _readKey != key) {
      setState(() {}); // 탭이 바뀌었거나 세션 상태가 바뀌었다.
      return;
    }
    final now = _workspaces();
    final before = _readFor;
    // 세션이 끝날 때 정리 안내로 worktree를 지웠으면(worktreesRevision) 모두 다시 읽는다.
    if (before != null && c.worktreesRevision != _readRevision) {
      _load();
      return;
    }
    final changed = before == null ? const <String>{} : changedProjects(before, now);
    if (changed.isNotEmpty) {
      _readFor = now;
      _reloadIds.addAll(changed);
      _reloadTimer?.cancel();
      _reloadTimer = Timer(_reloadDelay, () {
        final ids = {..._reloadIds};
        _reloadIds.clear();
        if (mounted) _load(only: ids);
      });
    }
    if (!listEquals(_signature(), _drawn)) {
      setState(() {}); // 이 프로젝트 세션의 상태가 바뀌었다: 카드의 세션 줄만 다시 그린다.
    }
  }

  /// 동시에 읽는 프로젝트 수. 프로젝트가 많아도 서버·git이 몰리지 않게.
  static const _parallel = 4;

  /// [only]가 없으면 보일 프로젝트를 모두 읽는다([새로고침], 처음, 대상이 바뀜).
  /// 있으면 그 프로젝트만 읽고 나머지는 읽은 것을 그대로 둔다(작업 폴더가 바뀐 프로젝트).
  Future<void> _load({Set<String>? only}) async {
    final key = _key;
    _readKey = key;
    if (key == null) return;
    final all = _ids();
    if (only == null) {
      _reloadTimer?.cancel();
      _reloadIds.clear();
      _readIds = all;
      _readFor = _workspaces();
      _readRevision = c.worktreesRevision;
    }
    final ids = only == null ? all : [for (final id in all) if (only.contains(id)) id];
    if (only != null && ids.isEmpty) return;
    // 일부만 읽는 중에 모두 읽기가 시작되면 일부 결과는 버린다.
    final gen = only == null ? ++_gen : _gen;
    if (only == null) setState(() => _loading = true);
    final gits = <String, GitSummary>{};
    final errors = <String, String>{};
    final cleanables = <String, List<String>>{};
    final blocked = <String, Map<String, CleanBlock>>{};
    final unmerged = <String, Map<String, int>>{};
    final archived = <String, List<String>>{};
    var next = 0;
    Future<void> worker() async {
      while (next < ids.length) {
        final id = ids[next++];
        // 정리 가능 목록은 git 요약과 같이 읽는다. 못 읽으면 표시만 없다.
        final cleanable = c.fetchCleanable(id).then<CleanableReport>((v) => v, onError: (Object _) => const CleanableReport());
        try {
          gits[id] = await c.fetchGit(id);
          final report = await cleanable;
          cleanables[id] = report.paths;
          blocked[id] = {for (final (path, why) in report.blocked) pathKey(path): why};
          unmerged[id] = {for (final e in report.unmerged.entries) pathKey(e.key): e.value};
          archived[id] = report.archived;
        } on Object catch (e) {
          // git 아닌 프로젝트는 오류가 아니다: 흐린 한 줄만.
          errors[id] = e is ApiException && e.serverMessage == 'not_git' ? L.rpNotGit : L.rpLoadFailed(describeApiError(e));
          if (_gits[id] case final old?) gits[id] = old; // 읽기 실패면 지난 목록을 그대로 둔다.
        }
      }
    }

    await Future.wait([for (var i = 0; i < _parallel && i < ids.length; i++) worker()]);
    if (!mounted || gen != _gen || key != _readKey) return;
    if (only != null) {
      setState(() {
        _gits = {..._gits, ...gits};
        _errors = {..._errors}..removeWhere((id, _) => only.contains(id))..addAll(errors);
        _cleanables = {..._cleanables}..removeWhere((id, _) => only.contains(id))..addAll(cleanables);
        _blocked = {..._blocked}..removeWhere((id, _) => only.contains(id))..addAll(blocked);
        _unmerged = {..._unmerged}..removeWhere((id, _) => only.contains(id))..addAll(unmerged);
        _archived = {..._archived}..removeWhere((id, _) => only.contains(id))..addAll(archived);
      });
      return;
    }
    setState(() {
      _gits = gits;
      _errors = errors;
      _cleanables = cleanables;
      _blocked = blocked;
      _unmerged = unmerged;
      _archived = archived;
      _loading = false;
    });
  }

  ProjectSummary? get _project {
    for (final p in c.board.projects) {
      if (p.id == widget.projectId) return p;
    }
    return null;
  }

  Future<void> _start(ProjectSummary pr, Worktree w, {bool main = false}) async {
    final k = pathKey(w.path);
    if (_starting.contains(k)) return;
    setState(() {
      _starting.add(k);
      _startError = null;
    });
    try {
      await c.createSession(
        main
            ? CreateSessionRequest(projectId: pr.id, location: LaunchLocation.mainFolder)
            : CreateSessionRequest(projectId: pr.id, location: LaunchLocation.existingWorktree, worktree: w.path),
      );
    } on Object catch (e) {
      if (mounted) setState(() => _startError = L.newFailed(c.errorText(e)));
    } finally {
      if (mounted) setState(() => _starting.remove(k));
    }
  }

  /// [정리]: 확인 창 → 요청 1건 → 결과 말풍선 → 그 프로젝트의 git 요약 다시 읽기.
  /// 확인 창에서 누르지 않으면 아무것도 보내지 않는다.
  Future<void> _op(
    ProjectSummary pr,
    Worktree w, {
    /// 확인 창. null이면 취소, 아니면 창의 체크 값.
    required Future<bool?> Function() ask,
    /// (알릴 말, 지워졌는지). 지워졌으면 다시 읽기 전에 줄을 뺀다.
    required Future<(String?, bool)> Function(bool checked) run,
  }) async {
    final k = pathKey(w.path);
    if (_working.contains(k)) return;
    final checked = await ask();
    if (checked == null || !mounted) return;
    setState(() => _working.add(k));
    String? message;
    var failed = false;
    var removed = false;
    try {
      (message, removed) = await run(checked);
    } on Object catch (e) {
      failed = true;
      message = L.rpOpFailed(c.errorText(e));
    }
    if (!mounted) return;
    setState(() {
      _working.remove(k);
      if (removed) _drop(pr.id, k);
    });
    if (message != null) _notifyOp(message, failed: failed);
    await _load(only: {pr.id});
  }

  /// 지운 worktree 줄을 다시 읽기 전에 뺀다: 다시 읽기(git 요약·링크 훑기)가 끝날 때까지 남아 있지 않게.
  void _drop(String projectId, String key) {
    final git = _gits[projectId];
    if (git == null) return;
    _gits = {
      ..._gits,
      projectId: GitSummary(
        branch: git.branch,
        defaultBase: git.defaultBase,
        lastFetch: git.lastFetch,
        worktrees: [for (final t in git.worktrees) if (pathKey(t.path) != key) t],
        changedFiles: git.changedFiles,
        recentCommits: git.recentCommits,
      ),
    };
    if (_cleanables[projectId] case final paths?) {
      _cleanables = {..._cleanables, projectId: [for (final p in paths) if (pathKey(p) != key) p]};
    }
  }

  /// 정리 결과·오류는 펫 말풍선으로 (목록 위에 줄을 끼우면 목록이 밀린다, 2026-12-07).
  /// 같은 id라 새 결과가 앞 결과를 바꾼다.
  void _notifyOp(String message, {bool failed = false}) {
    NoticeScope.read(context)?.show(
      AppNotice(id: 'worktree-op', title: message, tone: failed ? NoticeTone.bad : NoticeTone.ok),
    );
  }

  /// 브랜치가 기준에 합쳐졌는지: 정리 가능이거나, 막힌 이유가 합쳐짐 검사 뒤의 것이면 합쳐졌다(서버 `cleanable` 순서).
  /// 안 합쳤으면 false, 모르면(못 읽음·기준 브랜치 등) null.
  bool? _merged(String projectId, String key) {
    if ((_cleanables[projectId] ?? const []).any((p) => pathKey(p) == key)) return true;
    return switch (_blocked[projectId]?[key]) {
      CleanBlock.notMerged => false,
      CleanBlock.missing || CleanBlock.noCommits || CleanBlock.changes || CleanBlock.link || CleanBlock.ignored => true,
      _ => null,
    };
  }

  /// 정리: 안 합친 브랜치면 [브랜치도 지우기] 체크가 있는 창, 아니면 확인 창.
  /// 서버가 막으면(링크·무시된 파일·커밋 안 된 변경) 한 번 더 묻고 다시 보낸다.
  Future<void> _cleanup(ProjectSummary pr, Worktree w) {
    final k = pathKey(w.path);
    final branch = w.branch;
    final merged = _merged(pr.id, k);
    return _op(
      pr,
      w,
      ask: () async => merged == false && branch != null
          ? showConfirmWithCheck(
              context,
              title: L.rpCleanup,
              body: L.rpCleanupConfirmFolder(w.path),
              checkLabel: L.rpDeleteBranchToo(branch),
              hint: L.rpUnmergedLost(_unmerged[pr.id]?[k]),
              confirmLabel: L.rpCleanup,
            )
          : await showConfirm(
                  context,
                  title: L.rpCleanup,
                  body: merged == true && branch != null
                      ? L.rpCleanupConfirmMerged(w.path, branch)
                      : L.rpCleanupConfirm(w.path),
                  confirmLabel: L.rpCleanup,
                  danger: true,
                )
              ? false
              : null,
      run: (deleteBranch) async {
      Future<bool> ask(String body, {String? title}) =>
          showConfirm(context, title: title ?? L.rpCleanup, body: body, confirmLabel: title ?? L.rpCleanup, danger: true);
      var ignoredOk = false;
      var linksOk = false;
      var force = false;
      while (true) {
        try {
          final r = await c.removeWorktree(
            pr.id,
            w.path,
            ignoredOk: ignoredOk,
            linksOk: linksOk,
            force: force,
            deleteBranch: deleteBranch,
          );
          return (r.branchDeleted ? L.rpCleaned(r.branch) : L.rpCleanedKeptBranch(r.branch), true);
        } on Object catch (e) {
          // 다른 곳에서 이미 지웠다: 알릴 것 없이 다시 읽는다.
          if (isWorktreeGone(e)) return (null, true);
          if (!mounted) rethrow;
          // 링크·정션(node_modules 등)이 있다: 링크만 지워도 되는지 묻는다 (#198).
          final links = linkPaths(e);
          // git이 무시하는 파일(.env 등)이 있다: 한 번 더 묻고 지운다 (#255).
          final files = ignoredFiles(e);
          // 커밋 안 된 변경이 있다: 강제로 지울지 묻는다.
          final changes = changedLines(e);
          if (!force && changes != null) {
            if (!await ask(L.rpCleanupChanges(changes), title: L.rpForceDelete)) return (null, false);
            force = true;
          } else if (!linksOk && links != null) {
            if (!await ask(L.rpCleanupLinks(links))) return (null, false);
            linksOk = true;
          } else if (!ignoredOk && files != null) {
            if (!await ask(L.rpCleanupIgnored(files))) return (null, false);
            ignoredOk = true;
          } else {
            rethrow;
          }
        }
      }
    },
    );
  }

  /// 보이는 프로젝트의 정리 가능 경로 (프로젝트 순서, 그 안은 서버가 준 순서).
  /// 같은 경로가 두 프로젝트에 나오면 먼저 나온 프로젝트 것만 둔다 ([_allBody]와 같다).
  List<(ProjectSummary, String)> _allCleanable() {
    final seen = <String>{};
    return [
      for (final pr in c.board.projects)
        if (_shown(pr.id))
          for (final path in _cleanables[pr.id] ?? const <String>[])
            if (seen.add(pathKey(path))) (pr, path),
    ];
  }

  /// [모두 정리]: 확인 창 → 정리 API를 프로젝트·경로마다 차례로 → 결과 말풍선 → 다시 읽기.
  /// 일괄 API는 없다: 서버가 경로마다 다시 검사한다.
  Future<void> _cleanupAll() async {
    final paths = _allCleanable();
    if (_cleaningAll || paths.isEmpty) return;
    // 모든 프로젝트 보기면 경로를 프로젝트 이름 아래에 묶는다.
    final list = widget.allProjects
        ? [
            for (final pr in {for (final (pr, _) in paths) pr})
              [pr.name, for (final (q, path) in paths) if (q == pr) '  $path'].join('\n'),
          ].join('\n\n')
        : [for (final (_, path) in paths) path].join('\n');
    final ok = await showConfirm(
      context,
      title: L.rpCleanupAll,
      body: '${L.rpCleanupAllConfirm(paths.length)}\n\n$list',
      confirmLabel: L.rpCleanupAll,
      danger: true,
    );
    if (!ok || !mounted) return;
    setState(() {
      _cleaningAll = true;
      _cleaningPaths = {for (final (_, path) in paths) pathKey(path)};
    });
    var done = 0;
    String? firstError;
    var failed = 0;
    for (final (pr, path) in paths) {
      try {
        await c.removeWorktree(pr.id, path);
        done++;
      } on Object catch (e) {
        // 목록을 읽은 뒤 다른 곳에서 이미 지웠으면 바라던 대로 된 것이다.
        if (isWorktreeGone(e)) {
          done++;
          continue;
        }
        failed++;
        firstError ??= c.errorText(e);
      }
    }
    if (!mounted) return;
    setState(() {
      _cleaningAll = false;
      _cleaningPaths = const {};
    });
    _notifyOp(failed == 0 ? L.rpCleanedAll(done) : L.rpCleanedSome(done, failed, firstError ?? ''), failed: failed > 0);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    _drawn = _signature();
    final p = context.pal;
    final pr = _project;
    final tab = _onHistory ? 2 : (_onWorktrees ? 1 : 0);
    return Container(
      key: const ValueKey('right-panel'),
      width: rightPanelWidth,
      decoration: BoxDecoration(
        color: p.panelFill,
        border: Border(left: BorderSide(color: p.line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 첫 줄(36, 화면 맨 위 줄 바로 아래): 밑줄 탭 [파일 · worktree · 기록] 또는 보드의 제목, 오른쪽에 그 탭 도구.
          Container(
            key: const ValueKey('right-panel-head'),
            height: 36,
            padding: EdgeInsets.only(left: widget.header == null ? S.s1 : S.s3, right: S.s1),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.line))),
            child: Row(
              children: [
                if (widget.header case final h?)
                  Expanded(child: h)
                else ...[
                  // 300px 폭에 [+]·[새로고침]·[접기]와 함께 들어가도록 글자만. 모자라면(영어 등) 탭 묶음만 조금 줄인다.
                  Flexible(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: SizedBox(
                          height: 35,
                          child: UnderlineTabs<RightPanelTab>(
                            keyPrefix: 'right-panel-tab',
                            value: _onHistory
                                ? RightPanelTab.history
                                : (_onWorktrees ? RightPanelTab.worktrees : RightPanelTab.files),
                            onChanged: c.setRightPanelTab,
                            options: [
                              SegmentOption(RightPanelTab.files, L.rpTabFiles, id: 'files'),
                              SegmentOption(
                                RightPanelTab.worktrees,
                                L.gitWorktrees,
                                id: 'worktrees',
                                count: pr == null || _gits[pr.id] == null ? null : _trees(pr).length,
                              ),
                              SegmentOption(RightPanelTab.history, L.rpTabHistory, id: 'history'),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
                // 읽는 동안은 [새로고침] 자리에 도는 표시 (자리를 더 쓰지 않는다).
                // [새 worktree…]: [worktree] 탭(보드 포함)에서만 (2026-12-04, 목록 위 버튼을 옮김).
                if (_onWorktrees && _key != null)
                  PwIconButton(
                    key: const ValueKey('right-panel-new-worktree'),
                    icon: Icons.add,
                    tooltip: L.rpNewWorktree,
                    onPressed: () => showNewSessionDialog(
                      context,
                      c,
                      projectId: widget.allProjects ? null : widget.projectId,
                      initialLocation: LaunchLocation.newWorktree,
                    ),
                  ),
                if (_loading && _onWorktrees)
                  SizedBox(width: 23, child: Center(child: RunSpinner(color: p.muted)))
                else if (_key != null || _onHistory)
                  PwIconButton(
                    key: const ValueKey('right-panel-refresh'),
                    icon: Icons.refresh,
                    tooltip: L.gitRefresh,
                    onPressed: _onWorktrees
                        ? _load
                        : (_onHistory ? () => setState(() => _historyReload++) : () => setState(() => _filesReload++)),
                  ),
                if (widget.showCollapse)
                  PwIconButton(
                    key: const ValueKey('right-panel-close'),
                    icon: Icons.chevron_right,
                    tooltip: L.rpCollapse,
                    onPressed: widget.onCollapse,
                  ),
              ],
            ),
          ),
          // [파일] 탭은 한 번 열면 살려 둔다: [worktree]를 다녀와도 목록·편 폴더를 다시 읽지 않는다.
          Expanded(
            child: IndexedStack(
              index: tab,
              sizing: StackFit.expand,
              children: tickOnlyVisible(tab, keyPrefix: 'rp-tab-ticker', [
                _filesOpened || !_onWorktrees ? _files(context, pr) : const SizedBox.shrink(),
                _onWorktrees ? _body(context, pr) : const SizedBox.shrink(),
                _historyOpened || _onHistory ? _history() : const SizedBox.shrink(),
              ]),
            ),
          ),
        ],
      ),
    );
  }

  /// 메인 폴더(프로젝트 경로)·bare를 뺀 worktree, 브랜치 순 (2026-12-02 사용자 결정).
  List<Worktree> _trees(ProjectSummary pr) {
    final mainKey = pathKey(pr.path);
    return [
      for (final w in _gits[pr.id]?.worktrees ?? const <Worktree>[])
        if (!w.bare && pathKey(w.path) != mainKey) w,
    ]..sort((a, b) => (a.branch ?? '\u{FFFF}').compareTo(b.branch ?? '\u{FFFF}')); // detached는 이름이 없어 뒤로.
  }

  /// 메인 폴더(프로젝트 경로) worktree. git 요약에 없으면 null (2026-12-05: 목록 맨 위에 다시 둔다).
  Worktree? _mainTree(ProjectSummary pr) {
    final mainKey = pathKey(pr.path);
    for (final w in _gits[pr.id]?.worktrees ?? const <Worktree>[]) {
      if (!w.bare && pathKey(w.path) == mainKey) return w;
    }
    return null;
  }

  bool _hasSessions(ProjectSummary pr, Worktree w) {
    final k = pathKey(w.path);
    return c.board.sessions.any((s) => s.projectId == pr.id && pathKey(s.workspace) == k);
  }

  Widget _body(BuildContext context, ProjectSummary? pr) {
    final p = context.pal;
    if (widget.allProjects) return _allBody(context);
    if (widget.projectId == null || pr == null) {
      return Padding(
        padding: const EdgeInsets.all(S.s3),
        child: Text(L.rpUnclassified, style: F.text(size: 12.5, color: p.muted)),
      );
    }
    final git = _gits[pr.id];
    final trees = _trees(pr);
    final main = _mainTree(pr);
    _pruneRowKeys([?main, ...trees]);
    // 지금 칸(활성 칸 세션의 작업 위치) → 메인 폴더 → 작업 중 → 정리 가능 (2026-12-04 A안, 메인 폴더 2026-12-05).
    // 지금 칸은 정리 가능이어도 지금 칸에만. 메인 폴더가 지금 칸이면 지금 칸에만.
    final ws = widget.session?.workspace;
    final nowKey = ws == null ? null : pathKey(ws);
    final cleanKeys = {for (final path in _cleanables[pr.id] ?? const <String>[]) pathKey(path)};
    final mainNow = main != null && pathKey(main.path) == nowKey;
    Worktree? now;
    final active = <Worktree>[], cleanable = <Worktree>[];
    for (final w in trees) {
      final k = pathKey(w.path);
      if (k == nowKey) {
        now = w;
      } else if (cleanKeys.contains(k)) {
        cleanable.add(w);
      } else {
        active.add(w);
      }
    }
    return ListView(padding: const EdgeInsets.all(S.s2), children: [
      ..._top(context, cleanup: git != null),
      if (_errors[pr.id] case final e?) _line(context, e, e == L.rpNotGit ? p.muted : p.bad),
      if (mainNow) _nowBox(context, pr, main, main: true) else if (now != null) _nowBox(context, pr, now),
      if (main != null && !mainNow) _row(pr, main, main: true),
      if (git != null && trees.isEmpty)
        KeyedSubtree(key: const ValueKey('wt-empty'), child: _line(context, L.rpNoWorktrees, p.muted)),
      if (active.isNotEmpty) _section(context, key: 'wt-sec-active', label: L.rpActive, count: active.length),
      for (final w in active) _row(pr, w),
      // 0개여도 머리줄을 둔다. [모두 정리]는 목록 맨 위([_top])에 있다.
      if (git != null)
        _section(
          context,
          key: 'wt-sec-cleanable',
          label: L.rpCleanable,
          count: cleanable.length,
          tooltip: L.rpCleanableTip,
        ),
      for (final w in cleanable) _row(pr, w, dim: true),
      // 보관됨: worktree를 지웠지만 합치지 않아 남은 브랜치. 없으면 묶음째 없다.
      if (_archived[pr.id] case final branches? when branches.isNotEmpty) ...[
        _section(context, key: 'wt-sec-archived', label: L.rpArchived, count: branches.length, tooltip: L.rpArchivedTip),
        for (final b in branches)
          _ArchivedRow(
            key: ValueKey('wt-archived-$b'),
            branch: b,
            busy: _restoring.contains(b),
            onRestore: () => _restore(pr, b),
          ),
      ],
    ]);
  }

  /// [되살리기]: 확인 없이(지우는 일이 아니다) 보내고, 결과는 말풍선, 그다음 다시 읽는다.
  Future<void> _restore(ProjectSummary pr, String branch) async {
    if (!_restoring.add(branch)) return;
    setState(() {});
    String message;
    var failed = false;
    try {
      final skipped = await c.restoreWorktree(pr.id, branch);
      message = skipped > 0 ? '${L.rpRestored(branch)} · ${L.includeSkipped(skipped)}' : L.rpRestored(branch);
    } on Object catch (e) {
      failed = true;
      message = L.rpOpFailed(c.errorText(e));
    }
    if (!mounted) return;
    setState(() => _restoring.remove(branch));
    _notifyOp(message, failed: failed);
    await _load();
  }

  /// 지금 칸: accent 테두리·옅은 accent 바탕, 위에 "지금" 라벨.
  Widget _nowBox(BuildContext context, ProjectSummary pr, Worktree w, {bool main = false}) {
    final p = context.pal;
    return Container(
      key: const ValueKey('wt-now'),
      margin: const EdgeInsets.only(bottom: S.s2),
      padding: const EdgeInsets.fromLTRB(S.s1 + 2, S.s1 + 2, S.s1 + 2, S.s1),
      decoration: BoxDecoration(
        color: Color.alphaBlend(p.accent.withValues(alpha: 0.10), p.surface),
        borderRadius: BorderRadius.circular(R.md),
        border: Border.all(color: p.accent.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 6, bottom: 2),
            child: Text(L.rpNow, style: F.text(size: 10.5, weight: 600, color: p.accent)),
          ),
          _row(pr, w, now: true, main: main),
        ],
      ),
    );
  }

  /// 묶음 머리줄: 이름 · 개수 (· 오른쪽 끝 [trailing]).
  Widget _section(BuildContext context, {required String key, required String label, required int count, String? tooltip, Widget? trailing}) {
    final p = context.pal;
    Widget title = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        // 좁은 패널에서 [trailing]과 겹치면 이름을 줄인다.
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: F.text(size: 11, weight: 600, color: p.faint),
          ),
        ),
        const SizedBox(width: S.s1 + 2),
        Text('$count', style: F.text(size: 11, color: p.muted)),
      ],
    );
    if (tooltip != null) title = Tooltip(message: tooltip, waitDuration: const Duration(milliseconds: 400), child: title);
    return Padding(
      key: ValueKey(key),
      padding: const EdgeInsets.fromLTRB(6, S.s2, 0, 2),
      child: Row(
        children: [
          Expanded(child: Align(alignment: Alignment.centerLeft, child: title)),
          ?trailing,
        ],
      ),
    );
  }

  /// [모두 정리] 버튼. 늘 보인다: 정리할 것이 없거나([count] 0) 진행 중이면 흐리게 꺼 둔다.
  Widget _cleanupAllButton(BuildContext context, int count) {
    final p = context.pal;
    final enabled = count > 0 && !_cleaningAll && _working.isEmpty;
    final button = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_cleaningAll) Padding(padding: const EdgeInsets.only(right: S.s1), child: RunSpinner(color: p.muted)),
        // 글자만 있으면 버튼인지 몰랐다(2026-12-05): 보라(강조색) 옅은 바탕·테두리 + 휴지통 아이콘.
        HoverSurface(
          key: const ValueKey('wt-cleanup-all'),
          onTap: enabled ? _cleanupAll : null,
          color: p.accent.withValues(alpha: enabled ? 0.10 : 0.05),
          hoverColor: p.accent.withValues(alpha: enabled ? 0.18 : 0.05),
          borderColor: p.accent.withValues(alpha: enabled ? 0.35 : 0.15),
          radius: R.sm,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.delete_sweep_outlined, size: 14, color: enabled ? p.accent : p.faint),
              const SizedBox(width: 4),
              Text(L.rpCleanupAll, style: F.text(size: 11.5, weight: 600, color: enabled ? p.accent : p.faint)),
            ],
          ),
        ),
      ],
    );
    // 정리할 것이 없으면 왜 꺼졌는지 한 줄.
    return count > 0 ? button : Tooltip(message: L.rpNothingToClean, child: button);
  }

  /// 모든 프로젝트 보기: 프로젝트별 묶음. worktree가 없는 프로젝트는 묶음을 두지 않는다(읽기 실패는 머리줄과 오류).
  /// 같은 저장소의 폴더를 프로젝트 둘로 등록했으면 git이 같은 worktree를 두 번 주므로 먼저 나온 프로젝트에만 둔다.
  Widget _allBody(BuildContext context) {
    final p = context.pal;
    final groups = <Widget>[];
    final seen = <String>{};
    _pruneRowKeys([
      for (final pr in c.board.projects) ...[?_mainTree(pr), ..._trees(pr)],
    ]);
    for (final pr in c.board.projects) {
      final trees = [
        for (final w in _trees(pr))
          if (seen.add(pathKey(w.path))) w,
      ];
      // 메인 폴더 줄은 세션이 있을 때만 (2026-12-05). 없으면 등록한 프로젝트마다 묶음이 생긴다.
      final m = _mainTree(pr);
      final main = m != null && _hasSessions(pr, m) && seen.add(pathKey(m.path)) ? m : null;
      final error = _errors[pr.id] == L.rpNotGit ? null : _errors[pr.id];
      if (trees.isEmpty && main == null && error == null) continue;
      final open = !_collapsed.contains(pr.id);
      groups.add(_groupHead(context, pr, trees.length, open));
      if (error != null) groups.add(_line(context, error, p.bad));
      if (open) {
        // 묶음 안에서 정리 가능은 흐리게 맨 아래 (2026-12-04 A안). 하위 묶음 머리줄은 두지 않는다.
        final cleanKeys = {for (final path in _cleanables[pr.id] ?? const <String>[]) pathKey(path)};
        bool clean(Worktree w) => cleanKeys.contains(pathKey(w.path));
        if (main != null) groups.add(_row(pr, main, main: true));
        for (final w in trees) {
          if (!clean(w)) groups.add(_row(pr, w));
        }
        for (final w in trees) {
          if (clean(w)) groups.add(_row(pr, w, dim: true));
        }
      }
    }
    return ListView(padding: const EdgeInsets.all(S.s2), children: [
      ..._top(context),
      if (groups.isEmpty && _gits.isNotEmpty)
        KeyedSubtree(key: const ValueKey('wt-empty'), child: _line(context, L.rpNoWorktrees, p.muted)),
      ...groups,
    ]);
  }

  /// 묶음 머리줄: 꺾쇠 · 프로젝트 이름 · worktree 개수. 누르면 접고 편다.
  Widget _groupHead(BuildContext context, ProjectSummary pr, int count, bool open) {
    final p = context.pal;
    return Padding(
      padding: const EdgeInsets.only(bottom: S.s1),
      child: HoverSurface(
        key: ValueKey('wt-group-${pr.id}'),
        onTap: () => setState(() => open ? _collapsed.add(pr.id) : _collapsed.remove(pr.id)),
        noBorder: true,
        radius: R.sm,
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        child: Row(
          children: [
            Icon(open ? Icons.expand_more : Icons.chevron_right, size: 16, color: p.muted),
            const SizedBox(width: S.s1),
            Flexible(
              child: Text(
                pr.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: F.text(size: 12.5, weight: 590, color: p.fg),
              ),
            ),
            const SizedBox(width: S.s1 + 2),
            Text('$count', style: F.text(size: 11.5, color: p.muted)),
          ],
        ),
      ),
    );
  }

  /// 목록 위: 시작 오류 한 줄, [모두 정리](모든 프로젝트 보기는 정리 가능 합계도).
  /// 맨 위에 둬야 worktree가 많아도 버튼이 아래로 밀려나지 않는다 (2026-12-07).
  /// [cleanup]: 한 프로젝트 보기에서 git 저장소일 때만 버튼을 둔다.
  List<Widget> _top(BuildContext context, {bool cleanup = false}) {
    final p = context.pal;
    final cleanable = _allCleanable();
    return [
      if (_startError case final e?) _line(context, e, p.bad),
      // 한 프로젝트 보기는 개수를 정리 가능 묶음 머리줄이 보여 주므로 버튼만.
      if (widget.allProjects || cleanup)
        Padding(
          padding: const EdgeInsets.only(bottom: S.s2),
          child: Row(
            children: [
              Expanded(
                child: widget.allProjects
                    ? Text(
                        L.rpCleanableCount(cleanable.length),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: F.text(size: 12, color: p.fg2),
                      )
                    : const SizedBox.shrink(),
              ),
              _cleanupAllButton(context, cleanable.length),
            ],
          ),
        ),
    ];
  }

  Widget _files(BuildContext context, ProjectSummary? pr) {
    _filesOpened = true;
    final id = widget.projectId;
    final session = widget.session;
    if (id == null || pr == null || session == null) {
      return Padding(
        padding: const EdgeInsets.all(S.s3),
        child: Text(L.rpUnclassified, style: F.text(size: 12.5, color: context.pal.muted)),
      );
    }
    return FilesTab(controller: c, projectId: id, session: session, reload: _filesReload);
  }

  Widget _history() {
    _historyOpened = true;
    return HistoryTab(
      controller: c,
      projectId: widget.allProjects ? null : widget.projectId,
      session: widget.session,
      reload: _historyReload,
    );
  }

  Widget _line(BuildContext context, String text, Color color) => Padding(
    padding: const EdgeInsets.only(bottom: S.s2),
    child: Text(text, style: F.text(size: 12, color: color)),
  );

  /// worktree 줄 하나. [main]이면 메인 폴더 줄(배지, 정리 없음). [dim]이면 정리 가능(흐린 이름).
  Widget _row(ProjectSummary pr, Worktree w, {bool dim = false, bool now = false, bool main = false}) {
    final k = pathKey(w.path);
    return KeyedSubtree(
      key: ValueKey('wt-$k'),
      child: _WorktreeRow(
      key: _rowKeys.putIfAbsent(k, GlobalKey.new),
      controller: c,
      worktree: w,
      sessions: [
        for (final s in c.board.sessions)
          if (s.projectId == pr.id && pathKey(s.workspace) == k) s,
      ],
      focusedKey: c.focused?.key,
      // 메인 폴더·detached·bare에는 정리가 없다 (DESIGN.md M6.1).
      ops: !main && !w.detached && !w.bare && w.branch != null,
      busy: _working.contains(k) || _cleaningPaths.contains(k),
      locked: _cleaningAll,
      starting: _starting.contains(k),
      dim: dim,
      now: now,
      main: main,
      blocked: main ? null : _blocked[pr.id]?[k],
      onStart: () => _start(pr, w, main: main),
      onCleanup: () => _cleanup(pr, w),
      onError: (m) => _notifyOp(m, failed: true),
      ),
    );
  }
}

/// worktree 줄 (DESIGN.md 2026-12-04). 첫 줄은 브랜치 아이콘·이름(툴팁 = 경로)과
/// 오른쪽 끝 [▶ 여기서 세션 시작]·[정리], 그 아래에 이 worktree의 세션 줄을 들여 쓴다.
class _WorktreeRow extends StatefulWidget {
  const _WorktreeRow({
    super.key,
    required this.controller,
    required this.worktree,
    required this.sessions,
    required this.focusedKey,
    required this.ops,
    required this.busy,
    required this.locked,
    required this.starting,
    required this.dim,
    required this.now,
    this.main = false,
    this.blocked,
    required this.onStart,
    required this.onCleanup,
    required this.onError,
  });
  final BoardController controller;
  final Worktree worktree;
  final List<Session> sessions;
  final String? focusedKey;

  /// [정리]를 할 수 있는 worktree(브랜치가 있음).
  final bool ops;

  /// 정리 중. 아이콘 대신 도는 표시.
  final bool busy;

  /// [모두 정리] 중. 이 줄의 정리는 끈다(도는 표시는 [busy]일 때만).
  final bool locked;

  /// [여기서 세션 시작] 요청 중.
  final bool starting;

  /// 정리 가능 묶음: 이름을 흐리게.
  final bool dim;

  /// 지금 칸 안의 줄: 아이콘·이름을 accent로.
  final bool now;

  /// 정리 못 하는 이유. 있으면 이름 툴팁 둘째 줄.
  final CleanBlock? blocked;

  /// 메인 폴더 줄: 폴더 아이콘과 메인 배지.
  final bool main;
  final VoidCallback onStart;
  final VoidCallback onCleanup;

  /// 목록 위 오류 한 줄 (탐색기 열기 실패).
  final ValueChanged<String> onError;

  @override
  State<_WorktreeRow> createState() => _WorktreeRowState();
}

class _WorktreeRowState extends State<_WorktreeRow> {
  BoardController get c => widget.controller;

  /// 줄 아이콘은 마우스를 올렸거나 줄 안에 포커스가 있을 때만 (키보드 사용자도 Tab으로 닿는다).
  bool _hover = false;
  bool _focus = false;
  final _node = FocusNode(debugLabel: 'worktree-row');

  Future<void> _openExplorer() async {
    try {
      // git은 `C:/git/x`처럼 `/`로 주는데 explorer.exe는 그 경로를 받지 못하고 기본 폴더를 연다.
      final path = widget.worktree.path;
      await openInExplorer(Platform.isWindows ? path.replaceAll('/', '\\') : path);
    } on Object catch (e) {
      widget.onError(L.rpExplorerFailed('$e'));
    }
  }

  /// 오른쪽 클릭 메뉴: [여기서 세션 시작] / [경로 복사] / [탐색기에서 열기] / 구분선 / [정리]. 조건이 안 맞으면 꺼 둔다.
  List<Widget> _menuItems(BuildContext context, {required bool canStart}) => [
    MenuItemButton(
      style: pwMenuItemStyle(context),
      leadingIcon: const Icon(Icons.play_arrow_rounded, size: 15),
      onPressed: canStart && !widget.starting && !widget.busy ? widget.onStart : null,
      child: Text(L.rpStartHere),
    ),
    MenuItemButton(
      style: pwMenuItemStyle(context),
      leadingIcon: const Icon(Icons.copy_outlined, size: 15),
      onPressed: () => Clipboard.setData(ClipboardData(text: widget.worktree.path)),
      child: Text(L.tabCopyPath),
    ),
    MenuItemButton(
      style: pwMenuItemStyle(context),
      leadingIcon: const Icon(Icons.folder_open_outlined, size: 15),
      onPressed: _openExplorer,
      child: Text(L.rpOpenExplorer),
    ),
    const Divider(height: 9),
    MenuItemButton(
      style: pwMenuItemStyle(context, danger: true),
      leadingIcon: const Icon(Icons.delete_outline, size: 15),
      onPressed: widget.ops && !widget.busy && !widget.locked ? widget.onCleanup : null,
      child: Text(L.rpCleanup),
    ),
  ];

  @override
  void initState() {
    super.initState();
    // 포커스가 줄 안에서 아이콘으로 옮겨 갈 때는 onFocusChange가 불리지 않는다: 줄 테두리를 다시 그린다.
    _node.addListener(_onFocus);
  }

  void _onFocus() {
    if (mounted) setState(() => _focus = _node.hasFocus);
  }

  @override
  void dispose() {
    _node.removeListener(_onFocus);
    _node.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final w = widget.worktree;
    final head = w.head;
    final title = w.branch ?? (head == null ? L.gitDetached : '${L.gitDetached} · ${head.length > 7 ? head.substring(0, 7) : head}');
    final k = pathKey(w.path);
    final canStart = !widget.sessions.any((s) => !s.status.isFinished);
    // 바탕과 줄 끝 버튼은 머리 줄에 올렸을 때만: 세션 줄 위에서는 그 세션 줄만 반응한다.
    final show = _hover || _focus;
    return KeyedSubtree(
      child: Focus(
        focusNode: _node,
        child: Container(
      key: ValueKey('wt-row-$k'),
      margin: const EdgeInsets.only(bottom: 2),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(R.sm)),
      foregroundDecoration: _node.hasPrimaryFocus ? focusRing(context, R.sm) : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 오른쪽 버튼 = worktree 메뉴. 세션 줄 위에서는 세션 메뉴가 뜬다.
          ContextMenuRegion(
            menuChildren: _menuItems(context, canStart: canStart),
            child: MouseRegion(
            onEnter: (_) => setState(() => _hover = true),
            onExit: (_) => setState(() => _hover = false),
            child: Container(
            key: ValueKey('wt-head-$k'),
            decoration: BoxDecoration(
              color: _hover ? p.fillHover : const Color(0x00000000),
              borderRadius: BorderRadius.circular(R.sm),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            // 높이는 줄 끝 아이콘 버튼(여백 4 + 아이콘 15 + 여백 4)에 맞춰 둔다: 마우스를 올려 버튼이 나타나도 아래 줄이 밀리지 않는다.
            child: SizedBox(
            height: 23,
            child: Row(
              children: [
                Icon(
                  widget.main ? Icons.folder_outlined : (w.detached ? Icons.commit : Icons.call_split),
                  size: 14,
                  color: widget.now ? p.accent : (widget.dim ? p.faint : p.muted),
                ),
                const SizedBox(width: S.s1 + 2),
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: Tooltip(
                          message: switch (widget.blocked) {
                            final why? => '${w.path}\n${L.rpBlocked(why)}',
                            null => w.path,
                          },
                          waitDuration: const Duration(milliseconds: 600),
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: F.text(size: 12.5, weight: widget.dim ? 500 : 560, color: widget.dim ? p.muted : p.fg),
                          ),
                        ),
                      ),
                      if (widget.main) ...[const SizedBox(width: S.s1 + 2), const MainFolderBadge()],
                    ],
                  ),
                ),
                if (widget.busy) Padding(padding: const EdgeInsets.only(right: S.s1), child: RunSpinner(color: p.muted)),
                if (!show && !widget.busy && widget.sessions.isEmpty)
                  Text(L.rpNoSession, maxLines: 1, style: F.text(size: 11, color: p.faint)),
                // 정리 중에는 시작하지 않는다(지워지고 있는 폴더에 세션을 띄우지 않게).
                if (show && canStart && !widget.busy)
                  PwIconButton(
                    key: ValueKey('wt-start-$k'),
                    icon: Icons.play_arrow_rounded,
                    tooltip: L.rpStartHere,
                    onPressed: widget.starting ? null : widget.onStart,
                  ),
                // 끝나지 않은 세션이 있으면 정리할 수 없다(서버도 막는다): 휴지통을 띄우지 않는다.
                if (show && widget.ops && canStart && !widget.busy && !widget.locked)
                  PwIconButton(
                    key: ValueKey('wt-cleanup-$k'),
                    icon: Icons.delete_outline,
                    tooltip: L.rpCleanup,
                    onPressed: widget.onCleanup,
                  ),
              ],
            ),
            ),
            ),
            ),
          ),
          // 들여쓰기는 줄 안쪽에서: 고른 줄의 바탕이 worktree 줄과 좌우를 맞춘다.
          for (final s in widget.sessions)
            _SessionRow(key: ValueKey('wt-session-${s.key}'), controller: c, session: s, focused: s.key == widget.focusedKey),
        ],
      ),
        ),
      ),
    );
  }
}

/// worktree 카드의 세션 줄 하나. 누르면 크게 보기, 오른쪽 클릭이면 메뉴([열기] [경로 복사] [세션 삭제]).
/// [중지] 아이콘이 없는 줄도 그 자리를 비워 두어 상태 글자가 줄마다 같은 곳에 선다.
class _SessionRow extends StatefulWidget {
  const _SessionRow({super.key, required this.controller, required this.session, required this.focused});
  final BoardController controller;
  final Session session;
  final bool focused;

  @override
  State<_SessionRow> createState() => _SessionRowState();
}

class _SessionRowState extends State<_SessionRow> {
  /// [PwIconButton] 한 변(아이콘 15 + 안쪽 여백 4×2).
  static const _iconSlot = 23.0;

  BoardController get c => widget.controller;

  /// [세션 삭제]. owned 살아 있음 = 중지 확인창을 거쳐야만 중지하고
  /// 끝나면 보드에서도 지운다(`stopSession`이 거는 자동 지우기, 여기서 따로 부르지 않는다). 끝난 세션·stale observed 세션 = 보드에서 지우기.
  /// 그 밖의 터미널에서 띄운 살아 있는 세션은 pitwall이 끌 수 없어 꺼 둔다.
  Future<void> _delete() async {
    final s = widget.session;
    if (s.canStop) {
      if (!c.isStopping(s)) await confirmStopSession(context, c, s);
      return;
    }
    if (s.canDismiss) await c.dismissSession(s);
  }

  List<Widget> _menuItems(BuildContext context) {
    final p = context.pal;
    final s = widget.session;
    final canDelete = s.canStop ? !c.isStopping(s) : s.canDismiss;
    return [
      MenuItemButton(
        style: pwMenuItemStyle(context),
        leadingIcon: const Icon(Icons.open_in_full, size: 15),
        onPressed: () => c.openSession(s),
        child: Text(L.rpSessionOpen),
      ),
      MenuItemButton(
        style: pwMenuItemStyle(context),
        leadingIcon: const Icon(Icons.copy_outlined, size: 15),
        onPressed: () => Clipboard.setData(ClipboardData(text: s.workspace)),
        child: Text(L.tabCopyPath),
      ),
      const Divider(height: 9),
      MenuItemButton(
        style: pwMenuItemStyle(context, danger: true),
        leadingIcon: const Icon(Icons.delete_outline, size: 15),
        onPressed: canDelete ? _delete : null,
        child: Text(L.rpSessionDelete),
      ),
      if (!s.canStop && !s.canDismiss)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 240),
            child: Text(L.rpSessionDeleteObserved, style: F.text(size: 11.5, color: p.muted)),
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final s = widget.session;
    final focused = widget.focused;
    // 고른 줄: 바탕 없이 왼쪽 강조색 막대와 진한 글자(라이트·다크 모두, 지금 칸의 옅은 강조색 위에서도).
    final row = HoverSurface(
      onTap: () => c.openSession(s),
      color: const Color(0x00000000),
      noBorder: true,
      radius: R.sm,
      padding: const EdgeInsets.fromLTRB(21, 4, 6, 4),
      child: Row(
        children: [
          StatusGlyph(s.status, size: 10),
          const SizedBox(width: S.s1 + 2),
          Expanded(
            child: Text(
              s.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: F.text(size: 12, weight: focused ? 590 : 510, color: focused ? p.fg : p.fg2),
            ),
          ),
          const SizedBox(width: S.s1),
          if (s.contextPercent != null) ...[ContextChip(session: s, controller: c), const SizedBox(width: S.s1 + 2)],
          // 상태 글자는 제 폭만: Flexible이면 이름과 남는 폭을 반씩 나눠 이름이 일찍 잘리고 오른쪽이 빈다.
          Text(
            L.status(s.status),
            maxLines: 1,
            style: F.text(size: 11, color: s.status.isWaiting ? p.hot : p.muted),
          ),
          // [중지]: 분할 칸 머리줄과 같은 확인창을 거친다. 확인 없이 끄는 길은 없다.
          if (s.canStop)
            PwIconButton(
              key: ValueKey('wt-stop-${s.key}'),
              icon: Icons.stop_circle_outlined,
              tooltip: c.isStopping(s) ? L.sessionStopping : L.sessionStop,
              onPressed: c.isStopping(s) ? null : () => confirmStopSession(context, c, s),
            )
          else
            const SizedBox(width: _iconSlot, height: _iconSlot),
        ],
      ),
    );
    // 오른쪽 버튼 = 메뉴. 왼쪽 버튼 누르기는 그대로 그 세션 보기.
    final marked = focused
        ? Stack(children: [
            row,
            Positioned(
              key: const ValueKey('wt-session-mark'),
              left: 10,
              top: 5,
              bottom: 5,
              child: Container(width: 2.5, decoration: BoxDecoration(color: p.accent, borderRadius: BorderRadius.circular(2))),
            ),
          ])
        : row;
    return ContextMenuRegion(menuChildren: _menuItems(context), child: marked);
  }
}

/// 보관됨 줄: 흐린 브랜치 아이콘·이름, 마우스를 올리면 오른쪽 끝 [되살리기].
class _ArchivedRow extends StatefulWidget {
  const _ArchivedRow({super.key, required this.branch, required this.busy, required this.onRestore});
  final String branch;

  /// 되살리는 중: 버튼 대신 도는 표시.
  final bool busy;
  final VoidCallback onRestore;

  @override
  State<_ArchivedRow> createState() => _ArchivedRowState();
}

class _ArchivedRowState extends State<_ArchivedRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(6, 2, 0, 2),
        child: SizedBox(
          height: 23,
          child: Row(
            children: [
              Icon(Icons.inventory_2_outlined, size: 13, color: p.faint),
              const SizedBox(width: S.s1 + 2),
              Expanded(
                child: Text(
                  widget.branch,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: F.text(size: 12.5, weight: 500, color: p.muted),
                ),
              ),
              if (widget.busy)
                SizedBox(width: 23, child: Center(child: RunSpinner(color: p.muted)))
              else if (_hover)
                PwIconButton(
                  key: ValueKey('wt-restore-${widget.branch}'),
                  icon: Icons.restore,
                  tooltip: L.rpRestore,
                  onPressed: widget.onRestore,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
