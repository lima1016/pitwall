use std::path::{Path as FsPath, PathBuf};
use std::time::{Duration, Instant};

use axum::body::Body;
use axum::http::{Request, StatusCode, header};
use http_body_util::BodyExt;
use jiff::Timestamp;
use pitwall_core::launch::Launcher;
use pitwall_core::paths;
use pitwall_core::restore::{FILE_NAME, SessionStore};
use tower::ServiceExt;

use super::*;
use crate::server::router;

const TOKEN: &str = "test-token";
const HOST: &str = "127.0.0.1:7311";
const SID: &str = "0b6c5f5e-6d3a-4c0b-9a51-3f1f0c2d9e7a";

struct Fixture {
    _dir: tempfile::TempDir,
    root: PathBuf,
    repo: PathBuf,
    project_id: String,
    st: AppState,
}

fn git_repo(root: &FsPath) -> PathBuf {
    let repo = root.join("app");
    std::fs::create_dir_all(&repo).unwrap();
    for args in [
        &["init", "-q"][..],
        &[
            "-c",
            "user.name=t",
            "-c",
            "user.email=t@example.com",
            "-c",
            "commit.gpgsign=false",
            "commit",
            "-q",
            "--allow-empty",
            "-m",
            "init",
        ][..],
    ] {
        let ok = pitwall_core::process::command("git")
            .arg("-C")
            .arg(&repo)
            .args(args)
            .status()
            .unwrap()
            .success();
        assert!(ok);
    }
    repo
}

