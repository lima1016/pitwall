use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::{Duration, Instant};

use jiff::Timestamp;
use uuid::Uuid;

use super::*;
use crate::agent::Agent;
use crate::events::BoardEvent;
use crate::git;
use crate::hooks::{HookKind, HookPayload};
use crate::launch::Launcher;
use crate::session::registry::Board;
use crate::session::{Session, Status};

fn at(min: i64) -> Timestamp {
    "2026-11-30T09:00:00Z".parse::<Timestamp>().unwrap() + jiff::SignedDuration::from_mins(min)
}

fn record(tag: Uuid, session_id: Option<&str>, last: i64) -> SessionRecord {
    SessionRecord {
        tag,
        session_id: session_id.map(str::to_owned),
        project_id: Some("p1".into()),
        workspace: PathBuf::from("/w/app"),
        location: LocationKind::MainFolder,
        branch: Some("main".into()),
        started_at: at(0),
        last_at: at(last),
        last_status: "working".into(),
        resumed_from: None,
        prompted: true,
        name: None,
        agent: Agent::Claude,
    }
}

fn store_in(dir: &Path) -> SessionStore {
    SessionStore::load(dir.join(FILE_NAME)).0
}

// ---- 형식 검사 ----

#[test]
fn session_id_format_allows_only_safe_ids() {
    for ok in [
        "0b6c5f5e-6d3a-4c0b-9a51-3f1f0c2d9e7a",
        "abc",
        "A_b-9",
        &"a".repeat(128),
    ] {
        assert!(is_safe_session_id(ok), "{ok:?}");
    }
    for bad in [
        "",
        "-r",
        "--resume",
        "_x",
        "a b",
        "a&calc",
        "100%",
        "a\"b",
        "a\nb",
        "a/b",
        "a\\b",
        "a.b",
        "한글",
        &"a".repeat(129),
    ] {
        assert!(!is_safe_session_id(bad), "{bad:?}");
    }
}

// ---- 저장과 읽기 ----

#[test]
fn missing_file_loads_empty() {
    let dir = tempfile::tempdir().unwrap();
    let (store, outcome) = SessionStore::load(dir.path().join(FILE_NAME));
    assert_eq!(outcome, LoadOutcome::Missing);
    assert!(store.records().is_empty());
}

#[test]
fn save_and_load_round_trip() {
    let dir = tempfile::tempdir().unwrap();
    let mut store = store_in(dir.path());
    let a = record(Uuid::new_v4(), Some("s-a"), 1);
    assert!(store.upsert(a.clone()));
    store.save().unwrap();

    let (loaded, outcome) = SessionStore::load(dir.path().join(FILE_NAME));
    assert_eq!(outcome, LoadOutcome::Loaded);
    assert_eq!(loaded.records(), &[a]);

    let text = std::fs::read_to_string(dir.path().join(FILE_NAME)).unwrap();
    let v: serde_json::Value = serde_json::from_str(&text).unwrap();
    assert_eq!(v["version"], 1);
    assert_eq!(v["sessions"][0]["session_id"], "s-a");
    assert_eq!(v["sessions"][0]["location"], "main_folder");
}

#[test]
fn save_is_atomic_and_leaves_no_temp_file() {
    let dir = tempfile::tempdir().unwrap();
    let mut store = store_in(&dir.path().join("nested"));
    store.upsert(record(Uuid::new_v4(), Some("s"), 1));
    // 폴더가 없어도 만든다.
    store.save().unwrap();
    let names: Vec<String> = std::fs::read_dir(dir.path().join("nested"))
        .unwrap()
        .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
        .collect();
    assert_eq!(names, vec![FILE_NAME.to_owned()]);

    // 이전 쓰기가 끊겨 남은(1분 넘은) 임시 파일은 다음 쓰기가 치운다.
    let tmp = dir.path().join("nested").join(format!("{FILE_NAME}.tmp"));
    std::fs::write(&tmp, "garbage").unwrap();
    std::fs::OpenOptions::new()
        .write(true)
        .open(&tmp)
        .unwrap()
        .set_modified(std::time::SystemTime::now() - Duration::from_secs(120))
        .unwrap();
    store.upsert(record(Uuid::new_v4(), Some("t"), 2));
    store.save().unwrap();
    assert!(!tmp.exists());
    let (loaded, _) = SessionStore::load(dir.path().join("nested").join(FILE_NAME));
    assert_eq!(loaded.records().len(), 2);
}

#[test]
fn broken_file_is_backed_up_not_overwritten() {
    for content in [
        "{ not json",
        r#"{"version": 2, "sessions": []}"#,
        r#"["a"]"#,
    ] {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join(FILE_NAME);
        std::fs::write(&path, content).unwrap();
        let (mut store, outcome) = SessionStore::load(path.clone());
        let LoadOutcome::Broken {
            backup: Some(backup),
        } = outcome
        else {
            panic!("{outcome:?}")
        };
        assert!(store.records().is_empty());
        assert_eq!(std::fs::read_to_string(&backup).unwrap(), content);
        let name = backup.file_name().unwrap().to_string_lossy().into_owned();
        assert!(
            name.starts_with("sessions.broken-") && name.ends_with(".json"),
            "{name}"
        );
        assert_eq!(backup.parent(), path.parent());
        // 새로 쓰면 원래 이름에 새 파일이 생기고 백업은 그대로다.
        store.upsert(record(Uuid::new_v4(), Some("s"), 1));
        store.save().unwrap();
        assert_eq!(std::fs::read_to_string(&backup).unwrap(), content);
        assert_eq!(SessionStore::load(path).1, LoadOutcome::Loaded);
    }
}

/// 깨진 파일 백업은 최근 3개만 남긴다.
#[test]
fn broken_backups_keep_newest_three() {
    let dir = tempfile::tempdir().unwrap();
    for i in 1..=4 {
        let old = dir
            .path()
            .join(format!("sessions.broken-2020010{i}T000000.000Z.json"));
        std::fs::write(old, "x").unwrap();
    }
    let path = dir.path().join(FILE_NAME);
    std::fs::write(&path, "{ not json").unwrap();
    let (_, outcome) = SessionStore::load(path);
    let LoadOutcome::Broken {
        backup: Some(backup),
    } = outcome
    else {
        panic!("{outcome:?}")
    };
    let mut names: Vec<String> = std::fs::read_dir(dir.path())
        .unwrap()
        .flatten()
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .collect();
    names.sort();
    assert_eq!(names.len(), 3, "{names:?}");
    assert!(backup.exists());
    assert!(names.contains(&"sessions.broken-20200104T000000.000Z.json".to_string()));
}

#[test]
fn bad_entries_are_skipped_and_unknown_fields_ignored() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join(FILE_NAME);
    let good = record(Uuid::new_v4(), Some("ok"), 1);
    let mut good_json = serde_json::to_value(&good).unwrap();
    good_json["future_field"] = "x".into();
    let doc = serde_json::json!({
        "version": 1,
        "sessions": [good_json, {"tag": "not-a-uuid"}, 42],
        "extra": true
    });
    std::fs::write(&path, doc.to_string()).unwrap();
    let (store, outcome) = SessionStore::load(path);
    assert_eq!(outcome, LoadOutcome::Loaded);
    assert_eq!(store.records(), &[good]);
}

#[test]
fn keeps_at_most_fifty_dropping_oldest() {
    let dir = tempfile::tempdir().unwrap();
    let mut store = store_in(dir.path());
    let tags: Vec<Uuid> = (0..MAX_RECORDS + 5).map(|_| Uuid::new_v4()).collect();
    for (i, tag) in tags.iter().enumerate() {
        store.upsert(record(*tag, Some(&format!("s{i}")), i as i64));
    }
    assert_eq!(store.records().len(), MAX_RECORDS);
    // 최근 순이고, 가장 오래된 5개가 빠졌다.
    assert_eq!(store.records()[0].tag, *tags.last().unwrap());
    assert!(!store.records().iter().any(|r| r.tag == tags[4]));
    assert!(store.records().iter().any(|r| r.tag == tags[5]));

    store.save().unwrap();
    // 손으로 늘린 파일도 읽을 때 자른다.
    let path = dir.path().join(FILE_NAME);
    let mut v: serde_json::Value =
        serde_json::from_str(&std::fs::read_to_string(&path).unwrap()).unwrap();
    let extra = serde_json::to_value(record(Uuid::new_v4(), Some("old"), -10)).unwrap();
    v["sessions"].as_array_mut().unwrap().push(extra);
    std::fs::write(&path, v.to_string()).unwrap();
    let (loaded, _) = SessionStore::load(path);
    assert_eq!(loaded.records().len(), MAX_RECORDS);
    assert!(
        !loaded
            .records()
            .iter()
            .any(|r| r.session_id.as_deref() == Some("old"))
    );
}

#[test]
fn upsert_reports_only_meaningful_changes() {
    let dir = tempfile::tempdir().unwrap();
    let mut store = store_in(dir.path());
    let tag = Uuid::new_v4();
    let mut r = record(tag, None, 1);
    assert!(store.upsert(r.clone()), "새 기록");
    r.last_at = at(2);
    r.last_status = "idle".into();
    assert!(
        !store.upsert(r.clone()),
        "살아 있는 상태끼리 바뀐 것은 쓰지 않는다"
    );
    r.session_id = Some("s1".into());
    assert!(store.upsert(r.clone()), "id 묶기");
    r.last_status = "ended".into();
    assert!(store.upsert(r.clone()), "끝남");
    r.last_status = "stopped".into();
    assert!(store.upsert(r.clone()), "다른 끝남");
    r.last_status = "starting".into();
    assert!(store.upsert(r.clone()), "끝남에서 살아남");
    r.branch = Some("other".into());
    assert!(store.upsert(r.clone()), "브랜치");
    r.name = Some("로그인".into());
    assert!(store.upsert(r.clone()), "이름");
    assert_eq!(store.records().len(), 1);
}

#[test]
fn same_session_id_keeps_only_newest_and_resume_replaces_origin() {
    let dir = tempfile::tempdir().unwrap();
    let mut store = store_in(dir.path());
    let (a, b, c) = (Uuid::new_v4(), Uuid::new_v4(), Uuid::new_v4());
    store.upsert(record(a, Some("s1"), 1));
    store.upsert(record(b, Some("s1"), 2));
    assert_eq!(store.records().len(), 1);
    assert_eq!(store.records()[0].tag, b);

    // 이어서 띄운 세션이 새 id를 받으면 원래 기록을 지운다.
    let mut resumed = record(c, None, 3);
    resumed.resumed_from = Some("s1".into());
    store.upsert(resumed.clone());
    assert_eq!(
        store.records().len(),
        2,
        "id를 받기 전에는 원래 기록을 둔다"
    );
    resumed.session_id = Some("s2".into());
    store.upsert(resumed);
    assert_eq!(store.records().len(), 1);
    assert_eq!(store.records()[0].session_id.as_deref(), Some("s2"));
}

