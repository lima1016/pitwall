// 디자인 토큰. 다크는 Dracula 색이고(8.1 "다크 = Dracula", 웹과 다르다),
// 라이트는 같은 이름의 두 번째 세트다(Linear 라이트 톤, 글자 대비 4.5:1 이상).
// 무궁화 테마는 다크·라이트 한 쌍을 더 둔다(dancheong.nvim 색 + 무궁화 바탕 그림).
// 숲 테마도 한 쌍이다(호숫가 색 + 둥근 모양 + 시간대별 풍경, [Look.forest]).
// 위젯은 상수 대신 `context.pal`로 지금 테마의 값을 읽는다. 그림자는 쓰지 않는다.
// 모서리([R])와 제목 글꼴([F.title])은 테마 묶음마다 다르다: [Look.current]가 지금 값이다.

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
    required this.terminal,
    required this.surface2,
    required this.lineStrong,
    required this.hotLine,
    required this.okBg,
    required this.run,
    required this.runBg,
    required this.termBg,
    required this.ready,
    required this.readyBg,
    this.art,
    this.look = Look.basic,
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
  final TerminalTheme terminal;

  // M6.0 UI 개편 단계: 안쪽 상자 면, 진한 선, 대기 카드 테두리,
  // 완료·작업 중 pill 바탕, 명령 코드 블록 바탕.
  final Color surface2, lineStrong, hotLine, okBg, run, runBg, termBg;

  // 준비됨(`starting`, 첫 지시를 기다림). 작업 중(`run`)과 구별되는 색과 pill 바탕.
  final Color ready, readyBg;

  /// 창 왼쪽 아래에 옅게 까는 바탕 그림(한 가지 색 + 알파 PNG, `fg`로 물들인다). 없으면 그리지 않는다.
  final String? art;

  /// 모양·글꼴·풍경. 한 묶음의 라이트·다크는 같은 값을 쓴다.
  final Look look;

  /// 펼친 사이드바 바탕. 바탕 층(무궁화 그림, 숲 풍경, 서킷)이 있으면 그 층이 칠하므로 칠하지 않는다.
  Color? get sidebarFill => art != null || racing || look.scenery ? null : panel;

  /// 접힌 띠·오른쪽 패널 바탕. 서킷은 글자 뒤에 반투명 패널을 둔다.
  Color? get panelFill => racing ? panel.withValues(alpha: .91) : look.scenery ? null : panel;

  /// 가운데 화면(Jira 화면 등) 바탕. 한지·숲·서킷은 배경이 보이게 비운다.
  Color? get mainFill => hanji || racing || look.scenery ? null : bg;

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
    terminal: _darkTerminal,
    surface2: Color(0xFF2E303E),
    lineStrong: Color(0x24FFFFFF), // 0.14
    hotLine: Color(0x52FFB86C), // 0.32
    okBg: Color(0x1F50FA7B),
    run: Color(0xFFBD93F9),
    runBg: Color(0x24BD93F9),
    termBg: Color(0xFF21222C),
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
    terminal: _lightTerminal,
    surface2: Color(0xFFF7F7F8),
    lineStrong: Color(0x1C000000), // 0.11
    hotLine: Color(0x47C2410C), // 0.28
    okBg: Color(0x14047857),
    run: Color(0xFF5E6AD2),
    runBg: Color(0x145E6AD2),
    termBg: Color(0xFFFFFFFF),
    ready: Color(0xFF0E7490), // 흰 배경 대비 약 5.4:1
    readyBg: Color(0x140E7490),
  );

  /// 무궁화 다크. 먹빛 바탕과 단청 터미널.
  static const mugunghwaDark = Palette(
    brightness: Brightness.dark,
    bg: Color(0xFF222222),
    panel: Color(0xFF262524),
    surface: Color(0xFF2B2928),
    surfaceHover: Color(0xFF393634),
    fg: Color(0xFFE8E4DD),
    fg2: Color(0xFFD6D1CA),
    muted: Color(0xFFBCB7B1),
    faint: Color(0xFFA09991),
    brand: Color(0xFFB6CEC0),
    onBrand: Color(0xFF10201F),
    accent: Color(0xFFB6CEC0),
    accentHover: Color(0xFFCBE0D5),
    ring: Color(0x80B6CEC0),
    line: Color(0x1AFFFFFF),
    lineSoft: Color(0x0FFFFFFF),
    fill: Color(0x08FFFFFF),
    fillHover: Color(0x12FFFFFF),
    hot: Color(0xFFE5B567),
    hotBg: Color(0x1FE5B567),
    ok: Color(0xFF5FB573),
    bad: Color(0xFFEB7F75),
    badBg: Color(0x1FEB7F75),
    terminal: _mugunghwaDarkTerminal,
    surface2: Color(0xFF242322),
    lineStrong: Color(0x24FFFFFF),
    hotLine: Color(0x52E5B567),
    okBg: Color(0x1F5FB573),
    run: Color(0xFFB6CEC0),
    runBg: Color(0x24B6CEC0),
    termBg: Color(0xFF1C1F28),
    ready: Color(0xFF5C9CD6),
    readyBg: Color(0x215C9CD6),
    art: 'assets/theme/mugunghwa.png',
    look: Look.mugunghwa,
  );

  /// 무궁화 라이트. 따뜻한 한지 바탕과 단청 터미널.
  static const mugunghwaLight = Palette(
    brightness: Brightness.light,
    bg: Color(0xFFF6F1E6),
    panel: Color(0xFFF2ECE0),
    surface: Color(0xFFFFFDF9),
    surfaceHover: Color(0xFFE6E1D0),
    fg: Color(0xFF393632),
    fg2: Color(0xFF534D45),
    muted: Color(0xFF695F56),
    faint: Color(0xFF766D61),
    brand: Color(0xFF486459),
    onBrand: Color(0xFFFFFFFF),
    accent: Color(0xFF486459),
    accentHover: Color(0xFF344D40),
    ring: Color(0x80486459),
    line: Color(0x1A393632),
    lineSoft: Color(0x0F393632),
    fill: Color(0xFFFFFDF9),
    fillHover: Color(0x0A393632),
    hot: Color(0xFF86591A),
    hotBg: Color(0x1A86591A),
    ok: Color(0xFF336E42),
    bad: Color(0xFFB42A1E),
    badBg: Color(0x14B42A1E),
    terminal: _mugunghwaLightTerminal,
    surface2: Color(0xFFF1EDE2),
    lineStrong: Color(0x24393632),
    hotLine: Color(0x4786591A),
    okBg: Color(0x14336E42),
    run: Color(0xFF486459),
    runBg: Color(0x14486459),
    termBg: Color(0xFFFFFDF9),
    ready: Color(0xFF27669F),
    readyBg: Color(0x1427669F),
    art: 'assets/theme/mugunghwa.png',
    look: Look.mugunghwa,
  );

  /// 숲의 카드와 코드 블록은 풍경 위에서도 글자를 읽을 수 있도록 불투명하게 둔다.
  static const forestDark = Palette(
    brightness: Brightness.dark,
    bg: Color(0xFF122725),
    panel: Color(0xFF10221F),
    surface: Color(0xFF1C3431),
    surfaceHover: Color(0xFF27453E),
    fg: Color(0xFFF4F1DD),
    fg2: Color(0xFFDBE5D7),
    muted: Color(0xFFADBFAF),
    faint: Color(0xFF98B1A1),
    brand: Color(0xFFBDDD99),
    onBrand: Color(0xFF10221F),
    accent: Color(0xFF9BD5D0),
    accentHover: Color(0xFFBAEEE9),
    ring: Color(0x809BD5D0),
    line: Color(0x27D5F2E3),
    lineSoft: Color(0x15D5F2E3),
    fill: Color(0xFF1C3431),
    fillHover: Color(0x18D6F9CF),
    hot: Color(0xFFFFBF81),
    hotBg: Color(0x1FFFBF81),
    ok: Color(0xFFBDDD99),
    bad: Color(0xFFFF9690),
    badBg: Color(0x1FFF9690),
    surface2: Color(0xFF142D29),
    lineStrong: Color(0x48D5F2E3),
    hotLine: Color(0x6AFFBF81),
    okBg: Color(0x1FBDDD99),
    run: Color(0xFF9BD5D0),
    runBg: Color(0x1F9BD5D0),
    termBg: Color(0xFF112724),
    ready: Color(0xFFA9C6FB),
    readyBg: Color(0x21A9C6FB),
    terminal: _forestDarkTerminal,
    look: Look.forest,
  );

  static const forestLight = Palette(
    brightness: Brightness.light,
    bg: Color(0xFFF3F4E8),
    panel: Color(0xFFE7ECDC),
    surface: Color(0xFFFFFEF5),
    surfaceHover: Color(0xFFDCE9D4),
    fg: Color(0xFF213F34),
    fg2: Color(0xFF344F45),
    muted: Color(0xFF53675C),
    faint: Color(0xFF586D60),
    brand: Color(0xFF376535),
    onBrand: Color(0xFFFFFFFF),
    accent: Color(0xFF15675E),
    accentHover: Color(0xFF0B5048),
    ring: Color(0x8015675E),
    line: Color(0x30366951),
    lineSoft: Color(0x16366951),
    fill: Color(0xFFFFFEF5),
    fillHover: Color(0x1200341F),
    hot: Color(0xFF944410),
    hotBg: Color(0x12944410),
    ok: Color(0xFF376535),
    bad: Color(0xFFAB2B29),
    badBg: Color(0x14AB2B29),
    surface2: Color(0xFFEFF2E7),
    lineStrong: Color(0x52366951),
    hotLine: Color(0x71944410),
    okBg: Color(0x14376535),
    run: Color(0xFF15675E),
    runBg: Color(0x1415675E),
    termBg: Color(0xFFFFFEF5),
    ready: Color(0xFF435B96),
    readyBg: Color(0x16435B96),
    terminal: _forestLightTerminal,
    look: Look.forest,
  );

  /// 그랑프리의 주황은 브랜드에, 노랑·보라·민트는 승인·입력·작업에 쓴다.
  static const grandPrixDark = Palette(
    brightness: Brightness.dark,
    bg: Color(0xFF0B1120),
    panel: Color(0xFF101929),
    surface: Color(0xFF162237),
    surfaceHover: Color(0xFF21314B),
    fg: Color(0xFFF2F4F7),
    fg2: Color(0xFFD6DBE4),
    muted: Color(0xFFA1AABA),
    faint: Color(0xFF9099AB),
    brand: Color(0xFFFF853E),
    onBrand: Color(0xFF1A110E),
    accent: Color(0xFFFF853E),
    accentHover: Color(0xFFFF956E),
    ring: Color(0x80FF7948),
    line: Color(0xFF2C3D56),
    lineSoft: Color(0xFF233248),
    fill: Color(0xFF162237),
    fillHover: Color(0x12FFFFFF),
    hot: Color(0xFFFFC35A),
    hotBg: Color(0x1FFFC35A),
    ok: Color(0xFFA1AABA),
    bad: Color(0xFFFF8780),
    badBg: Color(0x1FFF8780),
    surface2: Color(0xFF101929),
    lineStrong: Color(0xFF586170),
    hotLine: Color(0x70FFC35A),
    okBg: Color(0x1FA1AABA),
    run: Color(0xFF52DFBD),
    runBg: Color(0x1F52DFBD),
    termBg: Color(0xFF0C1422),
    ready: Color(0xFF80B8FF),
    readyBg: Color(0x1F80B8FF),
    terminal: _grandPrixDarkTerminal,
    look: Look.grandPrix,
  );

  static const grandPrixLight = Palette(
    brightness: Brightness.light,
    bg: Color(0xFFECF3FC),
    panel: Color(0xFFF6FAFF),
    surface: Color(0xFFFFFFFF),
    surfaceHover: Color(0xFFF1F4F8),
    fg: Color(0xFF191D26),
    fg2: Color(0xFF363F50),
    muted: Color(0xFF596476),
    faint: Color(0xFF667083),
    brand: Color(0xFFB93608),
    onBrand: Color(0xFFFFFFFF),
    accent: Color(0xFFB93608),
    accentHover: Color(0xFF9C3008),
    ring: Color(0x80B93608),
    line: Color(0xFFD2D9E2),
    lineSoft: Color(0xFFE0E5EC),
    fill: Color(0xFFFFFFFF),
    fillHover: Color(0x0A000000),
    hot: Color(0xFF884B00),
    hotBg: Color(0x14884B00),
    ok: Color(0xFF596476),
    bad: Color(0xFFB33433),
    badBg: Color(0x14B33433),
    surface2: Color(0xFFF1F4F8),
    lineStrong: Color(0xFFA6B0C1),
    hotLine: Color(0x70884B00),
    okBg: Color(0x14596476),
    run: Color(0xFF006C59),
    runBg: Color(0x14006C59),
    termBg: Color(0xFFF1F4F8),
    ready: Color(0xFF1859AC),
    readyBg: Color(0x141859AC),
    terminal: _grandPrixLightTerminal,
    look: Look.grandPrix,
  );

  bool get racing => look == Look.grandPrix;

  /// 배경 그림이 켜졌을 때 실제 터미널과 설정 미리보기에 같은 농도를 쓴다.
  double get terminalOpacity => switch (look) {
    Look.mugunghwa => brightness == Brightness.dark ? .72 : .78,
    Look.grandPrix => brightness == Brightness.dark ? .80 : .86,
    Look.forest => brightness == Brightness.dark ? .82 : .86,
    _ => 1,
  };
  bool get hanji => look == Look.mugunghwa;

  /// 꽃잎색은 탐색과 입력 대기에, 비취색은 실행과 주요 버튼에 쓴다.
  Color get petalInk => brightness == Brightness.dark ? const Color(0xFFF48DA7) : const Color(0xFFCF5077);

  Color get navigation =>
      hanji ? (brightness == Brightness.dark ? const Color(0xFFDFAAA4) : const Color(0xFF934A40)) : accent;
  Color get question => hanji
      ? navigation
      : racing || look.scenery
      ? terminal.magenta
      : hot;
  Color get questionBg => racing || look.scenery || hanji ? question.withValues(alpha: 0.12) : hotBg;

  /// 모르는 상태는 muted.
  Color status(Status s) => switch (s) {
    Status.working => run,
    Status.starting => ready,
    Status.needsPermission => hot,
    Status.needsInput => question,
    Status.idle || Status.ended => ok,
    // 중지됨은 실패와 같은 빨강, 모양(■ / ✕)으로 구별한다 (2026-12-05).
    Status.failed || Status.stopped => bad,
    Status.unknown => muted,
  };

  // 테마는 두 벌을 통째로 바꾼다. 보간하지 않는다(중간 색이 의미 없다).
  @override
  Palette copyWith() => this;

  @override
  Palette lerp(covariant Palette? other, double t) => other == null || t < 0.5 ? this : other;
}

