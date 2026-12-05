// 앱 알림 말풍선 (#273). 모양은 하나: 점 · 제목(·부제) · 버튼 줄 · 닫기.
// 펫을 켰으면 펫 오버레이가 펫 머리 위에 그리고(pet_overlay), 아니면 [NoticeDock]이 사이드바 아래 펫 아이콘 위
// (접힌 띠면 띠 옆)에 그린다. 화면 아래 전체 폭은 쓰지 않는다: 아래 줄·카드·오른쪽 패널을 가리지 않는다.

import 'package:material_ui/material_ui.dart';

import '../i18n/strings.dart';
import '../pet/pet_controller.dart';
import '../state/notices.dart';
import '../theme/tokens.dart';
import 'common.dart';

/// 말풍선 꼬리 자리. [left]면 왼쪽 끝에서, 아니면 오른쪽 끝에서 [inset]만큼(꼬리 가운데까지).
/// [up]이면 위를 가리킨다(말풍선이 가리키는 것보다 아래에 있을 때).
class BubbleTail {
  const BubbleTail({required this.left, required this.inset, this.up = false});
  final bool left;
  final double inset;
  final bool up;

  static const width = 12.0;
  static const height = 6.0;
}

class NoticeBubbleView extends StatelessWidget {
  const NoticeBubbleView({super.key, required this.notice, required this.notices, this.tail, this.maxWidth = 280});
  final AppNotice notice;
  final NoticeCenter notices;
  final BubbleTail? tail;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final n = notice;
    final dot = switch (n.tone) {
      NoticeTone.ok => p.ok,
      NoticeTone.bad => p.bad,
      NoticeTone.info => p.accent,
    };
    final border = n.tone == NoticeTone.bad ? p.bad.withValues(alpha: 0.45) : p.fg.withValues(alpha: 0.16);
    // 글 길이만큼만 넓힌다(최대 [maxWidth]): 넓은 상자에 글이 왼쪽으로 몰려 보이지 않게. 폭이 정해진 자리(사이드바)는 그 폭.
    final box = IntrinsicWidth(
      child: Container(
        key: ValueKey('notice-${n.id}'),
        padding: const EdgeInsets.fromLTRB(10, 7, 4, 8),
        decoration: BoxDecoration(
          color: p.surface,
          borderRadius: BorderRadius.circular(R.md + 2),
          border: Border.all(color: border),
          boxShadow: const [BoxShadow(color: Color(0x1A000000), blurRadius: 14, offset: Offset(0, 4))],
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 5),
              child: Container(width: 7, height: 7, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
            ),
            const SizedBox(width: S.s2),
            Flexible(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(n.title, maxLines: 3, overflow: TextOverflow.ellipsis, style: F.text(size: 12, weight: 590, color: p.fg)),
                  if (n.subtitle case final s?) ...[
                    const SizedBox(height: 1),
                    Text(s, maxLines: 3, overflow: TextOverflow.ellipsis, style: F.text(size: 11.5, color: p.muted)),
                  ],
                  if (n.actions.isNotEmpty) ...[
                    const SizedBox(height: 7),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final a in n.actions)
                          _SmallButton(
                            key: ValueKey('notice-${n.id}-${a.id ?? a.label}'),
                            label: a.label,
                            primary: a.primary,
                            onPressed: () => notices.press(n, a),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 2),
            SizedBox(
              width: 22,
              height: 22,
              child: PwIconButton(
                key: ValueKey('notice-${n.id}-close'),
                icon: Icons.close,
                tooltip: L.addClose,
                onPressed: () => notices.close(n.id),
              ),
            ),
          ],
        ),
      ),
    );
    final t = tail;
    final Widget body = t == null
        ? box
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: t.left ? CrossAxisAlignment.start : CrossAxisAlignment.end,
            children: [
              if (t.up) _tail(t, p.surface, border),
              box,
              if (!t.up) _tail(t, p.surface, border),
            ],
          );
    return Semantics(
      container: true,
      liveRegion: true,
      child: ConstrainedBox(constraints: BoxConstraints(maxWidth: maxWidth), child: body),
    );
  }

  static Widget _tail(BubbleTail t, Color fill, Color border) {
    final inset = (t.inset - BubbleTail.width / 2).clamp(R.lg, double.infinity);
    return Padding(
      padding: t.left ? EdgeInsets.only(left: inset) : EdgeInsets.only(right: inset),
      child: CustomPaint(
        size: const Size(BubbleTail.width, BubbleTail.height),
        painter: BubbleTailPainter(fill: fill, border: border, up: t.up),
      ),
    );
  }
}

class _SmallButton extends StatelessWidget {
  const _SmallButton({super.key, required this.label, required this.primary, required this.onPressed});
  final String label;
  final bool primary;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: HoverSurface(
        onTap: onPressed,
        color: primary ? p.brand : p.fill,
        hoverColor: primary ? p.accentHover : p.fillHover,
        borderColor: primary ? null : p.line,
        noBorder: primary,
        radius: R.sm - 1,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        child: Text(label, maxLines: 1, style: F.text(size: 11.5, weight: 600, color: primary ? p.onBrand : p.fg2)),
      ),
    );
  }
}

/// 말풍선 꼬리(작은 삼각형). 말풍선과 닿는 변은 테두리와 겹쳐 지운다.
class BubbleTailPainter extends CustomPainter {
  const BubbleTailPainter({required this.fill, required this.border, this.up = false});
  final Color fill;
  final Color border;
  final bool up;

  @override
  void paint(Canvas canvas, Size size) {
    if (up) {
      canvas.translate(0, size.height);
      canvas.scale(1, -1);
    }
    final path = Path()
      ..moveTo(0, -1)
      ..lineTo(size.width / 2, size.height)
      ..lineTo(size.width, -1);
    canvas.drawPath(path..close(), Paint()..color = fill);
    final edge = Path()
      ..moveTo(0, -0.5)
      ..lineTo(size.width / 2, size.height)
      ..lineTo(size.width, -0.5);
    canvas.drawPath(
      edge,
      Paint()
        ..color = border
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(BubbleTailPainter old) => old.fill != fill || old.border != border || old.up != up;
}

/// 펫이 없거나 꺼져 있을 때 알림 자리: 펼친 사이드바면 아래 줄 펫 아이콘 위(꼬리가 아이콘을 가리킴),
/// 접힌 띠면 띠 오른쪽 아래(꼬리 없음). 셸 Stack의 [Positioned] 안에 넣는다. 보일 것이 없으면 크기 0.
class NoticeDock extends StatelessWidget {
  const NoticeDock({super.key, required this.pet, required this.collapsed, this.width = 232, this.tailInset = 42});
  final PetController? pet;
  final bool collapsed;
  final double width;

  /// 펼친 사이드바: 말풍선 오른쪽 끝에서 펫 아이콘 가운데까지.
  final double tailInset;

  @override
  Widget build(BuildContext context) {
    final notices = NoticeScope.maybeOf(context);
    if (notices == null) return const SizedBox.shrink();
    final pet = this.pet;
    return ListenableBuilder(
      listenable: Listenable.merge([notices, ?pet]),
      builder: (context, _) {
        final n = notices.current;
        // 펫이 켜져 있으면 펫 머리 위에 그린다(pet_overlay).
        if (n == null || (pet != null && pet.settings.enabled)) return const SizedBox.shrink();
        return NoticeBubbleView(
          key: const ValueKey('notice-dock'),
          notice: n,
          notices: notices,
          maxWidth: collapsed ? 300 : width,
          tail: collapsed ? null : BubbleTail(left: false, inset: tailInset),
        );
      },
    );
  }
}
