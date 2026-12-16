import 'package:material_ui/material_ui.dart';

import '../api/team_types.dart';
import '../theme/tokens.dart';

/// 둥근 그림 하나. [face]가 null이면 사용자.
class TeamFace extends StatelessWidget {
  const TeamFace(this.face, {super.key, this.size = 38});
  final int? face;
  final double size;

  @override
  Widget build(BuildContext context) {
    final palette = context.pal;
    final theme = switch (palette.look) {
      Look.sketchbook => 'sketchbook_${palette.brightness.name}',
      Look.forest => 'forest',
      Look.grandPrix => 'grand_prix',
      _ => 'basic',
    };
    // 목록과 대화에서 비슷한 크기는 같은 디코딩 캐시를 쓴다.
    final ext = palette.look == Look.sketchbook ? 'png' : 'webp';
    final pixels = size * MediaQuery.devicePixelRatioOf(context);
    return ClipOval(
      child: Image.asset(
        'assets/faces/${theme}_${face ?? 'me'}.$ext',
        width: size,
        height: size,
        cacheWidth: pixels <= 48 ? 48 : (pixels <= 80 ? 80 : 128),
        excludeFromSemantics: true,
      ),
    );
  }
}

/// 현재 테마에서 팀원 그림 고르기.
class TeamFacePicker extends StatelessWidget {
  const TeamFacePicker({super.key, required this.value, required this.onChanged});
  final int value;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    const diameter = 34.0;
    const padding = 3.0;
    const border = 2.0;
    const slot = diameter + 2 * (padding + border);
    return Align(
      alignment: Alignment.centerLeft,
      heightFactor: 1,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 6 * slot + 5 * S.s1),
        child: Wrap(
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
                    padding: const EdgeInsets.all(padding),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: i == value ? p.accent : Colors.transparent, width: border),
                    ),
                    child: TeamFace(i, size: diameter),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