/// 그랑프리 터미널은 보드와 같은 바탕과 상태 색을 쓴다.
const _grandPrixDarkTerminal = TerminalTheme(
  cursor: Color(0xFFF2F4F7),
  selection: Color(0x80FF7948),
  foreground: Color(0xFFF2F4F7),
  background: Color(0xFF0C1422),
  black: Color(0xFF101929),
  red: Color(0xFFFF8780),
  green: Color(0xFF52DFBD),
  yellow: Color(0xFFFFC35A),
  blue: Color(0xFF80B8FF),
  magenta: Color(0xFFC0A4FF),
  cyan: Color(0xFF73E1FF),
  white: Color(0xFFD6DBE4),
  brightBlack: Color(0xFF9099AB),
  brightRed: Color(0xFFFF9E99),
  brightGreen: Color(0xFF78EACE),
  brightYellow: Color(0xFFFFD992),
  brightBlue: Color(0xFFACCFFF),
  brightMagenta: Color(0xFFD7C3FF),
  brightCyan: Color(0xFFA5EBFF),
  brightWhite: Color(0xFFFFFFFF),
  searchHitBackground: Color(0xFFFFC35A),
  searchHitBackgroundCurrent: Color(0xFFFF7948),
  searchHitForeground: Color(0xFF101216),
);

