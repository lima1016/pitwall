// 리더 계획 카드 (DESIGN.md 4.9): 작업 번호·제목·`← 의존`·담당 그림·"새로".
// 제안 중이면 [시작]·[취소] + 짧은 안내, 시작했으면 `시작함`. 카드 틀([TeamCardFrame])은 질문 카드도 쓴다.
// 테마 컨셉: 그랑프리는 작업 번호판, 낙서장은 살짝 기운 종이 + 테이프, 숲은 둥근 돌, 파노라마는 반투명 유리.

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../api/team_types.dart';
import '../i18n/strings.dart';
import '../theme/tokens.dart';
import 'common.dart' show ButtonKind, PwButton;
import 'team_face.dart';

/// 목업의 카드 최대 폭.
const _maxCard = 560.0;

/// 계획·질문 카드의 틀. [tilt]는 낙서장에서만 쓰는 기울기(도).
class TeamCardFrame extends StatelessWidget {
  const TeamCardFrame({super.key, required this.child, this.border, this.tilt = -.6});
  final Widget child;

  /// 테두리 색. 없으면 진한 선.
  final Color? border;
  final double tilt;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final glass = p.panorama != null;
    final sketch = p.look == Look.sketchbook;
    final radius = p.look == Look.forest ? 18.0 : R.md;
    Widget card = Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: glass ? p.surface.withValues(alpha: .55) : (sketch ? p.cardFill : p.surface2),
        border: Border.all(color: border ?? (glass ? p.line : p.lineStrong)),
        borderRadius: BorderRadius.circular(radius),
      ),
      child: child,
    );
    if (sketch) {
      // 테이프로 붙인 종이: 위 가운데 반투명 띠.
      card = Transform.rotate(
        angle: tilt * math.pi / 180,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            card,
            Positioned(
              top: -7,
              left: 0,
              right: 0,
              child: Align(
                alignment: const Alignment(-.1, 0),
                child: Transform.rotate(
                  angle: -3 * math.pi / 180,
                  child: SizedBox(width: 56, height: 14, child: ColoredBox(color: p.brand.withValues(alpha: .45))),
                ),
              ),
            ),
          ],
        ),
      );
    }
    return Padding(
      padding: EdgeInsets.only(top: sketch ? 8 : 4),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: _maxCard),
        child: card,
      ),
    );
  }
}

/// 작업 번호. 그랑프리는 기울인 굵은 글씨의 번호판(강조색 바탕), 그 밖은 흐린 숫자.
class TaskNumber extends StatelessWidget {
  const TaskNumber(this.id, {super.key});
  final int id;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    if (p.racing) {
      return Container(
        constraints: const BoxConstraints(minWidth: 22),
        height: 17,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        alignment: Alignment.center,
        decoration: BoxDecoration(color: p.accent, borderRadius: BorderRadius.circular(2)),
        child: Text(
          '$id',
          style: F.text(size: 11.5, weight: 700, color: p.onBrand, height: 1).copyWith(fontStyle: FontStyle.italic),
        ),
      );
    }
    final style = p.look == Look.sketchbook ? F.text(size: 13, color: p.faint) : F.code(size: 11.5, color: p.faint);
    return Text('$id', style: style);
  }
}

class TeamPlanCard extends StatelessWidget {
  const TeamPlanCard({
    super.key,
    required this.plan,
    required this.faceOf,
    this.busy = false,
    this.onStart,
    this.onCancel,
  });
  final TeamPlan plan;

  /// 팀원 이름의 그림 번호 (새 팀원은 계획에 적힌 그림이 먼저).
  final int Function(String name) faceOf;
  final bool busy;
  final Future<void> Function()? onStart;
  final Future<void> Function()? onCancel;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final fresh = {for (final m in plan.newMembers) m.name: m};
    final hint = F.text(size: 12, color: p.faint);
    return TeamCardFrame(
      key: const ValueKey('team-plan-card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text.rich(
            TextSpan(
              children: [
                TextSpan(text: L.teamPlanTasks(plan.tasks.length)),
                if (plan.newMembers.isNotEmpty && !plan.started)
                  TextSpan(text: '  ${L.teamPlanNewMembers(plan.newMembers.length)}', style: hint),
              ],
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: F.text(size: 13, weight: 600, color: p.fg),
          ),
          const SizedBox(height: 6),
          for (final (i, t) in plan.tasks.indexed)
            _TaskRow(
              task: t,
              first: i == 0,
              face: fresh[t.assignee]?.face ?? faceOf(t.assignee),
              fresh: !plan.started && fresh.containsKey(t.assignee),
            ),
          const SizedBox(height: S.s2),
          if (plan.started)
            Text(L.teamPlanStarted, style: hint)
          else
            Wrap(
              spacing: S.s2,
              runSpacing: S.s1,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                PwButton(
                  key: const ValueKey('team-plan-start'),
                  label: L.teamPlanStart,
                  onPressed: busy || onStart == null ? null : () => onStart!(),
                ),
                PwButton(
                  key: const ValueKey('team-plan-cancel'),
                  label: L.teamPlanCancel,
                  kind: ButtonKind.secondary,
                  onPressed: busy || onCancel == null ? null : () => onCancel!(),
                ),
                Text(L.teamPlanHint, style: hint),
              ],
            ),
        ],
      ),
    );
  }
}

class _TaskRow extends StatelessWidget {
  const _TaskRow({required this.task, required this.first, required this.face, required this.fresh});
  final TeamTask task;
  final bool first;
  final int face;
  final bool fresh;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final small = F.text(size: 11.5, color: p.faint);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 5),
      decoration: BoxDecoration(
        border: first ? null : Border(top: BorderSide(color: p.line)),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 26,
            child: Align(alignment: Alignment.centerLeft, child: TaskNumber(task.id)),
          ),
          const SizedBox(width: S.s2),
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(text: task.title),
                  if (task.deps.isNotEmpty) TextSpan(text: '  ← ${task.deps.join(', ')}', style: small),
                ],
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: F.text(size: 12.5, color: p.fg),
            ),
          ),
          const SizedBox(width: S.s2),
          TeamFace(face, size: 16),
          const SizedBox(width: 5),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 110),
            child: Text(
              task.assignee,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: F.text(size: 12, color: p.fg2),
            ),
          ),
          if (fresh) ...[
            const SizedBox(width: 5),
            Text(
              L.teamPlanNew,
              style: F
                  .text(size: 10.5, weight: p.racing ? 600 : 400, color: p.ok)
                  .copyWith(fontStyle: p.racing ? FontStyle.italic : null),
            ),
          ],
        ],
      ),
    );
  }
}
