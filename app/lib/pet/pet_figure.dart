// 펫 그림과 움직임.
// 내장 펫은 활성 창에서 화면 갱신에 맞춘다. 휴식·고부하·사용자 그림은 공용 박자를 따른다.
// 포커스를 잃거나 입력 대기 시간이 지나면 마지막 자세를 유지하고 다시 그리지 않는다.
// 시스템이 애니메이션 줄이기를 켰으면 원래 그림 한 장으로 정지.
// done은 한 번 뛰고 멈춘다.
// 층 그림과 정지 그림(층 없는 SVG, 애니메이션 줄이기의 한 장)은 처음 한 번 비트맵으로 굽는다
// (Impeller는 RepaintBoundary를 캐시하지 않아, 그림 안의 마스크·블러를 창이 다시 그려질 때마다 다시 그렸다.
// DESIGN.md 13장 2026-12-01). 구운 비트맵은 (층인지, 그림, 크기, dpr)마다 최근 몇 벌을 두고, 새로 굽는 동안은
// 바로 전 비트맵을 그린다(상태별 그림이 바뀔 때마다 SvgPicture로 떨어지지 않게). 구운 것이 하나도 없을 때만 SvgPicture.

import 'dart:async' show Timer;
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/scheduler.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import '../diag/diag_recorder.dart';
import '../theme/tokens.dart';
import '../ui/beat.dart';
import '../ui/frame_cost.dart';
import 'crew_painter.dart';
import 'mong_motion.dart';
import 'mong_player.dart';
import 'pet_affine.dart';
import 'pet_anim.dart';
import 'pet_mood.dart';
import 'pet_pacer.dart';
import 'pet_settings.dart';

Widget crewPicture(
  BuiltinPet pet,
  PetMood mood,
  double size, {
  ValueListenable<double>? clock,
  double start = 0,
  MongMotion? mongMotion,
  bool continuing = false,
}) {
  final motion = pet == BuiltinPet.mong && clock != null ? mongMotion : null;
  final name = motion?.row == null ? pet.name : 'mong-actions';
  final asset = 'assets/pets/$name-${mood.name}.png';
  final original = Image.asset(
    asset,
    width: size,
    height: size,
    // 원화 묶음이 바뀔 때 이전 그림을 새 좌표로 잘라 그리지 않는다.
    key: ValueKey(asset),
    gaplessPlayback: true,
    excludeFromSemantics: true,
    frameBuilder: (context, child, frame, sync) {
      if (frame == null || child is! RawImage || child.image == null) return child;
      return CustomPaint(
        size: Size.square(size),
        painter: CrewPainter(image: child.image!, pet: pet, mood: mood, clock: clock, start: start, mongMotion: motion),
      );
    },
    errorBuilder: (_, _, _) => SizedBox.square(dimension: size),
  );
  if (motion == null || clock == null) return original;
  return MongPlayer(motion: motion, continuing: continuing, size: size, clock: clock, start: start, fallback: original);
}

/// 가져온 그림이 없거나 읽히지 않을 때 기본 펫(쉬는 몽이)을 보여 준다.
Widget builtinPetPicture(double size) =>
    KeyedSubtree(key: const ValueKey('pet-builtin'), child: crewPicture(BuiltinPet.mong, PetMood.idle, size));

/// 가져온 SVG(검사·정리된 글자). 그리기에 실패하면 조용히 내장 펫.
Widget petPicture(String? svg, double size) {
  if (svg == null) return builtinPetPicture(size);
  return SvgPicture.string(
    svg,
    key: const ValueKey('pet-custom'),
    width: size,
    height: size,
    fit: BoxFit.contain,
    errorBuilder: (_, _, _) => builtinPetPicture(size),
  );
}

/// 펫을 한 장씩 그리는 박자 간격. 움직이는 SVG가 있거나 idle이 아니면 매 박자(초당 24장),
/// 움직이는 SVG 없는 idle은 고리와 같은 [Beat.slow]박자마다(초당 12장). 초당 12장·4장은 끊겨 보였다(2026-12-13).
/// 초당 15장은 고리와 박자가 어긋나 창을 두 배로 그렸다(2026-12-05): 박자를 나눠 같은 프레임에 모은다.
/// 창 한 장 그리기가 무거운 PC([FrameCost.heavy])면 예전 그대로 초당 6장·4장.
int petFrameBeats(PetMood mood, {required bool animatedSvg, bool heavy = false}) =>
    animatedSvg || mood != PetMood.idle ? (heavy ? 4 : 1) : (heavy ? 6 : Beat.slow);