const _grandPrixLightTerminal = TerminalTheme(
  cursor: Color(0xFF191D26),
  selection: Color(0x40FF7948),
  foreground: Color(0xFF191D26),
  background: Color(0xFFF1F4F8),
  black: Color(0xFF191D26),
  red: Color(0xFFB33433),
  green: Color(0xFF006C59),
  yellow: Color(0xFF884B00),
  blue: Color(0xFF1859AC),
  magenta: Color(0xFF7145BB),
  cyan: Color(0xFF0E647D),
  white: Color(0xFF596476),
  brightBlack: Color(0xFF626D7D),
  brightRed: Color(0xFFB12727),
  brightGreen: Color(0xFF007258),
  brightYellow: Color(0xFF895100),
  brightBlue: Color(0xFF1A54BA),
  brightMagenta: Color(0xFF8337A5),
  brightCyan: Color(0xFF03697B),
  brightWhite: Color(0xFF596476),
  searchHitBackground: Color(0xFFFFE6B9),
  searchHitBackgroundCurrent: Color(0xFFFFC3AC),
  searchHitForeground: Color(0xFF191D26),
);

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

/// dancheong.nvim night ANSI 16색 (MIT, art220).
const _mugunghwaDarkTerminal = TerminalTheme(
  cursor: Color(0xFFD8DAE5),
  selection: Color(0xFF2E3951),
  foreground: Color(0xFFD8DAE5),
  background: Color(0xFF16181F),
  black: Color(0xFF232733),
  red: Color(0xFFE05A4E),
  green: Color(0xFF5FB573),
  yellow: Color(0xFFE5B567),
  blue: Color(0xFF5C9CD6),
  magenta: Color(0xFFA582D0),
  cyan: Color(0xFF4FB5AD),
  white: Color(0xFFD8DAE5),
  brightBlack: Color(0xFF5E657B),
  brightRed: Color(0xFFEB7F75),
  brightGreen: Color(0xFF7FCC92),
  brightYellow: Color(0xFFF0CC8F),
  brightBlue: Color(0xFF82B5E5),
  brightMagenta: Color(0xFFBDA0DD),
  brightCyan: Color(0xFF74CCC5),
  brightWhite: Color(0xFFF0F1F7),
  searchHitBackground: Color(0xFFE5B567),
  searchHitBackgroundCurrent: Color(0xFF4FB5AD),
  searchHitForeground: Color(0xFF16181F),
);

