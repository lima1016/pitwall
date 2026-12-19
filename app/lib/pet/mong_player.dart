import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'crew_painter.dart';
import 'mong_motion.dart';
import 'mong_sheet.dart';
import 'pet_settings.dart';

/// 한 마리당 현재 장과 다음 장만 보관한다. 전역 이미지 캐시에 큰 시트가 쌓이지 않게 한다.
class MongPlayer extends StatefulWidget {
  const MongPlayer({
    super.key,
    required this.motion,
    this.continuing = false,
    required this.size,
    required this.clock,
    required this.start,
    required this.fallback,
  });

  final MongMotion motion;
  final bool continuing;
  final double size;
  final ValueListenable<double> clock;
  final double start;
  final Widget fallback;

  @override
  State<MongPlayer> createState() => _MongPlayerState();
}

typedef _Request = ({AssetBundle bundle, int pixels});

class _MongPlayerState extends State<MongPlayer> {
  _Request? _wanted;
  late List<MongStep> _steps;
  int _index = 0;
  final _images = <String, ui.Image>{};
  bool _loading = false;
  String? _failed;

  MongStep get _current => _steps[_index];
  MongSheet? get _next => _index + 1 < _steps.length ? _steps[_index + 1].sheet : null;

  @override
  void initState() {
    super.initState();
    _plan();
    widget.clock.addListener(_tick);
  }

  void _plan() {
    _steps = MongSheet.timeline(widget.motion, continuing: widget.continuing);
    _index = 0;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _request();
  }

  @override
  void didUpdateWidget(MongPlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.clock != oldWidget.clock) {
      oldWidget.clock.removeListener(_tick);
      widget.clock.addListener(_tick);
    }
    if (widget.motion != oldWidget.motion || widget.continuing != oldWidget.continuing) _plan();
    _request();
  }

  double get _time => widget.clock.value - widget.start;

  void _request() {
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? View.of(context).devicePixelRatio;
    final pixels = ((widget.size * dpr / 32).ceil() * 32).clamp(64, MongSheet.side);
    final next = (bundle: DefaultAssetBundle.of(context), pixels: pixels);
    if (_wanted != next) {
      _clear();
      _wanted = next;
    }
    _select();
  }

  void _tick() {
    final t = _time;
    if (t >= _current.end || (_index > 0 && t < _steps[_index - 1].end)) setState(_select);
  }

  bool _kept(String path) => path == _current.sheet.path || path == _next?.path;

  void _select() {
    final t = _time;
    _index = _steps.indexWhere((s) => t < s.end);
    if (_failed != null && !_kept(_failed!)) _failed = null;
    _images.removeWhere((path, image) {
      if (_kept(path)) return false;
      image.dispose();
      return true;
    });
    if (!_loading) _load();
  }

  Future<void> _load() async {
    _loading = true;
    // 파일 경로로 보관해 다음 동작으로 넘어갈 때 같은 연결 시트를 다시 읽지 않는다.
    while (mounted) {
      final key = _wanted!;
      final sheet = _images.containsKey(_current.sheet.path) ? _next : _current.sheet;
      if (sheet == null || _images.containsKey(sheet.path) || sheet.path == _failed) break;
      ui.Image? image;
      try {
        image = await sheet.decode(key.bundle, key.pixels);
      } catch (error) {
        debugPrint('${sheet.path} $error');
      }
      if (!mounted || key != _wanted || !_kept(sheet.path)) {
        image?.dispose();
        continue;
      }
      if (image == null) {
        _failed = sheet.path;
        continue;
      }
      _images[sheet.path] = image;
      if (sheet.path == _current.sheet.path) setState(() {});
    }
    _loading = false;
  }

  void _clear() {
    for (final image in _images.values) {
      image.dispose();
    }
    _images.clear();
    _failed = null;
  }

  @override
  void dispose() {
    widget.clock.removeListener(_tick);
    _clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final image = _images[_current.sheet.path];
    if (image == null) return widget.fallback;
    return CustomPaint(
      size: Size.square(widget.size),
      painter: CrewPainter(
        pet: BuiltinPet.mong,
        mood: _current.sheet.mood,
        image: image,
        clock: widget.clock,
        start: widget.start + _current.origin,
        mongMotion: widget.motion,
        sheet: _current.sheet,
      ),
    );
  }
}
