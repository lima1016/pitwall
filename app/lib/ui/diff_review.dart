// 가운데 diff 리뷰 (DESIGN.md M6.2). 세션 칸의 터미널 위에 덮는다(터미널은 그대로 붙어 있어 크기가 안 바뀐다).
//
// 왼쪽은 기준 대비 바뀐 파일, 가운데는 고른 파일의 diff. 줄 번호 옆 [+]로 댓글(Shift+클릭이면 범위),
// 아래 줄에서 모은 댓글을 [세션에 보내기]: 묶음 붙여넣기 + Enter. 댓글은 앱 메모리에만 있다.

import 'dart:async';

import 'package:flutter/services.dart' show HardwareKeyboard, LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../api/diff_types.dart';
import '../api/launch_types.dart' show pathKey;
import '../api/types.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../state/memory_editor.dart' show describeApiError;
import '../state/review.dart';
import '../theme/tokens.dart';
import 'common.dart';
import 'new_session_dialog.dart' show pwMenuItemStyle, pwMenuStyle;

class DiffReview extends StatefulWidget {
  const DiffReview({
    super.key,
    required this.controller,
    required this.session,
    required this.projectId,
    required this.target,
  });
  final BoardController controller;

  /// 리뷰를 연 칸의 세션.
  final Session session;
  final String projectId;
  final ReviewTarget target;

  @override
  State<DiffReview> createState() => _DiffReviewState();
}

/// 쓰는 중인 댓글: 새 댓글이면 [editing]이 null.
class _Draft {
  _Draft(this.side, this.start, this.end, this.quoted, [this.editing]);
  final Side side;
  int start;
  int end;

  /// [start] 줄 글자. 범위를 위로 넓히면 함께 바뀐다(다시 읽을 때 이 줄과 비교한다).
  String quoted;
  final ReviewComment? editing;
}

sealed class _Item {}

class _HunkItem extends _Item {
  _HunkItem(this.hunk);
  final Hunk hunk;
}

class _LineItem extends _Item {
  _LineItem(this.line);
  final DiffLine line;
}

class _CommentItem extends _Item {
  _CommentItem(this.comment);
  final ReviewComment comment;
}

class _EditorItem extends _Item {}

class _DiffReviewState extends State<DiffReview> {
  DiffList? _list;
  FileDiff? _diff;
  String? _error;
  int _gen = 0;
  _Draft? _draft;
  final _text = TextEditingController();
  final _textFocus = FocusNode();
  final _focus = FocusNode(debugLabel: 'diff-review');
  (String, String)? _sendTo;
  bool _sending = false;
  bool _sendFailed = false;

  BoardController get c => widget.controller;
  String get _root => widget.target.root;
  String get _path => widget.target.path;

