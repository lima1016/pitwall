// 사이드바 트리의 줄:
// 프로젝트 줄 맨 앞 펼침 꺾쇠, 펼친 프로젝트 아래 세션 줄과 "끝난 N개" 줄, 세로 안내선.
// 줄을 누르는 동작(세션 열기, 바로 시작)은 사이드바가 컨트롤러에 잇는다. 여기서는 그리기만 한다.

import 'package:flutter/services.dart' show LengthLimitingTextInputFormatter, LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../i18n/strings.dart';
import '../theme/project_color.dart';
import '../theme/tokens.dart';
import 'common.dart' show StatusGlyph;
import 'dashed.dart';
import 'dialog_kit.dart' show PwPressable;
import 'session_card.dart' show shownReply;
import 'turn_chip.dart';
import 'context_menu.dart';
import 'slop_draggable.dart';

/// 메인 폴더 표시: 테두리만 있는 작은 알약 글자 (worktree 패널 메인 폴더 줄). 사이드바 세션 줄은 집 아이콘.
class MainFolderBadge extends StatelessWidget {
  const MainFolderBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(R.pill),
        border: Border.all(color: p.line),
      ),
      child: Text(L.mainBadge, maxLines: 1, style: F.text(size: 10, color: p.muted)),
    );
  }
}

/// 세션 줄의 들여쓰기 (꺾쇠 가운데에 안내선이 오게).
const _indent = 15.0;

/// 프로젝트 줄 맨 앞 꺾쇠. 누르면 이동 없이 펼침/접힘만 바꾼다. 펼치면 90° 돈다.
class TreeChevron extends StatelessWidget {
  const TreeChevron({
    super.key,
    required this.expanded,
    required this.label,
    required this.onPressed,
    this.active = false,
  });
  final bool expanded;
  final String label;
  final VoidCallback onPressed;

  /// 줄이 골라져 있으면 accent.
  final bool active;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Tooltip(
      message: label,
      waitDuration: const Duration(milliseconds: 600),
      child: PwPressable(
        onPressed: onPressed,
        semanticLabel: label,
        radius: R.xs,
        hoverColor: p.fillHover,
        child: SizedBox(
          width: 18,
          height: 18,
          child: AnimatedRotation(
            turns: expanded ? 0.25 : 0,
            duration: const Duration(milliseconds: 140),
            curve: Curves.easeOut,
            child: Icon(Icons.chevron_right_rounded, size: 16, color: active ? p.accent : p.faint),
          ),
        ),
      ),
    );
  }
}

/// 프로젝트 색 둥근 사각 아이콘(이름 첫 글자). 바탕은 그 색 알파 [projectTintAlpha].
class ProjectAvatar extends StatelessWidget {
  const ProjectAvatar({super.key, required this.projectId, required this.name, this.size = 20});
  final String projectId;
  final String name;
  final double size;

  @override
  Widget build(BuildContext context) {
    final c = projectColor(context.pal, projectId);
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: c.withValues(alpha: projectTintAlpha(context.pal)),
          borderRadius: BorderRadius.circular(size * 0.3),
        ),
        child: Text(
          projectInitial(name),
          style: F.text(size: size * 0.55, weight: 650, color: c).copyWith(height: 1),
        ),
      ),
    );
  }
}

/// 세션 줄 왼쪽의 세로 안내선(1.5px, 프로젝트 색) + 들여쓰기. 트리 줄이 쓴다.
class SidebarGuide extends StatelessWidget {
  const SidebarGuide({super.key, required this.child, required this.color, this.inset = 0});
  final Widget child;
  final Color color;

  /// 세션 그룹 안 줄: 안내선은 프로젝트 자리에 두고 내용만 이만큼 더 들인다.
  /// 0보다 크면 그룹 폴더 꺾쇠 아래에 흐린 1px 선을 하나 더 긋는다.
  final double inset;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: _indent),
      child: Stack(
        children: [
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            child: Container(width: 1.5, color: color),
          ),
          if (inset > 0)
            Positioned(
              left: 6 + S.s2 + 5.5,
              top: 0,
              bottom: 0,
              child: Container(width: 1, color: context.pal.line),
            ),
          Padding(padding: EdgeInsets.only(left: 6 + inset), child: child),
        ],
      ),
    );
  }
}

