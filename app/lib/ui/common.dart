// 여러 화면이 같이 쓰는 작은 위젯: 상태 배지, 빈 상태, 버튼, 호버 표면, 오류 배너.

import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../i18n/strings.dart';
import '../theme/tokens.dart';

/// 웹 `StatusBadge`: 투명 배경 + 글자색 35% 테두리, 점 + 라벨. 색만으로 구분하지 않는다.
class StatusBadge extends StatelessWidget {
  const StatusBadge(this.status, {super.key, this.shrink = false});
  final Status status;

  /// 자리가 모자라면 상태 이름을 말줄임한다. 부르는 쪽이 Flexible로 감싸야 한다 (좁은 분할 칸, 영어 상태 이름이 더 길다).
  final bool shrink;

  @override
  Widget build(BuildContext context) {
    final color = context.pal.status(status);
    final label = Text(
      L.status(status),
      maxLines: 1,
      softWrap: false,
      overflow: shrink ? TextOverflow.ellipsis : null,
      style: F.text(size: 12, weight: status.isWaiting ? 590 : 510, color: color),
    );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(R.pill),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(width: 6, height: 6, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          const SizedBox(width: S.s1 + 2),
          if (shrink) Flexible(child: label) else label,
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
    final p = context.pal;
    return Center(
      child: SingleChildScrollView(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Padding(
            padding: const EdgeInsets.all(S.s4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 48, color: p.faint),
                if (title != null) ...[
                  const SizedBox(height: S.s3),
                  Text(title!, textAlign: TextAlign.center, style: F.text(size: 16, weight: 590, color: p.fg)),
                ],
                for (final l in lines) ...[
                  const SizedBox(height: S.s2),
                  Text(l, textAlign: TextAlign.center, style: F.text(size: 13, color: p.muted, height: 1.5)),
                ],
                if (action != null) ...[const SizedBox(height: S.s4), action!],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 마우스를 올리면 배경이 한 단계 바뀌는 누를 수 있는 표면. 색을 주지 않으면 팔레트의 fill/fillHover/line.
class HoverSurface extends StatefulWidget {
  const HoverSurface({
    super.key,
    required this.child,
    this.onTap,
    this.color,
    this.hoverColor,
    this.borderColor,
    this.noBorder = false,
    this.radius = R.md,
    this.padding = EdgeInsets.zero,
  });
  final Widget child;
  final VoidCallback? onTap;
  final Color? color;
  final Color? hoverColor;
  final Color? borderColor;
  final bool noBorder;
  final double radius;
  final EdgeInsets padding;

  @override
  State<HoverSurface> createState() => _HoverSurfaceState();
}

class _HoverSurfaceState extends State<HoverSurface> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final tappable = widget.onTap != null;
    final base = widget.color ?? p.fill;
    final hover = widget.hoverColor ?? p.fillHover;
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
            // 호버색이 반투명이면 바탕 위에 겹쳐 칠한다 (라이트의 흰 카드 위 4% 검정).
            color: _hover && tappable ? Color.alphaBlend(hover, base) : base,
            borderRadius: BorderRadius.circular(widget.radius),
            border: widget.noBorder ? null : Border.all(color: widget.borderColor ?? p.line),
          ),
          child: widget.child,
        ),
      ),
    );
  }
}

enum ButtonKind { primary, danger, secondary }

/// 웹 `.primary`/`.danger`/`.secondary` 버튼. `onPressed`가 null이면 비활성.
class PwButton extends StatelessWidget {
  const PwButton({super.key, required this.label, required this.onPressed, this.icon, this.kind = ButtonKind.primary});
  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final ButtonKind kind;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final enabled = onPressed != null;
    final (bg, hover, fg, border) = switch (kind) {
      ButtonKind.primary => (p.brand, p.accentHover, p.onBrand, null),
      ButtonKind.danger => (p.badBg, p.badBg, p.bad, p.bad.withValues(alpha: 0.35)),
      ButtonKind.secondary => (p.fill, p.fillHover, p.fg2, p.line),
    };
    return _SwallowTaps(
      when: !enabled,
      child: Semantics(
      button: true,
      enabled: enabled,
      label: label,
      excludeSemantics: true,
      child: Opacity(
        opacity: enabled ? 1 : 0.5,
        child: HoverSurface(
          onTap: onPressed,
          color: bg,
          hoverColor: hover,
          borderColor: border,
          noBorder: border == null,
          radius: R.sm,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[Icon(icon, size: 15, color: fg), const SizedBox(width: S.s1 + 2)],
              Text(label, style: F.text(size: 13, weight: 510, color: fg)),
            ],
          ),
        ),
      ),
    ),
    );
  }
}

