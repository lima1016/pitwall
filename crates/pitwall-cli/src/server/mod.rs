//! HTTP 서버. 항상 127.0.0.1에만 바인딩한다.

mod api;
pub mod auth;
mod ws;

use std::net::{Ipv4Addr, SocketAddr};
use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;

use axum::Router;
use axum::middleware;
use axum::routing::{delete, get, post};
use pitwall_core::launch::Launcher;
use pitwall_core::session::registry::Board;

use crate::embed;
use crate::runtime::{self, Runtime};

/// 변경 사항을 모아 UI로 보내는 간격 (PreToolUse 디바운스).
const FLUSH_EVERY: Duration = Duration::from_millis(250);
const STALE_CHECK_EVERY: Duration = Duration::from_secs(60);

/// `pitwall hook`이 owned 세션 tag를 실어 보내는 헤더 (DESIGN.md 4.5).
pub const TAG_HEADER: &str = "x-pitwall-session-tag";

#[derive(Clone)]
pub struct AppState {
    pub board: Arc<Board>,
    pub launcher: Arc<Launcher>,
    pub token: String,
    pub port: u16,
}

impl AppState {
    pub fn new(board: Arc<Board>, launcher: Launcher, token: String, port: u16) -> Self {
        AppState {
            board,
            launcher: Arc::new(launcher),
            token,
            port,
        }
    }
}

/// 바인딩 주소. 127.0.0.1 외 주소는 만들 수 없게 포트만 받는다.
pub fn bind_addr(port: u16) -> SocketAddr {
    SocketAddr::from((Ipv4Addr::LOCALHOST, port))
}

pub fn router(state: AppState) -> Router {
    Router::new()
        .route(
            "/api/projects",
            get(api::list_projects).post(api::add_project),
        )
        .route("/api/projects/{id}", delete(api::remove_project))
        .route(
            "/api/sessions",
            get(api::list_sessions).post(api::create_session),
        )
        .route("/api/sessions/{id}/stop", post(api::stop_session))
        .route("/hooks/{event}", post(api::receive_hook))
        .route("/ws", get(ws::handler))
        .fallback(embed::static_handler)
        .layer(middleware::from_fn_with_state(state.clone(), auth::guard))
        .with_state(state)
}

pub struct ServeOptions {
    pub config_path: PathBuf,
    pub port: Option<u16>,
    pub open_browser: bool,
}

/// 서버를 띄우고 Ctrl+C가 올 때까지 실행한다.
pub async fn serve(opts: ServeOptions) -> anyhow::Result<()> {
    let config_path = opts.config_path.clone();
    let board = tokio::task::spawn_blocking(move || Board::load(config_path)).await??;
    let board = Arc::new(board);
    let port = opts.port.unwrap_or_else(|| board.port());
    let addr = bind_addr(port);
    let listener = tokio::net::TcpListener::bind(addr).await?;

    let token = runtime::new_token();
    let runtime_path = runtime::path();
    Runtime {
        port,
        token: token.clone(),
        pid: std::process::id(),
    }
    .write(&runtime_path)?;

    spawn_background(board.clone());

    let url = format!("http://{addr}/#token={token}");
    tracing::info!("pitwall listening on http://{addr}/");
    println!("pitwall: {url}");
    if opts.open_browser && webbrowser::open(&url).is_err() {
        println!("Could not open a browser. Open the URL above manually.");
    }

    let launcher = Launcher::new(board.clone());
    let state = AppState::new(board, launcher, token, port);
    let result = axum::serve(listener, router(state))
        .with_graceful_shutdown(async {
            let _ = tokio::signal::ctrl_c().await;
        })
        .await;
    let _ = std::fs::remove_file(&runtime_path);
    Ok(result?)
}

