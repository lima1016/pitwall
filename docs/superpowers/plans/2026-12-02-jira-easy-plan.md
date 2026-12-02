# Jira 쉽게 쓰기 (M6.5-J3) Implementation Plan

> **For agentic workers:** Use superpowers:subagent-driven-development or superpowers:executing-plans. Track steps with `- [ ]`.

**Goal:** Add the M6.5-J3 Jira improvements on top of J2. The developer gets "my work" in three columns, quick-view chips and session links. PM/PL get a team overview. Everyone can change an issue's assignee.

**Spec:** `docs/superpowers/specs/2026-12-02-jira-easy-design.md`. **Mockup:** `docs/mockups/jira-easy.html`. **DESIGN.md:** 6.1 rows (boards, flagged-field, team, assignable, assignee) and M6.5-J3 are already written.

**Rules (CLAUDE.md):** test first. Rust: `cargo fmt`, `cargo clippy --workspace --all-targets -- -D warnings`, `cargo test --workspace`. App: `flutter analyze` (0 warnings) and `flutter test` from `app/`. Small Conventional Commits. No new crates or Flutter packages. Keep `lib/` strings in i18n (`app/lib/i18n/`), with no Korean literals in code. Never log JQL, comment bodies or tokens. Writes go out once, when the user clicks, with no retry.

**Out of scope here:** the sidebar view menu, removing the top-bar buttons, and the single sidebar (spec §12 step 2, a separate branch after `feat/sidebar-refresh`).

## Task 1: core pure functions (`crates/pitwall-core/src/jira/workspace/team.rs` + `ops.rs`)
- [ ] Board parsing (`/rest/agile/1.0/board` values → `{id,name,type,project_key?}`), active-sprint pick (earliest `startDate`), board configuration filter id.
- [ ] Scope JQL: scrum `sprint = <id>`; kanban `filter = <id> AND (statusCategory != Done OR resolved >= -14d)`.
- [ ] Flagged field finder from `/rest/api/2/field` (custom multicheckboxes named `Flagged`) → `cf[<num>]`.
- [ ] Stalled clause builder (flag field and/or status ids; empty → None).
- [ ] Team counting from issue rows: category counts, stalled, overdue (today passed in), unassigned, stale (in-progress, updated older than 14 days), people (category counts, stalled, overdue, up to 30 issue rows each), attention top 20 in spec order. 500-issue cap → `TooMany`.
- [ ] Assignee body: Cloud `{"accountId":id}`, Server `{"name":id}`; id check reuses `mention::is_mention_id`.
- [ ] Unit tests for each.

## Task 2: core ops + server routes
- [ ] ops: `boards` (cached 30 min with fields), `flagged_field`, `team` (100 per page, up to 5 pages, fields minimal + flag id, ROW fields needed for attention), `assignable` (`/user/assignable/search`, Cloud `query`, Server `username`, max 10), `assign` (PUT, write rules = J2 `do_transition`: one try, timeout → `unknown_result`).
- [ ] server `jira_workspace.rs` + routes in `server/mod.rs`: `GET /boards`, `GET /flagged-field`, `POST /team` (body limit as other writes), `GET /issues/{key}/assignable?q=`, `PUT /issues/{key}/assignee`. Errors map like J2 + `too_many` 422, `no_active_sprint` 404.
- [ ] Tests with the existing fake JiraHttp: 401 without token, bad key/id 400, too_many, no retry on assignee timeout.

## Task 3: app API (`app/lib/api/jira_types.dart`, `client.dart`)
- [ ] Types: `JiraBoard`, `JiraTeam` (scope, counts, people with issues, attention), methods on `JiraWorkspaceApi` + `PitwallApi`: `boards`, `flaggedField`, `team`, `assignable`, `assign`.
- [ ] Parsing tests.

## Task 4: app state
- [ ] `state/jira_query.dart`: quick chips enum → JQL fragments; stalled clause; combine with existing `buildJql`.
- [ ] `state/jira_my_work.dart`: three columns (in progress / waiting = notices ∪ my stalled, de-duplicated / next = sprint todo with `openSprints()` fallback), 20 per page, load more, discard late responses.
- [ ] `state/jira_session_link.dart`: map issue key → most urgent session (+N) from BoardController sessions by branch `issue-<KEY>(-…)`.
- [ ] `state/jira_team.dart`: boards, selected boards (`app_settings.json` `jira_team_boards`, max 5), team load, too_many / no sprint states.
- [ ] Settings: `jira_stalled_statuses` per site.
- [ ] `JiraNav` gains `JiraNavMyWork` (default) and `JiraNavTeam(boardId)`.
- [ ] Tests.

## Task 5: app UI: my work + quick chips + session chips
- [ ] `ui/jira/jira_my_work.dart`: three columns (each scrolls) / tabs under 760px; cards; "open as table".
- [ ] Quick chip row above J2 filters; epic grouping in list; "pitwall session" column (hidden when narrow).
- [ ] Session chip widget; detail top line.
- [ ] Widget tests incl. light/dark, ko/en overflow.

## Task 6: app UI: team overview
- [ ] Nav "Team" section with board picker; `ui/jira/jira_team.dart` (KPI tiles, people, attention), person summary in right pane, click-through to list with JQL.
- [ ] Widget tests.

## Task 7: app UI: assignee picker + stalled settings
- [ ] Detail assignee picker (debounce 300ms, one write, lock while sending, 403 message).
- [ ] Settings → connected accounts → Jira site: "Statuses that count as stalled" multi-select.
- [ ] Tests.

## Task 8: wrap-up
- [ ] `docs/manual-test.md` M6.5-J3 items, full checks, PR to `develop`.
