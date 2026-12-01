# M6.9 Dashboard Maintenance Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the app dashboard's token and cost views with session counts plus three panels: disk cleanup, worktree cleanup, and pitwall status.

**Architecture:** `pitwall-core::maintenance` measures and deletes files under fixed roots. It never reads file contents. `git.rs` reports and removes worktrees. The server exposes five REST endpoints that run only on request, with no timers. The Flutter dashboard calls them when it opens and when the user presses [다시 재기]. Server memory comes from a new runner channel method, not from a console program.

**Tech Stack:** Rust (std only, no new crates), axum 0.8, Flutter (Windows), C++ runner (Win32 `GetProcessMemoryInfo`).

**Spec:** `docs/DESIGN.md` → 9장 "M6.9 대시보드 개편" and the last two rows of 13장 결정 기록. Read both before starting.

## Global Constraints

- No new Rust dependencies. This PC cannot update `Cargo.lock`. Rust fmt, clippy and test results come from GitHub CI.
- No timers or polling. Measuring runs only on a dashboard open or on [다시 재기]. Only one measure or clean runs at a time; an overlapping request gets 409.
- Delete files only. Never delete an item's root folder. Never follow or delete symlinks, junctions or reparse points.
- Never touch `projects/*/memory/`, `settings.json`, `plugins/`, credentials, or `history.jsonl`.
- `claude_cache` folders: `paste-cache, shell-snapshots, debug, image-cache, todos, statsig, logs`.
- Days: only `7`, `14` or `30`. The default is 7. Any other value gets 400. Days are not stored.
- Keep the newest **3** `settings.json.pitwall-backup-*` files.
- Default checked items: `claude_cache`, `temp`, `pitwall_backups`.
- A file that fails to delete (in use, or no permission) is skipped and counted once. It is not retried.
- The app never runs `tasklist` or any other console program (DESIGN 7.2).
- The app no longer calls `GET /api/projects/:id/usage`. Server `usage.rs`, the usage API and `web/` stay unchanged.
- Commits use Conventional Commits with a Korean subject and end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- Flutter is at `C:\Users\GIT\dev\flutter\bin` and is not on PATH. Prepend it in PowerShell: `$env:Path = "C:\Users\GIT\dev\flutter\bin;$env:Path"`.

## Review Focus

1. **A junction inside `%TEMP%` that points at a user folder.** Expected: nothing outside `%TEMP%` is deleted, and the junction itself is left in place. Tested in Task 1 (`clean_never_follows_links`, plus a Windows `mklink /J` variant).
2. **A file held open by another process.** Expected: it is skipped, counted in `skipped_in_use`, and the other files are still deleted. Tested in Task 1 (`clean_skips_locked_file`, Windows only).
3. **A running session older than N days.** Expected: its transcript and checkpoint files stay. Tested in Task 1 (`protected_session_survives`) and Task 4 (the server passes live board session ids).
4. **`CLAUDE_CONFIG_DIR` or `~/.claude` is missing.** Expected: zero-filled rows with `root: null` and a 200, not a 500. Tested in Task 1 (`missing_roots_are_zero`) and Task 4.
5. **A worktree path from the request that is the main worktree or not in `git worktree list`.** Expected: 400, and git is never called. Tested in Task 2 (`remove_rejects_main_and_unknown`) and Task 4.

---

### Task 1: `pitwall-core::maintenance` — measure and clean disk items

**Files:**
- Create: `crates/pitwall-core/src/maintenance.rs` (tests in the same file, `#[cfg(test)] mod tests`)
- Modify: `crates/pitwall-core/src/lib.rs` (add `pub mod maintenance;`)
- Modify: `crates/pitwall-core/src/paths.rs` (add `claude_home`)
- Modify: `CLAUDE.md` (add `pitwall-core/src/maintenance.rs` to the exception list under "내부 파일 형식에 의존하지 않는다", with the same conditions as `usage.rs`: if a folder is missing or its layout changes, return 0 quietly and never break other features)

