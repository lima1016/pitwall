# 오른쪽 worktree 탭 다시 배치 (A안) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 크게 보기 오른쪽 [worktree] 탭을 "지금 / 작업 중 / 정리 가능" 줄 목록으로 바꾸고, 줄 아이콘은 마우스를 올렸을 때만, 오른쪽 클릭 메뉴와 머리줄 [+]를 더한다.

**Architecture:** `app/lib/ui/right_panel.dart`의 `_body`·`_allBody`·`_top`·`_card`만 바꾼다. worktree 줄은 마우스 올림 상태를 가져야 해서 `_card`를 StatefulWidget `_WorktreeRow`로 뺀다(같은 파일, `_SessionRow` 옆). 읽기(`_load`)·API·확인 창·세션 줄은 그대로.

**Tech Stack:** Flutter(Windows), `flutter_test` 위젯 테스트.

**Spec:** `docs/superpowers/specs/2026-12-04-worktree-panel-rows-design.md`, 목업 `docs/mockups/worktree-panel-refresh.html`(A안).

## Global Constraints

- 서버 API·git 실행 수를 늘리지 않는다. `fetchGit`·`fetchCleanable`만, 지금과 같은 때에 읽는다.
- `_load`, `_onBoard`, `_signature`는 건드리지 않는다(pitwall-15 `fix/app-stability-perf`가 같은 곳을 고친다).
- 화면 글자는 짧게. 설명 문장을 새로 넣지 않는다. 새 문구는 `strings.dart`·`ko.dart`·`en.dart` 셋에 같이 넣는다. 쓰지 않게 된 키는 지운다(`test/i18n/unused_keys_test.dart`).
- 앱 단축키를 새로 만들지 않는다.
- 코드 주석은 한국어, `DESIGN.md` 8.1을 먼저 고치고 결정 기록에 한 줄(관련 행 2026-12-02 "정리 가능 표시" 아래에 넣는다).
- 각 Task 끝에 `app/`에서 `flutter analyze`(경고 0)·`flutter test` 통과 후 커밋. `cd app`은 따로 한 번 부르고 그다음 flutter를 부른다.

## Review Focus

1. 키보드만 쓰는 사용자: 아이콘이 마우스 올림에만 보이면 Tab으로 갈 수 없다. 줄 안에 포커스가 있을 때도 아이콘을 보인다(Task 2 테스트).
2. 정리 중(`_working`·`_cleaningAll`)에는 마우스를 떼도 도는 표시가 보여야 한다(Task 2 테스트).
3. 지금 세션이 메인 폴더나 목록에 없는 경로에 있으면 지금 칸이 없어야 하고 다른 줄이 빠지면 안 된다(Task 1 테스트).
4. 지금 칸의 worktree가 정리 가능 목록에도 있으면 한 번만 보인다(지금 칸)(Task 1 테스트).
5. 탐색기 열기 실패(예외)는 앱을 깨지 않고 오류 한 줄(Task 3 테스트).

---

### Task 1: 설계 반영 + 지금 칸과 두 묶음, 카드 → 줄

**Files:**
- Modify: `docs/DESIGN.md` (8.1 "2026-12-01 오른쪽 패널 (worktree)" 아래 항목들, 결정 기록)
- Modify: `app/lib/ui/right_panel.dart` (`_body`, `_top`, `_card` → `_WorktreeRow`)
- Modify: `app/lib/i18n/strings.dart`, `ko.dart`, `en.dart`
- Test: `app/test/ui/right_panel_test.dart`