Duration petFrameInterval(PetMood mood, {required bool animatedSvg, bool heavy = false}) =>
    Beat.interval * petFrameBeats(mood, animatedSvg: animatedSvg, heavy: heavy);

/// 지금 돌고 있는 펫 시계 수. 테스트가 "멈췄다(프레임을 요청하지 않는다)"를 확인하는 데 쓴다.
@visibleForTesting
int debugPetClocksRunning = 0;

Duration petPeriod(PetMood mood) => switch (mood) {
  PetMood.working => const Duration(milliseconds: 1600),
  PetMood.waiting => const Duration(milliseconds: 1400),
  PetMood.idle => const Duration(milliseconds: 3200),
  PetMood.done => const Duration(milliseconds: 1100),
};

/// 진행도 [t](0~1)에서 위로 뜬 높이(px), 크기 배율, 불투명도. 높이는 펫 크기 [size]에 비례한다.
/// [damped]: SVG가 스스로 움직이면 상태 움직임은 절반만 얹는다(둘이 겹쳐 어지럽지 않게).
/// 초당 장 수(노트북 부담)는 그대로 두고 한 장 사이에 튀는 폭을 크기의 2.5% 이하로 둔다: 폭은 작게, 주기는 길게,
/// waiting도 바닥에서 꺾이지 않는 물결로. [heavy](무거운 PC, 초당 6장)는 폭을 반으로 줄인다.
({double lift, double scale, double opacity}) petPose(PetMood mood, double t, {required double size, bool damped = false, bool heavy = false}) {
  final wave = 0.5 - 0.5 * math.cos(2 * math.pi * t); // 0 → 1 → 0
  final hop = math.sin(math.pi * t); // 0 → 1 → 0 (반주기, done 한 번)
  final (lift, scale, opacity) = switch (mood) {
    PetMood.working => (0.04 * wave, 1.0, 1.0),
    PetMood.waiting => (0.08 * wave, 1.04, 1.0),
    PetMood.idle => (0.03 * wave, 0.95 + 0.05 * wave, 0.9),
    PetMood.done => (0.10 * hop, 1.0, 1.0),
  };
  final k = (damped ? 0.5 : 1.0) * (heavy ? 0.5 : 1.0);
  return (lift: lift * size * k, scale: 1 + (scale - 1) * k, opacity: opacity);
}

/// [mood]에서 펫 윗변이 가장 높이 올라가는 정도(px, 뜬 높이 + 바닥 기준으로 커진 만큼).
/// 말풍선을 이만큼 띄워야 뛰는 펫이 말풍선을 덮지 않는다. 줄이지 않은(undamped) 값이라 넉넉하다.
double petPeakRise(PetMood mood, double size) {
  final pose = petPose(mood, 0.5, size: size);
  return pose.lift + (pose.scale - 1) * size;
}

Matrix4 _matrix4(PetAffine m) => Matrix4(m.a, m.b, 0, 0, m.c, m.d, 0, 0, 0, 0, 1, 0, m.e, m.f, 0, 1);

/// 구운 비트맵 전체(층 모두)의 픽셀 예산. RGBA라 약 48MB.
const petBakeBudgetPixels = 12 * 1024 * 1024;

/// 굽는 비트맵 한 변의 픽셀 수. 화면 픽셀(`size × dpr`)의 1.25배로 굽는다:
/// 상태 움직임(대기 1.08배, 위로 뜰 때 소수 픽셀 이동)과 층 애니메이션(확대·회전)이 비트맵을 늘리거나
/// 다시 보간하므로, 화면 크기 그대로 구우면 흐리고 계단이 진다. 줄여 그리는 쪽은 밉맵(medium)이라 선명하다.
/// 2배였을 때는 층 32장 펫이 매 프레임 텍스처를 4배 읽었다(2026-12-02 측정).
/// [count]장 합이 [petBakeBudgetPixels]를 넘으면 줄이되 화면 픽셀 밑으로는 내리지 않는다.
int petBakePixels(double size, double dpr, int count) {
  final screen = math.max(1, (size * dpr).round());
  final budget = math.sqrt(petBakeBudgetPixels / math.max(1, count)).floor();
  return math.max(screen, math.min((screen * 1.25).round(), budget));
}

