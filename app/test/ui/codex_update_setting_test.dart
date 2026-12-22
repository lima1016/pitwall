import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/agent.dart';
import 'package:pitwall_app/main.dart' show themeFor;
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/common.dart';
import 'package:pitwall_app/ui/settings_dialog.dart';

void main() {
  testWidgets('자동 업데이트를 켜면 대기 중인 버전과 적용 결과를 보여 주고 저장 실패 때 값을 유지한다', (tester) async {
    var info = const CodexUpdate(false, 'off');
    await tester.pumpWidget(
      MaterialApp(
        theme: themeFor(Palette.dark),
        home: Scaffold(
          body: SizedBox(
            width: 270,
            child: CodexUpdateSetting(
              load: () async => info,
              save: (on) async {
                if (!on) throw StateError('down');
                return info = const CodexUpdate(true, 'waiting', current: '1.1.1', latest: '1.1.2');
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final toggle = find.byKey(const ValueKey('codex-update-switch'));
    expect(tester.widget<SettingsSwitch>(toggle).on, isFalse);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.textContaining('1.1.2'), findsOneWidget);
    info = const CodexUpdate(true, 'updated', current: '1.1.2');
    await tester.pump(const Duration(seconds: 16));
    await tester.pumpAndSettle();
    expect(find.textContaining('1.1.1'), findsNothing);
    expect(find.textContaining('1.1.2'), findsOneWidget);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(tester.widget<SettingsSwitch>(toggle).on, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
