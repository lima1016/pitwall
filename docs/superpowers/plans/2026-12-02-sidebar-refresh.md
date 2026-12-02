# 사이드바 개편 (B안) 구현 계획

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 앱 왼쪽 사이드바를 B안(프로젝트 색 아이콘 + 색 트리선 + 구분선, 인박스는 프로젝트 아래)으로 바꾸고, 프로젝트 순서를 끌어서 바꿀 수 있게 한다.

**Architecture:** 앱(`app/`)만 바꾼다. 서버·API·웹은 그대로. 프로젝트 색은 id 해시로 6색 중 하나(저장 없음), 순서는 앱 설정 `project_order`에 저장하고 `SidebarTree`가 관리한다. 사이드바 위젯은 그 결과를 그리기만 한다.

**Tech Stack:** Flutter(Windows), `material_ui`, `flutter_test`.

**Spec:** 이 대화의 승인된 짧은 설계 + 목업 https://claude.ai/artifact/Phf6ethHQcNHLwBB2MthZa (B, A의 옅은 색). Task 1이 `docs/DESIGN.md` 8.1에 옮겨 적는다.

## Global Constraints

- 작업 위치: 워크트리 `C:/git/pitwall-wt-sidebar`, 브랜치 `feat/sidebar-refresh`(develop에서). PR은 `develop`으로.
- 모든 flutter 명령은 `app/`에서 (`cd app`을 따로 한 번 부른 뒤 flutter). `flutter analyze` 경고 0, `flutter test` 통과.
- 사용자 실제 설정 파일을 건드리지 않는다. 테스트는 임시 디렉터리 `SettingsStore`.
- 사용자에게 보이는 문자열은 `L.*`(ko/en/strings.dart). 새 키는 사이드바 관련 키(`projectsMore` 근처) 옆에 넣는다(다른 브랜치와 충돌 줄이기).
- DESIGN.md 13장 결정 기록 줄은 표 끝이 아니라 "사이드바 트리" 관련 줄 아래에 넣는다.
- 앱 단축키를 새로 만들지 않는다(13장 2026-12-01). 순서 바꾸기는 끌기 + [⋯] 메뉴.
- 프로젝트 색 6개 — 다크(Dracula): `#BD93F9` `#8BE9FD` `#FF79C6` `#50FA7B` `#F1FA8C` `#8197FF`; 라이트: `#6D28D9` `#0E7490` `#BE185D` `#047857` `#854D0E` `#1D4ED8`. 주황은 "대기"(`hot`) 색이라 쓰지 않는다.
- 아이콘 바탕은 그 색 알파 0.16, 글자는 그 색(A안처럼 옅게). 세션 트리선은 그 색 알파 0.45, 1.5px.

## Review Focus

1. 이름이 한글·이모지·빈 문자열인 프로젝트 → 첫 글자(grapheme) 대문자, 빈 이름은 `?`. (Task 2 테스트)
2. 저장된 순서에 없는 새 프로젝트, 등록 해제된 id → 새 것은 서버 순서대로 끝에 붙고, 없는 id는 무시. (Task 3 테스트)
3. `project_order`가 깨진 값(배열 아님, 숫자 섞임) → 빈 순서로 읽고 앱은 정상. (Task 3 테스트)
4. 맨 위 프로젝트에서 "위로 이동", 맨 아래에서 "아래로 이동" → 메뉴 항목이 없다(비활성 아님, 숨김). (Task 5 테스트)
5. 라이트 테마에서 색 글자가 옅은 바탕 위에서 안 읽힘 → 6색 모두 `panel` 대비 4.5:1 이상. (Task 2 테스트)

---

### Task 1: 설계 문서와 목업

**Files:**
- Modify: `docs/DESIGN.md` 8.1 ("사이드바 트리와 프로젝트 = 터미널" 항목 아래에 새 항목), 13장 결정 기록(사이드바 트리 관련 줄 아래)
- Create: `docs/mockups/sidebar-refresh.html` (목업 B를 정적 HTML 한 장으로, 다크 Dracula 색)

