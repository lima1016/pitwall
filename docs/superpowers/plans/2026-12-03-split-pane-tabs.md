# 칸마다 탭 줄(orca 방식) 분할 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 크게 보기의 공용 탭 줄을 없애고, 칸마다 탭 줄을 둔다. 탭을 칸 가장자리로 끌면 그쪽으로 나뉜다. 칸 수 제한은 없고, 배치는 프로젝트마다 저장·복원한다.

**Architecture:**
- `SplitLayout`(순수 상태)를 "칸 = 탭 목록" 모델로 바꾼다.
- `BoardController`는 프로젝트마다 배치를 하나씩 기억하고, 세션 목록이 바뀔 때 탭을 붙이거나 뺀다.
- 화면(`focus_screen.dart`)은 칸마다 탭 줄과 본문(활성 탭 터미널)을 그린다.
- 저장은 `SplitLayoutsStore` 인터페이스를 거친다(`JiraViewsStore`와 같은 방식). `SettingsStore`가 이것을 구현해 `app_settings.json` `split_layouts`에 쓴다.

**Tech Stack:** Flutter(Windows), `material_ui`, flutter_test.

**Spec:** `docs/superpowers/specs/2026-12-03-split-pane-tabs-design.md`

## Global Constraints
- **앱 단축키:** 만들지 않는다. 키는 모두 Claude Code로 간다.
- **권한 응답:** 자동으로 보내지 않는다.
- **저장 내용:** `split_layouts`에는 세션 key와 칸 구조만 넣는다. 이름·프롬프트·경로는 넣지 않는다.
- **칸 최소 크기:** `paneMinWidth = 240`, `paneMinHeight = 140`. 칸 수 상수는 없다.
- **끌기 가장자리 판정:** `_dropEdgeFraction = 0.25` 그대로 쓴다.
- **화면 문구:** 짧게 쓴다(설명문 금지). ko/en 둘 다 넣는다.
- **검증:** `app/`에서 `flutter analyze`(경고 0)와 `flutter test`가 통과해야 한다. `dart format`은 쓰지 않고 손으로 맞춘다.
- **커밋:** Conventional Commits, 끝에 `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus
1. **owned id 교체 틈:** 첫 hook에서 removed 다음에 upserted가 온다. 이때 탭이 빠졌다 다시 붙으면 칸이 닫혔다 생긴다. `ownedSwapGrace` 동안은 `remove`하지 않는다(Task 2 테스트).
2. **복원한 배치에 이미 없는 세션:** 그 탭은 빠지고 빈 칸은 접혀야 한다. 다 빠지면 한 칸으로 시작한다(Task 1 `prune`, Task 2 테스트).
3. **나눌 공간이 없는 작은 칸:** 가장자리 표시와 메뉴가 꺼져야 하고, 놓아도 아무 일이 없어야 한다(Task 3 테스트).
4. **[+]를 누른 뒤 다른 칸을 활성으로 바꿈:** 새 세션은 [+]를 누른 칸에 들어가야 한다(Task 2 테스트).
5. **observed 탭을 닫은 뒤 그 세션이 다시 갱신됨:** 새로 생긴 세션처럼 다시 붙으면 안 된다. 닫은 탭은 `openSession`으로만 돌아온다(Task 2 테스트).

---

### Task 1: `SplitLayout`을 칸·탭 모델로

**Files:**
- Modify: `app/lib/state/split_layout.dart` (전체 재작성)
- Test: `app/test/state/split_layout_test.dart` (재작성)

**Interfaces:**
- Produces:
  - `SplitNode`/`SplitLeaf(id)`/`SplitBranch(axis, first, second, ratio)`, `clampRatio`, `DropEdge`: 그대로 둔다.
  - `SplitLayout({String? projectId, Iterable<String> tabs = const []})`: 칸 하나. 탭이 비어 있어도 된다(복원 실패 대비).
  - 읽기:
    - `List<int> paneIds`, `int activeId`, `bool isSplit`.
    - `List<String> tabsOf(int pane)`, `String? activeTabOf(int pane)`, `int? paneOf(String key)`.
    - `String? get activeKey`: 활성 칸의 활성 탭.
  - 쓰기:
    - `void add(String key, {int? pane})`
    - `void show(String key)`
    - `void activate(int pane)`
    - `void moveTo(String key, int pane, {int? index})`
    - `int? splitWith(String key, int target, DropEdge edge)`
    - `bool remove(String key)`
    - `void reorder(int pane, int from, int to)`
    - `void prune(bool Function(String key) alive)`
    - `void setRatio(SplitBranch b, double r)`
  - `bool isNoOpDrop(String key, int target, DropEdge edge)`: 되돌리기 막기 판정.
  - `Map<String, Object?> toJson()`, `static SplitLayout? fromJson(Object? json, {String? projectId})`.
  - 제거: `maxPanes`, `canSplit`, `split(axis)`, `assign`, `keyOf`, `projectOf`, `close`, `dropAt`, 고르기 칸.

- [ ] **Step 1: 실패하는 테스트를 쓴다.** 테스트 이름과 단언:
  - `add appends to active pane and ignores duplicates`
    - `SplitLayout(tabs: ['a'])..add('b')..add('a')` 다음 `tabsOf(activeId)`가 `['a','b']`, 활성 탭은 `'a'`.
  - `show activates the pane and tab holding key`
  - `show adds unknown key to active pane and activates it`
  - `splitWith right makes new pane after target with only key`
    - `['a','b']`에서 `splitWith('b', p, DropEdge.right)` 다음:
    - `paneIds.length == 2`, `tabsOf(paneIds[1]) == ['b']`, `activeKey == 'b'`, root는 horizontal 묶음.
  - `splitWith left/top put new pane first; top/bottom are vertical`
  - `four and five panes are possible`
    - 탭 5개에서 4번 `splitWith` 하면 `paneIds.length == 5`.
  - `moving the last tab out closes the pane and sibling fills`
    - 3칸 `[a]|[b]|[c]`에서 `moveTo('a', paneOf('c')!)` 다음 `paneIds.length == 2`.
    - 남은 칸 배치 순서는 유지된다.
  - `active pane falls to sibling first leaf when it closes`
  - `next active tab after remove comes from recent order`
    - 탭 a, b, c를 a → c → b 순서로 보여 준 뒤 `remove('b')` 하면 활성 탭은 `'c'`.
  - `remove of last tab in last pane leaves an empty single pane and returns true`
    - 반환값은 "배치가 비었다"를 뜻한다.
  - `reorder moves within pane`
  - `isNoOpDrop`:
    - 탭 1개 칸에서 자기 칸 가장자리는 true.
    - 맞닿은 형제 칸의 붙은 쪽 가장자리는 true.
    - 탭 2개 칸 자기 가장자리는 false.
    - 다른 칸 가운데는 false.
  - `prune drops dead keys and collapses empty panes`
  - `json round trip keeps tree, ratios, tabs, actives`
  - `fromJson returns null for garbage, missing panes, duplicate keys`
    - 예: `'x'`, `{}`, 두 칸에 같은 key, `pane` 번호가 범위 밖.

- [ ] **Step 2: 테스트가 실패하는지 확인한다.**
  - Run: `flutter test test/state/split_layout_test.dart` (`app/`에서)
  - Expected: 컴파일 오류 또는 FAIL.

- [ ] **Step 3: 구현한다.**
  - 칸 정보는 `_Pane { List<String> tabs; String? active; List<String> recent; }`.
  - 칸을 지우는 경로는 `_dropPane(id)` 하나로 둔다. 지금 `close`의 형제 채우기 로직을 그대로 옮긴다.
  - 빈 칸이 생기면 바로 `_dropPane`을 부른다. 단, 칸이 하나뿐이면 지우지 않고 빈 채로 둔다.
  - JSON 모양은 spec과 같다.
    - `tree`: `{"pane": i}` 또는 `{"axis": "h"|"v", "ratio": r, "first": …, "second": …}`.
    - `panes[i] = {"tabs": [...], "active": k}`, `active_pane = i`.
    - `fromJson`이 칸 id를 새로 매긴다.
  - 나머지 연산은 알릴 일이 생길 때마다 `notifyListeners()`를 한 번 부른다.

- [ ] **Step 4: 테스트가 통과하는지 확인한다.**
  - Run: `flutter test test/state/split_layout_test.dart`
  - Expected: PASS.
  - 다른 파일은 아직 컴파일되지 않아도 된다. Task 2·3이 고친다.

- [ ] **Step 5: 커밋한다(Task 2·3과 함께).** 모델만으로는 앱 빌드가 깨지므로 Task 3 끝에서 한 번에 커밋한다.

### Task 2: 컨트롤러: 프로젝트별 배치, 탭 들어오고 나가기, 저장

**Files:**
- Modify: `app/lib/state/board_controller.dart`
  - 174–309: split, openSession, openInPane, dropTab, closePane, 탭 닫기.
  - 470 근처: `closeSession`.
  - 850 근처: `dismissSession`.
  - 1118–1183: `createSession`, `quickStart`, `_sessionCreated`.
  - 세션 목록이 바뀌는 곳.
- Modify: `app/lib/state/jira_workspace.dart` 근처의 store 인터페이스 방식을 따라 `app/lib/state/split_layout.dart`에 `SplitLayoutsStore`를 둔다.
- Modify: `app/lib/settings/app_settings.dart`: `SettingsStore implements SplitLayoutsStore`, 파일 머리 주석에 필드를 추가한다.
- Modify: `app/lib/main.dart`: `..splitStore = settings`.
- Test:
  - `app/test/state/focus_split_state_test.dart` (재작성)
  - `app/test/state/open_project_test.dart`, `view_nav_test.dart`, `project_actions_test.dart`에서 깨지는 부분.
  - `app/test/settings/` 아래 저장 테스트. 있는 settings 테스트 파일에 추가한다.

**Interfaces:**
- Consumes: Task 1의 `SplitLayout` API.
- Produces:
  - `abstract interface class SplitLayoutsStore { Map<String, Object?> loadSplitLayouts(); Future<void> saveSplitLayouts(Map<String, Object?> byProject); }`
    - 키는 프로젝트 id, 미분류는 `"_"`.
  - `BoardController`:
    - `SplitLayoutsStore? splitStore`.
    - `SplitLayout? get split`: 크게 보기 중인 프로젝트의 배치.
    - `void openSession(Session s)`
    - `void openInPane(int pane, Session s)`
    - `void dropTab(int pane, Session s, DropEdge edge)`
    - `void moveTab(Session s, int pane, {int? index})`
    - `void leaveTab(String key)`
    - `void hideTab(String key)`
    - `Future<void> quickStartInPane(ProjectSummary p, int pane)`
  - 제거: `closePane`, `focusTabs`(화면이 `split.tabsOf`를 쓴다), `_parkedSplits`, `_dropSplits`.
  - `focusKey`는 늘 `split.activeKey`와 같게 맞춘다.

- [ ] **Step 1: 실패하는 테스트를 쓴다** (`focus_split_state_test.dart`). 이름과 단언:
  - `opening a session starts a single pane with all project sessions as tabs`
    - 같은 프로젝트 세션 3개 중 하나를 `openSession` 하면 `tabsOf(activeId)`는 3개이고 보드 순서다. `activeKey`는 연 세션이다.
  - `a new session of the project is appended to the active pane without activating`
    - `debugApply`로 upsert하면 탭이 붙고 `focusKey`는 그대로다.
  - `quickStartInPane puts the created session in that pane even if another pane became active`
  - `session removed from board removes its tab; empty pane closes`
  - `owned id swap within grace keeps the tab`
    - removed 다음 1.5초 안에 upsert가 오면 칸 수와 탭이 그대로다.
    - 화면이 아니라 컨트롤러가 처리하도록 `ownedSwapGrace`를 컨트롤러로 옮긴다.
  - `hidden observed tab is not re-added by updates, openSession brings it back to active pane`
  - `leaving to board and coming back keeps the layout`
    - `closeSession()` 다음 다시 `openSession` 해도 `paneIds.length`가 같다.
  - `switching projects keeps each project's layout`
  - `layouts are saved (debounced) and restored on next open, dropping dead keys`
    - 가짜 store로 확인한다. `fakeAsync`로 300ms 지연 후 한 번 저장되는지 본다.
    - 새 컨트롤러에서 같은 프로젝트를 열면 트리가 같고, 없는 key는 빠져 있다.
  - `removing a project forgets its layout`
  - `dismissSession removes the tab instead of closing focus when split`