/// 받은 인자를 그대로 출력하고 끝나는 가짜 claude.
fn fake_claude(dir: &FsPath) -> PathBuf {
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

/// `sessions.json`에 기록을 심고 복원을 켠 상태.
fn fixture(seed: &[&str]) -> Fixture {
    let dir = tempfile::tempdir().unwrap();
    let root = paths::normalize(dir.path());
    let repo = git_repo(&root);
    let board = Arc::new(Board::load(root.join("config.toml")).unwrap());
    let project_id = board.add_project(&repo).unwrap().id;

    let file = root.join(FILE_NAME);
    let mut store = SessionStore::load(file.clone()).0;
    for (i, sid) in seed.iter().enumerate() {
        let rec = serde_json::json!({
            "tag": uuid::Uuid::new_v4(),
            "session_id": sid,
            "project_id": project_id,
            "workspace": repo,
            "location": "main_folder",
            "branch": "main",
            "started_at": Timestamp::now().to_string(),
            "last_at": (Timestamp::now() + jiff::SignedDuration::from_secs(i as i64)).to_string(),
            // 서버·PC가 꺼지며 끊긴 세션. 사용자가 끝낸 `stopped`·`ended`는 목록에 없다.
            "last_status": "working",
            "prompted": true,
        });
        store.upsert(serde_json::from_value(rec).unwrap());
    }
    store.save().unwrap();

    let launcher = Launcher::with_program(board.clone(), fake_claude(&root).to_string_lossy());
    let mut st = AppState::new(board, launcher, TOKEN.into(), 7311);
    st.restore = Some(Arc::new(open(file, None, None)));
    Fixture {
        _dir: dir,
        root,
        repo,
        project_id,
        st,
    }
}

fn authed(method: &str, path: &str) -> Request<Body> {
    Request::builder()
        .method(method)
        .uri(path)
        .header(header::HOST, HOST)
        .header(header::AUTHORIZATION, format!("Bearer {TOKEN}"))
        .body(Body::empty())
        .unwrap()
}

async fn send(st: &AppState, r: Request<Body>) -> (StatusCode, serde_json::Value) {
    let res = router(st.clone()).oneshot(r).await.unwrap();
    let status = res.status();
    let body = res.into_body().collect().await.unwrap().to_bytes();
    let v = serde_json::from_slice(&body).unwrap_or(serde_json::Value::Null);
    (status, v)
}

fn ids(v: &serde_json::Value) -> Vec<String> {
    v.as_array()
        .unwrap()
        .iter()
        .map(|x| x["session_id"].as_str().unwrap().to_owned())
        .collect()
}

#[tokio::test]
async fn routes_require_token() {
    let f = fixture(&[SID]);
    for (method, path) in [
        ("GET", "/api/sessions/resumable".to_owned()),
        ("POST", format!("/api/sessions/resumable/{SID}/resume")),
        ("DELETE", format!("/api/sessions/resumable/{SID}")),
        ("POST", format!("/api/sessions/{SID}/adopt")),
    ] {
        let r = Request::builder()
            .method(method)
            .uri(&path)
            .header(header::HOST, HOST)
            .body(Body::empty())
            .unwrap();
        let (s, _) = send(&f.st, r).await;
        assert_eq!(s, StatusCode::UNAUTHORIZED, "{method} {path}");
    }
}

#[tokio::test]
async fn disabled_restore_lists_nothing() {
    let mut f = fixture(&[SID]);
    f.st.restore = None;
    let (s, v) = send(&f.st, authed("GET", "/api/sessions/resumable")).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(v, serde_json::json!([]));
    let (s, _) = send(
        &f.st,
        authed("POST", &format!("/api/sessions/resumable/{SID}/resume")),
    )
    .await;
    assert_eq!(s, StatusCode::NOT_FOUND);
}

#[tokio::test]
async fn list_shows_records_from_startup() {
    let f = fixture(&["older", SID]);
    let (s, v) = send(&f.st, authed("GET", "/api/sessions/resumable")).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(ids(&v), vec![SID, "older"]);
    let item = &v[0];
    assert_eq!(item["project_id"], f.project_id);
    assert_eq!(item["location"], "main_folder");
    assert_eq!(item["branch"], "main");
    assert_eq!(item["last_status"], "working");
    assert!(item["workspace"].is_string());
    assert!(item["last_at"].is_string());
}

#[tokio::test]
async fn resume_launches_claude_with_resume_flag() {
    let f = fixture(&[SID]);
    for bad in ["-x", "a.b", "a%25b", "a%20b"] {
        let (s, _) = send(
            &f.st,
            authed("POST", &format!("/api/sessions/resumable/{bad}/resume")),
        )
        .await;
        assert_eq!(s, StatusCode::BAD_REQUEST, "{bad}");
    }
    let (s, _) = send(
        &f.st,
        authed("POST", "/api/sessions/resumable/unknown/resume"),
    )
    .await;
    assert_eq!(s, StatusCode::NOT_FOUND);

    let (s, v) = send(
        &f.st,
        authed("POST", &format!("/api/sessions/resumable/{SID}/resume")),
    )
    .await;
    assert_eq!(s, StatusCode::CREATED, "{v}");
    assert_eq!(v["origin"]["kind"], "owned");
    let id = v["id"].as_str().unwrap().to_owned();
    assert_eq!(
        paths::compare_key(FsPath::new(v["workspace"].as_str().unwrap())),
        paths::compare_key(&f.repo)
    );

    // 실제로 `--resume <id>` 인자로 실행됐다.
    let start = Instant::now();
    loop {
        let (_, att) = f.st.launcher.attach(&id).unwrap();
        let text = String::from_utf8_lossy(&att.backlog).into_owned();
        if text.contains(&format!("ARGS=--resume {SID}")) {
            break;
        }
        assert!(start.elapsed() < Duration::from_secs(15), "{text:?}");
        tokio::time::sleep(Duration::from_millis(30)).await;
    }

    // 목록에서 빠지고 다시 이어서 하면 404.
    let (_, v) = send(&f.st, authed("GET", "/api/sessions/resumable")).await;
    assert_eq!(v, serde_json::json!([]));
    let (s, _) = send(
        &f.st,
        authed("POST", &format!("/api/sessions/resumable/{SID}/resume")),
    )
    .await;
    assert_eq!(s, StatusCode::NOT_FOUND);
}

#[tokio::test]
async fn resume_conflicts_with_running_session() {
    let f = fixture(&[SID]);
    let payload = pitwall_core::hooks::HookPayload::parse(
        serde_json::json!({"session_id": SID, "cwd": f.repo})
            .to_string()
            .as_bytes(),
    )
    .unwrap();
    f.st.board.handle_hook(
        pitwall_core::hooks::HookKind::SessionStart,
        &payload,
        Timestamp::now(),
    );
    let (s, _) = send(
        &f.st,
        authed("POST", &format!("/api/sessions/resumable/{SID}/resume")),
    )
    .await;
    assert_eq!(s, StatusCode::CONFLICT);
}

#[tokio::test]
async fn forget_removes_only_the_record() {
    let f = fixture(&[SID, "other"]);
    let (s, _) = send(&f.st, authed("DELETE", "/api/sessions/resumable/-x")).await;
    assert_eq!(s, StatusCode::BAD_REQUEST);
    let (s, _) = send(&f.st, authed("DELETE", "/api/sessions/resumable/nope")).await;
    assert_eq!(s, StatusCode::NOT_FOUND);
    let (s, _) = send(
        &f.st,
        authed("DELETE", &format!("/api/sessions/resumable/{SID}")),
    )
    .await;
    assert_eq!(s, StatusCode::NO_CONTENT);

    let (_, v) = send(&f.st, authed("GET", "/api/sessions/resumable")).await;
    assert_eq!(ids(&v), vec!["other"]);
    let text = std::fs::read_to_string(f.root.join(FILE_NAME)).unwrap();
    assert!(!text.contains(SID));
    // 폴더는 그대로다.
    assert!(f.repo.is_dir());
}

/// 끝-끝: owned 세션을 띄우면 기록 작업이 파일에 남긴다. 첫 지시는 남지 않는다.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn recorder_writes_owned_sessions_without_prompt() {
    let f = fixture(&[]);
    let restore = f.st.restore.clone().unwrap();
    spawn_recorder(f.st.board.clone(), restore);
    let launcher = f.st.launcher.clone();
    let project_id = f.project_id.clone();
    let session = tokio::task::spawn_blocking(move || {
        let req: pitwall_core::launch::LaunchRequest = serde_json::from_value(serde_json::json!({
            "project_id": project_id, "location": "main_folder", "prompt": "SECRETPROMPT"
        }))
        .unwrap();
        launcher.launch(&req).unwrap()
    })
    .await
    .unwrap();
    f.st.board.flush();

    let tag = session.origin.tag().unwrap().to_string();
    let path = f.root.join(FILE_NAME);
    let start = Instant::now();
    loop {
        let text = std::fs::read_to_string(&path).unwrap_or_default();
        if text.contains(&tag) {
            assert!(!text.contains("SECRETPROMPT"), "{text}");
            break;
        }
        assert!(start.elapsed() < Duration::from_secs(15), "{text}");
        tokio::time::sleep(Duration::from_millis(30)).await;
    }
}

