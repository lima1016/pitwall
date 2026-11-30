// 펫 그림과 움직임 (DESIGN.md 8.1 "펫 (앱)" 그림·CPU).
// AnimationController 하나. 창이 앞에 있지 않으면(생명주기가 resumed가 아니면) 멈추고,
// 시스템이 애니메이션 줄이기를 켰으면 움직이지 않는다. done은 한 번 뛰고 멈춘다.

import 'dart:math' as math;

import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/tokens.dart';
import 'pet_mood.dart';

const builtinPetAsset = 'assets/pets/default.svg';

/// 내장 펫 그림.
Widget builtinPetPicture(double size) => SvgPicture.asset(
  builtinPetAsset,
  key: const ValueKey('pet-builtin'),
  width: size,
  height: size,
  fit: BoxFit.contain,
);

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

Duration petPeriod(PetMood mood) => switch (mood) {
  PetMood.working => const Duration(milliseconds: 1200),
  PetMood.waiting => const Duration(milliseconds: 900),
  PetMood.idle => const Duration(milliseconds: 4000),
  PetMood.done => const Duration(milliseconds: 700),
};

/// 진행도 [t](0~1)에서 위로 뜬 높이(px), 크기 배율, 불투명도.
({double lift, double scale, double opacity}) petPose(PetMood mood, double t) {
  final wave = 0.5 - 0.5 * math.cos(2 * math.pi * t); // 0 → 1 → 0
  final hop = math.sin(math.pi * t); // 0 → 1 → 0 (반주기)
  return switch (mood) {
    PetMood.working => (lift: 2 * wave, scale: 1.0, opacity: 1.0),
    PetMood.waiting => (lift: 6 * hop, scale: 1.06, opacity: 1.0),
    PetMood.idle => (lift: 0.0, scale: 0.97 + 0.03 * wave, opacity: 0.78),
    PetMood.done => (lift: 10 * hop, scale: 1.0, opacity: 1.0),
  };
}

class PetFigure extends StatefulWidget {
  const PetFigure({super.key, required this.mood, required this.svg, required this.size});
  final PetMood mood;
  final String? svg;
  final double size;

  @override
  State<PetFigure> createState() => _PetFigureState();
}

class _PetFigureState extends State<PetFigure> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: petPeriod(widget.mood));
  late final AppLifecycleListener _life;
  bool _active = true;
  bool _reduce = false;

  @override
  void initState() {
    super.initState();
    final st = WidgetsBinding.instance.lifecycleState;
    _active = st == null || st == AppLifecycleState.resumed;
    _life = AppLifecycleListener(
      onStateChange: (s) {
        _active = s == AppLifecycleState.resumed;
        _sync(restart: false);
      },
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    _sync(restart: false);
  }

  @override
  void didUpdateWidget(PetFigure old) {
    super.didUpdateWidget(old);
    if (old.mood != widget.mood) _sync(restart: true);
  }

  void _sync({required bool restart}) {
    _c.duration = petPeriod(widget.mood);
    if (_reduce) {
      _c.stop();
      _c.value = 0;
      return;
    }
    if (!_active) {
      _c.stop();
      return;
    }
    if (widget.mood == PetMood.done) {
      // 한 번 뛰고 멈춘다. 멈춘 사이 창이 다시 앞으로 와도 남은 만큼만.
      if (restart) {
        _c.forward(from: 0);
      } else if (!_c.isAnimating && !_c.isCompleted) {
        _c.forward();
      }
      return;
    }
    if (restart || !_c.isAnimating) _c.repeat();
  }

  @override
  void dispose() {
    _life.dispose();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final size = widget.size;
    final picture = petPicture(widget.svg, size);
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
          Positioned.fill(
            child: AnimatedBuilder(
              animation: _c,
              child: picture,
              builder: (context, child) {
                final pose = petPose(widget.mood, _c.value);
                Widget w = Transform.translate(
                  offset: Offset(0, -pose.lift),
                  child: Transform.scale(scale: pose.scale, alignment: Alignment.bottomCenter, child: child),
                );
                if (pose.opacity < 1) w = Opacity(opacity: pose.opacity, child: w);
                return w;
              },
            ),
          ),
        ],
      ),
    );
  }
}
