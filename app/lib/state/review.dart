// diff 줄 댓글 (DESIGN.md M6.2). 앱 메모리에만 둔다: 보내거나 앱을 끄면 사라진다.

import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../api/diff_types.dart';
import '../api/pty.dart';
import '../api/types.dart';
import 'file_tree.dart' show MentionState, mentionState;

/// 댓글을 단 쪽. [removed]는 지운 줄(옛 번호).
enum Side { added, removed }

class ReviewComment {
  ReviewComment({
    required this.path,
    required this.start,
    required this.end,
    required this.side,
    required this.text,
    required this.quoted,
  });
  final String path;
  final int start;
  final int end;
  final Side side;
  String text;

  /// 댓글을 달 때 그 줄([start]) 글자. 줄이 밀려도 에이전트가 찾게 보내는 글에 넣는다.
  final String quoted;

  /// 다시 읽은 diff에서 그 줄 글자가 [quoted]와 다르다.
  bool stale = false;
}

/// 보내는 글 상한(팀 메시지와 같은 값).
const reviewMaxBytes = 8192;

/// 보내는 글에 넣는 줄 글자 길이.
const reviewQuoteMax = 120;

/// worktree 루트별 댓글과 고른 비교 기준.
class ReviewState extends ChangeNotifier {
  final _comments = <String, List<ReviewComment>>{};
  final _base = <String, String>{};

  List<ReviewComment> comments(String root) => List.unmodifiable(_comments[root] ?? const []);

  int count(String root, {String? path}) =>
      (_comments[root] ?? const []).where((c) => path == null || c.path == path).length;

  void add(String root, ReviewComment c) {
    (_comments[root] ??= []).add(c);
    notifyListeners();
  }

  void edit(String root, ReviewComment c, String text) {
    if (!(_comments[root]?.contains(c) ?? false)) return;
    c.text = text;
    notifyListeners();
  }

  void remove(String root, ReviewComment c) {
    if (_comments[root]?.remove(c) ?? false) notifyListeners();
  }

  void clear(String root) {
    if (_comments.remove(root) != null) notifyListeners();
  }

  void _clearSent(String root, Map<ReviewComment, String> sent) {
    final comments = _comments[root];
    if (comments == null) return;
    comments.removeWhere((c) => sent[c] == c.text);
    if (comments.isEmpty) _comments.remove(root);
    notifyListeners();
  }

  /// 사용자가 고른 기준. null = 자동.
  String? baseOverride(String root) => _base[root];

  void setBase(String root, String? base) {
    if (base == null) {
      _base.remove(root);
    } else {
      _base[root] = base;
    }
    notifyListeners();
  }

  /// 다시 읽은 [diff]에서 [path] 댓글의 줄 글자가 바뀌었는지 표시한다.
  void reanchor(String root, String path, FileDiff diff) {
    var changed = false;
    for (final c in _comments[root] ?? const <ReviewComment>[]) {
      if (c.path != path) continue;
      final line = _lineAt(diff, c.side, c.start);
      final stale = line == null || line.text != c.quoted;
      if (stale != c.stale) {
        c.stale = stale;
        changed = true;
      }
    }
    if (changed) notifyListeners();
  }

  /// 프로젝트·worktree가 사라진 루트를 지운다.
  void forgetRoots(Set<String> alive) {
    final before = _comments.length + _base.length;
    _comments.removeWhere((k, _) => !alive.contains(k));
    _base.removeWhere((k, _) => !alive.contains(k));
    if (_comments.length + _base.length != before) notifyListeners();
  }
}

DiffLine? _lineAt(FileDiff diff, Side side, int no) {
  for (final h in diff.hunks) {
    for (final l in h.lines) {
      if (side == Side.added ? (l.kind != LineKind.del && l.newNo == no) : (l.kind == LineKind.del && l.oldNo == no)) {
        return l;
      }
    }
  }
  return null;
}

/// 붙여넣기 끝 표시와 제어 문자(탭·줄바꿈 빼고)를 지운다.
String _clean(String s) => s
    .replaceAll('\x1b[201~', '')
    .replaceAll('\x1b[200~', '')
    .replaceAll(RegExp(r'[\x00-\x08\x0b-\x1f\x7f]'), '');