**Interfaces:**
- Produces: `class _WorktreeRow extends StatefulWidget` — `({Key? key, required BoardController controller, required ProjectSummary project, required Worktree worktree, required List<Session> sessions, required String? focusedKey, required bool cleanable, required bool busy, required bool starting, required bool dim, required VoidCallback onStart, required VoidCallback onCleanup, required ValueChanged<String> onError})`. 키는 지금 카드와 같은 `ValueKey('wt-${pathKey(path)}')`.
- Keys: 지금 칸 `wt-now`, 묶음 머리줄 `wt-sec-active`, `wt-sec-cleanable`. 그대로 두는 키: `wt-session-<key>`, `wt-cleanup-<k>`, `wt-start-<k>`, `wt-stop-<key>`, `wt-cleanup-all`, `wt-op-message`, `wt-empty`.
- 새 문구: `rpNow`(ko "지금", en "Now"), `rpActive`(ko "작업 중", en "Active"), `rpNoSession`(ko "세션 없음", en "No session"). 정리 가능 머리줄은 기존 `rpCleanable` 글자 + 개수, 툴팁 `rpCleanableTip`. `rpCleanableCount`는 Task 4의 모든 프로젝트 보기 윗줄에서만 쓴다.

- [ ] **Step 1: `docs/DESIGN.md` 고치기** — 8.1 오른쪽 패널 항목에 spec "화면" 두 절을 옮겨 적는다(지금 칸·묶음·줄·마우스 올림 아이콘·오른쪽 클릭 메뉴·[+]·모든 프로젝트 보기). 지금 카드 모양을 적은 문장(카드·경로 줄·배지·[여기서 세션 시작] 버튼·목록 위 [새 worktree…])은 "→ 2026-12-04 줄 목록(A안)"으로 가리킨다. 결정 기록 한 줄: `| 2026-12-04 | 오른쪽 worktree 탭을 지금 칸·작업 중·정리 가능 줄 목록으로 바꾸고, 줄 아이콘은 마우스를 올렸을 때만, worktree 줄 오른쪽 클릭 메뉴([여기서 세션 시작]·[경로 복사]·[탐색기에서 열기]·[정리])와 머리줄 [+]를 둔다. 서버 변경 없음 | 사용자: "오른쪽 worktree ui나 기능 개선", 목업 A안 선택("A로 하자"). 상태 줄(B안)은 worktree마다 git을 더 돌려 "더 무거워지나?"에 맞지 않아 뺐다 |`

- [ ] **Step 2: 실패하는 테스트 쓰기** (`group('worktree 패널')` 안)

```dart
testWidgets('지금 세션의 worktree가 맨 위 지금 칸, 나머지는 작업 중, 정리 가능은 맨 아래', (tester) async {
  final c = await pumpWithGit(tester, sessions: [session('obsa1111', workspace: r'C:\git\app-login')]);
  c.onCleanable = (_) async => ['C:/git/app-api'];
  await open(tester, 'obsa1111');
  await settle(tester);
  await tester.tap(find.byKey(const ValueKey('right-panel-refresh')));
  await settle(tester);
  final now = find.byKey(const ValueKey('wt-now'));
  expect(find.descendant(of: now, matching: card('C:/git/app-login')), findsOneWidget);
  double y(Finder f) => tester.getTopLeft(f).dy;
  expect(y(now), lessThan(y(find.byKey(const ValueKey('wt-sec-active')))));
  expect(y(card('C:/git/app-x')), lessThan(y(find.byKey(const ValueKey('wt-sec-cleanable')))));
  expect(y(find.byKey(const ValueKey('wt-sec-cleanable'))), lessThan(y(card('C:/git/app-api'))));
  expect(find.descendant(of: find.byKey(const ValueKey('wt-sec-active')), matching: find.text('1')), findsOneWidget, reason: 'app-x 하나');
  expect(find.descendant(of: find.byKey(const ValueKey('wt-sec-cleanable')), matching: find.byKey(const ValueKey('wt-cleanup-all'))), findsOneWidget);
});

testWidgets('지금 세션이 메인 폴더면 지금 칸이 없고 다른 줄은 그대로', (tester) async {
  await pumpWithGit(tester, sessions: [session('obsa1111')]); // workspace = 메인 폴더
  await open(tester, 'obsa1111');
  await settle(tester);
  expect(find.byKey(const ValueKey('wt-now')), findsNothing);
  for (final p in ['C:/git/app-api', 'C:/git/app-login', 'C:/git/app-x']) {
    expect(card(p), findsOneWidget);
  }
});

testWidgets('지금 칸의 worktree가 정리 가능이어도 지금 칸에만 한 번', (tester) async {
  final c = await pumpWithGit(tester, sessions: [session('obsa1111', workspace: 'C:/git/app-api', status: Status.ended)]);
  c.onCleanable = (_) async => ['C:/git/app-api'];
  await open(tester, 'obsa1111');
  await settle(tester);
  await tester.tap(find.byKey(const ValueKey('right-panel-refresh')));
  await settle(tester);
  expect(card('C:/git/app-api'), findsOneWidget);
  expect(find.byKey(const ValueKey('wt-sec-cleanable')), findsNothing, reason: '남는 정리 가능이 없다');
});

testWidgets('줄에는 경로 글자·배지가 없고 경로는 이름 툴팁', (tester) async {
  await pumpWithGit(tester, sessions: [session('obsa1111')]);
  await open(tester, 'obsa1111');
  await settle(tester);
  expect(find.descendant(of: card('C:/git/app-api'), matching: find.text('C:/git/app-api')), findsNothing);
  expect(find.descendant(of: card('C:/git/app-api'), matching: find.byWidgetPredicate((w) => w is Tooltip && w.message == 'C:/git/app-api')), findsOneWidget);
});
```

