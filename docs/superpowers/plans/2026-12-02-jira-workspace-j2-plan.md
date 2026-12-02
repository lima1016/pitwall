# Jira 작업 공간 (2단계, M6.5-J2) Implementation Plan

> **For agentic workers:** Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task by task. Track steps with the checkbox (`- [ ]`) syntax.

**Goal:** Grow the top-bar [◆ Jira] view into a three-pane workspace: on the left, notices, my issues and filters; in the middle, filter chips, JQL and the issue table; on the right, issue detail, status changes and comments with @mentions. Rework the notices view, and turn the right-panel [Jira] tab into "this session's issue + summary".

**Spec:** `docs/superpowers/specs/2026-12-02-jira-workspace-design.md` §5 (screens, APIs, write rules), §6 (tests), §9 (API sources). **Mockup:** `docs/mockups/jira-workspace.html`. **DESIGN.md:** 6.1 table rows `/api/jira/...`, 6.2 `jira.notice`, 7.3 "Jira 작업 공간", M6.5-J2. These were already updated on 2026-12-02, so do not re-do the design step unless something changes.

**Tech Stack:** Rust (ureq 3, tokio, axum) and Flutter (Windows). No new crates and no new Flutter packages (HTML→text is hand-written in core).

**Why this was written on another PC:** the PC where the design was done had no MSVC build tools. Implement where `cargo clippy --workspace --all-targets -- -D warnings` and `cargo test --workspace` run locally.

## Global Constraints

