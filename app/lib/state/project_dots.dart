// 사이드바 프로젝트 줄의 상태 점 (DESIGN.md 8장, 8.1 M5.3. 웹 Sidebar `statusCounts`와 같은 규칙).

import '../api/types.dart';
import '../i18n/strings.dart';

/// 점 종류. 살아 있는 상태는 이 순서로, 그 뒤 끝난 세션 두 종류.
enum DotKind {
  working(Status.working),
  needsPermission(Status.needsPermission),
  needsInput(Status.needsInput),
  idle(Status.idle),
  starting(Status.starting),

  /// ended + stopped
  done(null),
  failed(Status.failed);

  const DotKind(this.status);

  /// 점 색과 라벨을 정하는 상태. done은 따로 칠한다.
  final Status? status;

  bool matches(Status s) => this == done ? (s == Status.ended || s == Status.stopped) : s == status;

  String get label => this == done ? L.projectsDone : L.status(status!);
}

class StatusDot {
  const StatusDot(this.kind, this.count);
  final DotKind kind;
  final int count;
}

/// 종류별 개수. 0개인 종류는 뺀다. 모르는 상태는 어디에도 넣지 않는다.
List<StatusDot> projectDots(Iterable<Session> sessions) {
  final list = sessions.toList();
  return [
    for (final k in DotKind.values)
      if (list.where((s) => k.matches(s.status)).length case final n when n > 0) StatusDot(k, n),
  ];
}

/// 줄 툴팁: "작업 중 1 · 완료 2 · 실패 1". 점이 없으면 null.
String? dotsTitle(List<StatusDot> dots) =>
    dots.isEmpty ? null : dots.map((d) => '${d.kind.label} ${d.count}').join(' · ');