- [ ] **Step 2: 실패하는지 확인한다.**
  - Run: `flutter test test/state/focus_split_state_test.dart`
  - Expected: FAIL.

- [ ] **Step 3: 구현한다.**
  - **배치 보관:** `_layouts = <String?, SplitLayout>{}`에 프로젝트마다 하나씩 둔다. 처음 열 때 store에서 `fromJson` 후 `prune(board.byKey != null)`, 실패하면 새 배치.
  - **보드 동기화:** `board`가 바뀌는 곳(기존 `_notify` 전 세션 반영 지점)에서 `_syncLayouts()`를 부른다.
    - 열려 있는 배치 각각에 같은 프로젝트의 새 세션을 `add` 한다. 숨긴 탭(`_closedTabs`)은 제외한다.
    - 목록에서 사라진 key는 `remove` 한다. 단 owned는 grace 타이머가 지난 뒤에 뺀다.
  - **지금 세션 맞추기:** 배치가 바뀔 때 `focusKey`를 `activeKey`에 맞춘다. 활성 칸이 비면 크게 보기를 닫는다.
  - **저장:** 저장 지연은 300ms. `Timer` 하나로 모아서 `saveSplitLayouts`를 부른다.
  - **새 세션의 칸:** `createSession(..., intoPane)`의 경로는 그대로 쓰고, `quickStartInPane`이 `intoPane`을 넘긴다.
  - **프로젝트 삭제:** `removeProject` 성공 시 `_layouts.remove(id)` 하고 저장한다.

