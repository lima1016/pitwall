// 팀 채널 입력칸 (DESIGN.md 4.9): Enter 보내기, Shift+Enter 줄바꿈, 한글 조합 중 Enter는 입력칸에 맡긴다.
// `@`를 치면 입력칸 위에 팀원 목록이 덮어 뜬다(레이아웃을 밀지 않는다). 포커스는 스스로 가져가지 않는다.

import 'dart:convert' show utf8;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../i18n/strings.dart';
import '../state/team_mentions.dart';
import '../theme/tokens.dart';
import 'common.dart';
import 'dialog_kit.dart' show PwPressable;
import 'new_session_dialog.dart' show pwMenuStyle, pwMenuItemStyle;

/// 본문 한도 (서버와 같다, UTF-8 바이트).
const teamTextMaxBytes = 8192;

class _Item {
  const _Item({required this.key, required this.name, required this.detail});
  final String key;
  final String name;
  final String detail;
}

class TeamComposer extends StatefulWidget {
  const TeamComposer({
    super.key,
    required this.members,
    required this.sending,
    required this.onSend,
    this.draft = '',
    this.onDraft,
    this.target,
    this.onTarget,
  });
  final List<Session> members;
  final bool sending;

  /// 전에 쓰다 만 글. 바뀌면 [onDraft]로 알린다.
  final String draft;
  final String? target;
  final ValueChanged<String?>? onTarget;
  final ValueChanged<String>? onDraft;

  /// true면 (그 사이 고쳐 쓰지 않았을 때만) 입력칸을 비운다.
  final Future<bool> Function(String text, List<String>? targets) onSend;

  @override
  State<TeamComposer> createState() => _TeamComposerState();
}

class _TeamComposerState extends State<TeamComposer> {
  late final _text = TextEditingController(text: widget.draft);
  final _focus = FocusNode();
  final _overlay = OverlayPortalController();
  final _link = LayerLink();
  final _sel = ValueNotifier<int>(0);

  /// Esc로 닫은 `@`의 위치. 그 단어를 벗어날 때까지 다시 열지 않는다.
  int? _dismissed;
  String? _lastQuery;

  @override
  void initState() {
    super.initState();
    _text.addListener(_sync);
    _focus.addListener(_sync);
  }

  @override
  void dispose() {
    _text.removeListener(_sync);
    _focus.removeListener(_sync);
    _text.dispose();
    _sel.dispose();
    _focus.dispose();
    super.dispose();
  }

  int get _bytes => utf8.encode(_text.text).length;

  late String? _choice = widget.target;
  bool get _missing =>
      _choice != null && _choice != '' && _choice != '*' && !widget.members.any((s) => s.key == _choice);
  bool get _invalid => _missing || (_choice == null && unresolvedMention(_text.text, widget.members));
  List<String>? get _targets {
    if (_choice == '') return [];
    if (_choice == '*') return null;
    if (_choice != null) {
      return [
        for (final s in widget.members)
          if (s.key == _choice) s.id,
      ];
    }
    return mentionTargets(_text.text, widget.members);
  }

  bool get _canSend => !_invalid && !widget.sending && _text.text.trim().isNotEmpty && _bytes <= teamTextMaxBytes;

  ({int start, String query})? get _query {
    final sel = _text.selection;
    if (!sel.isValid || !sel.isCollapsed) return null;
    return mentionQuery(_text.text, sel.baseOffset);
  }

  /// 열린 목록의 항목 (팀원). 닫혀 있으면 빈 목록.
  List<_Item> get _items {
    final q = _query;
    if (q == null || q.start == _dismissed) return const [];
    final lower = q.query.toLowerCase();
    return [
      for (final s in widget.members)
        if (s.name.toLowerCase().startsWith(lower))
          _Item(key: 'team-mention-${s.key}', name: s.name, detail: L.status(s.status)),
    ];
  }

  bool get _open => _focus.hasFocus && _items.isNotEmpty;

  /// 글·캐럿이 바뀔 때마다: 목록 열고 닫기, 고른 줄은 검색어가 바뀌면 맨 위로.
  void _sync() {
    widget.onDraft?.call(_text.text);
    final q = _query;
    if (q?.start != _dismissed) _dismissed = null;
    final key = q == null ? null : '${q.start}:${q.query}';
    if (key != _lastQuery) {
      _lastQuery = key;
      _sel.value = 0;
    }
    final open = _open;
    if (open && !_overlay.isShowing) {
      _overlay.show();
    } else if (!open && _overlay.isShowing) {
      _overlay.hide();
    }
  }

