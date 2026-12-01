# Jira 알림 (1단계) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 나에게 새로 할당된 이슈·댓글 멘션을 Windows 알림으로 알리고, [◆ Jira] 버튼·Jira 화면(알림 목록)·크게 보기 오른쪽 Jira 탭에 안 읽은 수를 보인다.

**Architecture:** 서버 `pitwall-core::jira`가 v2 REST(Cloud `/rest/api/2/search/jql`, Server `/rest/api/2/search`)로 "최근 N분" 상대 시간 JQL을 묻고, 본 것 기록(`jira_seen.json`)으로 중복을 거른다. `server/jira.rs`의 폴러가 `/ws` 클라이언트가 있을 때만 주기적으로 돌고 결과를 `BoardEvent::JiraNotice`·`JiraUnread`로 보낸다. 앱은 이벤트로 배지·목록·토스트를 그린다.

**Tech Stack:** Rust(ureq 3, tokio), Flutter(Windows).

**Spec:** `docs/superpowers/specs/2026-12-02-jira-workspace-design.md` (4장). 확인한 API는 Jira Cloud OpenAPI(`swagger.v3.json`): `/rest/api/2/search/jql`(GET, `jql`·`fields`·`maxResults`·`expand=changelog`·`nextPageToken`, 응답 `issues`·`nextPageToken`·`isLast`), `/rest/api/2/issue/{key}/comment`(`orderBy=-created`·`maxResults`), `/rest/api/2/myself`. Cloud의 예전 `/search`는 제거 중(CHANGE-2046). Server는 `/rest/api/2/search`(`startAt`).

## Global Constraints

- 시간 조건은 서버 시간대 문제를 피하려고 상대 시간만 쓴다: `-<분>m` (지난 확인 이후 분 + 1, 최소 2, 최대 1440).
- 요청: 7.3 ureq 설정 그대로(연결 5초, 전체 10초, 본문 256KiB, 리디렉트 없음). 할당 검색 최대 50, 멘션 후보 최대 20, 댓글은 후보마다 최대 10.
- 폴러는 (Jira 계정 ≥1) ∧ (알림 켬) ∧ (`/ws` 클라이언트 ≥1)일 때만 돈다. 간격 1·5·15분, 기본 5. 처음 확인(기록 없음)은 기준만 적고 알리지 않는다. 429면 그 사이트는 두 주기 건너뛴다. 3번 연속 실패면 상태 `failing`.
- 본 것 기록 키: `assigned:<issue key>:<변경/생성 시각>`, `mentioned:<comment id>`. 사이트마다 최근 500개.
- 알림 문구 excerpt(댓글 앞 80자)는 tracing에 넣지 않는다. 토큰 규칙은 7.3 그대로.
- 앱: 새 Flutter 패키지 없음. Jira가 연결돼 있지 않으면 [◆ Jira] 버튼·탭이 없다.

## Review Focus

- 서버 시각과 Jira 시각 차이·색인 지연: 상대 시간 + 1분 겹침 + 본 것 기록으로 놓침·중복 없음. Task 2 `overlap_does_not_repeat`.
- 내가 나에게 할당·내 댓글: 알리지 않음. Task 2 `own_actions_are_not_notified`.
- Cloud(`[~accountid:…]`)와 Server(`[~name]`) 멘션 표기 둘 다. Task 2 `mention_markup_cloud_and_server`.
- 앱이 꺼져 있을 때(ws 0) 확인 0번, 다시 붙으면 다음 주기부터. Task 3 `poller_idles_without_clients`.
- 알림 여러 개가 한 번에: 토스트 하나로 묶음. Task 4 `many_notices_make_one_toast`.

---

### Task 1: DESIGN.md
- [ ] M6.5 항목에 "M6.5-J1 Jira 알림"(spec 4장 요약, 완료 기준), 5장 파일 `jira_seen.json`·`jira_notify.json`, 6.1 API(`GET /api/jira/notices`, `POST /api/jira/notices/read`, `GET|PUT /api/jira/notify-settings`), 6.2 이벤트(`jira.notice`, `jira.unread`), 7.3에 "주기 확인 예외"(조건·간격·요청 수). 결정 기록은 M6.5 줄 바로 아래.
- [ ] 커밋 `docs(design): Jira 알림 규칙과 API를 적는다`

### Task 2: core `jira` (확인 한 번)
**Files:** Create `crates/pitwall-core/src/jira/mod.rs`, `jira/client.rs`, `jira/seen.rs`; Modify `lib.rs`, `accounts/probe.rs`(agent·transport를 `pub(crate)`로 공유).

