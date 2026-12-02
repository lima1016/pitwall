// 사이드바 트리의 줄들 (DESIGN.md 8.1 "사이드바 트리와 프로젝트 = 터미널"):
// 프로젝트 줄 맨 앞 펼침 꺾쇠, 펼친 프로젝트 아래 세션 줄, 세션이 없을 때 "세션 없음 · ▶ 시작" 줄.
// 줄을 누르는 동작(세션 열기, 바로 시작)은 사이드바가 컨트롤러에 잇는다. 여기서는 그리기만 한다.

import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../theme/project_color.dart';
import '../theme/tokens.dart';
import 'common.dart' show UnseenDot;
import 'context_chip.dart';
import 'dialog_kit.dart' show PwPressable;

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

/// 프로젝트 색 둥근 사각 아이콘(이름 첫 글자, DESIGN.md 8.1 "사이드바 개편"). 바탕은 그 색 알파 [projectTintAlpha].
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
          color: c.withValues(alpha: projectTintAlpha),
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

/// 세션 줄 왼쪽의 세로 안내선 + 들여쓰기. [color]가 있으면 1.5px 그 색(프로젝트 색), 없으면 옅은 1px `line`.
class _Guide extends StatelessWidget {
  const _Guide({required this.child, this.color});
  final Widget child;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Padding(
      padding: const EdgeInsets.only(left: _indent),
      child: Stack(
        children: [
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            child: Container(width: color == null ? 1 : 1.5, color: color ?? p.line),
          ),
          Padding(padding: const EdgeInsets.only(left: 6), child: child),
        ],
      ),
    );
  }
}

/// 프로젝트 트리 끝의 "끝난 N개" 줄 (DESIGN.md 8.1 "끝난 세션 정리", 2026-12-01). 누르면 끝난 세션 줄을 펴고 접는다.
class SidebarEndedToggle extends StatelessWidget {
  const SidebarEndedToggle({
    super.key,
    required this.count,
    required this.expanded,
    required this.onPressed,
    this.guideColor,
  });
  final int count;
  final bool expanded;
  final VoidCallback onPressed;

  /// 안내선 색 (프로젝트 색). null이면 옅은 `line`.
  final Color? guideColor;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Padding(
      padding: const EdgeInsets.only(bottom: 1),
      child: _Guide(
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

/// 펼친 프로젝트 아래 세션 한 줄: 상태 점, 이름(브랜치가 있으면 브랜치), 짧은 상태 글자.
/// 대기 세션은 점에 hot 고리, 상태 글자는 hot pill로 눈에 띄게. 색만으로 구분하지 않게 글자를 같이 쓴다.
class SidebarSessionRow extends StatelessWidget {
  const SidebarSessionRow({
    super.key,
    required this.session,
    required this.selected,
    required this.onTap,
    this.open = false,
    this.unseen = false,
    this.controller,
    this.tint,
  });
  final Session session;

  /// 프로젝트 색 (DESIGN.md 8.1 "사이드바 개편"): 안내선(알파 0.45), 지금 세션의 강조선과 배경(알파 0.14).
  /// null이면 예전처럼 옅은 `line` 안내선과 `accent` 강조선.
  final Color? tint;

  /// 있으면 컨텍스트 칩이 사용률만 바뀐 갱신에도 다시 그린다 (사이드바는 활동만 바뀐 갱신에 다시 빌드하지 않는다).
  final BoardController? controller;

  /// 끝났는데 아직 열어 보지 않았다 (DESIGN.md 8.1 "완료 표시"): 상태 글자 앞에 점.
  final bool unseen;

  /// 지금 크게 보는 세션 (분할이면 활성 칸).
  final bool selected;

  /// 분할의 다른 칸에 열려 있다.
  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final s = session;
    final color = p.status(s.status);
    final waiting = s.status.isWaiting;
    final finished = s.status.isFinished;
    final branch = s.branch;
    final label = branch ?? s.name;
    final tint = this.tint;
    final rowBg = tint == null
        ? Color.alphaBlend(p.fillHover, p.panel)
        : Color.alphaBlend(tint.withValues(alpha: 0.14), p.panel);
    final nameColor = selected ? p.fg : (open ? p.fg2 : (finished ? p.muted : p.fg2));
    final nameWeight = selected ? 590.0 : 400.0;

    final status = waiting
        ? Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
            decoration: BoxDecoration(
              color: p.hotBg,
              borderRadius: BorderRadius.circular(R.pill),
              border: Border.all(color: p.hot.withValues(alpha: 0.4)),
            ),
            child: Text(L.navStatus(s.status), style: F.text(size: 10.5, weight: 590, color: p.hot)),
          )
        : Text(
            L.navStatus(s.status),
            style: F.text(size: 11, weight: 510, color: s.status == Status.failed ? p.bad : p.muted),
          );

    Widget row = PwPressable(
      onPressed: onTap,
      selected: selected,
      semanticLabel: '${s.name}, ${L.status(s.status)}',
      color: selected ? rowBg : const Color(0x00000000),
      padding: const EdgeInsets.fromLTRB(S.s2, 5, 6, 5),
      child: Row(
        children: [
          // 대기면 옅은 고리로 한 번 더 눈에 띄게.
          Container(
            width: 12,
            height: 12,
            alignment: Alignment.center,
            decoration: waiting ? BoxDecoration(shape: BoxShape.circle, color: p.hot.withValues(alpha: 0.18)) : null,
            child: finished && s.status != Status.failed
                ? Icon(Icons.check_rounded, size: 10, color: p.muted)
                : Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                  ),
          ),
          const SizedBox(width: S.s2 - 1),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: branch != null
                  ? F.code(size: 11.5, color: nameColor).copyWith(fontWeight: selected ? FontWeight.w600 : null)
                  : F.text(size: 12.5, weight: nameWeight, color: nameColor),
            ),
          ),
          const SizedBox(width: S.s1 + 2),
          if (unseen) ...[UnseenDot(key: ValueKey('unseen-tree-${s.key}')), const SizedBox(width: 5)],
          if (s.contextPercent != null) ...[ContextChip(session: s, controller: controller), const SizedBox(width: 5)],
          status,
        ],
      ),
    );
    // 지금 세션: 왼쪽 accent 선 (프로젝트 줄 강조와 같은 모양).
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
              decoration: BoxDecoration(color: tint ?? p.accent, borderRadius: BorderRadius.circular(1)),
            ),
          ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 1),
      child: _Guide(
        color: tint?.withValues(alpha: 0.45),
        child: Tooltip(
          message: '${s.name} · ${L.status(s.status)}',
          waitDuration: const Duration(milliseconds: 500),
          child: row,
        ),
      ),
    );
  }
}
