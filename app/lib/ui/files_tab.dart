// 크게 보기 오른쪽 패널의 [파일] 탭.
//
// 지금 세션 worktree의 폴더 트리. 파일을 누르면 파일 시트(읽기 전용)를 연다.
// 줄에 마우스를 올리면 [@ 세션에 넣기](Enter 없이 `@경로 `)와 [경로 복사].
// 커밋 안 된 변경이 있는 파일은 점, 그 파일을 둔 폴더는 흐린 점. [바뀐 것만]은 기준 브랜치 대비 바뀐 파일(M6.2)을
// 평평하게 보여 주고, 누르면 가운데에 diff 리뷰를 연다. diff를 못 읽으면(옛 서버) 커밋 안 한 파일로 돌아간다.
// 서버는 읽기 전용 `GET /api/projects/:id/files`만 쓴다. 파일 감시는 없다([새로고침]이나 root가 바뀔 때 다시 읽는다).

import 'dart:async';

import 'package:flutter/services.dart' show Clipboard, ClipboardData, LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../api/client.dart' show ApiException;
import '../api/diff_types.dart';
import '../api/file_types.dart';
import '../api/launch_types.dart' show lastSegment, pathKey;
import '../api/types.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../state/file_tree.dart';
import '../state/memory_editor.dart' show describeApiError;
import '../theme/tokens.dart';
import 'common.dart';
import 'file_sheet.dart';
import 'new_session_dialog.dart' show pwMenuItemStyle, pwMenuStyle;

/// 줄 높이. 많은 줄은 보이는 것만 그린다.
const _rowHeight = 24.0;

class FilesTab extends StatefulWidget {
  const FilesTab({
    super.key,
    required this.controller,
    required this.projectId,
    required this.session,
    required this.reload,
  });
  final BoardController controller;
  final String projectId;

  /// 활성 칸 세션. root는 이 세션의 `workspace`다.
  final Session session;

  /// 패널 [새로고침]을 누를 때마다 바뀐다.
  final int reload;

  @override
  State<FilesTab> createState() => _FilesTabState();
}

class _FilesTabState extends State<FilesTab> {
  FileListing? _listing;
  FileTree? _tree;
  String? _error;
  bool _notWorktree = false;
  bool _loading = false;
  int _gen = 0;

  /// 마지막으로 읽은 요청 root(세션 workspace)의 비교 키. 같으면 다시 읽지 않는다.
  String? _readFor;

  /// 파일 이름 검색어. 비어 있으면 트리를 보여 준다.
  final _search = TextEditingController();
  String _query = '';

  /// 검색 색인. 처음 검색할 때 만들고 목록을 다시 받으면 버린다(검색을 안 쓰면 메모리를 쓰지 않는다).
  FileIndex? _index;

  /// 마지막 검색 결과와 그 검색어. 세션 상태가 바뀌어 다시 그릴 때 검색을 다시 하지 않는다.
  String? _hitsFor;
  List<String> _hits = const [];

  /// 지금 보이는 트리 줄. 목록을 받거나 폴더를 펴고 접을 때만 다시 만든다.
  List<FileRow>? _rows;

  /// 바뀐 파일과 그 파일을 둔 폴더. 목록을 받을 때 만든다. 옛 서버(`changed` 없음)면 빈 집합.
  Set<String> _changed = const {};
  Set<String> _changedDirs = const {};

  /// 바뀐 파일을 받은 목록 순서대로. [바뀐 것만]이 그대로 보여 준다.
  List<String> _changedList = const [];

  /// [바뀐 것만]. 바뀐 파일이 없으면 꺼진 것으로 본다.
  bool _changedOnly = false;

  bool get _showChangedOnly => _changedOnly && (_changedCount > 0 || _basePicked);

  /// 기준 대비 바뀐 파일(M6.2). 못 읽으면(옛 서버·git 아님) null이고 [바뀐 것만]은 커밋 안 한 파일로 돌아간다.
  DiffList? _diff;
  int _diffGen = 0;

