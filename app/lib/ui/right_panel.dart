// 크게 보기 오른쪽 worktree 패널 (DESIGN.md 8.1 "분할 화면" 2026-12-01 오른쪽 패널, 목업 docs/mockups/worktree-tab.html).
//
// 탭 두 개: [파일](지금 세션 worktree의 폴더 트리, files_tab.dart)과 [worktree](그 프로젝트의 worktree 카드).
// 보드("전체 세션")에서는 세션이 없어 [worktree]만 보이고, 탭 자리에 프로젝트 고르기가 온다 (M6.9 피드백, 13장).
// worktree 탭은 이미 있는 git 요약(`GET /api/projects/:id/git`)만 쓴다. 탭은 고른 것만 읽는다.

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import '../api/launch_types.dart';
import '../api/project_types.dart';
import '../api/types.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../state/memory_editor.dart' show describeApiError;
import '../theme/tokens.dart';
import 'common.dart';
import 'context_chip.dart';
import 'files_tab.dart';
import 'jira/jira_session_tab.dart';
import 'dialog_kit.dart' show showConfirm;
import 'new_session_dialog.dart';
import 'stop_confirm.dart';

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
          color: p.panel,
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

/// 펼친 패널. [projectId]가 null이면(미분류 세션) 안내 한 줄.
class RightPanel extends StatefulWidget {
  const RightPanel({
    super.key,
    required this.controller,
    required this.projectId,
    required this.session,
    required this.onCollapse,
    this.header,
    this.showCollapse = true,
  });
  final BoardController controller;
  final String? projectId;

  /// 활성 칸 세션. [파일] 탭의 root는 이 세션의 작업 위치다. null이면(보드) [worktree]만.
  final Session? session;
  final VoidCallback onCollapse;

  /// 탭 자리에 둘 위젯(보드의 프로젝트 고르기). 없으면 [파일]·[worktree] 탭.
  final Widget? header;

  /// 머리줄의 [>](접기). 좁은 창에서 겹쳐 펼 때는 오른쪽 줄이 접기를 맡으므로 false.
  final bool showCollapse;

  @override
  State<RightPanel> createState() => _RightPanelState();
}

class _RightPanelState extends State<RightPanel> {
  GitSummary? _git;
  String? _error;
  bool _loading = false;
  int _gen = 0;

  /// 마지막으로 읽었을 때의 그 프로젝트 세션 작업 폴더 모음. 바뀌면 다시 읽는다.
  Set<String>? _readFor;
  String? _readProject;
  String? _startError;
  final _starting = <String>{};

  /// [파일] 탭 [새로고침] 횟수.
  int _filesReload = 0;

  /// [파일] 탭을 한 번이라도 그렸다.
  bool _filesOpened = false;

  bool get _onWorktrees =>
      widget.session == null ||
      c.rightPanelTab == RightPanelTab.worktrees ||
      (c.rightPanelTab == RightPanelTab.jira && !c.jira.hasJira);

  /// 크게 보기에서 [Jira] 탭 (DESIGN.md M6.5-J1). Jira 계정이 있을 때만.
  bool get _onJira => widget.session != null && c.rightPanelTab == RightPanelTab.jira && c.jira.hasJira;
  /// 합치기·정리 결과 한 줄 (DESIGN.md M6.1). [_opFailed]면 오류 색.
  String? _opMessage;
  bool _opFailed = false;

  /// 합치기·정리 중인 worktree 경로 키. 그 카드 버튼을 끈다.
  final _working = <String>{};

  /// 정리 가능 worktree 경로 (서버가 준 순서). 못 읽으면 비어 있다 (DESIGN.md M6.1 "정리 가능 표시").
  List<String> _cleanable = const [];

  /// [모두 정리] 중. [모두 정리]와 카드 정리 버튼을 모두 끈다.
  bool _cleaningAll = false;

  BoardController get c => widget.controller;

  Set<String> _workspaces() => {
    for (final s in c.board.sessions)
      if (s.projectId == widget.projectId) pathKey(s.workspace),
  };

  /// 마지막으로 그린 세션 줄의 재료. 같으면 다시 그리지 않는다(다른 프로젝트·활동 글자만의 변화).
  List<Object?>? _drawn;

