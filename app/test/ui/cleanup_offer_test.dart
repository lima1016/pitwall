// 세션이 끝날 때 worktree 정리 안내 스낵바 (DESIGN.md M6.1 "세션이 끝날 때 정리 안내").

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/ui/cleanup_offer.dart';

/// 안내를 직접 넣고 [지우기]를 기록하는 컨트롤러.
class _Fake extends BoardController {
  _Fake() : super(loadRuntime: () => const RuntimeMissing());

  CleanupOffer? offer;
  ArtifactNotice? notice;
  final accepted = <CleanupOffer>[];

  @override
  ArtifactNotice? get artifactNotice => notice;

  void copied(ArtifactNotice n) {
    notice = n;
    notifyListeners();
  }
  final dismissed = <CleanupOffer>[];
  ({bool done, String message}) reply = (done: true, message: 'worktree를 정리했습니다.');

  @override
  CleanupOffer? get cleanupOffer => offer;

  void show(CleanupOffer o) {
    offer = o;
    notifyListeners();
  }

  @override
  Future<({bool done, String message})> acceptCleanup(CleanupOffer o) async {
    accepted.add(o);
    offer = null;
    return reply;
  }

  @override
  void dismissCleanupOffer(CleanupOffer o) => dismissed.add(o);
}

void main() {
  const monza = CleanupOffer(projectId: 'p1', path: r'C:\git\app-monza', label: 'monza');

  Future<_Fake> pump(WidgetTester tester) async {
    final c = _Fake();
    addTearDown(c.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: CleanupOfferListener(controller: c, child: const SizedBox.expand())),
      ),
    );
    return c;
  }

  testWidgets('안내가 생기면 한 줄과 [지우기], 누르면 정리하고 결과 한 줄', (tester) async {
    final c = await pump(tester);
    expect(find.text(ko.cleanupOfferText('monza')), findsNothing);
    c.show(monza);
    await tester.pumpAndSettle();
    expect(find.text(ko.cleanupOfferText('monza')), findsOneWidget);
    await tester.tap(find.text(ko.cleanupOfferAction));
    await tester.pumpAndSettle();
    expect(c.accepted, [monza]);
    expect(find.text('worktree를 정리했습니다.'), findsOneWidget);
  });

  testWidgets('같은 안내는 한 번만 띄우고, 시간이 지나 사라지면 안내를 닫는다', (tester) async {
    final c = await pump(tester);
    c.show(monza);
    await tester.pumpAndSettle();
    c.show(monza);
    await tester.pumpAndSettle();
    expect(find.text(ko.cleanupOfferText('monza')), findsOneWidget);
    await tester.pump(CleanupOfferListener.duration + const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text(ko.cleanupOfferText('monza')), findsNothing);
    expect(c.accepted, isEmpty);
    expect(c.dismissed, [monza]);
  });

  testWidgets('빌드 결과 복사 알림은 한 번씩 한 줄로 보이고 시간이 지나면 사라진다', (tester) async {
    final c = await pump(tester);
    final n = ArtifactNotice(ko.artifactCopied('app-1.0.jar', 'build/libs'));
    c.copied(n);
    await tester.pumpAndSettle();
    expect(find.text('app-1.0.jar → 메인 build/libs'), findsOneWidget);
    c.copied(n); // 같은 알림은 다시 띄우지 않는다.
    await tester.pump(CleanupOfferListener.noticeDuration + const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('app-1.0.jar → 메인 build/libs'), findsNothing);
  });

  testWidgets('정리 실패는 서버 오류를 한 줄로', (tester) async {
    final c = await pump(tester);
    c.reply = (done: false, message: ko.cleanupOfferFailed('worktree has uncommitted changes'));
    c.show(monza);
    await tester.pumpAndSettle();
    await tester.tap(find.text(ko.cleanupOfferAction));
    await tester.pumpAndSettle();
    expect(find.text(ko.cleanupOfferFailed('worktree has uncommitted changes')), findsOneWidget);
  });
}