/// dancheong.nvim dawn ANSI 16색 (MIT, art220).
const _mugunghwaLightTerminal = TerminalTheme(
  cursor: Color(0xFF393D56),
  selection: Color(0xFFC8D3E6),
  foreground: Color(0xFF393D56),
  background: Color(0xFFFDFCF8),
  black: Color(0xFF393D56),
  red: Color(0xFFCE3224),
  green: Color(0xFF397B49),
  yellow: Color(0xFF936419),
  blue: Color(0xFF2C71B0),
  magenta: Color(0xFF8656C0),
  cyan: Color(0xFF337873),
  white: Color(0xFFDBD5C1),
  brightBlack: Color(0xFF5A6075),
  brightRed: Color(0xFFDE4D41),
  brightGreen: Color(0xFF428E54),
  brightYellow: Color(0xFFAA741D),
  brightBlue: Color(0xFF3383CB),
  brightMagenta: Color(0xFF956CC8),
  brightCyan: Color(0xFF3B8B85),
  brightWhite: Color(0xFFEEEADD),
  searchHitBackground: Color(0xFFF0CC8F),
  searchHitBackgroundCurrent: Color(0xFFC8D3E6),
  searchHitForeground: Color(0xFF393D56),
);

/// Everforest 기반. 풍경이 비치는 터미널에서도 명암을 유지하도록 조정한다.
const _forestDarkTerminal = TerminalTheme(
  cursor: Color(0xFFF4F1DD),
  selection: Color(0xFF543A48),
  foreground: Color(0xFFF4F1DD),
  background: Color(0xFF112724),
  black: Color(0xFF475258),
  red: Color(0xFFFF9994),
  green: Color(0xFFBDDD99),
  yellow: Color(0xFFDBBC7F),
  blue: Color(0xFF9BD5D0),
  magenta: Color(0xFFD4B8EC),
  cyan: Color(0xFF83C092),
  white: Color(0xFFF4F1DD),
  brightBlack: Color(0xFFB5C5BD),
  brightRed: Color(0xFFFF9994),
  brightGreen: Color(0xFFBDDD99),
  brightYellow: Color(0xFFDBBC7F),
  brightBlue: Color(0xFF9BD5D0),
  brightMagenta: Color(0xFFD4B8EC),
  brightCyan: Color(0xFF83C092),
  brightWhite: Color(0xFFF4F1DD),
  searchHitBackground: Color(0xFFDBBC7F),
  searchHitBackgroundCurrent: Color(0xFF9BD5D0),
  searchHitForeground: Color(0xFF112724),
);

