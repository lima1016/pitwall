part of 'crew_painter.dart';

// 원화마다 발끝과 노트북 중심을 맞춰 앞발이 움직여도 책상이 흔들리지 않게 한다.
void _drawSomi(
  Canvas c,
  ui.Image image,
  PetMood mood,
  double seconds,
  bool still,
) {
  const side = 362.0;
  const typing = [0, 1, 0, 1, 0, 1, 0, 1, 2, 2, 3, 3, 3, 2, 0, 1, 0, 1, 0, 1];
  const centers = [190, 184, 178, 173];
  final t = still ? 0.0 : seconds;
  final paint = Paint()..filterQuality = FilterQuality.medium;
  void frame(int index, int center, int bottom, double lift) {
    c.drawImageRect(
      image,
      Rect.fromLTWH(index * side, 0, side, side),
      Rect.fromLTWH(200.0 - center, 364.0 - bottom - lift, side, side),
      paint,
    );
  }

  switch (mood) {
    case PetMood.idle:
      final i = switch (t % 5.6) {
        < 1.2 => 0,
        < 2.1 => 1,
        < 3 => 0,
        < 3.46 => 2,
        < 4.3 => 3,
        < 4.57 => 2,
        < 4.98 => 1,
        _ => 0,
      };
      frame(i, const [191, 186, 190, 171][i], 317, 2 * sin(3 * t));
      if (still) return;
      for (var j = 0; j < 3; j++) {
        final k = (t % 5.6 - j * .54) / 1.35;
        if (k <= 0 || k >= 1) continue;
        final x = 309 + 40 * k, y = 126 - 87 * k, r = 5 + 6 * k;
        c.drawPath(
          Path()
            ..moveTo(x - r, y - r)
            ..lineTo(x + r, y - r)
            ..lineTo(x - r, y + r)
            ..lineTo(x + r, y + r),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 4
            ..color = const Color(0xffb58a63).withValues(alpha: sin(pi * k)),
        );
      }
    case PetMood.working:
      final i = typing[(t / .24).floor() % typing.length];
      frame(i, centers[i], 313, 0);
      if (still || i == 3) return;
      for (var j = 0; j < 3; j++) {
        c.drawCircle(
          Offset(317.0 + j * 16, 99 - 6 * sin(t * 7 - j)),
          5,
          Paint()..color = const Color(0xff96a875),
        );
      }
    case PetMood.waiting:
      // 앞발을 멈추고 한쪽 귀를 들며 대답을 기다린다.
      final i = t % 2.8 < 1.1 ? 0 : 1;
      frame(i, centers[i + 2], 313, 2 * sin(t * 4));
    case PetMood.done:
      final progress = still ? 1.0 : min(t / 1.1, 1.0);
      final i = switch (progress) {
        < .15 => 0,
        < .3 => 1,
        < .62 => 2,
        < .74 => 1,
        < .84 => 0,
        _ => 3,
      };
      final jump = ((progress - .15) / .59).clamp(0.0, 1.0);
      frame(
        i,
        const [182, 189, 181, 173][i],
        const [321, 304, 272, 321][i],
        288 * jump * (1 - jump),
      );
      if (progress <= .2 || progress >= 1) return;
      final k = (progress - .2) / .8;
      for (var j = 0; j < 12; j++) {
        final x = 200 + (j.isEven ? 1 : -1) * (98 + (58 + j * 4) * k);
        final y = 155 + j % 4 * 30 - 390 * k + 455 * k * k;
        final color = const [
          Color(0xffeab345),
          Color(0xff91a873),
          Color(0xffec9771),
        ][j % 3];
        c.drawCircle(Offset(x, y), 6 * sin(pi * k), Paint()..color = color);
      }
  }
}
