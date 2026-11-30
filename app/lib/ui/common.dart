// 여러 화면이 같이 쓰는 작은 위젯: 상태 배지, 빈 상태, 버튼, 호버 표면.

import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../i18n/ko.dart';
import '../theme/tokens.dart';

/// 웹 `StatusBadge`: 투명 배경 + 글자색 35% 테두리, 점 + 라벨. 색만으로 구분하지 않는다.
class StatusBadge extends StatelessWidget {
  const StatusBadge(this.status, {super.key});
  final Status status;

  @override
  Widget build(BuildContext context) {
    final color = C.status(status);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(R.pill),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: S.s1 + 2),
          Text(
            Ko.status(status),
            style: F.text(size: 12, weight: status.isWaiting ? 590 : 510, color: color),
          ),
        ],
      ),
    );
  }
}

/// 웹 `EmptyState`: 흐린 아이콘(48px), 제목, 설명, 선택적 버튼을 가운데 정렬.
class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.icon, this.title, this.lines = const [], this.action});
  final IconData icon;
  final String? title;
  final List<String> lines;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.all(S.s4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 48, color: C.faint),
              if (title != null) ...[
                const SizedBox(height: S.s3),
                Text(title!, textAlign: TextAlign.center, style: F.text(size: 16, weight: 590)),
              ],
              for (final l in lines) ...[
                const SizedBox(height: S.s2),
                Text(l, textAlign: TextAlign.center, style: F.text(size: 13, color: C.muted, height: 1.5)),
              ],
              if (action != null) ...[const SizedBox(height: S.s4), action!],
            ],
          ),
        ),
      ),
    );
  }
}

/// 마우스를 올리면 배경이 한 단계 밝아지는 누를 수 있는 표면.
class HoverSurface extends StatefulWidget {
  const HoverSurface({
    super.key,
    required this.child,
    this.onTap,
    this.color = C.fill,
    this.hoverColor = C.fillHover,
    this.borderColor = C.line,
    this.radius = R.md,
    this.padding = EdgeInsets.zero,
  });
  final Widget child;
  final VoidCallback? onTap;
  final Color color;
  final Color hoverColor;
  final Color? borderColor;
  final double radius;
  final EdgeInsets padding;

  @override
  State<HoverSurface> createState() => _HoverSurfaceState();
}

class _HoverSurfaceState extends State<HoverSurface> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final tappable = widget.onTap != null;
    return MouseRegion(
      cursor: tappable ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: widget.padding,
          decoration: BoxDecoration(
            color: _hover && tappable ? widget.hoverColor : widget.color,
            borderRadius: BorderRadius.circular(widget.radius),
            border: widget.borderColor == null ? null : Border.all(color: widget.borderColor!),
          ),
          child: widget.child,
        ),
      ),
    );
  }
}

/// 보라 CTA 버튼 (`--brand` 배경).
class PrimaryButton extends StatelessWidget {
  const PrimaryButton({super.key, required this.label, required this.onPressed, this.icon});
  final String label;
  final VoidCallback onPressed;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return HoverSurface(
      onTap: onPressed,
      color: C.brand,
      hoverColor: C.accent,
      borderColor: null,
      radius: R.sm,
      padding: const EdgeInsets.symmetric(horizontal: S.s3, vertical: S.s2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[Icon(icon, size: 16, color: Colors.white), const SizedBox(width: S.s2)],
          Text(label, style: F.text(size: 13, weight: 510, color: Colors.white)),
        ],
      ),
    );
  }
}

/// 작은 회색 라벨 (섹션 제목, 카드 안 항목 이름).
class Label extends StatelessWidget {
  const Label(this.text, {super.key, this.upper = false});
  final String text;
  final bool upper;

  @override
  Widget build(BuildContext context) => Text(
    upper ? text.toUpperCase() : text,
    style: F.text(size: 11, weight: 510, color: C.faint).copyWith(letterSpacing: upper ? 0.6 : 0),
  );
}
