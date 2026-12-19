// 여러 화면이 같이 쓰는 대화상자 조각: 창 껍데기, 입력칸, 필드 라벨, 확인 창, 포커스 가능한 작은 버튼.
// 색은 모두 context.pal에서 읽어 다크/라이트 두 테마를 따른다. 그림자는 쓰지 않는다.

import 'package:material_ui/material_ui.dart';

import '../i18n/strings.dart';
import '../theme/tokens.dart';
import 'common.dart';

/// 대화상자 껍데기: 표면색 + 옅은 테두리, 제목 줄(+ [닫기]), 스크롤되는 본문, 아래 버튼 줄.
class PwDialog extends StatelessWidget {
  const PwDialog({
    super.key,
    required this.title,
    required this.child,
    this.actions = const [],
    this.width = 520,
    this.onClose,
    this.closeTooltip,
  });

  final String title;
  final Widget child;
  final List<Widget> actions;
  final double width;

  /// 있으면 제목 줄 오른쪽에 [닫기] 아이콘.
  final VoidCallback? onClose;
  /// 없으면 지금 언어의 "닫기".
  final String? closeTooltip;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Dialog(
      backgroundColor: p.surface,
      surfaceTintColor: const Color(0x00000000),
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: S.s4, vertical: S.s4),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(R.lg), side: BorderSide(color: p.line)),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: width),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(S.s4, S.s3 + 2, S.s3, S.s3),
              child: Row(
                children: [
                  Expanded(child: Text(title, style: F.title(size: 15, weight: 590, color: p.fg))),
                  if (onClose != null) PwIconButton(icon: Icons.close, tooltip: closeTooltip ?? L.addClose, onPressed: onClose),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(S.s4, 0, S.s4, S.s3),
                child: child,
              ),
            ),
            if (actions.isNotEmpty)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: S.s4, vertical: S.s3 - 4),
                decoration: BoxDecoration(border: Border(top: BorderSide(color: p.lineSoft))),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    for (var i = 0; i < actions.length; i++) ...[if (i > 0) const SizedBox(width: S.s2), actions[i]],
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 입력칸. 테두리는 line, 포커스면 accent.
class PwTextField extends StatelessWidget {
  const PwTextField({
    super.key,
    required this.controller,
    this.hint,
    this.autofocus = false,
    this.mono = false,
    this.minLines = 1,
    this.maxLines = 1,
    this.onChanged,
    this.onSubmitted,
    this.prefixIcon,
    this.obscure = false,
  });

  final TextEditingController controller;
  final String? hint;
  final bool autofocus;
  final bool mono;
  final int minLines;
  final int maxLines;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final IconData? prefixIcon;

  /// 토큰 같은 비밀 입력. 가리고, 한 줄만.
  final bool obscure;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final style = mono ? F.code(size: 13, color: p.fg) : F.text(size: 13, color: p.fg);
    OutlineInputBorder border(Color c) =>
        OutlineInputBorder(borderRadius: BorderRadius.circular(R.sm), borderSide: BorderSide(color: c));
    return TextField(
      controller: controller,
      autofocus: autofocus,
      obscureText: obscure,
      minLines: obscure ? 1 : minLines,
      maxLines: obscure ? 1 : maxLines,
      onChanged: onChanged,
      onSubmitted: onSubmitted,
      style: style,
      cursorColor: p.accent,
      autocorrect: false,
      enableSuggestions: false,
      decoration: InputDecoration(
        isDense: true,
        hintText: hint,
        hintStyle: (mono ? F.code(size: 13) : F.text(size: 13)).copyWith(color: p.faint),
        filled: true,
        fillColor: p.bg,
        prefixIcon: prefixIcon == null ? null : Icon(prefixIcon, size: 16, color: p.muted),
        prefixIconConstraints: const BoxConstraints(minWidth: 34, minHeight: 0),
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        enabledBorder: border(p.line),
        disabledBorder: border(p.lineSoft),
        focusedBorder: border(p.accent),
      ),
    );
  }
}

/// 필드 위 작은 라벨.
class FieldLabel extends StatelessWidget {
  const FieldLabel(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: S.s1 + 2),
    child: Text(text, style: F.text(size: 12, weight: 510, color: context.pal.fg2)),
  );
}

/// 창 안 오류 한 줄 (아이콘 + 빨간 글자).
class InlineError extends StatelessWidget {
  const InlineError(this.message, {super.key, this.maxLines});
  final String message;

  /// 있으면 그 줄 수에서 말줄임.
  final int? maxLines;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Semantics(
      liveRegion: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(padding: const EdgeInsets.only(top: 1), child: Icon(Icons.error_outline, size: 14, color: p.bad)),
          const SizedBox(width: S.s1 + 2),
          Expanded(
            child: Text(
              message,
              maxLines: maxLines,
              overflow: maxLines == null ? null : TextOverflow.ellipsis,
              style: F.text(size: 12, color: p.bad, height: 1.4),
            ),
          ),
        ],
      ),
    );
  }
}

/// 키보드로도 누를 수 있는(Tab, Enter/Space) 작은 표면. 포커스면 ring 테두리.
class PwPressable extends StatefulWidget {
  const PwPressable({
    super.key,
    required this.child,
    required this.onPressed,
    this.color = const Color(0x00000000),
    this.hoverColor,
    this.borderColor,
    this.radius,
    this.padding = EdgeInsets.zero,
    this.semanticLabel,
    this.selected = false,
  });

  final Widget child;
  final VoidCallback? onPressed;
  final Color color;
  final Color? hoverColor;
  final Color? borderColor;
  /// 모서리. 없으면 [R.sm].
  final double? radius;
  final EdgeInsets padding;
  final String? semanticLabel;
  final bool selected;