**Interfaces:**
- Produces:
  - `paths::claude_home() -> Option<PathBuf>`: returns `CLAUDE_CONFIG_DIR` if set, otherwise `home_dir()/.claude`.
  - `#[derive(Serialize, Deserialize, Clone, Copy, PartialEq, Eq, Hash, Debug)] #[serde(rename_all = "snake_case")] pub enum DiskItemId { ClaudeCache, ClaudeCheckpoints, ClaudeTranscripts, Temp, PitwallBackups }` with `pub const ALL: [DiskItemId; 5]` in that order.
  - `pub const ALLOWED_DAYS: [u32; 3] = [7, 14, 30];` and `pub const KEEP_BACKUPS: usize = 3;`
  - `pub struct DiskRoots { pub claude_home: Option<PathBuf>, pub temp: PathBuf }`
  - `#[derive(Serialize)] pub struct DiskItem { pub id: DiskItemId, pub root: Option<PathBuf>, pub total_bytes: u64, pub total_files: u64, pub removable_bytes: u64, pub removable_files: u64, pub protected_files: u64 }`
  - `#[derive(Serialize, Default)] pub struct CleanReport { pub removed_files: u64, pub removed_bytes: u64, pub skipped_in_use: u64, pub skipped_protected: u64 }`
  - `pub fn scan(roots: &DiskRoots, days: u32, protected: &HashSet<String>, now: SystemTime) -> Vec<DiskItem>` returns one row per `DiskItemId::ALL`.
  - `pub fn clean(roots: &DiskRoots, ids: &[DiskItemId], days: u32, protected: &HashSet<String>, now: SystemTime) -> CleanReport`. It re-selects targets itself and never trusts an earlier scan.

**Selection rules** (one private `fn candidates(...)` shared by `scan` and `clean`):
- `claude_cache`: every file under each cache folder, recursively. Age is the only filter.
- `claude_checkpoints`: files under `file-history/<sid>/`. The session id is the folder name `<sid>`.
- `claude_transcripts`: under `projects/<p>/`, the top-level `<sid>.jsonl` files and files inside `<sid>/` folders. The session id is the file stem or the folder name. Skip `memory/` entirely: do not count it and do not descend into it. Leave other top-level files alone.
- `temp`: every file under `temp`, recursively. After deleting, remove subfolders that are now empty and whose own mtime is older than N days, bottom-up, never the root.
- `pitwall_backups`: files in `claude_home` whose names contain `.pitwall-backup-`, sorted by name descending. Everything after the first `KEEP_BACKUPS` is removable. Age does not apply.
- Removable means mtime older than `now - days`. A protected session id, or an age inside the window, counts as `protected_files` for checkpoints and transcripts only.
- Use `symlink_metadata` everywhere. Skip any entry that is a symlink or, on Windows, has `FILE_ATTRIBUTE_REPARSE_POINT (0x400)` (via `std::os::windows::fs::MetadataExt::file_attributes`). Do not descend into it, delete it, or count it.
- Before each `remove_file`, check `paths::is_within(&canonical_parent, &root)`.

- [ ] **Step 1: Write failing tests** in `maintenance.rs`. Build fixtures in a `tempfile::tempdir()`. Set mtimes with `File::set_modified`. Tests:
  - `scan_counts_each_item`: 2 old and 1 new file in `paste-cache` → `claude_cache` total_files 3, removable_files 2.
  - `transcripts_skip_memory`: `projects/p/memory/MEMORY.md` (old) and `projects/p/a.jsonl` (old) → removable_files 1. After `clean`, MEMORY.md still exists.
  - `protected_session_survives`: `projects/p/s1.jsonl`, `projects/p/s1/tool-results/x` and `file-history/s1/f`, all old, with `protected = {"s1"}` → `clean` removes 0 of them, and `protected_files` is 2 for transcripts and 1 for checkpoints.
  - `backups_keep_newest_three`: 5 files `settings.json.pitwall-backup-2026120100000{1..5}` → removable_files 2, and after `clean` the files ending in 3, 4 and 5 remain.
  - `temp_removes_old_files_and_empty_old_dirs`: `t/a/old.tmp` with `a` set old → both gone, and `t` remains.
  - `roots_are_never_removed`: clean everything → each root directory still exists.
  - `missing_roots_are_zero`: `claude_home: None` and a nonexistent temp dir → 5 rows, all zero, claude rows have `root: None`.
  - `clean_never_follows_links`: on unix, a symlink in temp pointing at an outside dir with an old file → the outside file exists after clean. Under `#[cfg(windows)]`, the same with `cmd /C mklink /J`.
  - `clean_skips_locked_file` (`#[cfg(windows)]`): hold an old file open with `OpenOptionsExt::share_mode(0)` → `skipped_in_use == 1`, and a second old file is removed.