  @override
  void initState() {
    super.initState();
    c.review.addListener(_changed);
    // 아래 터미널이 포커스를 갖고 있으면 autofocus는 가져오지 못한다. 직접 가져온다.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_textFocus.hasFocus) _focus.requestFocus();
    });
    unawaited(_loadList());
    unawaited(_loadFile());
  }

  @override
  void didUpdateWidget(DiffReview old) {
    super.didUpdateWidget(old);
    if (!identical(old.target, widget.target)) {
      _draft = null;
      if (old.target.root != widget.target.root) {
        _sendTo = null;
        _sendFailed = false;
      }
      if (old.target.root != widget.target.root || _list == null) unawaited(_loadList());
      unawaited(_loadFile());
    } else if (old.session.status == Status.working && widget.session.status != Status.working) {
      // 세션이 일을 마쳤다: 파일이 바뀌었을 수 있다. 쓰던 댓글은 둔다.
      unawaited(_loadList());
      unawaited(_loadFile(keepView: true));
    }
  }

  @override
  void dispose() {
    c.review.removeListener(_changed);
    _text.dispose();
    _textFocus.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _loadList() async {
    try {
      final l = await c.fetchDiff(widget.projectId, _root, base: c.review.baseOverride(_root));
      if (mounted) setState(() => _list = l);
    } on Object {
      // 목록은 없어도 지금 파일은 볼 수 있다.
    }
  }

  /// [keepView]면 읽는 동안 지금 diff를 그대로 둔다(스크롤·쓰던 댓글이 사라지지 않게).
  Future<void> _loadFile({bool keepView = false}) async {
    final gen = ++_gen;
    final path = _path;
    if (!keepView) {
      setState(() {
        _diff = null;
        _error = null;
      });
    }
    try {
      final d = await c.fetchFileDiff(widget.projectId, _root, path, base: _base(), oldPath: widget.target.oldPath);
      if (!mounted || gen != _gen) return;
      c.review.reanchor(_root, path, d);
      setState(() => _diff = d);
    } on Object catch (e) {
      if (!mounted || gen != _gen) return;
      setState(() => _error = describeApiError(e));
    }
  }

  /// 파일 diff에 넘길 기준. 목록이 고른 기준을 그대로 넘겨 서버가 다시 고르지 않게 한다(git 호출을 줄인다).
  String? _base() {
    final picked = c.review.baseOverride(_root);
    if (picked != null) return picked;
    final l = _list;
    return l == null ? null : (l.base ?? 'HEAD');
  }

  void _openFile(DiffEntry f) {
    final path = f.path;
    widget.target.oldPath = f.oldPath;
    if (path == _path) {
      unawaited(_loadFile());
      return;
    }
    widget.target.path = path;
    _draft = null;
    unawaited(_loadFile());
  }

  void _startDraft(DiffLine line) {
    final side = line.kind == LineKind.del ? Side.removed : Side.added;
    final no = (side == Side.removed ? line.oldNo : line.newNo) ?? 0;
    final d = _draft;
    if (d != null && d.editing == null && d.side == side && HardwareKeyboard.instance.isShiftPressed) {
      setState(() {
        if (no < d.start) {
          d
            ..start = no
            ..quoted = line.text;
        }
        if (no > d.end) d.end = no;
      });
      return;
    }
    _text.clear();
    setState(() => _draft = _Draft(side, no, no, line.text));
    _textFocus.requestFocus();
  }

  void _editComment(ReviewComment r) {
    if (_sending) return;
    _text.text = r.text;
    setState(() => _draft = _Draft(r.side, r.start, r.end, r.quoted, r));
    _textFocus.requestFocus();
  }

  void _cancelDraft() {
    setState(() => _draft = null);
    _focus.requestFocus();
  }

  void _saveDraft() {
    final d = _draft;
    final text = _text.text.trim();
    if (d == null || text.isEmpty) return;
    if (d.editing case final r?) {
      c.review.edit(_root, r, text);
    } else {
      c.review.add(
        _root,
        ReviewComment(path: _path, start: d.start, end: d.end, side: d.side, text: text, quoted: d.quoted),
      );
    }
    setState(() => _draft = null);
    _focus.requestFocus();
  }

  /// 이 worktree에서 도는 owned 세션(보낼 수 있는 후보). 리뷰를 연 칸의 세션이 맨 앞.
  List<Session> _targets() {
    final key = pathKey(_root);
    final out = [
      for (final s in c.board.sessions)
        if (s.isOwned && !s.status.isFinished && !s.conversationEnded && pathKey(s.workspace) == key) s,
    ];
    out.sort((a, b) => (a.key == widget.session.key ? 0 : 1).compareTo(b.key == widget.session.key ? 0 : 1));
    return out;
  }

  String _message(List<ReviewComment> comments) =>
      reviewMessage(comments, header: L.reviewHeader, deletedMark: L.reviewDeletedMark);

  Future<void> _send(Session target) async {
    final root = _root;
    final comments = c.review.comments(_root);
    final message = _message(comments);
    final current = c.board.byKey(target.key);
    if (_sending ||
        _draft != null ||
        current == null ||
        current.id != target.id ||
        current.conversationEnded ||
        _sendTo != (current.key, current.id) ||
        reviewSendState(current, root, hub: c.pty, count: comments.length, message: message) != ReviewSend.ready) {
      setState(() {});
      return;
    }
    setState(() {
      _sending = true;
      _sendFailed = false;
    });
    final ok = await c.sendReview(current, root, message);
    if (!mounted) return;
    setState(() {
      _sending = false;
      _sendFailed = !ok && _root == root;
    });
    if (ok && _root == root && c.review.count(root) == 0 && _draft == null) c.closeReview(widget.session.key);
  }

  List<_Item> _items(FileDiff d, List<ReviewComment> comments) {
    final draft = _draft;
    final items = <_Item>[];
    for (final h in d.hunks) {
      items.add(_HunkItem(h));
      for (final l in h.lines) {
        items.add(_LineItem(l));
        final side = l.kind == LineKind.del ? Side.removed : Side.added;
        final no = side == Side.removed ? l.oldNo : l.newNo;
        if (no == null) continue;
        for (final r in comments) {
          if (r.path != _path || r.side != side || r.end != no) continue;
          if (draft?.editing == r) {
            items.add(_EditorItem());
          } else {
            items.add(_CommentItem(r));
          }
        }
        if (draft != null && draft.editing == null && draft.side == side && draft.end == no) {
          items.add(_EditorItem());
        }
      }
    }
    return items;
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final comments = c.review.comments(_root);
    final message = _message(comments);
    final targets = _targets();
    // 처음 보여 준 수신자도 고정한다. 같은 탭에서 다른 대화가 열려도 다시 선택해야 한다.
    if (_sendTo == null && targets.isNotEmpty) _sendTo = (targets.first.key, targets.first.id);
    final target = targets.where((s) => (s.key, s.id) == _sendTo).firstOrNull;
    final sendState = reviewSendState(target, _root, hub: c.pty, count: comments.length, message: message);
    final files = {for (final r in comments) r.path}.length;
    final base = _list == null ? null : (_list!.base == null ? L.diffUncommitted : L.diffVsBase(_list!.base!));

    final head = Container(
      padding: const EdgeInsets.fromLTRB(S.s3, S.s1 + 2, S.s2, S.s1 + 2),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: p.line)),
      ),
      child: Row(
        children: [
          // 경로·기준이 남는 폭을 다 쓰고, [터미널로]는 오른쪽 끝에 붙는다.
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    _path,
                    key: const ValueKey('review-path'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: F.code(size: 12, color: p.fg),
                  ),
                ),
                if (base != null) ...[
                  const SizedBox(width: S.s3),
                  Flexible(
                    child: Text(
                      base,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: F.text(size: 11.5, color: p.muted),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: S.s2),
          PwButton(
            key: const ValueKey('review-close'),
            label: L.reviewClose,
            icon: Icons.close,
            kind: ButtonKind.secondary,
            onPressed: () => c.closeReview(widget.session.key),
          ),
        ],
      ),
    );

    Widget body;
    if (_error case final e?) {
      body = _note(context, L.filesLoadFailed(e), p.bad);
    } else if (_diff case final d?) {
      if (d.binary) {
        body = _note(context, L.reviewBinary, p.muted);
      } else if (d.tooLarge) {
        body = _note(context, L.reviewTooLarge, p.muted);
      } else {
        final items = _items(d, comments);
        body = ListView.builder(
          key: const ValueKey('review-lines'),
          padding: const EdgeInsets.only(bottom: S.s3),
          itemCount: items.length,
          itemBuilder: (context, i) => switch (items[i]) {
            _HunkItem(:final hunk) => _HunkHeader(hunk: hunk),
            _LineItem(:final line) => _LineRow(line: line, onAdd: () => _startDraft(line)),
            _CommentItem(:final comment) => _CommentCard(
              comment: comment,
              onEdit: () => _editComment(comment),
              onDelete: () => c.review.remove(_root, comment),
            ),
            _EditorItem() => _Editor(
              draft: _draft!,
              text: _text,
              focus: _textFocus,
              onSave: _saveDraft,
              onCancel: _cancelDraft,
            ),
          },
        );
      }
    } else {
      body = const Center(child: RunSpinner());
    }

    final reason = _draft != null
        ? L.reviewFinishEdit
        : _sendFailed
        ? L.reviewSendFailed
        : switch (sendState) {
            ReviewSend.typing => L.reviewTyping,
            ReviewSend.waiting => L.reviewWaiting,
            ReviewSend.starting => L.reviewStarting,
            ReviewSend.noSession => targets.isEmpty ? L.reviewNoSession : L.reviewChooseTarget,
            ReviewSend.tooLong => L.reviewTooLong(reviewBytes(message)),
            ReviewSend.ready || ReviewSend.empty => null,
          };
    final count = Text(
      L.reviewCount(comments.length, files),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: F.text(size: 12, color: p.fg2),
    );
    Widget? hint({int lines = 2}) => reason == null
        ? null
        : Tooltip(
            message: reason,
            child: Text(
              reason,
              key: const ValueKey('review-reason'),
              maxLines: lines,
              overflow: TextOverflow.ellipsis,
              style: F.text(size: 12, color: p.hot),
            ),
          );
    final busy = _sending || _draft != null;
    final clear = busy || comments.isEmpty ? null : () => c.review.clear(_root);
    final send = !busy && sendState == ReviewSend.ready && target != null ? () => unawaited(_send(target)) : null;
    final picker = targets.length > 1 || (target == null && targets.isNotEmpty)
        ? MenuAnchor(
            style: pwMenuStyle(context, minWidth: 180),
            menuChildren: [
              for (final s in targets)
                MenuItemButton(
                  style: pwMenuItemStyle(context),
                  onPressed: _sending
                      ? null
                      : () => setState(() {
                          _sendTo = (s.key, s.id);
                          _sendFailed = false;
                        }),
                  child: Text(s.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
            ],
            builder: (context, menu, _) => HoverSurface(
              key: const ValueKey('review-send-to'),
              onTap: _sending ? null : () => menu.isOpen ? menu.close() : menu.open(),
              radius: R.sm,
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      '${L.reviewSendTo} ${target?.name ?? ''}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: F.text(size: 12, color: p.fg2),
                    ),
                  ),
                  Icon(Icons.arrow_drop_down, size: 16, color: p.muted),
                ],
              ),
            ),
          )
        : null;
    final actions = <Widget>[
      ?picker,
      PwButton(
        key: const ValueKey('review-clear'),
        label: L.reviewClearAll,
        kind: ButtonKind.secondary,
        onPressed: clear,
      ),
      PwButton(key: const ValueKey('review-send'), label: L.reviewSend, icon: Icons.send, onPressed: send),
    ];
    final tray = Container(
      padding: const EdgeInsets.symmetric(horizontal: S.s3, vertical: S.s2),
      decoration: BoxDecoration(
        color: p.panel,
        border: Border(top: BorderSide(color: p.line)),
      ),
      child: LayoutBuilder(
        builder: (context, box) {
          // 낮은 분할 칸에서도 대상 선택과 두 버튼은 한 줄에 둔다.
          if (box.maxWidth < 660 && box.maxHeight < 170) {
            return SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (reason != null || picker != null) hint(lines: 1) ?? count,
                  Row(
                    spacing: S.s2,
                    children: [
                      Expanded(child: picker ?? count),
                      PwIconButton(
                        key: const ValueKey('review-clear'),
                        icon: Icons.delete_outline,
                        tooltip: L.reviewClearAll,
                        onPressed: clear,
                      ),
                      PwIconButton(
                        key: const ValueKey('review-send'),
                        icon: Icons.send,
                        tooltip: L.reviewSend,
                        onPressed: send,
                      ),
                    ],
                  ),
                ],
              ),
            );
          }
          if (box.maxWidth < 660) {
            return SingleChildScrollView(
              child: Wrap(
                spacing: S.s2,
                runSpacing: S.s1,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [count, ?hint(), ...actions],
              ),
            );
          }
          // 개수·안내가 남는 폭을 쓰고 버튼들은 오른쪽 끝에 모인다. 대상 이름이 길면 대상 칸만 줄인다.
          return Row(
            spacing: S.s2,
            children: [
              count,
              Expanded(child: hint() ?? const SizedBox.shrink()),
              if (picker != null) ConstrainedBox(constraints: const BoxConstraints(maxWidth: 220), child: picker),
              for (final action in actions) if (action != picker) action,
            ],
          );
        },
      ),
    );

    final list = _list;
    final side = Container(
      width: 200,
      decoration: BoxDecoration(
        border: Border(right: BorderSide(color: p.line)),
      ),
      child: ListView(
        padding: const EdgeInsets.symmetric(vertical: S.s2),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(S.s3, 0, S.s3, S.s1),
            child: Text(L.reviewFiles, style: F.text(size: 11.5, color: p.muted)),
          ),
          for (final f in list?.files ?? const <DiffEntry>[])
            HoverSurface(
              key: ValueKey('review-file-${f.path}'),
              onTap: () => _openFile(f),
              color: f.path == _path ? p.surface : null,
              padding: const EdgeInsets.symmetric(horizontal: S.s3, vertical: 3),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      f.path.substring(f.path.lastIndexOf('/') + 1),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: F.text(size: 12, color: f.path == _path ? p.fg : p.fg2),
                    ),
                  ),
                  if (c.review.count(_root, path: f.path) case final n when n > 0)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.chat_bubble_outline, size: 11, color: p.accent),
                        const SizedBox(width: 2),
                        Text('$n', style: F.text(size: 10.5, color: p.accent)),
                      ],
                    ),
                ],
              ),
            ),
        ],
      ),
    );

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            _draft != null ? _cancelDraft() : c.closeReview(widget.session.key),
      },
      child: Focus(
        focusNode: _focus,
        autofocus: true,
        child: ColoredBox(
          color: p.bg,
          child: LayoutBuilder(
            // 좁은 칸(분할)에서는 왼쪽 파일 목록을 뺀다. 파일은 [파일] 탭에서 바꾼다.
            builder: (context, box) => Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (box.maxWidth >= 720) side,
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      head,
                      Expanded(child: body),
                      ConstrainedBox(
                        constraints: BoxConstraints(maxHeight: box.maxHeight / 2),
                        child: tray,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _note(BuildContext context, String text, Color color) => Padding(
    padding: const EdgeInsets.all(S.s4),
    child: Text(text, style: F.text(size: 12.5, color: color)),
  );
}

class _HunkHeader extends StatelessWidget {
  const _HunkHeader({required this.hunk});
  final Hunk hunk;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      margin: const EdgeInsets.only(top: S.s2),
      padding: const EdgeInsets.symmetric(horizontal: S.s3, vertical: 2),
      color: p.surface,
      child: Text(
        '@@ -${hunk.oldStart},${hunk.oldLines} +${hunk.newStart},${hunk.newLines} @@',
        style: F.code(size: 11, color: p.muted),
      ),
    );
  }
}

class _LineRow extends StatefulWidget {
  const _LineRow({required this.line, required this.onAdd});
  final DiffLine line;
  final VoidCallback onAdd;

  @override
  State<_LineRow> createState() => _LineRowState();
}

class _LineRowState extends State<_LineRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final l = widget.line;
    final del = l.kind == LineKind.del;
    final side = del ? 'old' : 'new';
    final no = del ? l.oldNo : l.newNo;
    final (bg, fg) = switch (l.kind) {
      LineKind.add => (p.ready.withValues(alpha: 0.12), p.ready),
      LineKind.del => (p.bad.withValues(alpha: 0.12), p.bad),
      LineKind.ctx => (null, p.fg2),
    };
    final code = F.code(size: 12, color: fg);
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Container(
        key: ValueKey('diff-line-$side-$no'),
        color: bg,
        constraints: const BoxConstraints(minHeight: 19),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 44,
              child: Text(
                '${no ?? ''}',
                textAlign: TextAlign.right,
                style: F.code(size: 11, color: p.faint),
              ),
            ),
            const SizedBox(width: 4),
            Semantics(
              button: true,
              label: L.reviewAddComment,
              child: GestureDetector(
                key: ValueKey('diff-add-$side-$no'),
                behavior: HitTestBehavior.opaque,
                onTap: widget.onAdd,
                child: Container(
                  width: 16,
                  height: 17,
                  alignment: Alignment.center,
                  decoration: _hover ? BoxDecoration(color: p.accent, borderRadius: BorderRadius.circular(3)) : null,
                  child: Text('+', style: F.code(size: 12, color: _hover ? p.bg : const Color(0x00000000))),
                ),
              ),
            ),
            const SizedBox(width: 6),
            Expanded(child: Text(l.text, style: code, softWrap: true)),
          ],
        ),
      ),
    );
  }
}

