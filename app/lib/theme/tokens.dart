// 기본 테마는 흑연색 바탕과 라벤더 강조색을 쓴다.
// 펫 테마는 캐릭터마다 한 가지 색과 풍경을 쓴다.
// 숲 테마도 한 쌍이다(호숫가 색 + 둥근 모양 + 시간대별 풍경, [Look.forest]).
// 위젯은 상수 대신 `context.pal`로 지금 테마의 값을 읽는다. 그림자는 쓰지 않는다.
// 모서리([R])와 제목 글꼴([F.title])은 테마 묶음마다 다르다: [Look.current]가 지금 값이다.

import 'package:material_ui/material_ui.dart';
import 'package:xterm2/xterm.dart' show TerminalTheme;

import '../api/types.dart';

// 원본 그림의 위에서 아래 순서다.
enum Panorama { aurora, sunset, midnight }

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
    this.panorama,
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

  final Panorama? panorama;

  /// 창 아래에 깔리는 펫 테마 원화. 없으면 그리지 않는다.
  final String? art;

  /// 모양·글꼴·풍경. 한 묶음의 라이트·다크는 같은 값을 쓴다.
  final Look look;

  /// 숲은 바탕 그림을 그대로 보이고 서킷은 접힌 띠와 같은 반투명 패널을 쓴다.
  Color? get sidebarFill => panelFill;

  /// 접힌 띠·오른쪽 패널 바탕. 서킷은 글자 뒤에 반투명 패널을 둔다.
  Color? get panelFill => panorama != null
      ? panel.withValues(alpha: .8)
      : racing
      ? panel.withValues(alpha: .91)
      : look.scenery
      ? null
      : panel;

  /// 가운데 화면(Jira 화면 등) 바탕. 펫·숲·서킷·파노라마는 배경이 보이게 비운다.
  Color? get mainFill => panorama != null || petTheme || racing || look.scenery ? null : bg;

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
    bg: Color(0xFFFBF8EC),
    panel: Color(0xFFF6F0DA),
    surface: Color(0xFFFFFDF6),
    surfaceHover: Color(0xFFEFE5C2),
    fg: Color(0xFF3E3010),
    fg2: Color(0xFF584724),
    muted: Color(0xFF705C26),
    faint: Color(0xFF766332),
    brand: Color(0xFF765900),
    onBrand: Color(0xFFFFFFFF),
    accent: Color(0xFF765900),
    accentHover: Color(0xFF604800),
    ring: Color(0x80765900),
    line: Color(0x263E3010),
    lineSoft: Color(0x143E3010),
    fill: Color(0x0B765900),
    fillHover: Color(0x1C765900),
    hot: Color(0xFF904600),
    hotBg: Color(0x17B35800),
    ok: Color(0xFF216733),
    bad: Color(0xFFAB2744),
    badBg: Color(0x14AB2744),
    surface2: Color(0xFFF7F0D9),
    lineStrong: Color(0x483E3010),
    hotLine: Color(0x66B35800),
    okBg: Color(0x16216733),
    run: Color(0xFF765900),
    runBg: Color(0x18765900),
    termBg: Color(0xFFFFFDF6),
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

  static const sketchbookLight = Palette(
    brightness: Brightness.light,
    bg: Color(0xFFE9E3D6),
    panel: Color(0xFFE4D5D0),
    surface: Color(0xFFEFE9DF),
    surfaceHover: Color(0xFFECD6CF),
    fg: Color(0xFF473342),
    fg2: Color(0xFF624B55),
    muted: Color(0xFF68505B),
    faint: Color(0xFF68505B),
    brand: Color(0xFF9B3452),
    onBrand: Color(0xFFFFFFFF),
    accent: Color(0xFF20636C),
    accentHover: Color(0xFF15505C),
    ring: Color(0x8020636C),
    line: Color(0x395D3946),
    lineSoft: Color(0x195D3946),
    fill: Color(0xFFEFE9DF),
    fillHover: Color(0x19AA3858),
    hot: Color(0xFF964813),
    hotBg: Color(0x15964813),
    ok: Color(0xFF356849),
    bad: Color(0xFFAA2838),
    badBg: Color(0x16AA2838),
    surface2: Color(0xFFE6DDCF),
    lineStrong: Color(0x655D3946),
    hotLine: Color(0x70964813),
    okBg: Color(0x16356849),
    run: Color(0xFF20636C),
    runBg: Color(0x1520636C),
    termBg: Color(0xFFE9E3D6),
    ready: Color(0xFF695193),
    readyBg: Color(0x16695193),
    terminal: _PetTerminal(
      Color(0xFFE9E3D6),
      Color(0xFF473342),
      Color(0xFF9B3452),
      Color(0xFFE7BECA),
    ),
    look: Look.sketchbook,
  );

  static const sketchbookDark = Palette(
    brightness: Brightness.dark,
    bg: Color(0xFF292535),
    panel: Color(0xFF231F2D),
    surface: Color(0xFF373143),
    surfaceHover: Color(0xFF493C51),
    fg: Color(0xFFFFF4E4),
    fg2: Color(0xFFEBD9DB),
    muted: Color(0xFFCBB9C6),
    faint: Color(0xFFBDAABA),
    brand: Color(0xFFFFA6B9),
    onBrand: Color(0xFF361A2B),
    accent: Color(0xFF8BDDDC),
    accentHover: Color(0xFFB5F2EB),
    ring: Color(0x808BDDDC),
    line: Color(0x38FFE5DA),
    lineSoft: Color(0x1AFFE5DA),
    fill: Color(0xFF373143),
    fillHover: Color(0x21FFA6B9),
    hot: Color(0xFFFFBD7E),
    hotBg: Color(0x1FFFBD7E),
    ok: Color(0xFFB5DB95),
    bad: Color(0xFFFF9693),
    badBg: Color(0x1FFF9693),
    surface2: Color(0xFF302B3B),
    lineStrong: Color(0x65FFE5DA),
    hotLine: Color(0x70FFBD7E),
    okBg: Color(0x1FB5DB95),
    run: Color(0xFF8BDDDC),
    runBg: Color(0x1F8BDDDC),
    termBg: Color(0xFF282A36),
    ready: Color(0xFFC5B6FF),
    readyBg: Color(0x1FC5B6FF),
    terminal: _darkTerminal,
    look: Look.sketchbook,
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

  static final midnight = _panorama(
    Panorama.midnight,
    ink: const Color(0xFFD2C8DE),
    bg: const Color(0xFF120F25),
    panel: const Color(0xFF1B1630),
    surface: const Color(0xFF241D3C),
    fg: const Color(0xFFFAF3FF),
    muted: const Color(0xFFBCB2D4),
    accent: const Color(0xFFFF80B4),
  );

  static final aurora = _panorama(
    Panorama.aurora,
    ink: const Color(0xFFC6CFDC),
    bg: const Color(0xFF081523),
    panel: const Color(0xFF0C1D2D),
    surface: const Color(0xFF11263A),
    fg: const Color(0xFFEEF7FF),
    muted: const Color(0xFFA2B9CD),
    accent: const Color(0xFF59E5D3),
  );

  static final sunset = _panorama(
    Panorama.sunset,
    ink: const Color(0xFFDACBC4),
    bg: const Color(0xFF241921),
    panel: const Color(0xFF301F28),
    surface: const Color(0xFF3B2933),
    fg: const Color(0xFFFFF6EB),
    muted: const Color(0xFFD2B5B5),
    accent: const Color(0xFFFFB179),
  );

  static Palette _panorama(
    Panorama scene, {
    required Color ink,
    required Color bg,
    required Color panel,
    required Color surface,
    required Color fg,
    required Color muted,
    required Color accent,
  }) {
    Color tint(double amount) => Color.lerp(surface, fg, amount)!;
    return Palette(
      panorama: scene,
      brightness: Brightness.dark,
      bg: bg,
      panel: panel,
      surface: surface,
      surfaceHover: tint(.08),
      fg: fg,
      fg2: Color.lerp(fg, muted, .4)!,
      muted: muted,
      faint: tint(.58),
      brand: accent,
      onBrand: bg,
      accent: accent,
      accentHover: Color.lerp(accent, fg, .25)!,
      ring: accent.withValues(alpha: .5),
      line: tint(.14),
      lineSoft: tint(.08),
      fill: surface,
      fillHover: const Color(0x12FFFFFF),
      hot: grandPrixDark.hot,
      hotBg: grandPrixDark.hotBg,
      ok: muted,
      bad: grandPrixDark.bad,
      badBg: grandPrixDark.badBg,
      surface2: panel,
      lineStrong: tint(.34),
      hotLine: grandPrixDark.hotLine,
      okBg: muted.withValues(alpha: .12),
      run: grandPrixDark.run,
      runBg: grandPrixDark.runBg,
      termBg: bg,
      ready: grandPrixDark.ready,
      readyBg: grandPrixDark.readyBg,
      terminal: TerminalTheme(
        cursor: accent,
        selection: accent.withValues(alpha: .26),
        foreground: ink,
        background: bg,
        black: panel,
        red: _grandPrixDarkTerminal.red,
        green: _grandPrixDarkTerminal.green,
        yellow: _grandPrixDarkTerminal.yellow,
        blue: _grandPrixDarkTerminal.blue,
        magenta: _grandPrixDarkTerminal.magenta,
        cyan: _grandPrixDarkTerminal.cyan,
        white: _grandPrixDarkTerminal.white,
        brightBlack: _grandPrixDarkTerminal.brightBlack,
        brightRed: _grandPrixDarkTerminal.brightRed,
        brightGreen: _grandPrixDarkTerminal.brightGreen,
        brightYellow: _grandPrixDarkTerminal.brightYellow,
        brightBlue: _grandPrixDarkTerminal.brightBlue,
        brightMagenta: _grandPrixDarkTerminal.brightMagenta,
        brightCyan: _grandPrixDarkTerminal.brightCyan,
        brightWhite: _grandPrixDarkTerminal.brightWhite,
        searchHitBackground: _grandPrixDarkTerminal.searchHitBackground,
        searchHitBackgroundCurrent: accent,
        searchHitForeground: _grandPrixDarkTerminal.searchHitForeground,
      ),
    );
  }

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
    Look.basic when panorama != null => .93,
    Look.pet => .90,
    Look.grandPrix => brightness == Brightness.dark ? .90 : .92,
    Look.forest => brightness == Brightness.dark ? .91 : .92,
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

/// 그랑프리는 남색 바탕에 청록과 주황을 부드럽게 맞춘다.
const _grandPrixDarkTerminal = TerminalTheme(
  cursor: Color(0xFFF2F4F7),
  selection: Color(0x60FF7948),
  foreground: Color(0xFFC6CFDC),
  background: Color(0xFF0C1422),
  black: Color(0xFF101929),
  red: Color(0xFFED9286),
  green: Color(0xFF7ACDB9),
  yellow: Color(0xFFE5B678),
  blue: Color(0xFF8CB6E5),
  magenta: Color(0xFFC0A4FF),
  cyan: Color(0xFF83C6DE),
  white: Color(0xFFBDC8DA),
  brightBlack: Color(0xFF959FB2),
  brightRed: Color(0xFFF2A498),
  brightGreen: Color(0xFF91D9C6),
  brightYellow: Color(0xFFECC88D),
  brightBlue: Color(0xFFA2C6EF),
  brightMagenta: Color(0xFFCDB9F3),
  brightCyan: Color(0xFF99D3E7),
  brightWhite: Color(0xFFD8E1EC),
  searchHitBackground: Color(0xFFFFC35A),
  searchHitBackgroundCurrent: Color(0xFFFF7948),
  searchHitForeground: Color(0xFF101216),
);

const _grandPrixLightTerminal = TerminalTheme(
  cursor: Color(0xFF191D26),
  selection: Color(0x40FF7948),
  foreground: Color(0xFF364253),
  background: Color(0xFFF1F4F8),
  black: Color(0xFF364253),
  red: Color(0xFFA2413A),
  green: Color(0xFF21604F),
  yellow: Color(0xFF804913),
  blue: Color(0xFF2F568A),
  magenta: Color(0xFF7145BB),
  cyan: Color(0xFF255B71),
  white: Color(0xFF4B586B),
  brightBlack: Color(0xFF556176),
  brightRed: Color(0xFFA5423B),
  brightGreen: Color(0xFF1A6655),
  brightYellow: Color(0xFF855018),
  brightBlue: Color(0xFF305A99),
  brightMagenta: Color(0xFF784A94),
  brightCyan: Color(0xFF206279),
  brightWhite: Color(0xFF505D70),
  searchHitBackground: Color(0xFFFFE6B9),
  searchHitBackgroundCurrent: Color(0xFFFFC3AC),
  searchHitForeground: Color(0xFF191D26),
);

/// Dracula 기반. 흰 본문과 형광 강조색의 밝기를 낮춘다.
const _darkTerminal = TerminalTheme(
  cursor: Color(0xFFF8F8F2),
  selection: Color(0x8044475A),
  foreground: Color(0xFFD1CFDB),
  background: Color(0xFF282A36),
  black: Color(0xFF21222C),
  red: Color(0xFFE88C90),
  green: Color(0xFF8FCC9C),
  yellow: Color(0xFFDBC887),
  blue: Color(0xFFB6A6DE),
  magenta: Color(0xFFDA97BE),
  cyan: Color(0xFF89C8D6),
  white: Color(0xFFC3C2D0),
  brightBlack: Color(0xFF9397AB),
  brightRed: Color(0xFFF09D9F),
  brightGreen: Color(0xFFA1D8AE),
  brightYellow: Color(0xFFE5D59B),
  brightBlue: Color(0xFFC6B7EA),
  brightMagenta: Color(0xFFE9ABCC),
  brightCyan: Color(0xFF9CD6E2),
  brightWhite: Color(0xFFE2E0E9),
  searchHitBackground: Color(0xFFFFB86C),
  searchHitBackgroundCurrent: Color(0xFFBD93F9),
  searchHitForeground: Color(0xFF282A36),
);

/// 흰 배경용 ANSI 16색 (VS Code 라이트 계열). 노랑·흰색 계열도 흰 배경에서 읽히게 어둡게.
const _lightTerminal = TerminalTheme(
  cursor: Color(0xFF1A1B1E),
  selection: Color(0x405E6AD2),
  foreground: Color(0xFF393B49),
  background: Color(0xFFFFFFFF),
  black: Color(0xFF393B49),
  red: Color(0xFF9F4248),
  green: Color(0xFF306D55),
  yellow: Color(0xFF815C20),
  blue: Color(0xFF405C9B),
  magenta: Color(0xFF894B88),
  cyan: Color(0xFF286776),
  white: Color(0xFF505461),
  brightBlack: Color(0xFF676B78),
  brightRed: Color(0xFFAC4048),
  brightGreen: Color(0xFF29735B),
  brightYellow: Color(0xFF875E1B),
  brightBlue: Color(0xFF395FA7),
  brightMagenta: Color(0xFF954990),
  brightCyan: Color(0xFF236E81),
  brightWhite: Color(0xFF595E6A),
  searchHitBackground: Color(0xFFFDE68A),
  searchHitBackgroundCurrent: Color(0xFFA5B4FC),
  searchHitForeground: Color(0xFF1A1B1E),
);

const _pitTerminal = _PetTerminal(Color(0xFFFDFAFF), Color(0xFF443B56), Color(0xFF673DB4), Color(0xFFE0D1FF));
const _piTerminal = _PetTerminal(Color(0xFFFFFDF6), Color(0xFF514427), Color(0xFF765900), Color(0xFFF3E2A8));
const _coniTerminal = _PetTerminal(Color(0xFFFFFCF6), Color(0xFF51403B), Color(0xFFA54010), Color(0xFFFFD9BD));

class _PetTerminal extends TerminalTheme {
  const _PetTerminal(Color paper, Color ink, Color accent, Color highlight)
    : super(
        cursor: accent,
        selection: highlight,
        foreground: ink,
        background: paper,
        black: ink,
        red: const Color(0xFF9D4053),
        green: const Color(0xFF356641),
        yellow: const Color(0xFF80511D),
        blue: const Color(0xFF365B91),
        magenta: const Color(0xFF913576),
        cyan: const Color(0xFF25616A),
        white: const Color(0xFF525167),
        brightBlack: const Color(0xFF605E74),
        brightRed: const Color(0xFFA44156),
        brightGreen: const Color(0xFF346C46),
        brightYellow: const Color(0xFF86501C),
        brightBlue: const Color(0xFF365C9C),
        brightMagenta: const Color(0xFF91467D),
        brightCyan: const Color(0xFF24636F),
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
  foreground: Color(0xFFD3D6C4),
  background: Color(0xFF112724),
  black: Color(0xFF475258),
  red: Color(0xFFE49C92),
  green: Color(0xFFB4CD92),
  yellow: Color(0xFFD7BA83),
  blue: Color(0xFF95C8C6),
  magenta: Color(0xFFD4B8EC),
  cyan: Color(0xFF8EC29E),
  white: Color(0xFFC4CFB9),
  brightBlack: Color(0xFFA0B2A9),
  brightRed: Color(0xFFEFAEA5),
  brightGreen: Color(0xFFC0D9A6),
  brightYellow: Color(0xFFE1CA94),
  brightBlue: Color(0xFFA9D6D0),
  brightMagenta: Color(0xFFD8C4E7),
  brightCyan: Color(0xFFA1D4B1),
  brightWhite: Color(0xFFE1E5D3),
  searchHitBackground: Color(0xFFDBBC7F),
  searchHitBackgroundCurrent: Color(0xFF9BD5D0),
  searchHitForeground: Color(0xFF112724),
);

/// 숲 라이트 터미널 색.
const _forestLightTerminal = TerminalTheme(
  cursor: Color(0xFF213F34),
  selection: Color(0xFFE0DCC7),
  foreground: Color(0xFF35483B),
  background: Color(0xFFFFFEF5),
  black: Color(0xFF35483B),
  red: Color(0xFF934038),
  green: Color(0xFF3A5B31),
  yellow: Color(0xFF75501A),
  blue: Color(0xFF285875),
  magenta: Color(0xFF72508D),
  cyan: Color(0xFF24604C),
  white: Color(0xFF4C5F54),
  brightBlack: Color(0xFF53675C),
  brightRed: Color(0xFFA44740),
  brightGreen: Color(0xFF486831),
  brightYellow: Color(0xFF835B1E),
  brightBlue: Color(0xFF326480),
  brightMagenta: Color(0xFF874C79),
  brightCyan: Color(0xFF246A54),
  brightWhite: Color(0xFF59675B),
  searchHitBackground: Color(0xFFEFD08A),
  searchHitBackgroundCurrent: Color(0xFFBDC3AF),
  searchHitForeground: Color(0xFF485359),
);

extension PaletteContext on BuildContext {
  /// 지금 테마의 토큰. 테마에 없으면 다크.
  Palette get pal => Theme.of(this).extension<Palette>() ?? Palette.dark;
}

/// 로고 모양: 기본과 파노라마는 앱 아이콘, 펫은 발바닥, 숲은 나무, 그랑프리는 레이싱 마크, 낙서장은 토끼.
enum BrandMarkStyle { appIcon, paw, tree, racing, bunny }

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
    this.mark = BrandMarkStyle.appIcon,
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
  static const sketchbook = Look(
    xs: 5,
    sm: 9,
    md: 13,
    lg: 18,
    button: 12,
    family: 'Gowun Dodum',
    mark: BrandMarkStyle.bunny,
  );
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

  static TextStyle code({double size = 12, double weight = 400, Color? color}) =>
      w(weight).copyWith(fontFamily: mono, fontFamilyFallback: monoFallback, fontSize: size, color: color);
}