기존 테스트 고치기: `'서버가 준 경로의 카드에만 배지…'`는 배지 대신 "정리 가능 묶음 안에 그 줄이 있다"(`find.descendant`가 아니라 y 순서로 `wt-sec-cleanable` 아래)로 바꾸고 `rpCleanableCount(1)` 대신 정리 가능 머리줄 개수 `'1'`을 본다. `'정리 가능이 없으면 배지도 [모두 정리]도 없다'`는 `wt-sec-cleanable`이 없는지로. `'넓은 창: …브랜치 순'`의 순서 기대는 그대로 맞아야 한다(셋 다 작업 중 묶음).

- [ ] **Step 3: 실패 확인** — `flutter test test/ui/right_panel_test.dart` → 새 테스트가 `wt-now` 등을 못 찾아 FAIL.

- [ ] **Step 4: 구현** — `_body`에서 `_trees(pr)`를 셋으로 나눈다: `now`(`widget.session?.workspace`와 `pathKey`가 같은 것), `cleanable`(나머지 중 `_cleanables[pr.id]`에 든 것), `active`(나머지). 순서 안의 정렬은 `_trees` 그대로. 지금 칸은 accent 테두리(`p.accent` 알파 0.35) + 옅은 accent 바탕, 위에 `rpNow` 라벨(10.5, accent). 묶음 머리줄은 `rpActive`/`rpCleanable` + 개수(`muted`) — 정리 가능 머리줄은 `Tooltip(rpCleanableTip)`이고 오른쪽 끝에 `wt-cleanup-all` 글자 버튼(`PwButton` 대신 링크 모양 글자, 기존 `_cleanupAll`). `dim`이면 이름을 `muted`. `_top`에서 정리 가능 합계 줄은 한 프로젝트 보기에서는 빼고(Task 4에서 모든 프로젝트 보기용으로 남긴다), 오류·결과 한 줄은 그대로. 카드 `Container` 테두리·바탕·경로 `Text`·배지를 없애고 줄 바탕은 투명(마우스 올림은 Task 2). 이 Task에서는 아이콘을 지금처럼 늘 보인다.

- [ ] **Step 5: 통과 확인** — `flutter analyze`(No issues) · `flutter test`(All tests passed).