- [ ] **Step 2: Implement** `claude_home`, the types, `candidates`, `scan` and `clean` to the rules above.
- [ ] **Step 3: Update `CLAUDE.md`** with the exception line.
- [ ] **Step 4: Commit** `feat(core): 디스크 항목을 재고 기간이 지난 파일만 지우는 maintenance 모듈을 더한다`. Push, then check that CI `cargo fmt --check`, `clippy -D warnings` and `test` pass on Windows and Linux.

### Task 2: worktree report and removal in `git.rs`

**Files:**
- Modify: `crates/pitwall-core/src/git.rs` (functions and tests next to the existing `worktree_paths` tests, using `tests::init_repo`)

**Interfaces:**
- Produces:
  - `#[derive(Serialize, Debug, Clone, PartialEq)] pub struct WorktreeInfo { pub path: PathBuf, pub branch: Option<String>, pub merged: bool, pub dirty: bool, pub live_session: bool }`
  - `pub fn worktree_report(repo: &Path, live_workspaces: &[PathBuf]) -> Vec<WorktreeInfo>`: non-main, non-bare worktrees only. `live_session` is true when `paths::compare_key` matches any live workspace. `dirty` comes from `git status --porcelain` being non-empty. `merged` checks whether the branch is in `git branch --merged <base> --format=%(refname:short)`. `base` is the target of `refs/remotes/origin/HEAD` (from `git symbolic-ref --short`), else `origin/main` if it resolves, else the main worktree's current branch. No fetch.
  - `#[derive(Debug, thiserror::Error)] pub enum WorktreeRemoveError { #[error("not a removable worktree")] NotFound, #[error("worktree has uncommitted changes")] Dirty, #[error("{0}")] Git(String) }`
  - `pub struct RemoveOutcome { pub branch_deleted: bool, pub branch_error: Option<String> }`
  - `pub fn remove_worktree(repo: &Path, path: &Path, delete_branch: bool) -> Result<RemoveOutcome, WorktreeRemoveError>`. `path` must match (by `compare_key`) a non-main entry of `git worktree list`, otherwise `NotFound` and no git write. If dirty, return `Dirty`. Then run `git -C <repo> worktree remove <path>` with no `--force`. If `delete_branch` is set and the branch is known, run `git -C <repo> branch -d <branch>` (lowercase). A refusal fills `branch_error` but the result is still `Ok`.
- [ ] **Step 1: Failing tests**: `report_lists_non_main_with_flags` (one clean merged worktree, one with an untracked file → dirty), `report_marks_live_session`, `remove_rejects_main_and_unknown`, `remove_refuses_dirty`, `remove_clean_and_delete_merged_branch` (the worktree directory is gone and `git branch --list` no longer shows the branch), `branch_delete_refusal_is_reported` (unmerged branch with `delete_branch: true` → worktree removed, `branch_error` is Some).
- [ ] **Step 2: Implement.** Write commands use the existing `git_checked`. Reads use `git_readonly`.
- [ ] **Step 3: Commit** `feat(core): worktree 정리용 목록과 force 없는 지우기를 더한다`.

### Task 3: PTY stats

**Files:**
- Modify: `crates/pitwall-core/src/pty.rs`, `crates/pitwall-core/src/launch.rs`

**Interfaces:**
- Produces: `#[derive(Serialize, Debug, Default, PartialEq)] pub struct PtyStats { pub live: usize, pub exited: usize, pub ring_bytes: usize }`, `PtyManager::stats(&self) -> PtyStats` (`exited` is the length of `shared.exited`; `ring_bytes` is the sum of `RingBuffer::len`), and `Launcher::pty_stats(&self) -> PtyStats`.
- [ ] **Step 1: Failing test** `stats_count_live_exited_and_bytes`: spawn one shell that exits after echoing, and one that waits on stdin → after the exit, `live 1, exited 1, ring_bytes > 0`.
- [ ] **Step 2: Implement.** **Step 3: Commit** `feat(core): PTY 수와 링버퍼 합계를 알려 준다`.

### Task 4: server endpoints

**Files:**
- Modify: `crates/pitwall-cli/src/server/mod.rs` (AppState fields, routes, tests in the existing `mod tests`)
- Modify: `crates/pitwall-cli/src/server/api.rs` (handlers)
- Modify: `docs/DESIGN.md` 6.1 (add the five endpoints in one block, copied from 9장 M6.9 "API")

