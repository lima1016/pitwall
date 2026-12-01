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
  const ContextChip({super.key, required this.session, this.controller, this.barWidth = 26});
  final Session session;

  /// 있으면 사용률만 바뀐 갱신에도 다시 그린다.
  final BoardController? controller;

  /// 막대 길이. 아래 정보 줄은 길게.
  final double barWidth;

  @override
  Widget build(BuildContext context) => LiveSession(
    session: session,
    controller: controller,
    builder: (context, s) => _Meter(sessionKey: s.key, percent: s.contextPercent, barWidth: barWidth),
  );
}

/// 막대 게이지 + 숫자. 마우스를 올리지 않아도 얼마나 찼는지 보인다 (2026-12-02 사용자 요청).
class _Meter extends StatelessWidget {
  const _Meter({required this.sessionKey, required this.percent, required this.barWidth});
  final String sessionKey;
  final int? percent;
  final double barWidth;

  @override
  Widget build(BuildContext context) {
    final n = percent;
    if (n == null) return const SizedBox.shrink();
    final p = context.pal;
    final (fill, text) = switch (contextLevel(n)) {
      ContextLevel.full => (p.bad, p.bad),
      ContextLevel.high => (p.hot, p.hot),
      _ => (p.accent, p.fg2),
    };
    return Tooltip(
      message: L.contextTip(n),
      waitDuration: const Duration(milliseconds: 300),
      child: Row(
        key: ValueKey('context-$sessionKey'),
        mainAxisSize: MainAxisSize.min,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: SizedBox(
              width: barWidth,
              height: 5,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ColoredBox(color: p.fill),
                  FractionallySizedBox(
                    key: ValueKey('context-bar-$sessionKey'),
                    alignment: Alignment.centerLeft,
                    widthFactor: (n / 100).clamp(0.0, 1.0),
                    child: ColoredBox(color: fill),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 4),
          Text('$n%', style: tabular(F.text(size: 11, weight: 590, color: text))),
        ],
      ),
    );
  }
}
