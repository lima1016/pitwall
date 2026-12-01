// Ctrl+K 빠른 이동 창 (DESIGN.md 8.1 "빠른 이동", 2026-12-01).
// 세션·프로젝트·브랜치를 흐린 찾기로 고르고 Enter(또는 누르기)로 연다. 여는 동작은 기존 `openSession`/`openProject`뿐이다.
// 권한 응답·세션 시작 같은 쓰기 동작은 없다.

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../state/quick_switch.dart';
import '../theme/tokens.dart';
import 'common.dart';

/// 빠른 이동 창을 연다. 이미 떠 있으면(다른 대화상자 포함) 부르는 쪽이 막는다.
Future<void> showQuickSwitcher(BuildContext context, BoardController controller) => showDialog<void>(
  context: context,
  barrierColor: const Color(0x33000000),
  builder: (_) => QuickSwitcher(controller: controller),
);

/// Ctrl+K (Ctrl만, 다른 수식키 없이). 물리 키로도 맞춰 두벌식에서도 된다.
bool isQuickSwitchKey(KeyEvent e, HardwareKeyboard kb) {
  if (e is! KeyDownEvent) return false;
  if (!kb.isControlPressed || kb.isAltPressed || kb.isShiftPressed || kb.isMetaPressed) return false;
  return e.logicalKey == LogicalKeyboardKey.keyK || e.physicalKey == PhysicalKeyboardKey.keyK;
}

class QuickSwitcher extends StatefulWidget {
  const QuickSwitcher({super.key, required this.controller});
  final BoardController controller;

  @override
  State<QuickSwitcher> createState() => _QuickSwitcherState();
}

class _QuickSwitcherState extends State<QuickSwitcher> {
  final _query = TextEditingController();
  final _scroll = ScrollController();
  int _index = 0;

  BoardController get c => widget.controller;

  @override
  void dispose() {
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  List<QuickItem> get _items => quickSwitchItems(
    sessions: c.board.sessions,
    projects: c.board.projects,
    projectName: (id) => c.board.projectName(id) ?? L.projectsUnclassified,
    query: _query.text,
  );

  void _open(QuickItem it) {
    Navigator.of(context).pop();
    switch (it.kind) {
      case QuickKind.session || QuickKind.branch:
        final s = it.session;
        if (s != null) c.openSession(s);
      case QuickKind.project:
        final id = it.projectId;
        if (id != null) c.openProject(id);
    }
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e, List<QuickItem> items) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    if (e.logicalKey == LogicalKeyboardKey.arrowDown) {
      setState(() => _index = items.isEmpty ? 0 : (_index + 1) % items.length);
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.arrowUp) {
      setState(() => _index = items.isEmpty ? 0 : (_index - 1 + items.length) % items.length);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final items = _items;
        if (_index >= items.length) _index = items.isEmpty ? 0 : items.length - 1;
        return Dialog(
          alignment: Alignment.topCenter,
          backgroundColor: p.surface,
          surfaceTintColor: const Color(0x00000000),
          elevation: 0,
          insetPadding: const EdgeInsets.fromLTRB(S.s4, 64, S.s4, S.s4),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(R.lg), side: BorderSide(color: p.lineStrong)),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560, maxHeight: 460),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Focus(
                  onKeyEvent: (n, e) => _onKey(n, e, items),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                    child: Row(
                      children: [
                        Icon(Icons.search, size: 16, color: p.muted),
                        const SizedBox(width: S.s2),
                        Expanded(
                          child: TextField(
                            key: const ValueKey('quick-query'),
                            controller: _query,
                            autofocus: true,
                            onChanged: (_) => setState(() => _index = 0),
                            onSubmitted: (_) {
                              if (items.isNotEmpty) _open(items[_index]);
                            },
                            style: F.text(size: 14, color: p.fg),
                            cursorColor: p.accent,
                            decoration: InputDecoration(
                              isDense: true,
                              border: InputBorder.none,
                              hintText: L.quickPlaceholder,
                              hintStyle: F.text(size: 14, color: p.faint),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                Container(height: 1, color: p.line),
                if (items.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(S.s4),
                    child: Text(L.quickEmpty, textAlign: TextAlign.center, style: F.text(size: 13, color: p.muted)),
                  )
                else
                  Flexible(
                    child: ListView.builder(
                      controller: _scroll,
                      shrinkWrap: true,
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      itemCount: items.length,
                      itemBuilder: (context, i) => _Row(
                        key: ValueKey('quick-item-$i'),
                        item: items[i],
                        selected: i == _index,
                        onTap: () => _open(items[i]),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({super.key, required this.item, required this.selected, required this.onTap});
  final QuickItem item;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final s = item.session;
    final Widget lead = switch (item.kind) {
      QuickKind.session when s != null => StatusGlyph(s.status, size: 14),
      QuickKind.project => Icon(Icons.folder_outlined, size: 14, color: p.muted),
      _ => Icon(Icons.call_split, size: 14, color: p.muted),
    };
    final kind = switch (item.kind) {
      QuickKind.session => L.quickKindSession,
      QuickKind.project => L.quickKindProject,
      QuickKind.branch => L.quickKindBranch,
    };
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: HoverSurface(
        onTap: onTap,
        color: selected ? p.fillHover : const Color(0x00000000),
        noBorder: true,
        radius: R.sm,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        child: Row(
          children: [
            SizedBox(width: 16, child: Center(child: lead)),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: item.kind == QuickKind.branch
                        ? F.code(size: 12.5, color: p.fg)
                        : F.text(size: 13, weight: 510, color: p.fg),
                  ),
                  if (item.subtitle case final sub? when sub.isNotEmpty)
                    Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 11.5, color: p.muted)),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Text(kind, style: F.text(size: 11, color: p.faint)),
          ],
        ),
      ),
    );
  }
}
