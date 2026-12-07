// 댓글 쓰기 (spec §5.5): 여러 줄 입력 + [댓글 달기], Ctrl+Enter, 8000자, `@` 사람 고르기(250ms 디바운스).
// 고른 사람은 `@표시이름` 덩어리로 들어가고 한 글자처럼 지워진다. 보낼 때 조각 목록으로 바꾼다.
// 결과를 모르면 다시 보내지 않고, 입력칸 글은 남긴다.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../api/jira_types.dart';
import '../../i18n/strings.dart';
import '../../state/jira_workspace.dart';
import '../../theme/tokens.dart';
import '../common.dart';
import '../jira_view.dart' show jiraBlue;
import 'jira_common.dart';

class _Mention {
  _Mention(this.start, this.end, this.user);
  int start;
  int end;
  final JiraUser user;
}

/// 멘션 덩어리를 아는 입력 컨트롤러. 덩어리 안쪽을 고치거나 지우면 덩어리 전체가 지워진다.
class MentionTextController extends TextEditingController {
  MentionTextController({super.text});

  final _mentions = <_Mention>[];

  List<JiraUser> get mentions => [for (final m in _mentions) m.user];

  @override
  set value(TextEditingValue next) {
    final old = super.value;
    if (_mentions.isEmpty || next.text == old.text) {
      super.value = next;
      return;
    }
    // 바뀐 곳: 앞뒤 같은 부분을 뺀 가운데.
    final a = old.text, b = next.text;
    var pre = 0;
    while (pre < a.length && pre < b.length && a.codeUnitAt(pre) == b.codeUnitAt(pre)) {
      pre++;
    }
    var suf = 0;
    while (suf < a.length - pre && suf < b.length - pre && a.codeUnitAt(a.length - 1 - suf) == b.codeUnitAt(b.length - 1 - suf)) {
      suf++;
    }
    var delStart = pre, delEnd = a.length - suf;
    final inserted = b.substring(pre, b.length - suf);
    // 덩어리를 건드렸으면(안쪽 수정·일부 삭제) 덩어리 전체를 지울 범위에 넣는다.
    final hit = _mentions
        .where((m) => (delStart < m.end && delEnd > m.start) || (delStart == delEnd && delStart > m.start && delStart < m.end))
        .toList();
    if (hit.isEmpty) {
      _shift(delStart, delEnd, inserted.length);
      super.value = next;
      return;
    }
    for (final m in hit) {
      delStart = delStart < m.start ? delStart : m.start;
      delEnd = delEnd > m.end ? delEnd : m.end;
      _mentions.remove(m);
    }
    _shift(delStart, delEnd, inserted.length);
    final text = a.replaceRange(delStart, delEnd, inserted);
    super.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: delStart + inserted.length));
  }

  void _shift(int delStart, int delEnd, int insertedLen) {
    final delta = insertedLen - (delEnd - delStart);
    for (final m in _mentions) {
      if (m.start >= delEnd) {
        m.start += delta;
        m.end += delta;
      }
    }
  }

  /// [start]부터 커서까지(`@글자`)를 `@이름 `으로 바꾸고 덩어리로 기억한다.
  void insertMention(int start, JiraUser user) {
    final cur = selection.baseOffset < 0 ? text.length : selection.baseOffset;
    final label = '@${user.name}';
    final old = super.value;
    _shift(start, cur, label.length + 1);
    final t = old.text.replaceRange(start, cur, '$label ');
    _mentions.add(_Mention(start, start + label.length, user));
    super.value = TextEditingValue(text: t, selection: TextSelection.collapsed(offset: start + label.length + 1));
  }

  /// 지금 커서 앞의 `@글자`. 덩어리 안이거나 없으면 null. (시작 위치, 찾는 글자)
  (int, String)? get mentionQuery {
    final cur = selection.baseOffset;
    if (cur < 0 || cur > text.length) return null;
    for (var i = cur - 1; i >= 0 && cur - i <= 40; i--) {
      final ch = text[i];
      if (ch == '@') {
        if (i > 0 && !RegExp(r'\s').hasMatch(text[i - 1])) return null;
        if (_mentions.any((m) => i >= m.start && i < m.end)) return null;
        return (i, text.substring(i + 1, cur));
      }
      if (RegExp(r'\s').hasMatch(ch)) return null;
    }
    return null;
  }

  /// 서버에 보낼 조각 목록.
  List<JiraCommentPart> toParts() {
    final sorted = [..._mentions]..sort((x, y) => x.start - y.start);
    final parts = <JiraCommentPart>[];
    var at = 0;
    for (final m in sorted) {
      if (m.start > at) parts.add(JiraCommentPart.text(text.substring(at, m.start)));
      parts.add(JiraCommentPart.mention(m.user));
      at = m.end;
    }
    if (at < text.length) parts.add(JiraCommentPart.text(text.substring(at)));
    return parts;
  }

  void reset() {
    _mentions.clear();
    super.value = TextEditingValue.empty;
  }

  @override
  TextSpan buildTextSpan({required BuildContext context, TextStyle? style, required bool withComposing}) {
    if (_mentions.isEmpty) return super.buildTextSpan(context: context, style: style, withComposing: withComposing);
    final sorted = [..._mentions]..sort((x, y) => x.start - y.start);
    final spans = <TextSpan>[];
    var at = 0;
    for (final m in sorted) {
      if (m.start > at) spans.add(TextSpan(text: text.substring(at, m.start)));
      spans.add(TextSpan(text: text.substring(m.start, m.end), style: const TextStyle(color: jiraBlue, fontWeight: FontWeight.w600)));
      at = m.end;
    }
    if (at < text.length) spans.add(TextSpan(text: text.substring(at)));
    return TextSpan(style: style, children: spans);
  }
}