fn observed_hook(f: &Fixture, kind: pitwall_core::hooks::HookKind, sid: &str) {
    let payload = pitwall_core::hooks::HookPayload::parse(
        serde_json::json!({"session_id": sid, "cwd": f.repo})
            .to_string()
            .as_bytes(),
    )
    .unwrap();
    f.st.board.handle_hook(kind, &payload, Timestamp::now());
}

#[tokio::test]
async fn adopt_takes_over_an_ended_observed_session() {
    use pitwall_core::hooks::HookKind;
    let f = fixture(&[]);
    let adopt = |id: &str| authed("POST", &format!("/api/sessions/{id}/adopt"));

    let (s, _) = send(&f.st, adopt("-x")).await;
    assert_eq!(s, StatusCode::BAD_REQUEST);
    let (s, _) = send(&f.st, adopt(SID)).await;
    assert_eq!(s, StatusCode::NOT_FOUND);

    // 돌고 있으면 409.
    observed_hook(&f, HookKind::SessionStart, SID);
    let (s, _) = send(&f.st, adopt(SID)).await;
    assert_eq!(s, StatusCode::CONFLICT);

    // 끝나면 같은 폴더에서 `--resume <id>`로 owned를 띄운다.
    observed_hook(&f, HookKind::SessionEnd, SID);
    let (s, v) = send(&f.st, adopt(SID)).await;
    assert_eq!(s, StatusCode::CREATED, "{v}");
    assert_eq!(v["origin"]["kind"], "owned");
    let id = v["id"].as_str().unwrap().to_owned();
    let start = Instant::now();
    loop {
        let (_, att) = f.st.launcher.attach(&id).unwrap();
        let text = String::from_utf8_lossy(&att.backlog).into_owned();
        if text.contains(&format!("ARGS=--resume {SID}")) {
            break;
        }
        assert!(start.elapsed() < Duration::from_secs(15), "{text:?}");
        tokio::time::sleep(Duration::from_millis(30)).await;
    }
    assert!(!f.st.board.sessions(None).iter().any(|x| x.id == SID));
}