#[test]
fn remove_session_id_drops_all_matching() {
    let dir = tempfile::tempdir().unwrap();
    let mut store = store_in(dir.path());
    store.upsert(record(Uuid::new_v4(), Some("s1"), 1));
    store.upsert(record(Uuid::new_v4(), Some("s2"), 2));
    assert!(store.remove_session_id("s1"));
    assert!(!store.remove_session_id("s1"));
    assert_eq!(store.records().len(), 1);
}

// ---- 보드에서 기록하기 ----

struct Fixture {
    _dir: tempfile::TempDir,
    root: PathBuf,
    repo: PathBuf,
    board: Arc<Board>,
    project_id: String,
}

fn fixture() -> Fixture {
    let dir = tempfile::tempdir().unwrap();
    let root = paths::normalize(dir.path());
    let repo = git::tests::init_repo(&root);
    let board = Arc::new(Board::load(root.join("config.toml")).unwrap());
    let project_id = board.add_project(&repo).unwrap().id;
    Fixture {
        _dir: dir,
        root,
        repo,
        board,
        project_id,
    }
}

fn hook(board: &Board, kind: HookKind, json: serde_json::Value, tag: Option<Uuid>) {
    let payload = HookPayload::parse(json.to_string().as_bytes()).unwrap();
    board.handle_hook_tagged(kind, &payload, tag, Timestamp::now());
}

fn owned(f: &Fixture, sid: &str) -> (Uuid, Session) {
    let tag = Uuid::new_v4();
    f.board
        .register_owned(tag, f.repo.clone(), Some("main".into()), Timestamp::now());
    hook(
        &f.board,
        HookKind::SessionStart,
        serde_json::json!({"session_id": sid, "cwd": f.repo}),
        Some(tag),
    );
    let s = f
        .board
        .sessions(None)
        .into_iter()
        .find(|s| s.origin.tag() == tag)
        .unwrap();
    (tag, s)
}

fn observe_all(r: &Restore, board: &Board) {
    for s in board.sessions(None) {
        r.observe(&s, board).unwrap();
    }
}

#[test]
fn observe_records_owned_session() {
    let f = fixture();
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    let tag = Uuid::new_v4();
    let s = f
        .board
        .register_owned(tag, f.repo.clone(), Some("main".into()), Timestamp::now());
    assert!(r.observe(&s, &f.board).unwrap(), "만들 때 쓴다");
    observe_all(&r, &f.board);
    let (store, _) = SessionStore::load(f.root.join(FILE_NAME));
    assert_eq!(store.records().len(), 1);
    let rec = &store.records()[0];
    assert_eq!(rec.tag, tag);
    assert_eq!(rec.session_id, None, "묶이기 전에는 id가 없다");
    assert_eq!(rec.project_id.as_deref(), Some(f.project_id.as_str()));
    assert_eq!(rec.location, LocationKind::MainFolder);
    assert_eq!(rec.last_status, "starting");
    assert_eq!(rec.name, None);
    // 이름을 바꾸면 기록에도 남는다.
    let renamed = f.board.rename(&tag.to_string(), Some("로그인")).unwrap();
    assert!(
        r.observe(&renamed, &f.board).unwrap(),
        "이름은 쓸 만한 차이"
    );
    let (store, _) = SessionStore::load(f.root.join(FILE_NAME));
    assert_eq!(store.records()[0].name.as_deref(), Some("로그인"));
}

#[test]
fn observe_follows_binding_worktree_and_end() {
    let f = fixture();
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    let wt = f.root.join("app-x");
    git::add_worktree(&f.repo, &wt, "x").unwrap();
    let tag = Uuid::new_v4();
    let s = f.board.register_owned(
        tag,
        paths::normalize(&wt),
        Some("x".into()),
        Timestamp::now(),
    );
    r.observe(&s, &f.board).unwrap();
    hook(
        &f.board,
        HookKind::SessionStart,
        serde_json::json!({"session_id": "sid-1", "cwd": wt}),
        Some(tag),
    );
    observe_all(&r, &f.board);
    f.board.process_exited(tag, true, Timestamp::now());
    observe_all(&r, &f.board);

    let (store, _) = SessionStore::load(f.root.join(FILE_NAME));
    let rec = &store.records()[0];
    assert_eq!(rec.session_id.as_deref(), Some("sid-1"));
    assert_eq!(rec.location, LocationKind::Worktree);
    assert_eq!(rec.branch.as_deref(), Some("x"));
    assert_eq!(rec.last_status, "ended");
    assert_eq!(paths::compare_key(&rec.workspace), paths::compare_key(&wt));
}

#[test]
fn prompts_and_tool_input_never_reach_the_file() {
    let f = fixture();
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    let (tag, _) = owned(&f, "sid-secret");
    hook(
        &f.board,
        HookKind::UserPromptSubmit,
        serde_json::json!({"session_id": "sid-secret", "cwd": f.repo,
            "prompt": "SECRET-PROMPT-1234"}),
        Some(tag),
    );
    hook(
        &f.board,
        HookKind::PreToolUse,
        serde_json::json!({"session_id": "sid-secret", "cwd": f.repo,
            "tool_name": "Bash", "tool_input": {"command": "echo SECRET-TOOL-5678"}}),
        Some(tag),
    );
    let s = f.board.sessions(None).remove(0);
    assert!(s.last_prompt.is_some() || s.current_activity.is_some());
    observe_all(&r, &f.board);
    f.board.process_exited(tag, true, Timestamp::now());
    observe_all(&r, &f.board);
    let text = std::fs::read_to_string(f.root.join(FILE_NAME)).unwrap();
    assert!(text.contains("sid-secret"));
    assert!(!text.contains("SECRET-PROMPT"), "{text}");
    assert!(!text.contains("SECRET-TOOL"), "{text}");
}

// ---- 이어서 할 수 있는 조건 ----

fn seed(f: &Fixture, recs: &[SessionRecord]) {
    let mut store = SessionStore::load(f.root.join(FILE_NAME)).0;
    for r in recs {
        store.upsert(r.clone());
    }
    store.save().unwrap();
}

fn rec_for(f: &Fixture, sid: Option<&str>, last: i64) -> SessionRecord {
    SessionRecord {
        project_id: Some(f.project_id.clone()),
        workspace: f.repo.clone(),
        ..record(Uuid::new_v4(), sid, last)
    }
}

fn ids(list: &[Resumable]) -> Vec<String> {
    list.iter().map(|r| r.session_id.clone()).collect()
}

#[test]
fn resumable_conditions() {
    let f = fixture();
    let gone = f.root.join("deleted-worktree");
    let mut no_folder = rec_for(&f, Some("no-folder"), 5);
    no_folder.workspace = gone;
    let mut other_project = rec_for(&f, Some("other-project"), 6);
    other_project.project_id = Some("nope".into());
    let mut unsafe_id = rec_for(&f, None, 7);
    unsafe_id.session_id = Some("-rf".into());
    seed(
        &f,
        &[
            rec_for(&f, Some("ok-old"), 1),
            rec_for(&f, Some("ok-new"), 3),
            rec_for(&f, None, 4),
            no_folder,
            other_project,
            unsafe_id,
            rec_for(&f, Some("live"), 8),
        ],
    );
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    // 지금 살아 있는 세션과 겹친다 (다른 탭에서 이미 이어서 열었다).
    let (live_tag, _) = owned(&f, "live");
    let list = r.list(&f.board);
    assert_eq!(ids(&list), vec!["ok-new", "ok-old"]);
    assert_eq!(list[0].location, LocationKind::MainFolder);
    assert_eq!(list[0].project_id, f.project_id);

    // 살아 있던 세션이 끝나면 다시 보인다.
    hook(
        &f.board,
        HookKind::SessionEnd,
        serde_json::json!({"session_id": "live", "cwd": f.repo}),
        Some(live_tag),
    );
    assert_eq!(ids(&r.list(&f.board)), vec!["live", "ok-new", "ok-old"]);
}

#[test]
fn resumable_carries_the_record_tag() {
    // 앱이 분할 배치의 옛 탭(key = tag)을 찾는다 (DESIGN.md M6.3 잠든 탭).
    let f = fixture();
    let rec = rec_for(&f, Some("sid-a"), 1);
    let tag = rec.tag;
    seed(&f, &[rec]);
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    let list = r.list(&f.board);
    assert_eq!(list.len(), 1);
    assert_eq!(list[0].tag, tag);
    let json = serde_json::to_value(&list[0]).unwrap();
    assert_eq!(json["tag"], serde_json::json!(tag.to_string()));
}

fn prompt(f: &Fixture, sid: &str, tag: Uuid) {
    hook(
        &f.board,
        HookKind::UserPromptSubmit,
        serde_json::json!({"session_id": sid, "cwd": f.repo, "prompt": "hi"}),
        Some(tag),
    );
}

/// 2026-12-02: 이번 실행에서 크래시(`failed`)로 끝난 세션은 서버를 다시 켜지 않고 바로 목록에 나온다.
#[test]
fn sessions_failed_this_run_become_resumable() {
    let f = fixture();
    let (r, outcome) = Restore::open(f.root.join(FILE_NAME));
    assert_eq!(outcome, LoadOutcome::Missing);
    let (tag, _) = owned(&f, "this-run");
    prompt(&f, "this-run", tag);
    observe_all(&r, &f.board);
    assert!(r.list(&f.board).is_empty(), "살아 있는 동안은 목록에 없다");
    f.board.process_exited(tag, false, Timestamp::now());
    observe_all(&r, &f.board);
    assert_eq!(ids(&r.list(&f.board)), vec!["this-run"]);
    // 다시 켜도 그대로 하나.
    let (r2, _) = Restore::open(f.root.join(FILE_NAME));
    assert_eq!(ids(&r2.list(&f.board)), vec!["this-run"]);
}

/// 2026-12-02 사용자 결정: 사용자가 끝낸 세션([중지]·앱 종료 [모두 끄기] = `stopped`,
/// `/exit` 등 정상 종료 = `ended`)은 끝난 작업이다. 이번 실행에서도, 다시 켜도 목록에 없다.
#[test]
fn sessions_the_user_ended_are_not_resumable() {
    let f = fixture();
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    let (stopped, _) = owned(&f, "stopped");
    prompt(&f, "stopped", stopped);
    let (exited, _) = owned(&f, "exited");
    prompt(&f, "exited", exited);
    observe_all(&r, &f.board);
    f.board
        .stop(&stopped.to_string(), Timestamp::now())
        .unwrap();
    f.board.process_exited(exited, true, Timestamp::now());
    observe_all(&r, &f.board);
    assert!(r.list(&f.board).is_empty(), "{:?}", ids(&r.list(&f.board)));
    // 기록은 파일에 남는다(디스크 정리 보호). 목록에만 없다.
    let (store, _) = SessionStore::load(f.root.join(FILE_NAME));
    assert_eq!(store.records().len(), 2);
    let (r2, _) = Restore::open(f.root.join(FILE_NAME));
    assert!(r2.list(&f.board).is_empty());
}