**Interfaces:**
- Consumes: everything from Tasks 1–3.
- Produces (AppState): `pub claude_home: Option<PathBuf>` (default `paths::claude_home()`), `pub temp_dir: PathBuf` (default `std::env::temp_dir()`), `pub started_at: std::time::Instant`, `pub maintenance_busy: Arc<AtomicBool>`.
- Routes:
  - `GET /api/maintenance/disk?days=` → `{ days, items: [DiskItem] }`. `days` is optional and defaults to 7.
  - `POST /api/maintenance/disk/clean` with body `{ ids: [DiskItemId], days }` → `CleanReport`.
  - `GET /api/maintenance/worktrees` → `{ projects: [{ project_id, worktrees: [WorktreeInfo] }] }`, for every registered project, in board order.
  - `POST /api/maintenance/worktrees/remove` with body `{ project_id, path, delete_branch }` → 200 `{ branch_deleted, branch_error }`, 400 for `NotFound`, 409 `{error}` for `Dirty` or a live session at that path, 404 for an unknown project.
  - `GET /api/status` → `{ pid: std::process::id(), uptime_secs, sessions_live, sessions_ended, ptys_live, ptys_exited, ring_bytes }`.
- The protected set is the ids of `board.sessions(None)` whose `!status.is_terminal()`. Leave a `// M6.3: 이어서 하기 목록도 여기에 더한다` comment at that spot. M6.3 is not on main yet; when it lands, its session ids join the set.
- Disk scan and clean go through the existing `blocking(...)`. Guard them with `maintenance_busy.compare_exchange(false, true)`: on failure return 409, and always reset when done.
- Days not in `ALLOWED_DAYS` → 400.
- [ ] **Step 1: Failing tests** (the existing router test style with a token): `disk_scan_returns_five_rows`, `disk_bad_days_is_400`, `disk_clean_removes_and_reports` (temp root pointed at a tempdir), `disk_busy_is_409` (set the flag beforehand), `worktree_remove_main_is_400`, `status_reports_pid_and_counts`, `maintenance_requires_token` (401 without a token).
- [ ] **Step 2: Implement.** **Step 3: Update DESIGN 6.1.** **Step 4: Commit** `feat(cli): 디스크·worktree·상태 관리 API를 더한다`.

### Task 5: runner `processMemory`

**Files:**
- Modify: `app/windows/runner/desktop_channel.cpp` (a new branch next to `processImageName`, with the same pid argument parsing)
- Modify: `app/lib/server/process_ops.dart` (`ProcessOps` interface and `SystemProcessOps`)
- Test: the existing `process_ops` test file under `app/test/server/` (create one if none exists)

**Interfaces:**
- Produces: the channel method `processMemory {pid}`, which returns an int64 `WorkingSetSize`, or null when `OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION)` or `GetProcessMemoryInfo` fails. Link `psapi` if `K32GetProcessMemoryInfo` is not already available. On the Dart side, `Future<int?> processMemory(int pid)` returns null on `PlatformException` or `MissingPluginException`.
- [ ] **Step 1: Failing Dart test** with `TestDefaultBinaryMessengerBinding` mocking the channel: it returns 12345 → 12345, and throws → null.
- [ ] **Step 2: Implement** the Dart and C++ sides. **Step 3:** `flutter analyze` (0 issues) and `flutter test test/server`. Run `flutter build windows --debug` to check that the C++ compiles. **Step 4: Commit** `feat(app): runner 채널로 프로세스 메모리를 잰다`.

### Task 6: app API client for maintenance

**Files:**
- Create: `app/lib/api/maintenance.dart` (types and parsers, in the style of `project_types.dart`)
- Modify: `app/lib/api/client.dart`
- Test: `app/test/api/maintenance_test.dart`

**Interfaces:**
- Produces: `enum DiskItemId { claudeCache, claudeCheckpoints, claudeTranscripts, temp, pitwallBackups }` with wire names `claude_cache`, `claude_checkpoints`, `claude_transcripts`, `temp`, `pitwall_backups`. Classes `DiskItem`, `DiskScan {days, items}`, `CleanReport`, `WorktreeInfo`, `ProjectWorktrees`, `ServerStatus`, and `RemoveWorktreeResult {branchDeleted, branchError}`. Client methods: `Future<DiskScan> diskScan(int days)`, `Future<CleanReport> cleanDisk(Set<DiskItemId> ids, int days)`, `Future<List<ProjectWorktrees>> worktrees()`, `Future<RemoveWorktreeResult> removeWorktree(String projectId, String path, {required bool deleteBranch})`, `Future<ServerStatus> status()`. Errors use the existing client error type.
- [ ] **Step 1: Failing parser tests** on fixed JSON samples matching Task 4. Unknown ids are dropped. Missing numbers become 0.
- [ ] **Step 2: Implement.** **Step 3:** analyze and test. **Step 4: Commit** `feat(app): 관리 API 타입과 클라이언트를 더한다`.

