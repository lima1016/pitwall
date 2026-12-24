// 이번 차례 기록 칩 (DESIGN.md 4.10). 테두리 없는 흐린 글자: 시험관 + 테스트 결과 한 단어, 문서 + 고친 파일 수.
// 테스트 실패일 때만 색을 입힌다. 사이드바 세션 줄 이름 아래에 쓴다.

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
    final test = summary.test;
    final testColor = test == TurnTest.fail ? p.bad : p.faint;
    final style = F.text(size: 11, color: p.faint);
    return Tooltip(
      message: L.turnChipTip(test == null ? null : turnTestLabel(test), summary.files),
      waitDuration: const Duration(milliseconds: 500),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (test != null) ...[
            Icon(Icons.science_outlined, size: 12, color: testColor),
            const SizedBox(width: 3),
            Text(turnTestLabel(test), style: style.copyWith(color: testColor)),
          ],
          if (summary.files > 0) ...[
            if (test != null) const SizedBox(width: 10),
            Icon(Icons.description_outlined, size: 12, color: p.faint),
            const SizedBox(width: 3),
            Text('${summary.files}', style: style),
          ],
        ],
      ),
    );
  }
}