/// 프로젝트 트리 끝의 "끝난 N개" 줄 (DESIGN.md 2026-12-01). 누르면 끝난 세션 줄을 펴고 접는다.
class SidebarEndedToggle extends StatelessWidget {
  const SidebarEndedToggle({
    super.key,
    required this.count,
    required this.expanded,
    required this.onPressed,
    required this.guideColor,
  });
  final int count;
  final bool expanded;
  final VoidCallback onPressed;

  /// 안내선 색 (프로젝트 색).
  final Color guideColor;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Padding(
      padding: const EdgeInsets.only(bottom: 1),
      child: SidebarGuide(
        color: guideColor,
        child: PwPressable(
          onPressed: onPressed,
          semanticLabel: L.treeEnded(count),
          padding: const EdgeInsets.fromLTRB(S.s2, 4, 6, 4),
          child: Row(
            children: [
              SizedBox(
                width: 12,
                child: AnimatedRotation(
                  turns: expanded ? 0.25 : 0,
                  duration: const Duration(milliseconds: 140),
                  child: Icon(Icons.chevron_right_rounded, size: 12, color: p.faint),
                ),
              ),
              const SizedBox(width: S.s2 - 1),
              Expanded(
                child: Text(
                  L.treeEnded(count),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: F.text(size: 11.5, color: p.muted),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 펼친 프로젝트 아래 세션 한 줄: 상태 점, 이름(브랜치가 있으면 브랜치), 대기면 hot pill 상태 글자.
/// 그 밖의 상태 이름은 툴팁·접근성 이름에 있다 (2026-12-02).
class SidebarSessionRow extends StatelessWidget {
  const SidebarSessionRow({
    super.key,
    required this.session,
    required this.selected,
    required this.onTap,
    this.open = false,
    this.unseen = false,
    this.fresh = false,
    required this.tint,
    this.inset = 0,
    this.mainFolder = false,
    this.worktree = false,
    this.activity,
  });
  final Session session;

  /// 이름 뒤 흐린 짧은 글자 (팀원 줄의 `current_activity`). 없으면 그리지 않는다.
  final String? activity;

  /// 메인 폴더(프로젝트 경로)에서 도는 세션: 툴팁에 "메인" (2026-12-07). 이름은 서버가 붙인 서킷 이름.
  final bool mainFolder;

  /// 메인 폴더 밖(worktree)에서 도는 세션: 줄 끝에 갈래 아이콘, 툴팁에 "worktree" (2026-12-08). 메인이 기본이라 드문 쪽에만 단다.
  final bool worktree;

  /// 그룹 안 세션이면 한 단계 들인다 ([SidebarGuide.inset]).
  final double inset;

  /// 프로젝트 : 안내선(알파 0.45), 지금 세션의 강조선과 배경(알파 0.14).
  final Color tint;

  /// 끝났는데 아직 열어 보지 않았: 줄 끝에 점.
  final bool unseen;

  /// 시작했지만 아직 열어 보지 않은 새 세션.
  final bool fresh;

  /// 지금 크게 보는 세션 (분할이면 활성 칸).
  final bool selected;

  /// 분할의 다른 칸에 열려 있다.
  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final s = session;
    final waiting = s.status.isWaiting;
    final finished = s.status.isFinished;
    // 탭과 같은 이름 (DESIGN.md 8장). 브랜치를 그대로 보일 때만 코드 글꼴.
    final label = s.name;
    final isBranch = s.customName == null && label == s.branch;
    final rowBg = Color.alphaBlend(
      p.look == Look.basic ? p.sidebarSelection : tint.withValues(alpha: 0.14),
      p.panel,
    );
    // 끝났는데 안 본 세션: 뒤 점 대신 진한 이름(안 읽은 편지처럼).
    final nameColor = selected || unseen ? p.fg : (open ? p.fg2 : (finished ? p.muted : p.fg2));
    final nameWeight = selected || unseen ? 590.0 : 400.0;

    Widget pill(String text, Color color, Color bg, {Key? key}) => Container(
      key: key,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(R.pill),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Text(text, style: F.text(size: 10.5, weight: 590, color: color)),
    );
    // 2026-12-02: 상태 글자는 대기 pill만. 2026-12-12: 안 본 완료도 "새 답변" pill(진한 이름만으로는 안 보였다).
    final Widget? status = waiting
        ? pill(L.navStatus(s.status), p.status(s.status), s.status == Status.needsInput ? p.questionBg : p.hotBg)
        : unseen
        ? Tooltip(
            message: L.unseenDone,
            child: pill(L.unseenChip, p.ready, p.readyBg, key: ValueKey('unseen-chip-${s.key}')),
          )
        : fresh
        ? Tooltip(
            message: L.unseenNew,
            child: pill(L.unseenNewChip, p.ready, p.readyBg, key: ValueKey('unseen-new-chip-${s.key}')),
          )
        : null;

    Widget row = PwPressable(
      onPressed: onTap,
      selected: selected,
      semanticLabel: '${s.name}, ${L.status(s.status)}',
      color: selected ? rowBg : const Color(0x00000000),
      padding: const EdgeInsets.fromLTRB(S.s2, 5, 6, 5),
      child: _withTurn(
        s,
        Row(
        children: [
          // 대기면 옅은 고리로 한 번 더 눈에 띄게.
          Container(
            width: 12,
            height: 12,
            alignment: Alignment.center,
            decoration: waiting ? BoxDecoration(shape: BoxShape.circle, color: p.hot.withValues(alpha: 0.18)) : null,
            child: StatusGlyph(s.status, size: 10),
          ),
          const SizedBox(width: S.s2 - 1),
          Expanded(
            flex: 3,
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: isBranch
                  ? F.code(size: 11.5, color: nameColor).copyWith(fontWeight: selected || unseen ? FontWeight.w600 : null)
                  : F.text(size: 12.5, weight: nameWeight, color: nameColor),
            ),
          ),
          if (activity case final a? when a.isNotEmpty && status == null) ...[
            const SizedBox(width: S.s1 + 2),
            Flexible(
              flex: 2,
              child: Text(
                a,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style: F.text(size: 11, color: p.faint),
              ),
            ),
          ],
          if (status != null) ...[const SizedBox(width: S.s1 + 2), status],
          // 대기 pill이 있으면 자리가 모자라 아이콘은 뺀다(툴팁에는 남는다).
          if (worktree && status == null) ...[
            const SizedBox(width: S.s1 + 2),
            Icon(Icons.call_split, size: 12, color: p.muted, semanticLabel: L.worktreeBadge),
          ],
        ],
      ),
      ),
    );
    // 지금 세션: 왼쪽 프로젝트 색 선 (프로젝트 줄 강조와 같은 모양).
    row = Stack(
      children: [
        row,
        if (selected)
          Positioned(
            left: 0,
            top: 5,
            bottom: 5,
            child: Container(
              width: 2,
              decoration: BoxDecoration(color: tint, borderRadius: BorderRadius.circular(1)),
            ),
          ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 1),
      child: SidebarGuide(
        color: tint.withValues(alpha: 0.45),
        inset: inset,
        child: Tooltip(
          message: [
            [s.name, L.status(s.status), if (mainFolder) L.mainBadge, if (worktree) L.worktreeBadge].join(' · '),
            ?shownReply(s),
          ].join('\n'),
          waitDuration: const Duration(milliseconds: 500),
          child: row,
        ),
      ),
    );
  }
}

/// 차례 요약이 있으면 이름 아래에 칩 줄을 하나 더 둔다 (DESIGN.md 4.10). 없으면 한 줄 그대로.
Widget _withTurn(Session s, Widget row) {
  final turn = s.turn;
  if (turn == null) return row;
  return Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      row,
      Padding(
        // 상태 점(12) + 간격 뒤, 이름과 같은 자리에서 시작한다.
        padding: const EdgeInsets.only(left: 12 + S.s2 - 1, top: 2),
        child: TurnChip(key: ValueKey('sidebar-turn-${s.key}'), summary: turn),
      ),
    ],
  );
}

/// 사이드바에서 끄는 세션. 크게 보기 칸의 탭 끌기(`Session`)와 섞이지 않게 따로 감싼다.
class SidebarSessionDrag {
  const SidebarSessionDrag(this.session);
  final Session session;
}

/// 사이드바에서 끄는 세션 그룹. 같은 프로젝트 안에서만 놓인다.
class SidebarGroupDrag {
  const SidebarGroupDrag(this.projectId, this.groupId);
  final String projectId;
  final String groupId;
}

/// 그룹 안 세션 줄의 들임.
const groupInset = 12.0;

/// 그룹 폴더 : 꺾쇠 + 폴더 아이콘 + 이름 + 살아 있는 세션 수.
/// [editing]이면 이름 자리가 입력칸이 된다(새 그룹 줄도 같은 위젯). 오른쪽 클릭 메뉴는 [menu],
/// [drag]가 있으면 끌어서 그룹 순서를 바꾼다.
class SidebarGroupHeader extends StatelessWidget {
  const SidebarGroupHeader({
    super.key,
    required this.label,
    required this.live,
    required this.guideColor,
    this.expanded = true,
    this.onToggle,
    this.menu = const [],
    this.drag,
    this.editing = false,
    this.onSubmitName,
    this.onCancelEdit,
    this.icon,
    this.trailing,
    this.onOpen,
    this.selected = false,
    this.accent = false,
  });
  final String label;
  final int live;

  /// 팀 줄: 옅은 브랜드색 바탕과 왼쪽 막대로 세션 줄과 갈린다.
  final bool accent;

  /// 있으면 줄 누르기 = 열기(팀 채널), 화살표 칸만 [onToggle].
  final VoidCallback? onOpen;

  /// 사이드바 선택 줄 배경 (지금 가운데에 보이는 팀).
  final bool selected;

  /// 폴더 아이콘 대신 (팀 줄의 팀 표시).
  final Widget? icon;

  /// 살아 있는 수 대신 오른쪽 끝에 (팀 줄의 안 읽은 수 배지).
  final Widget? trailing;
  final Color guideColor;
  final bool expanded;
  final VoidCallback? onToggle;
  final List<Widget> menu;
  final SidebarGroupDrag? drag;
  final bool editing;

  /// 입력칸에서 Enter 또는 다른 곳을 눌렀을 때 (앞뒤 공백을 자른 이름, 비었으면 [onCancelEdit]).
  final ValueChanged<String>? onSubmitName;
  final VoidCallback? onCancelEdit;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final name = editing
        ? GroupNameField(
            key: const ValueKey('group-name-field'),
            initial: label,
            onSubmit: (v) => onSubmitName?.call(v),
            onCancel: () => onCancelEdit?.call(),
          )
        : Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: F.text(size: 12.5, weight: 590, color: p.fg2),
          );
    Widget arrow = SizedBox(
      width: 12,
      child: AnimatedRotation(
        turns: expanded ? 0.25 : 0,
        duration: const Duration(milliseconds: 140),
        child: Icon(Icons.chevron_right_rounded, size: 12, color: p.faint),
      ),
    );
    if (onOpen != null && !editing) {
      // 줄 누르기는 열기: 화살표 칸만 접고 편다.
      arrow = MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: onToggle, child: arrow),
      );
    }
    final content = Row(
      children: [
        arrow,
        const SizedBox(width: 4),
        icon ?? Icon(expanded ? Icons.folder_open_outlined : Icons.folder_outlined, size: 14, color: p.muted),
        const SizedBox(width: S.s2 - 2),
        Expanded(child: name),
        if (!editing && trailing != null) ...[const SizedBox(width: S.s1), trailing!, const SizedBox(width: 2)],
        if (!editing && trailing == null && live > 0) ...[
          const SizedBox(width: S.s1),
          Text(
            '$live',
            style: F.text(size: 11, color: p.faint).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
          ),
          const SizedBox(width: 2),
        ],
      ],
    );
    Widget row = editing
        ? Padding(padding: const EdgeInsets.fromLTRB(S.s2, 3, 6, 3), child: content)
        : PwPressable(
            onPressed: onOpen ?? onToggle,
            semanticLabel: label,
            selected: selected,
            color: selected ? Color.alphaBlend(p.sidebarSelection, p.panel) : const Color(0x00000000),
            padding: const EdgeInsets.fromLTRB(S.s2, 5, 6, 5),
            child: content,
          );
    if (accent) row = _teamAccent(p, row);
    final d = drag;
    if (d != null && !editing) {
      row = SlopDraggable<SidebarGroupDrag>(
        data: d,
        dragAnchorStrategy: pointerDragAnchorStrategy,
        feedback: dragChip(context, label, icon: Icons.folder_outlined),
        childWhenDragging: Opacity(opacity: 0.4, child: row),
        child: row,
      );
    }
    if (!editing) row = ContextMenuRegion(minWidth: 160, menuChildren: menu, child: row);
    return Padding(
      padding: const EdgeInsets.only(bottom: 1),
      child: SidebarGuide(color: guideColor, child: row),
    );
  }
}

/// 팀 줄 강조. 기본은 옅은 바탕 + 왼쪽 막대, 그랑프리는 피트 레인처럼 옅어지는 바탕 + 굵은 막대,
/// 낙서장은 연필 점선 막대, 숲은 막대 없는 둥근 돌 바탕, 파노라마는 별빛처럼 은은하게 빛난다.
Widget _teamAccent(Palette p, Widget row) {
  const key = ValueKey('team-head-accent');
  if (p.panorama != null) {
    return DecoratedBox(
      key: key,
      decoration: BoxDecoration(
        color: p.accent.withValues(alpha: .1),
        border: Border(left: BorderSide(color: p.accent, width: 2)),
        boxShadow: [BoxShadow(color: p.accent.withValues(alpha: .18), blurRadius: 8)],
      ),
      child: row,
    );
  }
  switch (p.look) {
    case Look.grandPrix:
      return DecoratedBox(
        key: key,
        decoration: BoxDecoration(
          gradient: LinearGradient(colors: [p.brand.withValues(alpha: .2), p.brand.withValues(alpha: 0)]),
          border: Border(left: BorderSide(color: p.brand, width: 3)),
        ),
        child: row,
      );
    case Look.sketchbook:
      return CustomPaint(
        foregroundPainter: DashedLeftLine(color: p.brand),
        child: DecoratedBox(
          key: key,
          decoration: BoxDecoration(color: p.brand.withValues(alpha: .08)),
          child: row,
        ),
      );
    case Look.forest:
      return DecoratedBox(
        key: key,
        decoration: BoxDecoration(color: p.brand.withValues(alpha: .14), borderRadius: BorderRadius.circular(R.pill)),
        child: row,
      );
    default:
      return DecoratedBox(
        key: key,
        decoration: BoxDecoration(
          color: p.brand.withValues(alpha: .1),
          border: Border(left: BorderSide(color: p.brand, width: 2)),
        ),
        child: row,
      );
  }
}

/// 끄는 동안 포인터 옆에 보이는 작은 이름표 (세션·그룹 끌기).
Widget dragChip(BuildContext context, String label, {IconData? icon}) {
  final p = context.pal;
  return Material(
    color: p.surface,
    elevation: 6,
    shadowColor: const Color(0x40000000),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(R.sm), side: BorderSide(color: p.line)),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[Icon(icon, size: 13, color: p.muted), const SizedBox(width: 6)],
          Text(label, style: F.text(size: 12, color: p.fg)),
        ],
      ),
    ),
  );
}