  void _pick(_Item item) {
    final q = _query;
    if (q == null) return;
    final caret = _text.selection.baseOffset;
    final insert = '@${item.name} ';
    final text = _text.text.replaceRange(q.start, caret, insert);
    final at = q.start + insert.length;
    _text.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: at),
    );
    _focus.requestFocus();
  }

  Future<void> _send() async {
    if (!_canSend) return;
    final sent = _text.text;
    final ok = await widget.onSend(sent, _targets);
    // 기다리는 사이 고쳐 쓴 글은 지우지 않는다.
    if (ok && mounted && _text.text == sent) _text.clear();
  }

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    final composing = _text.value.composing;
    if (composing.isValid && !composing.isCollapsed) return KeyEventResult.ignored;
    final k = e.logicalKey;
    final items = _items;
    if (items.isNotEmpty) {
      if (k == LogicalKeyboardKey.arrowDown || k == LogicalKeyboardKey.arrowUp) {
        _sel.value = (_sel.value + (k == LogicalKeyboardKey.arrowDown ? 1 : -1)).clamp(0, items.length - 1);
        return KeyEventResult.handled;
      }
      if (k == LogicalKeyboardKey.escape) {
        _dismissed = _query?.start;
        _sync();
        return KeyEventResult.handled;
      }
      if (k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter || k == LogicalKeyboardKey.tab) {
        _pick(items[_sel.value.clamp(0, items.length - 1)]);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (k != LogicalKeyboardKey.enter && k != LogicalKeyboardKey.numpadEnter) return KeyEventResult.ignored;
    if (HardwareKeyboard.instance.isShiftPressed) return KeyEventResult.ignored;
    _send();
    return KeyEventResult.handled;
  }

  Widget _list(double width) => ListenableBuilder(
    listenable: Listenable.merge([_text, _sel]),
    builder: (context, _) => _listBody(context, width),
  );

  Widget _listBody(BuildContext context, double width) {
    final p = context.pal;
    final items = _items;
    final sel = _sel.value.clamp(0, items.isEmpty ? 0 : items.length - 1);
    return CompositedTransformFollower(
      link: _link,
      targetAnchor: Alignment.topLeft,
      followerAnchor: Alignment.bottomLeft,
      offset: const Offset(0, -4),
      child: Align(
        // 따라가는 상자는 화면 크기다. 그 아래쪽이 입력칸 위에 붙으므로 목록도 아래에 둔다.
        alignment: Alignment.bottomLeft,
        // 목록을 눌러도 입력칸의 포커스가 풀리지 않게 한다.
        child: TextFieldTapRegion(
          child: Container(
            width: width,
            constraints: const BoxConstraints(maxHeight: 240),
            child: Material(
              key: const ValueKey('team-mention-list'),
              color: p.bg,
              elevation: 4,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(R.sm),
                side: BorderSide(color: p.line),
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < items.length; i++)
                      _MentionRow(item: items[i], selected: i == sel, onTap: () => _pick(items[i])),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _recipientMenu(Palette p, String title) {
    Widget option(String? value, String id, String label, IconData icon) {
      final selected = value == _choice;
      return MenuItemButton(
        key: ValueKey('target-option-$id'),
        style: pwMenuItemStyle(context),
        leadingIcon: Icon(icon, size: 16, color: selected ? p.accent : p.muted),
        trailingIcon: selected ? Icon(Icons.check_rounded, key: ValueKey('target-selected-$id'), size: 16, color: p.accent) : null,
        onPressed: () {
          setState(() => _choice = value);
          widget.onTarget?.call(value);
          _focus.requestFocus();
        },
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 176),
          child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      );
    }

    final color = _invalid ? p.hot : p.fg;
    return MenuAnchor(
      style: pwMenuStyle(context, minWidth: 216),
      menuChildren: [
        option(null, 'auto', L.routeAuto, Icons.alternate_email),
        option('*', 'all', L.routeAll, Icons.groups_outlined),
        option('', 'note', L.routeNote, Icons.note_alt_outlined),
        if (widget.members.isNotEmpty) Divider(height: 9, color: p.line),
        for (final member in widget.members)
          option(member.key, member.key, member.name, Icons.person_outline),
      ],
      builder: (context, menu, _) => Tooltip(
        message: L.routeChoose,
        child: PwPressable(
          key: const ValueKey('team-target'),
          semanticLabel: L.routeChoose,
          color: p.surface,
          borderColor: _invalid ? p.hot : menu.isOpen ? p.accent : p.line,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          onPressed: () => menu.isOpen ? menu.close() : menu.open(),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(switch (_choice) {
              null => Icons.alternate_email,
              '*' => Icons.groups_outlined,
              '' => Icons.note_alt_outlined,
              _ => Icons.person_outline,
            }, size: 15, color: _invalid ? p.hot : p.accent),
            const SizedBox(width: 6),
            Flexible(child: Text(_invalid ? L.routeInvalid : title, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: F.text(size: 12, weight: 600, color: color))),
            const SizedBox(width: 6),
            Icon(menu.isOpen ? Icons.expand_less : Icons.expand_more, size: 16, color: p.muted),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return ListenableBuilder(
      listenable: _text,
      builder: (context, _) {
        final bytes = _bytes;
        final ids = _targets;
        final title = _missing
            ? L.teamNotIn
            : ids == null
            ? '${L.routeAll} · ${widget.members.length}'
            : ids.isEmpty
            ? L.routeNote
            : widget.members.where((s) => ids.contains(s.id)).map((s) => s.name).join(', ');
        return DecoratedBox(
          decoration: BoxDecoration(
            color: p.bg,
            border: Border.all(color: _invalid ? p.hot : p.line),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 8, 8, 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Flexible(child: _recipientMenu(p, title)),
                    const SizedBox(width: 10),
                    Text(_choice == null ? L.routeAuto : L.routeFixed, style: F.text(size: 11, color: p.muted)),
                  ],
                ),
                LayoutBuilder(
                  builder: (context, box) => OverlayPortal(
                    controller: _overlay,
                    overlayChildBuilder: (_) => _list(box.maxWidth),
                    child: CompositedTransformTarget(
                      link: _link,
                      child: Focus(
                        onKeyEvent: _key,
                        child: TextField(
                          key: const ValueKey('team-chat-input'),
                          controller: _text,
                          focusNode: _focus,
                          minLines: 2,
                          maxLines: 5,
                          keyboardType: TextInputType.multiline,
                          style: F.text(size: 14, color: p.fg),
                          cursorColor: p.accent,
                          decoration: InputDecoration(
                            isDense: true,
                            hintText: L.routePlaceholder,
                            hintStyle: F.text(size: 13, color: p.faint),
                            border: InputBorder.none,
                            contentPadding: const EdgeInsets.symmetric(vertical: 5),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _invalid ? L.routeHelp : L.routeKeys,
                        overflow: TextOverflow.ellipsis,
                        maxLines: 1,
                        style: F.text(size: 11, color: _invalid ? p.hot : p.muted),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: PwButton(
                          key: const ValueKey('team-chat-send'),
                          icon: Icons.arrow_upward_rounded,
                          label: _invalid
                              ? L.teamSend
                              : ids != null && ids.isEmpty
                              ? L.routeNote
                              : '$title · ${L.teamSend}',
                          onPressed: _canSend ? _send : null,
                        ),
                      ),
                    ),
                  ],
                ),
                if (bytes > teamTextMaxBytes)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(L.teamTooLong(bytes), style: F.text(size: 11.5, color: p.bad)),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _MentionRow extends StatelessWidget {
  const _MentionRow({required this.item, required this.selected, required this.onTap});
  final _Item item;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return InkWell(
      key: ValueKey(item.key),
      onTap: onTap,
      child: Container(
        width: double.infinity,
        color: selected ? p.accent.withValues(alpha: 0.15) : null,
        padding: const EdgeInsets.symmetric(horizontal: S.s2, vertical: 6),
        child: Row(
          children: [
            Flexible(
              child: Text(
                '@${item.name}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: F.text(size: 12.5, weight: 600, color: p.fg),
              ),
            ),
            const SizedBox(width: S.s2),
            Text(item.detail, maxLines: 1, style: F.text(size: 11.5, color: p.muted)),
          ],
        ),
      ),
    );
  }
}
