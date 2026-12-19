// 리더 질문 카드 (DESIGN.md 4.9): `작업 n · 질문`, 선택지 버튼과 한 줄 답 칸. 답했으면 `나: {답}`만.

import 'package:material_ui/material_ui.dart';

import '../api/team_types.dart';
import '../i18n/strings.dart';
import '../theme/tokens.dart';
import 'common.dart' show ButtonKind, PwButton;
import 'team_plan_card.dart' show TeamCardFrame;

class TeamAskCard extends StatefulWidget {
  const TeamAskCard({super.key, required this.message, required this.onAnswer, this.busy = false});
  final TeamMessage message;
  final bool busy;

  /// 답 보내기. 오류는 부른 쪽이 한 줄로 보인다. 답이 적히면 버튼과 답 칸이 사라진다.
  final Future<void> Function(String text) onAnswer;

  @override
  State<TeamAskCard> createState() => _TeamAskCardState();
}

class _TeamAskCardState extends State<TeamAskCard> {
  final _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _submit(String value) async {
    final text = value.trim();
    if (text.isEmpty || widget.busy) return;
    await widget.onAnswer(text);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final m = widget.message;
    final answer = m.answer;
    final title = m.task == null ? m.text : '${L.teamTaskNo(m.task!)} · ${m.text}';
    return TeamCardFrame(
      key: ValueKey('team-ask-card-${m.id}'),
      border: p.ready,
      tilt: .5,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          SelectableText(title, style: F.text(size: 13, weight: 600, color: p.fg, height: 1.45)),
          const SizedBox(height: S.s2),
          if (answer != null)
            Text(
              '${L.teamMe}: $answer',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: F.text(size: 12, color: p.faint),
            )
          else ...[
            if (m.options.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: S.s2),
                child: Wrap(
                  spacing: S.s2,
                  runSpacing: S.s1,
                  children: [
                    for (final (i, o) in m.options.indexed)
                      PwButton(
                        key: ValueKey('team-ask-${m.id}-$i'),
                        label: o,
                        kind: ButtonKind.secondary,
                        onPressed: widget.busy ? null : () => _submit(o),
                      ),
                  ],
                ),
              ),
            TextField(
              key: ValueKey('team-ask-${m.id}-text'),
              controller: _text,
              enabled: !widget.busy,
              maxLines: 1,
              maxLength: 500,
              textInputAction: TextInputAction.done,
              onSubmitted: _submit,
              style: F.text(size: 12.5, color: p.fg),
              decoration: InputDecoration(hintText: L.teamAskOther, isDense: true, counterText: ''),
            ),
          ],
        ],
      ),
    );
  }
}