- [ ] **Step 6: 커밋** — `feat(app): worktree 탭을 지금·작업 중·정리 가능 줄 목록으로` (DESIGN.md는 먼저 `docs: …` 커밋으로 따로).

### Task 2: 아이콘은 마우스를 올렸거나 포커스가 있을 때만

**Files:**
- Modify: `app/lib/ui/right_panel.dart` (`_WorktreeRow`)
- Test: `app/test/ui/right_panel_test.dart`

**Interfaces:**
- Consumes: Task 1 `_WorktreeRow`.
- 기존 테스트의 `startIn(...)`/`cleanupOf(...)` 누르기 앞에 `await hover(tester, card(path));`를 넣는다(헬퍼 `hover`는 이미 있다).

- [ ] **Step 1: 실패하는 테스트**

```dart
testWidgets('줄 아이콘은 마우스를 올렸을 때만. 세션이 없으면 그 자리에 "세션 없음"', (tester) async {
  await pumpWithGit(tester, sessions: [session('obsa1111')]);
  await open(tester, 'obsa1111');
  await settle(tester);
  expect(startIn('C:/git/app-api'), findsNothing);
  expect(find.descendant(of: card('C:/git/app-api'), matching: find.text(ko.rpNoSession)), findsOneWidget);
  await hover(tester, card('C:/git/app-api'));
  expect(startIn('C:/git/app-api'), findsOneWidget);
  expect(find.byKey(ValueKey('wt-cleanup-${pathKey('C:/git/app-api')}')), findsOneWidget);
  expect(find.descendant(of: card('C:/git/app-api'), matching: find.text(ko.rpNoSession)), findsNothing);
  expect(startIn('C:/git/app-login'), findsNothing, reason: '다른 줄은 그대로 숨김');
});

testWidgets('키보드: 줄 안에 포커스가 있으면 아이콘이 보인다', (tester) async {
  await pumpWithGit(tester, sessions: [session('obsa1111')]);
  await open(tester, 'obsa1111');
  await settle(tester);
  // Tab을 눌러 app-api 줄의 포커스 대상에 닿을 때까지(최대 40번)
  for (var i = 0; i < 40 && startIn('C:/git/app-api').evaluate().isEmpty; i++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
  }
  expect(startIn('C:/git/app-api'), findsOneWidget);
});

testWidgets('정리 중이면 마우스를 떼도 도는 표시가 보인다', (tester) async {
  final c = await pumpWithGit(tester, sessions: [session('obsa1111')]);
  final done = Completer<WorktreeRemoved>();
  c.onRemove = (_) => done.future;
  await open(tester, 'obsa1111');
  await settle(tester);
  await hover(tester, card('C:/git/app-api'));
  await tester.tap(find.byKey(ValueKey('wt-cleanup-${pathKey('C:/git/app-api')}')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('confirm-ok')));
  await tester.pump();
  await hover(tester, find.byKey(const ValueKey('right-panel-refresh')));
  expect(find.descendant(of: card('C:/git/app-api'), matching: find.byType(RunSpinner)), findsOneWidget);
  done.complete(const WorktreeRemoved(branch: 'feat/api', branchDeleted: true));
  await tester.pumpAndSettle();
});
```

(`LogicalKeyboardKey`는 `package:flutter/services.dart`, `Completer`는 `dart:async` import를 테스트 파일에 더한다. `RunSpinner`가 `common.dart`에 있으면 그 import도.)

