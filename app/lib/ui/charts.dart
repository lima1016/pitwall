// 대시보드 차트 공용 조각 (DESIGN.md 8.1 "M5.4 대시보드", 13장).
// 막대는 패키지 없이 CustomPainter로 그린다: 토큰 쌓은 막대 목록은 dashboard_token_chart.dart.

import 'package:material_ui/material_ui.dart';

/// 고정폭 숫자: 값이 바뀌어도 자리가 흔들리지 않는다.
TextStyle tabular(TextStyle s) => s.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
