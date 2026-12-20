// 리더 계획 카드 (DESIGN.md 4.9): 작업 번호·제목·`← 의존`·담당 그림·"새로".
// 제안 중이면 [시작]·[취소] + 짧은 안내, 시작했으면 `시작함`. 카드 틀([TeamCardFrame])은 질문 카드도 쓴다.
// 테마 컨셉: 그랑프리는 작업 번호판, 낙서장은 살짝 기운 종이 + 테이프, 숲은 둥근 돌, 파노라마는 반투명 유리.

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../api/team_types.dart';
import '../i18n/strings.dart';
import '../theme/tokens.dart';
import 'common.dart' show ButtonKind, PwButton;
import 'dashed.dart';
import 'team_face.dart';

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
      child: card,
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

/// 계획마다 새 팀원 한도 (DESIGN.md 4.9).
const _maxNew = 6;

/// 계획 카드에서 고치는 중인 것(뺀·더한 팀원, 입력 칸). 카드가 메시지 목록과 고정 자리 사이를 옮겨 가도
/// 남게 채널이 들고 있는다. 카드가 없을 때 고친 계획과 다르면 버린다.
class TeamPlanDraft {
  TeamPlan? _plan;

  /// 뺀 새 팀원 이름.
  final dropped = <String>{};

  /// 사용자가 더한 팀원.
  final added = <NewMember>[];
  bool adding = false;
  final name = TextEditingController();
  final duty = TextEditingController();

  /// [plan]이 고치던 계획과 다르면(리더가 다시 냈다) 고친 것을 버린다.
  void follow(TeamPlan plan) {
    if (_plan == plan) return;
    _plan = plan;
    dropped.clear();
    added.clear();
    adding = false;
    name.clear();
    duty.clear();
  }

  void dispose() {
    name.dispose();
    duty.dispose();
  }
}

class TeamPlanCard extends StatefulWidget {
  const TeamPlanCard({
    super.key,
    required this.plan,
    this.draft,
    required this.faceOf,
    this.memberNames = const [],
    this.leaderName,
    this.busy = false,
    this.onStart,
    this.onCancel,
    this.onReplan,
  });
  final TeamPlan plan;

  /// 고치는 중인 것을 카드 밖에 둘 곳. 없으면 카드가 들고 있는다.
  final TeamPlanDraft? draft;

  /// 팀원 이름의 그림 번호 (새 팀원은 계획에 적힌 그림이 먼저).
  final int Function(String name) faceOf;

  /// 지금 팀원 이름. 새로 넣는 이름이 겹치지 않게 본다.
  final List<String> memberNames;

  /// 리더 이름. 그 담당 그림에 리더 표시를 붙인다.
  final String? leaderName;
  final bool busy;
  final Future<void> Function()? onStart;
  final Future<void> Function()? onCancel;

  /// 새 팀원을 고친 뒤 리더에게 다시 짜 달라고 보낸다. 리더가 없으면 null.
  final Future<void> Function(String text)? onReplan;

  @override
  State<TeamPlanCard> createState() => _TeamPlanCardState();
}

class _TeamPlanCardState extends State<TeamPlanCard> with AutomaticKeepAliveClientMixin {
  TeamPlanDraft? _own;
  TeamPlanDraft get _draft => widget.draft ?? (_own ??= TeamPlanDraft());
  Set<String> get _dropped => _draft.dropped;
  List<NewMember> get _added => _draft.added;
  bool get _adding => _draft.adding;
  set _adding(bool v) => _draft.adding = v;
  TextEditingController get _name => _draft.name;
  TextEditingController get _duty => _draft.duty;

  @override
  void initState() {
    super.initState();
    _draft.follow(widget.plan);
  }

  bool get _edited => _dropped.isNotEmpty || _added.isNotEmpty;

  /// 고친 것이 있으면 채팅을 올려 카드가 화면 밖으로 나가도 버리지 않는다.
  @override
  bool get wantKeepAlive => _edited || _adding;