- [ ] **Step 2: 실패 확인** — 위 세 테스트 FAIL.
- [ ] **Step 3: 구현** — `_WorktreeRow` state에 `bool _hover`, `bool _focus`. 줄 전체를 `MouseRegion(onEnter/onExit)` + `FocusableActionDetector(onShowFocusHighlight 또는 onFocusChange, descendants 포함)`로 감싼다. `show = _hover || _focus`. `show`일 때만 [▶](끝나지 않은 세션이 없을 때)·[🗑](`ops`일 때) `PwIconButton`. `busy`면 `show`와 상관없이 `RunSpinner`. 세션이 없고 `!show`면 오른쪽에 `rpNoSession`(11, `faint`). 마우스를 올리면 줄 바탕 `p.hover`(`HoverSurface`가 이미 하면 그걸 쓴다). [▶]는 이제 줄 첫 줄의 아이콘이라 지금의 아래쪽 [여기서 세션 시작] 버튼은 없앤다(툴팁 `rpStartHere`, 키 `wt-start-<k>` 그대로).
- [ ] **Step 4: 기존 테스트 고치기** — `startIn`·`cleanupOf`를 누르거나 `findsOneWidget`으로 보는 테스트마다 앞에 `hover`. `'정렬: 정리 아이콘은 … 카드 오른쪽 끝'`은 두 줄을 차례로 `hover`해서 각각 `right`를 잰다.
- [ ] **Step 5: 통과 확인** — `flutter analyze` · `flutter test`.
- [ ] **Step 6: 커밋** — `feat(app): worktree 줄 아이콘은 마우스를 올렸을 때만`

### Task 3: worktree 줄 오른쪽 클릭 메뉴와 탐색기에서 열기

**Files:**
- Modify: `app/lib/ui/right_panel.dart`
- Modify: i18n 셋
- Test: `app/test/ui/right_panel_test.dart`

**Interfaces:**
- Produces: `Future<void> Function(String path) openInExplorer` (right_panel.dart 최상위 변수, 테스트가 바꿔 끼운다). 기본 구현: Windows가 아니면 아무것도 안 함, Windows면 `Process.start('explorer.exe', [path], mode: ProcessStartMode.detached)`. `jira_view.dart`의 `openInBrowser`와 같은 모양.
- 새 문구: `rpOpenExplorer`(ko "탐색기에서 열기", en "Open in Explorer"), `rpExplorerFailed(String e)`(ko "탐색기를 열지 못했습니다: $e", en "Couldn't open Explorer: $e").
- 메뉴: develop에 `app/lib/ui/context_menu.dart`(pitwall-35)가 있으면 그 위젯을 쓴다. 없으면 `_SessionRow`처럼 `MenuAnchor` + `pwMenuStyle` + `pwMenuItemStyle` + `GestureDetector(onSecondaryTapUp)`.

- [ ] **Step 1: 실패하는 테스트** (`group('worktree 줄 오른쪽 클릭 메뉴')`)

