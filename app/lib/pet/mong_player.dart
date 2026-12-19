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
    required this.size,
    required this.clock,
    required this.start,
    required this.fallback,
  });

  final MongMotion motion;
  final double size;
  final ValueListenable<double> clock;
  final double start;
  final Widget fallback;

  @override
  State<MongPlayer> createState() => _MongPlayerState();
}

typedef _Request = ({AssetBundle bundle, MongMotion motion, int pixels});

class _MongPlayerState extends State<MongPlayer> {
  _Request? _wanted;
  late MongSheet _sheet;
  final _images = <int, ui.Image>{};
  bool _loading = false;
  int? _failed;

  @override
  void initState() {
    super.initState();
    widget.clock.addListener(_tick);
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
    _request();
  }

  int _page(MongSheet sheet) => sheet.index(widget.clock.value - widget.start) ~/ MongSheet.capacity;

  void _request() {
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? View.of(context).devicePixelRatio;
    final pixels = ((widget.size * dpr / 32).ceil() * 32).clamp(64, MongSheet.side);
    final next = (bundle: DefaultAssetBundle.of(context), motion: widget.motion, pixels: pixels);
    if (_wanted != next) {
      _clear();
      _wanted = next;
      _sheet = MongSheet(widget.motion);
    }
    _select(_page(_sheet));
  }

  void _tick() {
    final page = _page(_sheet);
    if (page != _sheet.page) setState(() => _select(page));
  }

  int? get _next {
    if (_sheet.pages == 1) return null;
    if (_sheet.page + 1 < _sheet.pages) return _sheet.page + 1;
    return _sheet.duration < MongMotion.cycle ? 0 : null;
  }

  void _select(int page) {
    if (page != _sheet.page) {
      _sheet = MongSheet(widget.motion, page: page);
      _failed = null;
      _images.removeWhere((i, image) {
        if (i == page || i == _next) return false;
        image.dispose();
        return true;
      });
    }
    if (!_loading) _load();
  }

  Future<void> _load() async {
    _loading = true;
    // 현재 장을 먼저 보여 주고 다음 장 한 개만 미리 읽는다. 시계가 건너뛰면 새 위치부터 읽는다.
    while (mounted) {
      final key = _wanted!;
      final page = _images.containsKey(_sheet.page) ? _next : _sheet.page;
      if (page == null || _images.containsKey(page) || page == _failed) break;
      final sheet = MongSheet(key.motion, page: page);
      ui.Image? image;
      try {
        image = await sheet.decode(key.bundle, key.pixels);
      } catch (error) {
        debugPrint('${sheet.path} $error');
      }
      if (!mounted || key != _wanted || (page != _sheet.page && page != _next)) {
        image?.dispose();
        continue;
      }
      if (image == null) {
        _failed = page;
        continue;
      }
      _images[page] = image;
      if (page == _sheet.page) setState(() {});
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
    final image = _images[_sheet.page];
    if (image == null) return widget.fallback;
    return CustomPaint(
      size: Size.square(widget.size),
      painter: CrewPainter(
        pet: BuiltinPet.mong,
        mood: _sheet.mood,
        image: image,
        clock: widget.clock,
        start: widget.start,
        mongMotion: widget.motion,
        sheet: _sheet,
      ),
    );
  }
}
