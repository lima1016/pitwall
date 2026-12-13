// 창 끌기 영역 (DESIGN.md 8장 "상단 바 없음", 2026-12-05 상단 바 없앰).
// Windows 기본 제목 표시줄은 런너가 숨긴다. 사이드바 머리·접힌 띠·창 버튼 줄이 이 영역으로 감싸진다.
// 빈 곳(로고, 버튼 사이 여백)을 끌면 창이 움직이고 두 번 누르면 최대화/복원. 맨 위 4px는 위쪽 크기 조절.
// 창 명령은 `WindowChrome`(런너 채널) 하나로만 보낸다. 실제 창 동작은 수동으로 확인한다.

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';

import '../i18n/strings.dart';
import '../notify/desktop_shell.dart';
import '../theme/tokens.dart';

/// macOS는 기본 제목 표시줄과 신호등 버튼을 쓴다. 테스트가 바꿀 수 있게 `Platform` 대신 이것을 본다.
bool get nativeTitleBar => defaultTargetPlatform == TargetPlatform.macOS;

/// [child]의 누를 수 없는 빈 곳을 창 끌기 영역으로 만든다. [chrome]이 없으면(테스트 셸) [child] 그대로.
class WindowDragArea extends StatelessWidget {
  const WindowDragArea({super.key, required this.chrome, required this.child});
  final WindowChrome? chrome;
  final Widget child;

  static const _resizeBand = 4.0;

  @override
  Widget build(BuildContext context) {
    final chrome = this.chrome;
    if (chrome == null) return child;
    return ListenableBuilder(
      listenable: chrome,
      builder: (context, _) => Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              key: const ValueKey('titlebar-drag'),
              behavior: HitTestBehavior.opaque,
              onPanStart: (_) => chrome.drag(),
              onDoubleTap: chrome.toggleMaximize,
            ),
          ),
          child,
          // macOS는 기본 제목 표시줄이 있어 이 줄이 창 가장자리가 아니다.
          if (!chrome.maximized && !nativeTitleBar)
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              height: _resizeBand,
              child: MouseRegion(
                cursor: SystemMouseCursors.resizeUp,
                child: GestureDetector(
                  key: const ValueKey('titlebar-resize-top'),
                  behavior: HitTestBehavior.opaque,
                  onPanStart: (_) => chrome.resizeTop(),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 로고. 모양은 테마 묶음([Look.mark])이 정한다.
/// 기본: 둥근 `fg` 사각 안 프롬프트 `>`·체커기(`panel`)와 `hot` 커서 (앱 아이콘과 같은 모양). 무궁화: 다섯 꽃잎. 숲: 둥근 `accent` 안 전나무.
class BrandMark extends StatelessWidget {
  const BrandMark({super.key, this.size = 20});
  final double size;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return CustomPaint(
      key: ValueKey('brand-mark-${p.look.mark.name}'),
      size: Size.square(size),
      painter: _MarkPainter(p),
    );
  }
}

class _MarkPainter extends CustomPainter {
  _MarkPainter(this.p);
  final Palette p;

  @override
  void paint(Canvas canvas, Size size) {
    switch (p.look.mark) {
      case BrandMarkStyle.terminal:
        _terminal(canvas, size);
      case BrandMarkStyle.flower:
        _flower(canvas, size);
      case BrandMarkStyle.racing:
        canvas.scale(size.width / 44);
        canvas.translate(0, 6);
        canvas.drawPath(
          Path()
            ..moveTo(0, 28)
            ..lineTo(12, 4)
            ..lineTo(17, 4)
            ..lineTo(5, 28)
            ..close()
            ..moveTo(9, 28)
            ..lineTo(21, 4)
            ..lineTo(39, 4)
            ..quadraticBezierTo(46, 4, 42, 12)
            ..lineTo(39, 18)
            ..quadraticBezierTo(37, 22, 32, 22)
            ..lineTo(21, 22)
            ..lineTo(24, 16)
            ..lineTo(31, 16)
            ..lineTo(34, 11)
            ..lineTo(25, 11)
            ..lineTo(16, 28)
            ..close(),
          Paint()..color = p.brand,
        );
      case BrandMarkStyle.tree:
        _tree(canvas, size);
    }
  }

  /// 기본 테마의 사이드바 로고. 둥근 사각형 안에 프롬프트 `>`, 주황 커서, 체커기.
  void _terminal(Canvas canvas, Size size) {
    final k = size.width / 64;
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(14 * k)),
      Paint()..color = p.fg,
    );
    canvas.drawPath(
      Path()
        ..moveTo(14 * k, 22 * k)
        ..lineTo(26 * k, 32 * k)
        ..lineTo(14 * k, 42 * k),
      Paint()
        ..color = p.panel
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6 * k
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(30 * k, 39 * k, 15 * k, 5.5 * k),
        Radius.circular(2 * k),
      ),
      Paint()..color = p.hot,
    );
    final cell = Paint()..color = p.panel;
    for (final (x, y) in const [
      (39.0, 11.0),
      (49.0, 11.0),
      (44.0, 16.0),
      (39.0, 21.0),
      (49.0, 21.0),
    ]) {
      canvas.drawRect(Rect.fromLTWH(x * k, y * k, 5 * k, 5 * k), cell);
    }
  }

  void _flower(Canvas canvas, Size size) {
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(size.width / 40);
    final petal = Path()
      ..moveTo(0, -2)
      ..cubicTo(-2, -5, -12, -11, -7, -17)
      ..quadraticBezierTo(-3, -20, 0, -17)
      ..quadraticBezierTo(4, -20, 7, -17)
      ..cubicTo(11, -11, 2, -5, 0, -2)
      ..lineTo(0, -9);
    final pen = Paint()
      ..color = p.navigation
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.2
      ..strokeJoin = StrokeJoin.round;
    for (var i = 0; i < 5; i++) {
      canvas.drawPath(petal, pen);
      canvas.rotate(2 * math.pi / 5);
    }
    canvas.drawCircle(Offset.zero, 3, Paint()..color = p.navigation);
    canvas.restore();
  }

  /// 숲 테마의 호수 위로 겹치는 두 능선.
  void _tree(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 24);
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..color = p.accent
      ..strokeWidth = 2.1
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(
      Path()
        ..moveTo(2, 14)
        ..lineTo(8, 5)
        ..lineTo(14, 14)
        ..moveTo(12, 11)
        ..lineTo(15, 7)
        ..lineTo(22, 14)
        ..moveTo(3, 17)
        ..lineTo(21, 17)
        ..moveTo(8, 21)
        ..lineTo(16, 21),
      pen,
    );
    canvas.drawCircle(const Offset(18.5, 4), 1.6, Paint()..color = p.brand);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_MarkPainter old) => old.p != p;
}

