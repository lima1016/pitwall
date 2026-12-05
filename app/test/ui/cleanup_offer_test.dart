// 세션이 끝날 때 worktree 정리 안내와 빌드 결과 복사 알림 (#273: 스낵바 대신 알림 말풍선).

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/state/notices.dart';
import 'package:pitwall_app/ui/cleanup_offer.dart';
import 'package:pitwall_app/ui/notice_bubble.dart';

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
        builder: (context, child) => NoticeHost(child: child!),
        home: Scaffold(
          body: CleanupOfferListener(
            controller: c,
            // 펫이 없으면 사이드바 아래 자리(NoticeDock)에 뜬다.
            child: const Stack(
              children: [
                SizedBox.expand(),
                Positioned(left: 8, bottom: 42, child: NoticeDock(pet: null, collapsed: true)),
              ],
            ),
          ),
        ),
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

  testWidgets('같은 안내는 한 번만 띄우고, 시간이 지나도 남으며 [나중에]면 묻지 않은 것으로 닫는다', (tester) async {
    final c = await pump(tester);
    c.show(monza);
    await tester.pumpAndSettle();
    c.show(monza);
    await tester.pumpAndSettle();
    expect(find.text(ko.cleanupOfferText('monza')), findsOneWidget);
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle();
    expect(find.text(ko.cleanupOfferText('monza')), findsOneWidget, reason: '버튼 있는 알림은 남는다');
    await tester.tap(find.text(ko.noticeLater));
    await tester.pumpAndSettle();
    expect(find.text(ko.cleanupOfferText('monza')), findsNothing);
    expect(c.accepted, isEmpty);
    expect(c.dismissed, [monza]);
  });

  testWidgets('닫기(✕)도 묻지 않은 것으로 닫는다', (tester) async {
    final c = await pump(tester);
    c.show(monza);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('notice-cleanup-offer-close')));
    await tester.pumpAndSettle();
    expect(find.text(ko.cleanupOfferText('monza')), findsNothing);
    expect(c.dismissed, [monza]);
  });

  testWidgets('빌드 결과 복사 알림은 한 번씩 한 줄로 보이고 시간이 지나면 사라진다', (tester) async {
    final c = await pump(tester);
    final n = ArtifactNotice(ko.artifactCopied('app-1.0.jar', 'build/libs'));
    c.copied(n);
    await tester.pumpAndSettle();
    expect(find.text('app-1.0.jar → 메인 build/libs'), findsOneWidget);
    c.copied(n); // 같은 알림은 다시 띄우지 않는다.
    await tester.pump(const Duration(seconds: 7));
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