  int get _changedCount => _diff?.files.length ?? _changed.length;

  /// 사용자가 비교 기준을 골랐다. 0개여도 [바뀐 것만]과 기준 메뉴를 남긴다(자동으로 돌아갈 길).
  bool get _basePicked {
    final d = _diff;
    return d != null && c.review.baseOverride(d.root.isEmpty ? (_listing?.root ?? widget.session.workspace) : d.root) != null;
  }


  List<String> _searchHits(FileListing listing) {
    if (_hitsFor != _query) {
      _hits = (_index ??= FileIndex(listing.files)).search(_query);
      _hitsFor = _query;
    }
    return _hits;
  }

  /// 목록이 바뀌면 그 목록에서 만든 것(색인, 검색 결과, 보이는 줄)을 버린다.
  void _dropDerived() {
    _index = null;
    _hitsFor = null;
    _hits = const [];
    _rows = null;
  }

  BoardController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _setQuery(String q) => setState(() => _query = q);

  void _clearQuery() {
    _search.clear();
    _setQuery('');
  }

  @override
  void didUpdateWidget(FilesTab old) {
    super.didUpdateWidget(old);
    if (old.reload != widget.reload ||
        old.projectId != widget.projectId ||
        pathKey(widget.session.workspace) != _readFor) {
      _load();
    } else if (old.session.status == Status.working && widget.session.status != Status.working) {
      // 세션이 일을 마쳤다: 바뀐 파일이 늘었을 수 있다(M6.2). 파일 감시는 하지 않는다.
      unawaited(_loadDiff());
    }
  }


  Future<void> _load() async {
    final requested = widget.session.workspace;
    final key = pathKey(requested);
    if (_readFor != key) {
      _listing = null;
      _tree = null;
      _diff = null;
      _dropDerived();
      // 다른 worktree로 바뀌면 검색어도 지운다.
      _search.clear();
      _query = '';
    }
    _readFor = key;
    final gen = ++_gen;
    setState(() => _loading = true);
    try {
      final l = await c.fetchFiles(widget.projectId, requested);
      if (!mounted || gen != _gen) return;
      setState(() {
        _listing = l;
        _tree = FileTree.build(l.files);
        _changed = {...?l.changed};
        _changedDirs = changedDirs(_changed);
        _changedList = [for (final f in l.files) if (_changed.contains(f)) f];
        _dropDerived();
        _error = null;
        _notWorktree = false;
        _loading = false;
      });
      unawaited(_loadDiff());
    } on Object catch (e) {
      if (!mounted || gen != _gen) return;
      setState(() {
        _notWorktree = e is ApiException && e.statusCode == 400;
        _error = L.filesLoadFailed(describeApiError(e));
        _loading = false;
      });
    }
  }

  /// 기준 대비 바뀐 파일을 다시 읽는다. 고른 기준([ReviewState.baseOverride])이 있으면 그것과.
  Future<void> _loadDiff() async {
    final root = _listing?.root;
    if (root == null) return;
    final gen = ++_diffGen;
    try {
      final d = await c.fetchDiff(widget.projectId, root, base: c.review.baseOverride(root));
      if (!mounted || gen != _diffGen) return;
      setState(() => _diff = d);
    } on Object {
      if (!mounted || gen != _diffGen) return;
      setState(() => _diff = null);
    }
  }

  void _pickBase(String root, String? base) {
    c.review.setBase(root, base);
    unawaited(_loadDiff());
  }

