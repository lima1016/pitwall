// 권한 버튼: 사용자가 누를 때만, 정확히 한 번 보낸다 (CLAUDE.md: 자동 allow 금지).

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/permission_actions.dart';

class Call {
  Call(this.decision, this.message);
  final Decision decision;
  final String? message;
}

Future<List<Call>> pump(WidgetTester tester, {bool busy = false}) async {
  final calls = <Call>[];
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(extensions: const [Palette.dark]),
      home: Scaffold(
        body: PermissionActions(busy: busy, onAnswer: (d, m) => calls.add(Call(d, m))),
      ),
    ),
  );
  return calls;
}

void main() {
  testWidgets('그리기만 해서는 아무것도 보내지 않는다', (tester) async {
    final calls = await pump(tester);
    await tester.pump(const Duration(seconds: 2));
    expect(calls, isEmpty);
    expect(find.text(ko.permAllow), findsOneWidget);
    expect(find.text(ko.permDeny), findsOneWidget);
  });

  testWidgets('[허용]을 누르면 allow 정확히 1건, 사유 없음', (tester) async {
    final calls = await pump(tester);
    await tester.tap(find.text(ko.permAllow));
    await tester.pump();
    expect(calls.length, 1);
    expect(calls.single.decision, Decision.allow);
    expect(calls.single.message, isNull);
  });

  testWidgets('[거부]는 사유 입력을 먼저 열고, [거부하기]에서 deny 1건 + 사유', (tester) async {
    final calls = await pump(tester);
    await tester.tap(find.text(ko.permDeny));
    await tester.pump();
    expect(calls, isEmpty, reason: '[거부]만 눌러서는 보내지 않는다');
    await tester.enterText(find.byType(TextField), '  npm ci를 쓰세요  ');
    await tester.tap(find.text(ko.permDenySubmit));
    await tester.pump();
    expect(calls.length, 1);
    expect(calls.single.decision, Decision.deny);
    expect(calls.single.message, 'npm ci를 쓰세요');
  });

  testWidgets('사유가 비면 message 없이 deny', (tester) async {
    final calls = await pump(tester);
    await tester.tap(find.text(ko.permDeny));
    await tester.pump();
    await tester.tap(find.text(ko.permDenySubmit));
    await tester.pump();
    expect(calls.single.decision, Decision.deny);
    expect(calls.single.message, isNull);
  });

  testWidgets('[취소]하면 처음 버튼으로 돌아가고 아무것도 보내지 않는다', (tester) async {
    final calls = await pump(tester);
    await tester.tap(find.text(ko.permDeny));
    await tester.pump();
    await tester.tap(find.text(ko.permCancel));
    await tester.pump();
    expect(calls, isEmpty);
    expect(find.text(ko.permAllow), findsOneWidget);
  });

  testWidgets('보내는 중에는 눌러도 보내지 않는다', (tester) async {
    final calls = await pump(tester, busy: true);
    expect(find.text(ko.permSending), findsOneWidget);
    await tester.tap(find.text(ko.permAllow), warnIfMissed: false);
    await tester.tap(find.text(ko.permDeny), warnIfMissed: false);
    await tester.pump();
    expect(calls, isEmpty);
  });

  group('권한 요약 전체 보기 (2026-12-01)', () {
    final long = 'Bash: ${List.generate(40, (i) => 'step$i').join(' && ')} && rm -rf ./build';

    Future<void> pumpBlock(WidgetTester tester, String summary) => tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(extensions: const [Palette.dark]),
        home: Scaffold(
          body: SizedBox(
            width: 360,
            child: PermissionBlock(
              session: Session(
                id: 's1',
                projectId: null,
                workspace: 'C:/work/app',
                branch: null,
                origin: const ObservedOrigin(),
                status: Status.needsPermission,
                currentActivity: null,
                lastPrompt: null,
                pending: PermissionPending(requestId: 'r1', toolName: 'Bash', summary: summary),
                stale: false,
                startedAt: null,
                updatedAt: null,
              ),
              busy: false,
              onAnswer: (_, _) {},
            ),
          ),
        ),
      ),
    );

    testWidgets('짧으면 [전체 보기]가 없다', (tester) async {
      await pumpBlock(tester, 'Bash: ls');
      expect(find.text(ko.codeExpand), findsNothing);
    });

    testWidgets('길면 [전체 보기] → 전체 명령을 고를 수 있는 글자로, [접기]로 돌아간다', (tester) async {
      await pumpBlock(tester, long);
      expect(find.byType(SelectableText), findsNothing);
      await tester.tap(find.text(ko.codeExpand));
      await tester.pump();
      final full = tester.widget<SelectableText>(find.byKey(const ValueKey('code-full')));
      expect(full.data, long);
      expect(find.text(ko.codeCollapse), findsOneWidget);
      // 높이는 한도 안 (스크롤).
      expect(tester.getSize(find.byKey(const ValueKey('perm-summary'))).height, lessThan(300));
      await tester.tap(find.text(ko.codeCollapse));
      await tester.pump();
      expect(find.byType(SelectableText), findsNothing);
    });
  });
}
