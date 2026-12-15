// 테마 바탕 층. 창 맨 아래 층에 그려서 사이드바 경계에 잘리지 않는다.
// 숲은 이 층에서 사이드바 바탕도 칠한다.
// - 펫: 캐릭터별 서킷 풍경을 아래에 맞춰 그린다.
// - 숲: 창 아래 전체 산·숲 + 시간대 하늘(낮은 위가 밝게, 밤은 별, 라이트 밤은 위가 어둡게).
//   움직이지 않는 그림이다. 시간대가 바뀔 때(하루 네 번)와 창 크기가 바뀔 때만 다시 그린다.

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme/day_phase.dart';
import '../theme/tokens.dart';

// 물리 픽셀 기준 확대 한도. 창 밖으로 잘리는 축도 이 한도를 넘지 않는다.
const _maxScale = 1.25;
const _circuitSize = Size(2172, 724);
const _petSize = Size(1254, 416);
const _lakeSize = Size(1536, 334);

Size _sceneSize(Size bounds, Size source, double dpr) {
  final limit = source * (_maxScale / dpr);
  return Size(math.min(bounds.width, limit.width), math.min(bounds.height, limit.height));
}

/// 확대 한도에 걸려 양옆에 여백이 생길 때만 하늘로 부드럽게 이어 준다.
Widget _blendSides(double windowWidth, double width, Widget child) {
  if (width >= windowWidth || width <= 0) return child;
  final edge = math.min(.18, (windowWidth - width) / width);
  return ShaderMask(
    blendMode: BlendMode.dstIn,
    shaderCallback: (rect) => LinearGradient(
      colors: const [Colors.transparent, Colors.white, Colors.white, Colors.transparent],
      stops: [0, edge, 1 - edge, 1],
    ).createShader(rect),
    child: child,
  );
}

/// 폭이 조금 바뀔 때마다 별도 이미지가 쌓이지 않도록 물리 픽셀 64개 단위로 올림한다.
int? themeDecodeWidth(double width, double dpr, int source) {
  if (!width.isFinite || width <= 0) return null;
  final pixels = (width * dpr / 64).ceil() * 64;
  return pixels >= source ? null : pixels;
}

/// 호수 원본은 1536×334다. 두 축 모두 화면보다 작아지지 않게 하고
/// 창 크기를 조절할 때마다 캐시가 늘지 않도록 256픽셀 단위로 올린다.
int? lakeDecodeWidth(double width, double height, double dpr) => _coverWidth(width, height, dpr, _lakeSize);

int? _coverWidth(double width, double height, double dpr, Size source) {
  final needed = math.max(width, height * source.aspectRatio) * dpr;
  if (!needed.isFinite || needed <= 0) return null;
  final pixels = (needed / 256).ceil() * 256;
  return pixels >= source.width ? null : pixels;
}

/// 시간대가 바뀔 때 겹쳐 넘어가는 시간.
const sceneryFade = Duration(milliseconds: 1400);

class ThemeArt extends StatefulWidget {
  const ThemeArt({super.key, required this.sidebarWidth, this.clock});

  /// 사이드바 폭(접혔으면 띠 폭). 이 폭만큼 panel 색 띠를 칠한다.
  final double sidebarWidth;

  /// 숲 풍경의 시간대. 없으면 PC 시계를 보는 시계를 스스로 만든다.
  final DayClock? clock;

  @override
  State<ThemeArt> createState() => _ThemeArtState();
}

class _ThemeArtState extends State<ThemeArt> {
  DayClock? _own;

  DayClock get _clock => widget.clock ?? (_own ??= DayClock());

