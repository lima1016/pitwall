// 크게 보기 오른쪽 패널의 [기록] 탭 (DESIGN.md M6.3-2, Orca "Agent Session History"식).
//
// pitwall 밖에서 시작한 것까지 등록된 프로젝트 안의 Claude 대화를 최근 순으로 보인다.
// 범위: 지금 세션의 브랜치 / 프로젝트 / 전체. 전체를 한 번 읽고 범위·검색은 앱에서 거른다
// (서버도 같은 파일을 훑은 뒤 거르므로 결과가 같고, 범위마다 개수를 보일 수 있다).
// 줄을 누르면 펼쳐서 폴더·첫 프롬프트와 [이어서] · [id 복사] · [명령 복사].
// [이어서]는 사용자가 누를 때만 서버를 부른다. 목록은 탭을 열 때, 범위를 바꿀 때, [새로고침]을 누를 때 읽는다.
// 맨 위에는 끊긴 pitwall 세션(M6.3 `GET /api/sessions/resumable`, 예전 사이드바 "이어서 하기")을 [끊김] 표시로 둔다.
// 기록에 같은 id가 있으면 한 줄로 합치고, [이어서]는 같은 위치 복원(`…/resumable/:id/resume`), [지우기]는 목록에서만 뺀다.

import 'dart:async' show unawaited;

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import '../api/launch_types.dart' show lastSegment, pathKey;
import '../api/restore_types.dart';
import '../api/types.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../state/memory_editor.dart' show describeApiError;
import '../theme/tokens.dart';
import 'agent_logo.dart';
import 'common.dart';

/// 기록을 볼 범위.
enum HistoryScope { worktree, project, all }

/// 한 줄: 기록 항목, 끊긴 세션, 또는 둘 다(같은 id).
class _Row {
  const _Row({this.entry, this.cut});
  final HistoryEntry? entry;
  final Resumable? cut;

  String get id => cut?.sessionId ?? entry!.sessionId;
  String get projectId => cut?.projectId ?? entry!.projectId;

  /// 범위를 가르는 폴더: 끊긴 세션은 작업 위치, 기록은 대화를 시작한 폴더.
  String get dir => cut?.workspace ?? entry!.cwd;
  String get label => entry?.label ?? cut!.label;
  String? get branch => cut?.branch ?? entry?.branch;
  DateTime? get lastAt => cut?.lastAt ?? entry?.lastAt;
  Agent get agent => entry?.agent ?? cut!.agent;
}

class HistoryTab extends StatefulWidget {
  const HistoryTab({
    super.key,
    required this.controller,
    required this.projectId,
    required this.session,
    required this.reload,
  });
  final BoardController controller;

  /// 지금 프로젝트. 없으면(전체 세션·미분류) [전체]만.
  final String? projectId;

  /// 활성 칸 세션. 있으면 [이 worktree]가 그 `workspace`다.
  final Session? session;

  /// 패널 [새로고침]을 누를 때마다 바뀐다.
  final int reload;

  @override
  State<HistoryTab> createState() => _HistoryTabState();
}

class _HistoryTabState extends State<HistoryTab> {
  HistoryScope? _picked;
  List<HistoryEntry> _entries = const [];
  String? _error;
  bool _loading = false;
  int _gen = 0;

  /// 한 번 읽었다. [새로고침]을 누를 때만 다시 읽는다.
  bool _read = false;

  final _search = TextEditingController();
  String _query = '';

  /// 펼친 줄의 세션 id.
  String? _open;

  /// [이어서] 중인 세션 id와 그 줄의 실패 문구.
  final _resuming = <String>{};
  final _failed = <String, String>{};

  /// 마지막으로 그린 끊긴 세션 목록. 바뀔 때만 다시 그린다.
  List<Resumable> _cuts = const [];

  BoardController get c => widget.controller;

  List<HistoryScope> get _scopes => [
    if (widget.session != null && widget.projectId != null) HistoryScope.worktree,
    if (widget.projectId != null) HistoryScope.project,
    HistoryScope.all,
  ];