  List<Object?> _signature() => [
    c.rightPanelTab,
    c.board.projects,
    c.focused?.key,
    for (final s in c.board.sessions)
      if (s.projectId == widget.projectId) (s.key, s.workspace, s.status, s.canStop, c.isStopping(s)),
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
    if (old.projectId != widget.projectId) {
      _git = null;
      _error = null;
      _startError = null;
      _readProject = null;
      _opMessage = null;
      _cleanable = const [];
      if (_onWorktrees) _load();
    }
  }

  @override
  void dispose() {
    c.content.removeListener(_onBoard);
    super.dispose();
  }

  void _onBoard() {
    if (!mounted) return;
    if (_onWorktrees && widget.projectId != null && _readProject != widget.projectId) {
      _load(); // [worktree] 탭으로 처음 왔거나 프로젝트가 바뀐 뒤 처음 본다.
      return;
    }
    if (widget.projectId == null || _readProject != widget.projectId) {
      setState(() {}); // 탭이 바뀌었거나 세션 상태가 바뀌었다.
      return;
    }
    final now = _workspaces();
    final before = _readFor;
    if (before != null && (now.length != before.length || !now.containsAll(before))) {
      _load();
    } else if (!listEquals(_signature(), _drawn)) {
      setState(() {}); // 이 프로젝트 세션의 상태가 바뀌었다: 카드의 세션 줄만 다시 그린다.
    }
  }

  Future<void> _load() async {
    final id = widget.projectId;
    _readProject = id;
    if (id == null) return;
    _readFor = _workspaces();
    final gen = ++_gen;
    setState(() => _loading = true);
    // 정리 가능 목록은 git 요약과 같이 읽는다. 못 읽으면 표시만 없다.
    final cleanable = c.fetchCleanable(id).then<List<String>>((v) => v, onError: (Object _) => const <String>[]);
    try {
      final g = await c.fetchGit(id);
      final ready = await cleanable;
      if (!mounted || gen != _gen) return;
      setState(() {
        _git = g;
        _cleanable = ready;
        _error = null;
        _loading = false;
      });
    } on Object catch (e) {
      if (!mounted || gen != _gen) return;
      setState(() {
        _error = L.rpLoadFailed(describeApiError(e));
        _loading = false;
      });
    }
  }

  ProjectSummary? get _project {
    for (final p in c.board.projects) {
      if (p.id == widget.projectId) return p;
    }
    return null;
  }