/// 사진(`<image>`의 `data:image/…`)이 든 SVG를 구울 때 먼저 그리는 임시 캔버스 한 변의 상한(RGBA 약 16MB, 굽는 동안만).
const petBakeScratchPixels = 2048;

/// 사진이 든 SVG를 [px]로 구울 때 크게 그리는 배수(2의 거듭제곱, 최대 16). flutter_svg(vector_graphics)는
/// 그림 속 사진을 보간 없이(가장 가까운 픽셀) 그려서, 1080px 사진을 수백 px로 구우면 픽셀을 건너뛰어 자글자글했다.
/// 사진에 가까운 크기로 그린 뒤 반씩 줄이면(쌍선형 = 2×2 평균) 부드럽다. 결과 비트맵 크기는 같다.
int petBakeSupersample(int px) {
  var k = 1;
  while (k < 16 && px * k * 2 <= petBakeScratchPixels) {
    k *= 2;
  }
  return k;
}

final _rasterImage = RegExp(r'''href\s*=\s*["']\s*data:image/''', caseSensitive: false);

/// SVG 안에 사진이 있는지.
bool petSvgHasRaster(String svg) => _rasterImage.hasMatch(svg);

/// 층 SVG를 [size]×[size] 칸에 굽는다 ([bakePetSvgs]).
Future<List<ui.Image>> bakePetLayers(List<PetArtLayer> layers, double size, double dpr) => bakePetSvgs(
  [for (final l in layers) SvgStringLoader(l.svg)],
  size,
  dpr,
  raster: {for (var i = 0; i < layers.length; i++) if (petSvgHasRaster(layers[i].svg)) i},
);

/// SVG들을 [size]×[size] 칸(`BoxFit.contain`, 가운데, viewport로 자름 — `SvgPicture`와 같은 배치)에
/// [petBakePixels] 픽셀 비트맵으로 굽는다. 하나라도 실패하면 만든 것을 버리고 오류를 낸다.
/// 한 프레임에 한 장: 장 사이마다 [nextFrame](기본 다음 프레임 끝)을 기다린다.
/// [raster]는 사진이 든 장의 번호: 크게 그린 뒤 줄인다([petBakeSupersample]).
Future<List<ui.Image>> bakePetSvgs(
  List<SvgLoader<Object?>> loaders,
  double size,
  double dpr, {
  Set<int> raster = const {},
  Future<void> Function()? nextFrame,
}) async {
  final px = petBakePixels(size, dpr, loaders.length);
  final out = <ui.Image>[];
  try {
    for (var i = 0; i < loaders.length; i++) {
      if (out.isNotEmpty) await (nextFrame ?? () => SchedulerBinding.instance.endOfFrame)();
      final info = await vg.loadPicture(loaders[i], null);
      try {
        final w = info.size.width, h = info.size.height;
        if (!(w > 0 && h > 0)) throw StateError('empty pet layer');
        final big = px * (raster.contains(i) ? petBakeSupersample(px) : 1);
        final s = math.min(big / w, big / h);
        final rec = ui.PictureRecorder();
        Canvas(rec)
          ..translate((big - w * s) / 2, (big - h * s) / 2)
          ..scale(s)
          ..clipRect(Offset.zero & info.size)
          ..drawPicture(info.picture);
        final pic = rec.endRecording();
        var image = await _toImage(pic, big);
        // 반씩 줄인다. 쌍선형으로 정확히 반이면 2×2 평균이라 밉맵 없이도 고르다.
        for (var side = big; side > px; ) {
          final next = side ~/ 2;
          final half = _halve(image, next);
          image.dispose();
          image = await half;
          side = next;
        }
        out.add(image);
      } finally {
        info.picture.dispose();
      }
    }
  } catch (_) {
    for (final i in out) {
      i.dispose();
    }
    rethrow;
  }
  return out;
}