```dart
Finder item(String text) => find.widgetWithText(MenuItemButton, text);
Future<void> rightClickRow(WidgetTester tester, String path) async {
  await tester.tap(find.descendant(of: card(path), matching: find.byIcon(Icons.call_split)).first, buttons: kSecondaryButton);
  await tester.pumpAndSettle();
}

testWidgets('시작·경로 복사·탐색기·정리. 끝나지 않은 세션이 있으면 시작은 꺼짐, detached는 정리 꺼짐', (tester) async {
  await pumpWithGit(tester, sessions: [session('obsa1111'), session('obsb2222', workspace: 'C:/git/app-login')]);
  await open(tester, 'obsa1111');
  await settle(tester);
  await rightClickRow(tester, 'C:/git/app-login');
  for (final t in [ko.rpStartHere, ko.tabCopyPath, ko.rpOpenExplorer, ko.rpCleanup]) {
    expect(item(t), findsOneWidget);
  }
  expect(tester.widget<MenuItemButton>(item(ko.rpStartHere)).onPressed, isNull);
  await tester.tapAt(Offset.zero);
  await tester.pumpAndSettle();
  await tester.tap(find.descendant(of: card('C:/git/app-x'), matching: find.byIcon(Icons.commit)).first, buttons: kSecondaryButton);
  await tester.pumpAndSettle();
  expect(tester.widget<MenuItemButton>(item(ko.rpCleanup)).onPressed, isNull);
});

testWidgets('[탐색기에서 열기]는 그 경로로 한 번. 실패하면 오류 한 줄', (tester) async {
  final opened = <String>[];
  final old = openInExplorer;
  addTearDown(() => openInExplorer = old);
  openInExplorer = (p) async => opened.add(p);
  await pumpWithGit(tester, sessions: [session('obsa1111')]);
  await open(tester, 'obsa1111');
  await settle(tester);
  await rightClickRow(tester, 'C:/git/app-api');
  await tester.tap(item(ko.rpOpenExplorer));
  await tester.pumpAndSettle();
  expect(opened, ['C:/git/app-api']);

  openInExplorer = (_) => Future.error(Exception('boom'));
  await rightClickRow(tester, 'C:/git/app-api');
  await tester.tap(item(ko.rpOpenExplorer));
  await tester.pumpAndSettle();
  expect(find.textContaining(ko.rpExplorerFailed('')), findsOneWidget);
});

testWidgets('메뉴 [정리]는 아이콘과 같은 확인 창을 거친다', (tester) async {
  final c = await pumpWithGit(tester, sessions: [session('obsa1111')]);
  await open(tester, 'obsa1111');
  await settle(tester);
  await rightClickRow(tester, 'C:/git/app-api');
  await tester.tap(item(ko.rpCleanup));
  await tester.pumpAndSettle();
  expect(find.text(ko.rpCleanupConfirm('C:/git/app-api')), findsOneWidget);
  await tester.tap(find.text(ko.permCancel));
  await tester.pumpAndSettle();
  expect(c.worktreeOps, isEmpty);
});
```

- [ ] **Step 2: 실패 확인.**
- [ ] **Step 3: 구현** — `_WorktreeRow`의 첫 줄(아이콘+이름)에 오른쪽 클릭 메뉴. 세션 줄은 자기 메뉴를 그대로 가진다(세션 줄 위 오른쪽 클릭은 세션 메뉴). 항목: [여기서 세션 시작](`onStart`, 끝나지 않은 세션이 있거나 `starting`이면 null) / [경로 복사](`Clipboard`) / [탐색기에서 열기] / `Divider(height: 9)` / [정리](danger 스타일, `ops && !busy`일 때만, `onCleanup`). 탐색기 실패는 `onError(L.rpExplorerFailed('$e'))` → 패널 state가 `_opMessage`·`_opFailed = true`로 한 줄.
- [ ] **Step 4: 통과 확인** — `flutter analyze` · `flutter test`.
- [ ] **Step 5: 커밋** — `feat(app): worktree 줄 오른쪽 클릭 메뉴와 탐색기에서 열기`

### Task 4: 머리줄 [+]와 모든 프로젝트 보기

**Files:**
- Modify: `app/lib/ui/right_panel.dart` (`build` 머리줄, `_top`, `_allBody`)
- Test: `app/test/ui/right_panel_test.dart`

**Interfaces:**
- Key: [+]는 기존 키 `right-panel-new-worktree` 그대로(아이콘 `Icons.add`, 툴팁 `L.rpNewWorktree`). [worktree] 탭이거나 보드일 때만 보인다.

- [ ] **Step 1: 실패하는 테스트**

```dart
testWidgets('[+]는 머리줄에 있고 [worktree] 탭에서만. 누르면 그 프로젝트 새 세션 창', (tester) async {
  await pumpWithGit(tester, sessions: [session('obsa1111')]);
  await open(tester, 'obsa1111');
  await settle(tester);
  final plus = find.byKey(const ValueKey('right-panel-new-worktree'));
  expect(tester.getTopLeft(plus).dy, lessThan(tester.getTopLeft(find.byKey(const ValueKey('right-panel-refresh'))).dy + 4));
  await tester.tap(plus);
  await settle(tester);
  expect(find.text(ko.newTitle), findsOneWidget);
});

testWidgets('[파일] 탭에서는 [+]가 없다', (tester) async {
  await pumpWithGit(tester, sessions: [session('obsa1111')], tab: RightPanelTab.files);
  await open(tester, 'obsa1111');
  await settle(tester);
  expect(find.byKey(const ValueKey('right-panel-new-worktree')), findsNothing);
});
```

