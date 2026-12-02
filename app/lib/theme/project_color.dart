// 프로젝트 색과 첫 글자 (DESIGN.md 8.1 "사이드바 개편"). 저장하지 않고 id에서 늘 같은 값을 만든다.
// 주황은 "대기"(`hot`) 뜻이라 뺐다. 모두 `panel` 대비 4.5:1 이상.

import 'package:material_ui/material_ui.dart';

import 'tokens.dart';

/// 다크(Dracula) 6색: purple, cyan, pink, green, yellow, blue.
const projectColorsDark = [
  Color(0xFFBD93F9),
  Color(0xFF8BE9FD),
  Color(0xFFFF79C6),
  Color(0xFF50FA7B),
  Color(0xFFF1FA8C),
  Color(0xFF8197FF),
];

/// 라이트 6색 (다크와 같은 순서의 진한 색).
const projectColorsLight = [
  Color(0xFF6D28D9),
  Color(0xFF0E7490),
  Color(0xFFBE185D),
  Color(0xFF047857),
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
