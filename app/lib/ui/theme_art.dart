// 테마 바탕 그림 (무궁화). 창 맨 아래 층에 그려서 사이드바 경계에 잘리지 않는다.
// 이 층이 사이드바 바탕(panel)도 칠하므로, 그림이 있는 테마에서는 사이드바 틀이 바탕을 칠하지 않는다.

import 'package:material_ui/material_ui.dart';

import '../theme/tokens.dart';

/// 그림 진하기. 글자 색(fg)을 이 알파로 깐다.
const themeArtOpacity = 0.1;

class ThemeArt extends StatelessWidget {
  const ThemeArt({super.key, required this.sidebarWidth});

  /// 사이드바 폭. 이 폭만큼 panel 색 띠를 칠한다.
  final double sidebarWidth;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final art = p.art;
    if (art == null) return const SizedBox.shrink();
    // 목업(사이드바 210px에 260×402, 왼쪽 -36 아래 -10)을 사이드바 폭에 맞춰 늘린 크기.
    final k = sidebarWidth / 210;
    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            width: sidebarWidth,
            child: ColoredBox(key: const ValueKey('theme-art-panel'), color: p.panel),
          ),
          Positioned(
            left: -36 * k,
            bottom: -10 * k,
            width: 260 * k,
            height: 402 * k,
            child: IgnorePointer(
              child: Image.asset(
                art,
                key: const ValueKey('mugunghwa-art'),
                fit: BoxFit.contain,
                alignment: Alignment.bottomLeft,
                color: p.fg.withValues(alpha: themeArtOpacity),
                colorBlendMode: BlendMode.srcIn,
                filterQuality: FilterQuality.medium,
                excludeFromSemantics: true,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
