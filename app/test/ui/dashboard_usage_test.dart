import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/usage_limits.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/dashboard_usage.dart';

final _later = DateTime.now().add(const Duration(days: 3));

final _claude = AgentLimits([
  LimitWindow(percent: 72, resetsAt: _later, windowMins: 300),
  LimitWindow(percent: 41, resetsAt: _later, windowMins: 10080),
]);
final _codex = AgentLimits([LimitWindow(percent: 18, resetsAt: _later, windowMins: 300)]);

Future<void> _pump(WidgetTester tester, UsageLimits limits, {Palette palette = Palette.dark, double width = 900}) =>
    tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(extensions: [palette]),
        home: Scaffold(
          body: SizedBox(
            width: width,
            child: UsagePanel(limits: limits),
          ),
        ),
      ),
    );

void main() {
  testWidgets('둘 다 있으면 Claude Code와 Codex 두 칸', (tester) async {
    await _pump(tester, UsageLimits(claude: _claude, codex: _codex));
    expect(find.text('사용 한도'), findsOneWidget);
    expect(find.text('Claude Code'), findsOneWidget);
    expect(find.text('Codex'), findsOneWidget);
    expect(find.text('72%'), findsOneWidget);
    expect(find.text('18%'), findsOneWidget);
    expect(find.text('5시간'), findsNWidgets(2));
    expect(find.text('주간'), findsOneWidget);
    expect(find.text('한도 정보 없음', findRichText: true), findsNothing);
  });

  testWidgets('Codex만 있으면 Codex 칸과 Claude 한 줄', (tester) async {
    await _pump(tester, UsageLimits(codex: _codex));
    expect(find.text('Codex'), findsOneWidget);
    expect(find.text('Claude Code · 한도 정보 없음'), findsOneWidget);
  });

  testWidgets('Claude만 있으면 한 줄 안내 없음', (tester) async {
    await _pump(tester, UsageLimits(claude: _claude));
    expect(find.text('Claude Code'), findsOneWidget);
    expect(find.text('Claude Code · 한도 정보 없음'), findsNothing);
  });

  testWidgets('값이 없으면 아무것도 그리지 않는다', (tester) async {
    await _pump(tester, UsageLimits.empty);
    expect(find.text('사용 한도'), findsNothing);
  });

  testWidgets('지출 한도는 기간·금액, 100%를 넘어도 숫자는 그대로', (tester) async {
    await _pump(
      tester,
      UsageLimits(
        claude: AgentLimits([
          LimitWindow(percent: 120, resetsAt: _later, period: 'monthly', usedUsd: 360, limitUsd: 300),
        ]),
      ),
    );
    expect(find.text('월간'), findsOneWidget);
    expect(find.text('120%'), findsOneWidget);
    expect(find.textContaining(r'$360 / $300'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('좁은 창(420px)에서도 넘치지 않는다', (tester) async {
    await _pump(
      tester,
      UsageLimits(
        claude: AgentLimits([
          ..._claude.windows,
          LimitWindow(percent: 61, resetsAt: _later, period: 'monthly', usedUsd: 182.5, limitUsd: 300),
        ]),
        codex: _codex,
      ),
      width: 420,
    );
    expect(tester.takeException(), isNull);
  });

  group('테마마다 게이지 모양', () {
    for (final (name, palette, style) in [
      ('기본', Palette.dark, 'bar'),
      ('그랑프리', Palette.grandPrixDark, 'sectors'),
      ('낙서장', Palette.sketchbookLight, 'hatch'),
      ('숲', Palette.forestLight, 'paws'),
      ('파노라마', Palette.aurora, 'stars'),
    ]) {
      testWidgets(name, (tester) async {
        await _pump(
          tester,
          UsageLimits(claude: _claude, codex: _codex),
          palette: palette,
        );
        expect(find.byKey(ValueKey('usage-meter-$style')), findsNWidgets(3));
        expect(tester.takeException(), isNull);
      });
    }
  });

  test('수준 색: 70% 주의, 90% 위험, 그랑프리는 여유에 run', () {
    const p = Palette.dark;
    expect(usageColor(p, 10), p.ok);
    expect(usageColor(p, 70), p.hot);
    expect(usageColor(p, 95), p.bad);
    expect(usageColor(Palette.grandPrixDark, 10), Palette.grandPrixDark.run);
  });
}
