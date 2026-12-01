// Ctrl+K 빠른 이동의 후보와 흐린 찾기 (DESIGN.md 8.1 "빠른 이동", 2026-12-01).
// 화면을 모르는 순수 함수라 테스트가 쉽다. 후보는 지금 보드에 있는 세션·프로젝트·세션 브랜치뿐이다(새 API 없음).

import '../api/types.dart';

enum QuickKind { session, project, branch }

class QuickItem {
  const QuickItem({required this.kind, required this.title, this.subtitle, this.session, this.projectId});
  final QuickKind kind;
  final String title;
  final String? subtitle;

  /// 세션·브랜치 항목이 열 세션.
  final Session? session;

  /// 프로젝트 항목의 id.
  final String? projectId;
}

/// [query]가 [text] 안에 순서대로(띄엄띄엄) 들어 있으면 점수, 아니면 null. 대소문자·공백 무시.
/// 이어 붙은 글자, 단어 첫 글자, 맨 앞 일치에 점수를 더 준다. 빈 질의는 0점.
int? fuzzyScore(String query, String text) {
  final q = query.toLowerCase().replaceAll(RegExp(r'\s+'), '');
  if (q.isEmpty) return 0;
  final t = text.toLowerCase();
  var score = 0, ti = 0, run = 0;
  for (var qi = 0; qi < q.length; qi++) {
    final c = q[qi];
    var found = -1;
    for (var i = ti; i < t.length; i++) {
      if (t[i] == c) {
        found = i;
        break;
      }
    }
    if (found < 0) return null;
    run = found == ti && qi > 0 ? run + 1 : 0;
    score += 1 + run * 3;
    if (found == 0) score += 6;
    if (found > 0 && ' -_/\\.·'.contains(t[found - 1])) score += 4;
    score -= (found - ti).clamp(0, 5);
    ti = found + 1;
  }
  return score;
}

/// 후보 목록: 세션(대기 먼저, 그다음 보드 순서), 프로젝트, 세션 브랜치(같은 브랜치는 하나만). 질의가 있으면
/// 제목·부제를 흐린 찾기로 거르고 점수 순(같으면 위 순서). 최대 [limit]개.
List<QuickItem> quickSwitchItems({
  required List<Session> sessions,
  required List<ProjectSummary> projects,
  required String Function(String? projectId) projectName,
  required String query,
  int limit = 50,
}) {
  final items = <QuickItem>[];
  final ordered = [
    for (final s in sessions)
      if (s.status.isWaiting) s,
    for (final s in sessions)
      if (!s.status.isWaiting) s,
  ];
  for (final s in ordered) {
    final prompt = s.lastPrompt?.replaceAll(RegExp(r'\s+'), ' ').trim();
    items.add(
      QuickItem(
        kind: QuickKind.session,
        title: s.name,
        subtitle: [projectName(s.projectId), ?s.branch, if (prompt != null && prompt.isNotEmpty) prompt].join(' · '),
        session: s,
      ),
    );
  }
  for (final p in projects) {
    items.add(QuickItem(kind: QuickKind.project, title: p.name, subtitle: p.path, projectId: p.id));
  }
  final branches = <String>{};
  for (final s in ordered) {
    final b = s.branch;
    if (b == null || !branches.add('${s.projectId}\n$b')) continue;
    items.add(QuickItem(kind: QuickKind.branch, title: b, subtitle: '${projectName(s.projectId)} · ${s.name}', session: s));
  }
  if (query.trim().isEmpty) return items.take(limit).toList();
  final scored = <(int, int, QuickItem)>[];
  for (var i = 0; i < items.length; i++) {
    final it = items[i];
    var a = fuzzyScore(query, it.title);
    // 제목과 똑같으면 가장 앞 (프로젝트 이름 "web"을 친 경우 "web · …" 세션보다 프로젝트).
    if (a != null && it.title.toLowerCase() == query.trim().toLowerCase()) a += 50;
    final b = it.subtitle == null ? null : fuzzyScore(query, it.subtitle!);
    // 제목 일치를 부제 일치보다 앞에 둔다.
    final best = a != null ? a + 100 : b;
    if (best != null) scored.add((best, i, it));
  }
  scored.sort((x, y) => x.$1 != y.$1 ? y.$1.compareTo(x.$1) : x.$2.compareTo(y.$2));
  return [for (final e in scored.take(limit)) e.$3];
}