fn spawn_background(board: Arc<Board>) {
    let b = board.clone();
    tokio::spawn(async move {
        let mut t = tokio::time::interval(FLUSH_EVERY);
        loop {
            t.tick().await;
            b.flush();
        }
    });
    tokio::spawn(async move {
        let mut t = tokio::time::interval(STALE_CHECK_EVERY);
        loop {
            t.tick().await;
            board.tick_stale(chrono::Utc::now());
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::body::Body;
    use axum::http::{Request, StatusCode, header};
    use http_body_util::BodyExt;
    use tower::ServiceExt;

    const TOKEN: &str = "test-token";
    const HOST: &str = "127.0.0.1:7311";

    /// 테스트에서는 claude 대신 셸을 띄운다.
    const TEST_PROGRAM: &str = if cfg!(windows) { "cmd" } else { "sh" };

    fn state(dir: &std::path::Path) -> AppState {
        let board = Arc::new(Board::load(dir.join("config.toml")).unwrap());
        let launcher = Launcher::with_program(board.clone(), TEST_PROGRAM);
        AppState::new(board, launcher, TOKEN.into(), 7311)
    }

    fn req(method: &str, path: &str) -> axum::http::request::Builder {
        Request::builder()
            .method(method)
            .uri(path)
            .header(header::HOST, HOST)
    }

    fn authed(method: &str, path: &str) -> axum::http::request::Builder {
        req(method, path).header(header::AUTHORIZATION, format!("Bearer {TOKEN}"))
    }

    async fn send(st: &AppState, r: Request<Body>) -> (StatusCode, String, String) {
        let res = router(st.clone()).oneshot(r).await.unwrap();
        let status = res.status();
        let ct = res
            .headers()
            .get(header::CONTENT_TYPE)
            .map(|v| v.to_str().unwrap().to_owned())
            .unwrap_or_default();
        let body = res.into_body().collect().await.unwrap().to_bytes();
        (status, ct, String::from_utf8_lossy(&body).into_owned())
    }

    fn json_body(v: serde_json::Value) -> Body {
        Body::from(v.to_string())
    }

    #[test]
    fn binds_to_loopback_only() {
        let addr = bind_addr(pitwall_core::project::DEFAULT_PORT);
        assert_eq!(addr.ip().to_string(), "127.0.0.1");
        assert_eq!(addr.port(), 7311);
    }

    #[tokio::test]
    async fn root_serves_html_without_token() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let (status, ct, body) = send(&st, req("GET", "/").body(Body::empty()).unwrap()).await;
        assert_eq!(status, StatusCode::OK);
        assert!(ct.starts_with("text/html"), "{ct}");
        assert!(body.contains("pitwall"));
    }

    #[tokio::test]
    async fn unknown_route_falls_back_and_missing_asset_404() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let (s, ct, _) = send(&st, req("GET", "/projects/x").body(Body::empty()).unwrap()).await;
        assert_eq!(s, StatusCode::OK);
        assert!(ct.starts_with("text/html"));
        let (s, _, _) = send(
            &st,
            req("GET", "/assets/nope.js").body(Body::empty()).unwrap(),
        )
        .await;
        assert_eq!(s, StatusCode::NOT_FOUND);
    }

    #[tokio::test]
    async fn api_without_token_is_401() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        for path in ["/api/projects", "/api/sessions"] {
            let (s, _, _) = send(&st, req("GET", path).body(Body::empty()).unwrap()).await;
            assert_eq!(s, StatusCode::UNAUTHORIZED, "{path}");
        }
        let r = req("GET", "/api/sessions")
            .header(header::AUTHORIZATION, "Bearer wrong")
            .body(Body::empty())
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::UNAUTHORIZED);
        let r = req("POST", "/hooks/Stop").body(Body::from("{}")).unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::UNAUTHORIZED);
    }

    #[tokio::test]
    async fn wrong_origin_or_host_is_403() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let r = authed("GET", "/api/sessions")
            .header(header::ORIGIN, "http://evil.example")
            .body(Body::empty())
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::FORBIDDEN);

        // DNS rebinding: 다른 이름으로 들어온 요청
        let r = Request::get("/")
            .header(header::HOST, "evil.example:7311")
            .body(Body::empty())
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::FORBIDDEN);

        let r = authed("GET", "/api/sessions")
            .header(header::ORIGIN, "http://127.0.0.1:7311")
            .body(Body::empty())
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::OK);
    }

    #[tokio::test]
    async fn hook_then_sessions_api_shows_session() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let hook = json!({"session_id": "s1", "cwd": dir.path(), "prompt": "hi"});
        let r = authed("POST", "/hooks/UserPromptSubmit")
            .body(json_body(hook))
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::NO_CONTENT);

        let (s, _, body) = send(
            &st,
            authed("GET", "/api/sessions").body(Body::empty()).unwrap(),
        )
        .await;
        assert_eq!(s, StatusCode::OK);
        let v: serde_json::Value = serde_json::from_str(&body).unwrap();
        assert_eq!(v[0]["id"], "s1");
        assert_eq!(v[0]["status"], "working");
        assert_eq!(v[0]["last_prompt"], "hi");
    }

    /// owned 세션: tag 헤더가 있는 첫 hook이 Claude session_id와 묶는다.
    #[tokio::test]
    async fn tagged_hook_binds_owned_session() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let tag = uuid::Uuid::new_v4();
        st.board
            .register_owned(tag, dir.path().to_owned(), None, chrono::Utc::now());

        let hook = |session: &str, tag_value: &str| {
            authed("POST", "/hooks/SessionStart")
                .header(TAG_HEADER, tag_value)
                .body(json_body(json!({"session_id": session, "cwd": dir.path()})))
                .unwrap()
        };
        assert_eq!(
            send(&st, hook("claude-1", &tag.to_string())).await.0,
            StatusCode::NO_CONTENT
        );
        // uuid가 아닌 tag는 무시하고 observed로 처리한다.
        assert_eq!(
            send(&st, hook("other", "not-a-uuid")).await.0,
            StatusCode::NO_CONTENT
        );

        let (_, _, body) = send(
            &st,
            authed("GET", "/api/sessions").body(Body::empty()).unwrap(),
        )
        .await;
        let v: serde_json::Value = serde_json::from_str(&body).unwrap();
        let find = |id: &str| {
            v.as_array()
                .unwrap()
                .iter()
                .find(|s| s["id"] == id)
                .cloned()
                .unwrap()
        };
        assert_eq!(v.as_array().unwrap().len(), 2);
        assert_eq!(find("claude-1")["origin"]["kind"], "owned");
        assert_eq!(find("claude-1")["origin"]["tag"], tag.to_string());
        assert_eq!(find("other")["origin"]["kind"], "observed");
    }

    /// 커밋 하나가 있는 git 저장소 `<dir>/app`을 만들고 프로젝트로 등록한다.
    fn repo_project(st: &AppState, dir: &std::path::Path) -> (std::path::PathBuf, String) {
        let repo = pitwall_core::paths::normalize(dir).join("app");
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
            let ok = std::process::Command::new("git")
                .arg("-C")
                .arg(&repo)
                .args(args)
                .status()
                .unwrap()
                .success();
            assert!(ok);
        }
        let id = st.board.add_project(&repo).unwrap().id;
        (repo, id)
    }

    fn create(body: serde_json::Value) -> Request<Body> {
        authed("POST", "/api/sessions")
            .header(header::CONTENT_TYPE, "application/json")
            .body(json_body(body))
            .unwrap()
    }

    fn parse(body: &str) -> serde_json::Value {
        serde_json::from_str(body).unwrap()
    }

    #[tokio::test]
    async fn session_routes_require_token() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let r = req("POST", "/api/sessions")
            .header(header::CONTENT_TYPE, "application/json")
            .body(json_body(
                json!({"project_id": "x", "location": "main_folder"}),
            ))
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::UNAUTHORIZED);
        let r = req("POST", "/api/sessions/x/stop")
            .body(Body::empty())
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::UNAUTHORIZED);
    }

    #[tokio::test]
    async fn create_owned_session_then_stop() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let (_, project_id) = repo_project(&st, dir.path());

        let (s, _, body) = send(
            &st,
            create(
                json!({"project_id": project_id, "location": "new_worktree", "branch": "feat/a"}),
            ),
        )
        .await;
        assert_eq!(s, StatusCode::CREATED, "{body}");
        let v = parse(&body);
        assert_eq!(v["origin"]["kind"], "owned");
        assert_eq!(v["status"], "starting");
        assert_eq!(v["branch"], "feat/a");
        assert_eq!(v["project_id"], project_id.as_str());
        let id = v["id"].as_str().unwrap().to_owned();
        assert_eq!(v["origin"]["tag"], id.as_str(), "첫 hook 전 id는 tag");
        assert!(
            pitwall_core::paths::normalize(dir.path())
                .join("app-a")
                .is_dir()
        );

        let stop = |id: &str| {
            authed("POST", &format!("/api/sessions/{id}/stop"))
                .body(Body::empty())
                .unwrap()
        };
        assert_eq!(send(&st, stop(&id)).await.0, StatusCode::NO_CONTENT);
        let (_, _, body) = send(
            &st,
            authed("GET", "/api/sessions").body(Body::empty()).unwrap(),
        )
        .await;
        assert_eq!(parse(&body)[0]["status"], "stopped");

        // observed 세션은 400, 없는 세션은 404.
        st.board.handle_hook(
            pitwall_core::hooks::HookKind::SessionStart,
            &pitwall_core::hooks::HookPayload {
                session_id: "obs".into(),
                cwd: Some(dir.path().to_owned()),
                ..Default::default()
            },
            chrono::Utc::now(),
        );
        assert_eq!(send(&st, stop("obs")).await.0, StatusCode::BAD_REQUEST);
        assert_eq!(send(&st, stop("nope")).await.0, StatusCode::NOT_FOUND);
    }

    #[tokio::test]
    async fn create_session_errors() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let (repo, project_id) = repo_project(&st, dir.path());

        let (s, _, _) = send(
            &st,
            create(json!({"project_id": "nope", "location": "main_folder"})),
        )
        .await;
        assert_eq!(s, StatusCode::NOT_FOUND);

        let (s, _, body) = send(
            &st,
            create(json!({"project_id": project_id, "location": "new_worktree", "branch": "a b"})),
        )
        .await;
        assert_eq!(s, StatusCode::BAD_REQUEST, "{body}");
        assert!(
            parse(&body)["error"]
                .as_str()
                .unwrap()
                .contains("whitespace")
        );

        let (s, _, _) = send(
            &st,
            create(json!({"project_id": project_id, "location": "existing_worktree", "worktree": dir.path()})),
        )
        .await;
        assert_eq!(s, StatusCode::BAD_REQUEST);

        // git 실패: 이미 있는 브랜치. git 오류 메시지를 그대로 돌려준다.
        let ok = std::process::Command::new("git")
            .arg("-C")
            .arg(&repo)
            .args(["branch", "taken"])
            .status()
            .unwrap()
            .success();
        assert!(ok);
        let (s, _, body) = send(
            &st,
            create(
                json!({"project_id": project_id, "location": "new_worktree", "branch": "taken"}),
            ),
        )
        .await;
        assert_eq!(s, StatusCode::UNPROCESSABLE_ENTITY, "{body}");
        assert!(parse(&body)["error"].as_str().unwrap().contains("taken"));

        let (s, _, _) = send(
            &st,
            create(json!({"project_id": project_id, "location": "somewhere"})),
        )
        .await;
        assert!(s.is_client_error());
        assert!(
            st.board.sessions(None).is_empty(),
            "실패하면 세션을 만들지 않는다"
        );
    }

    #[tokio::test]
    async fn unknown_hook_404_and_bad_json_400() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let r = authed("POST", "/hooks/Bogus")
            .body(Body::from("{}"))
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::NOT_FOUND);
        let r = authed("POST", "/hooks/Stop")
            .body(Body::from("not json"))
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::BAD_REQUEST);
    }

    #[tokio::test]
    async fn project_crud() {
        let dir = tempfile::tempdir().unwrap();
        let proj = dir.path().join("app");
        std::fs::create_dir_all(&proj).unwrap();
        let st = state(dir.path());

        let add = |p: &std::path::Path| {
            authed("POST", "/api/projects")
                .header(header::CONTENT_TYPE, "application/json")
                .body(json_body(json!({ "path": p })))
                .unwrap()
        };
        let (s, _, body) = send(&st, add(&proj)).await;
        assert_eq!(s, StatusCode::CREATED);
        let id = serde_json::from_str::<serde_json::Value>(&body).unwrap()["id"]
            .as_str()
            .unwrap()
            .to_owned();
        assert_eq!(send(&st, add(&proj)).await.0, StatusCode::CONFLICT);
        assert_eq!(
            send(&st, add(&proj.join("nope"))).await.0,
            StatusCode::BAD_REQUEST
        );

        let (_, _, body) = send(
            &st,
            authed("GET", "/api/projects").body(Body::empty()).unwrap(),
        )
        .await;
        let v: serde_json::Value = serde_json::from_str(&body).unwrap();
        assert_eq!(v[0]["name"], "app");
        assert_eq!(v[0]["session_count"], 0);

        let del = || {
            authed("DELETE", &format!("/api/projects/{id}"))
                .body(Body::empty())
                .unwrap()
        };
        assert_eq!(send(&st, del()).await.0, StatusCode::NO_CONTENT);
        assert_eq!(send(&st, del()).await.0, StatusCode::NOT_FOUND);
    }

    /// 실제 소켓으로 WebSocket 연결: 토큰 프로토콜, 스냅샷, 실시간 upsert.
    #[tokio::test]
    async fn websocket_streams_session_upserts() {
        use futures_util::StreamExt;
        use tokio_tungstenite::tungstenite::client::IntoClientRequest;

        let dir = tempfile::tempdir().unwrap();
        let listener = tokio::net::TcpListener::bind(bind_addr(0)).await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let mut st = state(dir.path());
        st.port = port;
        let board = st.board.clone();
        tokio::spawn(async move { axum::serve(listener, router(st)).await });

        // 토큰 없이 연결하면 거절
        let url = format!("ws://127.0.0.1:{port}/ws");
        assert!(
            tokio_tungstenite::connect_async(url.as_str())
                .await
                .is_err()
        );

        let mut request = url.as_str().into_client_request().unwrap();
        request.headers_mut().insert(
            header::SEC_WEBSOCKET_PROTOCOL,
            format!("pitwall, {TOKEN}").parse().unwrap(),
        );
        let (mut ws, resp) = tokio_tungstenite::connect_async(request).await.unwrap();
        assert_eq!(
            resp.headers().get(header::SEC_WEBSOCKET_PROTOCOL).unwrap(),
            "pitwall"
        );

        let payload = pitwall_core::hooks::HookPayload {
            session_id: "s1".into(),
            cwd: Some(dir.path().to_owned()),
            ..Default::default()
        };
        board.handle_hook(
            pitwall_core::hooks::HookKind::Stop,
            &payload,
            chrono::Utc::now(),
        );
        board.flush();

        let msg = tokio::time::timeout(Duration::from_secs(5), ws.next())
            .await
            .unwrap()
            .unwrap()
            .unwrap();
        let v: serde_json::Value = serde_json::from_str(msg.to_text().unwrap()).unwrap();
        assert_eq!(v["type"], "session.upserted");
        assert_eq!(v["session"]["id"], "s1");
        assert_eq!(v["session"]["status"], "idle");
    }

    type Ws = tokio_tungstenite::WebSocketStream<
        tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>,
    >;

    async fn serve_on_random_port(dir: &std::path::Path) -> (AppState, u16) {
        let listener = tokio::net::TcpListener::bind(bind_addr(0)).await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let mut st = state(dir);
        st.port = port;
        let app = router(st.clone());
        tokio::spawn(async move { axum::serve(listener, app).await });
        (st, port)
    }

    async fn connect_ws(port: u16) -> Ws {
        use tokio_tungstenite::tungstenite::client::IntoClientRequest;
        let mut request = format!("ws://127.0.0.1:{port}/ws")
            .into_client_request()
            .unwrap();
        request.headers_mut().insert(
            header::SEC_WEBSOCKET_PROTOCOL,
            format!("pitwall, {TOKEN}").parse().unwrap(),
        );
        tokio_tungstenite::connect_async(request).await.unwrap().0
    }

    async fn ws_send(ws: &mut Ws, v: serde_json::Value) {
        use futures_util::SinkExt;
        use tokio_tungstenite::tungstenite::Message;
        ws.send(Message::text(v.to_string())).await.unwrap();
    }

    /// `session_id`의 pty.output을 모아 `needle`이 나올 때까지 읽는다. 다른 메시지는 건너뛴다.
    async fn read_output_until(ws: &mut Ws, session_id: &str, needle: &str) -> String {
        use base64::Engine;
        use futures_util::StreamExt;
        let mut seen = Vec::new();
        let deadline = tokio::time::Instant::now() + Duration::from_secs(15);
        loop {
            let text = String::from_utf8_lossy(&seen).into_owned();
            if text.contains(needle) {
                return text;
            }
            let msg = tokio::time::timeout_at(deadline, ws.next())
                .await
                .unwrap_or_else(|_| panic!("timeout waiting for {needle:?}: {text:?}"))
                .unwrap()
                .unwrap();
            let Ok(text) = msg.to_text() else { continue };
            let v: serde_json::Value = serde_json::from_str(text).unwrap();
            if v["type"] == "pty.output" {
                assert_eq!(v["session_id"], session_id);
                let data = base64::engine::general_purpose::STANDARD
                    .decode(v["data"].as_str().unwrap())
                    .unwrap();
                seen.extend_from_slice(&data);
            }
        }
    }

    /// 브라우저 터미널: attach → 입력 → 출력, 새로 연결하면 링버퍼로 화면 복원.
    #[tokio::test]
    async fn websocket_pty_attach_input_and_restore() {
        let dir = tempfile::tempdir().unwrap();
        let (st, port) = serve_on_random_port(dir.path()).await;
        let (_, project_id) = repo_project(&st, dir.path());
        let launcher = st.launcher.clone();
        let session = tokio::task::spawn_blocking(move || {
            launcher.launch(&pitwall_core::launch::LaunchRequest {
                project_id,
                location: pitwall_core::launch::Location::MainFolder,
                branch: None,
                worktree: None,
                prompt: None,
            })
        })
        .await
        .unwrap()
        .unwrap();
        let id = session.id.clone();

        let mut ws = connect_ws(port).await;
        ws_send(&mut ws, json!({"type": "pty.attach", "session_id": id})).await;
        ws_send(
            &mut ws,
            json!({"type": "pty.resize", "session_id": id, "cols": 100, "rows": 40}),
        )
        .await;
        let line = if cfg!(windows) {
            "set /a 6000+1234\r\n"
        } else {
            "echo $((6000+1234))\n"
        };
        ws_send(
            &mut ws,
            json!({"type": "pty.input", "session_id": id, "data": line}),
        )
        .await;
        read_output_until(&mut ws, &id, "7234").await;

        // 새로고침: 새 연결에서 attach하면 링버퍼가 먼저 온다.
        let mut ws2 = connect_ws(port).await;
        ws_send(&mut ws2, json!({"type": "pty.attach", "session_id": id})).await;
        read_output_until(&mut ws2, &id, "7234").await;

        // 첫 hook으로 id가 바뀌어도 같은 터미널이 이어진다. 출력에는 새 id를 쓴다.
        let tag = session.origin.tag().unwrap();
        st.board.handle_hook_tagged(
            pitwall_core::hooks::HookKind::SessionStart,
            &pitwall_core::hooks::HookPayload {
                session_id: "claude-1".into(),
                cwd: Some(dir.path().to_owned()),
                ..Default::default()
            },
            Some(tag),
            chrono::Utc::now(),
        );
        let line = if cfg!(windows) {
            "set /a 1000+2345\r\n"
        } else {
            "echo $((1000+2345))\n"
        };
        // 옛 id(tag)로 보낸 입력도 받는다.
        ws_send(
            &mut ws,
            json!({"type": "pty.input", "session_id": id, "data": line}),
        )
        .await;
        read_output_until(&mut ws, "claude-1", "3345").await;

        st.launcher.stop("claude-1").unwrap();
    }

    /// 잘못된 메시지나 observed 세션 attach는 연결을 끊지 않고 무시한다.
    #[tokio::test]
    async fn websocket_ignores_bad_pty_messages() {
        use futures_util::StreamExt;
        let dir = tempfile::tempdir().unwrap();
        let (st, port) = serve_on_random_port(dir.path()).await;
        let mut ws = connect_ws(port).await;
        ws_send(&mut ws, json!({"type": "pty.attach", "session_id": "nope"})).await;
        ws_send(
            &mut ws,
            json!({"type": "pty.input", "session_id": "nope", "data": "x"}),
        )
        .await;
        ws_send(&mut ws, json!({"type": "bogus"})).await;
        ws_send(
            &mut ws,
            json!({"type": "pty.resize", "session_id": "nope", "cols": 0, "rows": 0}),
        )
        .await;

        // 연결은 살아 있다: 이후 이벤트를 계속 받는다.
        st.board.handle_hook(
            pitwall_core::hooks::HookKind::Stop,
            &pitwall_core::hooks::HookPayload {
                session_id: "s1".into(),
                cwd: Some(dir.path().to_owned()),
                ..Default::default()
            },
            chrono::Utc::now(),
        );
        st.board.flush();
        let msg = tokio::time::timeout(Duration::from_secs(5), ws.next())
            .await
            .unwrap()
            .unwrap()
            .unwrap();
        let v: serde_json::Value = serde_json::from_str(msg.to_text().unwrap()).unwrap();
        assert_eq!(v["type"], "session.upserted");
    }

    use serde_json::json;
}