/// 숲 라이트 터미널 색.
const _forestLightTerminal = TerminalTheme(
  cursor: Color(0xFF213F34),
  selection: Color(0xFFE0DCC7),
  foreground: Color(0xFF213F34),
  background: Color(0xFFFFFEF5),
  black: Color(0xFF213F34),
  red: Color(0xFF982927),
  green: Color(0xFF375729),
  yellow: Color(0xFF775003),
  blue: Color(0xFF1B5777),
  magenta: Color(0xFF72508D),
  cyan: Color(0xFF0D604B),
  white: Color(0xFF5F6C64),
  brightBlack: Color(0xFF53675C),
  brightRed: Color(0xFFD1332F),
  brightGreen: Color(0xFF6A7A00),
  brightYellow: Color(0xFFA07400),
  brightBlue: Color(0xFF2F7FA8),
  brightMagenta: Color(0xFFB0478F),
  brightCyan: Color(0xFF258A64),
  brightWhite: Color(0xFF829181),
  searchHitBackground: Color(0xFFEFD08A),
  searchHitBackgroundCurrent: Color(0xFFBDC3AF),
  searchHitForeground: Color(0xFF485359),
);

extension PaletteContext on BuildContext {
  /// 지금 테마의 토큰. 테마에 없으면 다크.
  Palette get pal => Theme.of(this).extension<Palette>() ?? Palette.dark;
}

