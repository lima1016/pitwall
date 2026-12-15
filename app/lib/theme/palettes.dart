import '../settings/app_settings.dart';
import 'tokens.dart';

/// 앱과 스타일 미리보기에서 같은 색을 사용한다. 펫은 밝기 설정에 관계없이 한 벌만 쓴다.
(Palette, Palette) palettesOf(PaletteChoice choice) => switch (choice) {
  PaletteChoice.basic => (Palette.light, Palette.dark),
  PaletteChoice.forest => (Palette.forestLight, Palette.forestDark),
  PaletteChoice.grandPrix => (Palette.grandPrixLight, Palette.grandPrixDark),
  PaletteChoice.pit => (Palette.pit, Palette.pit),
  PaletteChoice.pi => (Palette.pi, Palette.pi),
  PaletteChoice.coni => (Palette.coni, Palette.coni),
};
