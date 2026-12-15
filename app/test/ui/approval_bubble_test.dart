// 권한 팝업을 펫 말풍선으로 (펫·대기 말풍선을 켰을 때), 펫이 없으면 오른쪽 위 팝업, 승인함 일괄 허용.

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/api/team_types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/pet/pet_controller.dart';
import 'package:pitwall_app/pet/pet_settings.dart';
import 'package:pitwall_app/state/board_controller.dart' show ConnectionStatus;
import 'package:pitwall_app/ui/permission_actions.dart';

import '../pet/pet_widget_test.dart' show MemoryStore;
import '../widget_test.dart' show FakeController, projects, pumpApp, session;
import 'team_channel_test.dart' show waiting;

Session request(String id) => session(
  id,
  status: Status.needsPermission,
  pending: PermissionPending(requestId: 'r-$id', toolName: 'Bash', summary: 'run-$id'),
);

final popup = find.byKey(const ValueKey('approval-popup'));
final petApproval = find.byKey(const ValueKey('pet-approval'));
final petFigure = find.byKey(const ValueKey('pet-figure'));
final inbox = find.byKey(const ValueKey('approval-inbox'));

/// 펫은 계속 움직여 pumpAndSettle을 못 쓴다. 말풍선 바꿈(160ms)과 게시 다음 프레임까지.
Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(milliseconds: 300));
}

Future<FakeController> pumpWithPet(WidgetTester tester, {PetSettings settings = const PetSettings()}) => pumpApp(
  tester,
  sessions: [session('work1111')],
  pet: (c) => PetController(board: c, store: MemoryStore(settings)),
);

Future<void> arrive(WidgetTester tester, FakeController c, List<Session> sessions) async {
  c.board.replace(projects, [session('work1111'), ...sessions]);
  c.debugSet(status: ConnectionStatus.open);
  await settle(tester);
}