/// 로고 모양: 기본 터미널, 무궁화 꽃, 숲 나무.
enum BrandMarkStyle { terminal, flower, tree, racing }

/// 테마 묶음마다 다른 모양과 글꼴. 색은 [Palette]에 있다.
@immutable
class Look {
  const Look({
    required this.xs,
    required this.sm,
    required this.md,
    required this.lg,
    required this.button,
    this.family,
    this.scenery = false,
    this.mark = BrandMarkStyle.terminal,
  });

  /// 모서리: 작은 칩 → 버튼·입력칸 → 카드 → 큰 상자.
  final double xs, sm, md, lg;

  /// 버튼 모서리. 숲은 알약.
  final double button;

  /// 화면 글꼴(코드·터미널 제외). 없으면 본문 글꼴(Pitwall Sans).
  final String? family;

  /// 창 아래 풍경(산·숲)과 시간대 하늘을 그린다. 그러면 사이드바·가운데는 바탕을 칠하지 않는다.
  final bool scenery;

  /// 사이드바 머리 로고 모양.
  final BrandMarkStyle mark;

  static const basic = Look(xs: 4, sm: 6, md: 8, lg: 12, button: 6);
  static const mugunghwa = Look(xs: 4, sm: 6, md: 8, lg: 12, button: 6, mark: BrandMarkStyle.flower);
  static const grandPrix = Look(xs: 4, sm: 6, md: 10, lg: 12, button: 6, mark: BrandMarkStyle.racing);
  static const forest = Look(
    xs: 6,
    sm: 10,
    md: 14,
    lg: 16,
    button: 9999,
    family: 'Gowun Dodum',
    scenery: true,
    mark: BrandMarkStyle.tree,
  );