/// 최소화, 최대화/복원, 닫기 (46×[height]). 닫기 hover는 Windows와 같은 빨강.
class WindowButtons extends StatelessWidget {
  const WindowButtons({
    super.key,
    required this.chrome,
    this.height = WindowStripMetrics.height,
  });
  final WindowChrome chrome;
  final double height;

  @override
  Widget build(BuildContext context) =>
      ListenableBuilder(listenable: chrome, builder: (context, _) => _build());

  Widget _build() {
    final max = chrome.maximized;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(width: 6),
        _WindowButton(
          key: const ValueKey('window-minimize'),
          tooltip: L.windowMinimize,
          icon: Icons.remove,
          height: height,
          onPressed: chrome.minimize,
        ),
        _WindowButton(
          key: const ValueKey('window-maximize'),
          tooltip: max ? L.windowRestore : L.windowMaximize,
          icon: max ? Icons.filter_none : Icons.crop_square,
          iconSize: max ? 12 : 14,
          height: height,
          onPressed: chrome.toggleMaximize,
        ),
        _WindowButton(
          key: const ValueKey('window-close'),
          tooltip: L.windowClose,
          icon: Icons.close,
          close: true,
          height: height,
          onPressed: chrome.close,
        ),
      ],
    );
  }
}

class _WindowButton extends StatefulWidget {
  const _WindowButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    required this.height,
    this.iconSize = 14,
    this.close = false,
  });
  final String tooltip;
  final double height;
  final IconData icon;
  final double iconSize;
  final bool close;
  final VoidCallback onPressed;

  @override
  State<_WindowButton> createState() => _WindowButtonState();
}

class _WindowButtonState extends State<_WindowButton> {
  bool _hover = false;

  static const _closeRed = Color(0xFFE81123);

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final bg = !_hover
        ? const Color(0x00000000)
        : widget.close
        ? _closeRed
        : Color.alphaBlend(p.fillHover, p.panel);
    final fg = _hover
        ? (widget.close ? const Color(0xFFFFFFFF) : p.fg)
        : p.muted;
    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 600),
      child: Semantics(
        button: true,
        label: widget.tooltip,
        excludeSemantics: true,
        child: MouseRegion(
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onPressed,
            child: Container(
              width: 46,
              height: widget.height,
              color: bg,
              alignment: Alignment.center,
              child: Icon(widget.icon, size: widget.iconSize, color: fg),
            ),
          ),
        ),
      ),
    );
  }
}

/// 창 버튼 줄 크기.
abstract final class WindowStripMetrics {
  /// 창 버튼 줄 높이 (예전 상단 바 44px보다 낮다).
  static const height = 32.0;
}
