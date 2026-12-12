// 팀 표시: 헬멧 모양 말풍선 둘 (사이드바 팀 줄, 채널 머리줄, pitwall 안내). 그림은 assets/team.svg.

import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/tokens.dart';

class TeamMark extends StatelessWidget {
  const TeamMark({super.key, this.size = 14});
  final double size;

  @override
  Widget build(BuildContext context) => SvgPicture.asset(
    'assets/team.svg',
    width: size,
    height: size,
    colorFilter: ColorFilter.mode(context.pal.muted, BlendMode.srcIn),
    excludeFromSemantics: true,
  );
}