void main() {
  group('펫 말풍선', () {
    testWidgets('단일 터미널에서 새 권한은 펫에서만 답하고 만료되면 사라진다', (tester) async {
      final c = await pumpApp(
        tester,
        sessions: [session('solo', tag: 'owned')],
        pet: (c) => PetController(board: c, store: MemoryStore(const PetSettings())),
      );
      c.openSession(c.board.sessions.single);
      await settle(tester);
      void update(Session s) {
        c.board.replace(projects, [s]);
        c.debugSet(status: ConnectionStatus.open);
      }
      update(session('solo', tag: 'owned', status: Status.needsPermission, pending: request('solo').pending));
      await settle(tester);
      expect(find.descendant(of: petApproval, matching: find.text('run-solo')), findsOneWidget);
      expect(find.byType(PermissionActions), findsOneWidget);
      expect(popup, findsNothing);
      expect(c.answers, isEmpty);
      update(session('solo', tag: 'owned'));
      await settle(tester);
      expect(petApproval, findsNothing);
      expect(c.answers, isEmpty);
    });

    testWidgets('이미 대기 중인 세션을 열어도 펫에 한 번만 표시한다', (tester) async {
      final c = await pumpApp(
        tester,
        sessions: [request('solo')],
        pet: (c) => PetController(board: c, store: MemoryStore(const PetSettings())),
      );
      await settle(tester);
      expect(petApproval, findsNothing);
      c.openSession(c.board.sessions.single);
      await settle(tester);
      expect(find.descendant(of: petApproval, matching: find.text('run-solo')), findsOneWidget);
      expect(find.byType(PermissionActions), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      expect(petApproval, findsNothing);
      expect(find.byType(PermissionActions), findsNothing);
      expect(c.answers, isEmpty);
      await tester.tap(find.byKey(const ValueKey('topbar-inbox')));
      await settle(tester);
      expect(find.descendant(of: inbox, matching: find.text('run-solo')), findsOneWidget);
    });

    testWidgets('팀 채널도 펫에서만 권한에 답한다', (tester) async {
      final c = await pumpApp(
        tester,
        sessions: [waiting('solo', Status.needsPermission, request('solo').pending)],
        pet: (c) => PetController(board: c, store: MemoryStore(const PetSettings())),
      );
      c.teams.apply(TeamUpserted(Team(id: 't1', projectId: 'p1', name: '앱', paused: false)));
      c.openTeamChannel('t1');
      await settle(tester);
      expect(find.descendant(of: petApproval, matching: find.text('run-solo')), findsOneWidget);
      expect(find.byType(PermissionActions), findsOneWidget);
    });

    testWidgets('펫이 켜져 있으면 팝업 대신 펫 머리 위 말풍선에 요청이 뜨고 1로 허용한다', (tester) async {
      final c = await pumpWithPet(tester);
      await arrive(tester, c, [request('perm1111')]);
      expect(popup, findsNothing);
      expect(petApproval, findsOneWidget);
      expect(find.descendant(of: petApproval, matching: find.text('run-perm1111')), findsOneWidget);
      expect(find.byType(PermissionActions), findsOneWidget);
      expect(find.byKey(const ValueKey('pet-bubble-view')), findsNothing, reason: '요약 말풍선과 같이 뜨지 않는다');
      expect(tester.getRect(petApproval).bottom, lessThanOrEqualTo(tester.getRect(petFigure).top));
      await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
      expect(c.answers, [('perm1111', Decision.allow, null)]);
    });

    testWidgets('요청이 여러 개면 말풍선 하나에 1/3, Esc는 다음으로 넘기고 응답하지 않는다', (tester) async {
      final c = await pumpWithPet(tester);
      await arrive(tester, c, [request('perm1111'), request('perm2222'), request('perm3333')]);
      expect(petApproval, findsOneWidget);
      expect(find.descendant(of: petApproval, matching: find.text('1/3')), findsOneWidget);
      expect(find.descendant(of: petApproval, matching: find.text('Esc  ${ko.noticeNext}')), findsOneWidget);
      expect(find.textContaining(ko.approvalMore(2)), findsNothing);
      final first = find.descendant(of: petApproval, matching: find.textContaining('run-perm')).evaluate().single;
      final firstText = (first.widget as Text).data;
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      expect(c.answers, isEmpty);
      expect(find.descendant(of: petApproval, matching: find.text(firstText!)), findsNothing);
    });

    testWidgets('4개 이상이면 +N 승인함, 누르면 승인함 목록이 열린다', (tester) async {
      final c = await pumpWithPet(tester);
      await arrive(tester, c, [for (var i = 0; i < 5; i++) request('perm000$i')]);
      expect(find.descendant(of: petApproval, matching: find.text('1/5')), findsOneWidget);
      await tester.tap(find.descendant(of: petApproval, matching: find.text(ko.approvalMore(4))));
      await settle(tester);
      expect(inbox, findsOneWidget);
      expect(c.answers, isEmpty);
    });

    testWidgets('대기 말풍선을 끄면 오른쪽 위 팝업으로 뜬다', (tester) async {
      final c = await pumpWithPet(tester, settings: const PetSettings(bubble: false));
      await arrive(tester, c, [request('perm1111')]);
      expect(petApproval, findsNothing);
      expect(popup, findsOneWidget);
      final r = tester.getRect(popup);
      expect(r.top, lessThan(150));
      expect(r.right, greaterThan(1400 - 40));
    });

    testWidgets('펫이 없으면 오른쪽 위 팝업', (tester) async {
      final c = await pumpApp(tester, sessions: [session('work1111')]);
      await arrive(tester, c, [request('perm1111')]);
      expect(popup, findsOneWidget);
      expect(tester.getRect(popup).top, lessThan(150));
    });
  });

  group('승인함 일괄 허용', () {
    Future<FakeController> openInbox(WidgetTester tester, List<Session> sessions) async {
      final c = await pumpApp(tester, sessions: [session('work1111'), ...sessions]);
      await tester.tap(find.byKey(const ValueKey('topbar-inbox')));
      await tester.pumpAndSettle();
      return c;
    }

    Finder inInbox(Finder f) => find.descendant(of: inbox, matching: f);

    testWidgets('두 번 눌러야 보내고, 처음 누를 때 보이던 요청만 허용한다', (tester) async {
      final c = await openInbox(tester, [request('perm1111'), request('perm2222'), request('perm3333')]);
      await tester.tap(inInbox(find.text(ko.approvalAllowAll(3))));
      await tester.pump();
      expect(c.answers, isEmpty, reason: '한 번 누르면 확인 상태만');
      expect(inInbox(find.text(ko.approvalAllowAllConfirm(3))), findsOneWidget);
      // 그사이 새 요청이 들어오면 일괄 허용에서 빠지고 표시가 붙는다.
      c.board.replace(projects, [
        session('work1111'),
        request('perm1111'),
        request('perm2222'),
        request('perm3333'),
        request('perm4444'),
      ]);
      c.debugSet(status: ConnectionStatus.open);
      await tester.pump();
      expect(inInbox(find.text(ko.approvalAllowAllConfirm(3))), findsOneWidget);
      expect(inInbox(find.text(ko.approvalNew)), findsOneWidget);
      await tester.tap(inInbox(find.text(ko.approvalAllowAllConfirm(3))));
      await tester.pump();
      expect(c.answers.map((a) => a.$1).toSet(), {'perm1111', 'perm2222', 'perm3333'});
      expect(c.answers.every((a) => a.$2 == Decision.allow && a.$3 == null), isTrue);
    });

    testWidgets('취소하면 보내지 않고 처음 상태로', (tester) async {
      final c = await openInbox(tester, [request('perm1111'), request('perm2222')]);
      await tester.tap(inInbox(find.text(ko.approvalAllowAll(2))));
      await tester.pump();
      await tester.tap(inInbox(find.text(ko.permCancel)));
      await tester.pump();
      expect(c.answers, isEmpty);
      expect(inInbox(find.text(ko.approvalAllowAll(2))), findsOneWidget);
    });

    testWidgets('답할 수 있는 요청이 하나면 일괄 허용이 없다', (tester) async {
      await openInbox(tester, [request('perm1111'), session('inpt1111', status: Status.needsInput)]);
      expect(find.textContaining('모두 허용'), findsNothing);
    });
  });
}