- [ ] **Step 1:** 8.1에 "**사이드바 개편 (앱, 2026-12-02, B안)**" 항목: 사용자 요청 원문("프로젝트 위치도 변경… 모양도 변경… 각 프로젝트가 구분이 잘 가게… 모던하고 심플하고 깔끔하게", "B인데 A의 색", "끌어서 순서 바꾸기"), 순서(프로젝트 [+] → 전체 세션 → 프로젝트들 → 미분류 → 기다리는 세션), 프로젝트 줄(꺾쇠 + 색 아이콘 + 이름 13.5px + 대기 배지/상태 점), 구분선, 색 트리선, 섹션 제목 `muted`, 색 규칙(Global Constraints 값), `project_order` 저장 규칙(Task 3), 끌기 손잡이와 [⋯] "위로/아래로 이동". 인박스 섹션의 예전 위치 설명이 있는 줄에는 "→ 2026-12-02: 프로젝트 아래로"를 붙인다.
- [ ] **Step 2:** 13장에 한 줄: 2026-12-02 사이드바 B안, 색은 id 해시(사용자 고르기 없음, 나중 과제), 순서는 앱 설정(서버 API 없음).
- [ ] **Step 3:** 목업 HTML 작성.
- [ ] **Step 4: Commit** — `docs(app): 사이드바 개편 B안 설계와 목업`

### Task 2: 프로젝트 색과 첫 글자

**Files:**
- Create: `app/lib/theme/project_color.dart`
- Test: `app/test/theme/project_color_test.dart`

**Interfaces:**
- Produces:
  - `int projectColorIndex(String projectId)` — FNV-1a 32비트(offset `0x811C9DC5`, prime `0x01000193`, UTF-16 code unit 단위, `& 0xFFFFFFFF`) `% 6`. Dart `hashCode`는 실행마다 같다는 보장이 없어 쓰지 않는다.
  - `Color projectColor(Palette p, String projectId)` — `p.brightness`로 다크/라이트 6색 중 고른다.
  - `String projectInitial(String name)` — `trim()` 후 첫 grapheme(`characters`) 대문자, 비면 `'?'`.

- [ ] **Step 1: 실패하는 테스트**
  - `projectColorIndex('p1') == projectColorIndex('p1')`, 결과는 `0..5`.
  - 서로 다른 id 30개(`'proj-$i'`)가 최소 4가지 색을 쓴다.
  - `projectInitial('pitwall') == 'P'`, `projectInitial('한글') == '한'`, `projectInitial('  orca') == 'O'`, `projectInitial('') == '?'`, `projectInitial('🚀app') == '🚀'`.
  - 다크 6색 각각 `Palette.dark.panel` 대비 ≥ 4.5, 라이트 6색 각각 `Palette.light.panel` 대비 ≥ 4.5 (대비 = (L1+0.05)/(L2+0.05), `computeLuminance()`).
- [ ] **Step 2:** `flutter test test/theme/project_color_test.dart` → FAIL(파일 없음)
- [ ] **Step 3:** 구현.
- [ ] **Step 4:** 같은 명령 → PASS
- [ ] **Step 5: Commit** — `feat(app): 프로젝트 색과 첫 글자`

### Task 3: 프로젝트 순서 저장

**Files:**
- Modify: `app/lib/settings/app_settings.dart` (`saveExpandedProjects` 아래), `app/lib/state/sidebar_tree.dart`
- Test: `app/test/settings/app_settings_test.dart`, `app/test/state/sidebar_tree_test.dart`(없으면 만든다)

