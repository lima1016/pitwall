// 크게 보기 아래 세션 정보 줄.
// 컨텍스트 사용률·작업 위치·브랜치를 한 줄로(시작 시각·하는 일은 2026-12-02에 뺌). 분할 중이면 활성 칸 세션.
// 값은 한 줄 말줄임, 전체는 툴팁. 오른쪽 끝은 PR·CI 칩(M6.5-3).

import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../theme/tokens.dart';
import 'context_chip.dart';
import 'live_session.dart';
import 'pr_chip.dart';

class FocusFooter extends StatelessWidget {
  const FocusFooter({super.key, required this.session, this.controller});
  final Session session;

  /// 있으면 사용률만 바뀐 갱신에도 다시 그린다 (M6.7: 그런 갱신은 크게 보기를 다시 빌드하지 않는다).
  final BoardController? controller;

  static const height = 28.0;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      key: const ValueKey('focus-footer'),
      height: height,
      padding: const EdgeInsets.symmetric(horizontal: S.s3),
      decoration: BoxDecoration(
        color: p.panel,
        border: Border(top: BorderSide(color: p.line)),
      ),
      child: LiveSession(
        session: session,
        controller: controller,
        builder: (context, s) {
          final api = controller?.api;
          return Row(
            children: [
              // 컨텍스트 사용률: 맨 앞, 긴 막대 (2026-12-02 시작 시각 대신).
              if (s.contextPercent != null) ...[
                Text(L.detailContext, maxLines: 1, style: F.text(size: 11, color: p.faint)),
                const SizedBox(width: S.s2),
                ContextChip(session: s, controller: controller, barWidth: 64),
                const SizedBox(width: S.s4),
              ],
              Flexible(flex: 3, child: _Item('workspace', L.detailWorkspace, s.workspace, mono: true)),
              const SizedBox(width: S.s4),
              Flexible(
                flex: 2,
                child: _Item('branch', L.detailBranch, s.branch ?? L.cardNoBranch, mono: s.branch != null),
              ),
              if ((api != null && s.branch != null) || s.isOwned) ...[const Spacer(), const SizedBox(width: S.s4)],
              if (api != null && s.branch != null) PrChipView(sessionId: s.id, load: api.sessionPr),
              // 터미널 키 안내: 늘 보이는 줄 대신 아이콘 툴팁 (2026-12-05, 터미널을 꽉 채우려고).
              if (s.isOwned) ...[
                const SizedBox(width: S.s2),
                Tooltip(
                  message: L.terminalKeysHint,
                  child: Icon(Icons.keyboard_outlined, key: const ValueKey('footer-keys'), size: 15, color: p.faint),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _Item extends StatelessWidget {
  const _Item(this.id, this.label, this.value, {this.mono = false});
  final String id;
  final String label;
  final String value;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        // 아주 좁은 창에서는 이름표도 줄어든다(넘치지 않게). 값이 먼저 자리를 갖는다.
        Flexible(
          child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 11, color: p.faint)),
        ),
        const SizedBox(width: S.s2),
        Flexible(
          flex: 3,
          child: Tooltip(
            message: value,
            waitDuration: const Duration(milliseconds: 600),
            child: Text(
              value,
              key: ValueKey('footer-$id'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: mono ? F.code(size: 11, color: p.fg2) : F.text(size: 11.5, color: p.fg2),
            ),
          ),
        ),
      ],
    );
  }
}
