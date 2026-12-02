// 사이드바 "이어서 하기" (DESIGN.md 9장 M6.3 "앱 화면: 사이드바 '이어서 하기'", 목업 session-restore.html A).
// 펼친 프로젝트의 세션 줄 아래 머리줄 하나와, 펴면 이어서 할 세션 줄들. 누르는 동작은 사이드바가 컨트롤러에 잇는다.

import 'package:material_ui/material_ui.dart';

import '../api/restore_types.dart';
import '../i18n/strings.dart';
import '../theme/tokens.dart';
import 'dialog_kit.dart' show PwPressable;

/// 세션 줄(`SidebarSessionRow`)과 같은 들여쓰기와 옅은 세로 안내선.
class _Guide extends StatelessWidget {
  const _Guide({required this.child, this.color});
  final Widget child;

  /// 프로젝트 색 안내선 (1.5px). null이면 옅은 1px `line`.
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Padding(
      padding: const EdgeInsets.only(left: 15),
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

/// "↻ 이어서 하기 N ›" 머리줄. 누르면 아래 줄들을 펴고 접는다.
class ResumeGroupHeader extends StatelessWidget {
  const ResumeGroupHeader({
    super.key,
    required this.count,
    required this.open,
    required this.onToggle,
    this.guideColor,
  });
  final int count;
  final bool open;
  final VoidCallback onToggle;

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
          onPressed: onToggle,
          semanticLabel: '${L.resumeGroup} $count',
          padding: const EdgeInsets.fromLTRB(S.s2, 5, 6, 5),
          child: Row(
            children: [
              Icon(Icons.history, size: 13, color: p.accent),
              const SizedBox(width: S.s2 - 1),
              Expanded(
                child: Text(
                  L.resumeGroup,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: F.text(size: 12, weight: 550, color: p.accent),
                ),
              ),
              Container(
                constraints: const BoxConstraints(minWidth: 16),
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: p.accent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(R.pill),
                ),
                child: Text(
                  '$count',
                  textAlign: TextAlign.center,
                  style: F.text(size: 10.5, weight: 590, color: p.accent),
                ),
              ),
              const SizedBox(width: 2),
              AnimatedRotation(
                turns: open ? 0.25 : 0,
                duration: const Duration(milliseconds: 140),
                child: Icon(Icons.chevron_right_rounded, size: 15, color: p.faint),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 이어서 할 세션 한 줄: 브랜치(없으면 폴더 이름)와 마지막 활동 시각.
/// 마우스를 올리거나 키보드 포커스가 오면 시각 대신 [이어서] [×]. 보내는 중이면 진행 표시.
class ResumeRow extends StatefulWidget {
  const ResumeRow({
    super.key,
    required this.item,
    required this.now,
    required this.busy,
    required this.onResume,
    required this.onForget,
    this.guideColor,
  });
  final Resumable item;
  final DateTime now;
  final bool busy;
  final VoidCallback onResume;
  final VoidCallback onForget;

  /// 안내선 색 (프로젝트 색). null이면 옅은 `line`.
  final Color? guideColor;

  @override
  State<ResumeRow> createState() => _ResumeRowState();
}

class _ResumeRowState extends State<ResumeRow> {
  bool _hover = false;
  bool _focusWithin = false;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final r = widget.item;
    final id = r.sessionId;
    final active = _hover || _focusWithin || widget.busy;
    final last = r.lastAt;
    final ago = last == null ? '' : L.agoShort(widget.now.toUtc().difference(last));
    final rowBg = Color.alphaBlend(p.fillHover, p.panel);

    final go = widget.busy
        ? SizedBox(
            width: 20,
            height: 20,
            child: Center(
              child: SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(strokeWidth: 1.6, color: p.accent),
              ),
            ),
          )
        : PwPressable(
            key: ValueKey('resume-go-$id'),
            onPressed: widget.onResume,
            semanticLabel: '${L.resumeAction} ${r.label}',
            color: p.brand,
            hoverColor: p.accentHover,
            radius: R.xs,
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            child: Text(L.resumeAction, style: F.text(size: 11, weight: 600, color: p.onBrand)),
          );

    final row = Container(
      padding: const EdgeInsets.fromLTRB(S.s2 + 4, 4, 4, 4),
      decoration: BoxDecoration(
        color: _hover ? rowBg : const Color(0x00000000),
        borderRadius: BorderRadius.circular(R.sm),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              r.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: r.branch != null ? F.code(size: 11.5, color: p.muted) : F.text(size: 12, color: p.muted),
            ),
          ),
          const SizedBox(width: S.s1 + 2),
          // 시각과 버튼은 같은 자리. 버튼은 늘 만들어 두어 Tab으로도 닿는다.
          Stack(
            alignment: Alignment.centerRight,
            children: [
              AnimatedOpacity(
                key: ValueKey('resume-when-$id'),
                opacity: active ? 0 : 1,
                duration: const Duration(milliseconds: 120),
                child: Text(ago, style: F.text(size: 11, color: p.faint)),
              ),
              AnimatedOpacity(
                key: ValueKey('resume-acts-$id'),
                opacity: active ? 1 : 0,
                duration: const Duration(milliseconds: 120),
                child: IgnorePointer(
                  ignoring: !active || widget.busy,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      go,
                      const SizedBox(width: 2),
                      Tooltip(
                        message: L.resumeForgetTip,
                        waitDuration: const Duration(milliseconds: 400),
                        child: PwPressable(
                          key: ValueKey('resume-x-$id'),
                          onPressed: widget.busy ? null : widget.onForget,
                          semanticLabel: L.resumeForgetTip,
                          hoverColor: p.fillHover,
                          radius: R.xs,
                          child: SizedBox(width: 20, height: 20, child: Icon(Icons.close, size: 13, color: p.faint)),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: 1),
      child: _Guide(
        color: widget.guideColor,
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onFocusChange: (f) => setState(() => _focusWithin = f),
          child: MouseRegion(
            onEnter: (_) => setState(() => _hover = true),
            onExit: (_) => setState(() => _hover = false),
            child: Tooltip(
              message: '${r.workspace} · ${r.lastStatus}',
              waitDuration: const Duration(milliseconds: 600),
              child: KeyedSubtree(key: ValueKey('resume-row-$id'), child: row),
            ),
          ),
        ),
      ),
    );
  }
}
