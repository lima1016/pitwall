//! CLI 명령을 실제 서버에 붙여 본다 (DESIGN.md 4.7). 서버는 임시 폴더의 설정과 `runtime.json`을 쓰고,
//! claude 대신 셸을 띄운다. 사용자의 `~/.pitwall`은 건드리지 않는다.

use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::{Duration, Instant};

use clap::Parser;
use pitwall_core::hooks::{HookKind, HookPayload};
use pitwall_core::launch::Launcher;
use pitwall_core::session::registry::Board;
use serde_json::Value;

use super::{CliResult, Command, Ctx, Exit, execute};
use crate::runtime::{Runtime, RuntimeFile};
use crate::server::{AppState, bind_addr, router};

/// 테스트에서는 claude 대신 셸을 띄운다.
const TEST_PROGRAM: &str = if cfg!(windows) { "cmd" } else { "sh" };

#[derive(Parser)]
struct Cli {
    #[command(subcommand)]
    command: Command,
}

fn parse(args: &[&str]) -> Result<Command, clap::Error> {
    Cli::try_parse_from(std::iter::once("pitwall").chain(args.iter().copied())).map(|c| c.command)
}

/// 명령 하나를 실행하고 (결과, stdout).
fn run(ctx: &Ctx, args: &[&str]) -> (CliResult, String) {
    let cmd = parse(args).unwrap_or_else(|e| panic!("{args:?}: {e}"));
    let mut out = Vec::new();
    let result = execute(cmd, ctx, &mut out);
    (result, String::from_utf8_lossy(&out).into_owned())
}

fn ok(ctx: &Ctx, args: &[&str]) -> String {
    let (result, out) = run(ctx, args);
    result.unwrap_or_else(|e| panic!("{args:?}: {e:?}"));
    out
}

fn exit_of(ctx: &Ctx, args: &[&str]) -> Exit {
    let (result, out) = run(ctx, args);
    assert_eq!(out, "", "오류일 때 stdout에는 쓰지 않는다: {args:?}");
    result.expect_err(&format!("{args:?} should fail")).exit
}

struct Server {
    st: AppState,
    ctx: Ctx,
    repo: PathBuf,
    _rt: tokio::runtime::Runtime,
    _dir: tempfile::TempDir,
}

impl Server {
    /// 서버를 띄우고, 프로젝트 `app`(커밋 하나 있는 git 저장소)을 등록하고, `runtime.json`을 쓴다.
    fn start() -> Server {
        let dir = tempfile::tempdir().unwrap();
        let rt = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .unwrap();
        let board = Arc::new(Board::load(dir.path().join("config.toml")).unwrap());
        let listener = rt
            .block_on(tokio::net::TcpListener::bind(bind_addr(0)))
            .unwrap();
        let port = listener.local_addr().unwrap().port();
        let launcher = Launcher::with_program(board.clone(), TEST_PROGRAM);
        let st = AppState::new(board.clone(), launcher, crate::runtime::new_token(), port);
        let app = router(st.clone());
        rt.spawn(async move { axum::serve(listener, app).await });
        // 실제 서버처럼 모아 둔 변경을 주기적으로 WebSocket에 내보낸다.
        rt.spawn(async move {
            loop {
                tokio::time::sleep(Duration::from_millis(50)).await;
                board.flush();
            }
        });

        let repo = make_repo(dir.path());
        st.board.add_project(&repo).unwrap();
        let runtime_path = dir.path().join("home").join("runtime.json");
        Runtime {
            port,
            token: st.token.clone(),
            pid: std::process::id(),
        }
        .write(&runtime_path)
        .unwrap();
        let ctx = Ctx {
            runtime_path,
            cwd: dir.path().to_owned(),
            session_tag: None,
            leader_key: None,
        };
        Server {
            st,
            ctx,
            repo,
            _rt: rt,
            _dir: dir,
        }
    }

    /// Claude Code hook이 온 것처럼 보드에 넣는다. `tag`가 있으면 owned 세션과 묶는다 (4.5).
    fn hook(&self, kind: HookKind, session_id: &str, tag: Option<&str>) {
        let payload = HookPayload {
            session_id: session_id.into(),
            cwd: Some(self.repo.clone()),
            ..Default::default()
        };
        let tag = tag.map(|t| t.parse().unwrap());
        self.st
            .board
            .handle_hook_tagged(kind, &payload, tag, jiff::Timestamp::now());
    }
}

impl Drop for Server {
    fn drop(&mut self) {
        for s in self.st.board.sessions(None) {
            let _ = self.st.launcher.stop(&s.id);
        }
    }
}