  /// 고른 범위가 지금 없으면(세션·프로젝트가 바뀜) 가장 좁은 범위.
  HistoryScope get _scope {
    final p = _picked;
    return p != null && _scopes.contains(p) ? p : _scopes.first;
  }

  @override
  void initState() {
    super.initState();
    _cuts = c.resumable;
    c.addListener(_onController);
    _load();
  }

  @override
  void didUpdateWidget(HistoryTab old) {
    super.didUpdateWidget(old);
    if (!identical(old.controller, widget.controller)) {
      old.controller.removeListener(_onController);
      widget.controller.addListener(_onController);
      _onController();
    }
    if (old.reload != widget.reload) {
      _load(force: true);
      unawaited(c.reloadResumable());
    }
  }

  @override
  void dispose() {
    c.removeListener(_onController);
    _search.dispose();
    super.dispose();
  }

  void _onController() {
    if (identical(c.resumable, _cuts)) return;
    setState(() => _cuts = c.resumable);
  }

  Future<void> _load({bool force = false}) async {
    if (_read && !force) return;
    _read = true;
    final gen = ++_gen;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await c.fetchHistory();
      if (!mounted || gen != _gen) return;
      setState(() {
        _entries = list;
        _loading = false;
      });
    } on Object catch (e) {
      if (!mounted || gen != _gen) return;
      setState(() {
        _entries = const [];
        _error = L.historyLoadFailed(describeApiError(e));
        _loading = false;
      });
    }
  }

  /// 끊긴 세션이 맨 위, 그다음 기록(같은 id는 끊긴 줄에 합친다).
  List<_Row> get _rows {
    final byId = {for (final e in _entries) e.sessionId: e};
    final cutIds = {for (final r in _cuts) r.sessionId};
    return [
      for (final r in _cuts) _Row(cut: r, entry: byId[r.sessionId]),
      for (final e in _entries)
        if (!cutIds.contains(e.sessionId)) _Row(entry: e),
    ];
  }

  /// 그 범위에 드는 줄. 브랜치 범위는 세션 작업 위치 안(하위 폴더 포함).
  bool _inScope(_Row e, HistoryScope s) {
    switch (s) {
      case HistoryScope.all:
        return true;
      case HistoryScope.project:
        return e.projectId == widget.projectId;
      case HistoryScope.worktree:
        final ws = widget.session?.workspace;
        if (ws == null || e.projectId != widget.projectId) return false;
        final cwd = pathKey(e.dir), root = pathKey(ws);
        return cwd == root || cwd.startsWith('$root/');
    }
  }

  /// 범위 이름: 지금 세션의 브랜치(없으면 폴더 이름) · 프로젝트 이름 · 전체.
  String _scopeLabel(HistoryScope s) {
    switch (s) {
      case HistoryScope.worktree:
        final session = widget.session;
        return session?.branch ?? (session == null ? L.historyScopeWorktree : lastSegment(session.workspace));
      case HistoryScope.project:
        for (final pr in c.board.projects) {
          if (pr.id == widget.projectId) return pr.name;
        }
        return L.historyScopeProject;
      case HistoryScope.all:
        return L.historyScopeAll;
    }
  }

  void _pickScope(HistoryScope s) => setState(() => _picked = s);

  List<_Row> _shown(List<_Row> rows) {
    final q = _query.trim().toLowerCase();
    final scope = _scope;
    bool hit(_Row r) => [
      r.label,
      r.entry?.firstPrompt ?? '',
      r.branch ?? '',
      r.dir,
      r.cut?.name ?? '',
    ].any((t) => t.toLowerCase().contains(q));
    return [
      for (final r in rows)
        if (_inScope(r, scope) && (q.isEmpty || hit(r))) r,
    ];
  }

  /// [이어서]: 끊긴 세션은 같은 위치 복원, 기록은 그 폴더에서. 성공하면 줄을 뺀다.
  Future<void> _resume(_Row r) async {
    final id = r.id;
    if (!_resuming.add(id)) return;
    setState(() => _failed.remove(id));
    final cut = r.cut;
    final err = cut != null ? await c.resumeSession(cut) : await c.resumeFromHistory(r.entry!);
    if (!mounted) return;
    setState(() {
      _resuming.remove(id);
      if (err == null) {
        _entries = [
          for (final x in _entries)
            if (x.sessionId != id) x,
        ];
      } else {
        _failed[id] = err;
      }
    });
  }

  /// [지우기]: 끊긴 세션 목록에서만 뺀다(git·폴더·대화 기록은 그대로).
  Future<void> _forget(Resumable r) async {
    setState(() => _failed.remove(r.sessionId));
    final err = await c.forgetResumable(r);
    if (!mounted || err == null) return;
    setState(() => _failed[r.sessionId] = err);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final scopes = _scopes;
    final rows = _rows;
    final shown = _shown(rows);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 범위: 글자 탭 + 밑줄(패널 위 탭과 같은 결). 이름이 길면 말줄임, 전체 이름은 툴팁.
        Padding(
          padding: const EdgeInsets.fromLTRB(S.s3, S.s2 + 2, S.s2, 0),
          child: Row(
            children: [
              for (final sc in scopes) _scopeTab(context, sc, rows),
              if (_loading) ...[const SizedBox(width: S.s1), RunSpinner(color: p.muted)],
            ],
          ),
        ),
        Container(height: 1, color: p.lineSoft, margin: const EdgeInsets.only(bottom: S.s2)),
        _searchField(context),
        if (_error case final err?)
          _line(context, err, p.bad)
        else if (!_loading && shown.isEmpty)
          _line(context, L.historyEmpty, p.muted),
        Expanded(
          child: ListView.builder(
            key: const ValueKey('history-list'),
            itemCount: shown.length,
            itemBuilder: (context, i) => _row(context, shown[i]),
          ),
        ),
      ],
    );
  }

  Widget _scopeTab(BuildContext context, HistoryScope sc, List<_Row> rows) {
    final p = context.pal;
    final on = sc == _scope;
    final label = _scopeLabel(sc);
    final icon = switch (sc) {
      HistoryScope.worktree => Icons.call_split,
      HistoryScope.project => Icons.folder_outlined,
      HistoryScope.all => Icons.apps,
    };
    final n = rows.where((e) => _inScope(e, sc)).length;
    // 남는 폭은 브랜치 칸이 쓴다. 프로젝트 이름은 120까지, 전체는 줄이지 않는다. 잘리면 전체 이름은 툴팁.
    final Widget Function(Widget) fit = switch (sc) {
      HistoryScope.worktree => (w) => Flexible(child: w),
      HistoryScope.project => (w) => ConstrainedBox(constraints: const BoxConstraints(maxWidth: 140), child: w),
      HistoryScope.all => (w) => w,
    };
    return fit(
      Padding(
        padding: const EdgeInsets.only(right: S.s3),
        child: Tooltip(
          message: label,
          waitDuration: const Duration(milliseconds: 500),
          child: InkWell(
            key: ValueKey('history-scope-${sc.name}'),
            onTap: () => _pickScope(sc),
            child: Container(
              padding: const EdgeInsets.only(bottom: 5),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: on ? p.accent : const Color(0x00000000), width: 2)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 13, color: on ? p.accent : p.faint),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: F.text(size: 12, weight: on ? 590 : 450, color: on ? p.fg : p.muted),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Text('$n', style: F.text(size: 11, color: on ? p.accent : p.faint)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _line(BuildContext context, String text, Color color) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: S.s3, vertical: S.s1),
    child: Text(text, style: F.text(size: 12, color: color)),
  );

  Widget _row(BuildContext context, _Row r) {
    final p = context.pal;
    final id = r.id;
    final e = r.entry;
    final cut = r.cut;
    final open = _open == id;
    final busy = _resuming.contains(id) || (cut != null && c.isResuming(id));
    final at = r.lastAt;
    final meta = [
      if (at != null) L.ago(DateTime.now().toUtc().difference(at)),
      ?r.branch,
    ].join(' · ');
    final failed = _failed[id];
    // 끊긴 세션은 늘 같은 위치로 이어서 열 수 있다(서버가 폴더를 다시 본다). 기록은 폴더가 있어야.
    final canResume = cut != null || e!.resumable;
    final command = resumeCommandFor(r.agent, id);
    return Container(
      key: ValueKey('history-$id'),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.lineSoft))),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            key: ValueKey('history-row-$id'),
            onTap: () => setState(() => _open = open ? null : id),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: S.s3, vertical: S.s2),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      AgentLogo(r.agent, key: ValueKey('history-agent-$id-${r.agent.wire}'), size: 12),
                      const SizedBox(width: S.s1 + 2),
                      Expanded(
                        child: Text(
                          r.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: F.text(size: 12.5, weight: 510, color: p.fg),
                        ),
                      ),
                    ],
                  ),
                  if (meta.isNotEmpty || cut != null) ...[
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        if (cut != null) ...[
                          Text(L.historyInterrupted, style: F.text(size: 11.5, weight: 590, color: p.hot)),
                          if (meta.isNotEmpty) Text(' · ', style: F.text(size: 11.5, color: p.muted)),
                        ],
                        Flexible(
                          child: Text(
                            meta,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: F.text(size: 11.5, color: p.muted),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (open)
            Padding(
              padding: const EdgeInsets.fromLTRB(S.s3, 0, S.s3, S.s2),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SelectableText(r.dir, style: F.code(size: 11, color: p.muted)),
                  if (e != null) ...[
                    const SizedBox(height: S.s1),
                    SelectableText(e.firstPrompt, style: F.text(size: 12, color: p.fg2)),
                  ],
                  const SizedBox(height: S.s2),
                  Wrap(
                    spacing: S.s1,
                    runSpacing: S.s1,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Tooltip(
                        message: canResume ? '' : L.historyFolderGone,
                        child: PwButton(
                          key: ValueKey('history-resume-$id'),
                          label: L.resumeAction,
                          icon: Icons.play_arrow,
                          onPressed: canResume && !busy ? () => _resume(r) : null,
                        ),
                      ),
                      if (cut != null)
                        Tooltip(
                          message: L.resumeForgetTip,
                          child: PwButton(
                            key: ValueKey('history-forget-$id'),
                            label: L.resumeForget,
                            kind: ButtonKind.secondary,
                            onPressed: busy ? null : () => _forget(cut),
                          ),
                        ),
                      PwButton(
                        key: ValueKey('history-copy-id-$id'),
                        label: L.historyCopyId,
                        kind: ButtonKind.secondary,
                        onPressed: () => Clipboard.setData(ClipboardData(text: id)),
                      ),
                      PwButton(
                        key: ValueKey('history-copy-command-$id'),
                        label: L.historyCopyCommand,
                        kind: ButtonKind.secondary,
                        onPressed: () => Clipboard.setData(ClipboardData(text: command)),
                      ),
                      if (busy) RunSpinner(color: p.muted),
                    ],
                  ),
                  if (failed != null) ...[
                    const SizedBox(height: S.s1),
                    Text(failed, style: F.text(size: 12, color: p.bad)),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _searchField(BuildContext context) {
    final p = context.pal;
    OutlineInputBorder border(Color c) =>
        OutlineInputBorder(borderRadius: BorderRadius.circular(R.sm), borderSide: BorderSide(color: c));
    return Padding(
      padding: const EdgeInsets.fromLTRB(S.s2, 0, S.s2, S.s1 + 2),
      child: TextField(
        key: const ValueKey('history-search'),
        controller: _search,
        onChanged: (v) => setState(() => _query = v),
        style: F.text(size: 12.5, color: p.fg),
        cursorColor: p.accent,
        autocorrect: false,
        enableSuggestions: false,
        decoration: InputDecoration(
          isDense: true,
          hintText: L.historySearchHint,
          hintStyle: F.text(size: 12.5, color: p.faint),
          filled: true,
          fillColor: p.bg,
          prefixIcon: Icon(Icons.search, size: 15, color: p.muted),
          prefixIconConstraints: const BoxConstraints(minWidth: 30, minHeight: 0),
          contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          enabledBorder: border(p.line),
          focusedBorder: border(p.accent),
        ),
      ),
    );
  }
}
