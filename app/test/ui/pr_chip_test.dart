// PR·CI 칩은 세션을 열거나 메뉴에서 다시 확인할 때만 조회한다.

import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/pr_types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/ui/jira_view.dart' as jira;
import 'package:pitwall_app/ui/pr_chip.dart';

PrChip chip({PrState state = PrState.open, PrCi? ci, int failed = 0}) =>
    PrChip(number: 208, title: 'fix: 스크롤', url: 'https://github.com/o/r/pull/208', state: state, ci: ci, failed: failed);

class FakeLoader {
  FakeLoader(this.result);
  PrChip? result;
  final calls = <(String, bool)>[];
  Future<PrChip?> call(String id, {bool refresh = false}) async {
    calls.add((id, refresh));
    return result;
  }
}

Future<void> _pump(WidgetTester tester, FakeLoader load, {String id = 's1'}) async {
  await tester.pumpWidget(
    MaterialApp(home: Scaffold(body: Center(child: PrChipView(sessionId: id, load: load.call)))),
  );
  await tester.pump();
}

void main() {
  late List<String> opened;
  setUp(() {
    opened = [];
    jira.openInBrowser = (url) async => opened.add(url);
    PrChipView.debugForget();
  });

  testWidgets('탭을 다시 열면 기억한 칩을 바로 그리고, 1분 안이면 다시 묻지 않는다', (tester) async {
    var now = DateTime(2026, 12, 16, 9);
    PrChipView.clock = () => now;
    addTearDown(() => PrChipView.clock = DateTime.now);
    final load = FakeLoader(chip(ci: PrCi.pass));
    await _pump(tester, load);
    await tester.pumpWidget(const SizedBox());

    now = now.add(const Duration(seconds: 59));
    load.result = chip(ci: PrCi.fail, failed: 1);
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: Center(child: PrChipView(sessionId: 's1', load: load.call)))),
    );
    // 응답을 기다리지 않은 첫 프레임부터 칩이 있다(늦게 튀어나와 줄이 흔들리지 않게).
    expect(find.text(ko.prCiPass), findsOneWidget);
    await tester.pump();
    expect(load.calls, [('s1', false)]);
  });

  testWidgets('1분이 지난 칩은 그대로 보이면서 뒤에서 다시 묻는다', (tester) async {
    var now = DateTime(2026, 12, 16, 9);
    PrChipView.clock = () => now;
    addTearDown(() => PrChipView.clock = DateTime.now);
    final load = FakeLoader(chip(ci: PrCi.pending));
    await _pump(tester, load);
    await tester.pumpWidget(const SizedBox());

    now = now.add(const Duration(minutes: 1));
    load.result = chip(ci: PrCi.pass);
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: Center(child: PrChipView(sessionId: 's1', load: load.call)))),
    );
    expect(find.text(ko.prCiPending), findsOneWidget);
    await tester.pump();
    expect(find.text(ko.prCiPass), findsOneWidget);
    expect(load.calls, [('s1', false), ('s1', false)]);
  });

  testWidgets('PR이 없으면 아무것도 그리지 않는다', (tester) async {
    final load = FakeLoader(null);
    await _pump(tester, load);
    expect(find.byKey(const ValueKey('pr-chip')), findsNothing);
    expect(load.calls, [('s1', false)]);
  });

  testWidgets('CI 실패: 번호는 PR, 알약은 체크 화면을 연다', (tester) async {
    final load = FakeLoader(chip(ci: PrCi.fail, failed: 2));
    await _pump(tester, load);
    expect(find.text('PR #208'), findsOneWidget);
    expect(find.text(ko.prCiFail(2)), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('pr-chip-number')));
    await tester.tap(find.byKey(const ValueKey('pr-chip-pill')));
    expect(opened, ['https://github.com/o/r/pull/208', 'https://github.com/o/r/pull/208/checks']);
    expect(load.calls.length, 1, reason: '누를 때 다시 묻지 않는다');
  });

  testWidgets('합쳐짐은 회색 알약, 누르면 PR. 체크가 없으면 번호만', (tester) async {
    await _pump(tester, FakeLoader(chip(state: PrState.merged, ci: PrCi.pass)));
    expect(find.text(ko.prMerged), findsOneWidget);
    expect(find.text(ko.prCiPass), findsNothing);
    await tester.tap(find.byKey(const ValueKey('pr-chip-pill')));
    expect(opened, ['https://github.com/o/r/pull/208']);

    await _pump(tester, FakeLoader(chip()), id: 's2');
    expect(find.text('PR #208'), findsOneWidget);
    expect(find.byKey(const ValueKey('pr-chip-pill')), findsNothing);
  });

  testWidgets('번호와 상태를 우클릭하면 다시 확인 메뉴가 열리고 선택해야 갱신한다', (tester) async {
    final load = FakeLoader(chip(ci: PrCi.pending));
    await _pump(tester, load);
    expect(find.text(ko.prCiPending), findsOneWidget);
    load.result = chip(ci: PrCi.pass);
    expect(find.byIcon(Icons.refresh), findsNothing);
    for (final key in ['pr-chip-number', 'pr-chip-pill']) {
      await tester.tap(find.byKey(ValueKey(key)), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      expect(find.text(ko.prRefresh), findsOneWidget);
      expect(load.calls, [('s1', false)]);
      if (key == 'pr-chip-number') {
        await tester.tapAt(const Offset(5, 5));
        await tester.pumpAndSettle();
      }
    }
    await tester.tap(find.text(ko.prRefresh));
    await tester.pumpAndSettle();
    expect(opened, isEmpty);
    expect(find.text(ko.prCiPass), findsOneWidget);
    await _pump(tester, load, id: 's2');
    expect(load.calls, [('s1', false), ('s1', true), ('s2', false)]);
  });
}
