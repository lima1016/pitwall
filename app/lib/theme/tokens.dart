// 디자인 토큰 (DESIGN.md 8.1). 다크는 Dracula 색이고(8.1 "다크 = Dracula", 웹과 다르다),
// 라이트는 같은 이름의 두 번째 세트다(Linear 라이트 톤, 글자 대비 4.5:1 이상).
// 위젯은 상수 대신 `context.pal`로 지금 테마의 값을 읽는다. 그림자는 쓰지 않는다.

import 'package:material_ui/material_ui.dart';
import 'package:xterm2/xterm.dart' show TerminalTheme;

import '../api/types.dart';

@immutable
class Palette extends ThemeExtension<Palette> {
  const Palette({
    required this.brightness,
    required this.bg,
    required this.panel,
    required this.surface,
    required this.surfaceHover,
    required this.fg,
    required this.fg2,
    required this.muted,
    required this.faint,
    required this.brand,
    required this.onBrand,
    required this.accent,
    required this.accentHover,
    required this.ring,
    required this.line,
    required this.lineSoft,
    required this.fill,
    required this.fillHover,
    required this.hot,
    required this.hotBg,
    required this.ok,
    required this.bad,
    required this.badBg,
    required this.series1,
    required this.series2,
    required this.series3,
    required this.series4,
    required this.terminal,
    required this.surface2,
    required this.lineStrong,
    required this.hotLine,
    required this.okBg,
    required this.run,
    required this.runBg,
    required this.termBg,
    required this.kbd,
    required this.ready,
    required this.readyBg,
  });

  final Brightness brightness;
  // 표면 단계: 깊은 배경 → 패널 → 올라온 표면 → 호버
  final Color bg, panel, surface, surfaceHover;
  // 텍스트 단계
  final Color fg, fg2, muted, faint;
  // 브랜드: CTA와 활성 상태에만 쓴다
  final Color brand, onBrand, accent, accentHover, ring;
  // 테두리와 카드·버튼 바탕
  final Color line, lineSoft, fill, fillHover;
  // 상태
  final Color hot, hotBg, ok, bad, badBg;
  // 차트 계열 색. 마지막은 "기타"
  final Color series1, series2, series3, series4;
  final TerminalTheme terminal;

  // M6.0 목업(docs/mockups/ui-refresh.html) 단계: 안쪽 상자 면, 진한 선, 대기 카드 테두리,
  // 완료·작업 중 pill 바탕, 명령 코드 블록 바탕, 단축키 칩 바탕.
  final Color surface2, lineStrong, hotLine, okBg, run, runBg, termBg, kbd;

  // 준비됨(`starting`, 첫 지시를 기다림). 작업 중(`run`)과 구별되는 색과 pill 바탕.
  final Color ready, readyBg;

  /// Dracula (https://draculatheme.com/contribute 색표). 반투명 흰색 선·바탕은 알파 값으로 쓴다.
  static const dark = Palette(
    brightness: Brightness.dark,
    bg: Color(0xFF282A36),
    panel: Color(0xFF21222C),
    surface: Color(0xFF343746),
    surfaceHover: Color(0xFF3C3F52),
    fg: Color(0xFFF8F8F2),
    fg2: Color(0xFFD6D7E0),
    muted: Color(0xFFA3ABD0),
    faint: Color(0xFF6272A4),
    brand: Color(0xFFBD93F9),
    onBrand: Color(0xFF282A36), // 밝은 보라 위에는 흰 글자보다 어두운 글자가 읽힌다
    accent: Color(0xFFBD93F9),
    accentHover: Color(0xFFCDACFB),
    ring: Color(0x80BD93F9),
    line: Color(0x1AFFFFFF), // 0.10
    lineSoft: Color(0x0FFFFFFF), // 0.06
    fill: Color(0x08FFFFFF), // 0.03
    fillHover: Color(0x12FFFFFF), // 0.07
    hot: Color(0xFFFFB86C),
    hotBg: Color(0x1FFFB86C), // 0.12
    ok: Color(0xFF50FA7B),
    bad: Color(0xFFFF5555),
    badBg: Color(0x1FFF5555),
    series1: Color(0xFFBD93F9),
    series2: Color(0xFF8BE9FD),
    series3: Color(0xFFFF79C6),
    series4: Color(0xFF6272A4),
    terminal: _darkTerminal,
    surface2: Color(0xFF2E303E),
    lineStrong: Color(0x24FFFFFF), // 0.14
    hotLine: Color(0x52FFB86C), // 0.32
    okBg: Color(0x1F50FA7B),
    run: Color(0xFFBD93F9),
    runBg: Color(0x24BD93F9),
    termBg: Color(0xFF21222C),
    kbd: Color(0x14FFFFFF), // 0.08
    ready: Color(0xFF8BE9FD),
    readyBg: Color(0x218BE9FD),
  );