  /// 서버의 계획마다 새 팀원 한도(6명)에 닿았다.
  bool get _full => widget.plan.newMembers.where((m) => !_dropped.contains(m.name)).length + _added.length >= _maxNew;

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    updateKeepAlive();
  }

  @override
  void didUpdateWidget(TeamPlanCard old) {
    super.didUpdateWidget(old);
    // 리더가 계획을 다시 냈다: 고친 것은 그 계획에 들어갔거나 버려졌다.
    if (old.plan != widget.plan || old.draft != widget.draft) {
      _draft.follow(widget.plan);
      updateKeepAlive();
    }
  }

  @override
  void dispose() {
    _own?.dispose();
    super.dispose();
  }

  /// 서버의 팀원 이름 규칙(1~40자, 쉼표·`all`·제어 문자 없음)과 팀 안 중복.
  bool _nameOk(String raw) {
    final name = raw.trim();
    if (name.isEmpty || name.characters.length > 40 || name.contains(',') || name == 'all') return false;
    if (name.runes.any((r) => r < 0x20 || r == 0x7f)) return false;
    final taken = {
      ...widget.memberNames,
      for (final m in widget.plan.newMembers) m.name,
      for (final m in _added) m.name,
    };
    return !taken.contains(name);
  }

  /// 팀이 쓰지 않는 그림 하나 (계획 그림·지금 팀원 그림 다음).
  int _freeFace() {
    final used = {
      for (final n in widget.memberNames) widget.faceOf(n),
      for (final m in widget.plan.newMembers) m.face ?? widget.faceOf(m.name),
      for (final m in _added) m.face ?? 0,
    };
    for (var f = 0; f < teamFaces; f++) {
      if (!used.contains(f)) return f;
    }
    return _added.length % teamFaces;
  }

  void _add() {
    if (!_nameOk(_name.text) || _full) return;
    final duty = _duty.text.trim();
    setState(() {
      _added.add(NewMember(name: _name.text.trim(), duty: duty.isEmpty ? null : duty, face: _freeFace()));
      _adding = false;
      _name.clear();
      _duty.clear();
    });
  }

  String _replanText() => L.teamReplanText(
    [
      for (final m in widget.plan.newMembers)
        if (_dropped.contains(m.name)) m.name,
    ],
    [for (final m in _added) m.duty == null ? m.name : '${m.name}(${m.duty})'],
  );

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final p = context.pal;
    final plan = widget.plan;
    final fresh = {for (final m in plan.newMembers) m.name: m};
    final hint = F.text(size: 12, color: p.faint);
    final editable = !plan.started;
    final replan = widget.onReplan;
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
              key: ValueKey('team-plan-task-${t.id}'),
              task: t,
              first: i == 0,
              face: fresh[t.assignee]?.face ?? widget.faceOf(t.assignee),
              fresh: !plan.started && fresh.containsKey(t.assignee),
              dropped: _dropped.contains(t.assignee),
              leader: t.assignee == widget.leaderName,
            ),
          if (editable) ...[
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.only(top: 8),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: p.line)),
              ),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(L.teamPlanNewLabel, style: F.text(size: 11.5, color: p.faint)),
                  for (final m in plan.newMembers)
                    _MemberChip(
                      name: m.name,
                      face: m.face ?? widget.faceOf(m.name),
                      dropped: _dropped.contains(m.name),
                      onTap: () => setState(() {
                        if (!_dropped.remove(m.name)) _dropped.add(m.name);
                      }),
                    ),
                  for (final m in _added)
                    _MemberChip(
                      name: m.duty == null ? m.name : '${m.name} · ${m.duty}',
                      keyName: m.name,
                      face: m.face ?? 0,
                      added: true,
                      onTap: () => setState(() => _added.remove(m)),
                    ),
                  if (!_adding && !_full) _AddChip(onTap: () => setState(() => _adding = true)),
                ],
              ),
            ),
            if (_adding) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  SizedBox(
                    width: 120,
                    child: TextField(
                      key: const ValueKey('team-plan-add-name'),
                      controller: _name,
                      autofocus: true,
                      maxLength: 40,
                      onChanged: (_) => setState(() {}),
                      onSubmitted: (_) => _add(),
                      decoration: InputDecoration(isDense: true, counterText: '', hintText: L.teamPlanAddName),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: TextField(
                      key: const ValueKey('team-plan-add-duty'),
                      controller: _duty,
                      maxLength: 500,
                      onSubmitted: (_) => _add(),
                      decoration: InputDecoration(isDense: true, counterText: '', hintText: L.teamPlanAddDuty),
                    ),
                  ),
                  const SizedBox(width: 6),
                  PwButton(
                    key: const ValueKey('team-plan-add-ok'),
                    label: L.teamPlanAddOk,
                    onPressed: _nameOk(_name.text) ? _add : null,
                  ),
                ],
              ),
            ],
          ],
          const SizedBox(height: S.s2),
          if (plan.started)
            Text(L.teamPlanStarted, style: hint)
          else
            Wrap(
              spacing: S.s2,
              runSpacing: S.s1,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (_edited)
                  PwButton(
                    key: const ValueKey('team-plan-replan'),
                    label: L.teamPlanReplan,
                    onPressed: widget.busy || replan == null ? null : () => replan(_replanText()),
                  )
                else
                  PwButton(
                    key: const ValueKey('team-plan-start'),
                    label: L.teamPlanStart,
                    onPressed: widget.busy || widget.onStart == null ? null : () => widget.onStart!(),
                  ),
                PwButton(
                  key: const ValueKey('team-plan-cancel'),
                  label: L.teamPlanCancel,
                  kind: ButtonKind.secondary,
                  onPressed: widget.busy || widget.onCancel == null ? null : () => widget.onCancel!(),
                ),
                Text(_edited ? L.teamPlanReplanHint : L.teamPlanHint, style: hint),
              ],
            ),
        ],
      ),
    );
  }
}

