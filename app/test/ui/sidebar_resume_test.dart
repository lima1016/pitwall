// M6.3 세션 복원 사이드바 (목업 session-restore.html A):
// 펼친 프로젝트 아래 "이어서 하기 N" 머리줄, 펴면 세션 줄, 올리면 [이어서] [×].

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/restore_types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/i18n/strings.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/common.dart' show RunSpinner;

import 'language_test.dart' show expectClean;
import 'sidebar_test.dart' show FakeController, fixedNow, hover, pumpSidebar;

/// 서버 대신 누른 것만 기록한다. [resumingIds]에 넣으면 그 줄은 보내는 중이다.
class ResumeFake extends FakeController {
  final resumes = <String>[];
  final forgets = <String>[];
  final resumingIds = <String>{};

  @override
  Future<void> resumeSession(Resumable r) async => resumes.add(r.sessionId);

  @override
  Future<void> forgetResumable(Resumable r) async => forgets.add(r.sessionId);

  @override
  bool isResuming(String sessionId) => resumingIds.contains(sessionId);
}

Future<ResumeFake> pump(WidgetTester tester, {Palette palette = Palette.dark}) async =>
    await pumpSidebar(tester, palette: palette, make: ResumeFake.new) as ResumeFake;

Resumable resumable(String id, {String project = 'p1', String? branch = 'feat/login'}) => Resumable(
  sessionId: id,
  projectId: project,
  workspace: r'C:\git\app-wt\login',
  location: 'worktree',
  lastStatus: 'idle',
  branch: branch,
  lastAt: fixedNow.toUtc().subtract(const Duration(hours: 3)),
);

Finder key(String k) => find.byKey(ValueKey(k));

double opacity(WidgetTester tester, String k) => tester.widget<AnimatedOpacity>(key(k)).opacity;

Future<void> expand(WidgetTester tester, String projectId) async {
  await tester.tap(key('tree-chevron-$projectId'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('펼친 프로젝트 아래 "이어서 하기 N". 머리줄을 눌러야 세션 줄이 보인다', (tester) async {
    final c = await pump(tester);
    c.debugSetResumable([resumable('s1'), resumable('s2', branch: 'main')]);
    await expand(tester, 'p1');
    final head = key('resume-head-p1');
    expect(find.descendant(of: head, matching: find.text(ko.resumeGroup)), findsOneWidget);
    expect(find.descendant(of: head, matching: find.text('2')), findsOneWidget);
    expect(key('resume-row-s1'), findsNothing);
    await tester.tap(head);
    await tester.pumpAndSettle();
    expect(find.descendant(of: key('resume-row-s1'), matching: find.text('feat/login')), findsOneWidget);
    expect(find.descendant(of: key('resume-row-s2'), matching: find.text('main')), findsOneWidget);
    expect(find.descendant(of: key('resume-row-s1'), matching: find.text(ko.agoShort(const Duration(hours: 3)))), findsOneWidget);
    expect(find.byTooltip(r'C:\git\app-wt\login · idle'), findsNWidgets(2));
  });

  testWidgets('접힌 프로젝트와 항목이 없는 프로젝트에는 머리줄이 없다', (tester) async {
    final c = await pump(tester);
    c.debugSetResumable([resumable('s1')]);
    await tester.pumpAndSettle();
    expect(key('resume-head-p1'), findsNothing, reason: '접혀 있다');
    await expand(tester, 'p2');
    expect(key('resume-head-p2'), findsNothing, reason: 'p2에는 항목이 없다');
  });

  testWidgets('처음 받은 목록이면 그 프로젝트와 "이어서 하기"를 한 번 펼친다', (tester) async {
    final c = await pump(tester);
    c.debugSetResumable([resumable('s1')], autoExpand: true);
    await tester.pumpAndSettle();
    expect(key('resume-head-p1'), findsOneWidget);
    expect(key('resume-row-s1'), findsOneWidget, reason: '누르지 않아도 펴져 있다');
  });

  testWidgets('올리면 시각 대신 [이어서] [×]. [이어서]는 한 번 기록, [×]는 확인 창 없이 기록', (tester) async {
    final c = await pump(tester);
    c.debugSetResumable([resumable('s1')], autoExpand: true);
    await tester.pumpAndSettle();
    expect(opacity(tester, 'resume-acts-s1'), 0);
    await hover(tester, key('resume-row-s1'));
    expect(opacity(tester, 'resume-acts-s1'), 1);
    expect(opacity(tester, 'resume-when-s1'), 0);
    await tester.tap(key('resume-go-s1'));
    await tester.pumpAndSettle();
    expect(c.resumes, ['s1']);
    await tester.tap(key('resume-x-s1'));
    await tester.pumpAndSettle();
    expect(c.forgets, ['s1']);
    expect(find.byType(Dialog), findsNothing);
    expect(find.byTooltip(ko.resumeForgetTip), findsOneWidget);
  });

  testWidgets('보내는 중이면 진행 표시이고 [이어서]를 눌러도 아무 일 없다', (tester) async {
    final c = await pump(tester);
    c.resumingIds.add('s1');
    c.debugSetResumable([resumable('s1')], autoExpand: true);
    await tester.pump();
    await tester.pump();
    expect(find.descendant(of: key('resume-row-s1'), matching: find.byType(RunSpinner)), findsOneWidget);
    expect(key('resume-go-s1'), findsNothing, reason: '보내는 중에는 [이어서] 대신 진행 표시');
    await tester.tap(key('resume-row-s1'), warnIfMissed: false);
    await tester.pump();
    expect(c.resumes, isEmpty);
  });

  group('넘치지 않는다', () {
    for (final lang in AppLanguage.values) {
      for (final palette in [Palette.dark, Palette.light]) {
        testWidgets('${lang.name} ${palette == Palette.dark ? 'dark' : 'light'}: 긴 브랜치', (tester) async {
          setLanguage(lang);
          addTearDown(() => setLanguage(AppLanguage.ko));
          final c = await pump(tester, palette: palette);
          c.debugSetResumable([resumable('s1', branch: 'feature/${'very-long-branch-name-' * 3}end')], autoExpand: true);
          await tester.pumpAndSettle();
          expectClean(tester);
          await hover(tester, key('resume-row-s1'));
          expectClean(tester);
        });
      }
    }
  });
}