/// 서버·PC가 꺼지며 끊긴 세션(마지막 상태가 끝남이 아님)과 크래시는 목록에 남고,
/// 사용자가 끝낸 기록은 켤 때 거른다.
#[test]
fn load_keeps_interrupted_and_failed_only() {
    let f = fixture();
    let with = |sid: &str, last: i64, status: &str| SessionRecord {
        last_status: status.into(),
        ..rec_for(&f, Some(sid), last)
    };
    seed(
        &f,
        &[
            with("working", 1, "working"),
            with("idle", 2, "idle"),
            with("failed", 3, "failed"),
            with("stopped", 4, "stopped"),
            with("ended", 5, "ended"),
        ],
    );
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    assert_eq!(ids(&r.list(&f.board)), vec!["failed", "idle", "working"]);
}

/// 2026-12-02: 지시를 한 번도 받지 않은 세션은 대화 기록이 없어 `--resume`이 실패한다. 목록에 넣지 않는다.
#[test]
fn never_prompted_sessions_are_not_resumable() {
    let f = fixture();
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    let (tag, _) = owned(&f, "no-prompt");
    f.board.process_exited(tag, true, Timestamp::now());
    observe_all(&r, &f.board);
    assert!(r.list(&f.board).is_empty());
    let (r2, _) = Restore::open(f.root.join(FILE_NAME));
    assert!(r2.list(&f.board).is_empty(), "다시 켜도 없다");
    // `prompted`가 없는 예전 파일의 기록도 넣지 않는다.
    let mut old = rec_for(&f, Some("legacy"), 1);
    old.prompted = false;
    seed(&f, &[old]);
    let (r3, _) = Restore::open(f.root.join(FILE_NAME));
    assert!(r3.list(&f.board).is_empty());
}

/// [이어서 하기]로 띄운 뒤 첫 hook으로 `SID`에 묶인 세션. `resume()`이 남기는 기록
/// (`resumed_from`, 이어 받은 `prompted`)을 직접 심는다. 가짜 claude는 바로 정상 종료해
/// `ended`가 먼저 올 수 있어(launch.rs) 끝나는 방식을 테스트가 정하도록 launcher를 쓰지 않는다.
fn resumed(f: &Fixture) -> (Restore, Uuid) {
    let tag = Uuid::new_v4();
    seed(
        f,
        &[
            rec_for(f, Some(SID), 1),
            SessionRecord {
                tag,
                resumed_from: Some(SID.into()),
                ..rec_for(f, None, 2)
            },
        ],
    );
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    f.board
        .register_owned(tag, f.repo.clone(), Some("main".into()), Timestamp::now());
    hook(
        &f.board,
        HookKind::SessionStart,
        serde_json::json!({"session_id": SID, "cwd": f.repo, "source": "resume"}),
        Some(tag),
    );
    observe_all(&r, &f.board);
    assert!(r.list(&f.board).is_empty(), "살아 있는 동안은 목록에 없다");
    (r, tag)
}

/// [이어서 하기]로 띄운 세션은 새 지시 없이 크래시로 끝나도 이어 받은 대화가 있으니 다시 목록에 나온다.
#[test]
fn resumed_session_keeps_prompted_and_returns_to_list() {
    let f = fixture();
    let (r, tag) = resumed(&f);
    f.board.process_exited(tag, false, Timestamp::now());
    observe_all(&r, &f.board);
    assert_eq!(ids(&r.list(&f.board)), vec![SID]);
    let (r2, _) = Restore::open(f.root.join(FILE_NAME));
    assert_eq!(ids(&r2.list(&f.board)), vec![SID]);
}

/// 이어서 연 세션을 사용자가 [중지]로 끝내면 목록에서 사라지고, 다시 켜도 없다.
#[test]
fn resumed_session_stopped_by_user_leaves_the_list() {
    let f = fixture();
    let (r, tag) = resumed(&f);
    f.board.stop(&tag.to_string(), Timestamp::now()).unwrap();
    observe_all(&r, &f.board);
    assert!(r.list(&f.board).is_empty(), "{:?}", ids(&r.list(&f.board)));
    let (r2, _) = Restore::open(f.root.join(FILE_NAME));
    assert!(r2.list(&f.board).is_empty());
}

#[test]
fn forget_removes_from_list_and_file() {
    let f = fixture();
    seed(&f, &[rec_for(&f, Some("a"), 1), rec_for(&f, Some("b"), 2)]);
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    assert!(matches!(r.forget("-x"), Err(ForgetError::InvalidId)));
    assert!(matches!(r.forget("zzz"), Err(ForgetError::NotFound)));
    r.forget("a").unwrap();
    assert_eq!(ids(&r.list(&f.board)), vec!["b"]);
    let (store, _) = SessionStore::load(f.root.join(FILE_NAME));
    assert_eq!(store.records().len(), 1);
    assert!(matches!(r.forget("a"), Err(ForgetError::NotFound)));
}

// ---- 이어서 하기 ----

/// 받은 인자를 그대로 출력하고 끝나는 가짜 claude.
pub(crate) fn fake_claude(dir: &Path) -> PathBuf {
    if cfg!(windows) {
        let p = dir.join("fake-claude.cmd");
        std::fs::write(&p, "@echo off\r\necho ARGS=%*\r\n").unwrap();
        p
    } else {
        let p = dir.join("fake-claude");
        std::fs::write(&p, "#!/bin/sh\necho \"ARGS=$*\"\n").unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&p, std::fs::Permissions::from_mode(0o755)).unwrap();
        }
        p
    }
}

pub(crate) fn wait_output(launcher: &Launcher, id: &str, want: &str) -> String {
    let start = Instant::now();
    loop {
        let (_, att) = launcher.attach(id).unwrap();
        let text = String::from_utf8_lossy(&att.backlog).into_owned();
        if text.contains(want) {
            return text;
        }
        assert!(start.elapsed() < Duration::from_secs(15), "{text:?}");
        std::thread::sleep(Duration::from_millis(30));
    }
}

const SID: &str = "0b6c5f5e-6d3a-4c0b-9a51-3f1f0c2d9e7a";

#[test]
fn resume_runs_claude_with_resume_flag_in_same_folder() {
    let f = fixture();
    let wt = f.root.join("app-y");
    git::add_worktree(&f.repo, &wt, "y").unwrap();
    let mut rec = rec_for(&f, Some(SID), 1);
    rec.workspace = paths::normalize(&wt);
    rec.location = LocationKind::Worktree;
    rec.name = Some("로그인 고치기".into());
    seed(&f, &[rec]);
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    assert_eq!(
        r.list(&f.board)[0].name.as_deref(),
        Some("로그인 고치기"),
        "목록에도 이름이 보인다"
    );
    let launcher =
        Launcher::with_program(f.board.clone(), lasting_claude(&f.root).to_string_lossy());

    let s = r.resume(&launcher, SID).unwrap();
    assert_eq!(
        s.name.as_deref(),
        Some("로그인 고치기"),
        "이름을 이어 받는다"
    );
    assert_eq!(paths::compare_key(&s.workspace), paths::compare_key(&wt));
    assert_eq!(s.branch.as_deref(), Some("y"));
    let tag = s.origin.tag();
    assert_eq!(s.id, tag.to_string(), "새 tag로 띄운다");
    wait_output(&launcher, &s.id, &format!("ARGS=--resume {SID}"));

    // 목록에서 빠지고, 새 기록에 이어 받은 id가 붙는다.
    assert!(r.list(&f.board).is_empty());
    assert!(matches!(
        r.resume(&launcher, SID),
        Err(ResumeError::NotFound)
    ));
    let (store, _) = SessionStore::load(f.root.join(FILE_NAME));
    let new = store.records().iter().find(|x| x.tag == tag).unwrap();
    assert_eq!(new.resumed_from.as_deref(), Some(SID));
    assert_eq!(new.name.as_deref(), Some("로그인 고치기"));

    // 첫 hook이 같은 id로 오면 새 tag에 묶이고 원래 기록은 한 줄로 합쳐진다.
    hook(
        &f.board,
        HookKind::SessionStart,
        serde_json::json!({"session_id": SID, "cwd": wt, "source": "resume"}),
        Some(tag),
    );
    observe_all(&r, &f.board);
    let (store, _) = SessionStore::load(f.root.join(FILE_NAME));
    assert_eq!(store.records().len(), 1);
    assert_eq!(store.records()[0].tag, tag);
    assert_eq!(store.records()[0].session_id.as_deref(), Some(SID));
    launcher.end_all();
}

#[test]
fn resume_errors() {
    let f = fixture();
    let mut stray = rec_for(&f, Some("stray"), 2);
    stray.workspace = f.root.clone(); // 프로젝트 폴더도 worktree도 아니다
    seed(&f, &[rec_for(&f, Some(SID), 1), stray]);
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    let launcher = Launcher::with_program(f.board.clone(), fake_claude(&f.root).to_string_lossy());

    assert!(matches!(
        r.resume(&launcher, "-x"),
        Err(ResumeError::InvalidId)
    ));
    assert!(matches!(
        r.resume(&launcher, "unknown"),
        Err(ResumeError::NotFound)
    ));
    assert!(matches!(
        r.resume(&launcher, "stray"),
        Err(ResumeError::UnknownWorktree(_))
    ));
    assert_eq!(
        ids(&r.list(&f.board)),
        vec!["stray", SID],
        "실패하면 목록에 남는다"
    );

    // 같은 id가 보드에서 살아 있으면 409 감.
    let (sid_tag, _) = owned(&f, SID);
    assert!(matches!(
        r.resume(&launcher, SID),
        Err(ResumeError::Running)
    ));

    // 끝난 세션이면 보드에서 지우고 이어서 연다.
    hook(
        &f.board,
        HookKind::SessionEnd,
        serde_json::json!({"session_id": SID, "cwd": f.repo}),
        Some(sid_tag),
    );
    let s = r.resume(&launcher, SID).unwrap();
    assert!(!f.board.sessions(None).iter().any(|x| x.id == SID));
    assert!(f.board.sessions(None).iter().any(|x| x.id == s.id));
    wait_output(&launcher, &s.id, "ARGS=--resume");

    // 실행 파일이 없으면 실패하고 목록에 남는다.
    seed(&f, &[rec_for(&f, Some("again"), 9)]);
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    let missing = Launcher::with_program(f.board.clone(), "pitwall-test-no-such-program");
    assert!(matches!(
        r.resume(&missing, "again"),
        Err(ResumeError::Launch(_))
    ));
    assert!(ids(&r.list(&f.board)).contains(&"again".to_owned()));
}

