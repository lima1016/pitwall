// 서버 시작 화면, 종료 대화상자, 창 X 가로채기 (DESIGN.md 9장 M5.1+).

import 'dart:ui' show AppExitResponse;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/server/supervisor.dart';
import 'package:pitwall_app/ui/server_launch.dart';

/// 상태만 바꿔 끼우는 supervisor. 종료 처리는 ask를 한 번 불러 그 선택을 기록한다.
class FakeSupervisor extends ServerSupervisor {
  LaunchPhase fakePhase = LaunchPhase.ready;
  LaunchFailure? fakeFailure;
  List<String> fakeSearched = const [];
  int liveOwned = 2;
  bool fakeRestarting = false;
  final choices = <ExitChoice>[];

  @override
  bool get restarting => fakeRestarting;

  @override
  LaunchPhase get phase => fakePhase;
  @override
  LaunchFailure? get failure => fakeFailure;
  @override
  List<String> get searched => fakeSearched;

  void set(LaunchPhase p) {
    fakePhase = p;
    notifyListeners();
  }

  @override
  Future<bool> handleExit(Future<ExitChoice> Function(int liveOwned) ask) async {
    final c = await ask(liveOwned);
    choices.add(c);
    return c != ExitChoice.cancel;
  }
}

Widget host(Widget child) => MaterialApp(home: Scaffold(body: child));

