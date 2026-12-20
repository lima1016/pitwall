// 팀 표시: 강조색 말풍선 + # (사이드바 팀 줄, 채널 머리줄, pitwall 안내). 세션 줄과 한눈에 갈린다.
// 테마 컨셉: 그랑프리는 기운 말풍선, 숲은 둥근 돌 말풍선, 낙서장은 손그림 테두리만(#도 강조색), 파노라마는 별빛처럼 은은하게 빛난다.

import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/tokens.dart';

class TeamMark extends StatelessWidget {
  const TeamMark({super.key, this.size = 14});
  final double size;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final sketch = p.look == Look.sketchbook;
    final bubble = switch (p.look) {
      Look.grandPrix => 'assets/team_bubble_gp.svg',
      Look.sketchbook => 'assets/team_bubble_sketch.svg',
      Look.forest => 'assets/team_bubble_forest.svg',
      _ => 'assets/team_bubble.svg',
    };
    Widget svg(String asset, Color color, {Key? key}) => SvgPicture.asset(
      asset,
      key: key,
      width: size,
      height: size,
      colorFilter: ColorFilter.mode(color, BlendMode.srcIn),
      excludeFromSemantics: true,
    );
    Widget mark = SizedBox.square(
      dimension: size,
      child: Stack(
        children: [
          svg(bubble, p.accent),
          svg('assets/team_hash.svg', sketch ? p.accent : p.onBrand, key: const ValueKey('team-mark-hash')),
        ],
      ),
    );
    if (p.panorama != null) {
      mark = DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          boxShadow: [BoxShadow(color: p.accent.withValues(alpha: .4), blurRadius: size * .5)],
        ),
        child: mark,
      );
    }
    return mark;
  }
}