#[test]
fn status_names_match_api() {
    assert_eq!(status_name(Status::NeedsPermission), "needs_permission");
    assert_eq!(status_name(Status::Ended), "ended");
}

/// 이어서 띄운 세션이 hook 하나 없이 실패로 끝나면(대화 기록이 지워짐 등) 원래 기록도 지운다.
#[test]
fn failed_resume_without_binding_drops_origin() {
    let f = fixture();
    let tag = Uuid::new_v4();
    seed(
        &f,
        &[
            rec_for(&f, Some("gone"), 0),
            SessionRecord {
                resumed_from: Some("gone".into()),
                ..rec_for(&f, None, 1)
            },
        ],
    );
    let mut store = SessionStore::load(f.root.join(FILE_NAME)).0;
    let mut resumed = store.records()[0].clone();
    if resumed.resumed_from.is_none() {
        resumed = store.records()[1].clone();
    }
    store.remove_tag(resumed.tag);
    store.upsert(SessionRecord { tag, ..resumed });
    store.save().unwrap();

    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    f.board
        .register_owned(tag, f.repo.clone(), Some("main".into()), Timestamp::now());
    f.board.process_exited(tag, false, Timestamp::now());
    observe_all(&r, &f.board);

    let (store, _) = SessionStore::load(f.root.join(FILE_NAME));
    assert!(store.records().is_empty(), "{:?}", store.records());
}

/// 한 번이라도 묶였던 세션이 실패로 끝난 것은 그대로 이어서 할 수 있다.
#[test]
fn failed_session_with_binding_is_kept() {
    let f = fixture();
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    let (tag, _) = owned(&f, "sid-1");
    f.board.process_exited(tag, false, Timestamp::now());
    observe_all(&r, &f.board);
    let (store, _) = SessionStore::load(f.root.join(FILE_NAME));
    assert_eq!(store.records()[0].session_id.as_deref(), Some("sid-1"));
    assert_eq!(store.records()[0].last_status, "failed");
}

/// 디스크 정리(M6.9)가 지우지 말아야 할 대화: 파일에 있는 모든 `session_id`.
#[test]
fn resumable_session_ids_skip_removed_worktrees() {
    let f = fixture();
    let mut gone = rec_for(&f, Some("gone"), 2);
    gone.workspace = f.root.join("removed-worktree");
    seed(
        &f,
        &[
            rec_for(&f, Some("a"), 0),
            rec_for(&f, Some("b"), 1),
            gone,
            rec_for(&f, None, 3),
        ],
    );
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    let mut ids: Vec<String> = r.resumable_session_ids(&f.board).into_iter().collect();
    ids.sort();
    assert_eq!(ids, ["a", "b"]);
}

/// 세션 hook(#93): [이어서 하기]도 `--settings <파일>`을 `--resume`보다 앞에 넣어 띄운다.
/// 빠지면 서버가 그 owned 세션의 hook을 버려 상태가 바뀌지 않는다.
#[test]
fn resume_passes_session_settings_first() {
    let f = fixture();
    seed(&f, &[rec_for(&f, Some(SID), 1)]);
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    let settings = f.root.join("session-hooks.json");
    let launcher = Launcher::with_program(f.board.clone(), fake_claude(&f.root).to_string_lossy())
        .with_session_settings(settings.clone());
    assert!(launcher.uses_session_hooks());
    let s = r.resume(&launcher, SID).unwrap();
    wait_output(
        &launcher,
        &s.id,
        &format!("ARGS=--settings {} --resume {SID}", settings.display()),
    );
}

// ---- 대화 기록 파일 확인 (CLAUDE.md 예외 2, 2026-12-02 "orca처럼") ----

/// 대화 기록 파일이 없는 세션은 목록에 넣지 않는다. 파일 이름만 보고 내용은 읽지 않는다.
#[test]
fn list_hides_sessions_without_a_transcript_file() {
    let f = fixture();
    seed(
        &f,
        &[
            rec_for(&f, Some("has-file"), 2),
            rec_for(&f, Some("no-file"), 1),
        ],
    );
    let projects = f.root.join("claude-projects");
    std::fs::create_dir_all(projects.join("C--git-app")).unwrap();
    std::fs::create_dir_all(projects.join("C--git-other")).unwrap();
    std::fs::write(projects.join("C--git-other").join("has-file.jsonl"), b"").unwrap();
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    let r = r.with_transcripts(projects);
    assert_eq!(
        ids(&r.list(&f.board)),
        vec!["has-file"],
        "어느 프로젝트 폴더에 있든 찾는다"
    );
}

/// 대화 고르기(`claude --resume`, id 없이)로 연 지난 대화는 지시 전에 끊겨도 목록에 나온다:
/// 기록이 `session_id`를 얻을 때 그 대화 기록 파일이 이미 있으면 `prompted`다 (DESIGN.md 5장).
#[test]
fn picked_past_conversation_counts_as_prompted() {
    let f = fixture();
    let projects = f.root.join("claude-projects");
    std::fs::create_dir_all(projects.join("C--git-app")).unwrap();
    std::fs::write(projects.join("C--git-app").join("picked.jsonl"), b"").unwrap();
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    let r = r.with_transcripts(projects);
    let (picked, _) = owned(&f, "picked");
    let (fresh, _) = owned(&f, "fresh");
    observe_all(&r, &f.board);
    f.board.process_exited(picked, false, Timestamp::now());
    f.board.process_exited(fresh, false, Timestamp::now());
    observe_all(&r, &f.board);
    assert_eq!(
        ids(&r.list(&f.board)),
        vec!["picked"],
        "파일 없는 새 대화는 그대로 빠진다"
    );
}

/// 대화 기록 폴더를 못 찾으면 "모름"으로 보고 빼지 않는다 (예전 동작).
#[test]
fn missing_projects_dir_does_not_hide_anything() {
    let f = fixture();
    seed(&f, &[rec_for(&f, Some("a"), 1)]);
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    let r = r.with_transcripts(f.root.join("no-such-dir"));
    assert_eq!(ids(&r.list(&f.board)), vec!["a"]);
}

/// [이어서]도 같은 조건을 본다: 기록 파일이 없으면 띄우지 않는다.
#[test]
fn resume_refuses_without_a_transcript_file() {
    let f = fixture();
    seed(&f, &[rec_for(&f, Some(SID), 1)]);
    let projects = f.root.join("claude-projects");
    std::fs::create_dir_all(projects.join("x")).unwrap();
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    let r = r.with_transcripts(projects);
    let launcher = Launcher::with_program(f.board.clone(), fake_claude(&f.root).to_string_lossy());
    assert!(matches!(
        r.resume(&launcher, SID),
        Err(ResumeError::NotFound)
    ));
}

// ---- 세션 그룹 (DESIGN.md 2026-12-04) ----

/// 기록에는 그룹을 두지 않는다. 예전 파일의 `group` 키는 무시하고, 다시 연 세션은 그 그룹이 있어도 "그룹 없음"으로
/// 시작하며, 다음에 쓸 때 키가 사라진다.
#[test]
fn old_group_key_is_ignored_resume_starts_without_group_and_key_is_dropped() {
    let f = fixture();
    let group = f.board.create_group(&f.project_id, "대응").unwrap();
    let mut rec = rec_for(&f, Some(SID), 1);
    rec.name = Some("이름".into());
    seed(&f, &[rec]);
    let path = f.root.join(FILE_NAME);
    let mut json: serde_json::Value =
        serde_json::from_str(&std::fs::read_to_string(&path).unwrap()).unwrap();
    json["sessions"][0]["group"] = serde_json::json!(group.id);
    std::fs::write(&path, json.to_string()).unwrap();

    let (r, _) = Restore::open(path.clone());
    let launcher = Launcher::with_program(f.board.clone(), fake_claude(&f.root).to_string_lossy());
    let s = r.resume(&launcher, SID).unwrap();
    assert_eq!(s.name.as_deref(), Some("이름"), "이름은 이어 받는다");
    assert_eq!(s.group, None, "그룹은 이어 받지 않는다");
    wait_output(&launcher, &s.id, &format!("ARGS=--resume {SID}"));
    let text = std::fs::read_to_string(&path).unwrap();
    assert!(!text.contains("\"group\""), "{text}");
}

// ---- 세션 기록 (DESIGN.md M6.3-2, CLAUDE.md 예외 3) ----

/// `<projects>/<folder>/<id>.jsonl`에 사람이 친 프롬프트 하나짜리 대화를 쓴다.
fn transcript(projects: &Path, id: &str, cwd: &Path, prompt: &str) {
    let dir = projects.join("f");
    std::fs::create_dir_all(&dir).unwrap();
    let line = serde_json::json!({"type":"user","cwd":cwd,"gitBranch":"main","sessionId":id,
        "message":{"role":"user","content":prompt}});
    std::fs::write(dir.join(format!("{id}.jsonl")), format!("{line}\n")).unwrap();
}

fn history_ids(list: &[HistoryEntry]) -> Vec<&str> {
    let mut v: Vec<&str> = list.iter().map(|e| e.session_id.as_str()).collect();
    v.sort();
    v
}

#[test]
fn history_lists_sessions_inside_registered_projects_only() {
    let f = fixture();
    let wt = f.root.join("app-h");
    git::add_worktree(&f.repo, &wt, "h").unwrap();
    let outside = f.root.join("elsewhere");
    std::fs::create_dir_all(&outside).unwrap();
    let projects = f.root.join("claude-projects");
    transcript(&projects, "in-root", &f.repo, "root");
    std::fs::create_dir_all(f.repo.join("src")).unwrap();
    transcript(&projects, "in-sub", &f.repo.join("src"), "sub");
    transcript(&projects, "in-gone", &f.repo.join("gone"), "gone");
    transcript(&projects, "in-wt", &wt, "wt");
    transcript(&projects, "outside", &outside, "x");
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    let r = r.with_transcripts(projects);

    let all = r.history(&f.board, None, None).unwrap();
    assert_eq!(
        history_ids(&all),
        vec!["in-gone", "in-root", "in-sub", "in-wt"]
    );
    let get = |id: &str| all.iter().find(|e| e.session_id == id).unwrap();
    assert!(get("in-root").resumable);
    assert!(get("in-wt").resumable);
    assert!(
        get("in-sub").resumable,
        "하위 폴더도 그 폴더에서 이어서 (orca)"
    );
    assert!(!get("in-gone").resumable, "폴더가 없으면 명령 복사만");
    assert_eq!(get("in-wt").project_id, f.project_id);
    assert_eq!(get("in-root").first_prompt, "root");

    let one = r.history(&f.board, Some(&f.project_id), Some(&wt)).unwrap();
    assert_eq!(history_ids(&one), vec!["in-wt"]);
    let root_only = r
        .history(&f.board, Some(&f.project_id), Some(&f.repo))
        .unwrap();
    assert_eq!(
        history_ids(&root_only),
        vec!["in-gone", "in-root", "in-sub"]
    );
    assert!(matches!(
        r.history(&f.board, Some("nope"), None),
        Err(HistoryError::ProjectNotFound)
    ));

    // 살아 있는 세션은 뺀다.
    owned(&f, "in-root");
    let all = r.history(&f.board, None, None).unwrap();
    assert_eq!(history_ids(&all), vec!["in-gone", "in-sub", "in-wt"]);
}

