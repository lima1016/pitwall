import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../api/team_types.dart';
import '../theme/tokens.dart';

/// 둥근 그림 하나. [face]가 null이면 사용자. [leader]면 오른쪽 위에 리더 표시를 붙인다
/// (사용자 그림의 황금 왕관과 헷갈리지 않게 왕관은 쓰지 않는다).
class TeamFace extends StatelessWidget {
  const TeamFace(this.face, {super.key, this.size = 38, this.leader = false});
  final int? face;
  final double size;
  final bool leader;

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
    final image = ClipOval(
      child: Image.asset(
        'assets/faces/${theme}_${face ?? 'me'}.$ext',
        width: size,
        height: size,
        cacheWidth: pixels <= 48 ? 48 : (pixels <= 80 ? 80 : 128),
        excludeFromSemantics: true,
      ),
    );
    if (!leader) return image;
    return SizedBox.square(
      dimension: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          image,
          // 큰 그림은 모서리 밖으로 살짝, 작은 그림(알약·카드 줄)은 잘리지 않게 그림 안에 둔다.
          Positioned(
            right: size >= 30 ? -size * .14 : 0,
            top: size >= 30 ? -size * .14 : 0,
            child: LeaderMark(key: const ValueKey('team-face-leader'), size: math.max(9, size * .42)),
          ),
        ],
      ),
    );
  }
}

/// 리더 표시. 기본은 브랜드색 원 + 깃발, 그랑프리 `P1` 번호판, 낙서장 기운 깃발, 숲 새싹 배지, 파노라마 빛나는 별.
class LeaderMark extends StatelessWidget {
  const LeaderMark({super.key, required this.size});
  final double size;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    if (p.racing) {
      return Container(
        height: size,
        padding: EdgeInsets.symmetric(horizontal: size * .18),
        alignment: Alignment.center,
        decoration: BoxDecoration(color: p.accent, borderRadius: BorderRadius.circular(2)),
        child: Text(
          'P1',
          style: F.text(size: size * .62, weight: 700, color: p.onBrand, height: 1).copyWith(fontStyle: FontStyle.italic),
        ),
      );
    }
    if (p.look == Look.sketchbook) {
      return Transform.rotate(angle: .18, child: Icon(Icons.flag_rounded, size: size * 1.15, color: p.brand));
    }
    if (p.panorama != null) {
      return Icon(
        Icons.star_rounded,
        size: size * 1.1,
        color: p.accent,
        shadows: [Shadow(color: p.accent.withValues(alpha: .7), blurRadius: size * .5)],
      );
    }
    final forest = p.look == Look.forest;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: forest ? p.panel : p.brand,
        shape: BoxShape.circle,
        border: Border.all(color: forest ? p.brand : p.panel, width: 1),
      ),
      child: Icon(forest ? Icons.eco_rounded : Icons.flag_rounded, size: size * .64, color: forest ? p.brand : p.onBrand),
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