/// 새 팀원 칩: 그림·이름·×(뺀 것은 ↺). 테마마다 모양이 다르다
/// (그랑프리 기운 사각, 숲 둥근 돌, 낙서장 연필 점선, 파노라마 반투명, 그 밖 둥근 알약).
class _MemberChip extends StatelessWidget {
  const _MemberChip({
    required this.name,
    required this.face,
    required this.onTap,
    this.keyName,
    this.dropped = false,
    this.added = false,
  });
  final String name;
  final String? keyName;
  final int face;
  final bool dropped;
  final bool added;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final id = keyName ?? name;
    final border = added ? p.ok : (p.look == Look.sketchbook ? p.lineStrong : p.line);
    return _chipFrame(
      p,
      color: p.panorama != null ? p.surface.withValues(alpha: .5) : p.surface,
      line: border,
      padding: const EdgeInsets.fromLTRB(3, 2, 2, 2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Opacity(opacity: dropped ? .45 : 1, child: TeamFace(face, size: 16)),
          const SizedBox(width: 5),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 160),
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: F
                  .text(size: 12, color: dropped ? p.faint : p.fg2)
                  .copyWith(decoration: dropped ? TextDecoration.lineThrough : null),
            ),
          ),
          const SizedBox(width: 2),
          InkWell(
            key: ValueKey(dropped ? 'team-plan-undo-$id' : 'team-plan-drop-$id'),
            onTap: onTap,
            borderRadius: BorderRadius.circular(4),
            child: Padding(
              padding: const EdgeInsets.all(2),
              child: Icon(dropped ? Icons.undo_rounded : Icons.close_rounded, size: 13, color: p.faint),
            ),
          ),
        ],
      ),
    );
  }
}

/// 칩 모서리: 그랑프리 각진 판, 숲 둥근 돌, 그 밖 알약.
BorderRadius _chipRadius(Palette p) => switch (p.look) {
  Look.grandPrix => BorderRadius.circular(3),
  Look.forest => const BorderRadius.only(
    topLeft: Radius.circular(14),
    topRight: Radius.circular(11),
    bottomLeft: Radius.circular(12),
    bottomRight: Radius.circular(14),
  ),
  _ => BorderRadius.circular(R.pill),
};

/// 칩 테두리. 낙서장은 연필 점선(테두리 대신 그 위에 그린다).
Widget _chipFrame(Palette p, {required Color color, required Color line, required EdgeInsets padding, required Widget child}) {
  final radius = _chipRadius(p);
  final sketch = p.look == Look.sketchbook;
  Widget box = Container(
    padding: padding,
    decoration: BoxDecoration(
      color: color,
      border: sketch ? null : Border.all(color: line),
      borderRadius: radius,
    ),
    child: child,
  );
  if (sketch) box = CustomPaint(foregroundPainter: DashedBorder(color: line, radius: 12, width: 1.2), child: box);
  if (p.racing) box = Transform(transform: Matrix4.skewX(-.12), alignment: Alignment.center, child: box);
  return box;
}

class _AddChip extends StatelessWidget {
  const _AddChip({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return InkWell(
      key: const ValueKey('team-plan-add'),
      onTap: onTap,
      borderRadius: _chipRadius(p),
      child: _chipFrame(
        p,
        color: p.panorama != null ? p.surface.withValues(alpha: .35) : const Color(0x00000000),
        line: p.lineStrong,
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.add_rounded, size: 13, color: p.accent),
            const SizedBox(width: 3),
            Text(L.teamPlanAdd, style: F.text(size: 12, color: p.accent)),
          ],
        ),
      ),
    );
  }
}

class _TaskRow extends StatelessWidget {
  const _TaskRow({
    super.key,
    required this.task,
    required this.first,
    required this.face,
    required this.fresh,
    this.dropped = false,
    this.leader = false,
  });
  final TeamTask task;
  final bool first;
  final int face;
  final bool fresh;

  /// 담당 새 팀원을 뺐다: 줄을 긋는다.
  final bool dropped;
  final bool leader;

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
              style: F
                  .text(size: 12.5, color: dropped ? p.faint : p.fg)
                  .copyWith(decoration: dropped ? TextDecoration.lineThrough : null),
            ),
          ),
          const SizedBox(width: S.s2),
          TeamFace(face, size: 16, leader: leader),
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