#[test]
fn history_is_empty_without_a_transcript_folder() {
    let f = fixture();
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    assert!(r.history(&f.board, None, None).unwrap().is_empty());
    let r = r.with_transcripts(f.root.join("missing"));
    assert!(r.history(&f.board, None, None).unwrap().is_empty());
}

#[test]
fn resume_history_runs_claude_resume_in_that_folder() {
    let f = fixture();
    let wt = f.root.join("app-r");
    git::add_worktree(&f.repo, &wt, "r").unwrap();
    let projects = f.root.join("claude-projects");
    transcript(&projects, SID, &wt, "밖에서 시작");
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    let r = r.with_transcripts(projects);
    let launcher = Launcher::with_program(f.board.clone(), fake_claude(&f.root).to_string_lossy());

    let s = r.resume_history(&launcher, SID, &wt).unwrap();
    assert_eq!(paths::compare_key(&s.workspace), paths::compare_key(&wt));
    wait_output(&launcher, &s.id, &format!("ARGS=--resume {SID}"));
    let tag = s.origin.tag();
    let (store, _) = SessionStore::load(f.root.join(FILE_NAME));
    let rec = store.records().iter().find(|x| x.tag == tag).unwrap();
    assert_eq!(rec.resumed_from.as_deref(), Some(SID));
    assert!(rec.prompted);
}

/// 이어서 띄운 뒤 첫 입력 전(보드 id가 아직 tag)에도 원래 대화는 정리 대상에서 빠진다.
#[test]
fn resumed_but_unbound_session_protects_its_original_id() {
    let f = fixture();
    let projects = f.root.join("claude-projects");
    transcript(&projects, SID, &f.repo, "a");
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    let r = r.with_transcripts(projects);
    // 세션이 살아 있어야 한다: 바로 끝나는 가짜는 느린 러너에서 확인 전에 끝나 보호 목록에서 빠진다.
    let launcher =
        Launcher::with_program(f.board.clone(), lasting_claude(&f.root).to_string_lossy());
    assert!(!r.resumable_session_ids(&f.board).contains(SID));

    let s = r.resume_history(&launcher, SID, &f.repo).unwrap();
    assert_ne!(s.id, SID, "아직 묶이지 않았다");
    let protected = r.resumable_session_ids(&f.board).contains(SID);
    launcher.end_all();
    assert!(protected);
}

#[test]
fn resume_history_keeps_the_name_of_the_ended_session() {
    let f = fixture();
    let projects = f.root.join("claude-projects");
    transcript(&projects, SID, &f.repo, "a");
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    let r = r.with_transcripts(projects);
    let launcher = Launcher::with_program(f.board.clone(), fake_claude(&f.root).to_string_lossy());
    let (old, _) = owned(&f, SID);
    f.board.rename(SID, Some("내 세션")).unwrap();
    f.board.process_exited(old, true, Timestamp::now());

    let s = r.resume_history(&launcher, SID, &f.repo).unwrap();
    assert_eq!(s.name.as_deref(), Some("내 세션"));
}

#[test]
fn failed_resume_keeps_the_ended_session_on_the_board() {
    let f = fixture();
    let projects = f.root.join("claude-projects");
    transcript(&projects, SID, &f.repo, "a");
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    let r = r.with_transcripts(projects);
    let launcher = Launcher::with_program(f.board.clone(), "pitwall-no-such-claude");
    let (old, _) = owned(&f, SID);
    f.board.process_exited(old, true, Timestamp::now());

    assert!(matches!(
        r.resume_history(&launcher, SID, &f.repo),
        Err(ResumeError::Launch(_))
    ));
    let left = f.board.sessions(None);
    assert_eq!(left.len(), 1, "마지막 화면과 탭이 남아야 다시 누를 수 있다");
    assert_eq!(left[0].origin.tag(), old);
}

#[test]
fn resume_history_opens_a_subfolder_conversation_in_that_subfolder() {
    let f = fixture();
    let sub = f.repo.join("app");
    std::fs::create_dir_all(&sub).unwrap();
    let projects = f.root.join("claude-projects");
    transcript(&projects, SID, &sub, "하위 폴더");
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    let r = r.with_transcripts(projects);
    let launcher = Launcher::with_program(f.board.clone(), fake_claude(&f.root).to_string_lossy());

    let s = r.resume_history(&launcher, SID, &sub).unwrap();
    assert_eq!(paths::compare_key(&s.workspace), paths::compare_key(&sub));
    assert_eq!(s.project_id.as_deref(), Some(f.project_id.as_str()));
    wait_output(&launcher, &s.id, &format!("ARGS=--resume {SID}"));
}

#[test]
fn resume_history_errors() {
    let f = fixture();
    let projects = f.root.join("claude-projects");
    let sub = f.repo.join("src");
    std::fs::create_dir_all(&sub).unwrap();
    let outside = f.root.join("elsewhere");
    std::fs::create_dir_all(&outside).unwrap();
    transcript(&projects, SID, &f.repo, "a");
    transcript(&projects, "out-1", &outside, "b");
    transcript(&projects, "gone-1", &f.repo.join("gone"), "c");
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    let launcher = Launcher::with_program(f.board.clone(), fake_claude(&f.root).to_string_lossy());
    assert!(
        matches!(
            r.resume_history(&launcher, SID, &f.repo),
            Err(ResumeError::NotFound)
        ),
        "기록 폴더를 모르면 열지 않는다"
    );
    let r = r.with_transcripts(projects);
    assert!(matches!(
        r.resume_history(&launcher, "-x", &f.repo),
        Err(ResumeError::InvalidId)
    ));
    assert!(matches!(
        r.resume_history(&launcher, "none", &f.repo),
        Err(ResumeError::NotFound)
    ));
    assert!(
        matches!(
            r.resume_history(&launcher, SID, &sub),
            Err(ResumeError::UnknownWorktree(_))
        ),
        "대화 기록의 폴더와 달라야 하면 거절"
    );
    assert!(
        matches!(
            r.resume_history(&launcher, "out-1", &outside),
            Err(ResumeError::UnknownWorktree(_))
        ),
        "등록된 프로젝트 밖이면 거절"
    );
    assert!(
        matches!(
            r.resume_history(&launcher, "gone-1", &f.repo.join("gone")),
            Err(ResumeError::UnknownWorktree(_))
        ),
        "폴더가 없으면 거절"
    );
    owned(&f, SID);
    assert!(matches!(
        r.resume_history(&launcher, SID, &f.repo),
        Err(ResumeError::Running)
    ));
}

// ---- 서버 정상 종료(kill_all) ----

/// 인자를 출력하고 서버가 끝낼 때까지 살아 있는 가짜 claude.
fn lasting_claude(dir: &Path) -> PathBuf {
    if cfg!(windows) {
        let p = dir.join("lasting-claude.cmd");
        std::fs::write(&p, "@echo ARGS=%*\r\n@ping -n 120 127.0.0.1 > nul\r\n").unwrap();
        p
    } else {
        let p = dir.join("lasting-claude");
        std::fs::write(&p, "#!/bin/sh\necho \"ARGS=$*\"\nexec sleep 120\n").unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&p, std::fs::Permissions::from_mode(0o755)).unwrap();
        }
        p
    }
}

const RESUMED_NO_HOOK: &str = "1c7d6e6f-7e4b-4d1c-8b62-4a2a1d3e0f8b";
const RESUMED_HOOKED: &str = "2d8e7f70-8f5c-4e2d-9c73-5b3b2e4f1a9c";

/// 세 세션(일반, 첫 hook 전에 [이어서 하기]로 다시 띄운 것, 이어서 띄운 뒤 hook을 받은 것)이 살아 있을 때
/// 서버가 끝나고 다시 켜진 뒤의 [이어서 하기] 목록. `graceful`이면 정상 종료 경로(`end_all`)를 지나고,
/// 아니면 예전처럼 서버가 먼저 죽어 종료 콜백이 돌지 않은 경우다.
fn resumable_after_shutdown(graceful: bool) -> Vec<String> {
    let f = fixture();
    seed(
        &f,
        &[
            SessionRecord {
                prompted: true,
                ..rec_for(&f, Some(RESUMED_NO_HOOK), 1)
            },
            SessionRecord {
                prompted: true,
                ..rec_for(&f, Some(RESUMED_HOOKED), 2)
            },
        ],
    );
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    let launcher =
        Launcher::with_program(f.board.clone(), lasting_claude(&f.root).to_string_lossy());

    let plain = launcher
        .launch_in(
            &f.project_id,
            None,
            f.repo.clone(),
            Agent::Claude,
            Vec::new(),
        )
        .unwrap();
    let plain_tag = plain.origin.tag();
    hook(
        &f.board,
        HookKind::SessionStart,
        serde_json::json!({"session_id": "plain", "cwd": f.repo}),
        Some(plain_tag),
    );
    prompt(&f, "plain", plain_tag);
    r.resume(&launcher, RESUMED_NO_HOOK).unwrap();
    let hooked = r.resume(&launcher, RESUMED_HOOKED).unwrap();
    hook(
        &f.board,
        HookKind::SessionStart,
        serde_json::json!({"session_id": RESUMED_HOOKED, "cwd": f.repo, "source": "resume"}),
        Some(hooked.origin.tag()),
    );
    observe_all(&r, &f.board);
    assert_eq!(launcher.pty_stats().live, 3);

    if graceful {
        launcher.end_all();
        let start = Instant::now();
        while launcher.pty_stats().live > 0 {
            assert!(
                start.elapsed() < Duration::from_secs(15),
                "세션이 끝나지 않았다"
            );
            std::thread::sleep(Duration::from_millis(30));
        }
        // 종료 콜백이 끝날 시간을 주고, 기록기(spawn_recorder)처럼 보드를 기록에 반영한다.
        std::thread::sleep(Duration::from_millis(200));
        observe_all(&r, &f.board);
    }

    // 다시 켜기: 파일과 설정만 다시 읽는다.
    let board = Board::load(f.root.join("config.toml")).unwrap();
    let (again, _) = Restore::open(f.root.join(FILE_NAME));
    let mut got = ids(&again.list(&board));
    got.sort();
    if !graceful {
        launcher.end_all();
    }
    got
}

