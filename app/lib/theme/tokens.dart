// 기본 테마는 흑연색 바탕과 라벤더 강조색을 쓴다.
// 펫 테마는 캐릭터마다 한 가지 색과 풍경을 쓴다.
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

  /// 창 아래에 깔리는 펫 테마 원화. 없으면 그리지 않는다.
  final String? art;

  /// 모양·글꼴·풍경. 한 묶음의 라이트·다크는 같은 값을 쓴다.
  final Look look;

  /// 펫과 숲은 바탕 그림을 그대로 보이고 서킷은 접힌 띠와 같은 반투명 패널을 쓴다.
  Color? get sidebarFill => art != null ? null : panelFill;

  /// 접힌 띠·오른쪽 패널 바탕. 서킷은 글자 뒤에 반투명 패널을 둔다.
  Color? get panelFill => racing ? panel.withValues(alpha: .91) : look.scenery ? null : panel;

  /// 가운데 화면(Jira 화면 등) 바탕. 펫·숲·서킷은 배경이 보이게 비운다.
  Color? get mainFill => petTheme || racing || look.scenery ? null : bg;

  /// 흑연 다크. 터미널은 기존 드라큘라 색을 유지한다.
  static const dark = Palette(
    brightness: Brightness.dark,
    bg: Color(0xFF1E1F24),
    panel: Color(0xFF18191D),
    surface: Color(0xFF27292F),
    surfaceHover: Color(0xFF30323A),
    fg: Color(0xFFF3F3F6),
    fg2: Color(0xFFC6C6D0),
    muted: Color(0xFFB3B5BF),
    faint: Color(0xFFA1A3AF),
    brand: Color(0xFFB39AF8),
    onBrand: Color(0xFF18191D), // 밝은 보라 위에는 흰 글자보다 어두운 글자가 읽힌다
    accent: Color(0xFFB39AF8),
    accentHover: Color(0xFFC7B4FA),
    ring: Color(0x80B39AF8),
    line: Color(0x14FFFFFF),
    lineSoft: Color(0x0FFFFFFF), // 0.06
    fill: Color(0x08FFFFFF), // 0.03
    fillHover: Color(0x12FFFFFF), // 0.07
    hot: Color(0xFFFFB663),
    hotBg: Color(0x1FFFB663), // 0.12
    ok: Color(0xFF68C9A0),
    bad: Color(0xFFFF777D),
    badBg: Color(0x1FFF777D),
    terminal: _darkTerminal,
    surface2: Color(0xFF232429),
    lineStrong: Color(0x24FFFFFF), // 0.14
    hotLine: Color(0x52FFB663), // 0.32
    okBg: Color(0x1F68C9A0),
    run: Color(0xFFB39AF8),
    runBg: Color(0x24B39AF8),
    termBg: Color(0xFF21222C),
    ready: Color(0xFF86C9F4),
    readyBg: Color(0x2186C9F4),
  );

  /// 흑연 라이트. 흰 카드와 따뜻한 회색 바탕을 쓴다.
  static const light = Palette(
    brightness: Brightness.light,
    bg: Color(0xFFF8F8F6),
    panel: Color(0xFFEFEFEC),
    surface: Color(0xFFFFFFFF),
    surfaceHover: Color(0xFFF2F1F5),
    fg: Color(0xFF202127),
    fg2: Color(0xFF464751),
    muted: Color(0xFF585963),
    faint: Color(0xFF686973),
    brand: Color(0xFF694DBB),
    onBrand: Color(0xFFFFFFFF),
    accent: Color(0xFF694DBB),
    accentHover: Color(0xFF573CA6),
    ring: Color(0x80694DBB),
    line: Color(0x1924202A),
    lineSoft: Color(0x0D000000), // 0.05
    fill: Color(0xFFFFFFFF), // 카드는 배경보다 한 단계 밝은 흰 면
    fillHover: Color(0x0A000000), // 0.04
    hot: Color(0xFFA85209),
    hotBg: Color(0x1AA85209),
    ok: Color(0xFF24785B),
    bad: Color(0xFFB91C1C),
    badBg: Color(0x14B91C1C),
    terminal: _lightTerminal,
    surface2: Color(0xFFF4F4F2),
    lineStrong: Color(0x2424202A),
    hotLine: Color(0x47A85209), // 0.28
    okBg: Color(0x1424785B),
    run: Color(0xFF694DBB),
    runBg: Color(0x14694DBB),
    termBg: Color(0xFFFFFFFF),
    ready: Color(0xFF0E7490), // 흰 배경 대비 약 5.4:1
    readyBg: Color(0x140E7490),
  );

  static const pit = Palette(
    brightness: Brightness.light,
    bg: Color(0xFFF5F1FF),
    panel: Color(0xFFEDE6FC),
    surface: Color(0xFFFDFAFF),
    surfaceHover: Color(0xFFE4D9FB),
    fg: Color(0xFF2E2346),
    fg2: Color(0xFF51406C),
    muted: Color(0xFF65557B),
    faint: Color(0xFF725F86),
    brand: Color(0xFF673DB4),
    onBrand: Color(0xFFFFFFFF),
    accent: Color(0xFF673DB4),
    accentHover: Color(0xFF502A9C),
    ring: Color(0x80673DB4),
    line: Color(0x262E2346),
    lineSoft: Color(0x142E2346),
    fill: Color(0x0B673DB4),
    fillHover: Color(0x1C673DB4),
    hot: Color(0xFF904600),
    hotBg: Color(0x17B35800),
    ok: Color(0xFF216733),
    bad: Color(0xFFAB2744),
    badBg: Color(0x14AB2744),
    surface2: Color(0xFFEDE5FF),
    lineStrong: Color(0x482E2346),
    hotLine: Color(0x66B35800),
    okBg: Color(0x16216733),
    run: Color(0xFF673DB4),
    runBg: Color(0x18673DB4),
    termBg: Color(0xFFFDFAFF),
    ready: Color(0xFF245A9E),
    readyBg: Color(0x16245A9E),
    terminal: _pitTerminal,
    art: 'assets/theme/pets/pit.png',
    look: Look.pet,
  );

  static const pi = Palette(
    brightness: Brightness.light,
    bg: Color(0xFFEDFAF6),
    panel: Color(0xFFDEF4EA),
    surface: Color(0xFFFBFFFD),
    surfaceHover: Color(0xFFD3EEE4),
    fg: Color(0xFF133A35),
    fg2: Color(0xFF2F514A),
    muted: Color(0xFF46695F),
    faint: Color(0xFF557369),
    brand: Color(0xFF00685F),
    onBrand: Color(0xFFFFFFFF),
    accent: Color(0xFF00685F),
    accentHover: Color(0xFF005149),
    ring: Color(0x8000685F),
    line: Color(0x26133A35),
    lineSoft: Color(0x14133A35),
    fill: Color(0x0B00685F),
    fillHover: Color(0x1C00685F),
    hot: Color(0xFF904600),
    hotBg: Color(0x17B35800),
    ok: Color(0xFF216733),
    bad: Color(0xFFAB2744),
    badBg: Color(0x14AB2744),
    surface2: Color(0xFFDCF5E9),
    lineStrong: Color(0x48133A35),
    hotLine: Color(0x66B35800),
    okBg: Color(0x16216733),
    run: Color(0xFF00685F),
    runBg: Color(0x1800685F),
    termBg: Color(0xFFFBFFFD),
    ready: Color(0xFF245A9E),
    readyBg: Color(0x16245A9E),
    terminal: _piTerminal,
    art: 'assets/theme/pets/pi.png',
    look: Look.pet,
  );

  static const coni = Palette(
    brightness: Brightness.light,
    bg: Color(0xFFFFF5EB),
    panel: Color(0xFFFFEBDA),
    surface: Color(0xFFFFFCF6),
    surfaceHover: Color(0xFFFFE0C7),
    fg: Color(0xFF482C27),
    fg2: Color(0xFF694336),
    muted: Color(0xFF795746),
    faint: Color(0xFF876557),
    brand: Color(0xFFA54010),
    onBrand: Color(0xFFFFFFFF),
    accent: Color(0xFFA54010),
    accentHover: Color(0xFF853309),
    ring: Color(0x80A54010),
    line: Color(0x26482C27),
    lineSoft: Color(0x14482C27),
    fill: Color(0x0BA54010),
    fillHover: Color(0x1CA54010),
    hot: Color(0xFF904600),
    hotBg: Color(0x17B35800),
    ok: Color(0xFF216733),
    bad: Color(0xFFAB2744),
    badBg: Color(0x14AB2744),
    surface2: Color(0xFFFFEBD5),
    lineStrong: Color(0x48482C27),
    hotLine: Color(0x66B35800),
    okBg: Color(0x16216733),
    run: Color(0xFFA54010),
    runBg: Color(0x18A54010),
    termBg: Color(0xFFFFFCF6),
    ready: Color(0xFF245A9E),
    readyBg: Color(0x16245A9E),
    terminal: _coniTerminal,
    art: 'assets/theme/pets/coni.png',
    look: Look.pet,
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
    Look.pet => .90,
    Look.grandPrix => brightness == Brightness.dark ? .80 : .86,
    Look.forest => brightness == Brightness.dark ? .82 : .86,
    _ => 1,
  };
  bool get petTheme => look == Look.pet;

  Color get navigation => accent;
  Color get sidebarSelection => look == Look.basic ? accent.withValues(alpha: .12) : fillHover;
  Color get question => petTheme || racing || look.scenery ? terminal.magenta : hot;
  Color get questionBg => racing || look.scenery || petTheme ? question.withValues(alpha: 0.12) : hotBg;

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