  @override
  State<PwPressable> createState() => _PwPressableState();
}

class _PwPressableState extends State<PwPressable> {
  bool _hover = false;
  bool _focus = false;

  /// 이번 빌드에서 바탕색이 위젯 값으로 바뀌었다(선택 표시 등). 그러면 페이드하지 않는다.
  bool _instant = false;

  @override
  void didUpdateWidget(PwPressable old) {
    super.didUpdateWidget(old);
    _instant = old.color != widget.color;
  }

  @override
  void setState(VoidCallback fn) {
    _instant = false;
    super.setState(fn);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final enabled = widget.onPressed != null;
    final hover = widget.hoverColor ?? p.fillHover;
    final bg = _hover && enabled ? Color.alphaBlend(hover, widget.color) : widget.color;
    final border = widget.borderColor;
    return Semantics(
      button: true,
      enabled: enabled,
      selected: widget.selected,
      label: widget.semanticLabel,
      child: FocusableActionDetector(
        enabled: enabled,
        mouseCursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
        onShowHoverHighlight: (v) => setState(() => _hover = v),
        onShowFocusHighlight: (v) => setState(() => _focus = v),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) => widget.onPressed?.call()),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          // 비활성이어도 탭을 삼켜 아래(프로젝트 줄 거르기 등)로 새지 않게 한다.
          onTap: widget.onPressed ?? () {},
          child: AnimatedContainer(
            // 바탕색(선택 표시)이 바뀐 빌드는 바로, 호버만 페이드 (2026-12-02: 탭을 오가면 줄이 깜빡였다).
            duration: _instant ? Duration.zero : const Duration(milliseconds: 120),
            padding: widget.padding,
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(widget.radius ?? R.sm),
              border: border == null ? null : Border.all(color: border),
            ),
            // 키보드 포커스 표시는 레이아웃을 흔들지 않게 위에 덧그린다.
            foregroundDecoration: _focus
                ? BoxDecoration(
                    borderRadius: BorderRadius.circular(widget.radius ?? R.sm),
                    border: Border.all(color: p.ring, width: 2),
                  )
                : null,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// 확인 창. [확인 라벨]을 눌러야 true. Esc·[취소]·바깥은 false.
Future<bool> showConfirm(
  BuildContext context, {
  required String title,
  required String body,
  required String confirmLabel,
  bool danger = false,
}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => PwDialog(
      title: title,
      width: 420,
      actions: [
        PwButton(label: L.permCancel, kind: ButtonKind.secondary, onPressed: () => Navigator.of(ctx).pop(false)),
        PwButton(
          key: const ValueKey('confirm-ok'),
          label: confirmLabel,
          kind: danger ? ButtonKind.danger : ButtonKind.primary,
          onPressed: () => Navigator.of(ctx).pop(true),
        ),
      ],
      child: Text(body, style: F.text(size: 13, color: ctx.pal.fg2, height: 1.5)),
    ),
  );
  return ok == true;
}

/// 확인 창 + 체크 하나(꺼진 채로 열림). [확인 라벨]을 누르면 체크 값, Esc·[취소]·바깥은 null.
/// 체크하면 칸과 [hint]가 위험 색으로 바뀐다(체크가 무언가를 잃는 선택일 때 쓴다).
Future<bool?> showConfirmWithCheck(
  BuildContext context, {
  required String title,
  required String body,
  required String checkLabel,
  required String hint,
  required String confirmLabel,
}) => showDialog<bool>(
  context: context,
  builder: (ctx) => _CheckConfirm(title: title, body: body, checkLabel: checkLabel, hint: hint, confirmLabel: confirmLabel),
);

class _CheckConfirm extends StatefulWidget {
  const _CheckConfirm({
    required this.title,
    required this.body,
    required this.checkLabel,
    required this.hint,
    required this.confirmLabel,
  });
  final String title, body, checkLabel, hint, confirmLabel;

  @override
  State<_CheckConfirm> createState() => _CheckConfirmState();
}

class _CheckConfirmState extends State<_CheckConfirm> {
  bool _on = false;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    void toggle() => setState(() => _on = !_on);
    return PwDialog(
      title: widget.title,
      width: 420,
      actions: [
        PwButton(label: L.permCancel, kind: ButtonKind.secondary, onPressed: () => Navigator.of(context).pop()),
        PwButton(
          key: const ValueKey('confirm-ok'),
          label: widget.confirmLabel,
          kind: ButtonKind.danger,
          onPressed: () => Navigator.of(context).pop(_on),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(widget.body, style: F.text(size: 13, color: p.fg2, height: 1.5)),
          const SizedBox(height: S.s2 + 4),
          GestureDetector(
            onTap: toggle,
            behavior: HitTestBehavior.opaque,
            child: Container(
              padding: const EdgeInsets.fromLTRB(4, 4, 12, 8),
              decoration: BoxDecoration(
                color: _on ? p.badBg : p.surface2,
                borderRadius: BorderRadius.circular(R.md),
                border: Border.all(color: _on ? p.bad.withValues(alpha: 0.35) : p.line),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Checkbox(key: const ValueKey('confirm-check'), value: _on, onChanged: (_) => toggle()),
                  const SizedBox(width: S.s1),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 7),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(widget.checkLabel, style: F.text(size: 13, weight: 510, color: p.fg)),
                          const SizedBox(height: 1),
                          Text(widget.hint, style: F.text(size: 12, color: _on ? p.bad : p.faint)),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