  void _toggle(String root, String dir) {
    final open = c.expandedDirs(root);
    setState(() {
      open.contains(dir) ? open.remove(dir) : open.add(dir);
      _rows = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final listing = _listing;
    final tree = _tree;
    final s = widget.session;
    final head = Padding(
      padding: const EdgeInsets.fromLTRB(S.s3, S.s2, S.s2, S.s1),
      child: Row(
        children: [
          Icon(Icons.call_split, size: 13, color: p.muted),
          const SizedBox(width: S.s1 + 2),
          Expanded(
            child: Tooltip(
              message: listing?.root ?? s.workspace,
              waitDuration: const Duration(milliseconds: 600),
              child: Text(
                L.filesCurrent(s.branch ?? lastSegment(listing?.root ?? s.workspace)),
                key: const ValueKey('files-current'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: F.text(size: 12, color: p.muted),
              ),
            ),
          ),
          if (_loading) RunSpinner(color: p.muted),
          if ((_changedCount > 0 || _basePicked) && !_notWorktree) ...[
            const SizedBox(width: S.s1),
            _ChangedOnlyToggle(
              on: _changedOnly,
              count: _changedCount,
              onTap: () => setState(() => _changedOnly = !_changedOnly),
            ),
          ],
        ],
      ),
    );
    Widget body;
    if (_notWorktree) {
      body = _line(context, L.filesNotWorktree, p.muted);
    } else if (_error case final e? when listing == null) {
      body = _line(context, e, p.bad);
    } else if (listing == null || tree == null) {
      body = const SizedBox.shrink();
    } else if (listing.files.isEmpty) {
      body = _line(context, L.filesEmpty, p.muted);
    } else if (_showChangedOnly && _diff != null) {
      body = _diffBody(context, _diff!);
    } else if (_query.trim().isNotEmpty || _showChangedOnly) {
      final root = listing.root;
      // [바뀐 것만]이면 바뀐 파일 중에서(받은 목록 순서 그대로) 찾는다.
      final hits = switch ((_query.trim().isEmpty, _showChangedOnly)) {
        (true, _) => _changedList,
        (false, true) => _searchHits(listing).where(_changed.contains).toList(),
        (false, false) => _searchHits(listing),
      };
      body = hits.isEmpty
          ? _line(context, L.filesNoMatch, p.muted)
          : ListView.builder(
              key: const ValueKey('files-search-results'),
              padding: const EdgeInsets.only(bottom: S.s2),
              itemExtent: _rowHeight,
              itemCount: hits.length,
              itemBuilder: (context, i) {
                final path = hits[i];
                final cut = path.lastIndexOf('/');
                return _FileRowTile(
                  key: ValueKey('file-$path'),
                  name: path.substring(cut + 1),
                  path: path,
                  isDir: false,
                  depth: 0,
                  expanded: false,
                  detail: cut < 0 ? null : path.substring(0, cut),
                  changed: _changed.contains(path),
                  mention: mentionState(s, root, path),
                  onTap: () => unawaited(
                    showFileSheet(context, controller: c, projectId: widget.projectId, root: root, path: path),
                  ),
                  onMention: () => c.insertMention(s, path),
                );
              },
            );
    } else {
      final root = listing.root;
      final rows = _rows ??= tree.visible(c.expandedDirs(root));
      body = ListView.builder(
        key: const ValueKey('files-list'),
        padding: const EdgeInsets.only(bottom: S.s2),
        itemExtent: _rowHeight,
        itemCount: rows.length + (listing.truncated ? 1 : 0),
        itemBuilder: (context, i) {
          if (i == rows.length) {
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: S.s3),
              child: Text(
                L.filesTruncated,
                key: const ValueKey('files-truncated'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: F.text(size: 11.5, color: p.muted),
              ),
            );
          }
          final r = rows[i];
          return _FileRowTile(
            key: ValueKey('file-${r.node.path}'),
            name: r.node.name,
            path: r.node.path,
            isDir: r.node.isDir,
            depth: r.depth,
            expanded: r.node.isDir && c.expandedDirs(root).contains(r.node.path),
            changed: (r.node.isDir ? _changedDirs : _changed).contains(r.node.path),
            mention: mentionState(s, root, r.node.path),
            onTap: r.node.isDir
                ? () => _toggle(root, r.node.path)
                : () => unawaited(
                    showFileSheet(context, controller: c, projectId: widget.projectId, root: root, path: r.node.path),
                  ),
            onMention: () => c.insertMention(s, r.node.path),
          );
        },
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        head,
        if (listing != null && listing.files.isNotEmpty && !_notWorktree) _searchField(context),
        // 목록이 있는데 다시 읽기가 실패하면 목록은 두고 오류 한 줄만 더한다.
        if (_error case final e? when listing != null && !_notWorktree) _line(context, e, p.bad),
        Expanded(child: body),
      ],
    );
  }

  /// [바뀐 것만] (M6.2): 기준 대비 바뀐 파일. 위에 비교 기준(누르면 후보 메뉴), 줄마다 +N −M과 댓글 수.
  Widget _diffBody(BuildContext context, DiffList d) {
    final p = context.pal;
    final q = _query.trim().toLowerCase();
    final files = q.isEmpty ? d.files : d.files.where((f) => f.path.toLowerCase().contains(q)).toList();
    final root = d.root.isEmpty ? (_listing?.root ?? widget.session.workspace) : d.root;
    final picked = c.review.baseOverride(root);
    final base = MenuAnchor(
      style: pwMenuStyle(context, minWidth: 190),
      menuChildren: [
        MenuItemButton(
          key: const ValueKey('diff-base-auto'),
          style: pwMenuItemStyle(context),
          leadingIcon: Icon(picked == null ? Icons.check : null, size: 14),
          onPressed: () => _pickBase(root, null),
          child: Text(L.diffAuto),
        ),
        for (final b in d.candidates)
          MenuItemButton(
            style: pwMenuItemStyle(context),
            leadingIcon: Icon(picked == b ? Icons.check : null, size: 14),
            onPressed: () => _pickBase(root, b),
            child: Text(b),
          ),
        MenuItemButton(
          style: pwMenuItemStyle(context),
          leadingIcon: Icon(picked == 'HEAD' ? Icons.check : null, size: 14),
          onPressed: () => _pickBase(root, 'HEAD'),
          child: Text(L.diffUncommitted),
        ),
      ],
      builder: (context, menu, _) => Tooltip(
        message: L.diffCompareWith,
        waitDuration: const Duration(milliseconds: 500),
        child: HoverSurface(
          key: const ValueKey('diff-base'),
          onTap: () => menu.isOpen ? menu.close() : menu.open(),
          radius: R.sm,
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          child: Text(
            d.base == null ? L.diffUncommitted : L.diffVsBase(d.base!),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: F.text(size: 11.5, color: p.fg2),
          ),
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(S.s2, 0, S.s2, S.s1),
          child: Row(children: [Flexible(child: base)]),
        ),
        Expanded(
          child: files.isEmpty
              ? _line(context, L.filesNoMatch, p.muted)
              : ListView.builder(
                  key: const ValueKey('diff-files'),
                  padding: const EdgeInsets.only(bottom: S.s2),
                  itemExtent: _rowHeight,
                  itemCount: files.length + (d.truncated ? 1 : 0),
                  itemBuilder: (context, i) {
                    if (i == files.length) return _line(context, L.filesTruncated, p.muted);
                    final f = files[i];
                    return _DiffRowTile(
                      key: ValueKey('diff-file-${f.path}'),
                      entry: f,
                      comments: c.review.count(root, path: f.path),
                      onTap: () => c.openReview(widget.session, root, f.path, oldPath: f.oldPath),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _line(BuildContext context, String text, Color color) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: S.s3, vertical: S.s1),
    child: Text(text, style: F.text(size: 12, color: color)),
  );

  /// 파일 이름 검색칸. 이미 받은 목록을 앱에서 거른다(서버를 부르지 않는다). Esc로 지운다.
  Widget _searchField(BuildContext context) {
    final p = context.pal;
    OutlineInputBorder border(Color c) =>
        OutlineInputBorder(borderRadius: BorderRadius.circular(R.sm), borderSide: BorderSide(color: c));
    return Padding(
      padding: const EdgeInsets.fromLTRB(S.s2, 0, S.s2, S.s1 + 2),
      child: CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): _clearQuery},
        child: TextField(
          key: const ValueKey('files-search'),
          controller: _search,
          onChanged: _setQuery,
          style: F.text(size: 12.5, color: p.fg),
          cursorColor: p.accent,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(
            isDense: true,
            hintText: L.filesSearchHint,
            hintStyle: F.text(size: 12.5, color: p.faint),
            filled: true,
            fillColor: p.bg,
            prefixIcon: Icon(Icons.search, size: 15, color: p.muted),
            prefixIconConstraints: const BoxConstraints(minWidth: 30, minHeight: 0),
            suffixIcon: _query.isEmpty
                ? null
                : PwIconButton(
                    key: const ValueKey('files-search-clear'),
                    icon: Icons.close,
                    tooltip: L.filesSearchClear,
                    onPressed: _clearQuery,
                  ),
            suffixIconConstraints: const BoxConstraints(minWidth: 0, minHeight: 0),
            contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
            enabledBorder: border(p.line),
            focusedBorder: border(p.accent),
          ),
        ),
      ),
    );
  }
}

/// [@ 세션에 넣기] 버튼. 상태가 [MentionState.hidden]이면 그리지 않는다.
class MentionButton extends StatelessWidget {
  const MentionButton({super.key, required this.state, required this.onPressed});
  final MentionState state;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final (tip, enabled) = switch (state) {
      MentionState.ready => (L.fileMention, true),
      MentionState.waiting => (L.fileMentionWaiting, false),
      MentionState.starting => (L.fileMentionStarting, false),
      MentionState.space => (L.fileMentionSpace, false),
      MentionState.hidden => ('', false),
    };
    if (state == MentionState.hidden) return const SizedBox.shrink();
    return PwIconButton(icon: Icons.alternate_email, tooltip: tip, onPressed: enabled ? onPressed : null);
  }
}

/// [경로 복사]. 누르면 잠깐 체크 표시.
class CopyPathButton extends StatefulWidget {
  const CopyPathButton({super.key, required this.path});
  final String path;

  @override
  State<CopyPathButton> createState() => _CopyPathButtonState();
}

class _CopyPathButtonState extends State<CopyPathButton> {
  bool _copied = false;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.path));
    if (!mounted) return;
    setState(() => _copied = true);
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) => PwIconButton(
    icon: _copied ? Icons.check : Icons.copy_rounded,
    tooltip: _copied ? L.copied : L.fileCopyPath,
    onPressed: _copy,
  );
}