fn make_repo(dir: &Path) -> PathBuf {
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

fn sessions_json(ctx: &Ctx) -> Vec<Value> {
    serde_json::from_str::<Value>(&ok(ctx, &["sessions", "--json"]))
        .unwrap()
        .as_array()
        .unwrap()
        .clone()
}

/// `cond`가 참이 될 때까지 (최대 15초) 다시 본다.
fn eventually<T>(what: &str, mut cond: impl FnMut() -> Option<T>) -> T {
    let deadline = Instant::now() + Duration::from_secs(15);
    loop {
        if let Some(v) = cond() {
            return v;
        }
        assert!(Instant::now() < deadline, "timed out waiting for {what}");
        std::thread::sleep(Duration::from_millis(50));
    }
}

/// 셸에 보내면 `7234` 같은 계산 결과를 찍는 줄 (Enter는 `--enter`가 붙인다).
fn sum_line(a: u32, b: u32) -> String {
    if cfg!(windows) {
        format!("set /a {a}+{b}")
    } else {
        format!("echo $(({a}+{b}))")
    }
}

#[test]
fn arguments_are_checked_by_clap_with_exit_code_2() {
    let usage = |args: &[&str]| {
        let e = parse(args).err().unwrap_or_else(|| panic!("{args:?}"));
        assert_eq!(e.exit_code(), Exit::Usage as i32, "{args:?}");
    };
    usage(&["spawn", "--project", "app"]);
    usage(&["spawn", "--project", "app", "--main", "--worktree", "b"]);
    usage(&["spawn", "--project", "app", "--main", "--timeout", "5s"]);
    usage(&["wait", "s1"]);
    usage(&["wait", "s1", "--until", "running"]);
    usage(&["wait", "s1", "--until", "idle", "--timeout", "0"]);
    usage(&["wait", "s1", "--until", "idle", "--timeout", "1d"]);
    usage(&["send", "s1"]);
    usage(&["tail", "s1", "--bytes", "-1"]);

    let Command::Wait { until, timeout, .. } =
        parse(&["wait", "s1", "--until", "waiting", "--timeout", "90s"]).unwrap()
    else {
        panic!("wait")
    };
    assert_eq!(until, super::Until::Waiting);
    assert_eq!(timeout, Some(Duration::from_secs(90)));
    let Command::Spawn(args) = parse(&[
        "spawn",
        "--project",
        "app",
        "--existing",
        "../wt",
        "--wait-start",
        "--timeout",
        "2m",
    ])
    .unwrap() else {
        panic!("spawn")
    };
    assert_eq!(args.place.existing, Some(PathBuf::from("../wt")));
    assert_eq!(args.timeout, Some(Duration::from_secs(120)));
}

#[test]
fn without_a_server_every_command_exits_3() {
    let dir = tempfile::tempdir().unwrap();
    let mut ctx = Ctx {
        runtime_path: dir.path().join("runtime.json"),
        cwd: dir.path().to_owned(),
        session_tag: None,
        leader_key: None,
    };
    let commands: [&[&str]; 6] = [
        &["sessions"],
        &["spawn", "--project", "app", "--main"],
        &["wait", "s1", "--until", "any"],
        &["send", "s1", "hi"],
        &["stop", "s1"],
        &["tail", "s1"],
    ];
    // runtime.json 없음
    for args in commands {
        assert_eq!(exit_of(&ctx, args), Exit::NotRunning, "{args:?}");
    }
    // 깨진 파일
    std::fs::write(&ctx.runtime_path, "{not json").unwrap();
    assert_eq!(exit_of(&ctx, &["sessions"]), Exit::NotRunning);
    // 죽은 서버의 파일 (아무도 듣지 않는 포트)
    let port = std::net::TcpListener::bind(bind_addr(0))
        .unwrap()
        .local_addr()
        .unwrap()
        .port();
    ctx.runtime_path = dir.path().join("dead.json");
    Runtime {
        port,
        token: "t".into(),
        pid: 1,
    }
    .write(&ctx.runtime_path)
    .unwrap();
    for args in commands {
        assert_eq!(exit_of(&ctx, args), Exit::NotRunning, "{args:?}");
    }
}

#[test]
fn a_token_from_another_server_exits_4_and_is_never_printed() {
    let server = Server::start();
    let wrong = "0123456789abcdef-wrong-token";
    Runtime {
        port: server.st.port,
        token: wrong.into(),
        pid: 1,
    }
    .write(&server.ctx.runtime_path)
    .unwrap();
    for args in [&["sessions"][..], &["wait", "s1", "--until", "any"][..]] {
        let (result, out) = run(&server.ctx, args);
        let e = result.unwrap_err();
        assert_eq!(e.exit, Exit::Auth, "{args:?}");
        assert!(!e.message.contains(wrong) && !out.contains(wrong));
    }
}

#[test]
fn sessions_spawn_and_stop() {
    let server = Server::start();
    let ctx = &server.ctx;
    assert_eq!(ok(ctx, &["sessions"]), "no sessions\n");

    let id = ok(ctx, &["spawn", "--project", "app", "--main"]);
    let id = id.trim_end().to_owned();
    assert!(
        uuid::Uuid::parse_str(&id).is_ok(),
        "첫 hook 전 id는 tag: {id}"
    );

    let table = ok(ctx, &["sessions"]);
    let mut lines = table.lines();
    assert!(lines.next().unwrap().starts_with("ID"));
    let row = lines.next().unwrap();
    assert!(row.starts_with(&id), "{row}");
    for cell in ["app", "starting", "owned"] {
        assert!(row.contains(cell), "{row}");
    }

    // 프로젝트는 이름(대소문자 무시)·경로로 찾고, 새 worktree에서도 띄운다.
    let v: Value = serde_json::from_str(&ok(
        ctx,
        &[
            "spawn",
            "--project",
            "APP",
            "--worktree",
            "feat/cli",
            "--json",
        ],
    ))
    .unwrap();
    assert_eq!(v["branch"], "feat/cli");
    assert_eq!(v["origin"]["kind"], "owned");
    let second = v["id"].as_str().unwrap().to_owned();

    let list = sessions_json(ctx);
    assert_eq!(list.len(), 2);
    let repo = server.repo.to_string_lossy().into_owned();
    let filtered: Value =
        serde_json::from_str(&ok(ctx, &["sessions", "--project", &repo, "--json"])).unwrap();
    assert_eq!(filtered.as_array().unwrap().len(), 2);
    assert_eq!(
        exit_of(ctx, &["sessions", "--project", "nope"]),
        Exit::NotFound
    );
    assert_eq!(
        exit_of(ctx, &["spawn", "--project", "nope", "--main"]),
        Exit::NotFound
    );
    // 서버가 거절하는 요청 (이미 있는 브랜치) → 6
    assert_eq!(
        exit_of(
            ctx,
            &["spawn", "--project", "app", "--worktree", "feat/cli"]
        ),
        Exit::Refused
    );

    assert_eq!(ok(ctx, &["stop", &id]), "");
    assert_eq!(ok(ctx, &["stop", &second]), "");
    for s in sessions_json(ctx) {
        assert_eq!(s["status"], "stopped", "{s}");
    }
    assert_eq!(exit_of(ctx, &["stop", "no-such-session"]), Exit::NotFound);
}

#[test]
fn wait_follows_the_tag_to_the_claude_session_id() {
    let server = Server::start();
    let ctx = &server.ctx;
    let tag = ok(ctx, &["spawn", "--project", "app", "--main"])
        .trim_end()
        .to_owned();

    std::thread::scope(|scope| {
        let waiter =
            scope.spawn(|| ok(ctx, &["wait", &tag, "--until", "idle", "--timeout", "20s"]));
        // wait가 붙을 시간을 준 뒤 첫 hook(id 바뀜)과 Stop(한 턴 끝)을 보낸다.
        std::thread::sleep(Duration::from_millis(500));
        server.hook(HookKind::SessionStart, "claude-1", Some(&tag));
        std::thread::sleep(Duration::from_millis(200));
        server.hook(HookKind::Stop, "claude-1", None);
        assert_eq!(waiter.join().unwrap(), "claude-1 idle\n");
    });

    // 이미 조건이면 바로 끝난다. tag로도 찾는다.
    assert_eq!(
        ok(ctx, &["wait", &tag, "--until", "any"]),
        "claude-1 idle\n"
    );
    let v: Value =
        serde_json::from_str(&ok(ctx, &["wait", "claude-1", "--until", "idle", "--json"])).unwrap();
    assert_eq!(v["id"], "claude-1");
    assert_eq!(v["origin"]["tag"], tag.as_str());

    let (result, _) = run(
        ctx,
        &[
            "wait",
            "claude-1",
            "--until",
            "waiting",
            "--timeout",
            "300ms",
        ],
    );
    let e = result.unwrap_err();
    assert_eq!(e.exit, Exit::Timeout);
    assert!(e.message.contains("claude-1 is idle"), "{}", e.message);
    assert_eq!(
        exit_of(ctx, &["wait", "nope", "--until", "any"]),
        Exit::NotFound
    );

    ok(ctx, &["stop", &tag]);
    assert_eq!(
        exit_of(ctx, &["wait", "claude-1", "--until", "idle"]),
        Exit::Refused,
        "끝난 세션은 idle이 되지 않는다"
    );
    assert_eq!(
        ok(ctx, &["wait", "claude-1", "--until", "done"]),
        "claude-1 stopped\n"
    );
}

#[test]
fn spawn_wait_start_prints_the_claude_session_id() {
    let server = Server::start();
    let ctx = &server.ctx;
    std::thread::scope(|scope| {
        let spawner = scope.spawn(|| {
            ok(
                ctx,
                &[
                    "spawn",
                    "--project",
                    "app",
                    "--main",
                    "--wait-start",
                    "--timeout",
                    "20s",
                ],
            )
        });
        let tag = eventually("the spawned session", || {
            sessions_json(ctx)
                .first()
                .and_then(|s| s["id"].as_str().map(str::to_owned))
        });
        server.hook(HookKind::SessionStart, "claude-2", Some(&tag));
        assert_eq!(spawner.join().unwrap(), "claude-2\n");
    });

    let (result, out) = run(
        ctx,
        &[
            "spawn",
            "--project",
            "app",
            "--main",
            "--wait-start",
            "--timeout",
            "300ms",
        ],
    );
    assert_eq!(out, "");
    assert_eq!(result.unwrap_err().exit, Exit::Timeout);
}

#[test]
fn send_and_tail_through_the_terminal() {
    let server = Server::start();
    let ctx = &server.ctx;
    let id = ok(ctx, &["spawn", "--project", "app", "--main"])
        .trim_end()
        .to_owned();

    assert_eq!(
        ok(ctx, &["send", &id, &sum_line(6000, 1234), "--enter"]),
        ""
    );
    eventually("7234 in the terminal", || {
        ok(ctx, &["tail", &id]).contains("7234").then_some(())
    });
    let last = ok(ctx, &["tail", &id, "--bytes", "4"]);
    assert!(last.len() <= 4, "{last:?}");

    // id가 바뀐 뒤에도 tag로 보낸다. --follow는 세션이 끝나면 끝난다.
    server.hook(HookKind::SessionStart, "claude-3", Some(&id));
    std::thread::scope(|scope| {
        let follower = scope.spawn(|| ok(ctx, &["tail", &id, "--follow"]));
        std::thread::sleep(Duration::from_millis(500));
        ok(ctx, &["send", &id, &sum_line(1000, 2345), "--enter"]);
        eventually("3345 in the terminal", || {
            ok(ctx, &["tail", "claude-3"])
                .contains("3345")
                .then_some(())
        });
        ok(ctx, &["stop", &id]);
        let followed = follower.join().unwrap();
        assert!(followed.contains("3345"), "{followed:?}");
    });

    assert_eq!(
        exit_of(ctx, &["send", &id, "x"]),
        Exit::Refused,
        "끝난 세션"
    );
    assert_eq!(exit_of(ctx, &["send", &id, ""]), Exit::Usage);
    assert_eq!(exit_of(ctx, &["send", "nope", "x"]), Exit::NotFound);
    assert_eq!(exit_of(ctx, &["tail", "nope"]), Exit::NotFound);
}

#[test]
fn send_refuses_a_session_waiting_for_a_permission_answer_without_force() {
    let server = Server::start();
    let ctx = &server.ctx;
    let tag = ok(ctx, &["spawn", "--project", "app", "--main"])
        .trim_end()
        .to_owned();
    server.hook(HookKind::SessionStart, "claude-4", Some(&tag));
    let payload = HookPayload {
        session_id: "claude-4".into(),
        cwd: Some(server.repo.clone()),
        tool_name: Some("Bash".into()),
        ..Default::default()
    };
    let _pending = server
        .st
        .board
        .request_permission(&payload, None, jiff::Timestamp::now())
        .unwrap();
    assert_eq!(
        ok(ctx, &["wait", &tag, "--until", "waiting"]),
        "claude-4 needs_permission\n"
    );

    let (result, out) = run(ctx, &["send", &tag, "y", "--enter"]);
    assert_eq!(out, "");
    let e = result.unwrap_err();
    assert_eq!(e.exit, Exit::Refused);
    assert!(e.message.contains("--force"), "{}", e.message);
    // 사람이 직접 판단해 --force를 붙이면 보낸다.
    assert_eq!(ok(ctx, &["send", &tag, "echo", "--force"]), "");
}

/// CLI의 `/ws` 연결은 권한에 답할 수 없다: 답할 UI(앱) 수에 들지 않는다 (DESIGN.md 4.4).
/// 들면 앱을 닫고 `pitwall tail`만 켜 둔 동안 권한 요청이 50초씩 헛되이 기다린다.
#[test]
fn cli_websocket_is_not_counted_as_a_ui_client() {
    use std::sync::atomic::Ordering;
    let server = Server::start();
    let conn = super::http::Conn::load(&server.ctx.runtime_path).unwrap();
    let mut ws = super::ws::Ws::connect(&conn).unwrap();
    // Pong이 왔으면 서버는 이 연결을 이미 다루고 있다.
    ws.sync(|_| {}).unwrap();
    assert_eq!(server.st.ws_clients.load(Ordering::SeqCst), 0);
    ws.close();
}

/// ANSI 제어열과 줄바꿈을 뺀 글. 터미널이 긴 줄을 접거나 커서를 옮겨도 글만 남긴다.
fn plain_text(raw: &str) -> String {
    let mut out = String::new();
    let mut chars = raw.chars().peekable();
    while let Some(c) = chars.next() {
        match c {
            '\x1b' => match chars.next() {
                // CSI: 끝 글자(0x40..=0x7e)까지
                Some('[') => {
                    for c in chars.by_ref() {
                        if ('\x40'..='\x7e').contains(&c) {
                            break;
                        }
                    }
                }
                // OSC: BEL 또는 ESC \ 까지
                Some(']') => {
                    while let Some(c) = chars.next() {
                        if c == '\x07' {
                            break;
                        }
                        if c == '\x1b' {
                            chars.next();
                            break;
                        }
                    }
                }
                _ => {}
            },
            '\r' | '\n' => {}
            c if c.is_control() => {}
            c => out.push(c),
        }
    }
    out
}

/// 팀 메시지가 받는 셸에 그대로 한 번 들어간다: 한글·여러 줄·`$HOME`·4096바이트 (DESIGN.md 4.9).
/// 셸 출력에서 제어열·줄바꿈을 빼고 본문(줄바꿈 뺀 것)과 각 줄이 한 번씩 보이는지 본다. 셸마다 bracketed paste
/// 처리가 달라(sh는 표시를 글로 받을 수 있다) 표시 자체는 보지 않는다. 실제 Claude Code의 붙여넣기 처리는 수동 확인 몫이다.
#[test]
fn team_message_reaches_shell_intact() {
    let server = Server::start();
    let ctx = &server.ctx;
    let spawn = || {
        ok(ctx, &["spawn", "--project", "app", "--main"])
            .trim_end()
            .to_owned()
    };
    let (a, b) = (spawn(), spawn());
    let st = &server.st;
    let project = st.board.projects()[0].project.id.clone();
    // 셸은 hook을 보내지 않는다: 첫 hook이 온 것처럼 묶어야 넣는다(4.9).
    server.hook(HookKind::SessionStart, "sa", Some(&a));
    server.hook(HookKind::SessionStart, "sb", Some(&b));
    let _rt = server._rt.enter();
    server._rt.spawn(st.teams.clone().follow());
    let team = st.teams.create(&project, "리뷰").unwrap().id;
    for tag in [&a, &b] {
        st.teams
            .join_spawned(
                &team,
                tag.parse().unwrap(),
                false,
                &Default::default(),
                &[],
                None,
            )
            .unwrap();
    }

    let first = "t1 한글 메시지 $HOME 끝";
    let last = "t3 마지막 줄";
    let fill = 4096 - first.len() - last.len() - 2 - 3;
    let middle = format!(
        "t2 {}",
        "0123456789".repeat(fill / 10 + 1)[..fill].to_owned()
    );
    let body = format!("{first}\n{middle}\n{last}");
    assert_eq!(body.len(), 4096);

    // 긴 줄을 접지 않을 만큼 넓힌다. 접으면 화면 다시 그리기가 접힌 자리 글자를 한 번 더 찍는다(입력과 무관).
    st.launcher.resize(&b, 4500, 50).unwrap();
    // unix의 sh는 붙여넣은 첫 줄을 바로 실행해 그 출력이 되비친 글 사이에 낀다. 받은 바이트를 그대로 내보내는 cat으로 바꾼다.
    if cfg!(unix) {
        st.launcher
            .input(&b, b"stty raw -echo; echo READY; cat\r")
            .unwrap();
        eventually("cat in the terminal", || {
            // 친 명령이 되비친 것 말고 출력까지 두 번 보일 때.
            (ok(ctx, &["tail", &b]).matches("READY").count() >= 2).then_some(())
        });
    }
    std::thread::scope(|scope| {
        let follower = scope.spawn(|| ok(ctx, &["tail", &b, "--follow"]));
        std::thread::sleep(Duration::from_millis(500));
        let conn = super::http::Conn::load(&ctx.runtime_path).unwrap();
        let agent: ureq::Agent = crate::runtime::loopback_config().build().into();
        let resp = agent
            .post(format!("http://127.0.0.1:{}/api/team/send", st.port))
            .header("Authorization", conn.bearer())
            .header(crate::server::TAG_HEADER, &a)
            .content_type("application/json")
            .send(
                serde_json::json!({"to": "all", "text": body})
                    .to_string()
                    .as_bytes(),
            )
            .unwrap();
        assert_eq!(resp.status().as_u16(), 201);
        eventually("last line in the terminal", || {
            plain_text(&ok(ctx, &["tail", &b]))
                .contains(last)
                .then_some(())
        });
        // Enter까지 들어갈 시간
        std::thread::sleep(Duration::from_millis(500));
        ok(ctx, &["stop", &b]);
        let seen = plain_text(&follower.join().unwrap());
        // 팀원 글은 둘째 줄부터 `│ `가 붙는다(DESIGN.md 4.9).
        assert_eq!(
            seen.matches(&body.replace('\n', "│ ")).count(),
            1,
            "{seen:?}"
        );
        for line in [first, middle.as_str(), last] {
            assert_eq!(
                seen.matches(line).count(),
                1,
                "{:?} in {seen:?}",
                &line[..line.len().min(40)]
            );
        }
    });
}

/// 팀 하나에 owned 세션 `n`개를 띄워 넣는다. (팀 id, [(tag, 서킷 이름)]).
fn team_with(server: &Server, n: usize) -> (String, Vec<(String, String)>) {
    let ctx = &server.ctx;
    let tags: Vec<String> = (0..n)
        .map(|_| {
            ok(ctx, &["spawn", "--project", "app", "--main"])
                .trim_end()
                .to_owned()
        })
        .collect();
    let list = sessions_json(ctx);
    let project = list[0]["project_id"].as_str().unwrap().to_owned();
    let _guard = server._rt.enter(); // 팀 허브가 tokio 작업을 띄운다
    let team = server.st.teams.create(&project, "리뷰").unwrap().id;
    let members = tags
        .iter()
        .map(|tag| {
            server.st.teams.add_member(&team, tag).unwrap();
            let s = list
                .iter()
                .find(|s| s["origin"]["tag"] == tag.as_str())
                .unwrap();
            (tag.clone(), s["name"].as_str().unwrap().to_owned())
        })
        .collect();
    (team, members)
}

fn as_member(server: &Server, tag: &str) -> Ctx {
    Ctx {
        runtime_path: server.ctx.runtime_path.clone(),
        cwd: server.ctx.cwd.clone(),
        session_tag: Some(tag.to_owned()),
        leader_key: None,
    }
}

#[test]
fn team_send_without_tag_exits_4_without_calling_the_server() {
    // 서버가 없어도(3이 아니라) 4다: 서버를 부르지 않는다.
    let dir = tempfile::tempdir().unwrap();
    let ctx = Ctx {
        runtime_path: dir.path().join("runtime.json"),
        cwd: dir.path().to_owned(),
        session_tag: None,
        leader_key: None,
    };
    for args in [&["team", "send", "all", "hi"][..], &["team", "members"][..]] {
        let (result, out) = run(&ctx, args);
        let e = result.unwrap_err();
        assert_eq!(e.exit, Exit::Auth, "{args:?}");
        assert_eq!(e.message, "not a pitwall team session", "{args:?}");
        assert!(out.is_empty());
    }
}

#[test]
fn team_members_finds_the_team_by_tag_for_a_session_dragged_in() {
    // 끌어다 넣은 세션에는 PITWALL_TEAM이 없다.
    let server = Server::start();
    let (team, m) = team_with(&server, 2);
    let ctx = as_member(&server, &m[0].0);
    let out = ok(&ctx, &["team", "members"]);
    assert_eq!(out.lines().count(), 2, "{out}");
    // 팀을 옮기면 새 팀을 보인다.
    let _guard = server._rt.enter();
    let tag: uuid::Uuid = m[0].0.parse().unwrap();
    let project = server.st.teams.team_of(tag).unwrap().project_id;
    let other = server.st.teams.create(&project, "둘").unwrap().id;
    server.st.teams.remove_member(&team, &m[0].0).unwrap();
    server.st.teams.add_member(&other, &m[0].0).unwrap();
    let out = ok(&ctx, &["team", "members"]);
    assert_eq!(out.lines().count(), 1, "{out}");
    assert!(out.starts_with('*'), "{out}");
    // 팀에서 빠지면 4.
    server.st.teams.remove_member(&other, &m[0].0).unwrap();
    let (result, _) = run(&ctx, &["team", "members"]);
    let e = result.unwrap_err();
    assert_eq!(e.exit, Exit::Auth);
    assert_eq!(e.message, "this session is not in a team");
}

#[test]
fn team_send_comma_targets_and_all() {
    let server = Server::start();
    let (team, m) = team_with(&server, 3);
    let ctx = as_member(&server, &m[0].0);
    let to = format!("{},{}", m[1].1, m[2].1);
    ok(&ctx, &["team", "send", &to, "둘에게"]);
    ok(&ctx, &["team", "send", "all", "- 첫째\n- 둘째"]);
    let log = server.st.teams.messages(&team).unwrap();
    let sent: Vec<_> = log
        .iter()
        .filter(|x| x.from.is_some() && x.kind == pitwall_core::team::MessageKind::Message)
        .collect();
    assert_eq!(sent.len(), 2);
    assert_eq!(sent[0].text, "둘에게");
    assert_eq!(sent[0].to.len(), 2);
    assert_eq!(sent[1].to.len(), 2, "all = 보낸 세션 뺀 팀원");
}

#[test]
fn team_send_to_unknown_member_is_refused() {
    let server = Server::start();
    let (_, m) = team_with(&server, 2);
    let ctx = as_member(&server, &m[0].0);
    assert_eq!(
        exit_of(&ctx, &["team", "send", "nobody", "x"]),
        Exit::Refused
    );
}

#[test]
fn team_send_from_a_non_member_exits_4_with_a_clear_message() {
    let server = Server::start();
    team_with(&server, 2);
    let outsider = uuid::Uuid::new_v4().to_string();
    let ctx = as_member(&server, &outsider);
    let (result, _) = run(&ctx, &["team", "send", "all", "x"]);
    let e = result.unwrap_err();
    assert_eq!(e.exit, Exit::Auth);
    assert!(!e.message.contains("token"), "{}", e.message);
}

#[test]
fn team_send_paused_exits_6_with_message() {
    let server = Server::start();
    let (_, m) = team_with(&server, 2);
    let ctx = as_member(&server, &m[0].0);
    for _ in 0..21 {
        ok(&ctx, &["team", "send", "all", "m"]);
    }
    let (result, out) = run(&ctx, &["team", "send", "all", "m"]);
    let e = result.unwrap_err();
    assert_eq!(e.exit, Exit::Refused);
    assert_eq!(e.message, "team is paused; the user must resume it");
    assert_eq!(out, "");
}

#[test]
fn team_members_marks_self() {
    let server = Server::start();
    let (_, m) = team_with(&server, 2);
    let ctx = as_member(&server, &m[0].0);
    let out = ok(&ctx, &["team", "members"]);
    let lines: Vec<&str> = out.lines().collect();
    assert_eq!(lines.len(), 2, "{out}");
    let me = lines.iter().find(|l| l.starts_with('*')).expect(&out);
    assert!(me.starts_with(&format!("*{}\t", m[0].1)), "{me}");
    let other = lines.iter().find(|l| !l.starts_with('*')).unwrap();
    assert!(other.starts_with(&format!("{}\t", m[1].1)), "{other}");
    assert_eq!(other.split('\t').count(), 5, "{other}");
    for secret in [server.st.token.as_str(), m[0].0.as_str(), m[1].0.as_str()] {
        assert!(!out.contains(secret));
    }
}

#[test]
fn team_text_reads_stdin_for_dash_and_limits_it() {
    use super::commands::team_text;
    assert_eq!(team_text("hi", &mut std::io::empty()).unwrap(), "hi");
    assert_eq!(
        team_text(
            "-",
            &mut "a
b
"
            .as_bytes()
        )
        .unwrap(),
        "a
b
"
    );
    let big = vec![b'x'; 8193];
    let e = team_text("-", &mut big.as_slice()).unwrap_err();
    assert_eq!(e.exit, Exit::Usage);
    let edge = vec![b'x'; 8192];
    assert!(team_text("-", &mut edge.as_slice()).is_ok());
    let e = team_text("-", &mut [0xffu8, 0xfe].as_slice()).unwrap_err();
    assert_eq!(e.exit, Exit::Usage);
}

const LEADER_KEY: &str = "ab12cd34ef56ab12cd34ef56ab12cd34ef56ab12cd34ef56ab12cd34ef56ab12";

/// 팀에 리더(비밀값 `LEADER_KEY`)와 팀원 `n`명을 넣는다. (팀 id, 리더 ctx, [(팀원 ctx, 이름)]).
fn leader_team(server: &Server, n: usize) -> (String, Ctx, Vec<(Ctx, String)>) {
    let ctx = &server.ctx;
    let spawn = || {
        ok(ctx, &["spawn", "--project", "app", "--main"])
            .trim_end()
            .to_owned()
    };
    let tags: Vec<String> = (0..=n).map(|_| spawn()).collect();
    let list = sessions_json(ctx);
    let project = list[0]["project_id"].as_str().unwrap().to_owned();
    let _guard = server._rt.enter();
    let team = server.st.teams.create(&project, "리뷰").unwrap().id;
    let name_of = |tag: &str| {
        list.iter().find(|s| s["origin"]["tag"] == tag).unwrap()["name"]
            .as_str()
            .unwrap()
            .to_owned()
    };
    for (i, tag) in tags.iter().enumerate() {
        let key = (i == 0).then(|| LEADER_KEY.to_owned());
        server
            .st
            .teams
            .join_spawned(
                &team,
                tag.parse().unwrap(),
                false,
                &Default::default(),
                &[],
                key,
            )
            .unwrap();
    }
    let mut leader = as_member(server, &tags[0]);
    leader.leader_key = Some(LEADER_KEY.to_owned());
    let members = tags[1..]
        .iter()
        .map(|t| (as_member(server, t), name_of(t)))
        .collect();
    (team, leader, members)
}

fn plan_json(assignee: &str) -> String {
    serde_json::json!({"tasks": [
        {"title": "서버", "spec": "api를 만든다", "assignee": assignee},
        {"title": "화면", "spec": "화면을 만든다", "assignee": assignee, "deps": [1]},
    ]})
    .to_string()
}

#[test]
fn leader_commands_send_key_header() {
    use super::commands::team_plan;
    let server = Server::start();
    let (team, leader, members) = leader_team(&server, 1);
    let name = &members[0].1;
    // 키가 서버에 닿았으면 계획이 들어간다(없으면 403 not_leader).
    team_plan(&leader, "-", &mut plan_json(name).as_bytes()).unwrap();
    let plan = server.st.teams.snapshot();
    let tasks = &plan.iter().find(|t| t.id == team).unwrap().plan;
    assert_eq!(tasks.as_ref().unwrap().tasks.len(), 2);
    ok(
        &leader,
        &[
            "team",
            "ask",
            "계속할까?",
            "--option",
            "예",
            "--option",
            "아니오",
        ],
    );
    let log = server.st.teams.messages(&team).unwrap();
    assert!(
        log.iter()
            .any(|m| m.kind == pitwall_core::team::MessageKind::Ask),
        "{log:?}"
    );
    // 승인은 키가 맞아야 요청 조회까지 간다: 없는 요청은 404(exit 5), 키가 틀리면 4.
    let (r, _) = run(
        &leader,
        &["team", "approve", "deadbeef", "k7pq", "안전하다"],
    );
    assert_eq!(r.unwrap_err().exit, Exit::NotFound);
    let mut wrong = as_member(&server, leader.session_tag.as_deref().unwrap());
    wrong.leader_key = Some("cd".repeat(32));
    let (r, _) = run(&wrong, &["team", "deny", "deadbeef", "k7pq", "안 된다"]);
    let e = r.unwrap_err();
    assert_eq!(
        (e.exit, e.message.as_str()),
        (Exit::Auth, "not the team leader")
    );
}

#[test]
fn leader_commands_without_key_exit_4_without_calling_the_server() {
    let dir = tempfile::tempdir().unwrap();
    let ctx = Ctx {
        runtime_path: dir.path().join("runtime.json"),
        cwd: dir.path().to_owned(),
        session_tag: Some("t".into()),
        leader_key: None,
    };
    for args in [
        &["team", "plan", "-"][..],
        &["team", "ask", "q"][..],
        &["team", "approve", "deadbeef", "k7pq", "ok"][..],
        &["team", "deny", "deadbeef", "k7pq", "no"][..],
    ] {
        let (result, out) = run(&ctx, args);
        let e = result.unwrap_err();
        assert_eq!(
            (e.exit, e.message.as_str()),
            (Exit::Auth, "not the team leader"),
            "{args:?}"
        );
        assert!(out.is_empty());
    }
    // 코드·이유는 필수: 요청 전에 사용법 오류.
    assert!(parse(&["team", "approve", "deadbeef"]).is_err());
    assert!(parse(&["team", "deny", "deadbeef"]).is_err());
    assert!(parse(&["team", "approve", "deadbeef", "k7pq"]).is_err());
    assert!(parse(&["team", "deny", "deadbeef", "k7pq"]).is_err());
}

#[test]
fn member_commands_do_not_need_key() {
    let server = Server::start();
    let (team, leader, members) = leader_team(&server, 2);
    let (ctx, name) = &members[0];
    let (other, _) = &members[1];
    super::commands::team_plan(&leader, "-", &mut plan_json(name).as_bytes()).unwrap();
    // 시작 전에도 목록은 보인다: `번호<TAB>상태<TAB>담당<TAB>제목`.
    let out = ok(ctx, &["team", "tasks"]);
    let lines: Vec<&str> = out.lines().collect();
    assert_eq!(lines.len(), 2, "{out}");
    assert!(
        lines[0].starts_with("1\t") && lines[0].ends_with(&format!("\t{name}\t서버")),
        "{out}"
    );
    assert_eq!(lines[1].split('\t').count(), 4, "{out}");
    let _guard = server._rt.enter();
    server.st.teams.start_plan(&team).unwrap();
    let out = ok(ctx, &["team", "tasks"]);
    assert!(
        out.contains("\trunning\t") || out.contains("\tready\t"),
        "{out}"
    );
    // 남의 작업을 키 없이 닫으면 4.
    let (r, _) = run(other, &["team", "done", "1", "내", "것", "아님"]);
    assert_eq!(r.unwrap_err().exit, Exit::Auth);
    // 내 작업: 키 없이 서버까지 간다. 쉘 세션은 작업을 못 받아(ready) 서버가 거절한다(409 → 6).
    let (r, _) = run(ctx, &["team", "done", "1", "끝", "냈다"]);
    let e = r.unwrap_err();
    assert_eq!(
        (e.exit, e.message.as_str()),
        (Exit::Refused, "the task is not running")
    );
    // 리더는 키로 남의 작업까지 닿는다(403이 아니라 같은 409).
    let (r, _) = run(&leader, &["team", "failed", "2", "취소"]);
    let e = r.unwrap_err();
    assert_eq!(
        (e.exit, e.message.as_str()),
        (Exit::Refused, "the task is not running")
    );
}

#[test]
fn plan_reads_json_from_stdin() {
    use super::commands::team_plan_input;
    assert_eq!(
        team_plan_input("-", &mut "{\"a\":1}".as_bytes())
            .unwrap()
            .to_string(),
        "{\"a\":1}"
    );
    // 64 KiB 경계
    let pad = |n: usize| format!("{{\"a\":\"{}\"}}", "x".repeat(n - 8));
    assert!(team_plan_input("-", &mut pad(65536).as_bytes()).is_ok());
    let e = team_plan_input("-", &mut pad(65537).as_bytes()).unwrap_err();
    assert_eq!(
        (e.exit, e.message.as_str()),
        (Exit::Usage, "plan is too large")
    );
    // UTF-8 BOM은 벗고 읽는다.
    assert_eq!(
        team_plan_input("-", &mut b"\xEF\xBB\xBF{\"a\":1}".as_slice())
            .unwrap()
            .to_string(),
        "{\"a\":1}"
    );
    let e = team_plan_input("-", &mut "not json".as_bytes()).unwrap_err();
    assert_eq!(e.exit, Exit::Usage);
    let e = team_plan_input("plan.json", &mut std::io::empty()).unwrap_err();
    assert_eq!(e.exit, Exit::Usage);
}

#[test]
fn plan_error_is_one_line() {
    use super::commands::team_plan;
    let server = Server::start();
    let (_, leader, members) = leader_team(&server, 1);
    let name = &members[0].1;
    let bad_dep = serde_json::json!({"tasks": [
        {"title": "a", "spec": "s", "assignee": name, "deps": [1]}]})
    .to_string();
    let e = team_plan(&leader, "-", &mut bad_dep.as_bytes()).unwrap_err();
    assert_eq!(e.exit, Exit::Refused);
    assert_eq!(e.message, "a task can only depend on earlier tasks");
    let nobody = serde_json::json!({"tasks": [
        {"title": "a", "spec": "s", "assignee": "nobody"}]})
    .to_string();
    let e = team_plan(&leader, "-", &mut nobody.as_bytes()).unwrap_err();
    assert!(
        !e.message.contains('\n') && !e.message.contains('{'),
        "{e:?}"
    );
    assert_eq!(
        e.message,
        "a task is assigned to someone who is not on the team"
    );
}

#[test]
fn error_codes_map_to_short_lines() {
    use super::commands::team_error_line;
    for code in [
        "not_in_team",
        "not_leader",
        "no_plan",
        "unknown_task",
        "task_not_running",
        "task_not_ready",
        "too_many_tasks",
        "too_many_members",
        "invalid_task",
        "bad_dep",
        "unknown_assignee",
        "duplicate_name",
        "running_task_changed",
        "invalid_text",
        "too_large",
        "team_paused",
        "already_answered",
        "leader_taken",
        "invalid_body",
        "not_found",
        "bad_code",
    ] {
        let line = team_error_line(code);
        assert!(
            !line.contains('_') && !line.is_empty() && !line.contains('\n'),
            "{code}: {line}"
        );
    }
    // 틀린 확인 코드는 409(exit 6)이고 어디서 코드를 찾는지 알려 준다.
    assert!(team_error_line("bad_code").starts_with("wrong approval code"));
    assert_eq!(
        team_error_line("weird_new_code"),
        "request failed: weird_new_code"
    );
}

#[test]
fn key_is_never_printed() {
    use super::commands::team_plan;
    let server = Server::start();
    let (_, leader, members) = leader_team(&server, 1);
    let mut seen = String::new();
    let bad =
        serde_json::json!({"tasks": [{"title": "a", "spec": "s", "assignee": "x"}]}).to_string();
    let e = team_plan(&leader, "-", &mut bad.as_bytes()).unwrap_err();
    seen += &format!("{e:?} {}", e.message);
    let mut wrong = as_member(&server, leader.session_tag.as_deref().unwrap());
    wrong.leader_key = Some("cd".repeat(32));
    for (ctx, args) in [
        (&wrong, &["team", "ask", "q"][..]),
        (&leader, &["team", "approve", "deadbeef", "k7pq", "r"][..]),
        (&members[0].0, &["team", "tasks"][..]),
    ] {
        let (r, out) = run(ctx, args);
        seen += &out;
        if let Err(e) = r {
            seen += &format!("{e:?} {}", e.message);
        }
    }
    assert!(!seen.is_empty());
    assert!(
        !seen.contains(LEADER_KEY) && !seen.contains(&"cd".repeat(32)),
        "{seen}"
    );
}

/// MCP 도구 하나를 부르고 (isError, 글).
fn mcp_call(ctx: &Ctx, name: &str, args: Value) -> (bool, String) {
    let msg = serde_json::json!({
        "jsonrpc": "2.0", "id": 1, "method": "tools/call",
        "params": { "name": name, "arguments": args },
    });
    let mut out = Vec::new();
    super::mcp::serve(ctx, format!("{msg}\n").as_bytes(), &mut out).unwrap();
    let reply: Value = serde_json::from_slice(&out).unwrap();
    let result = &reply["result"];
    (
        result["isError"].as_bool().unwrap(),
        result["content"][0]["text"].as_str().unwrap().to_owned(),
    )
}

#[test]
fn mcp_team_tools_use_the_same_api_as_the_cli() {
    let server = Server::start();
    let (team, m) = team_with(&server, 3);
    let ctx = as_member(&server, &m[0].0);
    // 셸을 거치지 않으니 따옴표·줄바꿈·`-`·`;`도 글자 그대로 간다.
    let text = "\"따옴표\"; rm -rf x\n- 둘째 줄";
    let to = format!("{}, {}", m[1].1, m[2].1);
    assert_eq!(
        mcp_call(
            &ctx,
            "team_send",
            serde_json::json!({"to": to, "text": text})
        ),
        (false, "ok".to_owned())
    );
    assert_eq!(
        mcp_call(
            &ctx,
            "team_send",
            serde_json::json!({"to": "all", "text": "-"})
        ),
        (false, "ok".to_owned()),
        "`-`는 stdin이 아니라 글이다"
    );
    let log = server.st.teams.messages(&team).unwrap();
    let sent: Vec<_> = log
        .iter()
        .filter(|x| x.from.is_some() && x.kind == pitwall_core::team::MessageKind::Message)
        .collect();
    assert_eq!(sent.len(), 2);
    assert_eq!(sent[0].text, text);
    assert_eq!(sent[0].to.len(), 2);
    assert_eq!(sent[1].text, "-");

    let (err, members) = mcp_call(&ctx, "team_members", serde_json::json!({}));
    assert!(!err);
    assert_eq!(members, ok(&ctx, &["team", "members"]));

    // 실패는 CLI와 같은 한 줄로.
    let (err, line) = mcp_call(
        &ctx,
        "team_send",
        serde_json::json!({"to": "nobody", "text": "x"}),
    );
    assert!(err);
    let (cli, _) = run(&ctx, &["team", "send", "nobody", "x"]);
    assert_eq!(line, cli.unwrap_err().message);
}

#[test]
fn mcp_leader_plan_and_member_done() {
    let server = Server::start();
    let (_team, leader, members) = leader_team(&server, 1);
    let (ctx, name) = &members[0];
    let plan: Value = serde_json::from_str(&plan_json(name)).unwrap();
    assert_eq!(
        mcp_call(&leader, "team_plan", plan),
        (false, "ok".to_owned())
    );
    let (err, tasks) = mcp_call(ctx, "team_tasks", serde_json::json!({}));
    assert!(!err);
    assert_eq!(tasks, ok(ctx, &["team", "tasks"]));
    assert_eq!(tasks.lines().count(), 2, "{tasks}");
    // 팀원은 리더 도구를 못 부른다.
    assert_eq!(
        mcp_call(ctx, "team_plan", serde_json::json!({"tasks": []})),
        (true, "unknown tool".to_owned())
    );
}