/// 버튼 하나로 대화상자를 띄우고 결과를 [out]에 담는다.
Future<void> pumpDialogHost(WidgetTester tester, List<ExitChoice> out, {int count = 3}) async {
  await tester.pumpWidget(
    host(
      Builder(
        builder: (context) => TextButton(
          onPressed: () async => out.add(await showExitDialog(context, count)),
          child: const Text('open'),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  group('종료 대화상자', () {
    testWidgets('세션 수와 세 버튼을 보여 준다', (tester) async {
      await pumpDialogHost(tester, [], count: 3);
      expect(find.text(ko.exitTitle(3)), findsOneWidget);
      expect(find.text('세션 3개가 실행 중입니다'), findsOneWidget);
      expect(find.text(ko.exitKeep), findsOneWidget);
      expect(find.text(ko.exitStopAll), findsOneWidget);
      expect(find.text(ko.exitCancel), findsOneWidget);
    });

    testWidgets('기본 버튼은 백그라운드 유지: 처음 포커스를 받고 Enter로 눌린다', (tester) async {
      final out = <ExitChoice>[];
      await pumpDialogHost(tester, out);
      final focused = FocusManager.instance.primaryFocus?.context;
      expect(focused, isNotNull);
      expect(
        find.ancestor(of: find.byWidget(focused!.widget), matching: find.byKey(ExitDialog.keepKey)),
        findsOneWidget,
        reason: '처음 포커스는 [서버를 백그라운드에 두고 닫기]',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(out, [ExitChoice.keepServer]);
    });

    testWidgets('[세션까지 모두 종료]는 눌렀을 때만', (tester) async {
      final out = <ExitChoice>[];
      await pumpDialogHost(tester, out);
      expect(out, isEmpty);
      await tester.tap(find.byKey(ExitDialog.stopAllKey));
      await tester.pumpAndSettle();
      expect(out, [ExitChoice.stopAll]);
    });

    testWidgets('[취소], Esc, 바깥 클릭은 취소', (tester) async {
      final out = <ExitChoice>[];
      await pumpDialogHost(tester, out);
      await tester.tap(find.byKey(ExitDialog.cancelKey));
      await tester.pumpAndSettle();

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(out, [ExitChoice.cancel, ExitChoice.cancel, ExitChoice.cancel]);
    });
  });

  group('창 X 가로채기 (ExitGuard)', () {
    testWidgets('종료 확인을 생략해도 작업 중인 서버는 유지한다', (tester) async {
      final sup = FakeSupervisor();
      addTearDown(sup.dispose);
      await tester.pumpWidget(host(ExitGuard(supervisor: sup, confirm: false, child: const Text('board'))));
      final pending = tester.binding.handleRequestAppExit();
      await tester.pumpAndSettle();
      expect(find.byType(ExitDialog), findsNothing);
      expect(await pending, AppExitResponse.exit);
      expect(sup.choices, [ExitChoice.keepServer]);
    });

    testWidgets('닫기 요청이 오면 대화상자를 띄우고 고른 대로 닫거나 남는다', (tester) async {
      final sup = FakeSupervisor();
      addTearDown(sup.dispose);
      await tester.pumpWidget(host(ExitGuard(supervisor: sup, child: const Text('board'))));

      var pending = tester.binding.handleRequestAppExit();
      await tester.pumpAndSettle();
      expect(find.text(ko.exitTitle(2)), findsOneWidget);
      await tester.tap(find.byKey(ExitDialog.cancelKey));
      await tester.pumpAndSettle();
      expect(await pending, AppExitResponse.cancel);
      expect(find.text('board'), findsOneWidget);

      pending = tester.binding.handleRequestAppExit();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ExitDialog.keepKey));
      await tester.pumpAndSettle();
      expect(await pending, AppExitResponse.exit);
      expect(sup.choices, [ExitChoice.cancel, ExitChoice.keepServer]);
    });
  });

  group('서버 시작 화면 (LaunchGate)', () {
    Future<(FakeSupervisor, List<int>)> pumpGate(WidgetTester tester, LaunchPhase phase) async {
      final sup = FakeSupervisor()..fakePhase = phase;
      addTearDown(sup.dispose);
      final retries = <int>[];
      await tester.pumpWidget(
        host(LaunchGate(supervisor: sup, onRetry: () => retries.add(1), child: const Text('board'))),
      );
      return (sup, retries);
    }

    testWidgets('시작 중에는 "서버 시작 중…", 준비되면 보드', (tester) async {
      final (sup, _) = await pumpGate(tester, LaunchPhase.starting);
      expect(find.text(ko.serverStarting), findsOneWidget);
      expect(find.text('board'), findsNothing);
      sup.set(LaunchPhase.ready);
      await tester.pump();
      expect(find.text('board'), findsOneWidget);
    });

    testWidgets('죽은 서버를 다시 띄우는 동안은 한 줄만, 끝나면 보드', (tester) async {
      final (sup, _) = await pumpGate(tester, LaunchPhase.ready);
      sup.fakeRestarting = true;
      sup.set(LaunchPhase.starting);
      await tester.pump();
      expect(find.text(ko.serverRestarting), findsOneWidget);
      expect(find.text(ko.serverStarting), findsNothing);
      expect(find.text('board'), findsNothing);
      sup.fakeRestarting = false;
      sup.set(LaunchPhase.ready);
      await tester.pump();
      expect(find.text('board'), findsOneWidget);
    });

    testWidgets('실행 파일을 못 찾으면 안내와 본 위치, [다시 시도]', (tester) async {
      final sup = FakeSupervisor()
        ..fakePhase = LaunchPhase.notFound
        ..fakeSearched = [r'C:\app\pitwall.exe', 'PATH'];
      addTearDown(sup.dispose);
      var retried = 0;
      await tester.pumpWidget(host(LaunchGate(supervisor: sup, onRetry: () => retried++, child: const Text('board'))));
      expect(find.text(ko.exeNotFoundTitle), findsOneWidget);
      expect(find.text(ko.exeNotFoundHint), findsOneWidget);
      expect(find.textContaining(r'C:\app\pitwall.exe'), findsOneWidget);
      await tester.tap(find.text(ko.retry));
      expect(retried, 1);
    });

    testWidgets('시간 초과면 "서버를 시작하지 못했습니다"', (tester) async {
      final (sup, retries) = await pumpGate(tester, LaunchPhase.failed);
      sup.fakeFailure = LaunchFailure.timeout;
      sup.set(LaunchPhase.failed);
      await tester.pump();
      expect(find.text(ko.startFailedTitle), findsOneWidget);
      expect(find.text(ko.startFailedTimeout), findsOneWidget);
      await tester.tap(find.text(ko.retry));
      expect(retries, [1]);
    });
  });
}