String _range(int start, int end) => end > start ? '$start-$end' : '$start';

class _CommentCard extends StatelessWidget {
  const _CommentCard({required this.comment, required this.onEdit, required this.onDelete});
  final ReviewComment comment;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    Widget link(String label, Key key, VoidCallback onTap) => HoverSurface(
      key: key,
      onTap: onTap,
      radius: R.sm,
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
      child: Text(label, style: F.text(size: 11, color: p.muted)),
    );
    return Container(
      margin: const EdgeInsets.fromLTRB(64, 3, S.s3, 5),
      padding: const EdgeInsets.fromLTRB(S.s3 - 2, S.s1 + 2, S.s2, S.s2),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(R.sm),
        border: Border(left: BorderSide(color: comment.stale ? p.hot : p.accent, width: 3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Wrap(
                spacing: S.s2,
                children: [
                  Text(L.reviewLine(_range(comment.start, comment.end)), style: F.text(size: 11, color: p.muted)),
                  if (comment.stale) Text(L.reviewStale, style: F.text(size: 11, weight: 600, color: p.hot)),
                ],
              ),
              Wrap(
                children: [
                  link(L.reviewEdit, const ValueKey('diff-comment-edit'), onEdit),
                  link(L.reviewDelete, const ValueKey('diff-comment-delete'), onDelete),
                ],
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(comment.text, style: F.text(size: 12.5, color: p.fg)),
        ],
      ),
    );
  }
}