/// 줄 안 그룹 이름 입력칸. Enter·다른 곳 누르기 = [onSubmit],
/// Esc = [onCancel], 비었으면 [onCancel]. 40자(글자 수)에서 더 입력되지 않는다.
class GroupNameField extends StatefulWidget {
  const GroupNameField({super.key, required this.initial, required this.onSubmit, required this.onCancel});
  final String initial;
  final ValueChanged<String> onSubmit;
  final VoidCallback onCancel;

  @override
  State<GroupNameField> createState() => _GroupNameFieldState();
}

class _GroupNameFieldState extends State<GroupNameField> {
  late final _text = TextEditingController(text: widget.initial)
    ..selection = TextSelection(baseOffset: 0, extentOffset: widget.initial.length);
  final _focus = FocusNode();
  bool _done = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus) _finish(submit: true);
    });
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _finish({required bool submit}) {
    if (_done) return;
    _done = true;
    final name = _text.text.trim();
    if (submit && name.isNotEmpty) {
      widget.onSubmit(name);
    } else {
      widget.onCancel();
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      height: 22,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      alignment: Alignment.centerLeft,
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(R.xs),
        border: Border.all(color: p.accent),
      ),
      child: CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): () => _finish(submit: false)},
        child: TextField(
          controller: _text,
          focusNode: _focus,
          autofocus: true,
          maxLines: 1,
          cursorColor: p.accent,
          cursorHeight: 14,
          style: F.text(size: 12.5, color: p.fg),
          inputFormatters: [LengthLimitingTextInputFormatter(groupNameMaxChars)],
          decoration: const InputDecoration.collapsed(hintText: ''),
          onSubmitted: (_) => _finish(submit: true),
        ),
      ),
    );
  }
}