/// 세션에 보내는 글. 파일 → 줄 순서.
String reviewMessage(List<ReviewComment> comments, {required String header, required String deletedMark}) {
  final sorted = [...comments]..sort((a, b) {
    final p = a.path.compareTo(b.path);
    return p != 0 ? p : a.start.compareTo(b.start);
  });
  final parts = [
    for (final c in sorted)
      [
        '${_clean(c.path)}:${c.start}${c.end > c.start ? '-${c.end}' : ''}${c.side == Side.removed ? ' $deletedMark' : ''}',
        '  > ${_quote(c.quoted)}',
        for (final l in _clean(c.text).split('\n')) '  $l',
      ].join('\n'),
  ];
  return [header, ...parts].join('\n\n');
}

String _quote(String q) {
  final first = _clean(q).split('\n').first;
  return first.length > reviewQuoteMax ? first.substring(0, reviewQuoteMax) : first;
}

int reviewBytes(String message) => utf8.encode(message).length;

/// [세션에 보내기]를 누를 수 있는지.
enum ReviewSend { ready, noSession, typing, waiting, starting, tooLong, empty }

/// 붙여넣기와 Enter 사이 간격(서버 팀 허브 `ENTER_DELAY`와 같은 값).
const reviewEnterDelay = Duration(milliseconds: 200);

/// 세션 [s]에 [root]의 댓글 [count]개를 글 [message]로 보낼 수 있는지.
ReviewSend reviewSendState(Session? s, String root, {required PtyHub hub, required int count, required String message}) {
  if (count == 0) return ReviewSend.empty;
  switch (mentionState(s, root, '')) {
    case MentionState.hidden:
      return ReviewSend.noSession;
    case MentionState.waiting:
      return ReviewSend.waiting;
    case MentionState.starting:
      return ReviewSend.starting;
    case MentionState.ready || MentionState.space:
      break;
  }
  if (hub.lineDirty(s!.key)) return ReviewSend.typing;
  if (reviewBytes(message) > reviewMaxBytes) return ReviewSend.tooLong;
  return ReviewSend.ready;
}

/// [body]를 묶음 붙여넣기로 넣고 [reviewEnterDelay] 뒤 Enter. 둘 다 보냈으면 true.
///
/// 그 사이 메뉴가 떴거나([PtyHub.asking], [stillReady]가 false) 사용자가 키를 눌렀으면 Enter를 쓰지 않는다:
/// 메뉴에 들어간 Enter는 사용자가 답하지 않은 권한 요청을 허용한다(서버 팀 허브 `enter`와 같은 규칙).
Future<bool> sendReviewText(
  PtyHub hub,
  String tag,
  String body, {
  String? conversationId,
  Future<void> Function(Duration)? wait,
  bool Function()? stillReady,
}) async {
  final clean = body.replaceAll('\x1b[201~', '').replaceAll('\x1b[200~', '');
  final epoch = hub.connectionEpoch;
  final failures = hub.inputFailureVersion(tag);
  final id = conversationId ?? tag;
  bool ready() =>
      hub.connectionEpoch == epoch &&
      !hub.asking(tag) &&
      hub.inputFailureVersion(tag) == failures &&
      (stillReady?.call() ?? true);
  if (!ready() || hub.lineDirty(tag)) return false;
  final pasted = hub.inputCount(tag) + 1;
  if (!await hub.reviewInput(tag, id, '\x1b[200~$clean\x1b[201~')) return false;
  await (wait ?? Future<void>.delayed)(reviewEnterDelay);
  if (hub.inputCount(tag) != pasted || !ready()) return false;
  return hub.reviewInput(tag, id, '\r');
}

/// 전송 중에 새로 쓰거나 고친 댓글은 남긴다.
Future<bool> sendReview(
  ReviewState review,
  PtyHub hub,
  String tag,
  String root,
  String message, {
  String? conversationId,
  Future<void> Function(Duration)? wait,
  bool Function()? stillReady,
}) async {
  final sent = {for (final c in review.comments(root)) c: c.text};
  final ok = await sendReviewText(
    hub,
    tag,
    message,
    conversationId: conversationId,
    wait: wait,
    stillReady: stillReady,
  );
  if (ok) review._clearSent(root, sent);
  return ok;
}

/// 세션 칸에 열린 diff 리뷰: 어느 worktree의 어느 파일.
class ReviewTarget {
  ReviewTarget({required this.root, required this.path, this.oldPath});
  final String root;
  String path;

  /// 이름이 바뀐 파일의 옛 경로. 함께 보내야 바뀐 줄만 보인다.
  String? oldPath;
}