/// 서버 정상 종료가 세션 프로세스를 끝내도(DESIGN.md 4.5) 다시 켠 뒤 [이어서 하기] 목록은
/// 서버가 그냥 죽었을 때와 같다: 끊긴 세션이 모두 나온다.
#[test]
fn graceful_shutdown_keeps_the_resume_list() {
    let mut want = vec![
        "plain".to_owned(),
        RESUMED_NO_HOOK.to_owned(),
        RESUMED_HOOKED.to_owned(),
    ];
    want.sort();
    assert_eq!(resumable_after_shutdown(false), want, "예전 동작");
    assert_eq!(resumable_after_shutdown(true), want);
}

// ---- 못 쓰거나 못 읽을 때 (디스크 가득, 백신 잠금) ----

fn file_text(path: &Path) -> String {
    std::fs::read_to_string(path).unwrap()
}

/// 한 번 못 쓴 변경은 다음 변경을 기다리지 않고 `flush`가 다시 쓴다. 할 일이 없으면 쓰지 않는다.
#[test]
fn failed_save_is_written_by_a_later_flush() {
    let f = fixture();
    let path = f.root.join(FILE_NAME);
    let (r, _) = Restore::open(path.clone());
    assert!(!r.flush().unwrap(), "할 일이 없으면 쓰지 않는다");
    assert!(!path.exists());
    let (_, s) = owned(&f, "a");
    // 그 이름에 폴더가 있으면 바꿔 끼우기가 실패한다.
    std::fs::create_dir(&path).unwrap();
    assert!(r.observe(&s, &f.board).is_err());
    assert!(r.flush().is_err(), "아직 막혀 있다");
    std::fs::remove_dir(&path).unwrap();
    // 바뀐 것이 없어 observe는 다시 쓰지 않는다. flush가 쓴다.
    assert!(!r.observe(&s, &f.board).unwrap());
    assert!(r.flush().unwrap());
    assert!(file_text(&path).contains("\"a\""));
    assert!(!r.flush().unwrap(), "한 번 쓰면 끝");
}

/// 시작 때 읽지 못한 파일(깨졌는지 모름)은 옮기거나 덮어쓰지 않는다. 나중에 읽히면 그 기록과
/// 그동안 모은 기록을 합쳐 쓰고, 파일의 기록은 [이어서 하기] 목록에 나온다.
#[test]
fn unreadable_file_at_start_is_left_alone_and_read_later() {
    let f = fixture();
    let path = f.root.join(FILE_NAME);
    // 읽기가 실패하는 경우: 그 이름이 폴더다.
    std::fs::create_dir(&path).unwrap();
    let (r, outcome) = Restore::open(path.clone());
    assert_eq!(outcome, LoadOutcome::Unreadable);
    assert!(path.is_dir(), "옮기지 않는다");
    let (_, s) = owned(&f, "new");
    assert!(r.observe(&s, &f.board).is_ok());
    assert!(r.flush().is_err());
    assert!(path.is_dir(), "못 읽은 동안 쓰지 않는다");
    let broken = std::fs::read_dir(&f.root)
        .unwrap()
        .flatten()
        .filter(|e| {
            e.file_name()
                .to_string_lossy()
                .starts_with("sessions.broken-")
        })
        .count();
    assert_eq!(broken, 0, "깨진 파일로 보지 않는다");

    std::fs::remove_dir(&path).unwrap();
    seed(&f, &[rec_for(&f, Some("keep"), 1)]);
    assert!(r.list(&f.board).is_empty());
    assert!(r.flush().unwrap());
    let text = file_text(&path);
    assert!(
        text.contains("\"keep\"") && text.contains("\"new\""),
        "{text}"
    );
    assert_eq!(ids(&r.list(&f.board)), vec!["keep"]);
    assert!(!r.flush().unwrap());
}

/// 다른 프로그램(백신 등)이 잠근 파일: 시작 때 못 읽어도 내용을 잃지 않고, 풀리면 읽는다.
#[cfg(windows)]
#[test]
fn locked_file_at_start_is_kept_and_read_after_unlock() {
    use std::os::windows::fs::OpenOptionsExt;
    let f = fixture();
    let path = f.root.join(FILE_NAME);
    seed(&f, &[rec_for(&f, Some("keep"), 1)]);
    let before = file_text(&path);
    let lock = std::fs::OpenOptions::new()
        .read(true)
        .share_mode(0)
        .open(&path)
        .unwrap();
    let (r, outcome) = Restore::open(path.clone());
    assert_eq!(outcome, LoadOutcome::Unreadable);
    let (_, s) = owned(&f, "new");
    assert!(r.observe(&s, &f.board).is_ok());
    assert!(r.flush().is_err());
    drop(lock);
    assert_eq!(file_text(&path), before, "잠긴 동안 건드리지 않았다");
    assert!(r.flush().unwrap());
    let text = file_text(&path);
    assert!(
        text.contains("\"keep\"") && text.contains("\"new\""),
        "{text}"
    );
    assert_eq!(ids(&r.list(&f.board)), vec!["keep"]);
}

#[test]
fn old_record_without_agent_reads_as_claude() {
    let mut v = serde_json::to_value(record(Uuid::new_v4(), Some("s"), 1)).unwrap();
    v.as_object_mut().unwrap().remove("agent");
    let r: SessionRecord = serde_json::from_value(v).unwrap();
    assert_eq!(r.agent, Agent::Claude);
}

#[test]
fn record_keeps_session_agent() {
    let mut s = Session::new("sid".into(), PathBuf::from("/w"), Uuid::new_v4(), at(0));
    s.agent = Agent::Codex;
    let r = record_of(&s, Uuid::new_v4(), LocationKind::MainFolder, None, true);
    assert_eq!(r.agent, Agent::Codex);
    let text = serde_json::to_string(&r).unwrap();
    assert!(text.contains("\"agent\":\"codex\""), "{text}");
}

// ---- Codex 세션 (DESIGN.md 4.8) ----

/// Codex 기록은 Claude 대화 기록 파일을 보지 않는다: 파일이 없어도 목록에 남고, `codex resume <id>`로 띄운다.
#[test]
fn codex_record_skips_conversation_check() {
    let f = fixture();
    let mut codex = rec_for(&f, Some(SID), 2);
    codex.agent = Agent::Codex;
    seed(&f, &[codex, rec_for(&f, Some("claude-no-file"), 1)]);
    let projects = f.root.join("claude-projects");
    std::fs::create_dir_all(projects.join("x")).unwrap();
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    let r = r.with_transcripts(projects);
    let list = r.list(&f.board);
    assert_eq!(ids(&list), vec![SID]);
    assert_eq!(list[0].agent, Agent::Codex);
    let launcher = Launcher::with_program(f.board.clone(), fake_claude(&f.root).to_string_lossy());
    let s = r.resume(&launcher, SID).unwrap();
    assert_eq!(s.agent, Agent::Codex);
    wait_output(&launcher, &s.id, &format!("ARGS=resume {SID}"));
}

/// 끝난 owned Codex 세션의 [이어서]: Claude 대화 기록 없이 같은 폴더에서 `codex resume <id>`로 띄운다.
#[test]
fn resume_history_of_ended_codex_session_runs_codex_resume() {
    let f = fixture();
    let tag = Uuid::new_v4();
    f.board.register_owned_as(
        tag,
        f.repo.clone(),
        Some("main".into()),
        Agent::Codex,
        Timestamp::now(),
    );
    hook(
        &f.board,
        HookKind::SessionStart,
        serde_json::json!({"session_id": SID, "cwd": f.repo}),
        Some(tag),
    );
    f.board.process_exited(tag, true, Timestamp::now());
    let projects = f.root.join("claude-projects");
    std::fs::create_dir_all(&projects).unwrap();
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    let r = r.with_transcripts(projects);
    let launcher = Launcher::with_program(f.board.clone(), fake_claude(&f.root).to_string_lossy());

    let s = r.resume_history(&launcher, SID, &f.repo).unwrap();
    assert_eq!(s.agent, Agent::Codex);
    wait_output(&launcher, &s.id, &format!("ARGS=resume {SID}"));
}

/// Codex 기록 파일 하나 (`sessions/YYYY/MM/DD/rollout-*-<id>.jsonl`).
fn codex_rollout(sessions: &Path, id: &str, cwd: &Path, prompt: &str) {
    let d = sessions.join("2026").join("12").join("12");
    std::fs::create_dir_all(&d).unwrap();
    let lines = [
        serde_json::json!({"type":"session_meta","payload":{"id":id,"cwd":cwd,"git":{"branch":"main"}}}),
        serde_json::json!({"type":"event_msg","payload":{"type":"user_message","message":prompt}}),
    ];
    let body: String = lines.iter().map(|l| format!("{l}\n")).collect();
    std::fs::write(
        d.join(format!("rollout-2026-12-12T10-00-00-{id}.jsonl")),
        body,
    )
    .unwrap();
}

const CODEX_ID: &str = "01a268ce-d0ec-7112-8ce0-6e120d8a89b0";

/// 기록 목록에 Codex 대화도 에이전트를 달고 나온다.
#[test]
fn history_includes_codex_sessions_with_their_agent() {
    let f = fixture();
    let projects = f.root.join("claude-projects");
    transcript(&projects, "claude-one", &f.repo, "클로드");
    let sessions = f.root.join("codex-sessions");
    codex_rollout(&sessions, CODEX_ID, &f.repo, "코덱스");
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    let r = r.with_transcripts(projects).with_codex_sessions(sessions);

    let all = r.history(&f.board, None, None).unwrap();
    let get = |id: &str| all.iter().find(|e| e.session_id == id).unwrap();
    assert_eq!(get("claude-one").agent, Agent::Claude);
    assert_eq!(get(CODEX_ID).agent, Agent::Codex);
    assert_eq!(get(CODEX_ID).first_prompt, "코덱스");
    assert!(get(CODEX_ID).resumable);
}

