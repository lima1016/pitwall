// 프로젝트 색과 첫 글자. 저장하지 않고 id에서 늘 같은 값을 만든다.
// 주황은 "대기"(`hot`) 뜻이라 뺐다. 글자는 실제 아이콘 바탕(그 색 알파 [projectTintAlpha]를 panel·호버 위에 섞은 것) 대비 4.5:1 이상.

import 'package:material_ui/material_ui.dart';

import 'tokens.dart';

/// 기본 라이트에서는 선택한 줄에서도 첫 글자가 잘 보이도록 바탕을 더 옅게 한다.
double projectTintAlpha(Palette p) => p.look == Look.basic && p.brightness == Brightness.light ? .06 : .12;

/// 다크 6색: Dracula purple·cyan·pink·green·yellow + blue. purple·pink·blue는 옅은 바탕 위 대비 때문에 한 단계 밝게.
const projectColorsDark = [
  Color(0xFFC6A3FA),
  Color(0xFF8BE9FD),
  Color(0xFFFF8ACD),
  Color(0xFF50FA7B),
  Color(0xFFF1FA8C),
  Color(0xFF9AAEFF),
];

/// 라이트 6색 (다크와 같은 순서의 진한 색).
const projectColorsLight = [
  Color(0xFF5B21B6),
  Color(0xFF155E75),
  Color(0xFF9D174D),
  Color(0xFF065F46),
  Color(0xFF854D0E),
  Color(0xFF1D4ED8),
];

/// id의 FNV-1a 32비트 해시 % 6. `String.hashCode`는 실행마다 같다는 보장이 없어 쓰지 않는다.
int projectColorIndex(String projectId) {
  var h = 0x811C9DC5;
  for (final u in projectId.codeUnits) {
    h = ((h ^ u) * 0x01000193) & 0xFFFFFFFF;
  }
  return h % projectColorsDark.length;
}

/// 지금 테마의 프로젝트 색.
Color projectColor(Palette p, String projectId) =>
    (p.brightness == Brightness.dark ? projectColorsDark : projectColorsLight)[projectColorIndex(projectId)];

/// 이름의 첫 글자(앞뒤 공백 뺀 첫 grapheme, 대문자). 비면 `?`.
String projectInitial(String name) {
  final t = name.trim();
  return t.isEmpty ? '?' : t.characters.first.toUpperCase();
}