class _FileRowTile extends StatefulWidget {
  const _FileRowTile({
    super.key,
    required this.name,
    required this.path,
    required this.isDir,
    required this.depth,
    required this.expanded,
    required this.mention,
    required this.onTap,
    required this.onMention,
    this.detail,
    this.changed = false,
  });
  final String name;

  /// root 기준 상대 경로(`/`).
  final String path;
  final bool isDir;
  final int depth;
  final bool expanded;

  /// 이름 뒤에 흐리게 붙는 글자 (검색 결과의 폴더 경로).
  final String? detail;

  /// 커밋 안 된 변경이 있다(폴더면 안에 있다).
  final bool changed;
  final MentionState mention;
  final VoidCallback onTap;
  final VoidCallback onMention;

  @override
  State<_FileRowTile> createState() => _FileRowTileState();
}

class _FileRowTileState extends State<_FileRowTile> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final w = widget;
    final detail = w.detail;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: HoverSurface(
        onTap: widget.onTap,
        color: const Color(0x00000000),
        noBorder: true,
        radius: 0,
        padding: EdgeInsets.only(left: S.s2 + w.depth * 12.0, right: S.s1),
        child: Row(
          children: [
            SizedBox(
              width: 14,
              child: w.isDir ? Icon(w.expanded ? Icons.expand_more : Icons.chevron_right, size: 14, color: p.muted) : null,
            ),
            const SizedBox(width: 2),
            Icon(
              w.isDir ? (w.expanded ? Icons.folder_open_outlined : Icons.folder_outlined) : Icons.description_outlined,
              size: 14,
              color: w.isDir ? p.accent : p.muted,
            ),
            const SizedBox(width: S.s1 + 2),
            Expanded(
              child: Text.rich(
                TextSpan(
                  text: w.name,
                  children: [
                    if (detail != null) TextSpan(text: '  $detail', style: F.text(size: 11.5, color: p.faint)),
                  ],
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: F.text(size: 12.5, color: p.fg2),
              ),
            ),
            if (w.changed) _ChangedDot(dir: w.isDir),
            if (_hover) ...[
              MentionButton(state: w.mention, onPressed: w.onMention),
              CopyPathButton(path: w.path),
            ],
          ],
        ),
      ),
    );
  }
}