/// 기록의 Codex 대화 [이어서]: 같은 폴더에서 `codex resume <id>`.
#[test]
fn resume_history_of_codex_record_runs_codex_resume() {
    let f = fixture();
    let sessions = f.root.join("codex-sessions");
    codex_rollout(&sessions, CODEX_ID, &f.repo, "코덱스");
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    let r = r
        .with_transcripts(f.root.join("claude-projects"))
        .with_codex_sessions(sessions);
    let launcher = Launcher::with_program(f.board.clone(), fake_claude(&f.root).to_string_lossy());

    let s = r.resume_history(&launcher, CODEX_ID, &f.repo).unwrap();
    assert_eq!(s.agent, Agent::Codex);
    wait_output(&launcher, &s.id, &format!("ARGS=resume {CODEX_ID}"));
}

#[test]
fn history_resume_blocks_duplicates_until_process_exit_even_before_a_hook() {
    let f = fixture();
    let sessions = f.root.join("codex-sessions");
    codex_rollout(&sessions, CODEX_ID, &f.repo, "테스트");
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    let r = r.with_codex_sessions(sessions);
    let launcher =
        Launcher::with_program(f.board.clone(), lasting_claude(&f.root).to_string_lossy());
    let s = r.resume_history(&launcher, CODEX_ID, &f.repo).unwrap();
    assert_ne!(s.id, CODEX_ID);
    let visible = r
        .history(&f.board, None, None)
        .unwrap()
        .iter()
        .any(|e| e.session_id == CODEX_ID);
    let second = r.resume_history(&launcher, CODEX_ID, &f.repo);
    assert!(!visible);
    assert!(matches!(second, Err(ResumeError::Running)));
    assert_eq!(f.board.sessions(None).len(), 1);
    launcher.stop(&s.id).unwrap();
    let retry = r.resume_history(&launcher, CODEX_ID, &f.repo).unwrap();
    assert_ne!(s.id, retry.id);
    launcher.end_all();
}

#[test]
fn history_resume_also_blocks_resumable_before_hook() {
    let f = fixture();
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    let tag = Uuid::new_v4();
    f.board
        .register_owned_as(tag, f.repo.clone(), None, Agent::Codex, Timestamp::now());
    hook(
        &f.board,
        HookKind::SessionStart,
        serde_json::json!({"session_id":CODEX_ID,"cwd":f.repo}),
        Some(tag),
    );
    prompt(&f, CODEX_ID, tag);
    observe_all(&r, &f.board);
    f.board.process_exited(tag, false, Timestamp::now());
    observe_all(&r, &f.board);
    assert_eq!(ids(&r.list(&f.board)), vec![CODEX_ID]);
    let launcher =
        Launcher::with_program(f.board.clone(), lasting_claude(&f.root).to_string_lossy());
    let s = r.resume_history(&launcher, CODEX_ID, &f.repo).unwrap();
    assert_ne!(s.id, CODEX_ID);
    let visible = !r.list(&f.board).is_empty();
    let second = r.resume(&launcher, CODEX_ID);
    let live_count = f
        .board
        .sessions(None)
        .iter()
        .filter(|s| !s.status.is_terminal())
        .count();
    launcher.end_all();
    assert!(matches!(second, Err(ResumeError::Running)));
    assert!(!visible);
    assert_eq!(live_count, 1);
}

#[test]
fn clear_does_not_inherit_prompt_context_or_resumable_status() {
    let f = fixture();
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    let (tag, _) = owned(&f, "first");
    prompt(&f, "first", tag);
    f.board.set_context("first", Some(tag), Some(84.0));
    observe_all(&r, &f.board);
    hook(
        &f.board,
        HookKind::SessionStart,
        serde_json::json!({"session_id":"second","cwd":f.repo,"source":"clear"}),
        Some(tag),
    );
    let s = f.board.sessions(None).into_iter().next().unwrap();
    assert_eq!(s.id, "second");
    assert!(!f.board.set_context("first", Some(tag), Some(99.0)));
    observe_all(&r, &f.board);
    f.board.process_exited(tag, false, Timestamp::now());
    observe_all(&r, &f.board);
    assert_eq!(
        (
            s.last_prompt.is_some(),
            s.context_percent.is_some(),
            r.list(&f.board).len()
        ),
        (false, false, 0)
    );
}

#[test]
fn delayed_codex_tool_does_not_cancel_conversation_switch() {
    let f = fixture();
    let tag = Uuid::new_v4();
    f.board
        .register_owned_as(tag, f.repo.clone(), None, Agent::Codex, Timestamp::now());
    for (event, id) in [
        (HookKind::SessionStart, "first"),
        (HookKind::UserPromptSubmit, "first"),
        (HookKind::SessionEnd, "first"),
        (HookKind::PostToolUse, "first"),
        (HookKind::SessionStart, "second"),
    ] {
        hook(
            &f.board,
            event,
            serde_json::json!({"session_id":id,"cwd":f.repo,"prompt":"테스트","source":"startup"}),
            Some(tag),
        );
    }
    assert_eq!(f.board.session_id_for_tag(tag).as_deref(), Some("second"));
}

#[test]
fn history_clear_does_not_restore_old_failure() {
    let f = fixture();
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    let tag = Uuid::new_v4();
    f.board
        .register_owned_as(tag, f.repo.clone(), None, Agent::Codex, Timestamp::now());
    hook(
        &f.board,
        HookKind::SessionStart,
        serde_json::json!({"session_id":CODEX_ID,"cwd":f.repo}),
        Some(tag),
    );
    prompt(&f, CODEX_ID, tag);
    observe_all(&r, &f.board);
    f.board.process_exited(tag, false, Timestamp::now());
    observe_all(&r, &f.board);
    assert_eq!(ids(&r.list(&f.board)), vec![CODEX_ID]);
    let launcher =
        Launcher::with_program(f.board.clone(), lasting_claude(&f.root).to_string_lossy());
    let new = r.resume_history(&launcher, CODEX_ID, &f.repo).unwrap();
    let tag = new.origin.tag();
    hook(
        &f.board,
        HookKind::SessionStart,
        serde_json::json!({"session_id":CODEX_ID,"cwd":f.repo,"source":"resume"}),
        Some(tag),
    );
    observe_all(&r, &f.board);
    assert!(r.list(&f.board).is_empty());
    prompt(&f, CODEX_ID, tag);
    observe_all(&r, &f.board);
    hook(
        &f.board,
        HookKind::SessionEnd,
        serde_json::json!({"session_id":CODEX_ID,"cwd":f.repo}),
        Some(tag),
    );
    observe_all(&r, &f.board);
    hook(
        &f.board,
        HookKind::SessionStart,
        serde_json::json!({"session_id":"other","cwd":f.repo,"source":"startup"}),
        Some(tag),
    );
    observe_all(&r, &f.board);
    let after = ids(&r.list(&f.board));
    let (again, _) = Restore::open(f.root.join(FILE_NAME));
    let reloaded = ids(&again.list(&f.board));
    launcher.end_all();
    assert_eq!(f.board.session_id_for_tag(tag).as_deref(), Some("other"));
    assert!(after.is_empty());
    assert_eq!(after, reloaded);
}

#[test]
fn codex_resume_cannot_be_claimed_by_an_unrelated_untagged_hook() {
    let f = fixture();
    let sessions = f.root.join("codex-sessions");
    codex_rollout(&sessions, CODEX_ID, &f.repo, "테스트");
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    let r = r.with_codex_sessions(sessions);
    let launcher =
        Launcher::with_program(f.board.clone(), lasting_claude(&f.root).to_string_lossy());
    let s = r.resume_history(&launcher, CODEX_ID, &f.repo).unwrap();
    let tag = s.origin.tag();
    let p = |id: &str| {
        HookPayload::parse(
            serde_json::json!({"session_id":id,"cwd":f.repo,"source":"startup"})
                .to_string()
                .as_bytes(),
        )
        .unwrap()
    };
    assert!(
        f.board
            .handle_hook_agent(
                HookKind::SessionStart,
                &p("mismatched"),
                Some(tag),
                Agent::Codex,
                Timestamp::now(),
            )
            .is_none()
    );
    f.board.handle_hook_agent(
        HookKind::SessionStart,
        &p("other"),
        None,
        Agent::Codex,
        Timestamp::now(),
    );
    f.board.handle_hook_agent(
        HookKind::SessionStart,
        &p(CODEX_ID),
        Some(tag),
        Agent::Codex,
        Timestamp::now(),
    );
    let bound = f.board.session_id_for_tag(tag);
    let second = r.resume_history(&launcher, CODEX_ID, &f.repo);
    let count = f
        .board
        .sessions(None)
        .iter()
        .filter(|s| !s.status.is_terminal())
        .count();
    launcher.end_all();
    assert_eq!(bound.as_deref(), Some(CODEX_ID));
    assert!(matches!(second, Err(ResumeError::Running)));
    assert_eq!(count, 1);
}

// ---- 새 버전 적용 재시작 (DESIGN.md 4.5) ----

/// 떠 있는 가짜 claude로 띄우고 hook으로 대화 id를 묶어 `Idle`로 만든다. 돌려주는 값은 (launcher, 옛 tag).
fn idle_owned(f: &Fixture, sid: &str) -> (Launcher, Uuid) {
    let launcher =
        Launcher::with_program(f.board.clone(), lasting_claude(&f.root).to_string_lossy());
    let s = launcher
        .launch_in(
            &f.project_id,
            None,
            f.repo.clone(),
            Agent::Claude,
            Vec::new(),
        )
        .unwrap();
    let tag = s.origin.tag();
    for kind in [
        HookKind::SessionStart,
        HookKind::UserPromptSubmit,
        HookKind::Stop,
    ] {
        let p = HookPayload::parse(
            serde_json::json!({"session_id": sid, "prompt": "hi"})
                .to_string()
                .as_bytes(),
        )
        .unwrap();
        f.board
            .handle_terminal_hook(kind, &p, tag, Timestamp::now());
    }
    let got = f
        .board
        .sessions(None)
        .into_iter()
        .find(|s| s.id == sid)
        .unwrap();
    assert_eq!(got.status, Status::Idle);
    (launcher, tag)
}

fn session_by_tag(board: &Board, tag: Uuid) -> Option<Session> {
    board
        .sessions(None)
        .into_iter()
        .find(|s| s.origin.tag() == tag)
}