class _Editor extends StatelessWidget {
  const _Editor({
    required this.draft,
    required this.text,
    required this.focus,
    required this.onSave,
    required this.onCancel,
  });
  final _Draft draft;
  final TextEditingController text;
  final FocusNode focus;
  final VoidCallback onSave;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    OutlineInputBorder border(Color c) => OutlineInputBorder(
      borderRadius: BorderRadius.circular(R.sm),
      borderSide: BorderSide(color: c),
    );
    return Container(
      margin: const EdgeInsets.fromLTRB(64, 3, S.s3, 6),
      padding: const EdgeInsets.all(S.s2),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(R.sm),
        border: Border(left: BorderSide(color: p.accent, width: 3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(L.reviewLine(_range(draft.start, draft.end)), style: F.text(size: 11, color: p.muted)),
          const SizedBox(height: S.s1),
          CallbackShortcuts(
            bindings: {const SingleActivator(LogicalKeyboardKey.escape): onCancel},
            child: TextField(
              key: const ValueKey('diff-comment-input'),
              controller: text,
              focusNode: focus,
              minLines: 2,
              maxLines: 6,
              style: F.text(size: 12.5, color: p.fg),
              cursorColor: p.accent,
              decoration: InputDecoration(
                isDense: true,
                filled: true,
                fillColor: p.bg,
                contentPadding: const EdgeInsets.all(8),
                enabledBorder: border(p.line),
                focusedBorder: border(p.accent),
              ),
            ),
          ),
          const SizedBox(height: S.s2),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: S.s2,
            runSpacing: S.s1,
            children: [
              PwButton(
                key: const ValueKey('diff-comment-cancel'),
                label: L.reviewCancel,
                kind: ButtonKind.secondary,
                onPressed: onCancel,
              ),
              PwButton(key: const ValueKey('diff-comment-save'), label: L.reviewAddComment, onPressed: onSave),
            ],
          ),
        ],
      ),
    );
  }
}
