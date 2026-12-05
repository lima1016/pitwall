// 첫 실행 새 기능 카드와 설정 창 새 기능 기록 (DESIGN.md M6.6 "새 기능").

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/i18n/strings.dart';
import 'package:pitwall_app/ui/jira_view.dart' as jira;
import 'package:pitwall_app/ui/whats_new.dart';
import 'package:pitwall_app/update/release_notes.dart';

import '../update/release_notes_test.dart' show MemoryWhatsNewStore, note;

const ko = KoStrings();

Widget host(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  final notes = [note('0.6.0', features: 6, fixes: 2, heads: 2), note('0.5.0', features: 3, fixes: 1), note('0.4.0')];

  group('카드', () {
    late MemoryWhatsNewStore store;
    late List<Set<String>> shown;
    WhatsNew make(String seen) => WhatsNew(notes: notes, store: store = MemoryWhatsNewStore(seen), firstRun: false, current: '0.6.0');

    Future<void> pump(WidgetTester tester, WhatsNew w) async {
      shown = [];
      await tester.pumpWidget(
        host(WhatsNewOverlay(whatsNew: w, onShowAll: (_, v) => shown.add(v), child: const Text('board'))),
      );
    }

    testWidgets('앞줄 4개, 나머지는 숫자, 고침은 칩, 여러 버전이면 본 버전 → 지금', (tester) async {
      await pump(tester, make('0.4.0'));
      expect(find.byKey(const ValueKey('whats-new-card')), findsOneWidget);
      expect(find.text('0.4.0 → 0.6.0'), findsOneWidget);
      // head 표시가 먼저, 모자라면 최신 버전의 나머지로 채운다.
      expect(find.text('0.6.0-f0'), findsOneWidget);
      expect(find.text('0.6.0-f3'), findsOneWidget);
      expect(find.text('0.6.0-f4'), findsNothing);
      expect(find.text('0.5.0-f0'), findsNothing);
      expect(find.text(ko.whatsNewMore(5)), findsOneWidget);
      expect(find.text(ko.whatsNewFixes(3)), findsOneWidget);
      expect(find.text('board'), findsOneWidget);
    });

    testWidgets('[확인]을 누르면 닫히고 지금 버전을 본 것으로 적는다', (tester) async {
      await pump(tester, make('0.5.0'));
      await tester.tap(find.byKey(const ValueKey('whats-new-ok')));
      await tester.pump();
      expect(find.byKey(const ValueKey('whats-new-card')), findsNothing);
      expect(store.seen, '0.6.0');
    });

    testWidgets('[✕]도 같다', (tester) async {
      await pump(tester, make('0.5.0'));
      await tester.tap(find.byKey(const ValueKey('whats-new-close')));
      await tester.pump();
      expect(find.byKey(const ValueKey('whats-new-card')), findsNothing);
      expect(store.seen, '0.6.0');
    });

    testWidgets('[모두 보기]는 닫고 그 버전들로 기록을 연다', (tester) async {
      await pump(tester, make('0.4.0'));
      await tester.tap(find.byKey(const ValueKey('whats-new-all')));
      await tester.pump();
      expect(find.byKey(const ValueKey('whats-new-card')), findsNothing);
      expect(shown, [
        {'0.6.0', '0.5.0'},
      ]);
      expect(store.seen, '0.6.0');
    });

    testWidgets('문장은 지금 언어로: 영어면 영어 문장과 영어 문구', (tester) async {
      setLanguage(AppLanguage.en);
      addTearDown(() => setLanguage(AppLanguage.ko));
      const n = ReleaseNote(
        version: '0.6.0',
        date: '2026-12-05',
        features: [NoteItem(ko: '세션 기록', en: 'Session history', head: true)],
      );
      await pump(tester, WhatsNew(notes: [n], store: store = MemoryWhatsNewStore('0.5.0'), firstRun: false, current: '0.6.0'));
      expect(find.text('Session history'), findsOneWidget);
      expect(find.text('세션 기록'), findsNothing);
      expect(find.text(L.whatsNewTitle), findsOneWidget);
      expect(L.whatsNewTitle, isNot(ko.whatsNewTitle));
    });

    testWidgets('본 것이 없으면 카드가 없다', (tester) async {
      await pump(tester, make('0.6.0'));
      expect(find.byKey(const ValueKey('whats-new-card')), findsNothing);
      expect(find.text('board'), findsOneWidget);
    });
  });

  group('기록', () {
    late List<String> opened;
    setUp(() {
      opened = [];
      jira.openInBrowser = (url) async => opened.add(url);
    });

    Future<void> pump(WidgetTester tester, {Set<String>? expanded}) => tester.pumpWidget(
      host(SingleChildScrollView(child: ReleaseHistory(notes: notes, expanded: expanded))),
    );

    testWidgets('지금 버전만 펼치고, 줄을 누르면 펼치고 접는다', (tester) async {
      await pump(tester);
      expect(find.text(ko.whatsNewNow), findsOneWidget);
      expect(find.text('0.6.0-f5'), findsOneWidget);
      expect(find.text('0.5.0-f0'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('whats-new-toggle-0.5.0')));
      await tester.pump();
      expect(find.text('0.5.0-f0'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('whats-new-toggle-0.6.0')));
      await tester.pump();
      expect(find.text('0.6.0-f0'), findsNothing);
    });

    testWidgets('고친 것은 눌러야 보인다', (tester) async {
      await pump(tester);
      expect(find.text('0.6.0-x0'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('whats-new-fixes-0.6.0')));
      await tester.pump();
      expect(find.text('0.6.0-x0'), findsOneWidget);
    });

    testWidgets('[모두 보기]로 열면 그 버전들을 펼친다', (tester) async {
      await pump(tester, expanded: {'0.6.0', '0.5.0'});
      await tester.pumpAndSettle();
      expect(find.text('0.6.0-f0'), findsOneWidget);
      expect(find.text('0.5.0-f0'), findsOneWidget);
      expect(find.text('0.4.0-f0'), findsNothing);
    });

    testWidgets('맨 아래 줄은 GitHub 릴리스 페이지를 브라우저로 연다', (tester) async {
      await pump(tester);
      await tester.tap(find.byKey(const ValueKey('whats-new-older')));
      expect(opened, [ReleaseNote.releasesUrl]);
    });
  });
}