/// 기준 대비 바뀐 파일 한 줄: 이름, 폴더, +N −M, 댓글 수.
class _DiffRowTile extends StatelessWidget {
  const _DiffRowTile({super.key, required this.entry, required this.comments, required this.onTap});
  final DiffEntry entry;
  final int comments;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final path = entry.path;
    final cut = path.lastIndexOf('/');
    final num = F.code(size: 10.5, color: p.muted);
    return HoverSurface(
      onTap: onTap,
      padding: const EdgeInsets.symmetric(horizontal: S.s3),
      child: Row(
        children: [
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: path.substring(cut + 1),
                    style: F.text(size: 12.5, color: p.fg2),
                  ),
                  if (cut > 0)
                    TextSpan(
                      text: '  ${path.substring(0, cut)}',
                      style: F.text(size: 11, color: p.faint),
                    ),
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (comments > 0) ...[
            Icon(Icons.chat_bubble_outline, size: 11, color: p.accent),
            const SizedBox(width: 2),
            Text('$comments', style: F.text(size: 10.5, color: p.accent)),
            const SizedBox(width: S.s1 + 2),
          ],
          if (entry.binary)
            Text('bin', style: num)
          else ...[
            if (entry.added > 0) Text('+${entry.added}', style: num.copyWith(color: p.ready)),
            if (entry.added > 0 && entry.removed > 0) const SizedBox(width: 4),
            if (entry.removed > 0) Text('−${entry.removed}', style: num.copyWith(color: p.bad)),
          ],
        ],
      ),
    );
  }
}

