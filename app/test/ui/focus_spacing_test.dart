// 크게 보기 여백: 나눈 칸은 맞붙고 1px 선으로 나눈다. 줄 높이로 나누고 남는 자투리는 아래 정보 줄이 가져간다.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/ui/focus_footer.dart';
import 'package:pitwall_app/ui/focus_screen.dart';
import 'package:xterm2/xterm.dart' show TerminalView, TerminalViewState;

import '../widget_test.dart' show pumpApp, session;
import 'focus_split_test.dart' show moveToSplit, open, panes;

Finder get footer => find.byKey(const ValueKey('focus-footer'));

/// 터미널이 줄을 그리는 높이(바깥 여백 뺀 높이)와 한 줄 높이.
(double, double) viewport(WidgetTester tester, Finder terminal) {
  final view = tester.state<TerminalViewState>(terminal);
  final pad = tester.widget<TerminalView>(terminal).padding ?? EdgeInsets.zero;
  return (view.renderTerminal.size.height - pad.vertical, view.renderTerminal.cellSize.height);
}

void main() {
  testWidgets('좌우로 나누면 칸이 바깥 여백 없이 붙고, 두 칸 사이는 1px', (tester) async {
    await pumpApp(tester, sessions: [session('spca1111'), session('spcb2222')]);
    await open(tester, 'spca1111');
    await moveToSplit(tester, 'spcb2222', ko.splitRight);
    final a = tester.getRect(panes.first), b = tester.getRect(panes.last), f = tester.getRect(footer);
    expect(b.left - a.right, closeTo(1, 0.01));
    expect(a.left, f.left);
    expect(b.right, f.right);
    expect(a.bottom, f.top);
  });

  testWidgets('경계선은 1px이지만 양쪽 4px 안에서 잡아도 끌린다', (tester) async {
    await pumpApp(tester, sessions: [session('spca1111'), session('spcb2222')]);
    await open(tester, 'spca1111');
    await moveToSplit(tester, 'spcb2222', ko.splitRight);
    final w0 = tester.getSize(panes.first).width;
    final edge = tester.getRect(panes.first).right;
    await tester.dragFrom(Offset(edge - 3, 300), const Offset(80, 0));
    await tester.pump();
    expect(tester.getSize(panes.first).width, closeTo(w0 + 80, 2));
  });

  testWidgets('나눈 칸은 둥근 테두리 없이, 활성 칸 탭 줄 위에 강조색 선', (tester) async {
    await pumpApp(tester, sessions: [session('spca1111'), session('spcb2222')]);
    await open(tester, 'spca1111');
    await moveToSplit(tester, 'spcb2222', ko.splitRight);
    BoxDecoration dim(int i) =>
        tester
                .widget<DecoratedBox>(
                  find.descendant(of: panes.at(i), matching: find.byKey(const ValueKey('pane-dim'))),
                )
                .decoration
            as BoxDecoration;
    expect(dim(0).border, isNull);
    expect(dim(0).borderRadius, isNull);
    double topLine(int i) {
      final id = tester.widget<SplitPaneView>(panes.at(i)).paneId;
      final box = tester.widget<Container>(find.byKey(ValueKey('pane-tabs-$id')));
      return ((box.foregroundDecoration! as BoxDecoration).border! as Border).top.color.a;
    }

    final active = tester.widget<SplitPaneView>(panes.first).active ? 0 : 1;
    expect(topLine(active), 1);
    expect(topLine(1 - active), 0);
  });

  for (final split in [false, true]) {
    testWidgets('줄 높이 자투리는 아래 정보 줄이 가져간다 (${split ? '좌우 분할' : '한 칸'})', (tester) async {
      await pumpApp(tester, sessions: [session('spca1111'), session('spcb2222')]);
      await open(tester, 'spca1111');
      if (split) await moveToSplit(tester, 'spcb2222', ko.splitRight);
      // 창 높이를 몇 가지로 바꿔도 터미널은 늘 줄 높이의 배수, 정보 줄은 기본 높이 + 한 줄 미만.
      for (final h in [900.0, 907.0, 913.0]) {
        tester.view.physicalSize = Size(1400, h);
        await tester.pumpAndSettle();
        final terminals = find.byType(TerminalView);
        expect(terminals, findsWidgets);
        for (var i = 0; i < terminals.evaluate().length; i++) {
          final (height, cell) = viewport(tester, terminals.at(i));
          final rest = height % cell;
          expect(rest < 0.01 || cell - rest < 0.01, isTrue, reason: 'h=$h height=$height cell=$cell');
        }
        final (_, cell) = viewport(tester, terminals.first);
        final fh = tester.getSize(footer).height;
        expect(fh, greaterThanOrEqualTo(FocusFooter.height));
        expect(fh, lessThan(FocusFooter.height + cell));
      }
    });
  }

  testWidgets('위아래로 나누면 정보 줄은 기본 높이 그대로', (tester) async {
    await pumpApp(tester, sessions: [session('spca1111'), session('spcb2222')]);
    await open(tester, 'spca1111');
    await moveToSplit(tester, 'spcb2222', ko.splitDown);
    await tester.pumpAndSettle();
    expect(tester.getSize(footer).height, FocusFooter.height);
  });
}
