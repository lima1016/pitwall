// 오류 알림: 화면을 밀어내지 않고 위에 떠 있다가 몇 초 뒤 스스로 닫힌다.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/main.dart' show themeFor;
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/common.dart';

void main() {
  Widget host({String? message, required VoidCallback onClose}) => MaterialApp(
    theme: themeFor(Palette.dark),
    home: Scaffold(
      body: ErrorBannerHost(
        message: message,
        onClose: onClose,
        child: const SizedBox.expand(key: ValueKey('body')),
      ),
    ),
  );

  testWidgets('알림이 떠도 아래 화면 크기와 위치가 그대로다', (tester) async {
    await tester.pumpWidget(host(onClose: () {}));
    final before = tester.getRect(find.byKey(const ValueKey('body')));
    await tester.pumpWidget(host(message: 'oops', onClose: () {}));
    expect(find.text('oops'), findsOneWidget);
    expect(tester.getRect(find.byKey(const ValueKey('body'))), before);
    final banner = tester.getSize(find.byType(ErrorBanner));
    expect(banner.width, lessThan(before.width), reason: '한 줄 너비만 차지한다');
  });

  testWidgets('몇 초 뒤 스스로 닫는다', (tester) async {
    var closed = 0;
    await tester.pumpWidget(host(message: 'oops', onClose: () => closed++));
    await tester.pump(const Duration(seconds: 3));
    expect(closed, 0);
    await tester.pump(ErrorBanner.autoClose);
    expect(closed, 1);
  });

  testWidgets('새 오류가 오면 시간을 다시 잰다', (tester) async {
    var closed = 0;
    await tester.pumpWidget(host(message: 'a', onClose: () => closed++));
    await tester.pump(ErrorBanner.autoClose - const Duration(seconds: 1));
    await tester.pumpWidget(host(message: 'b', onClose: () => closed++));
    await tester.pump(const Duration(seconds: 2));
    expect(closed, 0);
    await tester.pump(ErrorBanner.autoClose);
    expect(closed, 1);
  });
}