/// 바뀐 파일 점. 폴더는 흐리게(안에 바뀐 파일이 있다).
class _ChangedDot extends StatelessWidget {
  const _ChangedDot({required this.dir});
  final bool dir;

  @override
  Widget build(BuildContext context) {
    final hot = context.pal.hot;
    final dot = Container(
      key: const ValueKey('file-changed'),
      width: dir ? 5 : 6,
      height: dir ? 5 : 6,
      margin: const EdgeInsets.symmetric(horizontal: S.s1 + 2),
      decoration: BoxDecoration(color: dir ? hot.withValues(alpha: 0.45) : hot, shape: BoxShape.circle),
    );
    return dir ? dot : Semantics(label: L.fileChanged, child: dot);
  }
}

/// [바뀐 것만 N] 켜고 끄기.
class _ChangedOnlyToggle extends StatelessWidget {
  const _ChangedOnlyToggle({required this.on, required this.count, required this.onTap});
  final bool on;
  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final fg = on ? p.fg : p.muted;
    return Semantics(
      button: true,
      toggled: on,
      label: L.filesChangedOnly,
      excludeSemantics: true,
      child: HoverSurface(
        key: const ValueKey('files-changed-only'),
        onTap: onTap,
        color: on ? p.surface : const Color(0x00000000),
        borderColor: on ? p.lineStrong : p.line,
        radius: R.sm,
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(color: p.hot, shape: BoxShape.circle),
            ),
            const SizedBox(width: 5),
            Text(L.filesChangedOnly, maxLines: 1, softWrap: false, style: F.text(size: 11.5, weight: 550, color: fg)),
            const SizedBox(width: 5),
            Text(
              '$count',
              style: F.text(size: 11.5, weight: 500, color: p.faint).copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
