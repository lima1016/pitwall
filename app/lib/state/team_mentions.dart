// 팀 글 속 `@이름` 해석 (DESIGN.md 4.9). `@` 앞은 글 시작이나 공백, 뒤는 팀원 이름과 정확히 같고 그다음이
// 끝·공백·`, . ! ? : ;`·닫는 괄호여야 한다. 이름이 겹치면 긴 것이 이긴다. 모르는 `@단어`는 그냥 글이다.

import '../api/types.dart';

/// 강조할 범위: `@`부터 이름 끝까지 ([start] 포함, [end] 미포함).
class MentionSpan {
  const MentionSpan(this.start, this.end);
  final int start;
  final int end;
}

const _after = ',.!?:;)]}';

bool _isSpace(String c) => c.trim().isEmpty;

/// 본문에서 찾은 멘션 (범위, 이름). [names]는 이미 긴 것부터 정렬돼 있다.
List<(MentionSpan, String)> _scan(String text, List<String> names) {
  final found = <(MentionSpan, String)>[];
  var i = 0;
  while (i < text.length) {
    if (text[i] != '@' || (i > 0 && !_isSpace(text[i - 1]))) {
      i++;
      continue;
    }
    String? hit;
    for (final n in names) {
      if (n.isEmpty || !text.startsWith(n, i + 1)) continue;
      final end = i + 1 + n.length;
      if (end == text.length || _isSpace(text[end]) || _after.contains(text[end])) {
        hit = n;
        break;
      }
    }
    if (hit == null) {
      i++;
    } else {
      final end = i + 1 + hit.length;
      found.add((MentionSpan(i, end), hit));
      i = end;
    }
  }
  return found;
}

List<String> _sorted(Iterable<String> names) => [
  ...{...names, 'all'},
]..sort((a, b) => b.length.compareTo(a.length));

/// 받는 사람: 멘션한 팀원 세션 id(본문 순서, 중복 없음). 멘션이 없거나 `@all`이 있으면 null(전체).
List<String>? mentionTargets(String text, List<Session> members) {
  final ids = <String, List<String>>{};
  for (final s in members) {
    (ids[s.name] ??= []).add(s.id);
  }
  final out = <String>[];
  for (final (_, name) in _scan(text, _sorted(ids.keys))) {
    if (name == 'all') return null;
    for (final id in ids[name] ?? const <String>[]) {
      if (!out.contains(id)) out.add(id);
    }
  }
  return out.isEmpty ? null : out;
}

/// 강조할 범위 (`@all` 포함).
List<MentionSpan> mentionSpans(String text, Iterable<String> names) => [
  for (final (span, _) in _scan(text, _sorted(names))) span,
];

/// 캐럿 바로 앞 토큰이 `@…`(공백 없음, `@` 앞은 시작이나 공백)이면 `@` 위치와 그 뒤 글, 아니면 null.
({int start, String query})? mentionQuery(String text, int caret) {
  if (caret < 0 || caret > text.length) return null;
  var i = caret;
  while (i > 0 && !_isSpace(text[i - 1])) {
    i--;
  }
  if (i >= caret || text[i] != '@') return null;
  return (start: i, query: text.substring(i + 1, caret));
}

/// 공백으로 시작하는 미확인 멘션을 일부 수신자 또는 전체 전송으로 해석하지 않는다.
bool unresolvedMention(String text, List<Session> members) {
  final spans = mentionSpans(text, members.map((s) => s.name));
  for (var i = 0; i < text.length; i++) {
    if (text[i] == '@' && (i == 0 || _isSpace(text[i - 1])) && !spans.any((s) => s.start <= i && i < s.end)) {
      return true;
    }
  }
  return false;
}
