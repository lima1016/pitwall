// 크게 보기 정보 줄의 PR·CI 칩 (M6.5-3). 열 때와 ↻ 때만 묻고, 누르면 브라우저만 연다.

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
    expect(find.text('#208'), findsOneWidget);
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
    expect(find.text('#208'), findsOneWidget);
    expect(find.byKey(const ValueKey('pr-chip-pill')), findsNothing);
  });

  testWidgets('↻는 캐시를 건너뛰어 다시 묻고, 세션이 바뀌면 그 세션을 묻는다', (tester) async {
    final load = FakeLoader(chip(ci: PrCi.pending));
    await _pump(tester, load);
    expect(find.text(ko.prCiPending), findsOneWidget);
    load.result = chip(ci: PrCi.pass);
    await tester.tap(find.byKey(const ValueKey('pr-chip-refresh')));
    await tester.pump();
    expect(find.text(ko.prCiPass), findsOneWidget);
    await _pump(tester, load, id: 's2');
    expect(load.calls, [('s1', false), ('s1', true), ('s2', false)]);
  });
}