Future<ui.Image> _toImage(ui.Picture pic, int side) async {
  try {
    return await pic.toImage(side, side);
  } finally {
    pic.dispose();
  }
}

Future<ui.Image> _halve(ui.Image image, int side) {
  final rec = ui.PictureRecorder();
  Canvas(rec).drawImageRect(
    image,
    Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
    Rect.fromLTWH(0, 0, side.toDouble(), side.toDouble()),
    Paint()..filterQuality = FilterQuality.low,
  );
  return _toImage(rec.endRecording(), side);
}

/// 펫 위젯 하나가 들고 있는 구운 비트맵 벌 수 상한과 픽셀 합 상한.
/// 상태 셋(working·waiting·done 등)을 오가도 다시 굽지 않을 만큼만 둔다.
const petBakeCacheEntries = 3;
const petBakeCacheBudgetPixels = 2 * petBakeBudgetPixels;

/// flutter_svg 전역 캐시(컴파일한 SVG 바이트) 상한. 기본 32MB는 층마다 넣은 바이트를 구운 뒤에도 들고 있다.
/// 펫만 SVG를 쓰고 한 번 구우면 다시 읽지 않으므로 작게 둔다.
const petSvgCacheBytes = 4 * 1024 * 1024;

/// 구운 비트맵의 기준: 층인지, 가져온 그림, 크기, dpr.
typedef _BakeKey = (bool, PetArt, double, double);

class PetFigure extends StatefulWidget {
  const PetFigure({super.key, required this.mood, required this.art, required this.size, this.crew});
  final BuiltinPet? crew;
  final PetMood mood;

  /// 가져온 그림. null이면 내장 펫.
  final PetArt? art;
  final double size;

  @override
  State<PetFigure> createState() => _PetFigureState();
}

class _PetFigureState extends State<PetFigure> with WidgetsBindingObserver {
  late final AppLifecycleListener _life;

  /// 펫 시계(초): 움직인 시간의 합. 멈춘 동안은 흐르지 않는다. 그린 장마다 한 번 바뀐다.
  final _clock = ValueNotifier<double>(0);

  /// 지금 상태 움직임이 시작된 시계 값, SVG 애니메이션 0초인 시계 값.
  double _moodStart = 0;
  double _svgStart = 0;
  late final _mongMotions = MongMotions();
  MongMotion? _mongMotion;
  bool _mongContinuing = false;

  /// 도는 중이면 박자를 듣고([_onBeat]), 깨운 뒤 그 프레임 시각을 받을 콜백 id.
  bool _running = false;
  bool _onBeat = false;
  int? _frameCallback;

  /// 고주사율 화면에서 다음 장을 기다리는 타이머([PetPacer]). 기다린 뒤 그린 장은 간격을 검사한다.
  Timer? _pace;
  bool _paced = false;

  /// 요청한 장이 갱신에 맞춰 그리는 흐름에서 나왔는지. 흐름 안에서 이어진 장끼리만 간격을 본다.
  bool _chained = false;
  Duration? _lastStamp;
  final _pacer = PetPacer();

  /// 이번에 돌기 시작한 프레임 시각에서 그때의 시계 값을 뺀 것. 시계 = 프레임 시각 − 이 값.
  Duration? _origin;

  bool _visibleInTree = true;
  bool _reduce = false;
  AppLifecycleState? _life0;

  /// 구운 비트맵. 층이면 층마다 하나, 정지 그림이면 한 장. 삽입 순서 = 오래 안 쓴 순서(LRU).
  final _cache = <_BakeKey, List<ui.Image>>{};

  /// 굽는 중인 기준들. 같은 기준을 두 번 굽지 않는다.
  final _baking = <_BakeKey>{};

  /// 굽지 못한 기준. 빌드마다 다시 굽지 않는다(몇 개만 기억한다).
  final _failed = <_BakeKey>{};

  /// 지금 그려야 할 기준과, 실제로 그리고 있는 구운 기준(새 것을 굽는 동안은 바로 전 것).
  _BakeKey? _want;
  _BakeKey? _shown;
  bool _disposed = false;

