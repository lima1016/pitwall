// 디자인 토큰: web/src/index.css의 :root 값을 그대로 옮긴다 (DESIGN.md 8.1).
// 반투명 흰색은 같은 알파 값(0.08 → 0x14 등)의 Color로 쓴다. 다크 전용, 그림자 없음.

import 'package:material_ui/material_ui.dart';

import '../api/types.dart';

abstract final class C {
  // 표면 단계: 깊은 배경 → 패널 → 올라온 표면 → 호버
  static const bg = Color(0xFF0B0C0D);
  static const panel = Color(0xFF0F1011);
  static const surface = Color(0xFF17181A);
  static const surfaceHover = Color(0xFF1D1F22);
  // 텍스트 단계
  static const fg = Color(0xFFF0F1F2);
  static const fg2 = Color(0xFFC7CCD6);
  static const muted = Color(0xFF8A8F98);
  static const faint = Color(0xFF62666D);
  // 브랜드: CTA와 활성 상태에만 쓴다
  static const brand = Color(0xFF6E76E8);
  static const accent = Color(0xFF7F8AFF);
  static const accentHover = Color(0xFF929DFF);
  static const ring = Color(0x806E76E8); // rgb(110 118 232 / 0.5)
  // 테두리·배경은 반투명 흰색
  static const line = Color(0x14FFFFFF); // 0.08
  static const lineSoft = Color(0x0DFFFFFF); // 0.05
  static const fill = Color(0x05FFFFFF); // 0.02
  static const fillHover = Color(0x0DFFFFFF); // 0.05
  static const hot = Color(0xFFFB923C);
  static const hotBg = Color(0x1AFB923C); // 0.1
  static const ok = Color(0xFF10B981);
  static const bad = Color(0xFFF87171);
  static const badBg = Color(0x1AF87171); // 0.1
  // 차트 계열 색. 마지막은 "기타"
  static const series1 = Color(0xFF7F8AFF);
  static const series2 = Color(0xFF2DD4BF);
  static const series3 = Color(0xFFF0ABFC);
  static const series4 = Color(0xFF64748B);

  /// 웹 `.badge-*`와 같은 상태 색. 모르는 상태는 muted.
  static Color status(Status s) => switch (s) {
    Status.working || Status.starting => accent,
    Status.needsPermission || Status.needsInput => hot,
    Status.idle || Status.ended => ok,
    Status.failed => bad,
    Status.stopped || Status.unknown => muted,
  };
}

/// radius (--r-*)
abstract final class R {
  static const xs = 4.0;
  static const sm = 6.0;
  static const md = 8.0;
  static const lg = 12.0;
  static const pill = 9999.0;
}

/// 간격 (--s-*): 8px 배수, 필요할 때만 4
abstract final class S {
  static const s1 = 4.0;
  static const s2 = 8.0;
  static const s3 = 16.0;
  static const s4 = 24.0;
  static const s5 = 32.0;
  static const topbarH = 49.0;
}

/// 폰트. Inter와 JetBrains Mono를 쓰고, 없으면 웹 CSS와 같은 순서의 시스템 폰트로 대체한다.
/// (번들은 DESIGN.md 13장 결정 기록 참고)
abstract final class F {
  static const sans = 'Inter';
  static const sansFallback = ['Segoe UI', 'Malgun Gothic'];
  static const mono = 'JetBrains Mono';
  static const monoFallback = ['Cascadia Code', 'Consolas', 'Malgun Gothic'];

  /// 본문 400, 강조 510, 제목·활성 590 (700 금지). 가변 폰트는 wght 축으로 정확한 값을 낸다.
  static TextStyle w(double weight) => TextStyle(
    fontWeight: weight >= 590 ? FontWeight.w600 : (weight >= 510 ? FontWeight.w500 : FontWeight.w400),
    fontVariations: [FontVariation('wght', weight)],
  );

  static TextStyle text({double size = 14, double weight = 400, Color color = C.fg, double? height}) =>
      w(weight).copyWith(
        fontFamily: sans,
        fontFamilyFallback: sansFallback,
        fontSize: size,
        color: color,
        height: height,
      );

  static TextStyle code({double size = 12, double weight = 400, Color color = C.fg2}) => w(weight).copyWith(
    fontFamily: mono,
    fontFamilyFallback: monoFallback,
    fontSize: size,
    color: color,
  );
}