- Requests to Jira happen only when the user is on the Jira screen (or the right-panel [Jira] tab is expanded) and picks or clicks something. No timers, no auto refresh. (DESIGN 7.3)
- Writes happen only through `POST .../transitions` and `POST .../comment`. Send each once, when the user clicks. Never retry, in core, server or app. On a timeout or dropped connection, return `unknown_result` (504) and only re-fetch.
- Mentions: the app sends `parts`. Core builds the wiki markup: Cloud `[~accountid:<id>]`, Server `[~<name>]`. Ids must match `^[A-Za-z0-9:._@-]{1,128}$`. Escape `[~` inside text parts as `\[~`.
- `:key` must match `^[A-Z][A-Z0-9_]*-[0-9]+$`. JQL is at most 4000 chars. Write request bodies are at most 64 KiB. Page size is at most 50. The app follows pages up to 500 rows.
- Never log comment bodies, JQL, excerpts or tokens (tracing included). Error responses carry only the 7.3 code, plus `message` (the first line of Jira's `errorMessages`, at most 200 chars) for JQL 400s only.
- Cloud search is `GET /rest/api/2/search/jql` (`nextPageToken`, `isLast`, no total). Server search is `GET /rest/api/2/search` (`startAt`, `total`). Build query strings with the same URL encoding as J1 (`jira/mod.rs`).
- App: `JiraWorkspaceController` lives and dies with the Jira screen and is not put in `BoardController`. No avatars (use initials). Lists use `ListView.builder`. Never run `dart format` (repo rule). Run `cargo fmt` before every push.
- `[확인 필요]` items (spec §8, §9): Cloud approximate-count response field, Server Epic Link field id, `watcher = currentUser()`. Check the official docs before relying on them. Until then, use the fallbacks the spec gives (hide the count, the epic row, or "지켜보는 중").

## Review Focus

- Duplicate writes: count fake-HTTP requests and assert that a comment timeout makes exactly 1 POST. Test `comment_timeout_is_not_retried`.
- Mention markup can't be broken by ids or text. Test `mention_parts_build_safe_wiki`.
- HTML→text drops script and style content and decodes entities. Test `rendered_html_to_text`.
- Cloud and Server pagination differences. Test `search_pages_cloud_token_and_server_start_at`.
- Closing the Jira screen means 0 further requests (app test with a counting fake client).
- Notices: being visible no longer marks them read. Clicking a row, [읽음] and [모두 읽음] do.

---

### Task 1: core HTTP — POST support
**Files:** `crates/pitwall-core/src/jira/client.rs`
- [ ] Add `fn post(&self, account, secret, path_and_query, body: &Value) -> Result<(u16, Value), CheckError>` to `JiraHttp` (the same auth, limits and no-redirect rules as `get`). A 204 returns `Value::Null`. Map a timeout or transport error to a distinct `CheckError` variant (or reuse `transport`), so callers can tell "unknown result" apart.
- [ ] Make `get` return Jira's 400 body for JQL errors (a new `CheckError::BadRequest(String)` holding the first `errorMessages` line, at most 200 chars).
- [ ] Tests with the existing in-file fake `TcpListener` server: 201 body parsed, 204 → Null, 400 message captured, 3xx → Redirect.
- [ ] Commit `feat(core): Jira 클라이언트에 POST와 400 오류 문구를 더한다`

### Task 2: core `jira::workspace` — pure helpers
**Files:** Create `crates/pitwall-core/src/jira/workspace.rs` (or `workspace/{mod,html,jql,mention}.rs` if it grows past ~600 lines); modify `jira/mod.rs`.
- [ ] `is_issue_key(&str) -> bool`, `MAX_JQL = 4000`.
- [ ] `html_to_text(&str, max_chars) -> String` per spec §5.7 "본문 변환".
- [ ] `build_comment(parts: &[Part], cloud: bool) -> Result<String, PartError>` (`Part::Text(String) | Part::Mention { id, name }`).
- [ ] Row and detail types (serde, `snake_case`): `IssueRow { key, summary, status: {name, category}, priority?, issue_type?, assignee?, reporter?, updated, due? }`, `IssueDetail { row, parent?, description, comments: [{id, author:{id,name}, created, text, mentions_me}], comment_total }`, `Transition { id, name, to: {name, category} }`, `User { id, name }`, `Fields {...}`, `Filter {...}`.
- [ ] Parsers from Jira JSON → those types, for Cloud and Server (status category key → `todo|in_progress|done`).
- [ ] Tests: keys, html_to_text (blocks, `li` bullets, entities, script and style dropped, the limit), mention parts (Cloud and Server, a bad id is rejected, `[~` in text is escaped), parsers fed recorded Cloud and Server JSON fixtures (write them by hand from the spec §9 shapes).
- [ ] Commit `feat(core): Jira 작업 공간 타입·본문 변환·멘션 표기를 더한다`

### Task 3: core `jira::workspace` — operations
- [ ] `search(http, account, secret, jql, page_token, max) -> SearchPage { issues, next_page_token, total }` (Cloud token; Server startAt as a string).
- [ ] `issue_detail`, `transitions`, `do_transition` (400 → `NeedsScreen`), `add_comment` (201 → id; timeout → `UnknownResult`, never retried), `users(issue, q)` (Cloud `query`, Server `username`, max 10), `favourite_filters`, `fields` (Cloud `/project/search` paged by 100 up to 1000 + `/priority/search`; Server `/project` + `/priority`; both `/status`, `/issuetype`), `counts` (Server `maxResults=0` total; Cloud returns `None` until approximate-count is verified), `mentions` (reuse J1 `mentions_me` and the candidate search with `-14d`).
- [ ] `FieldsCache` per site, 30 min TTL, with injectable `now` for tests.
- [ ] Fake-HTTP tests for each operation, including `comment_timeout_is_not_retried` (count requests) and `search_pages_cloud_token_and_server_start_at`.
- [ ] Commit `feat(core): Jira 검색·상세·상태 바꾸기·댓글·사용자 검색을 더한다`

### Task 4: notices changes (core + server)
**Files:** `jira/mod.rs`, `server/jira.rs`
- [ ] `Notice` gains `at: Option<DateTime<Utc>>` (the changelog `created` for an assignment, the comment `created` for a mention, the issue `created` for create-assigned) and `status: Option<StatusRef>` (add `status` to the J1 search fields).
- [ ] `POST /api/jira/notices/read` accepts `{ keys: [...] }` (only those); the existing `{ seq }` / empty body stays "all".
- [ ] `POST /api/jira/notices/hide { keys }`: remove from the in-memory list and mark read, then publish `JiraUnread`.
- [ ] Tests: read by keys keeps the others unread; hide removes and decrements; `jira_seen.json` is untouched by hide.
- [ ] Commit `feat(core): Jira 알림에 시각·상태를 붙이고 하나씩 읽음·숨기기를 더한다`

### Task 5: server routes
**Files:** `server/jira.rs` (or a new `server/jira_workspace.rs`), `server/mod.rs`
- [ ] The routes in spec §5.7 / the DESIGN 6.1 table. Each one: look up the Jira account by `:site` (404 if not Jira), check `:key`, read the secret per request, take the 7.3 concurrency permit, call core in `spawn_blocking`, and map errors (`needs_screen` 422, `unknown_result` 504, `jql` 400 + message, others → the 7.3 code with 502 or 401).
- [ ] Body limit 64 KiB on the POST routes (`DefaultBodyLimit`), 413 above it.
- [ ] Tests: token required; bad key 400; unknown site 404; JQL > 4000 → 400; big body 413; a fake Jira end to end for search, transition and comment; a tracing capture with no comment text or JQL in logs.
- [ ] Commit `feat(cli): Jira 작업 공간 API를 연다`

### Task 6: app API layer
**Files:** `app/lib/api/jira_types.dart`, `app/lib/api/client.dart`
- [ ] Types mirroring Task 2 (`JiraSite`, `JiraIssueRow`, `JiraIssueDetail`, `JiraComment`, `JiraTransition`, `JiraUser`, `JiraFields`, `JiraFilter`, `JiraSearchPage`, `JiraCommentPart`), plus `at` and `status` on `JiraNotice`.
- [ ] Client methods for every route, plus `readNotices(keys)` and `hideNotices(keys)`.
- [ ] Parse tests.
- [ ] Commit `feat(app): Jira 작업 공간 API 타입과 호출을 더한다`

### Task 7: app — JQL builder and workspace controller
**Files:** Create `app/lib/state/jira_query.dart`, `app/lib/state/jira_workspace.dart`
- [ ] `JiraQuery` (base list + chips + text + raw JQL mode) → JQL string per spec §5.3 (status chips drop the `statusCategory != Done` base, text escaping, `key =` for key-shaped text, `ORDER BY updated DESC`).
- [ ] `JiraWorkspaceController(ChangeNotifier)`: site, nav selection, counts, filters, fields; a list with paging (a 500 cap), 300 ms debounce that drops stale responses; selected issue detail; transitions; comment send state (`idle | sending | unknownResult | error`); saved views in `app_settings.json` `jira_views` (max 30); `dispose` cancels its timers and ignores late responses.
- [ ] Unit tests: query building, debounce and stale drop, paging and the cap, saved views round trip, no requests after dispose.
- [ ] Commit `feat(app): Jira 검색 조건과 작업 공간 상태를 더한다`

### Task 8: app — workspace UI (mockup A, B)
**Files:** `app/lib/ui/jira_view.dart` (split into `jira/` files: `jira_nav.dart`, `jira_list.dart`, `jira_filters.dart`, `jira_detail.dart`, `jira_comment_box.dart`)
- [ ] Three panes (220 / flexible / 340). The nav follows the mockup. Chips get dropdowns (search + checks; status categories plus statuses; single-pick updated). Add the JQL mode with its error line, the table with type square, key, summary, status pill, priority arrow, person and relative time, the footer counts, and ↑↓ / Enter.
- [ ] Detail: header buttons, properties, a status pill → transition menu (progress, re-fetch, `needs_screen` message), description, comments, comment box with an `@` picker (250 ms debounce, mention chips deleted as one unit, Ctrl+Enter, the 8000 limit, the unknown-result message keeping the text).
- [ ] [worktree에서 시작] prefills the existing new-session form (branch `issue-<KEY>-<slug>`, first prompt) and makes the user pick the project.
- [ ] i18n ko/en for every new string.
- [ ] Widget tests from spec §6 app, with light and dark, and ko and en, checked for overflow at 1280×800 and 1024×700.
- [ ] Commit `feat(app): Jira 작업 공간 화면(목록·필터·상세·상태·댓글)`

### Task 9: app — notices view (mockup C)
- [ ] Group by Today, Yesterday and Earlier; the All / Assigned / Mentioned segment; rows with icon, key, summary, status, what, excerpt and time; hover [읽음] [숨기기]; clicking a row marks only that one read and opens the detail with the comment highlighted; [모두 읽음]. Remove the "visible → mark all read" behaviour (`_markSoon`).
- [ ] A Windows toast click opens the notices view with that issue selected.
- [ ] Tests: grouping, filter, click marks one, the badge count.
- [ ] Commit `feat(app): Jira 알림 화면을 날짜 묶기·거르기·하나씩 읽음으로 바꾼다`

### Task 10: app — right-panel [Jira] tab (mockup D)
- [ ] This session's issue card (branch regex, site by project key from the fields cache, otherwise the first site), up to 3 unread notices, "내 담당 · 진행 중" (up to 5), and "큰 화면에서 모두 보기 →". Fetch once per expand or session change. A click opens the big view on that issue.
- [ ] Tests: branch → card, no card when there's no match, one fetch per expand, the click target.
- [ ] Commit `feat(app): 오른쪽 Jira 탭을 이 세션의 이슈와 요약으로 바꾼다`

### Task 11: finish
- [ ] `cargo fmt --all`, `cargo clippy --workspace --all-targets -- -D warnings`, `cargo test --workspace`; `cd app && flutter analyze && flutter test`.
- [ ] Manual (spec §6): the user's Jira lists, one status change, one mention comment (does the mentioned person get a Jira notification?), notices behaviour.
- [ ] Resolve or record the `[확인 필요]` items in DESIGN 13 (decision record).
- [ ] Issue + PR in English to `develop` (`Closes #N`).