  void _ensureBaked(_BakeKey key) {
    _want = key;
    if (_shown == key) return;
    final hit = _cache.remove(key);
    if (hit != null) {
      _cache[key] = hit; // 최근에 씀
      _shown = key;
      return;
    }
    if (_failed.contains(key) || !_baking.add(key)) return;
    final (layered, art, size, dpr) = key;
    final svgs = layered ? [for (final l in art.layers) l.svg] : [art.svg];
    final loaders = [for (final svg in svgs) SvgStringLoader(svg)];
    final raster = {for (var i = 0; i < svgs.length; i++) if (petSvgHasRaster(svgs[i])) i};
    // 위젯이 없어지면 남은 장을 굽지 않는다(구운 장은 bakePetSvgs가 버린다).
    Future<void> nextFrame() async {
      await SchedulerBinding.instance.endOfFrame;
      if (_disposed) throw StateError('pet figure disposed');
    }

    bakePetSvgs(loaders, size, dpr, raster: raster, nextFrame: nextFrame).then(
      (images) {
        _baking.remove(key);
        if (_disposed) {
          _disposeAll(images);
          return;
        }
        _cache[key] = images;
        if (_want == key && mounted) setState(() => _shown = key);
        _evict();
      },
      onError: (Object _) {
        // 굽지 못하면 SvgPicture를 그대로 쓴다(가져온 그림이 깨졌으면 내장 펫). 전 그림을 계속 보이지 않는다.
        _baking.remove(key);
        if (_disposed) return;
        if (_failed.length >= 8) _failed.clear();
        _failed.add(key);
        if (_want == key && mounted) setState(() => _shown = null);
      },
    );
  }

  static void _disposeAll(List<ui.Image> images) {
    for (final i in images) {
      i.dispose();
    }
  }

  /// 벌 수·픽셀 합 상한을 넘으면 오래 안 쓴 것부터 버린다. 그려야 할 것과 그리고 있는 것은 남긴다.
  void _evict() {
    int pixels() => _cache.values.fold(0, (sum, l) => sum + l.fold(0, (s, i) => s + i.width * i.height));
    for (final key in _cache.keys.toList()) {
      if (_cache.length <= petBakeCacheEntries && pixels() <= petBakeCacheBudgetPixels) break;
      if (key == _want || key == _shown) continue;
      _disposeAll(_cache.remove(key)!);
    }
  }

  @override
  void didHaveMemoryPressure() {
    // 보이는 그림은 그대로 두고, 상태나 화면 배율이 달라져 쓰지 않는 비트맵만 해제한다.
    for (final key in _cache.keys.toList()) {
      if (key != _shown) _disposeAll(_cache.remove(key)!);
    }
  }

  bool get _layered => (widget.art?.animated ?? false) && !_reduce;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (svg.cache.maximumByteSize > petSvgCacheBytes) svg.cache.maximumByteSize = petSvgCacheBytes;
    _life0 = WidgetsBinding.instance.lifecycleState;
    _life = AppLifecycleListener(
      onStateChange: (s) {
        _life0 = s;
        if (s == AppLifecycleState.resumed) Beat.input();
        _sync(restart: false);
      },
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visibleInTree = TickerMode.valuesOf(context).enabled;
    _reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    _sync(restart: false);
  }

  @override
  void didUpdateWidget(PetFigure old) {
    super.didUpdateWidget(old);
    final artChanged = old.art != widget.art;
    if (artChanged) _svgStart = _clockNow; // 새 그림의 애니메이션은 0초부터
    final moodChanged = old.mood != widget.mood || old.crew != widget.crew;
    _sync(restart: moodChanged);
    // 휴식에서 작업으로 바뀌면 다음 박자를 기다리지 않고 화면 갱신을 요청한다.
    if ((moodChanged || artChanged) && _running && _origin != null && _frameCallback == null) _scheduleNext();
  }