- [ ] **Step 4: 저장 왕복 테스트를 쓰고 `SettingsStore`를 구현한다.**
  - 기존 settings 테스트처럼 임시 디렉터리를 쓴다.
  - `saveSplitLayouts` 뒤 `loadSplitLayouts`가 같은 맵을 돌려주고, 다른 필드(`theme`)는 그대로인지 본다.
  - 깨진 값은 `{}`로 읽힌다.

- [ ] **Step 5: 상태 테스트가 통과하는지 확인한다.**
  - Run: `flutter test test/state`
  - Expected: PASS. 고칠 테스트가 이 Task 범위의 파일 밖이면 Task 3에서 함께 고친다.

### Task 3: 화면: 칸마다 탭 줄, 끌어 놓기, 메뉴, 바로 종료

**Files:**
- Modify: `app/lib/ui/focus_screen.dart`
  - 제거: `_FocusTabs`, `_PaneHeader`, `_PanePicker`, `_PickRow`, 칸 `onClose`.
  - 추가: `_PaneTabs`. 기존 `_Tab`·`_SlopDraggable`·`_DragChip`은 재사용한다.
  - 고침: `_PaneDropTarget`, `SplitPaneView`, `closeFocusTab`, `_syncNow`. 그레이스 처리는 컨트롤러로 옮겨 지운다.