/// 서버와 같은 그룹 이름 글자 수 상한 (`pitwall-core` `GROUP_NAME_MAX_CHARS`).
const groupNameMaxChars = 40;

/// 세션·그룹을 놓는 자리. 그룹 폴더 하나(줄 + 그 세션들)나
/// 그룹 없는 세션 묶음 하나를 감싼다. 세션을 놓으면 [onDropSession](accent 테두리), 그룹을 놓으면 위·아래 절반에
/// 따라 [onDropGroup](놓일 쪽에 2px accent 선). [groupId]가 null이면 그룹 없는 묶음이라 그룹은 받지 않는다.
class SidebarDropZone extends StatefulWidget {
  const SidebarDropZone({
    super.key,
    required this.projectId,
    required this.groupId,
    required this.onDropSession,
    required this.child,
    this.onDropGroup,
  });
  final String projectId;
  final String? groupId;
  final void Function(Session s) onDropSession;
  final void Function(String groupId, {required bool after})? onDropGroup;
  final Widget child;

  @override
  State<SidebarDropZone> createState() => _SidebarDropZoneState();
}

class _SidebarDropZoneState extends State<SidebarDropZone> {
  bool _after = false;

  bool _accepts(Object? data) => switch (data) {
    SidebarSessionDrag(:final session) => session.projectId == widget.projectId && session.group != widget.groupId,
    SidebarGroupDrag(:final projectId, :final groupId) =>
      widget.onDropGroup != null && projectId == widget.projectId && groupId != widget.groupId,
    _ => false,
  };