class JiraCommentBox extends StatefulWidget {
  const JiraCommentBox({super.key, required this.ws});
  final JiraWorkspaceController ws;

  @override
  State<JiraCommentBox> createState() => _JiraCommentBoxState();
}

class _JiraCommentBoxState extends State<JiraCommentBox> {
  final _text = MentionTextController();
  final _focus = FocusNode(debugLabel: 'jira-comment');
  Timer? _timer;
  int _gen = 0;
  (int, String)? _query;
  List<JiraUser> _found = const [];
  int _pick = 0;

  @override
  void initState() {
    super.initState();
    _text.addListener(_changed);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _changed() {
    final q = _text.mentionQuery;
    if (q?.$2 == _query?.$2 && q?.$1 == _query?.$1) {
      setState(() {});
      return;
    }
    _timer?.cancel();
    final gen = ++_gen;
    setState(() {
      _query = q;
      _pick = 0;
      if (q == null || q.$2.isEmpty) _found = const [];
    });
    if (q == null || q.$2.isEmpty) return;
    _timer = Timer(const Duration(milliseconds: 250), () async {
      final list = await widget.ws.searchUsers(q.$2);
      if (mounted && gen == _gen) {
        setState(() {
          _found = list;
          // 옛 목록에서 고른 자리가 새 목록 밖이면 처음으로.
          if (_pick >= list.length) _pick = 0;
        });
      }
    });
  }

  void _choose(JiraUser u) {
    final q = _query;
    if (q == null) return;
    _timer?.cancel();
    _gen++;
    _text.insertMention(q.$1, u);
    setState(() {
      _query = null;
      _found = const [];
    });
    _focus.requestFocus();
  }

  /// 보내기부터 상세를 다시 받을 때까지. 그 사이 다시 누르면 같은 댓글이 또 간다.
  bool _sending = false;

  bool get _canSend {
    final t = _text.text.trim();
    return !_sending &&
        t.isNotEmpty &&
        _text.text.length <= JiraWorkspaceController.maxComment &&
        widget.ws.commentState != JiraCommentState.sending;
  }

  Future<void> _send() async {
    if (!_canSend) return;
    setState(() => _sending = true);
    try {
      final ok = await widget.ws.sendComment(_text.toParts());
      if (ok && mounted) _text.reset();
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    final ctrl = HardwareKeyboard.instance.isControlPressed;
    if (ctrl && e.logicalKey == LogicalKeyboardKey.enter) {
      _send();
      return KeyEventResult.handled;
    }
    if (_found.isNotEmpty && _query != null) {
      if (e.logicalKey == LogicalKeyboardKey.arrowDown) {
        setState(() => _pick = (_pick + 1) % _found.length);
        return KeyEventResult.handled;
      }
      if (e.logicalKey == LogicalKeyboardKey.arrowUp) {
        setState(() => _pick = (_pick - 1 + _found.length) % _found.length);
        return KeyEventResult.handled;
      }
      if (e.logicalKey == LogicalKeyboardKey.enter) {
        _choose(_found[_pick.clamp(0, _found.length - 1)]);
        return KeyEventResult.handled;
      }
      if (e.logicalKey == LogicalKeyboardKey.escape) {
        setState(() => _found = const []);
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final ws = widget.ws;
    final len = _text.text.length;
    final q = _query;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (q != null)
          Container(
            key: const ValueKey('jira-mention-picker'),
            margin: const EdgeInsets.only(bottom: 4),
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: p.surface,
              borderRadius: BorderRadius.circular(R.sm),
              border: Border.all(color: p.lineStrong),
            ),
            child: q.$2.isEmpty
                ? Padding(
                    padding: const EdgeInsets.all(6),
                    child: Text(L.jiraTypeToSearch, style: F.text(size: 12, color: p.faint)),
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var i = 0; i < _found.length; i++)
                        Container(
                          color: i == _pick ? p.fillHover : null,
                          child: JiraPopupRow(
                            key: ValueKey('jira-mention-${_found[i].id}'),
                            label: _found[i].name,
                            leading: Text(_found[i].initial, style: F.text(size: 11, color: p.muted)),
                            onTap: () => _choose(_found[i]),
                          ),
                        ),
                    ],
                  ),
          ),
        Focus(
          onKeyEvent: _key,
          child: TextField(
            key: const ValueKey('jira-comment'),
            controller: _text,
            focusNode: _focus,
            minLines: 2,
            maxLines: 6,
            style: F.text(size: 12.5, color: p.fg),
            cursorColor: p.accent,
            decoration: InputDecoration(
              isDense: true,
              hintText: L.jiraCommentHint,
              hintStyle: F.text(size: 12.5, color: p.faint),
              filled: true,
              fillColor: p.bg,
              contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(R.sm), borderSide: BorderSide(color: p.line)),
              focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(R.sm), borderSide: BorderSide(color: p.accent)),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: switch (ws.commentState) {
                JiraCommentState.unknownResult => Text(
                  L.jiraCommentUnknown,
                  key: const ValueKey('jira-comment-unknown'),
                  style: F.text(size: 11.5, color: p.hot),
                ),
                JiraCommentState.error => Text(
                  L.jiraCommentFailed(jiraErrorText(ws.commentError ?? const JiraError(JiraErrorKind.other))),
                  style: F.text(size: 11.5, color: p.bad),
                ),
                _ when len > JiraWorkspaceController.maxComment => Text(L.jiraCommentTooLong, style: F.text(size: 11.5, color: p.bad)),
                _ when len > JiraWorkspaceController.maxComment - 1000 => Text(
                  '$len / ${JiraWorkspaceController.maxComment}',
                  style: F.text(size: 11.5, color: p.faint),
                ),
                _ => const SizedBox.shrink(),
              },
            ),
            PwButton(
              key: const ValueKey('jira-comment-send'),
              label: L.jiraCommentSend,
              onPressed: _canSend ? _send : null,
            ),
          ],
        ),
      ],
    );
  }
}
