// 상단 바 = 커스텀 제목 표시줄 (DESIGN.md 8.1 "M6.0 UI 개편" 창 = 상단 바).
// Windows 기본 제목 표시줄은 런너가 숨기고, 이 바가 창 맨 위 전체 폭을 맡는다.
// 빈 곳(로고, 버튼 사이 여백)을 끌면 창이 움직이고 두 번 누르면 최대화/복원. 맨 위 4px는 위쪽 크기 조절.
// 창 명령은 `WindowChrome`(런너 채널) 하나로만 보낸다. 실제 창 동작은 수동으로 확인한다.

import 'package:material_ui/material_ui.dart';

import '../i18n/strings.dart';
import '../notify/desktop_shell.dart';
import '../theme/tokens.dart';
import 'sidebar.dart' show Sidebar;

class TitleBar extends StatelessWidget {
  const TitleBar({super.key, this.chrome, this.compactBrand = false, this.children = const []});

  /// 없으면(테스트 셸) 창 버튼과 끌기가 없다.
  final WindowChrome? chrome;

  /// 좁은 창: 로고 칸을 마크만 남긴다.
  final bool compactBrand;

  /// 로고 칸 뒤에 놓을 것(탭, 찾기 자리, 여백, 버튼). 누를 수 없는 빈 곳은 끌기 영역이 된다.
  final List<Widget> children;

  static const height = 44.0;

  /// 좁은 창의 로고 칸(마크만) 폭.
  static const compactBrandWidth = 56.0;
  static const _resizeBand = 4.0;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final chrome = this.chrome;
    final bar = Row(
      children: [
        SizedBox(
          key: const ValueKey('titlebar-brand'),
          width: compactBrand ? compactBrandWidth : Sidebar.width,
          height: height,
          // 로고는 누를 수 없다: 끌기·두 번 누르기가 아래 층으로 간다.
          child: IgnorePointer(
            child: Padding(
              padding: const EdgeInsets.only(left: 14),
              child: Row(
                children: [
                  const BrandMark(size: 20),
                  if (!compactBrand) ...[
                    const SizedBox(width: 9),
                    Flexible(
                      child: Text(
                        L.appName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: F.text(size: 13.5, weight: 590, color: p.fg).copyWith(letterSpacing: -0.13),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        ...children,
        if (chrome != null) WindowButtons(chrome: chrome),
      ],
    );
    final content = Container(
      height: height,
      decoration: BoxDecoration(
        color: p.panel,
        border: Border(bottom: BorderSide(color: p.line)),
      ),
      child: chrome == null
          ? bar
          : ListenableBuilder(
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
                  bar,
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
            ),
    );
    return Semantics(container: true, child: content);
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

/// 최소화, 최대화/복원, 닫기 (46×44). 닫기 hover는 Windows와 같은 빨강.
class WindowButtons extends StatelessWidget {
  const WindowButtons({super.key, required this.chrome});
  final WindowChrome chrome;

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
          onPressed: chrome.minimize,
        ),
        _WindowButton(
          key: const ValueKey('window-maximize'),
          tooltip: max ? L.windowRestore : L.windowMaximize,
          icon: max ? Icons.filter_none : Icons.crop_square,
          iconSize: max ? 12 : 14,
          onPressed: chrome.toggleMaximize,
        ),
        _WindowButton(
          key: const ValueKey('window-close'),
          tooltip: L.windowClose,
          icon: Icons.close,
          close: true,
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
    this.iconSize = 14,
    this.close = false,
  });
  final String tooltip;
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
              height: TitleBar.height,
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
