// 내보내기 (DESIGN.md M6.2-2): 커밋 → 푸시 → PR → CI 중 지금 단계와 커밋할 파일 고르기.
// 화면은 ui/ship_card.dart, 여기는 판단만 둔다(테스트하기 쉽게).

import '../api/diff_types.dart';
import '../api/pr_types.dart';
import '../api/ship_types.dart';

/// 카드가 보여 주는 단계. [rail]은 진행 표시줄에서 몇 번째 단계인지(0 커밋 … 3 CI, 4 끝).
enum ShipStage {
  /// merge·rebase 중이거나 충돌: 세션에 맡긴다.
  conflict(1),

  /// 고른 파일이 있다.
  commit(0),

  /// 올릴 커밋이 있다.
  push(1),

  /// 원격이 앞섰다: 세션에 맡긴다.
  behind(1),

  /// 올렸고 PR이 없다(github.com·연결된 GitLab만).
  pr(2),

  /// PR이 열려 있다: CI를 본다.
  open(3),

  /// 할 일 없음.
  done(4),

  /// detached·원격 없음: 카드를 그리지 않는다.
  none(0);

  const ShipStage(this.rail);
  final int rail;
}

/// [s]와 고른 파일 수 [picked], 그 브랜치 PR [pr], 방금 푸시가 원격이 앞서 거절됐는지 [rejected]로 단계를 정한다.
/// [base]는 비교 기준(`origin/develop` 등). 기준 브랜치에서 올렸으면 PR 단계 없이 끝.
ShipStage shipStage(ShipState s, {required int picked, PrChip? pr, bool rejected = false, String? base}) {
  if (s.operation != null || s.conflicts.isNotEmpty) return ShipStage.conflict;
  if (s.branch == null) return ShipStage.none;
  if (picked > 0) return ShipStage.commit;
  if (s.remote == null) return ShipStage.none;
  if (rejected || (s.behind > 0 && s.ahead > 0)) return ShipStage.behind;
  if (s.ahead > 0) return ShipStage.push;
  if (!s.pushed) return ShipStage.none;
  if (pr != null && (pr.state == PrState.open || pr.state == PrState.draft)) return ShipStage.open;
  if (pr == null && canOpenPr(s, base)) return ShipStage.pr;
  return ShipStage.done;
}

/// 커밋 안 된 줄인지. 이름이 바뀐 것은 새 경로나 옛 경로 중 하나라도.
bool isUncommitted(DiffEntry e, Set<String> changed) =>
    changed.contains(e.path) || (e.oldPath != null && changed.contains(e.oldPath));

/// 커밋에 넣을 경로: 고른 줄의 경로와, 이름이 바뀐 것의 옛 경로(커밋 안 된 것만).
List<String> commitPaths(Iterable<DiffEntry> picked, Set<String> changed) => [
  for (final e in picked) ...[
    if (changed.contains(e.path)) e.path,
    if (e.oldPath case final o? when changed.contains(o)) o,
  ],
];

/// worktree 하나의 커밋 고르기. 기본은 모두 고름, 새 파일은 처음 볼 때 뺀다(실수로 넣기 쉬운 파일).
class ShipPicks {
  final _off = <String>{};
  final _seen = <String>{};

  /// 처음 보는 줄의 기본값을 정한다.
  void see(Iterable<DiffEntry> uncommitted) {
    for (final e in uncommitted) {
      if (_seen.add(e.path) && e.status == 'added') _off.add(e.path);
    }
  }

  bool picked(String path) => !_off.contains(path);

  void toggle(String path) => _off.contains(path) ? _off.remove(path) : _off.add(path);

  /// 묶음 머리 칸: 다 골랐으면 모두 빼고, 아니면 모두 고른다.
  void toggleAll(Iterable<String> paths) {
    final list = paths.toList();
    if (list.every(picked)) {
      _off.addAll(list);
    } else {
      _off.removeAll(list);
    }
  }

  /// 커밋한 뒤: 기억을 비운다(남은 줄은 다시 기본값부터).
  void reset() {
    _off.clear();
    _seen.clear();
  }
}

/// 묶음 머리 칸 상태: null = 일부만.
bool? allPicked(ShipPicks p, Iterable<String> paths) {
  final list = paths.toList();
  final n = list.where(p.picked).length;
  return n == 0 ? false : (n == list.length ? true : null);
}

/// PR/MR을 만들 수 있는지: 연결된 GitHub·GitLab이고 지금 브랜치가 PR 기준 브랜치가 아니다.
bool canOpenPr(ShipState s, String? base) => s.canPr && s.branch != prBase(base);

/// 비교 기준(`origin/develop`)에서 PR 기준 브랜치 이름(`develop`).
String prBase(String? base) {
  if (base == null || base.isEmpty || base == 'HEAD') return 'main';
  return base.startsWith('origin/') ? base.substring('origin/'.length) : base;
}