  /// 지금 테마 묶음의 값. 앱이 테마를 바꿀 때 [PitwallApp]이 바꾸고 화면 전체를 다시 빌드한다.
  static Look current = basic;
}

/// radius (--r-*). 지금 테마 묶음([Look.current])의 값이다.
abstract final class R {
  static double get xs => Look.current.xs;
  static double get sm => Look.current.sm;
  static double get md => Look.current.md;
  static double get lg => Look.current.lg;
  static double get button => Look.current.button;
  static const pill = 9999.0;
}

/// 간격 (--s-*): 8px 배수, 필요할 때만 4
abstract final class S {
  static const s1 = 4.0;
  static const s2 = 8.0;
  static const s3 = 16.0;
  static const s4 = 24.0;
  static const topbarH = 49.0;
}

/// 폰트. 앱에 넣은 Pitwall Sans(줄인 Pretendard, 본문)와 JetBrains Mono(코드)를 쓰고,
/// 없으면 시스템 폰트로 대체한다. 정적 글꼴이라 510·590은 500·600으로 그린다.
/// 색을 주지 않으면 DefaultTextStyle(테마의 fg)을 따른다.
abstract final class F {
  static const sans = 'Pitwall Sans';
  static const sansFallback = ['Segoe UI', 'Malgun Gothic', 'Apple SD Gothic Neo'];
  static const mono = 'JetBrains Mono';
  static const monoFallback = ['Cascadia Code', 'Consolas', 'Malgun Gothic', 'Menlo', 'Apple SD Gothic Neo'];

  /// 본문 400, 강조 510, 제목·활성 590 (700 금지). 가변 폰트는 wght 축으로 정확한 값을 낸다.
  static TextStyle w(double weight) => TextStyle(
    fontWeight: weight >= 590 ? FontWeight.w600 : (weight >= 510 ? FontWeight.w500 : FontWeight.w400),
    fontVariations: [FontVariation('wght', weight)],
  );

  /// 테마 묶음에 글꼴([Look.family])이 있으면 그 글꼴, 없는 글자는 본문 글꼴이 그린다.
  static TextStyle text({double size = 14, double weight = 400, Color? color, double? height}) {
    final family = Look.current.family;
    return w(weight).copyWith(
      fontFamily: family ?? sans,
      fontFamilyFallback: family == null ? sansFallback : const [sans, ...sansFallback],
      fontSize: size,
      color: color,
      height: height,
    );
  }

  /// 제목. 글꼴이 있는 묶음은 한 단계 크게(굵기 하나뿐인 글꼴이라 크기로 구분).
  static TextStyle title({double size = 15, double weight = 590, Color? color, double? height}) {
    final family = Look.current.family;
    if (Look.current == Look.mugunghwa) {
      return text(size: size, weight: weight, color: color, height: height).copyWith(
        fontFamily: 'Batang',
        fontFamilyFallback: const ['AppleMyungjo', 'Noto Serif CJK KR', sans, ...sansFallback],
      );
    }
    if (family == null) return text(size: size, weight: weight, color: color, height: height);
    return TextStyle(
      fontFamily: family,
      fontFamilyFallback: const [sans, ...sansFallback],
      fontSize: size + 1,
      color: color,
      height: height,
    );
  }

  static TextStyle code({double size = 12, double weight = 400, Color? color}) => w(weight).copyWith(
    fontFamily: mono,
    fontFamilyFallback: monoFallback,
    fontSize: size,
    color: color,
  );
}