#[test]
fn restart_relaunches_with_resume_flag_in_same_folder() {
    let f = fixture();
    let (launcher, old) = idle_owned(&f, SID);
    f.board.rename(SID, Some("로그인 고치기")).unwrap();
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    observe_all(&r, &f.board);

    let s = r.restart(&launcher, SID, Duration::ZERO).unwrap();
    observe_all(&r, &f.board);
    assert_ne!(s.origin.tag(), old);
    assert_eq!(s.name.as_deref(), Some("로그인 고치기"), "이름 유지");
    assert_eq!(
        paths::compare_key(&s.workspace),
        paths::compare_key(&f.repo)
    );
    wait_output(&launcher, &s.id, &format!("ARGS=--resume {SID}"));
    assert!(
        session_by_tag(&f.board, old).is_none(),
        "옛 세션은 보드에서 빠진다"
    );
    let (store, _) = SessionStore::load(f.root.join(FILE_NAME));
    let rec = store
        .records()
        .iter()
        .find(|x| x.tag == s.origin.tag())
        .unwrap();
    assert_eq!(rec.resumed_from.as_deref(), Some(SID));
    assert!(rec.prompted);
    // [이어서]와 같이 새 세션이 대화 id를 받으면 옛 tag 기록은 합쳐져 사라진다.
    hook(
        &f.board,
        HookKind::SessionStart,
        serde_json::json!({"session_id": SID, "cwd": f.repo, "source": "resume"}),
        Some(s.origin.tag()),
    );
    observe_all(&r, &f.board);
    let (store, _) = SessionStore::load(f.root.join(FILE_NAME));
    assert!(
        !store.records().iter().any(|x| x.tag == old),
        "옛 tag 기록은 남지 않는다: {:?}",
        store.records()
    );
    assert_eq!(store.records().len(), 1);
    assert_eq!(store.records()[0].session_id.as_deref(), Some(SID));
    launcher.end_all();
}

#[test]
fn restart_publishes_new_session_before_restarted_event() {
    let f = fixture();
    let (launcher, old) = idle_owned(&f, SID);
    f.board.rename(SID, Some("이름")).unwrap();
    let group = f.board.create_group(&f.project_id, "대응").unwrap();
    f.board.set_group(SID, Some(&group.id)).unwrap();
    f.board.flush();
    let mut rx = f.board.events().subscribe();
    let (r, _) = Restore::open(f.root.join(FILE_NAME));

    let s = r.restart(&launcher, SID, Duration::ZERO).unwrap();
    let new = s.origin.tag();
    let mut seen = Vec::new();
    while let Ok(e) = rx.try_recv() {
        match e {
            BoardEvent::SessionUpserted { session } if session.origin.tag() == new => {
                assert_eq!(
                    session.name.as_deref(),
                    Some("이름"),
                    "처음부터 이름이 붙어 있다"
                );
                assert_eq!(
                    session.group.as_deref(),
                    Some(group.id.as_str()),
                    "처음부터 같은 그룹"
                );
                seen.push("upserted-new".to_owned())
            }
            BoardEvent::SessionRestarted { old_tag, new_tag } => {
                assert_eq!((old_tag, new_tag), (old, new));
                seen.push("restarted".to_owned())
            }
            BoardEvent::SessionRemoved { session_id } if session_id == SID => {
                seen.push("removed-old".to_owned())
            }
            _ => {}
        }
    }
    assert_eq!(seen, ["upserted-new", "restarted", "removed-old"]);
    launcher.end_all();
}

#[test]
fn restart_keeps_session_without_conversation() {
    let f = fixture();
    let (launcher, old) = idle_owned(&f, SID);
    let projects = f.root.join("claude-projects");
    std::fs::create_dir_all(projects.join("x")).unwrap();
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    let r = r.with_transcripts(projects);

    assert!(matches!(
        r.restart(&launcher, SID, Duration::ZERO),
        Err(ResumeError::NotFound)
    ));
    let s = session_by_tag(&f.board, old).unwrap();
    assert_eq!(s.status, Status::Idle, "옛 세션 그대로");
    assert!(
        launcher
            .restart_candidates(Timestamp::now(), Duration::ZERO)
            .is_empty(),
        "다시 고르지 않는다"
    );
    assert!(!launcher.restart_ready(SID, Duration::ZERO));
    launcher.end_all();
}

#[test]
fn restart_rechecks_and_leaves_busy_session() {
    let f = fixture();
    let (launcher, old) = idle_owned(&f, SID);
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    assert!(launcher.restart_ready(SID, Duration::ZERO));
    // 후보로 고른 뒤 사용자가 글자를 쳤다.
    launcher.input(SID, b"abc").unwrap();

    assert!(matches!(
        r.restart(&launcher, SID, Duration::ZERO),
        Err(ResumeError::NotReady)
    ));
    let s = session_by_tag(&f.board, old).unwrap();
    assert_eq!(s.status, Status::Idle, "끄지 않는다");
    assert_eq!(s.exit_code, None);
    // 건너뛰지 않았다: Enter를 치고 나면 다시 준비된다.
    launcher.input(SID, b"\r").unwrap();
    assert!(launcher.restart_ready(SID, Duration::ZERO));
    launcher.end_all();
}

#[test]
fn restart_gives_up_when_old_process_lingers() {
    let f = fixture();
    let (launcher, old) = idle_owned(&f, SID);
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    // 끝났다는 보고가 오지 않는다(끝나지 않는 프로세스와 같다).
    launcher.hold_exit_reports();

    assert!(matches!(
        r.restart_with(&launcher, SID, Duration::ZERO, Duration::from_millis(200)),
        Err(ResumeError::Running)
    ));
    let owned: Vec<Session> = f.board.sessions(None);
    assert_eq!(owned.len(), 1, "새 프로세스를 띄우지 않는다: {owned:?}");
    assert_eq!(owned[0].origin.tag(), old);
    assert!(!launcher.restart_ready(SID, Duration::ZERO));
}

/// 기록 작업처럼 받은 `session.upserted`를 순서대로 기록에 반영한다(옛 세션의 `stopped`도 지나간다).
fn observe_events(
    r: &Restore,
    board: &Board,
    rx: &mut tokio::sync::broadcast::Receiver<BoardEvent>,
) {
    while let Ok(e) = rx.try_recv() {
        if let BoardEvent::SessionUpserted { session } = e {
            r.observe(&session, board).unwrap();
        }
    }
}

/// 서버가 끝나고 다시 켜졌을 때: 같은 설정의 새 보드(세션 없음)와 같은 파일로 연 목록.
fn ids_after_restart(f: &Fixture) -> Vec<String> {
    let board = Board::load(f.root.join("config.toml")).unwrap();
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    ids(&r.list(&board))
}

#[test]
fn restart_gap_keeps_the_conversation_resumable() {
    let f = fixture();
    let (launcher, _) = idle_owned(&f, SID);
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    observe_all(&r, &f.board);
    let mut rx = f.board.events().subscribe();

    let s = r.restart(&launcher, SID, Duration::ZERO).unwrap();
    observe_events(&r, &f.board, &mut rx);
    assert_eq!(s.id, s.origin.tag().to_string(), "첫 hook 전");
    // 새 세션이 대화 id를 받기 전에 서버가 끝났다.
    launcher.end_all();
    assert_eq!(ids_after_restart(&f), vec![SID]);
}

#[test]
fn failed_restart_after_stop_stays_resumable() {
    let f = fixture();
    let (launcher, old) = idle_owned(&f, SID);
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    observe_all(&r, &f.board);
    let mut rx = f.board.events().subscribe();
    launcher.hold_exit_reports();

    assert!(matches!(
        r.restart_with(&launcher, SID, Duration::ZERO, Duration::from_millis(200)),
        Err(ResumeError::Running)
    ));
    observe_events(&r, &f.board, &mut rx);
    assert_eq!(
        session_by_tag(&f.board, old).unwrap().status,
        Status::Stopped
    );
    assert_eq!(ids(&r.list(&f.board)), vec![SID], "지금 목록");
    assert_eq!(ids_after_restart(&f), vec![SID], "다시 켠 뒤 목록");
    launcher.end_all();
}

#[test]
fn restart_does_not_launch_when_server_ends_after_stop() {
    let f = fixture();
    let (launcher, old) = idle_owned(&f, SID);
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    observe_all(&r, &f.board);
    let mut rx = f.board.events().subscribe();
    launcher.shut_down_after_stop();

    assert!(matches!(
        r.restart(&launcher, SID, Duration::ZERO),
        Err(ResumeError::ShuttingDown)
    ));
    observe_events(&r, &f.board, &mut rx);
    let owned: Vec<Session> = f.board.sessions(None);
    assert_eq!(owned.len(), 1, "새 프로세스를 띄우지 않는다: {owned:?}");
    assert_eq!(owned[0].origin.tag(), old);
    assert_eq!(ids_after_restart(&f), vec![SID]);
    launcher.end_all();
}

#[test]
fn restarted_session_keeps_the_old_started_at() {
    let f = fixture();
    let (launcher, old) = idle_owned(&f, SID);
    let started = session_by_tag(&f.board, old).unwrap().started_at;
    std::thread::sleep(Duration::from_millis(20));
    let mut rx = f.board.events().subscribe();
    let (r, _) = Restore::open(f.root.join(FILE_NAME));

    let s = r.restart(&launcher, SID, Duration::ZERO).unwrap();
    let new = s.origin.tag();
    let first = std::iter::from_fn(|| rx.try_recv().ok())
        .find_map(|e| match e {
            BoardEvent::SessionUpserted { session } if session.origin.tag() == new => Some(session),
            _ => None,
        })
        .unwrap();
    assert_eq!(first.started_at, started, "첫 upsert부터 옛 시각");
    assert_eq!(s.started_at, started);
    launcher.end_all();
}

#[test]
fn restart_keeps_the_name_when_the_group_is_gone() {
    let f = fixture();
    let (launcher, old) = idle_owned(&f, SID);
    // 옛 세션을 고른 뒤 그 그룹이 지워졌다: 없는 그룹 id를 붙이려 한다.
    carry_name_group(
        &f.board,
        SID,
        Some("이름".to_owned()),
        Some("deleted-group".to_owned()),
    );
    let got = session_by_tag(&f.board, old).unwrap();
    assert_eq!(got.name.as_deref(), Some("이름"));
    assert_eq!(got.group, None);
    launcher.end_all();
}

#[test]
fn stopping_the_restarted_tab_before_binding_ends_the_conversation() {
    let f = fixture();
    let (launcher, _) = idle_owned(&f, SID);
    let (r, _) = Restore::open(f.root.join(FILE_NAME));
    observe_all(&r, &f.board);
    let mut rx = f.board.events().subscribe();

    let s = r.restart(&launcher, SID, Duration::ZERO).unwrap();
    observe_events(&r, &f.board, &mut rx);
    // 사용자가 묶이기 전의 새 탭을 껐다.
    launcher.stop(&s.origin.tag().to_string()).unwrap();
    f.board.flush();
    observe_events(&r, &f.board, &mut rx);
    assert!(ids(&r.list(&f.board)).is_empty(), "지금 목록");
    launcher.end_all();
    assert!(ids_after_restart(&f).is_empty(), "다시 켠 뒤 목록");
}