**Interfaces (Produces):**
- `pub struct Me { pub login: String }` — Cloud accountId, Server name (계정의 `login`).
- `pub enum NoticeKind { Assigned, Mentioned }`, `pub struct Notice { site_id: Uuid, kind, issue_key, summary, actor: String, excerpt: Option<String>, url: String, key: String /*본 것 키*/ }` (Serialize, `Debug`는 excerpt 가림).
- `pub trait JiraHttp: Send + Sync { fn get(&self, account: &Account, secret: &Secret, path_and_query: &str) -> Result<serde_json::Value, CheckError>; }`, `pub struct UreqJira` (probe의 agent 재사용, 인증 헤더 규칙 동일, 429는 `CheckError::Other(429)`).
- `pub fn check_once(http: &dyn JiraHttp, account: &Account, secret: &Secret, since_minutes: u32) -> Result<Vec<Notice>, CheckError>`: 할당 JQL `(assignee CHANGED TO currentUser() AFTER -{n}m) OR (assignee = currentUser() AND created >= -{n}m)` + `expand=changelog`, 멘션 후보 `comment ~ currentUser() AND updated >= -{n}m` → 댓글 확인. Cloud는 `/rest/api/2/search/jql`, Server는 `/rest/api/2/search`. URL `<base>/browse/<KEY>`.
- `pub struct SeenStore { path }`: `load() -> SeenFile`, `save(&SeenFile)`; `SeenFile { sites: HashMap<Uuid, SiteSeen { last_checked: DateTime<Utc>, keys: VecDeque<String> } > }`; `SiteSeen::filter_new(&mut self, Vec<Notice>) -> Vec<Notice>` (500 상한).
- 멘션 판별 `fn mentions_me(body: &str, me: &str, cloud: bool) -> bool` (`[~accountid:<me>]` / `[~<me>]`).

- [ ] 실패하는 테스트(가짜 `JiraHttp`): `assigned_change_is_notified_with_actor`, `created_assigned_to_me_is_notified`, `own_actions_are_not_notified`, `mention_markup_cloud_and_server`, `comment_older_than_window_is_ignored`, `overlap_does_not_repeat`(같은 결과 두 번 → filter_new 두 번째 빈), `seen_keeps_500`, `broken_seen_file_starts_empty`, `cloud_uses_search_jql_server_uses_search`(경로), `excerpt_not_in_debug`.
- [ ] 구현 → 통과 → 커밋 `feat(core): Jira 할당·멘션을 한 번 확인한다`

### Task 3: 서버 폴러·API·이벤트
**Files:** Create `crates/pitwall-cli/src/server/jira.rs`; Modify `crates/pitwall-core/src/events.rs`(`JiraNotice { notice }`, `JiraUnread { count }`), `server/mod.rs`(AppState `jira: Arc<jira::JiraNotify>`, `ws_clients: Arc<AtomicUsize>`, 라우트), `server/ws.rs`(연결마다 카운터 가드), `server/accounts.rs`(`pub(crate) fn jira_accounts(&self) -> Vec<Account>`, `secret_for`).

**Interfaces:** `JiraNotify::new(seen: SeenStore, settings_path, http: Arc<dyn JiraHttp>)`, `spawn(self: Arc<Self>, st: AppState)` 폴링 루프(`tokio::time::sleep` + `Notify`로 설정 변경 시 깨움), `tick(&self, st) -> usize`(테스트용 한 번), `notices() -> Value`, `mark_read()`. 설정 `{ enabled: bool, interval_minutes: 1|5|15 }` 기본 `{true, 5}`, `jira_notify.json`. 상태 `sites: [{site_id, state: "ok"|"failing"|"waiting", error?, next_check_at}]`.

- [ ] 실패하는 테스트: `poller_idles_without_clients`(ws 0이면 tick이 http 0번), `first_tick_only_sets_baseline`, `notice_publishes_events_and_unread`, `read_resets_unread`, `rate_limited_site_skips_two_ticks`, `three_failures_mark_failing`, `settings_put_validates_interval`, `routes_require_token`.
- [ ] 구현 → `cargo fmt/clippy/test` → 커밋 `feat(cli): Jira 알림 폴러와 API를 둔다`

### Task 4: 앱
**Files:** Create `app/lib/api/jira_types.dart`, `app/lib/state/jira_notices.dart`, `app/lib/ui/jira_view.dart`; Modify `app/lib/api/types.dart`(`JiraNoticeEvent`, `JiraUnreadEvent`), `app/lib/api/client.dart`, `app/lib/state/board_controller.dart`(`AppView.jira`, `JiraNotices` 소유·이벤트 전달, Jira 계정 있음 여부는 `/api/accounts` 한 번 + 계정 화면 변경 시 갱신), `app/lib/ui/top_bar.dart`([◆ Jira] 버튼+배지), `app/lib/ui/right_panel.dart`(`RightPanelTab.jira`), `app/lib/notify/desktop_notifier.dart`(Jira 토스트, 묶음, 클릭 키 `jira:` → Jira 화면), 설정 알림 칸 Jira 묶음, i18n.

- [ ] 실패하는 테스트: 이벤트 파싱, `badge_shows_unread_on_button_and_tab`, `opening_view_marks_read`, `collapsed_panel_does_not_mark_read`, `many_notices_make_one_toast`, `toast_click_opens_jira_view`, `no_jira_account_no_button`, `settings_interval_saved`.
- [ ] `flutter analyze`(0)·`flutter test` → 커밋 `feat(app): Jira 알림 배지·목록·Windows 알림`

### Task 5: 마무리
- [ ] 전체 게이트, 독립 리뷰(브랜치 diff), push, develop 대상 PR, CI, merge. 다시 띄우기는 다른 세션이 막아 둔 동안(f8 이어서 하기 확인) 미룬다.