  /// 상태 움직임 진행도(0~1). done은 1에서 멈춘다. 애니메이션 줄이기면 0.
  double get _poseT {
    if (_reduce) return 0;
    final p = petPeriod(widget.mood).inMicroseconds / 1e6;
    final e = math.max(0.0, _clock.value - _moodStart) / p;
    return widget.mood == PetMood.done ? math.min(1.0, e) : e - e.floorToDouble();
  }

  /// done 한 번 뛰기가 끝났는가.
  bool get _doneFinished =>
      widget.mood == PetMood.done && _clock.value - _moodStart >= petPeriod(widget.mood).inMicroseconds / 1e6;

  bool get _active => _life0 == null || _life0 == AppLifecycleState.resumed;
  bool get _shouldRun => _visibleInTree && _active && !_reduce && (_layered || !_doneFinished);

  /// 지금 프레임을 그리는 중이면 그 프레임 시각. 아니면 null(생명 주기 알림 등 프레임 밖).
  static Duration? get _frameStamp {
    final b = SchedulerBinding.instance;
    return b.schedulerPhase == SchedulerPhase.idle ? null : b.currentFrameTimeStamp;
  }

  /// 시계의 지금 값(초). 돌고 있고 프레임 안이면 그 프레임 시각까지, 아니면 마지막으로 그린 장의 값.
  double get _clockNow {
    final origin = _origin, stamp = _frameStamp;
    if (!_running || origin == null || stamp == null) return _clock.value;
    return (stamp - origin).inMicroseconds / 1e6;
  }

  void _sync({required bool restart}) {
    if (restart) {
      _moodStart = _clockNow;
      _mongMotion = null;
      _mongContinuing = false;
    }
    if (widget.crew == BuiltinPet.mong && !_reduce) {
      _mongMotion ??= _mongMotions.next(widget.mood);
    }
    if (_shouldRun) {
      _start();
    } else {
      _stop();
    }
  }

  void _start() {
    if (_running) return;
    _running = true;
    debugPetClocksRunning++;
    // 시계는 멈춘 동안 흐르지 않는다: 지금 시각을 지금 시계 값에 맞춘다. 프레임 안(위젯을 만들거나 상태가
    // 바뀐 빌드)이면 그 프레임 시각, 프레임 밖(창이 다시 보임)이면 다음 프레임 시각에 맞춘다.
    final stamp = _frameStamp;
    if (stamp == null) {
      _origin = null;
      _requestFrame();
    } else {
      _origin = stamp - Duration(microseconds: (_clock.value * 1e6).round());
      _scheduleNext();
    }
  }

  void _stop() {
    if (!_running) return;
    _running = false;
    debugPetClocksRunning--;
    if (_onBeat) Beat.remove(_beatTick);
    _onBeat = false;
    final id = _frameCallback;
    if (id != null) SchedulerBinding.instance.cancelFrameCallbackWithId(id);
    _frameCallback = null;
    _origin = null;
    _pace?.cancel();
    _pace = null;
    _paced = false;
    _lastStamp = null;
  }

  /// 다음 프레임 하나를 요청하고 그 프레임 시각으로 시계를 옮긴다.
  void _requestFrame() {
    if (!_running || _frameCallback != null) return;
    diag.cause(DiagCause.pet);
    _frameCallback = SchedulerBinding.instance.scheduleFrameCallback(_onFrame);
  }

  void _onFrame(Duration stamp) {
    _frameCallback = null;
    if (!_running || _disposed) return;
    final last = _lastStamp;
    if (_paced && last != null) _pacer.check(stamp - last, _hz);
    _lastStamp = _chained ? stamp : null;
    _paced = false;
    _chained = false;
    if (Beat.idle || Beat.off) {
      _origin = null;
      _scheduleNext();
      return;
    }
    final origin = _origin ??= stamp - Duration(microseconds: (_clock.value * 1e6).round());
    final now = (stamp - origin).inMicroseconds / 1e6;
    if (_mongMotion != null && widget.mood != PetMood.done && now - _moodStart >= MongMotion.cycle) {
      // 그림을 다시 빌드하거나 잠시 멈췄을 때는 뽑지 않는다. 기존 펫 시계를 그대로 쓴다.
      setState(() {
        _moodStart = now - (now - _moodStart) % MongMotion.cycle;
        _mongMotion = _mongMotions.next(widget.mood, continuing: true);
        _mongContinuing = true;
      });
    }
    _clock.value = now;
    if (!_shouldRun) {
      _stop(); // done 한 번 뛰기가 끝났다
      return;
    }
    _scheduleNext();
  }