  void _track(Offset global) {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final after = box.globalToLocal(global).dy > box.size.height / 2;
    if (after != _after) setState(() => _after = after);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return DragTarget<Object>(
      onWillAcceptWithDetails: (d) => _accepts(d.data),
      onMove: (d) {
        if (d.data is SidebarGroupDrag) _track(d.offset);
      },
      onAcceptWithDetails: (d) {
        switch (d.data) {
          case SidebarSessionDrag(:final session):
            widget.onDropSession(session);
          case SidebarGroupDrag(:final groupId):
            _track(d.offset);
            widget.onDropGroup?.call(groupId, after: _after);
        }
      },
      builder: (context, candidates, _) {
        final data = candidates.firstOrNull;
        // 테두리는 위에 그려 줄 높이를 바꾸지 않는다. 위젯 구조는 늘 같게 둔다(바뀌면 끌기가 끊긴다).
        return DecoratedBox(
          decoration: BoxDecoration(
            color: data is SidebarSessionDrag ? p.accent.withValues(alpha: 0.10) : null,
            borderRadius: BorderRadius.circular(R.sm),
          ),
          position: DecorationPosition.background,
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: switch (data) {
              SidebarSessionDrag() => BoxDecoration(
                borderRadius: BorderRadius.circular(R.sm),
                border: Border.all(color: p.accent),
              ),
              SidebarGroupDrag() => BoxDecoration(
                border: _after
                    ? Border(bottom: BorderSide(color: p.accent, width: 2))
                    : Border(top: BorderSide(color: p.accent, width: 2)),
              ),
              _ => const BoxDecoration(),
            },
            child: widget.child,
          ),
        );
      },
    );
  }
}
