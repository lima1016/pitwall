// 권한 요청의 [허용] [거부] (DESIGN.md 4.4).
// 보내는 것은 오직 사용자가 버튼이나 팝업 단축키를 눌렀을 때다. 마우스로 [거부]를 누르면 사유 입력칸(선택)을 먼저 연다.

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../i18n/strings.dart';
import '../platform.dart';
import '../theme/tokens.dart';
import 'common.dart';

typedef AnswerCallback = void Function(Decision decision, String? message);

/// 포커스를 옮기지 않고 팝업에 답하는 키: 1 허용, 2 거부, 3 나중에. macOS는 Option.
String approvalKey(int n) => isMac ? '⌥$n' : 'Alt+$n';

/// 입력 중에 뜬 팝업은 사용자가 직접 카드를 선택할 때만 포커스를 받는다.
class ApprovalFocus extends StatefulWidget {
  const ApprovalFocus({super.key, required this.autofocus, required this.onActivate, required this.builder});
  final bool autofocus;
  final VoidCallback onActivate;
  final Widget Function(bool active) builder;

  @override
  State<ApprovalFocus> createState() => _ApprovalFocusState();
}

class _ApprovalFocusState extends State<ApprovalFocus> {
  final keys = FocusNode(debugLabel: 'approval');
  late bool active = widget.autofocus;

  void syncFocus(bool focused) {
    if (mounted && active != focused) setState(() => active = focused);
  }

  @override
  void dispose() {
    keys.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.translucent,
    onTap: () {
      if (keys.context?.mounted != true) return;
      widget.onActivate();
      keys.requestFocus();
    },
    child: widget.builder(active),
  );
}

class PermissionActions extends StatefulWidget {
  const PermissionActions({super.key, required this.busy, required this.onAnswer, this.onDefer});
  final VoidCallback? onDefer;

  /// 응답을 보내는 중. 모든 버튼을 막는다 (중복 클릭 방지).
  final bool busy;

  /// 거부 사유는 비어 있으면 null (서버가 기본 사유를 넣는다).
  final AnswerCallback onAnswer;

  @override
  State<PermissionActions> createState() => _PermissionActionsState();
}

class _PermissionActionsState extends State<PermissionActions> {
  bool _denying = false;
  final _reason = TextEditingController();

  late final _popup = context.findAncestorStateOfType<_ApprovalFocusState>();

  @override
  void initState() {
    super.initState();
    if (_popup?.active == true) _focusPopup();
  }

  void _focusPopup() {
    // 같은 프레임에 열린 분할 터미널이 자동 포커스를 잡은 뒤 한 번만 요청한다.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Future.microtask(() {
        if (mounted && !_denying && ModalRoute.of(context)?.isCurrent == true) _popup?.keys.requestFocus();
      });
    });
  }

  KeyEventResult _decide(FocusNode node, KeyEvent event) {
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isShiftPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed ||
        ModalRoute.of(context)?.isCurrent != true) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (event is KeyDownEvent && !event.synthesized && !widget.busy) widget.onDefer?.call();
      return KeyEventResult.handled;
    }
    final decision = switch (event.logicalKey) {
      LogicalKeyboardKey.digit1 || LogicalKeyboardKey.numpad1 => Decision.allow,
      LogicalKeyboardKey.digit2 || LogicalKeyboardKey.numpad2 => Decision.deny,
      _ => null,
    };
    if (decision == null) return KeyEventResult.ignored;
    if (event is KeyDownEvent && !event.synthesized && !widget.busy) {
      widget.onAnswer(decision, null);
    }
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  void _sendDeny() {
    if (widget.busy) return;
    final m = _reason.text.trim();
    widget.onAnswer(Decision.deny, m.isEmpty ? null : m);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final busy = widget.busy;
    final sending = busy ? Text(L.permSending, style: F.text(size: 12, color: p.muted)) : const SizedBox.shrink();

    if (_denying) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Label(L.permDenyReason),
          const SizedBox(height: S.s1),
          TextField(
            controller: _reason,
            autofocus: true,
            enabled: !busy,
            onSubmitted: (_) => _sendDeny(),
            style: F.text(size: 13, color: p.fg),
            cursorColor: p.accent,
            decoration: InputDecoration(
              isDense: true,
              hintText: L.permDenyPlaceholder,
              hintStyle: F.text(size: 13, color: p.faint),
              filled: true,
              fillColor: p.surface,
              contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(R.sm),
                borderSide: BorderSide(color: p.line),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(R.sm),
                borderSide: BorderSide(color: p.ring, width: 2),
              ),
              disabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(R.sm),
                borderSide: BorderSide(color: p.lineSoft),
              ),
            ),
          ),
          const SizedBox(height: S.s2),
          Wrap(
            spacing: S.s2,
            runSpacing: S.s2,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              PwButton(label: L.permDenySubmit, kind: ButtonKind.danger, onPressed: busy ? null : _sendDeny),
              PwButton(
                label: L.permCancel,
                kind: ButtonKind.secondary,
                onPressed: busy ? null : () {
                  setState(() => _denying = false);
                  if (widget.onDefer != null) _focusPopup();
                },
              ),
              sending,
            ],
          ),
        ],
      );
    }

    final shortcuts = _popup?.active == true && !busy;
    // 팝업 밖(터미널 등)에 포커스가 있으면 Alt+숫자로 답한다.
    final altKeys = widget.onDefer != null && !shortcuts && !busy;
    String key(int n) => shortcuts ? '$n  ' : (altKeys ? '${approvalKey(n)}  ' : '');
    final buttons = Wrap(
      spacing: S.s2,
      runSpacing: S.s2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        PwButton(
          label: '${key(1)}${L.permAllow}',
          icon: Icons.check,
          onPressed: busy ? null : () => widget.onAnswer(Decision.allow, null),
        ),
        PwButton(
          label: '${key(2)}${L.permDeny}',
          icon: Icons.close,
          kind: ButtonKind.danger,
          onPressed: busy ? null : () => setState(() => _denying = true),
        ),
        sending,
      ],
    );
    if (widget.onDefer == null) return buttons;
    return Focus(
      focusNode: _popup?.keys,
      onKeyEvent: _decide,
      onFocusChange: _popup?.syncFocus,
      child: buttons,
    );
  }
}

