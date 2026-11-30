// 권한 요청의 [허용] [거부] (DESIGN.md 4.4, 8장, 웹 PermissionActions).
// 보내는 것은 오직 사용자가 버튼을 눌렀을 때다. [거부]는 사유 입력칸(선택)을 먼저 연다.

import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../i18n/ko.dart';
import '../theme/tokens.dart';
import 'common.dart';

typedef AnswerCallback = void Function(Decision decision, String? message);

class PermissionActions extends StatefulWidget {
  const PermissionActions({super.key, required this.busy, required this.onAnswer});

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
    final sending = busy
        ? Text(Ko.permSending, style: F.text(size: 12, color: p.muted))
        : const SizedBox.shrink();

    if (_denying) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Label(Ko.permDenyReason),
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
              hintText: Ko.permDenyPlaceholder,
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
              PwButton(label: Ko.permDenySubmit, kind: ButtonKind.danger, onPressed: busy ? null : _sendDeny),
              PwButton(
                label: Ko.permCancel,
                kind: ButtonKind.secondary,
                onPressed: busy ? null : () => setState(() => _denying = false),
              ),
              sending,
            ],
          ),
        ],
      );
    }

    return Wrap(
      spacing: S.s2,
      runSpacing: S.s2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        PwButton(
          label: Ko.permAllow,
          icon: Icons.check,
          onPressed: busy ? null : () => widget.onAnswer(Decision.allow, null),
        ),
        PwButton(
          label: Ko.permDeny,
          icon: Icons.close,
          kind: ButtonKind.danger,
          onPressed: busy ? null : () => setState(() => _denying = true),
        ),
        sending,
      ],
    );
  }
}

/// 권한 요청 요약 + (답할 수 있으면) [허용] [거부], 없으면 어디서 답할지 안내.
/// 카드와 크게 보기가 같이 쓴다 (웹 PermissionBlock).
class PermissionBlock extends StatelessWidget {
  const PermissionBlock({super.key, required this.session, required this.busy, required this.onAnswer});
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
        Label(Ko.cardPermission),
        const SizedBox(height: S.s1),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: S.s2, vertical: S.s1 + 2),
          decoration: BoxDecoration(color: p.hotBg, borderRadius: BorderRadius.circular(R.sm)),
          child: Text(
            pending.summary.isEmpty ? pending.toolName : pending.summary,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: F.code(color: p.fg),
          ),
        ),
        const SizedBox(height: S.s2),
        if (requestId != null)
          // 요청이 바뀌면 사유 입력 상태를 새로 시작한다.
          PermissionActions(key: ValueKey(requestId), busy: busy, onAnswer: onAnswer)
        else
          AnswerHint(owned: session.isOwned),
      ],
    );
  }
}

/// 앱에서 답할 수 없는 대기: owned는 터미널, observed는 IDE에서 답한다.
class AnswerHint extends StatelessWidget {
  const AnswerHint({super.key, required this.owned});
  final bool owned;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Row(
      children: [
        Icon(owned ? Icons.terminal : Icons.open_in_new, size: 13, color: p.hot),
        const SizedBox(width: S.s1 + 2),
        Flexible(
          child: Text(owned ? Ko.answerInTerminal : Ko.answerInIde, style: F.text(size: 12, color: p.hot)),
        ),
      ],
    );
  }
}