// ---- 세션 기록 (DESIGN.md M6.3-2) ----

fn with_history(f: &mut Fixture) -> PathBuf {
    let projects = f.root.join("claude-projects");
    let dir = projects.join("f");
    std::fs::create_dir_all(&dir).unwrap();
    let line = serde_json::json!({"type":"user","cwd":f.repo,"gitBranch":"main","sessionId":SID,
        "message":{"role":"user","content":"밖에서 시작"}});
    std::fs::write(dir.join(format!("{SID}.jsonl")), format!("{line}\n")).unwrap();
    f.st.restore = Some(Arc::new(open(
        f.root.join(FILE_NAME),
        Some(projects.clone()),
        None,
    )));
    projects
}

fn json_post(path: &str, body: serde_json::Value) -> Request<Body> {
    Request::builder()
        .method("POST")
        .uri(path)
        .header(header::HOST, HOST)
        .header(header::AUTHORIZATION, format!("Bearer {TOKEN}"))
        .header(header::CONTENT_TYPE, "application/json")
        .body(Body::from(body.to_string()))
        .unwrap()
}

#[tokio::test]
async fn history_lists_and_resumes_outside_sessions() {
    let mut f = fixture(&[]);
    with_history(&mut f);

    let (s, v) = send(&f.st, authed("GET", "/api/history")).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(ids(&v), vec![SID]);
    assert_eq!(v[0]["first_prompt"], "밖에서 시작");
    assert_eq!(v[0]["project_id"], f.project_id.as_str());
    assert_eq!(v[0]["resumable"], true);

    let (s, v) = send(
        &f.st,
        authed("GET", &format!("/api/history?project_id={}", f.project_id)),
    )
    .await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(ids(&v), vec![SID]);
    let (s, _) = send(&f.st, authed("GET", "/api/history?project_id=nope")).await;
    assert_eq!(s, StatusCode::NOT_FOUND);

    let resume = |id: &str, cwd: &FsPath| {
        json_post(
            &format!("/api/history/{id}/resume"),
            serde_json::json!({ "cwd": cwd }),
        )
    };
    let (s, _) = send(&f.st, resume("-x", &f.repo)).await;
    assert_eq!(s, StatusCode::BAD_REQUEST);
    let (s, _) = send(&f.st, resume("missing", &f.repo)).await;
    assert_eq!(s, StatusCode::NOT_FOUND);
    let (s, _) = send(&f.st, resume(SID, &f.root)).await;
    assert_eq!(s, StatusCode::BAD_REQUEST, "다른 폴더");

    let (s, v) = send(&f.st, resume(SID, &f.repo)).await;
    assert_eq!(s, StatusCode::CREATED, "{v}");
    assert_eq!(v["origin"]["kind"], "owned");
    let id = v["id"].as_str().unwrap().to_owned();
    let start = Instant::now();
    loop {
        let (_, att) = f.st.launcher.attach(&id).unwrap();
        let text = String::from_utf8_lossy(&att.backlog).into_owned();
        if text.contains(&format!("ARGS=--resume {SID}")) {
            break;
        }
        assert!(start.elapsed() < Duration::from_secs(15), "{text:?}");
        tokio::time::sleep(Duration::from_millis(30)).await;
    }
}

#[tokio::test]
async fn history_routes_require_token_and_work_without_restore() {
    let mut f = fixture(&[]);
    for (method, path) in [
        ("GET", "/api/history".to_owned()),
        ("POST", format!("/api/history/{SID}/resume")),
    ] {
        let r = Request::builder()
            .method(method)
            .uri(&path)
            .header(header::HOST, HOST)
            .body(Body::empty())
            .unwrap();
        let (s, _) = send(&f.st, r).await;
        assert_eq!(s, StatusCode::UNAUTHORIZED, "{method} {path}");
    }
    f.st.restore = None;
    let (s, v) = send(&f.st, authed("GET", "/api/history")).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(v, serde_json::json!([]));
}