  bool get _smooth =>
      widget.crew != null &&
      (widget.mood != PetMood.idle || (widget.crew == BuiltinPet.mong && _mongMotion != MongMotion.nap)) &&
      _life0 == AppLifecycleState.resumed &&
      !FrameCost.heavy;

  /// 이 펫이 있는 화면의 갱신 빈도. 모르면 0([PetPacer]는 건너뛰지 않는다).
  double get _hz => mounted ? View.maybeOf(context)?.display.refreshRate ?? 0 : 0;

  /// 대기 시간은 공용 박자로 감지하고, 움직이는 내장 펫만 다음 화면 갱신을 요청한다.
  /// 고주사율 화면이면 [PetPacer]만큼 기다렸다 요청한다.
  void _scheduleNext() {
    if (_smooth && !Beat.idle && !Beat.off && _pace == null) {
      final wait = PetPacer.waitFor(_hz);
      if (wait == null) {
        _chained = true;
        _requestFrame();
      } else {
        _pace = Timer(wait, () {
          _pace = null;
          if (_frameCallback != null) return;
          _paced = _chained = true;
          _requestFrame();
        });
      }
    }
    if (_onBeat) return;
    _onBeat = true;
    Beat.add(_beatTick);
  }

  void _beatTick(int beat) {
    if (Beat.idle) {
      _origin = null;
      return;
    }
    final heavy = FrameCost.heavy;
    if (widget.crew != null && !heavy) {
      // 갱신에 맞춰 그리는 중이면 그 흐름이 장을 정한다(박자가 끼면 고주사율 간격이 어긋난다).
      // 흐름이 끊겼으면(쉬다가 입력이 옴) 다시 잇는다.
      if (!_smooth) {
        _requestFrame();
      } else if (_frameCallback == null && _pace == null) {
        _lastStamp = null;
        _scheduleNext();
      }
      return;
    }
    if (beat % petFrameBeats(widget.mood, animatedSvg: _layered, heavy: heavy) != 0) return;
    _requestFrame();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _disposed = true;
    _stop();
    for (final l in _cache.values) {
      _disposeAll(l);
    }
    _cache.clear();
    _life.dispose();
    _clock.dispose();
    super.dispose();
  }

