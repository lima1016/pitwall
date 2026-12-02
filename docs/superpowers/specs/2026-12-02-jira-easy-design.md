# Jira 쉽게 쓰기: 내 할 일 · 빠른 보기 · 세션 연결 · 팀 현황 · 담당자 바꾸기 (M6.5-J3)

작성 2026-12-02. 상태: 목업 `docs/mockups/jira-easy.html`로 사용자와 정함("일단 전반적으로 좋다", 세 칸·이름 고친 뒤 "너가해").
앞선 일: M6.5-J2 Jira 작업 공간(PR #127 서버, #128 앱, spec `2026-12-02-jira-workspace-design.md` 5장). 이 문서는 그 위에 얹는다. J2의 칩·JQL·표·상세·상태 바꾸기·댓글·알림 화면은 그대로 둔다.

## 1. 왜

- 사용자: "jira 이슈 관리하기 힘들다, 너무 복잡하다, 너무 많다 이런 이야기 정말 많이 들었거든? 잘 사용할 수 있도록 개선했으면 좋겠어."
- 사용자: "pm이나 pl 입장에서도 생각해야 하거든 jira 관리를."
- 불만의 대부분은 "지금 내가 뭘 해야 하는지 바로 안 보인다"(개발자)와 "팀이 어디서 막혔는지 한눈에 안 보인다"(PM·PL)다. 목록을 더 잘 보이게 하기보다 **할 일부터** 보이게 한다.
- 늘 지키는 조건: 성능. 이슈가 수만 개인 사이트에서도 pitwall이 버벅이면 안 된다.

## 2. 목표 / 비목표 / 실패 조건

**목표**
1. **내 할 일**(Jira 화면 첫 화면): "지금 하는 중 / 나를 기다림 / 다음 할 일" 세 묶음을 **나란히 세 칸**으로. 칸마다 따로 스크롤, 완료는 숨김.
2. **빠른 보기 칩**: JQL을 몰라도 칩 하나로 기한 지남·오래 안 움직임·이번 스프린트·멈춘 이슈·담당자 없음·최근 본 것, 그리고 에픽별 묶기.
3. **세션 연결**: 이슈 줄·카드·상세에 그 이슈로 만든 pitwall 세션의 상태(작업 중·승인 대기·준비됨…)를 보이고, 누르면 그 세션을 연다. 없으면 [시작].
4. **팀 현황**(PM·PL): 보드 하나를 골라 스프린트(스크럼) 또는 열린 이슈+최근 2주 완료(칸반)를 센다. 숫자 칸(진행·멈춤·기한 지남·담당자 없음·오래 안 움직임), 팀원별 진행, 먼저 챙길 이슈. 팀원을 누르면 그 사람 요약.
5. **담당자 바꾸기**: 상세의 담당자 칸을 눌러 사람을 고른다(쓰기 세 번째).
6. **사이드바 하나**: Jira 화면에서는 앱 사이드바 자리에 Jira 메뉴가 들어간다(지금처럼 앱 사이드바 옆에 Jira 메뉴 칸이 하나 더 생기지 않는다). 들어가는 곳은 사이드바 맨 위 `[세션 · 대시보드 · Jira]`(사용자가 B안 고름), 상단 바의 [대시보드]·[◆ Jira] 버튼은 뺀다. 이 항목은 사이드바 개편(`feat/sidebar-refresh`, pitwall-03)이 develop에 들어간 뒤 따로 한 브랜치로 한다(8장).

**비목표 (이번에 안 함)**
- 담당자를 "없음"으로 되돌리기: Cloud `accountId: null`·Server `name: null`이 공식 문서로 확인되지 않았다(9장). 사람 지정만 한다.
- 다른 쓰기(우선순위·기한·스프린트 옮기기·이슈 만들기), 여러 이슈 한꺼번에 바꾸기.
- "리뷰 대기" 숫자: 리뷰는 Jira 상태 범주가 아니라 사이트마다 상태 이름이 다르다. 이름으로 짐작하지 않는다.
- 상세 위 "한눈에" 세 줄(목업 개선안 4), 오래된 이슈 정리 돕기(개선안 5). 다음 단계.
- GitHub·GitLab 이슈. #38/#39에서 프로젝트 단위 오른쪽 패널로 따로 한다.
- 진짜 Jira 로고. Atlassian 상표 지침상 로고는 승인 없이 쓰지 않는다. 비슷한 파란 마름모 아이콘 + "Jira" 글자(9장).

**실패 조건**
- 팀 현황이 프로젝트 전체(수천~수만 개)를 받으려 한다.
- 화면이 열려 있지 않은데 Jira에 묻는다. 타이머·자동 새로고침이 생긴다.
- 담당자 바꾸기가 두 번 가거나, 사용자가 누르지 않았는데 간다.
- pitwall이 "멈춤"·"리뷰"를 상태 이름으로 짐작해서 틀린 숫자를 보인다.

## 3. 내 할 일 (목업 ①)

- Jira 화면을 열면 왼쪽 메뉴의 "내 할 일"이 기본으로 골라진다(J2의 기본 "내 담당"은 메뉴에 "내 담당 전체"로 남는다).
- 세 칸(가운데 영역 너비가 760px보다 좁으면 세 칸 대신 위에 탭 세 개 `[지금 하는 중 N · 나를 기다림 N · 다음 할 일 N]`):

| 칸 | 내용 | 가져오는 법 |
|---|---|---|
| 지금 하는 중 | 내 담당 · 진행 범주 | JQL `assignee = currentUser() AND statusCategory = "In Progress" ORDER BY updated DESC` |
| 나를 기다림 | 최근 알림(할당·멘션, 숨기지 않은 것) + 내 담당 멈춘 이슈 | 알림은 이미 앱이 가진 `JiraNotices`(요청 0번). 멈춘 이슈는 JQL `assignee = currentUser() AND statusCategory != Done AND (<멈춤 조건>)`(5장). 같은 이슈는 한 번만, 최근 순 |
| 다음 할 일 | 이번 스프린트 · 내 담당 · 할 일 범주 | JQL `assignee = currentUser() AND statusCategory = "To Do" AND sprint in openSprints() ORDER BY priority DESC, updated DESC`. Jira가 `openSprints()`를 거절하면(스프린트 없는 사이트, 400 `jql`) 스프린트 조건을 빼고 한 번 다시 묻고, 칸 설명을 "내 담당 · 할 일"로 바꾼다 |

- 칸마다 20개씩 받는다(기존 `/search`에 `max: 20`). 칸을 끝까지 내리면 다음 20개. 칸 머리 숫자는 Server는 `total`, Cloud는 받은 개수(+더 있으면 "20+").
- 칸 머리 오른쪽 [표로 보기]: 그 JQL로 J2 목록(가운데 표)을 연다.
- 카드: 유형·키·상태 알약, 제목, 한 줄 부가 정보(우선순위·기한·"누가 언제 멘션"), 세션 칩(6장).
- 카드를 누르면 오른쪽에 J2 상세.

## 4. 빠른 보기 칩 (목업 ②)

- J2 목록 위, 필터 칩 줄 위에 한 줄. 칩은 켜고 끄며, 켠 칩의 JQL 조각이 J2 칩이 만든 JQL에 `AND`로 붙는다(`state/jira_query.dart` `buildJql`에 더한다).

| 칩 | JQL 조각 |
|---|---|
| 기한 지남 | `duedate < now() AND statusCategory != Done` |
| 오래 안 움직임 | `statusCategory = "In Progress" AND updated < -14d` |
| 이번 스프린트 | `sprint in openSprints()` |
| 멈춘 이슈 | 5장 `<멈춤 조건>` |
| 담당자 없음 | `assignee is EMPTY` |
| 최근 본 것 | `issuekey in issueHistory()` (정렬은 그대로) |

- [에픽별 묶기]는 받은 페이지 안에서만 에픽(J2가 이미 받는 `parent`/Epic Link)으로 묶어 머리줄을 넣는다. 서버 요청을 늘리지 않는다.
- 칩의 개수는 보이지 않는다(개수를 세려면 칩마다 요청이 생긴다). 켠 칩의 결과 개수는 J2 목록 아래 줄에 이미 나온다.
- 멈춤 조건이 비어 있으면(5장) [멈춘 이슈] 칩은 흐리게, 툴팁 "설정에서 멈춤 상태를 고르세요".

## 5. "멈춘 이슈"를 아는 법

pitwall은 짐작하지 않고 두 가지만 센다. 둘 다 없으면 멈춘 이슈 숫자 칸·칩을 숨긴다.
1. **플래그**: Jira 보드에서 깃발을 건 이슈. Jira Software는 이를 사용자 정의 체크박스 필드 "Flagged"(값 `Impediment`)에 둔다. 필드 이름은 Jira 언어에 따라 바뀌므로, 서버가 `/rest/api/2/field`에서 `schema.custom == "com.atlassian.jira.plugin.system.customfieldtypes:multicheckboxes"`이고 이름이 `Flagged`인 필드를 찾는다. 찾으면 조건은 `cf[<id>] is not EMPTY`. [확인 필요: 한국어 등 다른 언어 Jira에서 이 필드 이름. 못 찾으면 플래그 조건을 쓰지 않는다. 사용자 Jira에서 손 확인]
2. **멈춤으로 볼 상태**: 설정 → 연결된 계정 → Jira 사이트 아래 "멈춤으로 볼 상태"에서 사용자가 고른 상태(J2의 상태 값 목록 재사용). 앱 `app_settings.json` `jira_stalled_statuses: { <site_id>: [<status id>...] }`. 조건은 `status in (<id>,...)`.
- `<멈춤 조건>` = 위 둘을 `OR`로 묶은 것. 둘 다 없으면 빈 조건.

## 6. 세션 연결 (목업 ③)

- pitwall 세션 중 브랜치가 `issue-<KEY>-…` 또는 `issue-<KEY>`인 것을 그 이슈와 잇는다(J2 [worktree에서 시작] 브랜치 규칙). 키 비교는 대문자로. 앱이 이미 가진 세션 목록만 본다(Jira 요청 0번, 서버 요청 0번).
- 한 이슈에 세션이 여럿이면 "가장 급한 상태"(승인 대기 > 작업 중 > 준비됨 > 대기 > 완료) 하나를 보이고 "+N".
- 칩: 상태 점 + 브랜치 이름(줄임) + 상태 말. 누르면 그 세션 크게 보기(`BoardController.openSession`). 세션이 없으면 [시작](J2 [worktree에서 시작]과 같다).
- 보이는 곳: 내 할 일 카드, J2 목록의 새 칸 "pitwall 세션"(좁으면 숨김), 상세 위 줄.

## 7. 팀 현황 (목업 ③④, PM·PL)

### 7.1 범위 고르기
- 왼쪽 메뉴 "팀" 아래에 보드 목록(사이트마다 `GET /rest/agile/1.0/board`, 최대 50개, 이름순, 서버 메모리 30분 캐시). 사용자가 고른 보드는 앱이 기억한다(`app_settings.json` `jira_team_boards: { <site_id>: [<board id>...] }`, 최대 5개). 처음에는 "보드 고르기"만 보인다.
- **스크럼 보드**: 그 보드의 진행 중 스프린트(`GET /rest/agile/1.0/board/{id}/sprint?state=active`, 여러 개면 가장 먼저 시작한 것). 범위 JQL `sprint = <sprint id>`. 머리에 스프린트 이름·기간·남은 날.
- **칸반 보드**(스프린트 없음): 보드 설정의 필터(`GET /rest/agile/1.0/board/{id}/configuration` → `filter.id`). 범위 JQL `filter = <filter id> AND (statusCategory != Done OR resolved >= -14d)`. 머리에 "열린 이슈 + 최근 2주 완료".
- 진행 중 스프린트가 없는 스크럼 보드는 "진행 중인 스프린트가 없습니다".

### 7.2 세기 (서버)
- 서버가 범위 JQL로 기존 검색을 `fields=assignee,status,duedate,updated,priority,issuetype,summary[,<flagged id>]`, 100개씩 최대 5페이지(500개)만 받는다. 500개를 넘으면(Server `total > 500`, Cloud 다음 페이지 토큰이 남음) 세지 않고 `too_many`를 준다 → 앱 "범위가 넓습니다. 스프린트가 있는 보드를 고르거나 보드 필터를 좁혀 주세요".
- 서버가 세어 앱에 주는 것(이슈 본문·설명은 주지 않는다). 범위 JQL도 `scope.jql`로 준다(숫자 칸·팀원을 눌러 목록을 열 때 쓴다):
  - 범주별 개수: 할 일 / 진행 중 / 완료(`statusCategory.key`: `new`/`indeterminate`/`done`).
  - 멈춤(5장 조건, 완료 제외), 기한 지남(`duedate < 오늘`, 완료 제외), 담당자 없음(완료 제외), 오래 안 움직임(진행 범주 + `updated`가 14일 전보다 오래됨).
  - 팀원별: 이름·id·범주별 개수·멈춤·기한 지남. 담당자 없음은 팀원 줄에 넣지 않는다.
  - 먼저 챙길 이슈 최대 20개: 멈춤 → 기한 지남(많이 지난 순) → 담당자 없음(우선순위 높은 순) → 오래 안 움직임(오래된 순). 각 줄은 키·제목·담당자·이유·이유 값(지난 날 수 등).
- 멈춤 조건(상태 id 목록)은 앱이 요청 본문으로 보낸다(서버는 설정을 저장하지 않는다).
- 타이머 없음. 팀 현황을 고를 때와 ↻를 누를 때만 센다. 앱은 화면을 닫으면 결과를 버린다.

### 7.3 화면
- 위: 범위 이름·기간 / 숫자 칸 6개(진행 막대+범례, 멈춘 이슈, 기한 지남, 담당자 없음, 오래 안 움직임). 멈춘 이슈 칸은 5장 조건이 없으면 숨긴다.
- 왼쪽 "팀원별 진행": 이니셜·이름·맡은 일 막대(진행/할 일/완료)·멈춤·기한 지남.
- 오른쪽 "먼저 챙길 이슈": 이유 꼬리표(플래그·멈춤 상태·기한 N일 지남·담당자 없음·N일째 안 움직임) + 키·제목 + 담당자.
- 숫자 칸·팀원·이슈 줄을 누르면: 이슈 줄은 오른쪽 상세, 숫자 칸·팀원은 그 조건을 범위 JQL에 붙여 J2 목록으로 연다(돌아오기 버튼).
- 팀원을 누르면 오른쪽에 그 사람 요약(범주별 개수, 먼저 챙길 것 → 진행 중 → 할 일, 완료는 접힘). 목록은 팀 현황 결과에 든 그 사람 이슈만 쓴다(요청 0번). 이를 위해 서버 응답의 팀원 줄에 그 사람 이슈 줄(키·제목·상태·기한, 최대 30개)을 같이 준다.
- 쓰기는 담당자 바꾸기(8장)만, 상세에서.

## 8. 담당자 바꾸기 (쓰기 세 번째)

- 상세의 담당자 값을 누르면 사람 고르기(검색칸 + 최대 10명). 후보는 `GET /rest/api/2/user/assignable/search?issueKey=<key>&query=<q>`(Cloud) / `&username=<q>`(Server), 0.3초 디바운스, 늦은 응답 버림.
- 고르면 확인 없이 `PUT /rest/api/2/issue/<key>/assignee` 본문 Cloud `{ "accountId": "<id>" }`, Server `{ "name": "<name>" }`. 204면 상세·목록 그 줄을 다시 받는다.
- J2 쓰기 규칙 그대로: 누를 때 한 번만, 재시도 없음, 시간 초과면 `unknown_result`, 보내는 동안 같은 칸 잠금. 403이면 "이 이슈의 담당자를 바꿀 권한이 없습니다".
- 서버 API: `GET /api/jira/:site/issues/:key/assignable?q=` → `[User]`, `PUT /api/jira/:site/issues/:key/assignee` `{ id }` → 204. id 형식은 J2 멘션 id와 같은 검사(`[A-Za-z0-9:._@-]{1,128}`).

## 9. 새 서버 API (DESIGN.md 6.1 표에 들어간다)

| 메서드 | 경로 | 설명 |
|---|---|---|
| GET | `/api/jira/:site/boards` | 보드 목록 `{ boards: [{ id, name, type: "scrum"\|"kanban"\|..., project_key? }] }`. 최대 50, 30분 캐시 |
| POST | `/api/jira/:site/team` | `{ board_id, stalled_statuses?: [id] }` → 7.2 결과 `{ scope: { kind: "sprint"\|"board_filter", name, start?, end?, jql }, counts, people, attention, total }` 또는 422 `too_many` / 404 `no_active_sprint` |
| GET | `/api/jira/:site/flagged-field` | `{ id? }` (5장. 없으면 `id` 없음). `/fields` 캐시와 함께 30분 |
| GET | `/api/jira/:site/issues/:key/assignable?q=` | 담당자 후보 최대 10명 |
| PUT | `/api/jira/:site/issues/:key/assignee` | `{ id }` → 204. 쓰기 규칙은 J2와 같다 |

내 할 일·빠른 보기는 기존 `POST /api/jira/:site/search`로 한다(새 API 없음). 검색 줄에 Cloud `parent`를 더 받는다(에픽별 묶기, Server/DC는 비움).

## 10. 성능

- 내 할 일: JQL 두 번(지금 하는 중·다음 할 일) + 멈춤이 있으면 한 번, 각 20개. 나를 기다림의 알림은 요청 0번. 세션 연결은 요청 0번.
- 팀 현황: 고를 때 한 번, 최대 5페이지·필드 최소. 앱에는 숫자·팀원 줄·20줄만. 그리는 줄은 팀원 수 + 20.
- 보드 목록·플래그 필드: 30분 캐시.
- 화면을 닫으면 앱은 내 할 일·팀 현황 결과를 버린다(J2 `JiraWorkspaceController`와 함께).

## 11. 테스트

- core: 범위 JQL 만들기(스크럼·칸반), 팀 세기(범주·멈춤·기한 지남·담당자 없음·오래 안 움직임·먼저 챙길 순서·팀원별·500개 넘음), 플래그 필드 찾기(있음·없음·다른 이름), 담당자 본문(Cloud·Server), 보드·스프린트 파싱.
- server: 새 라우트 토큰 없이 401, 잘못된 키·id 400, `too_many` 422, 담당자 쓰기 시간 초과 때 재시도 0번(가짜 Jira로).
- app: 내 할 일 세 칸(받기·20개 더·스프린트 없는 사이트 다시 묻기·알림 합치기·중복 빼기), 좁을 때 탭, 빠른 보기 칩 JQL, 세션 칩(키 맞추기·가장 급한 상태·+N·누르면 열기), 팀 현황(숫자·팀원·먼저 챙길 것·too_many·스프린트 없음), 팀원 요약, 담당자 고르기(디바운스·한 번만·403), 라이트/다크·한/영 넘침 없음.
- 수동: 사용자 Jira에서 담당자 한 번 바꾸기, 플래그 건 이슈가 멈춤으로 잡히는지, 스크럼·칸반 보드 하나씩.

## 12. 순서 (브랜치)

1. `feat/jira-easy` (이 문서 1~5, 7~9장 서버·앱): develop에서. Jira 파일(`jira_view.dart`, `ui/jira/`, `state/jira_*.dart`, `api/jira_types.dart`, `server/jira*.rs`, `core/jira/`)은 이 세션이 맡는다(pitwall-e5에서 넘겨받음, 2026-12-02).
2. `feat/sidebar-view-menu` (2장 6): `feat/sidebar-refresh`(pitwall-03)가 develop에 들어간 뒤 그 위에서. 사이드바 맨 위 세 줄, 상단 바 두 버튼 빼기, Jira 화면에서 사이드바 내용을 Jira 메뉴로 바꾸기(`JiraNavPane`을 사이드바로 옮김).

## 13. API 확인 출처 (2026-12-02)

- 담당자: `PUT /rest/api/2/issue/{issueIdOrKey}/assignee` (Cloud `accountId`, Server `name`). "없음"으로 되돌리기는 커뮤니티 사례만 있고 공식 확인 없음 → 비목표. https://support.atlassian.com/jira/kb/how-to-set-assignee-to-unassigned-via-rest-api-in-jira/ , https://jira.atlassian.com/browse/JRACLOUD-71016
- 보드·스프린트: `GET /rest/agile/1.0/board`, `/board/{id}/sprint?state=active`, `/board/{id}/configuration`, `/sprint/{id}/issue`. https://developer.atlassian.com/cloud/jira/software/rest/api-group-board/ , https://developer.atlassian.com/cloud/jira/software/rest/api-group-sprint , https://developer.atlassian.com/server/jira/platform/rest/v10000/api-group-board
- 플래그: "Flagged" 체크박스 필드, 값 Impediment, `Flagged = Impediment`. 이름은 언어에 따라 바뀐다는 커뮤니티 보고. https://confluence.atlassian.com/jirasoftwareserver/flagging-an-issue-938845533.html , https://community.atlassian.com/forums/Jira-questions/JQL-find-flagged-issues/qaq-p/664698
- 상표: 로고는 승인 필요, 이름은 "pitwall for Jira" 꼴로 쓸 수 있음. https://www.atlassian.com/legal/trademark , https://developer.atlassian.com/platform/marketplace/atlassian-brand-guidelines-for-marketplace-partners/
- `issueHistory()`, `openSprints()`: Jira JQL 함수(Cloud·Server). [확인 필요: 사용자 Jira에서 `issueHistory()` 결과가 비면 [최근 본 것] 칩을 숨긴다]
