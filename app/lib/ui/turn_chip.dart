// 이번 차례 기록 칩 (DESIGN.md 4.10). 테두리 없는 흐린 글자: 시험관 + 테스트 결과 한 단어, 문서 + 고친 파일 수.
// 문제(실패·파일만 고치고 테스트 안 돌림)일 때만 색을 입힌다. 사이드바 세션 줄 이름 아래에 쓴다.

import 'package:material_ui/material_ui.dart';

import '../api/turn_types.dart';
import '../i18n/strings.dart';
import '../theme/tokens.dart';

String turnTestLabel(TurnTest t) => switch (t) {
  TurnTest.pass => L.turnTestPass,
  TurnTest.fail => L.turnTestFail,
  TurnTest.ran => L.turnTestRan,
  TurnTest.none => L.turnTestNone,
};

class TurnChip extends StatelessWidget {
  const TurnChip({super.key, required this.summary});
  final TurnSummary summary;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final testColor = switch (summary.test) {
      TurnTest.fail => p.bad,
      TurnTest.none => p.hot,
      _ => p.faint,
    };
    final style = F.text(size: 11, color: p.faint);
    return Tooltip(
      message: L.turnChipTip(turnTestLabel(summary.test), summary.files),
      waitDuration: const Duration(milliseconds: 500),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.science_outlined, size: 12, color: testColor),
          const SizedBox(width: 3),
          Text(turnTestLabel(summary.test), style: style.copyWith(color: testColor)),
          if (summary.files > 0) ...[
            const SizedBox(width: 10),
            Icon(Icons.description_outlined, size: 12, color: p.faint),
            const SizedBox(width: 3),
            Text('${summary.files}', style: style),
          ],
        ],
      ),
    );
  }
}