**Interfaces:**
- Produces:
  - `List<String> SettingsStore.loadProjectOrder()` — `project_order`, 배열이 아니면 `[]`, 비어 있지 않은 문자열만, 중복은 첫 것만.
  - `Future<void> SettingsStore.saveProjectOrder(List<String> ids)` — 정렬하지 않고 그대로 저장. 다른 필드는 그대로(`_save`).
  - `List<T> SidebarTree.ordered<T>(List<T> items, String Function(T) idOf)` — 저장 순서에 있는 것 먼저(그 순서), 나머지는 들어온 순서대로 뒤에.
  - `void SidebarTree.moveProject(List<String> visibleIds, String id, int newIndex)` — `visibleIds`(지금 화면 순서)에서 `id`를 빼서 `newIndex`(뺀 뒤 기준, 0..length로 clamp)에 넣고, 그 전체 목록을 순서로 저장·notify. `id`가 없으면 아무것도 안 함.

- [ ] **Step 1: 실패하는 테스트**
  - settings: 저장 후 읽기 `['b','a']` 그대로; 다른 필드(`theme`) 보존; `"project_order": 3` → `[]`; `["a", 1, "", "a", "b"]` → `['a','b']`.
  - tree: 저장 `['c','a']`, items `a,b,c` → `c,a,b`; 저장에 없는 `z`는 무시; `moveProject(['a','b','c'], 'c', 0)` → `ordered` = `c,a,b`, `await tree.saved` 뒤 새 `SettingsStore`로 읽어도 같다; 없는 id 이동은 notify 없음.
- [ ] **Step 2:** 두 테스트 파일 실행 → FAIL
- [ ] **Step 3:** 구현 (`SidebarTree` 생성자에서 `loadProjectOrder()`, 저장은 기존 `saved` 필드에 넣는다).
- [ ] **Step 4:** PASS
- [ ] **Step 5: Commit** — `feat(app): 사이드바 프로젝트 순서 저장`

### Task 4: B안 모양과 위치

**Files:**
- Modify: `app/lib/ui/sidebar.dart`, `app/lib/ui/sidebar_tree.dart`, `app/lib/ui/sidebar_resume.dart`
- Test: `app/test/ui/sidebar_test.dart`, `app/test/ui/sidebar_inbox_test.dart`

**Interfaces:**
- Consumes: Task 2 `projectColor`, `projectInitial`; Task 3 `SidebarTree.ordered`.
- Produces: `ProjectAvatar({required String projectId, required String name, double size = 20})` 위젯(`sidebar_tree.dart`, key 없이 사이드바가 `ValueKey('avatar-$id')`를 준다). `SidebarSessionRow`·`SidebarEndedToggle`·`ResumeGroupHeader`·`ResumeRow`에 `Color? guideColor`(null이면 예전 `p.line`).

- [ ] **Step 1: 실패하는 테스트** (sidebar_test.dart, 기존 FakeController 사용)
  - 인박스가 있을 때 `find.byKey(ValueKey('inbox-count'))`의 y 좌표가 마지막 프로젝트 줄보다 아래다 (`tester.getTopLeft`).
  - 프로젝트 줄마다 `avatar-<id>`가 있고 그 안의 글자가 `projectInitial(name)`.
  - 대기 세션이 있는 프로젝트 줄에 `waiting-<id>` 배지 글자 `'1'`, 그 줄에 `dot-<id>-waiting`(대기 점)은 없다. 대기가 없으면 배지 없음.
  - 프로젝트 사이 구분선 `project-divider-<id>`가 첫 프로젝트를 뺀 각 프로젝트 위에 있다.
  - `SidebarTree`에 순서 `['p2','p1']`를 저장해 두면 p2 줄이 p1 줄보다 위.
  - 기존 테스트 중 인박스 위치·섹션 순서에 기대던 것은 새 순서로 고친다(동작 테스트는 그대로 통과해야 한다).