  /// 라이트. 대비(흰 배경 기준): accent 5.0, hot 5.2, ok 5.4, bad 6.4, muted 6.3, fg 17:1.
  static const light = Palette(
    brightness: Brightness.light,
    bg: Color(0xFFFBFBFC),
    panel: Color(0xFFF4F5F6),
    surface: Color(0xFFFFFFFF),
    surfaceHover: Color(0xFFF0F1F3),
    fg: Color(0xFF1A1B1E),
    fg2: Color(0xFF3C4048),
    muted: Color(0xFF5C6068),
    faint: Color(0xFF8A8F98),
    brand: Color(0xFF5E6AD2),
    onBrand: Color(0xFFFFFFFF),
    accent: Color(0xFF5E6AD2),
    accentHover: Color(0xFF4C57C2),
    ring: Color(0x805E6AD2),
    line: Color(0x14000000), // rgba(0,0,0,0.08)
    lineSoft: Color(0x0D000000), // 0.05
    fill: Color(0xFFFFFFFF), // 카드는 배경보다 한 단계 밝은 흰 면
    fillHover: Color(0x0A000000), // 0.04
    hot: Color(0xFFC2410C),
    hotBg: Color(0x1AC2410C),
    ok: Color(0xFF047857),
    bad: Color(0xFFB91C1C),
    badBg: Color(0x14B91C1C),
    series1: Color(0xFF5E6AD2),
    series2: Color(0xFF0F766E),
    series3: Color(0xFFA21CAF),
    series4: Color(0xFF64748B),
    terminal: _lightTerminal,
    surface2: Color(0xFFF7F7F8),
    lineStrong: Color(0x1C000000), // 0.11
    hotLine: Color(0x47C2410C), // 0.28
    okBg: Color(0x14047857),
    run: Color(0xFF5E6AD2),
    runBg: Color(0x145E6AD2),
    termBg: Color(0xFFFFFFFF),
    kbd: Color(0x0D000000), // 0.05
    ready: Color(0xFF0E7490), // 흰 배경 대비 약 5.4:1
    readyBg: Color(0x140E7490),
  );

  /// 웹 `.badge-*`와 같은 상태 색. 모르는 상태는 muted.
  Color status(Status s) => switch (s) {
    Status.working => run,
    Status.starting => ready,
    Status.needsPermission || Status.needsInput => hot,
    Status.idle || Status.ended => ok,
    Status.failed => bad,
    Status.stopped || Status.unknown => muted,
  };

  // 테마는 두 벌을 통째로 바꾼다. 보간하지 않는다(중간 색이 의미 없다).
  @override
  Palette copyWith() => this;

  @override
  Palette lerp(covariant Palette? other, double t) => other == null || t < 0.5 ? this : other;
}

