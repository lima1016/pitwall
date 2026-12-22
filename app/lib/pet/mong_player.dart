import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'crew_painter.dart';
import 'mong_motion.dart';
import 'mong_sheet.dart';
import 'pet_settings.dart';

/// 몽이 동작과 앞뒤 연결 장면을 원화에서 매 프레임 그린다.
///
/// 미리 그린 큰 시트를 재생하면서 계속 디코딩해 GPU로 올리면 NVIDIA 드라이버가 죽었다(2026-12-20 크래시 덤프).
/// 원화는 상태마다 한두 장이라 이미지 캐시에서 한 번만 읽고, 재생하는 동안에는 새로 읽지 않는다.
class MongPlayer extends StatefulWidget {
  const MongPlayer({
    super.key,
    required this.motion,
    this.continuing = false,
    required this.size,
    required this.clock,
    required this.start,
    required this.fallback,
    this.christmas,
  });

  final MongMotion motion;
  final bool continuing;
  final double size;
  final ValueListenable<double> clock;
  final double start;
  final Widget fallback;
  final ui.Image? christmas;

  @override
  State<MongPlayer> createState() => _MongPlayerState();
}

class _MongPlayerState extends State<MongPlayer> {
  late List<MongStep> _steps;
  final _streams = <String, (ImageStream, ImageStreamListener)>{};
  final _images = <String, ui.Image>{};
  ImageConfiguration? _config;

  @override
  void initState() {
    super.initState();
    _plan();
  }

  void _plan() => _steps = MongSheet.timeline(
    widget.motion, continuing: widget.continuing, christmas: widget.christmas != null,
  );

  Set<String> get _needed => {for (final step in _steps) ...step.sheet.originals};

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final config = createLocalImageConfiguration(context);
    if (_config?.bundle != config.bundle) _clear();
    _config = config;
    _resolve();
  }

  @override
  void didUpdateWidget(MongPlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.motion != oldWidget.motion || widget.continuing != oldWidget.continuing ||
        (widget.christmas == null) != (oldWidget.christmas == null)) {
      _plan();
      _resolve();
    }
  }

  void _resolve() {
    final needed = _needed;
    for (final path in _streams.keys.where((p) => !needed.contains(p)).toList()) {
      _drop(path);
    }
    for (final path in needed) {
      if (_streams.containsKey(path)) continue;
      final stream = AssetImage(path).resolve(_config!);
      final listener = ImageStreamListener(
        (info, _) {
          if (!mounted) {
            info.dispose();
            return;
          }
          setState(() {
            _images.remove(path)?.dispose();
            _images[path] = info.image;
          });
        },
        onError: (error, _) => debugPrint('$path $error'),
      );
      stream.addListener(listener);
      _streams[path] = (stream, listener);
    }
  }

  void _drop(String path) {
    final entry = _streams.remove(path);
    if (entry != null) entry.$1.removeListener(entry.$2);
    _images.remove(path)?.dispose();
  }

  void _clear() {
    for (final path in _streams.keys.toList()) {
      _drop(path);
    }
  }

  @override
  void dispose() {
    _clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final needed = _needed;
    if (!needed.every(_images.containsKey)) return widget.fallback;
    final base = _steps.firstWhere((s) => s.sheet.link == null).sheet;
    return CustomPaint(
      size: Size.square(widget.size),
      painter: CrewPainter(
        pet: BuiltinPet.mong,
        christmas: widget.christmas,
        mood: base.mood,
        image: _images[base.originals.single]!,
        clock: widget.clock,
        start: widget.start,
        mongMotion: widget.motion,
        playback: MongPlayback(_steps, {for (final path in needed) path: _images[path]!}),
      ),
    );
  }
}