/// 권한 요청 요약 + (답할 수 있으면) [허용] [거부], 없으면 어디서 답할지 안내.
/// 카드와 크게 보기가 같이 쓴다.
class PermissionBlock extends StatelessWidget {
  const PermissionBlock({
    super.key,
    required this.session,
    required this.busy,
    required this.onAnswer,
    this.onDefer,
  });
  final VoidCallback? onDefer;
  final Session session;
  final bool busy;
  final AnswerCallback onAnswer;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final pending = session.pending;
    if (pending is! PermissionPending) return const SizedBox.shrink();
    final requestId = session.answerableRequestId;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Label(L.cardPermission),
        const SizedBox(height: S.s1),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: S.s2, vertical: S.s1 + 2),
          decoration: BoxDecoration(color: p.hotBg, borderRadius: BorderRadius.circular(R.sm)),
          // 길면 [전체 보기]로 펼쳐 전체 명령을 읽고 고를 수 있다(읽지 않고 허용하지 않게).
          child: ExpandableCode(
            key: const ValueKey('perm-summary'),
            text: pending.summary.isEmpty ? pending.toolName : pending.summary,
            collapsedLines: 3,
            style: F.code(color: p.fg),
          ),
        ),
        const SizedBox(height: S.s2),
        if (requestId != null)
          // 요청이 바뀌면 사유 입력 상태를 새로 시작한다.
          PermissionActions(key: ValueKey(requestId), busy: busy, onAnswer: onAnswer, onDefer: onDefer)
        else
          const AnswerHint(),
      ],
    );
  }
}

/// 앱에서 답할 수 없는 대기: 터미널에서 답한다.
class AnswerHint extends StatelessWidget {
  const AnswerHint({super.key});

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Row(
      children: [
        Icon(Icons.terminal, size: 13, color: p.hot),
        const SizedBox(width: S.s1 + 2),
        Flexible(
          child: Text(L.answerInTerminal, style: F.text(size: 12, color: p.hot)),
        ),
      ],
    );
  }
}

/// 권한 요약 같은 명령 글자 (DESIGN.md 2026-12-01).
/// [collapsedLines]줄에 다 들어가면 그대로. 넘치면 말줄임과 함께 [전체 보기]를 보이고, 누르면 전체 글자를
/// 고를 수 있는 글자(`SelectableText`)로 높이 [expandedMaxHeight] 안에서 스크롤해 보인다. [접기]로 돌아간다.
/// 요청이 바뀌면(부르는 쪽 key) 접힌 상태로 다시 시작한다. 권한 응답과는 상관이 없다.
class ExpandableCode extends StatefulWidget {
  const ExpandableCode({
    super.key,
    required this.text,
    required this.style,
    this.collapsedLines = 1,
  });
  final String text;
  final TextStyle style;
  final int collapsedLines;

  /// 펼쳤을 때 최대 높이. 넘치면 안에서 스크롤한다.
  static const expandedMaxHeight = 240.0;

  @override
  State<ExpandableCode> createState() => _ExpandableCodeState();
}

class _ExpandableCodeState extends State<ExpandableCode> {
  bool _open = false;
  final _scroll = ScrollController();

  @override
  void didUpdateWidget(ExpandableCode old) {
    super.didUpdateWidget(old);
    if (old.text != widget.text) _open = false;
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  bool _overflows(double width) {
    final tp = TextPainter(
      text: TextSpan(text: widget.text, style: widget.style),
      textDirection: TextDirection.ltr,
      maxLines: widget.collapsedLines,
      textScaler: MediaQuery.textScalerOf(context),
    )..layout(maxWidth: width);
    final over = tp.didExceedMaxLines;
    tp.dispose();
    return over;
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return LayoutBuilder(
      builder: (context, box) {
        final over = _open || _overflows(box.maxWidth);
        final Widget body = _open
            ? ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: ExpandableCode.expandedMaxHeight),
                child: Scrollbar(
                  controller: _scroll,
                  thumbVisibility: true,
                  child: SingleChildScrollView(
                    controller: _scroll,
                    child: SelectableText(widget.text, key: const ValueKey('code-full'), style: widget.style),
                  ),
                ),
              )
            : Text(
                widget.text,
                maxLines: widget.collapsedLines,
                softWrap: widget.collapsedLines > 1,
                overflow: TextOverflow.ellipsis,
                style: widget.style,
              );
        if (!over) return body;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            body,
            const SizedBox(height: 4),
            Align(
              alignment: Alignment.centerLeft,
              child: PwFocusable(
                onActivate: _toggle,
                builder: (context, focused) => MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    key: const ValueKey('code-toggle'),
                    behavior: HitTestBehavior.opaque,
                    onTap: _toggle,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
                      foregroundDecoration: focused ? focusRing(context, R.xs) : null,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(_open ? Icons.unfold_less : Icons.unfold_more, size: 13, color: p.accent),
                          const SizedBox(width: 3),
                          Text(_open ? L.codeCollapse : L.codeExpand, style: F.text(size: 11.5, weight: 510, color: p.accent)),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  void _toggle() => setState(() => _open = !_open);
}