const _pitTerminal = _PetTerminal(Color(0xFFFDFAFF), Color(0xFF2E2346), Color(0xFF673DB4), Color(0xFFE0D1FF));
const _piTerminal = _PetTerminal(Color(0xFFFBFFFD), Color(0xFF133A35), Color(0xFF00685F), Color(0xFFB8EBDB));
const _coniTerminal = _PetTerminal(Color(0xFFFFFCF6), Color(0xFF482C27), Color(0xFFA54010), Color(0xFFFFD9BD));

class _PetTerminal extends TerminalTheme {
  const _PetTerminal(Color paper, Color ink, Color accent, Color highlight)
    : super(
        cursor: accent,
        selection: highlight,
        foreground: ink,
        background: paper,
        black: ink,
        red: const Color(0xFFAF2843),
        green: const Color(0xFF196833),
        yellow: const Color(0xFF895008),
        blue: const Color(0xFF235BA7),
        magenta: const Color(0xFF913576),
        cyan: const Color(0xFF006975),
        white: const Color(0xFF525167),
        brightBlack: const Color(0xFF666479),
        brightRed: const Color(0xFFC1213C),
        brightGreen: const Color(0xFF087539),
        brightYellow: const Color(0xFF994800),
        brightBlue: const Color(0xFF235BBD),
        brightMagenta: const Color(0xFF9D288A),
        brightCyan: const Color(0xFF00687C),
        brightWhite: ink,
        searchHitBackground: const Color(0xFFFFDE8F),
        searchHitBackgroundCurrent: const Color(0xFFFFB985),
        searchHitForeground: ink,
      );
}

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

/// 로고 모양: 기본 터미널, 펫 발바닥, 숲 나무.
enum BrandMarkStyle { terminal, paw, tree, racing }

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
  static const pet = Look(xs: 6, sm: 9, md: 12, lg: 16, button: 12, mark: BrandMarkStyle.paw);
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