  @override
  void dispose() {
    _own?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    if (p.panorama case final scene?) {
      return IgnorePointer(
        key: const ValueKey('panorama-scenery'),
        child: RepaintBoundary(
          child: LayoutBuilder(
            builder: (context, box) {
              // 해가 그림 폭의 19% 지점에 있어 사이드바가 넓으면 오른쪽으로 조금 옮긴다.
              final inset = scene == Panorama.sunset
                  ? ((widget.sidebarWidth - box.maxWidth * .13) / .81).clamp(0.0, box.maxWidth * .3)
                  : 0.0;
              final width = box.maxWidth - inset;
              return Align(
                alignment: Alignment.bottomRight,
                child: SizedBox(
                  width: width,
                  height: math.min(width / 3, box.maxHeight * .54),
                  child: DecoratedBox(
                    position: DecorationPosition.foreground,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [p.bg, p.bg.withValues(alpha: .68), p.bg.withValues(alpha: .12)],
                        stops: const [0, .26, .64],
                      ),
                    ),
                    // 소수점 좌표에서 그라데이션 밖으로 원본 한 줄이 새지 않게 한다.
                    child: Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: inset == 0
                          ? PanoramaArt(scene)
                          : DecoratedBox(
                              position: DecorationPosition.foreground,
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  colors: [p.bg, p.bg.withValues(alpha: 0)],
                                  stops: const [0, .12],
                                ),
                              ),
                              child: PanoramaArt(scene),
                            ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      );
    }
    if (p.racing) return _circuit(p);
    if (p.look.scenery) return _forest(p);
    final art = p.art;
    if (art == null) return const SizedBox.shrink();
    return IgnorePointer(
      child: RepaintBoundary(
        child: LayoutBuilder(
          builder: (context, box) {
            if (box.biggest.isEmpty) return const SizedBox.shrink();
            final dpr = MediaQuery.devicePixelRatioOf(context);
            // 넓은 창에서는 캐릭터의 귀와 발이 잘리지 않도록 가로 확대를 제한한다.
            final height = math.min(box.maxWidth * .49, box.maxHeight * .45);
            final size = _sceneSize(Size(math.min(box.maxWidth, height * _petSize.aspectRatio), height), _petSize, dpr);
            return Stack(
              fit: StackFit.expand,
              children: [
                ColoredBox(color: p.bg),
                Positioned(
                  left: (box.maxWidth - size.width) / 2,
                  bottom: 0,
                  width: size.width,
                  height: size.height,
                  child: _blendSides(
                    box.maxWidth,
                    size.width,
                    DecoratedBox(
                      position: DecorationPosition.foreground,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [p.bg, p.bg.withValues(alpha: .46), p.bg.withValues(alpha: .32)],
                          stops: const [0, .32, 1],
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Image.asset(
                          art,
                          key: const ValueKey('pet-scenery'),
                          fit: BoxFit.cover,
                          alignment: const Alignment(.44, .18),
                          cacheWidth: _coverWidth(size.width, size.height, dpr, _petSize),
                          excludeFromSemantics: true,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _panel(Palette p) => Positioned(
    left: 0,
    top: 0,
    bottom: 0,
    width: widget.sidebarWidth,
    child: ColoredBox(key: const ValueKey('theme-art-panel'), color: p.panel),
  );

  Widget _circuit(Palette p) {
    final dark = p.brightness == Brightness.dark;
    return RepaintBoundary(
      child: IgnorePointer(
        key: const ValueKey('circuit-scenery'),
        child: ListenableBuilder(
          listenable: _clock,
          builder: (context, _) {
            final phase = _clock.phase;
            final daytime = phase == DayPhase.dawn || phase == DayPhase.day;
            final strongTint = dark == daytime;
            final tint = switch (phase) {
              DayPhase.dawn => const Color(0xFFCD829B),
              DayPhase.day => const Color(0xFF459FEA),
              DayPhase.dusk => const Color(0xFF536AD6),
              DayPhase.night => const Color(0xFF174886),
            };
            final sky = Color.lerp(p.bg, tint, dark ? .17 : .10)!;
            // 세로 창은 차를 중심으로 좌우를 자르고, 넓은 창은 하늘을 먼저 잘라낸다.
            return AnimatedSwitcher(
              duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : sceneryFade,
              layoutBuilder: (current, previous) => Stack(fit: StackFit.expand, children: [...previous, ?current]),
              child: LayoutBuilder(
                key: ValueKey(phase),
                builder: (context, box) {
                  if (box.biggest.isEmpty) return const SizedBox.shrink();
                  final dpr = MediaQuery.devicePixelRatioOf(context);
                  final size = _sceneSize(
                    Size(box.maxWidth, math.min(box.maxWidth * .50, box.maxHeight * .54)),
                    _circuitSize,
                    dpr,
                  );
                  final height = size.height;
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [p.bg, sky, sky],
                            stops: [0, 1 - height / box.maxHeight, 1],
                          ),
                        ),
                      ),
                      Positioned(
                        left: (box.maxWidth - size.width) / 2,
                        width: size.width,
                        bottom: 0,
                        height: height,
                        child: _blendSides(
                          box.maxWidth,
                          size.width,
                          DecoratedBox(
                            position: DecorationPosition.foreground,
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                stops: const [0, .24, .59, .84, 1],
                                colors: [
                                  sky,
                                  sky.withValues(alpha: .80),
                                  p.bg.withValues(alpha: strongTint ? .52 : .28),
                                  p.bg.withValues(alpha: strongTint ? .36 : .14),
                                  p.bg.withValues(alpha: .46),
                                ],
                              ),
                            ),
                            child: ShaderMask(
                              key: const ValueKey('circuit-sky-fade'),
                              blendMode: BlendMode.dstIn,
                              shaderCallback: (rect) => const LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [Colors.transparent, Colors.transparent, Colors.white],
                                stops: [0, .025, .30],
                              ).createShader(rect),
                              child: Image.asset(
                                'assets/theme/circuit/${phase.name}.webp',
                                cacheWidth: _coverWidth(size.width, height, dpr, _circuitSize),
                                gaplessPlayback: true,
                                fit: BoxFit.cover,
                                alignment: const Alignment(.65, .58),
                                filterQuality: FilterQuality.medium,
                                excludeFromSemantics: true,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _sky(SkyLook sky, double width, double height, double dpr) {
    final dusk = sky.phase == DayPhase.dusk;
    final opacity = sky.dark ? (dusk ? .76 : .32) : (dusk ? .56 : .8);
    final ink = Colors.white.withValues(alpha: opacity);
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (rect) => LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          ink.withValues(alpha: opacity * .31),
          ink.withValues(alpha: opacity * .44),
          ink,
          ink,
          Colors.transparent,
        ],
        stops: const [0, .2, .48, .78, 1],
      ).createShader(rect),
      child: Image.asset(
        sky.skyAsset,
        key: const ValueKey('forest-sky'),
        cacheWidth: _coverWidth(width, height, dpr, Size(1536, dusk ? 648 : 508)),
        fit: BoxFit.cover,
        alignment: Alignment(sky.phase == DayPhase.dawn ? -.68 : .12, 0),
        excludeFromSemantics: true,
      ),
    );
  }

  Widget _lake(SkyLook sky, Size size, double dpr) {
    final ink = sky.dark && sky.phase != DayPhase.night ? const Color(0xBEFFFFFF) : Colors.white;
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (rect) => LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Colors.transparent, ink],
        stops: const [0, .28],
      ).createShader(rect),
      child: Image.asset(
        sky.asset,
        key: ValueKey('lake-${sky.id}'),
        cacheWidth: lakeDecodeWidth(size.width, size.height, dpr),
        gaplessPlayback: true,
        width: size.width,
        height: size.height,
        fit: BoxFit.cover,
        alignment: const Alignment(0, .55),
        filterQuality: FilterQuality.medium,
        excludeFromSemantics: true,
      ),
    );
  }

  Widget _forest(Palette p) {
    final dark = p.brightness == Brightness.dark;
    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          _panel(p),
          Positioned.fill(
            child: IgnorePointer(
              key: const ValueKey('forest-scenery'),
              child: ListenableBuilder(
                listenable: _clock,
                builder: (context, _) {
                  final sky = SkyLook.of(_clock.phase, dark: dark);
                  return AnimatedSwitcher(
                    duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : sceneryFade,
                    layoutBuilder: (current, previous) =>
                        Stack(fit: StackFit.expand, children: [...previous, ?current]),
                    child: LayoutBuilder(
                      key: ValueKey(sky.id),
                      builder: (context, box) {
                        if (box.biggest.isEmpty) return const SizedBox.shrink();
                        final dpr = MediaQuery.devicePixelRatioOf(context);
                        final size = _sceneSize(
                          Size(box.maxWidth, math.min(box.maxHeight * .48, box.maxWidth * .26)),
                          _lakeSize,
                          dpr,
                        );
                        // 산등성이 위에서 하늘과 호수 그림을 겹쳐 경계를 감춘다.
                        final skyHeight = box.maxHeight - size.height * .65;
                        return CustomPaint(
                          isComplex: true,
                          painter: ForestScenePainter(sky),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              if (sky.phase != DayPhase.night)
                                Positioned(
                                  top: 0,
                                  left: 0,
                                  right: 0,
                                  height: skyHeight,
                                  child: _sky(sky, box.maxWidth, skyHeight, dpr),
                                ),
                              Align(
                                alignment: Alignment.bottomCenter,
                                child: _blendSides(box.maxWidth, size.width, _lake(sky, size, dpr)),
                              ),
                              Positioned(
                                left: 0,
                                bottom: 0,
                                width: widget.sidebarWidth + 48,
                                height: 76,
                                child: CustomPaint(painter: _ForestFooter(p.panel)),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// 풍경의 밝기와 관계없이 하단 상태와 설정 버튼을 읽을 수 있도록 모서리만 감싼다.
class _ForestFooter extends CustomPainter {
  const _ForestFooter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    canvas.scale(size.width, size.height);
    const bounds = Rect.fromLTWH(0, 0, 1, 1);
    canvas.drawRect(
      bounds,
      Paint()
        ..shader = RadialGradient(
          center: Alignment.bottomLeft,
          radius: 1,
          colors: [color, color.withValues(alpha: .9), color.withValues(alpha: 0)],
          stops: const [0, .76, 1],
        ).createShader(bounds),
    );
  }

  @override
  bool shouldRepaint(_ForestFooter old) => color != old.color;
}

String lakeAsset(DayPhase phase) => 'assets/theme/lake/${phase.name}.webp';

/// 하늘과 호수 원화는 시간대별로 공유하고 밝기에 따라 색과 농도를 조절한다.
@immutable
class SkyLook {
  const SkyLook._(this.phase, this.dark, this.lift, this.glow, this.stars);
  final DayPhase phase;
  final bool dark;
  final Color? lift;
  final Color glow;
  final int stars;

  String get id => '${phase.name}-${dark ? 'dark' : 'light'}';
  String get asset => lakeAsset(phase);
  String get skyAsset => 'assets/theme/lake/${phase.name}-sky.webp';

  Color get horizon => switch (phase) {
    DayPhase.dawn => Color(dark ? 0xff785366 : 0xffffd6bc),
    DayPhase.day => Color(dark ? 0xff385f80 : 0xffb8e0f8),
    DayPhase.dusk => Color(dark ? 0xff713d42 : 0xffffbb85),
    DayPhase.night => Color(dark ? 0xff081b30 : 0xff637c9c),
  };

  static SkyLook of(DayPhase phase, {required bool dark}) => switch (phase) {
    DayPhase.dawn => SkyLook._(phase, dark, const Color(0x0EEAA0A5), const Color(0xFFF8B493), 0),
    DayPhase.day => SkyLook._(phase, dark, Color(dark ? 0x0EB8E5DA : 0x60FFFFFF), const Color(0xFF8FDACC), 0),
    DayPhase.dusk => SkyLook._(phase, dark, const Color(0x11844665), const Color(0xFFFFA46D), 70),
    DayPhase.night => SkyLook._(phase, dark, dark ? null : const Color(0x152E3B48), const Color(0xFF74A0F0), 170),
  };

  // 같은 시간대에는 창을 다시 그려도 별이 움직이지 않는다.
  Iterable<Offset> starPositions(Size size) sync* {
    final random = math.Random(105);
    for (var i = 0; i < stars; i++) {
      yield Offset(random.nextDouble() * size.width, random.nextDouble() * size.height * .68);
    }
  }
}

class ForestScenePainter extends CustomPainter {
  const ForestScenePainter(this.sky);
  final SkyLook sky;
  DayPhase get phase => sky.phase;
  bool get dark => sky.dark;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final bounds = Offset.zero & size;
    canvas.drawRect(
      bounds,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            sky.horizon.withValues(alpha: 0),
            sky.horizon.withValues(alpha: .22),
            sky.horizon.withValues(alpha: .96),
          ],
          stops: const [.05, .3, .65],
        ).createShader(bounds),
    );
    if (sky.lift case final tint?) {
      canvas.drawRect(
        bounds,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [tint, tint.withValues(alpha: 0)],
            stops: const [0, .6],
          ).createShader(bounds),
      );
    }
    void halo(Offset center, double radius, Color color, double opacity) {
      final rect = Rect.fromCircle(center: center, radius: radius);
      canvas.drawCircle(
        center,
        radius,
        Paint()
          ..shader = RadialGradient(
            colors: [
              color.withValues(alpha: opacity),
              color.withValues(alpha: 0),
            ],
          ).createShader(rect),
      );
    }

    final tone = dark ? sky.glow : Color.lerp(sky.glow, const Color(0xFF245C61), .45)!;
    halo(Offset(size.width * .72, -size.height * .045), size.shortestSide * .55, tone, dark ? .20 : .105);
    halo(Offset(size.width * .09, size.height * .22), size.shortestSide * .41, tone, dark ? .085 : .06);
    final ink = Paint();
    final star = Color(dark ? 0xFFFFEAC1 : 0xFF305F62);
    final random = math.Random(22);
    for (final point in sky.starPositions(size)) {
      final large = random.nextDouble() < .09;
      final opacity = (phase == DayPhase.dusk ? .55 : 1.0) * (dark ? 1.0 : .72) * (.22 + random.nextDouble() * .51);
      ink.color = star.withValues(alpha: opacity);
      canvas.drawCircle(point, large ? 1.18 : .45 + random.nextDouble() * .55, ink);
      if (large) {
        halo(point, 9, star, opacity * .23);
        ink.strokeWidth = .6;
        canvas.drawLine(point.translate(-3, 0), point.translate(3, 0), ink);
        canvas.drawLine(point.translate(0, -3.5), point.translate(0, 3.5), ink);
      }
    }
  }

  @override
  bool shouldRepaint(ForestScenePainter old) => old.phase != phase || old.dark != dark;
}

// 세 장면을 한 번만 디코딩하고 경계가 비치지 않도록 각 띠의 위아래 2픽셀을 제외한다.
class PanoramaArt extends StatelessWidget {
  const PanoramaArt(this.scene, {super.key});
  final Panorama scene;

  @override
  Widget build(BuildContext context) => FittedBox(
    fit: BoxFit.cover,
    alignment: scene == Panorama.sunset ? const Alignment(-.85, .35) : const Alignment(.65, .35),
    clipBehavior: Clip.hardEdge,
    child: SizedBox(
      width: 1254,
      height: 414,
      child: Stack(
        children: [
          Positioned(
            top: -2.0 - 418 * scene.index,
            left: 0,
            width: 1254,
            height: 1254,
            child: Image.asset('assets/theme/panorama/scenes.png', excludeFromSemantics: true),
          ),
        ],
      ),
    ),
  );
}