- Modify: `app/lib/i18n/strings.dart`, `ko.dart`, `en.dart`
  - 추가: `moveToSplit`("분할로 옮기기" / "Move to split"), `splitLeft`("왼쪽" / "Left"), `splitUp`("위" / "Up").
  - 기존 `splitRight`·`splitDown`은 "오른쪽"/"아래"로 바꾼다.
  - 제거: `splitMax`.
- Test:
  - `app/test/ui/focus_split_test.dart` (재작성)
  - `prune_test.dart`, `after_answer_test.dart`, `unseen_done_test.dart`, `keyboard_access_test.dart`, `jira_session_tab_test.dart` 등에서 공용 탭 줄을 찾던 부분.

**Interfaces:**
- Consumes: Task 2의 컨트롤러 API, Task 1의 `isNoOpDrop`, `tabsOf`, `activeTabOf`.
- Produces: 위젯 key
  - `ValueKey('pane-tabs-$paneId')`: 칸 탭 줄.
  - `ValueKey('pane-new-$paneId')`: 칸 [+].
  - 탭 key는 `ValueKey('focus-tab-${s.key}')`. 기존 테스트가 쓰던 key가 있으면 그것을 유지한다.

- [ ] **Step 1: 실패하는 위젯 테스트를 쓴다** (`focus_split_test.dart`). 이름과 단언:
  - `no shared tab strip; each pane has its own tabs`
    - 2칸이면 `pane-tabs-*`가 2개이고, 각 칸 탭은 그 칸 세션만이다.
  - `move-to-split menu hidden when pane has one tab`
  - `move-to-split right on a 2-tab pane makes two panes`
    - 막 만든 세션과 기존 세션 2개인 프로젝트로 확인한다.
  - `split to five panes by menu`
    - 창 2400×1400, 세션 5개에서 메뉴로 4번 나누면 칸 5개.
  - `edges are refused when the pane is too small`
    - 칸 폭 < 2×240+8이면 left/right 표시가 없고, 놓아도 칸 수가 그대로다.
  - `dragging a tab onto another pane's tab strip moves it there`
  - `dragging the only tab of a pane to its own edge does nothing`
  - `tab close stops an owned session without a confirm dialog`
    - 가짜 api의 stop 호출이 1회, `AlertDialog` 없음.
  - `inactive pane is dimmed (opacity 0.95), active is not`
  - `after-answer chip sits on the active pane's tab strip`
  - `pane [+] quick-starts into that pane`

- [ ] **Step 2: 실패하는지 확인한다.**
  - Run: `flutter test test/ui/focus_split_test.dart`
  - Expected: FAIL.

