// 내보내기 단계와 커밋 고르기 (M6.2-2).

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/diff_types.dart';
import 'package:pitwall_app/api/pr_types.dart';
import 'package:pitwall_app/api/ship_types.dart';
import 'package:pitwall_app/state/ship.dart';

void main() {
  const pushed = ShipState(branch: 'feat', remote: 'origin', pushed: true);

  group('shipStage', () {
    test('충돌·merge 중이 먼저, 그다음 고른 파일', () {
      expect(shipStage(const ShipState(branch: 'feat', conflicts: ['a']), picked: 3), ShipStage.conflict);
      expect(shipStage(const ShipState(branch: 'feat', operation: ShipOperation.rebase), picked: 0), ShipStage.conflict);
      expect(shipStage(pushed, picked: 2), ShipStage.commit);
    });

    test('detached·원격 없음·안 올린 빈 브랜치는 카드가 없다', () {
      expect(shipStage(const ShipState(), picked: 0), ShipStage.none);
      expect(shipStage(const ShipState(branch: 'feat', ahead: 2), picked: 0), ShipStage.none);
      expect(shipStage(const ShipState(branch: 'feat', remote: 'origin'), picked: 0), ShipStage.none);
    });

    test('올릴 커밋 → 푸시, 원격이 앞서면 세션에 맡긴다', () {
      expect(shipStage(const ShipState(branch: 'feat', remote: 'origin', ahead: 1), picked: 0), ShipStage.push);
      expect(shipStage(const ShipState(branch: 'feat', remote: 'origin', pushed: true, ahead: 1, behind: 2), picked: 0), ShipStage.behind);
      expect(shipStage(const ShipState(branch: 'feat', remote: 'origin', ahead: 1), picked: 0, rejected: true), ShipStage.behind);
    });

    test('올렸으면 PR(github만), 열린 PR은 CI, 아니면 끝', () {
      const gh = ShipState(branch: 'feat', remote: 'origin', pushed: true, github: true);
      expect(shipStage(gh, picked: 0), ShipStage.pr);
      expect(shipStage(pushed, picked: 0), ShipStage.done);
      const gl = ShipState(branch: 'feat', remote: 'origin', pushed: true, gitlab: true);
      expect(shipStage(gl, picked: 0), ShipStage.pr, reason: '연결된 GitLab은 MR');
      const open = PrChip(number: 1, title: 't', url: 'https://github.com/o/r/pull/1', state: PrState.open);
      expect(shipStage(gh, picked: 0, pr: open), ShipStage.open);
      const merged = PrChip(number: 1, title: 't', url: 'https://github.com/o/r/pull/1', state: PrState.merged);
      expect(shipStage(gh, picked: 0, pr: merged), ShipStage.done);
      const onBase = ShipState(branch: 'main', remote: 'origin', pushed: true, github: true);
      expect(shipStage(onBase, picked: 0, base: 'main'), ShipStage.done, reason: '기준 브랜치에서 올렸으면 PR을 만들 수 없다');
      expect(shipStage(onBase, picked: 0, base: 'develop'), ShipStage.pr);
    });
  });

  test('새 파일은 처음에 빠지고, 묶음 칸은 다 골랐을 때 모두 뺀다', () {
    final p = ShipPicks();
    const a = DiffEntry(path: 'a.rs', status: 'modified');
    const n = DiffEntry(path: 'new.txt', status: 'added');
    p.see([a, n]);
    expect((p.picked('a.rs'), p.picked('new.txt')), (true, false));
    expect(allPicked(p, ['a.rs', 'new.txt']), isNull);
    p.toggle('new.txt');
    expect(allPicked(p, ['a.rs', 'new.txt']), isTrue);
    p.toggleAll(['a.rs', 'new.txt']);
    expect(allPicked(p, ['a.rs', 'new.txt']), isFalse);
    p.see([n]);
    expect(p.picked('new.txt'), isFalse, reason: '이미 본 줄은 다시 기본값으로 돌리지 않는다');
    p.reset();
    p.see([a]);
    expect(p.picked('a.rs'), isTrue);
  });

  test('이름이 바뀐 줄은 옛 경로도 커밋에 넣는다', () {
    const r = DiffEntry(path: 'new.rs', status: 'renamed', oldPath: 'old.rs');
    expect(isUncommitted(r, {'old.rs'}), isTrue);
    expect(commitPaths([r], {'new.rs', 'old.rs'}), ['new.rs', 'old.rs']);
    expect(commitPaths([r], {'new.rs'}), ['new.rs']);
  });

  test('PR 기준 브랜치는 비교 기준에서 origin/을 뗀다', () {
    expect(prBase('origin/develop'), 'develop');
    expect(prBase('main'), 'main');
    expect(prBase(null), 'main');
    expect(prBase('HEAD'), 'main');
  });

  test('ShipState를 읽고 모르는 값은 건너뛴다', () {
    final s = ShipState.parse({
      'branch': 'feat',
      'remote': 'origin',
      'pushed': true,
      'ahead': 2,
      'behind': 1,
      'operation': 'cherry_pick',
      'conflicts': ['a', 3, ''],
      'github': true,
      'changed': ['a', 'b'],
      'commits': [
        {'short_hash': 'abc1234', 'subject': 'feat: x'},
        {'subject': 'no hash'},
      ],
      'subject': 'feat: x',
    });
    expect((s.branch, s.remote, s.pushed, s.ahead, s.behind), ('feat', 'origin', true, 2, 1));
    expect(s.operation, ShipOperation.cherryPick);
    expect(s.conflicts, ['a']);
    expect(s.changed, ['a', 'b']);
    expect(s.commits.single.shortHash, 'abc1234');
    expect(s.subject, 'feat: x');
    final empty = ShipState.parse('nope');
    expect((empty.branch, empty.operation), (null, null));
    expect(empty.changed, isEmpty);
  });
}
