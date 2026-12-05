// 창 끌기 영역 (DESIGN.md 8장 "상단 바 없음", 2026-12-05 상단 바 없앰).
// Windows 기본 제목 표시줄은 런너가 숨긴다. 사이드바 머리·접힌 띠·창 버튼 줄이 이 영역으로 감싸진다.
// 빈 곳(로고, 버튼 사이 여백)을 끌면 창이 움직이고 두 번 누르면 최대화/복원. 맨 위 4px는 위쪽 크기 조절.
// 창 명령은 `WindowChrome`(런너 채널) 하나로만 보낸다. 실제 창 동작은 수동으로 확인한다.

import 'package:material_ui/material_ui.dart';

import '../i18n/strings.dart';
import '../notify/desktop_shell.dart';
import '../theme/tokens.dart';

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
          if (!chrome.maximized)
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

/// 임시 로고: 둥근 `fg` 사각 안 막대 3줄, 마지막 줄 `hot` (목업 `.brand .mark`).
class BrandMark extends StatelessWidget {
  const BrandMark({super.key, this.size = 20});
  final double size;

  @override
  Widget build(BuildContext context) => CustomPaint(size: Size.square(size), painter: _MarkPainter(context.pal));
}

class _MarkPainter extends CustomPainter {
  _MarkPainter(this.p);
  final Palette p;

  @override
  void paint(Canvas canvas, Size size) {
    final k = size.width / 20;
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(5 * k)),
      Paint()..color = p.fg,
    );
    void bar(double x, double y, double w, Color c) => canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(x * k, y * k, w * k, 2.2 * k), Radius.circular(1.1 * k)),
      Paint()..color = c,
    );
    bar(4.5, 5, 11, p.panel);
    bar(4.5, 8.9, 7.5, p.panel);
    bar(4.5, 12.8, 4.5, p.hot);
  }

  @override
  bool shouldRepaint(_MarkPainter old) => old.p != p;
}

/// 최소화, 최대화/복원, 닫기 (46×[height]). 닫기 hover는 Windows와 같은 빨강.
class WindowButtons extends StatelessWidget {
  const WindowButtons({super.key, required this.chrome, this.height = WindowStripMetrics.height});
  final WindowChrome chrome;
  final double height;

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: chrome, builder: (context, _) => _build());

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
    final fg = _hover ? (widget.close ? const Color(0xFFFFFFFF) : p.fg) : p.muted;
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