/// 비활성 버튼을 누른 탭이 부모(카드 열기)로 새지 않게 삼킨다.
class _SwallowTaps extends StatelessWidget {
  const _SwallowTaps({required this.when, required this.child});
  final bool when;
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      when ? GestureDetector(behavior: HitTestBehavior.opaque, onTap: () {}, child: child) : child;
}

/// 아이콘만 있는 작은 버튼. 이름은 툴팁과 접근성 라벨로 준다.
class PwIconButton extends StatelessWidget {
  const PwIconButton({super.key, required this.icon, required this.tooltip, required this.onPressed});
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Tooltip(
      message: tooltip,
      child: _SwallowTaps(
        when: onPressed == null,
        child: Semantics(
        button: true,
        label: tooltip,
        child: Opacity(
          opacity: onPressed == null ? 0.5 : 1,
          child: HoverSurface(
            onTap: onPressed,
            color: const Color(0x00000000),
            noBorder: true,
            radius: R.sm,
            padding: const EdgeInsets.all(4),
            child: Icon(icon, size: 15, color: p.muted),
          ),
        ),
      ),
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
    style: F.text(size: 11, weight: 510, color: context.pal.muted).copyWith(letterSpacing: upper ? 0.6 : 0),
  );
}

/// 세그먼트 컨트롤 (목업 `.seg`, DESIGN.md 8.1 "M6.0 UI 개편"): 설정 창의 테마·언어, 보드 필터·보기 전환.
/// 고른 칸은 `surface` 바탕. 칸마다 `ValueKey('$keyPrefix-$id')`(누르는 곳)와 `…-option`(Semantics).
/// 아이콘만 있는 칸은 `label`을 툴팁과 접근성 라벨로 쓴다.
class Segmented<T> extends StatelessWidget {
  const Segmented({
    super.key,
    required this.value,
    required this.options,
    required this.onChanged,
    required this.keyPrefix,
    this.semanticPrefix,
  });
  final T value;
  final List<SegmentOption<T>> options;
  final ValueChanged<T> onChanged;
  final String keyPrefix;

  /// 접근성 라벨 앞에 붙는 이름(예: "테마").
  final String? semanticPrefix;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    Widget option(SegmentOption<T> o) {
      final on = o.value == value;
      final fg = on ? p.fg : p.muted;
      final iconOnly = o.iconOnly && o.icon != null;
      Widget pill = Container(
        height: 24,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: on ? p.surface : const Color(0x00000000),
          borderRadius: BorderRadius.circular(R.sm),
          border: Border.all(color: on ? p.lineStrong : const Color(0x00000000)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (o.icon != null) Icon(o.icon, size: 14, color: fg),
            if (o.icon != null && !iconOnly) const SizedBox(width: 6),
            if (!iconOnly)
              Text(o.label, maxLines: 1, softWrap: false, style: F.text(size: 12, weight: 550, color: fg)),
            if (o.count != null) ...[
              const SizedBox(width: 6),
              Text(
                '${o.count}',
                style: F.text(size: 12, weight: 500, color: p.faint).copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ],
        ),
      );
      if (iconOnly) pill = Tooltip(message: o.label, child: pill);
      final prefix = semanticPrefix;
      return Semantics(
        key: ValueKey('$keyPrefix-${o.id}-option'),
        button: true,
        selected: on,
        label: prefix == null ? o.label : '$prefix: ${o.label}',
        excludeSemantics: true,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            key: ValueKey('$keyPrefix-${o.id}'),
            behavior: HitTestBehavior.opaque,
            onTap: () => onChanged(o.value),
            child: pill,
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: p.fillHover,
        borderRadius: BorderRadius.circular(R.md),
        border: Border.all(color: p.line),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [for (final o in options) option(o)]),
    );
  }
}

class SegmentOption<T> {
  const SegmentOption(this.value, this.label, {required this.id, this.icon, this.iconOnly = false, this.count});
  final T value;
  final String label;

  /// 키 조각 (`theme-light`의 `light`).
  final String id;
  final IconData? icon;
  final bool iconOnly;

  /// 있으면 라벨 뒤에 흐린 숫자.
  final int? count;
}

/// 오류 배너 + [닫기].
class ErrorBanner extends StatelessWidget {
  const ErrorBanner({super.key, required this.message, required this.onClose});
  final String message;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      margin: const EdgeInsets.fromLTRB(S.s4, S.s3, S.s4, 0),
      padding: const EdgeInsets.symmetric(horizontal: S.s3, vertical: S.s2),
      decoration: BoxDecoration(
        color: p.badBg,
        borderRadius: BorderRadius.circular(R.md),
        border: Border.all(color: p.bad.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline, size: 16, color: p.bad),
          const SizedBox(width: S.s2),
          Expanded(child: Text(message, style: F.text(size: 13, color: p.bad))),
          PwIconButton(icon: Icons.close, tooltip: L.errorClose, onPressed: onClose),
        ],
      ),
    );
  }
}