`group('보드의 worktree 패널')`에:

```dart
testWidgets('모든 프로젝트: 지금 칸 없음, 묶음 안에서 정리 가능이 맨 아래, 윗줄에 합계와 [모두 정리]', (tester) async {
  final c = await pumpWithGit(tester, sessions: [session('a1')], keepBoardGit: true);
  c.onGit = (id) async => id == 'p1'
      ? trees(const [Worktree(path: 'C:/git/app', branch: 'main'), Worktree(path: 'C:/git/app-a', branch: 'a'), Worktree(path: 'C:/git/app-b', branch: 'b')])
      : webTrees;
  c.onCleanable = (id) async => id == 'p1' ? ['C:/git/app-a'] : <String>[];
  await tester.tap(find.byKey(const ValueKey('right-panel-refresh')));
  await settle(tester);
  expect(find.byKey(const ValueKey('wt-now')), findsNothing);
  expect(tester.getTopLeft(card('C:/git/app-b')).dy, lessThan(tester.getTopLeft(card('C:/git/app-a')).dy));
  expect(find.text(ko.rpCleanableCount(1)), findsOneWidget);
  expect(find.byKey(const ValueKey('wt-cleanup-all')), findsOneWidget);
});
```

기존 `'[새 worktree…]는 그 프로젝트를 고른 새 세션 창을 연다'`는 위 [+] 테스트로 바꾼다.

- [ ] **Step 2: 실패 확인.**
- [ ] **Step 3: 구현** — 머리줄: `_onWorktrees && _key != null`이면 [새로고침] 앞에 `PwIconButton(key: right-panel-new-worktree, icon: Icons.add, tooltip: L.rpNewWorktree, onPressed: () => showNewSessionDialog(context, c, projectId: widget.allProjects ? null : widget.projectId))`. `_top`의 `PwButton`은 없앤다. `_allBody`: 묶음 안 순서를 "정리 가능 아님 → 정리 가능(`dim`)"으로(각각 `_trees` 순서), 하위 머리줄 없음. `_top`의 "`rpCleanableCount` + [모두 정리]" 줄은 `widget.allProjects`일 때만 남긴다(키 `wt-cleanup-all`). 한 프로젝트 보기에서는 Task 1의 정리 가능 머리줄 글자 버튼이 같은 키를 쓴다(둘이 동시에 나오지 않는다).
- [ ] **Step 4: 통과 확인** — `flutter analyze` · `flutter test`. 언어·테마별 `'넘치지 않는다'` 테스트가 통과해야 한다.
- [ ] **Step 5: 커밋** — `feat(app): worktree 패널 [새 worktree]를 머리줄 [+]로, 모든 프로젝트 보기 순서`

### 마무리

- [ ] 쓰지 않게 된 i18n 키(`rpCleanableCount`를 아직 쓰는지, 배지 관련 키)를 `unused_keys_test`로 확인하고 지운다.
- [ ] 파일 머리 주석(`right_panel.dart` 1~6행)에 "줄 목록(A안), 목업 worktree-panel-refresh.html"을 적는다.
- [ ] 앱을 띄워(explorer.exe로, 메모리 "Launch pitwall from clean env") worktree 4개 이상, 오른쪽 클릭, 탐색기 열기를 본다.
- [ ] PR → `develop`. 구현은 PR #176(`fix/app-stability-perf`, `_load`·`_onBoard`·필드 변경, 새 `app/lib/state/worktree_reload.dart`)이 develop에 들어간 뒤 그 위로 rebase해서 시작한다.