- [ ] **Step 3: 화면을 구현한다.**
  - **칸:**
    - `SplitPaneView` = `Column[_PaneTabs, Expanded(FocusView of activeTab)]`.
    - 비활성 칸은 `Opacity(0.95)`. 활성 칸 탭 밑줄만 `p.accent`, 비활성 칸은 `p.line`.
    - 분할 중 테두리는 지금 규칙을 유지하되 활성 강조색은 뺀다.
  - **놓기:**
    - `_PaneTabs` 영역은 `DragTarget`이다. 포인터 x로 끼울 자리를 계산해 `c.moveTab(s, pane, index:)`를 부른다. 같은 칸이면 `reorder`.
    - 본문은 `_PaneDropTarget`이다.
      - 칸 크기 < 2×min+divider이면 그 축의 가장자리를 끈다. `dropEdgeAt`에 `allowH`/`allowV`를 받는다.
      - `isNoOpDrop`이면 표시하지 않고 거부한다.
  - **메뉴:** `_Tab` 메뉴는 "분할로 옮기기" 하위 메뉴(`SubmenuButton`)에 오른쪽/왼쪽/아래/위를 둔다.
    - 탭 1개 칸이면 하위 메뉴를 숨긴다. 공간이 없는 방향은 끈다.
    - 누르면 `c.dropTab(paneOf(s), s, edge)`.
  - **닫기:**
    - `closeFocusTab`: owned 살아 있음은 `c.stopSession(s)`를 바로 부른다. 확인창(`confirmStopSession`)을 거치지 않는다.
    - 성공하면 탭 제거는 목록 갱신이 한다. 나머지 분기는 그대로 둔다.
  - **[답한 뒤] 칩, 아래 정보 줄, 오른쪽 패널:** 칩은 활성 칸 `_PaneTabs`에 둔다. 정보 줄과 오른쪽 패널은 `c.focused`(=`activeKey`)를 쓴다. 지금과 같다.

- [ ] **Step 4: 전체 테스트와 분석을 돌린다.**
  - Run: `flutter analyze` → `No issues found!`
  - Run: `flutter test` → `All tests passed!`
  - 깨진 다른 위젯 테스트는 공용 탭 줄 대신 칸 탭 줄을 찾도록 고친다.

- [ ] **Step 5: 커밋한다.**
  ```bash
  git add app/lib app/test
  git commit -m "feat(app): 크게 보기 분할을 칸마다 탭 줄로 바꾼다 (orca 방식)"
  ```

### Task 4: 설계 문서

**Files:**
- Modify: `docs/DESIGN.md`
  - 8.1 "분할 화면" 절(~800–851), 크게 보기 탭 줄 문단(764), 탭 닫기 문단.
  - 13장: 2026-11-30 분할 행 바로 아래에 한 줄.
- 함께 커밋: `docs/superpowers/specs/…`, `docs/superpowers/plans/…`

- [ ] **Step 1: 고쳐 쓴다.**
  - 대상: 공용 탭 줄, 고르기 칸, 4칸 제한, 보드로 나가면 버림, 칸 머리줄, owned 중지 확인창.
  - 결정 기록: `| 2026-12-03 | 크게 보기 분할을 orca 방식으로: 칸마다 탭 줄, 공용 탭 줄·칸 머리줄·고르기 칸 없음, 칸 수 제한 없음(최소 크기만), 배치는 프로젝트마다 app_settings.json에 저장·복원, 탭 ×는 확인 없이 중지 | 사용자 요청 "orca랑 split 기능 똑같이". 칸 하나=세션 하나 구조라 4칸이 3칸이 되고 세션 하나뿐인 프로젝트는 못 나눴다 |`
  - `app_settings.json` 필드 목록에 `split_layouts`를 추가한다.

- [ ] **Step 2: 커밋한다.**
  ```bash
  git add docs
  git commit -m "docs: 분할 화면을 칸마다 탭 줄 모델로 고친다"
  ```

### Task 5: 실제 앱 확인과 PR

- [ ] **Step 1: 확인용 빌드를 띄운다.** `flutter build windows --release`로 빌드하고 explorer.exe로 띄운다. 세션은 사용자 세션을 건드리지 않는 분리 환경(`APPDATA`·`PITWALL_HOME` 별도)에서 만든다.
- [ ] **Step 2: 화면에서 확인한다.**
  - 한 칸 탭 줄.
  - 메뉴로 오른쪽 나누기, 끌어서 아래 나누기.
  - 5칸 만들기.
  - 탭을 다른 칸 탭 줄로 옮기기.
  - 마지막 탭을 옮겨 칸 접기.
  - 보드 왕복 후 유지.
  - 앱 재시작 후 복원.
  - 탭 × 바로 중지.
- [ ] **Step 3: PR을 낸다.** push 후 `gh pr create --base develop`. 본문 끝에 `🤖 Generated with [Claude Code](https://claude.com/claude-code)`.
