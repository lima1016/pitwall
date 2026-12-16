part of 'crew_painter.dart';

// 목업과 같은 680×700 좌표계. 작업 원화는 서기, 작은 점프, 눈웃음 순서다.
class _Coni {
  _Coni(this.c, this.image);
  final Canvas c;
  final ui.Image image;
  final ink = Paint()..filterQuality = FilterQuality.medium;
  static final star = _path('M0 -1.4Q.14 -.13 1 0Q.14 .13 0 1.4Q-.14 .13 -1 0Q-.14 -.13 0 -1.4Z');
  static final paw = _path('M48 -55H127V55L106 61L66 44L43 23Z');

  void jump(double t) {
    final phase = t % 4.5;
    final last = phase >= 1.9;
    final start = last
        ? 1.9
        : phase >= .95
        ? .95
        : 0.0;
    final f = min(1.0, (phase - start) / (last ? 1.15 : .76));
    final lift = pow(sin(pi * f), 2).toDouble();
    final up =
        (last
            ? 78
            : start > 0
            ? 43
            : 35) *
        lift;
    final pause = ((.65 - (t % 13.5 - 12.78).abs()) * 4).clamp(0.0, 1.0);
    c.translate(349, 629 - up);
    c.rotate(.024 * sin(4 * pi * t / 4.5) * (1 - pause) + .045 * pause);
    final p = ((min(f, 1 - f) - (last ? .14 : .18)) * (last ? 9 : 7)).clamp(0.0, 1.0);
    final mix = p * p * (3 - 2 * p);
    const target = Rect.fromLTWH(-320, -520, 600, 550);
    void pose(int i, double alpha, BlendMode mode) {
      ink.color = const Color(0xffffffff).withValues(alpha: alpha);
      ink.blendMode = mode;
      c.drawImageRect(image, Rect.fromLTWH(0, i * 550.0, 600, 550), target, ink);
    }

    final index = last ? 2 : 1;
    if (mix == 0 || mix == 1) {
      pose(mix == 0 ? 0 : index, 1, BlendMode.srcOver);
    } else {
      // 두 자세를 겹칠 때 털과 눈이 반투명해지지 않도록 가중치를 더한다.
      c.saveLayer(target, Paint());
      pose(0, 1 - mix, BlendMode.srcOver);
      pose(index, mix, BlendMode.plus);
      c.restore();
    }
    if (!last || lift <= .32) return;
    final gold = Paint()..color = const Color(0xffffa81d).withValues(alpha: min(1, (lift - .32) * 3));
    for (final (x, y, r) in const [(220.0, -393.0, 17.0), (250.0, -364.0, 8.0), (-254.0, -155.0, 10.0)]) {
      c.save();
      c.translate(x, y);
      c.scale(r);
      c.drawPath(star, gold);
      c.restore();
    }
  }

  void wait(double t) {
    final q = pi * t / 3, ask = (1 - cos(q)) / 2;
    c.translate(340, 385);
    void body() =>
        c.drawImageRect(image, const Rect.fromLTWH(0, 670, 554, 610), const Rect.fromLTWH(-150, -55, 277, 305), ink);
    body();
    c.save();
    c.translate(-6, 14 + 2 * sin(2 * q) - 3 * ask);
    c.rotate(.034 - .105 * ask + .012 * sin(3 * q));
    c.drawImageRect(image, const Rect.fromLTWH(0, 0, 888, 666), const Rect.fromLTWH(-222, -274, 444, 333), ink);
    c.restore();
    // 고개를 기울여도 들어 올린 앞발은 볼 앞에 남는다.
    c.save();
    c.clipPath(paw);
    body();
    c.restore();
    c.translate(189, -242 - 12 * ask - 5 * sin(3 * q));
    c.rotate(.08 * sin(2 * q));
    c.drawImageRect(image, const Rect.fromLTWH(580, 700, 250, 350), const Rect.fromLTWH(-51, -71, 102, 143), ink);
  }
}