  /// 상태 움직임: 바닥 가운데를 기준으로 크기를 바꾸고 위로 띄운다.
  Matrix4 _poseMatrix(double lift, double scale) {
    final s = widget.size;
    return Matrix4.translationValues(s / 2, s - lift, 0)
      ..multiply(Matrix4.diagonal3Values(scale, scale, 1))
      ..multiply(Matrix4.translationValues(-s / 2, -s, 0));
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final size = widget.size;
    final crew = widget.crew;
    final current = widget.art;
    if (crew == null && current != null) _ensureBaked((_layered, current, size, MediaQuery.devicePixelRatioOf(context)));
    // 굽는 동안은 바로 전에 구운 그림을 그대로 그린다(그 그림의 층 구성으로). 구운 것이 없으면 지금 그림을 SvgPicture로.
    final shown = crew == null && current != null ? _shown : null;
    final baked = shown == null ? null : _cache[shown];
    final art = baked != null ? shown!.$2 : widget.art;
    final layered = baked != null ? shown!.$1 : _layered;
    final layers = layered ? art!.layers : const <PetArtLayer>[];
    final viewToBox = layered ? art!.viewToBox(size) : PetAffine.identity;
    // 구운 비트맵이 모두 있으면 불투명도(층 애니메이션 × 상태 움직임)를 RawImage 그리기 알파로 준다:
    // Opacity 위젯은 층마다 합성 레이어(OpacityLayer + 따로 녹화한 picture)를 만들어 32층이면 프레임마다
    // 수십 개가 생겼다(2026-12-02 측정). 굽기 전(SvgPicture)에만 Opacity를 쓴다.
    final imaged = baked != null && baked.isNotEmpty && (!layered || baked.length >= layers.length);
    // 아직 굽지 못한 층 그림은 빌드 때 한 번 만든다.
    final pictures = [
      for (var i = 0; i < layers.length; i++)
        if (!imaged)
          RepaintBoundary(
            child: SvgPicture.string(
              layers[i].svg,
              width: size,
              height: size,
              fit: BoxFit.contain,
              errorBuilder: (_, _, _) => SizedBox.square(dimension: size),
            ),
          ),
    ];
    // 구운 정지 그림은 프레임마다 불투명도를 넣어 RawImage로 그린다(아래 builder).
    final Widget? still = crew != null || layered || imaged ? null : petPicture(art?.svg, size);
    final waiting = widget.mood == PetMood.waiting;
    return SizedBox.square(
      dimension: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          if (waiting)
            // 대기 강조: 뒤에 옅은 hot 후광 (색만으로 알리지 않는다. 말풍선 글자가 같이 뜬다).
            Positioned.fill(
              child: DecoratedBox(
                key: const ValueKey('pet-glow'),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(colors: [p.hot.withValues(alpha: 0.28), p.hot.withValues(alpha: 0)]),
                ),
              ),
            ),
          if (crew != null)
            Positioned.fill(
              child: crewPicture(
                crew,
                widget.mood,
                size,
                clock: _reduce ? null : _clock,
                start: _moodStart,
                mongMotion: _reduce ? null : _mongMotion,
                continuing: _mongContinuing,
              ),
            )
          else
            Positioned.fill(
              child: AnimatedBuilder(
                animation: _clock,
                builder: (context, _) {
                  final pose = petPose(widget.mood, _poseT, size: size, damped: layered, heavy: FrameCost.heavy);
                  final alpha = imaged ? pose.opacity : 1.0;
                  final Widget body;
                  if (!layered && imaged) {
                    body = KeyedSubtree(
                      key: const ValueKey('pet-custom'),
                      child: _image(baked.first, size, alpha),
                    );
                  } else if (still != null) {
                    body = still;
                  } else {
                    // 그림이 장 사이에 바뀌면 다음 장까지 시계가 _svgStart보다 작다: 그동안은 0초 자세.
                    final t = math.max(0.0, _clock.value - _svgStart);
                    body = Stack(
                      children: [
                        for (var i = 0; i < layers.length; i++)
                          _layer(i, layers[i], t, viewToBox, imaged ? baked[i] : null, imaged ? null : pictures[i], alpha),
                      ],
                    );
                  }
                  Widget w = Transform(
                    key: const ValueKey('pet-pose'),
                    transform: _poseMatrix(pose.lift, pose.scale),
                    child: body,
                  );
                  if (!imaged && pose.opacity < 1) w = Opacity(opacity: pose.opacity, child: w);
                  return w;
                },
              ),
            ),
        ],
      ),
    );
  }

  static Widget _image(ui.Image image, double size, double opacity) => RawImage(
    image: image,
    width: size,
    height: size,
    fit: BoxFit.fill,
    filterQuality: FilterQuality.medium,
    opacity: AlwaysStoppedAnimation(opacity),
  );

  /// 층 하나. 구운 [image]가 있으면 불투명도를 그리기 알파로([alpha]는 상태 움직임 불투명도), 없으면 [picture]에 Opacity.
  Widget _layer(int i, PetArtLayer layer, double t, PetAffine viewToBox, ui.Image? image, Widget? picture, double alpha) {
    final s = layer.chain.isEmpty ? null : samplePetLayer(layer, t);
    final Matrix4 transform;
    if (s == null) {
      transform = Matrix4.identity();
    } else {
      final m = viewToBox.conjugate(s.matrix);
      transform = m.isFinite ? _matrix4(m) : Matrix4.identity();
    }
    final opacity = s?.opacity ?? 1.0;
    final Widget child;
    if (image != null) {
      child = _image(image, widget.size, opacity * alpha);
    } else if (s == null) {
      child = picture!;
    } else {
      child = Opacity(opacity: opacity, child: picture);
    }
    return Transform(key: ValueKey('pet-layer-$i'), transform: transform, child: child);
  }
}