  Future<void> _start(ProjectSummary pr, Worktree w, bool main) async {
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

  /// [정리]: 확인 창 → 요청 1건 → 결과 한 줄 → git 요약 다시 읽기.
  /// 확인 창에서 누르지 않으면 아무것도 보내지 않는다 (DESIGN.md M6.1 "worktree 동작").
  Future<void> _op(
    Worktree w, {
    required String title,
    required String body,
    required String confirmLabel,
    required bool danger,
    required Future<String> Function() run,
  }) async {
    final k = pathKey(w.path);
    if (_working.contains(k)) return;
    final ok = await showConfirm(context, title: title, body: body, confirmLabel: confirmLabel, danger: danger);
    if (!ok || !mounted) return;
    setState(() {
      _working.add(k);
      _opMessage = null;
    });
    String message;
    var failed = false;
    try {
      message = await run();
    } on Object catch (e) {
      failed = true;
      message = L.rpOpFailed(c.errorText(e));
    }
    if (!mounted) return;
    setState(() {
      _working.remove(k);
      _opMessage = message;
      _opFailed = failed;
    });
    await _load();
  }

  Future<void> _cleanup(ProjectSummary pr, Worktree w) => _op(
    w,
    title: L.rpCleanup,
    body: L.rpCleanupConfirm(w.path),
    confirmLabel: L.rpCleanup,
    danger: true,
    run: () async {
      final r = await c.removeWorktree(pr.id, w.path);
      return r.branchDeleted ? L.rpCleaned(r.branch) : L.rpCleanedKeptBranch(r.branch);
    },
  );

  /// [모두 정리]: 확인 창 → 정리 API를 경로마다 차례로 → 결과 한 줄 → 다시 읽기.
  /// 일괄 API는 없다: 서버가 경로마다 다시 검사한다 (DESIGN.md M6.1 "정리 가능 표시").
  Future<void> _cleanupAll(ProjectSummary pr) async {
    final paths = _cleanable;
    if (_cleaningAll || paths.isEmpty) return;
    final ok = await showConfirm(
      context,
      title: L.rpCleanupAll,
      body: '${L.rpCleanupAllConfirm(paths.length)}\n\n${paths.join('\n')}',
      confirmLabel: L.rpCleanupAll,
      danger: true,
    );
    if (!ok || !mounted) return;
    setState(() {
      _cleaningAll = true;
      _opMessage = null;
    });
    var done = 0;
    String? firstError;
    var failed = 0;
    for (final path in paths) {
      try {
        await c.removeWorktree(pr.id, path);
        done++;
      } on Object catch (e) {
        failed++;
        firstError ??= c.errorText(e);
      }
    }
    if (!mounted) return;
    setState(() {
      _cleaningAll = false;
      _opMessage = failed == 0 ? L.rpCleanedAll(done) : L.rpCleanedSome(done, failed, firstError ?? '');
      _opFailed = failed > 0;
    });
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    _drawn = _signature();
    final p = context.pal;
    final pr = _project;
    final tab = _onJira ? 2 : (_onWorktrees ? 1 : 0);
    return Container(
      key: const ValueKey('right-panel'),
      width: rightPanelWidth,
      decoration: BoxDecoration(
        color: p.panel,
        border: Border(left: BorderSide(color: p.line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            height: 38,
            padding: const EdgeInsets.only(left: S.s3, right: S.s1),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.line))),
            child: Row(
              children: [
                if (widget.header case final h?)
                  Expanded(child: h)
                else ...[
                  ListenableBuilder(
                    listenable: c.jira,
                    builder: (context, _) => Segmented<RightPanelTab>(
                      keyPrefix: 'right-panel-tab',
                      value: _onJira ? RightPanelTab.jira : (_onWorktrees ? RightPanelTab.worktrees : RightPanelTab.files),
                      onChanged: c.setRightPanelTab,
                      // 300px 폭에 [새로고침]·[접기]와 함께 들어가도록 아이콘 없이 글자만. Jira는 안 읽은 수.
                      options: [
                        SegmentOption(RightPanelTab.files, L.rpTabFiles, id: 'files'),
                        SegmentOption(RightPanelTab.worktrees, L.gitWorktrees, id: 'worktrees'),
                        if (c.jira.hasJira)
                          SegmentOption(
                            RightPanelTab.jira,
                            L.viewJira,
                            id: 'jira',
                            count: c.jira.unread > 0 ? c.jira.unread : null,
                          ),
                      ],
                    ),
                  ),
                  const Spacer(),
                ],
                // 읽는 동안은 [새로고침] 자리에 도는 표시 (자리를 더 쓰지 않는다).
                if (_onJira)
                  const SizedBox.shrink()
                else if (_loading && _onWorktrees)
                  SizedBox(width: 23, child: Center(child: RunSpinner(color: p.muted)))
                else if (widget.projectId != null)
                  PwIconButton(
                    key: const ValueKey('right-panel-refresh'),
                    icon: Icons.refresh,
                    tooltip: L.gitRefresh,
                    onPressed: _onWorktrees ? _load : () => setState(() => _filesReload++),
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
                _filesOpened || (!_onWorktrees && !_onJira) ? _files(context, pr) : const SizedBox.shrink(),
                _onWorktrees ? _body(context, pr) : const SizedBox.shrink(),
                // 보일 때만 만든다: 펼칠 때·세션을 바꿀 때 한 번 받는다 (패널이 접혀 있으면 이 위젯 자체가 없다, M6.5-J2).
                _onJira
                    ? JiraSessionTab(
                        api: c.jiraWorkspaceApi,
                        jira: c.jira,
                        branch: widget.session?.branch,
                        onOpen: (req) {
                          c.jira.requestOpen(req);
                          c.setView(AppView.jira);
                        },
                      )
                    : const SizedBox.shrink(),
              ]),
            ),
          ),
        ],
      ),
    );
  }

  Widget _body(BuildContext context, ProjectSummary? pr) {
    final p = context.pal;
    if (widget.projectId == null || pr == null) {
      return Padding(
        padding: const EdgeInsets.all(S.s3),
        child: Text(L.rpUnclassified, style: F.text(size: 12.5, color: p.muted)),
      );
    }
    final git = _git;
    final mainKey = pathKey(pr.path);
    final trees = [...?git?.worktrees.where((w) => !w.bare)]
      ..sort((a, b) {
        final am = pathKey(a.path) == mainKey, bm = pathKey(b.path) == mainKey;
        if (am != bm) return am ? -1 : 1;
        // detached는 이름이 없어 뒤로.
        return (a.branch ?? '\u{FFFF}').compareTo(b.branch ?? '\u{FFFF}');
      });
    return ListView(
      padding: const EdgeInsets.all(S.s2),
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: PwButton(
            key: const ValueKey('right-panel-new-worktree'),
            label: L.rpNewWorktree,
            icon: Icons.call_split,
            kind: ButtonKind.secondary,
            onPressed: () => showNewSessionDialog(context, c, projectId: pr.id),
          ),
        ),
        const SizedBox(height: S.s2),
        if (_error case final e?) _line(context, e, p.bad),
        if (_startError case final e?) _line(context, e, p.bad),
        if (_opMessage case final m?)
          KeyedSubtree(key: const ValueKey('wt-op-message'), child: _line(context, m, _opFailed ? p.bad : p.fg2)),
        if (_cleanable.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: S.s2),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    L.rpCleanableCount(_cleanable.length),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: F.text(size: 12, color: p.fg2),
                  ),
                ),
                if (_cleaningAll) Padding(padding: const EdgeInsets.only(right: S.s1), child: RunSpinner(color: p.muted)),
                PwButton(
                  key: const ValueKey('wt-cleanup-all'),
                  label: L.rpCleanupAll,
                  icon: Icons.delete_sweep_outlined,
                  kind: ButtonKind.secondary,
                  onPressed: _cleaningAll || _working.isNotEmpty ? null : () => _cleanupAll(pr),
                ),
              ],
            ),
          ),
        for (final w in trees) ...[
          _card(context, pr, w, pathKey(w.path) == mainKey, git?.branch),
          const SizedBox(height: S.s2),
        ],
      ],
    );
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

  Widget _line(BuildContext context, String text, Color color) => Padding(
    padding: const EdgeInsets.only(bottom: S.s2),
    child: Text(text, style: F.text(size: 12, color: color)),
  );

  /// [into]는 메인 폴더의 지금 브랜치(합치기 대상). detached면 null이라 [합치기]를 끈다.
  Widget _card(BuildContext context, ProjectSummary pr, Worktree w, bool main, String? into) {
    final p = context.pal;
    final k = pathKey(w.path);
    final branch = w.branch;
    // 메인 폴더·detached·bare에는 합치기·정리가 없다 (DESIGN.md M6.1).
    final ops = !main && !w.detached && !w.bare && branch != null;
    final busy = _working.contains(k) || _cleaningAll;
    final cleanable = ops && _cleanable.any((path) => pathKey(path) == k);
    final sessions = [
      for (final s in c.board.sessions)
        if (s.projectId == pr.id && pathKey(s.workspace) == k) s,
    ];
    final focused = c.focused?.key;
    final head = w.head;
    final title = w.branch ?? (head == null ? L.gitDetached : '${L.gitDetached} · ${head.length > 7 ? head.substring(0, 7) : head}');
    return Container(
      key: ValueKey('wt-$k'),
      padding: const EdgeInsets.all(S.s2 + 2),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(R.md),
        border: Border.all(color: p.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(w.detached ? Icons.commit : Icons.call_split, size: 14, color: p.muted),
              const SizedBox(width: S.s1 + 2),
              // 이름(+ 메인 배지)이 남는 폭을 다 맡는다: 오른쪽 아이콘은 이름 길이와 상관없이 늘 카드 오른쪽 끝.
              // (`Flexible` + `Spacer`는 남는 폭을 반씩 나눠, 이름이 짧으면 아이콘이 가운데 쪽으로 밀렸다.)
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: F.text(size: 12.5, weight: 590, color: p.fg),
                      ),
                    ),
                    if (main) ...[
                      const SizedBox(width: S.s1 + 2),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(R.pill),
                          border: Border.all(color: p.line),
                        ),
                        child: Text(L.newLocMain, maxLines: 1, style: F.text(size: 10.5, color: p.muted)),
                      ),
                    ],
                    // 지워도 잃을 게 없는 worktree (DESIGN.md M6.1 "정리 가능 표시"). 메인 배지와 같은 모양.
                    if (cleanable) ...[
                      const SizedBox(width: S.s1 + 2),
                      Tooltip(
                        message: L.rpCleanableTip,
                        waitDuration: const Duration(milliseconds: 400),
                        child: Container(
                          key: ValueKey('wt-cleanable-$k'),
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                          decoration: BoxDecoration(
                            color: p.readyBg,
                            borderRadius: BorderRadius.circular(R.pill),
                            border: Border.all(color: p.ready.withValues(alpha: 0.4)),
                          ),
                          child: Text(L.rpCleanable, maxLines: 1, style: F.text(size: 10.5, color: p.ready)),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              // 정리는 머리줄 오른쪽 끝 아이콘. 브랜치 이름이 줄어들고 버튼은 늘 보인다. (합치기는 2026-12-02에 없앰)
              if (ops) ...[
                if (busy) Padding(padding: const EdgeInsets.only(right: S.s1), child: RunSpinner(color: p.muted)),
                PwIconButton(
                  key: ValueKey('wt-cleanup-$k'),
                  icon: Icons.delete_outline,
                  tooltip: L.rpCleanup,
                  onPressed: busy ? null : () => _cleanup(pr, w),
                ),
              ],
            ],
          ),
          const SizedBox(height: 2),
          Tooltip(
            message: w.path,
            waitDuration: const Duration(milliseconds: 600),
            child: Text(
              w.path,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: F.text(size: 11.5, color: p.muted),
            ),
          ),
          if (sessions.isNotEmpty) const SizedBox(height: S.s1 + 2),
          for (final s in sessions)
            _SessionRow(key: ValueKey('wt-session-${s.key}'), controller: c, session: s, focused: s.key == focused),
          // [여기서 세션 시작]은 그 worktree에 끝나지 않은 세션이 없을 때만 (이미 도는 세션이 있으면 헷갈린다).
          if (!sessions.any((s) => !s.status.isFinished)) ...[
            const SizedBox(height: S.s1 + 2),
            Align(
              alignment: Alignment.centerLeft,
              child: PwButton(
                key: ValueKey('wt-start-$k'),
                label: L.rpStartHere,
                icon: Icons.play_arrow_rounded,
                kind: ButtonKind.secondary,
                onPressed: _starting.contains(k) ? null : () => _start(pr, w, main),
              ),
            ),
          ],
        ],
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
  final _menu = MenuController();

  /// [PwIconButton] 한 변(아이콘 15 + 안쪽 여백 4×2).
  static const _iconSlot = 23.0;

  BoardController get c => widget.controller;

  /// [세션 삭제] (DESIGN.md 8.1 오른쪽 패널 "세션 줄 메뉴"). owned 살아 있음 = 중지 확인창을 거쳐야만 중지하고
  /// 끝나면 보드에서도 지운다(`stopSession`이 거는 자동 지우기, 여기서 따로 부르지 않는다). 끝난 세션 = 보드에서 지우기. 터미널에서 띄운 살아 있는 세션은 pitwall이 끌 수 없어 꺼 둔다.
  Future<void> _delete() async {
    final s = widget.session;
    if (s.canStop) {
      if (!c.isStopping(s)) await confirmStopSession(context, c, s);
      return;
    }
    if (s.status.isFinished) await c.dismissSession(s);
  }

  List<Widget> _menuItems(BuildContext context) {
    final p = context.pal;
    final s = widget.session;
    final canDelete = s.canStop ? !c.isStopping(s) : s.status.isFinished;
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
      if (!s.canStop && !s.status.isFinished)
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
    final row = HoverSurface(
      onTap: () => c.openSession(s),
      color: focused ? p.fill : const Color(0x00000000),
      noBorder: true,
      radius: R.sm,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: Row(
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: p.status(s.status), shape: BoxShape.circle),
          ),
          const SizedBox(width: S.s1 + 2),
          Expanded(
            child: Text(
              s.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: F.text(size: 12, weight: focused ? 590 : 510, color: p.fg2),
            ),
          ),
          const SizedBox(width: S.s1),
          if (s.contextPercent != null) ...[ContextChip(session: s, controller: c), const SizedBox(width: S.s1 + 2)],
          Flexible(
            child: Text(
              L.status(s.status),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: F.text(size: 11, color: s.status.isWaiting ? p.hot : p.muted),
            ),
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
    return MenuAnchor(
      controller: _menu,
      style: pwMenuStyle(context),
      menuChildren: _menuItems(context),
      child: GestureDetector(
        onSecondaryTapUp: (d) => _menu.open(position: d.localPosition),
        child: row,
      ),
    );
  }
}