### Task 7: dashboard rework

**Files:**
- Modify: `app/lib/ui/dashboard.dart` (remove the token tiles, the cost note, the model panel and the project panels; keep the session count tiles, which are 입력 대기 · 작업 중 · 완료 using the existing `countByGroup` rules)
- Create: `app/lib/ui/dashboard_maintenance.dart` (`DiskPanel`, `WorktreePanel`, `PitwallPanel`, reusing `DashPanel`)
- Create: `app/lib/state/maintenance_loader.dart` (loads scan, worktrees and status together; drops late responses as `UsageLoader` does; exposes `refresh({int? days})`, `clean(...)` and `removeWorktree(...)`)
- Delete once unused: `app/lib/ui/dashboard_projects.dart`, `app/lib/ui/dashboard_token_chart.dart`, `app/lib/state/usage_loader.dart`, `app/lib/state/dashboard_tokens.dart`, `app/lib/api/usage.dart`, `BoardController.fetchUsage`, and their tests. Check every reference with Grep first. Keep anything still referenced.
- Modify: `app/lib/i18n/strings.dart`, `en.dart`, `ko.dart`
- Test: `app/test/ui/dashboard_test.dart` (rewrite) and `app/test/state/maintenance_loader_test.dart`

**Behavior** (spec 9장 M6.9 "앱 화면"):
- Disk panel: a days dropdown (7/14/30). One row per item with its name, total size, removable size and file count, the protected count (checkpoints and transcripts only), and a checkbox. Default checks: cache, temp, backups. [선택 항목 정리] is disabled when nothing is checked or nothing is removable.
- Confirm dialog (`dialog_kit`): ko `"{size}, 파일 {n}개를 바로 삭제합니다. 되돌릴 수 없고, 지운 세션은 이어서 하기(resume)·되돌리기(rewind)를 할 수 없습니다."`, en `"Permanently delete {n} files ({size}). This cannot be undone, and deleted sessions can no longer be resumed or rewound."`
- Result line: ko `"{n}개 지움, {m}개는 사용 중이라 건너뜀"`, en `"Deleted {n}, skipped {m} in use"`. Re-scan after cleaning.
- Worktree panel: rows with path, branch, a 합쳐짐 badge, and either a 변경 있음 or 세션 실행 중 reason that disables [지우기]. A "브랜치도 지우기" checkbox is shown only when merged and is off by default. Show `branchError` inline if present.
- Pitwall panel: app memory (`ProcessInfo.currentRss`), server memory (`processMemory(runtime.pid)`, or "알 수 없음" when null), terminal count `ptys_live` with `ptys_exited` beside it, uptime, and session counts. A [다시 재기] button in the dashboard head reloads all three panels.
- Byte formatting: use an existing helper if one exists, otherwise add `formatBytes(int) -> String` (KB/MB/GB, one decimal) in `common.dart`.
- [ ] **Step 1: Failing widget tests**: `no_token_or_cost_text` (no "토큰", "비용" or "token"/"cost" strings, and the usage endpoint is never called), `disk_rows_and_default_checks`, `clean_shows_confirm_then_result`, `worktree_dirty_disables_remove`, `pitwall_panel_unknown_server_memory`, and `maintenance_loader_drops_late_response`.
- [ ] **Step 2: Implement** the panels and loader, delete the dead code, and add the strings.
- [ ] **Step 3:** `flutter analyze` (0 issues) and `flutter test` (all).
- [ ] **Step 4:** Add the completion criteria ①–⑧ from the spec as an M6.9 checklist in `docs/manual-test.md`.
- [ ] **Step 5: Commit** `feat(app): 대시보드에서 토큰·비용을 빼고 디스크·worktree·pitwall 패널을 둔다`.

### Task 8: finish

- [ ] Open a GitHub issue in English (problem, plan, follow-ups) and a PR in English with `Closes #N`, both through Chrome, since `gh` is not installed.
- [ ] Wait for CI to pass, then report each M6.9 completion criterion ①–⑧ with its result. Mark the ones that need the manual run (①, ⑥, ⑦) as such.