- [ ] **Step 2:** `flutter test test/ui/` → 새 테스트 FAIL
- [ ] **Step 3:** 구현
  - `_build`: ListView 자식 순서를 `프로젝트 헤더 → 전체 → tree.ordered(board.projects) → 미분류 → 오류 → 인박스 섹션` 으로.
  - `_SectionHeader` 글자색 `p.faint` → `p.muted`.
  - `_ProjectRow`: `leading`은 `Row(chevron, 6px, ProjectAvatar)`, 이름 13.5px, 오른쪽은 대기 수 > 0이면 hot 옅은 배지(`hotBg` 바탕, `hot` 글자 10.5px/590, 높이 18 pill) + 대기를 뺀 점들, 아니면 점들.
  - 프로젝트 줄 위 구분선: 높이 1, `p.lineSoft`, 좌우 `S.s2`, 위아래 6px.
  - `_Guide`(두 파일): `color` 인자, 선 1.5px. 사이드바는 `projectColor(p, id).withValues(alpha: 0.45)`를 넘긴다. 지금 세션 줄의 왼쪽 강조선·배경도 프로젝트 색(배경 알파 0.14).
- [ ] **Step 4:** `flutter test` 전체 PASS, `flutter analyze` 0
- [ ] **Step 5: Commit** — `feat(app): 사이드바 B안 모양과 인박스 위치`

### Task 5: 끌어서 순서 바꾸기

**Files:**
- Modify: `app/lib/ui/sidebar.dart`, `app/lib/i18n/strings.dart`, `ko.dart`, `en.dart`
- Test: `app/test/ui/sidebar_test.dart`

**Interfaces:**
- Consumes: Task 3 `SidebarTree.moveProject`.
- Produces: i18n `String get projectsMoveUp`("위로 이동"/"Move up"), `String get projectsMoveDown`("아래로 이동"/"Move down"), `String projectsDragHandle(String name)`("$name 끌어서 순서 바꾸기"/"Drag to reorder $name").

- [ ] **Step 1: 실패하는 테스트**
  - [⋯] 메뉴: 가운데 프로젝트에는 "위로 이동"·"아래로 이동"이 있고, 누르면 순서가 바뀐다(줄 y 좌표로 확인). 첫 프로젝트에는 "위로 이동"이 없고, 마지막에는 "아래로 이동"이 없다. 프로젝트가 하나면 둘 다 없다.
  - 끌기: 마우스를 올리면 `drag-<id>` 손잡이가 보이고(opacity 1), 손잡이를 `tester.timedDrag`로 한 줄 아래로 끌면 순서가 바뀌고 저장된다.
- [ ] **Step 2:** FAIL 확인
- [ ] **Step 3:** 구현 — 프로젝트 묶음(줄 + 펼친 세션들)을 `ReorderableListView(shrinkWrap: true, physics: NeverScrollableScrollPhysics(), buildDefaultDragHandles: false, onReorder: …)`로 감싸고, 각 묶음 key는 `ValueKey('tree-<id>')`. 손잡이(`Icons.drag_indicator`, 14px, `p.muted`)는 호버/포커스 때 [▶] 왼쪽에 `ReorderableDragStartListener`로. `onReorder(old, new)`는 Flutter 규칙대로 `new > old`면 `new - 1` 후 `moveProject`. 메뉴 항목은 `Icons.arrow_upward`/`arrow_downward`, "등록 해제" 위.
- [ ] **Step 4:** `flutter test`, `flutter analyze` 통과
- [ ] **Step 5: Commit** — `feat(app): 사이드바 프로젝트 순서 끌어서 바꾸기`

### Task 6: 확인과 PR

- [ ] **Step 1:** `app/`에서 `flutter analyze`(경고 0), `flutter test` 전체.
- [ ] **Step 2:** 다른 세션에 develop 머지 계획을 알린 뒤 push, `develop`으로 PR(본문에 목업 링크, 바뀐 점, 확인할 것).
- [ ] **Step 3:** 앱을 띄워(서버는 따로, 다른 세션 서버 포트와 겹치지 않게) 다크·라이트에서 눈으로 확인할 목록을 사용자에게 보고.
