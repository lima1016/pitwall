import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/ui/setup.dart';
import 'package:pitwall_app/i18n/strings.dart';

void main() {
  testWidgets('설치 선택과 취소는 서로 다른 종료 코드를 사용한다', (tester) async {
    int? result;
    await tester.pumpWidget(
      MaterialApp(
        home: SetupPage(path: 'C:/테스트/pitwall', version: 'v1.2.3', onExit: (code) => result = code),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(L.setupInstall));
    expect(result, 23);
    await tester.tap(find.text(L.setupDesktop));
    await tester.pumpAndSettle();
    await tester.tap(find.text(L.setupInstall));
    expect(result, 22);
    await tester.tap(find.text(L.permCancel));
    expect(result, 0);
  });
}
