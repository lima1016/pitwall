// 오른쪽 클릭 메뉴. 누른 자리에 [MenuAnchor]를 연다.
// 메뉴 모양은 [pwMenuStyle]·[pwMenuItemStyle]과 같게 둔다.

import 'package:flutter/gestures.dart' show TapGestureRecognizer, kPrimaryMouseButton;
import 'package:flutter/services.dart' show HardwareKeyboard;
import 'package:material_ui/material_ui.dart';

import '../platform.dart';
import 'new_session_dialog.dart' show pwMenuStyle;

/// [child]를 오른쪽 클릭하면 그 자리에 [menuChildren]을 연다. [menuChildren]이 비었으면 아무것도 하지 않는다.
class ContextMenuRegion extends StatefulWidget {
  const ContextMenuRegion({
    super.key,
    required this.menuChildren,
    required this.child,
    this.minWidth = 200,
    this.onOpen,
    this.onClose,
  });

  final List<Widget> menuChildren;
  final Widget child;
  final double minWidth;
  final VoidCallback? onOpen;
  final VoidCallback? onClose;

  @override
  State<ContextMenuRegion> createState() => _ContextMenuRegionState();
}

class _ContextMenuRegionState extends State<ContextMenuRegion> {
  final _menu = MenuController();
  TapGestureRecognizer? _controlClick;

  @override
  void dispose() {
    _controlClick?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.menuChildren.isEmpty) return widget.child;
    // 메뉴 기준점은 [child]를 감싸지 않고 같은 자리에 겹쳐 둔다. 감싸면 [child] 안의 다른 메뉴([⋯])가 이 메뉴의
    // 하위 메뉴로 묶여 Esc·바깥 누르기로 닫히는 동작이 바뀐다.
    return Stack(
      children: [
        GestureDetector(
          behavior: HitTestBehavior.translucent,
          onSecondaryTapUp: (d) => _menu.open(position: d.localPosition),
          child: widget.child,
        ),
        // 행의 일반 클릭보다 먼저 제스처 경쟁에 참여해 메뉴를 열 때 행까지 선택되지 않게 한다.
        if (isMac)
          Positioned.fill(
            child: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: (event) {
                if (event.buttons == kPrimaryMouseButton && HardwareKeyboard.instance.isControlPressed) {
                  final click = _controlClick ??= TapGestureRecognizer()
                    ..onTapUp = (d) => _menu.open(position: d.localPosition);
                  click.addPointer(event);
                }
              },
            ),
          ),
        Positioned.fill(
          child: IgnorePointer(
            child: MenuAnchor(
              controller: _menu,
              style: pwMenuStyle(context, minWidth: widget.minWidth),
              onOpen: widget.onOpen,
              onClose: widget.onClose,
              menuChildren: widget.menuChildren,
              child: const SizedBox.expand(),
            ),
          ),
        ),
      ],
    );
  }
}
