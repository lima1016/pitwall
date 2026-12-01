// 세션 컨텍스트 사용률 칩 (DESIGN.md 4.5 "세션 컨텍스트"). 카드·크게 보기 탭·사이드바 세션 줄이 같이 쓴다.
// 사용률만 바뀐 갱신은 "활동만 바뀜"(M6.7)이라 셸을 다시 빌드하지 않는다. 그래서 칩은 LiveSession으로 스스로 다시 그린다.

import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../theme/tokens.dart';
import 'charts.dart';
import 'live_session.dart';

enum ContextLevel { none, normal, high, full }

/// 70% 이상 높음(주황), 90% 이상 가득(빨강). 모르면 none.
ContextLevel contextLevel(int? percent) => switch (percent) {
  null => ContextLevel.none,
  >= 90 => ContextLevel.full,
  >= 70 => ContextLevel.high,
  _ => ContextLevel.normal,
};

class ContextChip extends StatelessWidget {
  const ContextChip({super.key, required this.session, this.controller});
  final Session session;

  /// 있으면 사용률만 바뀐 갱신에도 다시 그린다.
  final BoardController? controller;

  @override
  Widget build(BuildContext context) => LiveSession(
    session: session,
    controller: controller,
    builder: (context, s) => _Chip(sessionKey: s.key, percent: s.contextPercent),
  );
}

class _Chip extends StatelessWidget {
  const _Chip({required this.sessionKey, required this.percent});
  final String sessionKey;
  final int? percent;

  @override
  Widget build(BuildContext context) {
    final n = percent;
    if (n == null) return const SizedBox.shrink();
    final p = context.pal;
    final (fg, bg, line) = switch (contextLevel(n)) {
      ContextLevel.full => (p.bad, p.badBg, p.bad.withValues(alpha: 0.4)),
      ContextLevel.high => (p.hot, p.hotBg, p.hotLine),
      _ => (p.muted, const Color(0x00000000), p.line),
    };
    return Tooltip(
      message: L.contextTip(n),
      waitDuration: const Duration(milliseconds: 300),
      child: Container(
        key: ValueKey('context-$sessionKey'),
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 0.5),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(R.pill),
          border: Border.all(color: line),
        ),
        child: Text('$n%', style: tabular(F.text(size: 10.5, weight: 590, color: fg))),
      ),
    );
  }
}
