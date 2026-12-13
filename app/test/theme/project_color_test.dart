// 프로젝트 색과 첫 글자.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/theme/project_color.dart';
import 'package:pitwall_app/theme/tokens.dart';

double _contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  final (hi, lo) = la > lb ? (la, lb) : (lb, la);
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  test('같은 id는 늘 같은 색, 0..5', () {
    final i = projectColorIndex('p1');
    expect(projectColorIndex('p1'), i);
    expect(i, inInclusiveRange(0, 5));
  });

  test('서로 다른 id 30개는 4가지 이상 색을 쓴다', () {
    final used = {for (var i = 0; i < 30; i++) projectColorIndex('proj-$i')};
    expect(used.length, greaterThanOrEqualTo(4));
  });

  test('첫 글자', () {
    expect(projectInitial('pitwall'), 'P');
    expect(projectInitial('한글'), '한');
    expect(projectInitial('  orca'), 'O');
    expect(projectInitial(''), '?');
    expect(projectInitial('   '), '?');
    expect(projectInitial('🚀app'), '🚀');
  });

  test('테마에 맞는 색을 고른다', () {
    expect(projectColor(Palette.dark, 'p1'), projectColorsDark[projectColorIndex('p1')]);
    expect(projectColor(Palette.light, 'p1'), projectColorsLight[projectColorIndex('p1')]);
  });

  // 글자는 "그 색 알파 [projectTintAlpha]를 패널이나 선택·호버 색 위에 섞은 바탕"에 그려진다.
  test('6색 모두 실제 아이콘 바탕(기본·호버·선택) 대비 4.5:1 이상', () {
    expect(projectColorsDark, hasLength(6));
    expect(projectColorsLight, hasLength(6));
    for (final pal in [Palette.dark, Palette.light]) {
      final colors = pal.brightness == Brightness.dark ? projectColorsDark : projectColorsLight;
      for (final c in colors) {
        for (final base in [
          pal.panel,
          Color.alphaBlend(pal.fillHover, pal.panel),
          Color.alphaBlend(pal.sidebarSelection, pal.panel),
        ]) {
          final bg = Color.alphaBlend(c.withValues(alpha: projectTintAlpha(pal)), base);
          expect(_contrast(c, bg), greaterThanOrEqualTo(4.5), reason: '${pal.brightness} $c');
        }
      }
    }
  });
}