/// Dracula ANSI 16색.
const _darkTerminal = TerminalTheme(
  cursor: Color(0xFFF8F8F2),
  selection: Color(0x8044475A),
  foreground: Color(0xFFF8F8F2),
  background: Color(0xFF282A36),
  black: Color(0xFF21222C),
  red: Color(0xFFFF5555),
  green: Color(0xFF50FA7B),
  yellow: Color(0xFFF1FA8C),
  blue: Color(0xFFBD93F9),
  magenta: Color(0xFFFF79C6),
  cyan: Color(0xFF8BE9FD),
  white: Color(0xFFF8F8F2),
  brightBlack: Color(0xFF6272A4),
  brightRed: Color(0xFFFF6E6E),
  brightGreen: Color(0xFF69FF94),
  brightYellow: Color(0xFFFFFFA5),
  brightBlue: Color(0xFFD6ACFF),
  brightMagenta: Color(0xFFFF92DF),
  brightCyan: Color(0xFFA4FFFF),
  brightWhite: Color(0xFFFFFFFF),
  searchHitBackground: Color(0xFFFFB86C),
  searchHitBackgroundCurrent: Color(0xFFBD93F9),
  searchHitForeground: Color(0xFF282A36),
);

/// 흰 배경용 ANSI 16색 (VS Code 라이트 계열). 노랑·흰색 계열도 흰 배경에서 읽히게 어둡게.
const _lightTerminal = TerminalTheme(
  cursor: Color(0xFF1A1B1E),
  selection: Color(0x405E6AD2),
  foreground: Color(0xFF1A1B1E),
  background: Color(0xFFFFFFFF),
  black: Color(0xFF1A1B1E),
  red: Color(0xFFB91C1C),
  green: Color(0xFF047857),
  yellow: Color(0xFF8A6100),
  blue: Color(0xFF1D4ED8),
  magenta: Color(0xFFA21CAF),
  cyan: Color(0xFF0E7490),
  white: Color(0xFF5C6068),
  brightBlack: Color(0xFF6B7078),
  brightRed: Color(0xFFDC2626),
  brightGreen: Color(0xFF059669),
  brightYellow: Color(0xFFA16207),
  brightBlue: Color(0xFF2563EB),
  brightMagenta: Color(0xFFC026D3),
  brightCyan: Color(0xFF0891B2),
  brightWhite: Color(0xFF8A8F98),
  searchHitBackground: Color(0xFFFDE68A),
  searchHitBackgroundCurrent: Color(0xFFA5B4FC),
  searchHitForeground: Color(0xFF1A1B1E),
);

extension PaletteContext on BuildContext {
  /// 지금 테마의 토큰. 테마에 없으면 다크.
  Palette get pal => Theme.of(this).extension<Palette>() ?? Palette.dark;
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

/// 폰트 (DESIGN.md 8.1 "M6.0 UI 개편" 글꼴). 앱에 넣은 Pretendard(본문)와 JetBrains Mono(코드)를 쓰고,
/// 없으면 시스템 폰트로 대체한다. 정적 글꼴이라 510·590은 500·600으로 그린다.
/// 색을 주지 않으면 DefaultTextStyle(테마의 fg)을 따른다.
abstract final class F {
  static const sans = 'Pretendard';
  static const sansFallback = ['Segoe UI', 'Malgun Gothic'];
  static const mono = 'JetBrains Mono';
  static const monoFallback = ['Cascadia Code', 'Consolas', 'Malgun Gothic'];

  /// 본문 400, 강조 510, 제목·활성 590 (700 금지). 가변 폰트는 wght 축으로 정확한 값을 낸다.
  static TextStyle w(double weight) => TextStyle(
    fontWeight: weight >= 590 ? FontWeight.w600 : (weight >= 510 ? FontWeight.w500 : FontWeight.w400),
    fontVariations: [FontVariation('wght', weight)],
  );

  static TextStyle text({double size = 14, double weight = 400, Color? color, double? height}) =>
      w(weight).copyWith(
        fontFamily: sans,
        fontFamilyFallback: sansFallback,
        fontSize: size,
        color: color,
        height: height,
      );

  static TextStyle code({double size = 12, double weight = 400, Color? color}) => w(weight).copyWith(
    fontFamily: mono,
    fontFamilyFallback: monoFallback,
    fontSize: size,
    color: color,
  );
}
