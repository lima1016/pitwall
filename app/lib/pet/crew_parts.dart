part of 'crew_painter.dart';

// 원화 픽셀 기준으로 경계와 회전축을 기록한다. 경로 연산은 한 번만 한다.
class _Outline implements PathProxy {
  final path = Path();
  @override
  void moveTo(double x, double y) => path.moveTo(x, y);
  @override
  void lineTo(double x, double y) => path.lineTo(x, y);
  @override
  void cubicTo(double x1, double y1, double x2, double y2, double x3, double y3) =>
      path.cubicTo(x1, y1, x2, y2, x3, y3);
  @override
  void close() => path.close();
}

Path _path(String data) {
  final b = _Outline();
  writeSvgPathDataToPath(data, b);
  return b.path;
}
