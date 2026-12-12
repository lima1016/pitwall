// 팀원 그림 (DESIGN.md 4.9): 레이싱 헬멧 8개, 사용자는 피트월 헤드셋. 그림은 assets/faces/.

import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import '../api/team_types.dart';
import '../theme/tokens.dart';

/// 둥근 그림 하나. [face]가 null이면 사용자(헤드셋).
class TeamFace extends StatelessWidget {
  const TeamFace(this.face, {super.key, this.size = 38});
  final int? face;
  final double size;

  @override
  Widget build(BuildContext context) => ClipOval(
    child: SvgPicture.asset(
      'assets/faces/${face ?? 'me'}.svg',
      width: size,
      height: size,
      excludeFromSemantics: true,
    ),
  );
}

/// 헬멧 8개 가운데 하나 고르기.
class TeamFacePicker extends StatelessWidget {
  const TeamFacePicker({super.key, required this.value, required this.onChanged});
  final int value;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Wrap(
      spacing: S.s1,
      runSpacing: S.s1,
      children: [
        for (var i = 0; i < teamFaces; i++)
          MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              key: ValueKey('team-face-$i'),
              onTap: () => onChanged(i),
              child: Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: i == value ? p.accent : Colors.transparent, width: 2),
                ),
                child: TeamFace(i, size: 34),
              ),
            ),
          ),
      ],
    );
  }
}
