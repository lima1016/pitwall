//! `pitwall hook <event>`: Claude Code가 실행하는 명령.
//! stdin의 hook JSON을 서버로 보낸다. 어떤 경우에도 Claude Code를 막지 않는다:
//! 서버가 꺼져 있거나, 응답이 없거나, 오류가 나도 아무것도 출력하지 않고 exit 0.
//!
//! `PermissionRequest`만 서버의 응답을 기다린다 (DESIGN.md 4.4). 사용자가 보드에서 답했으면
//! 서버가 돌려준 결정을 서버가 만드는 필드만으로 다시 만들어 stdout에 쓴다. 그 밖의 모든 경우(타임아웃, 204, 오류,
//! 이상한 본문)에는 아무것도 쓰지 않는다. 결정 없음 = Claude Code가 터미널에서 묻는다.

use std::io::{Read, Write};
use std::time::Duration;

use pitwall_core::permission::LEADER_WAIT_TIMEOUT;

use crate::runtime::{self, Runtime};
use crate::{AGENT_CODEX, AGENT_HEADER, PID_HEADER, SOURCE_HEADER, SOURCE_SESSION, TAG_HEADER};

/// 일반 이벤트 전송 타임아웃. 서버는 보통 10 ms 안에 답하고, 클라이언트가 먼저 끊어도 이벤트는
/// 끝까지 처리한다(`api::receive_hook`). 멈춘 서버(접속은 되고 답이 없음)에서 도구 호출마다
/// Pre/Post 두 번 기다리는 시간이 이것이다 (DESIGN.md 4.2).
const SEND_TIMEOUT: Duration = Duration::from_millis(300);
/// `SessionStart`는 새 세션이면 서버가 git 브랜치를 읽어 느릴 수 있어 조금 더 기다린다.
const SESSION_START_TIMEOUT: Duration = Duration::from_millis(500);
/// `PermissionRequest`를 오래 기다리기 전에 서버가 답하는지 보는 `GET /api/health` 타임아웃.
const PROBE_TIMEOUT: Duration = Duration::from_millis(300);
/// `PermissionRequest` 전송 타임아웃: 가장 긴 서버 대기(리더 팀 팀원) + 여유. 서버의 204나 마지막 순간의
/// 결정이 도착할 수 있게 한다. 리더 없는 세션은 서버가 50초에 끝낸다 (DESIGN.md 4.4).
const PERMISSION_SEND_TIMEOUT: Duration =
    LEADER_WAIT_TIMEOUT.saturating_add(Duration::from_secs(10));
const PERMISSION_EVENT: &str = "PermissionRequest";
const START_EVENT: &str = "SessionStart";
/// `SessionStart` 접속이 안 되면(바쁜 PC에서 250 ms를 넘김) 이만큼씩 쉬고 다시 붙는다. 이 이벤트를 놓치면
/// 첫 지시까지 탭이 대화에 묶이지 않는다. 접속한 뒤의 실패는 서버가 처리했을 수 있어 다시 보내지 않는다.
const START_RETRIES: [Duration; 2] = [Duration::from_millis(200), Duration::from_millis(500)];
/// stdin 최대 크기. 이보다 큰 입력은 잘라내지 않고 보내지 않는다.
/// 서버의 `/hooks/{event}` 본문 한도도 이 값을 쓴다 (둘이 어긋나면 큰 요청이 413으로 사라진다).
pub const MAX_HOOK_BODY: u64 = 4 * 1024 * 1024;
/// 서버 응답 본문 최대 크기. 결정 JSON은 작다.
const MAX_OUTPUT: u64 = 64 * 1024;

/// `session`: 세션 hook(`claude --settings`, `--session`)으로 실행됐다 (DESIGN.md 4.5 "세션 hook").
/// `codex`: Codex hook(`--agent codex`)으로 실행됐다 (DESIGN.md 4.8).
pub fn run(event: &str, session: bool, codex: bool) {
    let mut body = Vec::new();
    if std::io::stdin()
        .take(MAX_HOOK_BODY + 1)
        .read_to_end(&mut body)
        .is_err()
        || body.len() as u64 > MAX_HOOK_BODY
    {
        return;
    }
    // pitwall이 띄운 claude면 spawn 때 심은 tag를 물려받는다 (DESIGN.md 4.5).
    let tag = tag_from(std::env::var(pitwall_core::pty::SESSION_TAG_ENV).ok());
    // stdin은 위에서 다 읽었다: Claude Code가 쓰다가 끊긴 파이프를 만나지 않게.
    let hooks_env = std::env::var(pitwall_core::pty::SESSION_HOOKS_ENV).ok();
    if skip_global_hook(session, codex, tag.as_deref(), hooks_env.as_deref()) {
        return;
    }
    let Some(rt) = Runtime::read(&runtime::path()) else {
        return;
    };
    let mut stdout = std::io::stdout().lock();
    let _ = deliver_if_running(
        &rt,
        event,
        &body,
        tag.as_deref(),
        session,
        codex,
        &mut stdout,
    );
}

/// `runtime.json`의 서버가 아니면(강제 종료로 남은 파일, 다른 프로그램이 그 포트를 들음) 접속하지 않고
/// 끝낸다: 토큰을 보내지 않는다. `PermissionRequest`는 오래 기다리기 전에 서버가 답하는지 본다.
/// 멈춘 서버면 바로 결정 없이 끝나 Claude Code가 터미널에서 묻는다 (DESIGN.md 4.2).
fn deliver_if_running(
    rt: &Runtime,
    event: &str,
    body: &[u8],
    tag: Option<&str>,
    session: bool,
    codex: bool,
    out: &mut impl Write,
) -> Result<(), ureq::Error> {
    if !rt.server_trusted() {
        return Ok(());
    }
    if event == PERMISSION_EVENT && !responds(rt) {
        return Ok(());
    }
    deliver_with(
        rt,
        event,
        body,
        tag,
        session,
        codex,
        timeout_for(event),
        out,
    )
}

/// 서버가 [`PROBE_TIMEOUT`] 안에 `GET /api/health`에 200과 `runtime.json`의 pid로 답하는지.
fn responds(rt: &Runtime) -> bool {
    let Ok(mut resp) = agent(PROBE_TIMEOUT, 0)
        .get(format!("http://127.0.0.1:{}/api/health", rt.port))
        .header("Authorization", format!("Bearer {}", rt.token))
        .call()
    else {
        return false;
    };
    if resp.status() != 200 {
        return false;
    }
    let Ok(text) = resp
        .body_mut()
        .with_config()
        .limit(MAX_OUTPUT)
        .read_to_string()
    else {
        return false;
    };
    serde_json::from_str::<serde_json::Value>(&text)
        .ok()
        .and_then(|v| v.get("pid")?.as_u64())
        == Some(u64::from(rt.pid))
}

/// 세션 hook으로 띄운 owned 세션에서 전역 hook으로 실행됐는지. 그러면 서버가 이 이벤트를
/// 버리므로(세션 hook 쪽이 같은 이벤트를 보낸다) 아무것도 보내지 않는다 (DESIGN.md 4.5 "세션 hook").
/// Codex hook은 늘 보낸다: Codex owned 세션에는 세션 hook이 없다 (4.8).
fn skip_global_hook(
    session: bool,
    codex: bool,
    tag: Option<&str>,
    session_hooks_env: Option<&str>,
) -> bool {
    !session && !codex && tag.is_some() && session_hooks_env.map(str::trim) == Some("1")
}

fn timeout_for(event: &str) -> Duration {
    match event {
        PERMISSION_EVENT => PERMISSION_SEND_TIMEOUT,
        START_EVENT => SESSION_START_TIMEOUT,
        _ => SEND_TIMEOUT,
    }
}

/// 환경 변수 값을 헤더로 보낼 수 있는 tag로. 검증(uuid)은 서버가 한다.
fn tag_from(value: Option<String>) -> Option<String> {
    let v = value?.trim().to_owned();
    let ok = !v.is_empty() && v.len() <= 64 && v.bytes().all(|b| b.is_ascii_graphic());
    ok.then_some(v)
}

/// 이벤트를 보내고, `PermissionRequest`면 서버가 돌려준 결정을 `out`에 쓴다.
/// 서버 끝-끝 테스트(`pitwall-cli`)도 쓴다.
pub fn deliver(
    rt: &Runtime,
    event: &str,
    body: &[u8],
    tag: Option<&str>,
    timeout: Duration,
    out: &mut impl Write,
) -> Result<(), ureq::Error> {
    deliver_with(rt, event, body, tag, false, false, timeout, out)
}

/// [`deliver`]와 같다. `session`이면 세션 hook에서, `codex`면 Codex hook에서 왔다는 헤더를 붙인다.
#[allow(clippy::too_many_arguments)]
pub fn deliver_with(
    rt: &Runtime,
    event: &str,
    body: &[u8],
    tag: Option<&str>,
    session: bool,
    codex: bool,
    timeout: Duration,
    out: &mut impl Write,
) -> Result<(), ureq::Error> {
    let mut sent = send_with(rt, event, body, tag, session, codex, timeout);
    if event == START_EVENT {
        for wait in START_RETRIES {
            if !sent.as_ref().is_err_and(not_connected) {
                break;
            }
            std::thread::sleep(wait);
            sent = send_with(rt, event, body, tag, session, codex, timeout);
        }
    }
    let mut resp = sent?;
    if event != PERMISSION_EVENT {
        return Ok(());
    }
    let status = resp.status().as_u16();
    let text = resp
        .body_mut()
        .with_config()
        .limit(MAX_OUTPUT)
        .read_to_string()?;
    if let Some(decision) = decision_output(status, &text) {
        out.write_all(decision.as_bytes())?;
        out.flush()?;
    }
    Ok(())
}

/// 접속도 못 했는지: 서버가 이벤트를 받지 않은 것이 확실하다.
fn not_connected(e: &ureq::Error) -> bool {
    match e {
        ureq::Error::Timeout(t) => matches!(t, ureq::Timeout::Connect),
        ureq::Error::ConnectionFailed => true,
        ureq::Error::Io(e) => e.kind() == std::io::ErrorKind::ConnectionRefused,
        _ => false,
    }
}

/// 서버 응답에서 Claude Code에 넘길 결정. 200이고 올바른 PermissionRequest 결정일 때만.
/// 본문을 그대로 넘기지 않고 서버가 만드는 필드(`Decision::hook_output`: `hookEventName`,
/// `decision.behavior`, 거부의 `decision.message`)만 다시 만든다. 서버를 흉내 낸 응답이
/// `updatedPermissions` 같은 필드를 더해도 Claude Code에 닿지 않는다.
fn decision_output(status: u16, body: &str) -> Option<String> {
    if status != 200 {
        return None;
    }
    let v: serde_json::Value = serde_json::from_str(body).ok()?;
    let out = v.get("hookSpecificOutput")?;
    if out.get("hookEventName")?.as_str()? != PERMISSION_EVENT {
        return None;
    }
    let decision = out.get("decision")?;
    let decision = match decision.get("behavior")?.as_str()? {
        "allow" => serde_json::json!({ "behavior": "allow" }),
        "deny" => match decision.get("message").and_then(serde_json::Value::as_str) {
            Some(message) => serde_json::json!({ "behavior": "deny", "message": message }),
            None => serde_json::json!({ "behavior": "deny" }),
        },
        _ => return None,
    };
    let rebuilt = serde_json::json!({
        "hookSpecificOutput": {
            "hookEventName": PERMISSION_EVENT,
            "decision": decision,
        }
    });
    Some(rebuilt.to_string())
}

/// 서버로 보내는 클라이언트. 프록시를 쓰지 않는다 ([`runtime::loopback_config`]).
/// `wait`는 단계마다의 한도다(접속은 [`runtime::EVENT_CONNECT_TIMEOUT`]). 본문 올리기에는
/// 크기만큼(4 MiB에 1초) 더 준다: 큰 `Write` 본문이 잘려 이벤트가 사라지지 않게.
fn agent(wait: Duration, body_len: usize) -> ureq::Agent {
    let upload = Duration::from_micros(body_len as u64 * 1_000_000 / MAX_HOOK_BODY);
    runtime::loopback_config()
        .timeout_connect(Some(runtime::EVENT_CONNECT_TIMEOUT))
        .timeout_send_request(Some(wait))
        .timeout_send_body(Some(wait + upload))
        .timeout_recv_response(Some(wait))
        .timeout_recv_body(Some(wait))
        .build()
        .into()
}

#[cfg(test)]
fn send(
    rt: &Runtime,
    event: &str,
    body: &[u8],
    tag: Option<&str>,
    timeout: Duration,
) -> Result<ureq::http::Response<ureq::Body>, ureq::Error> {
    send_with(rt, event, body, tag, false, false, timeout)
}

fn send_with(
    rt: &Runtime,
    event: &str,
    body: &[u8],
    tag: Option<&str>,
    session: bool,
    codex: bool,
    timeout: Duration,
) -> Result<ureq::http::Response<ureq::Body>, ureq::Error> {
    let mut req = agent(timeout, body.len())
        .post(format!("http://127.0.0.1:{}/hooks/{event}", rt.port))
        .header("Authorization", format!("Bearer {}", rt.token))
        .content_type("application/json");
    if let Some(tag) = tag {
        req = req.header(TAG_HEADER, tag);
    }
    if session {
        req = req.header(SOURCE_HEADER, SOURCE_SESSION);
    }
    if codex {
        req = req
            .header(AGENT_HEADER, AGENT_CODEX)
            .header(PID_HEADER, std::process::id().to_string());
    }
    req.send(body)
}

#[cfg(test)]
mod tests {
    use super::*;

    const ALLOW: &str = r#"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"#;
    const DENY: &str = r#"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"no"}}}"#;

    /// 요청 하나를 받아 `response`로 답하고 요청 원문을 돌려주는 가짜 서버.
    fn serve_one(response: String) -> (u16, std::thread::JoinHandle<String>) {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let handle = std::thread::spawn(move || {
            let (mut sock, _) = listener.accept().unwrap();
            sock.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
            let mut buf = Vec::new();
            let mut chunk = [0u8; 4096];
            // 헤더 끝까지 읽고 본문(작음)까지 기다린다.
            while !String::from_utf8_lossy(&buf).contains("{}") {
                let n = sock.read(&mut chunk).unwrap();
                if n == 0 {
                    break;
                }
                buf.extend_from_slice(&chunk[..n]);
            }
            let _ = sock.write_all(response.as_bytes());
            String::from_utf8_lossy(&buf).into_owned()
        });
        (port, handle)
    }

    fn no_content() -> String {
        "HTTP/1.1 204 No Content\r\nContent-Length: 0\r\n\r\n".into()
    }

    fn ok_json(body: &str) -> String {
        format!(
            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{body}",
            body.len()
        )
    }

    fn rt(port: u16) -> Runtime {
        Runtime {
            port,
            token: "t".into(),
            pid: 0,
        }
    }

    /// 가짜 서버에 `event`를 보내고 stdout에 쓴 내용을 돌려준다.
    fn deliver_to(response: String, event: &str) -> String {
        let (port, server) = serve_one(response);
        let mut out = Vec::new();
        deliver(&rt(port), event, b"{}", None, timeout_for(event), &mut out).unwrap();
        server.join().unwrap();
        String::from_utf8(out).unwrap()
    }

    #[test]
    fn session_tag_is_sent_as_header() {
        let (port, server) = serve_one(no_content());
        send(
            &rt(port),
            "SessionStart",
            b"{}",
            Some("abc-123"),
            SEND_TIMEOUT,
        )
        .unwrap();
        let req = server.join().unwrap().to_ascii_lowercase();
        assert!(req.starts_with("post /hooks/sessionstart "), "{req}");
        assert!(req.contains("x-pitwall-session-tag: abc-123\r\n"), "{req}");
        assert!(req.contains("authorization: bearer t\r\n"), "{req}");
    }

    /// 접속이 안 된 `SessionStart`만 다시 보낸다. 다른 이벤트는 한 번에 끝낸다(도구 호출을 늦추지 않게).
    #[test]
    fn session_start_retries_until_the_server_accepts() {
        let probe = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let port = probe.local_addr().unwrap().port();
        drop(probe);
        let late = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(350));
            let l = std::net::TcpListener::bind(("127.0.0.1", port)).unwrap();
            let (mut sock, _) = l.accept().unwrap();
            sock.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
            // 본문은 헤더와 따로 올 수 있다. 덜 읽고 닫으면 연결이 끊겨 클라이언트가 답을 못 받는다.
            let mut got = Vec::new();
            let mut buf = [0u8; 4096];
            while !got.ends_with(b"{}") {
                let n = sock.read(&mut buf).unwrap();
                assert!(n > 0, "본문이 오기 전에 끊겼다");
                got.extend_from_slice(&buf[..n]);
            }
            let _ = sock.write_all(no_content().as_bytes());
            String::from_utf8_lossy(&got).into_owned()
        });
        let mut out = Vec::new();
        let wait = timeout_for(START_EVENT);
        deliver(&rt(port), START_EVENT, b"{}", None, wait, &mut out).unwrap();
        assert!(late.join().unwrap().starts_with("POST /hooks/SessionStart"));

        let started = std::time::Instant::now();
        assert!(deliver(&rt(port), "Stop", b"{}", None, SEND_TIMEOUT, &mut out).is_err());
        assert!(started.elapsed() < Duration::from_millis(600));
    }

    #[test]
    fn session_hooks_send_the_source_header() {
        let (port, server) = serve_one(no_content());
        send_with(
            &rt(port),
            "Stop",
            b"{}",
            Some("abc"),
            true,
            false,
            SEND_TIMEOUT,
        )
        .unwrap();
        let req = server.join().unwrap().to_ascii_lowercase();
        assert!(req.contains("x-pitwall-hook-source: session\r\n"), "{req}");

        let (port, server) = serve_one(no_content());
        send(&rt(port), "Stop", b"{}", Some("abc"), SEND_TIMEOUT).unwrap();
        let req = server.join().unwrap().to_ascii_lowercase();
        assert!(!req.contains("x-pitwall-hook-source"), "{req}");
    }

    #[test]
    fn codex_hook_sends_agent_header() {
        let mut out = Vec::new();
        let (port, server) = serve_one(no_content());
        deliver_with(
            &rt(port),
            "Stop",
            b"{}",
            None,
            false,
            true,
            SEND_TIMEOUT,
            &mut out,
        )
        .unwrap();
        let req = server.join().unwrap().to_ascii_lowercase();
        assert!(req.contains("x-pitwall-agent: codex\r\n"), "{req}");
        // 서버가 이 pid의 조상에서 pitwall이 띄운 Codex를 찾는다 (DESIGN.md 4.8).
        let pid = format!("x-pitwall-pid: {}\r\n", std::process::id());
        assert!(req.contains(&pid), "{req}");

        let (port, server) = serve_one(no_content());
        deliver_with(
            &rt(port),
            "Stop",
            b"{}",
            None,
            false,
            false,
            SEND_TIMEOUT,
            &mut out,
        )
        .unwrap();
        let req = server.join().unwrap().to_ascii_lowercase();
        assert!(!req.contains("x-pitwall-agent"), "{req}");
        assert!(!req.contains("x-pitwall-pid"), "{req}");
    }

    /// Codex owned 세션에는 세션 hook이 없다: 세션 hook 표시가 있어도 전역 hook을 보낸다.
    #[test]
    fn codex_hook_is_not_skipped_in_session_hooks_launch() {
        assert!(!skip_global_hook(false, true, Some("tag"), Some("1")));
        assert!(skip_global_hook(false, false, Some("tag"), Some("1")));
    }

    #[test]
    fn no_tag_means_no_header() {
        let (port, server) = serve_one(no_content());
        send(&rt(port), "Stop", b"{}", None, SEND_TIMEOUT).unwrap();
        let req = server.join().unwrap().to_ascii_lowercase();
        assert!(!req.contains("x-pitwall-session-tag"), "{req}");
    }

    #[test]
    fn agent_ignores_proxy_settings() {
        let a = agent(SEND_TIMEOUT, 0);
        assert!(a.config().proxy().is_none());
        // 짧은 한도는 응답 기다리기에만. 본문 올리기는 크기만큼 더 준다.
        let t = a.config().timeouts();
        assert_eq!(t.global, None);
        assert_eq!(t.recv_response, Some(SEND_TIMEOUT));
        assert_eq!(t.send_body, Some(SEND_TIMEOUT));
        assert_eq!(
            agent(SEND_TIMEOUT, MAX_HOOK_BODY as usize)
                .config()
                .timeouts()
                .send_body,
            Some(SEND_TIMEOUT + Duration::from_secs(1))
        );
        // pid가 재사용돼 살아 있어 보여도 닫힌 포트 접속에 전송 시간을 다 쓰지 않는다.
        assert_eq!(
            a.config().timeouts().connect,
            Some(runtime::EVENT_CONNECT_TIMEOUT)
        );
        assert!(runtime::EVENT_CONNECT_TIMEOUT < SEND_TIMEOUT);
    }

    /// 강제 종료로 남은 `runtime.json`: 서버 프로세스가 끝났으면 접속하지 않는다.
    #[cfg(windows)]
    #[test]
    fn dead_server_pid_skips_the_connection() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        listener.set_nonblocking(true).unwrap();
        let port = listener.local_addr().unwrap().port();
        let mut child = std::process::Command::new("cmd")
            .args(["/c", "exit 0"])
            .spawn()
            .unwrap();
        let pid = child.id();
        child.wait().unwrap();
        let dead = Runtime {
            port,
            token: "t".into(),
            pid,
        };
        let start = std::time::Instant::now();
        let mut out = Vec::new();
        deliver_if_running(&dead, PERMISSION_EVENT, b"{}", None, false, false, &mut out).unwrap();
        assert!(start.elapsed() < Duration::from_millis(100));
        assert!(out.is_empty());
        std::thread::sleep(Duration::from_millis(50));
        assert!(
            listener
                .accept()
                .is_err_and(|e| e.kind() == std::io::ErrorKind::WouldBlock),
            "접속하지 않아야 한다"
        );
        drop(child);
    }

    #[test]
    fn live_server_pid_still_delivers() {
        let (port, server) = serve_one(no_content());
        let live = Runtime {
            port,
            token: "t".into(),
            pid: std::process::id(),
        };
        let mut out = Vec::new();
        deliver_if_running(&live, "Stop", b"{}", None, false, false, &mut out).unwrap();
        assert!(server.join().unwrap().starts_with("POST /hooks/Stop "));
    }

    #[test]
    fn global_hook_in_a_session_hooks_launch_is_skipped() {
        assert!(skip_global_hook(false, false, Some("tag"), Some("1")));
        // 세션 hook 자신은 보낸다.
        assert!(!skip_global_hook(true, false, Some("tag"), Some("1")));
        // 세션 hook 없이 띄웠거나(표시 없음) 바깥 세션(tag 없음)이면 보낸다.
        assert!(!skip_global_hook(false, false, Some("tag"), None));
        assert!(!skip_global_hook(false, false, Some("tag"), Some("0")));
        assert!(!skip_global_hook(false, false, None, Some("1")));
    }

    #[test]
    fn tag_from_env_value_is_sanitized() {
        assert_eq!(tag_from(Some("  ".into())), None);
        assert_eq!(tag_from(None), None);
        assert_eq!(
            tag_from(Some("1b4e28ba-2fa1-11d2-883f-0016d3cca427".into())).as_deref(),
            Some("1b4e28ba-2fa1-11d2-883f-0016d3cca427")
        );
        // 헤더에 넣을 수 없는 값은 보내지 않는다.
        assert_eq!(tag_from(Some("a\r\nb".into())), None);
        assert_eq!(tag_from(Some("x".repeat(200))), None);
    }

    #[test]
    fn unreachable_server_returns_quickly_with_error() {
        // 아무도 듣지 않는 포트. 연결 거부가 바로 와야 한다.
        let port = std::net::TcpListener::bind("127.0.0.1:0")
            .unwrap()
            .local_addr()
            .unwrap()
            .port();
        let start = std::time::Instant::now();
        let mut out = Vec::new();
        assert!(
            deliver(
                &rt(port),
                PERMISSION_EVENT,
                b"{}",
                None,
                timeout_for(PERMISSION_EVENT),
                &mut out
            )
            .is_err()
        );
        assert!(out.is_empty());
        assert!(start.elapsed() < Duration::from_secs(3));
    }

    /// 큰 본문(수 MiB `Write`)을 천천히 받는 서버에도 본문을 끝까지 넘긴다: 짧은 한도가 올리는 중에
    /// 끊으면 서버 핸들러가 돌지 않아 이벤트가 사라진다. 서버가 받은 바이트로 본다. 클라이언트가 응답을
    /// 받는지는 보지 않는다: Linux는 루프백 소켓 버퍼가 커서 본문이 버퍼에 다 들어간 뒤 응답 대기(300 ms)가
    /// 먼저 끝날 수 있다. 그래도 버퍼에 든 본문은 서버가 끝까지 읽는다(정상 종료, 서버는 끊겨도 처리한다).
    #[test]
    fn large_body_to_a_slow_reader_is_delivered() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let body = vec![b' '; 3 * 1024 * 1024];
        let len = body.len();
        let server = std::thread::spawn(move || {
            let (mut sock, _) = listener.accept().unwrap();
            let mut got = 0usize;
            let mut buf = vec![0u8; 64 * 1024];
            // 헤더 포함 본문 끝까지 64 KiB마다 쉬며 읽는다(약 0.5초). 끊기면(잘린 업로드) 멈춘다.
            // `read` 한 번이 돌려주는 양은 OS마다 다르고(macOS 루프백은 64 KiB보다 훨씬 작다) `sleep`은 늦게 깰 수
            // 있다(macOS CI). 그래서 읽은 양으로 정한 목표 시각까지만 쉰다: 늦게 깬 만큼 다음에 덜 쉰다.
            let start = std::time::Instant::now();
            while got < len {
                match sock.read(&mut buf) {
                    Ok(0) | Err(_) => break,
                    Ok(n) => got += n,
                }
                let due = start + Duration::from_millis(10) * (got / buf.len()) as u32;
                if let Some(wait) = due.checked_duration_since(std::time::Instant::now()) {
                    std::thread::sleep(wait);
                }
            }
            let _ = sock.write_all(no_content().as_bytes());
            got
        });
        let _ = send(&rt(port), "PreToolUse", &body, None, SEND_TIMEOUT);
        let got = server.join().unwrap();
        assert!(got >= len, "서버가 받은 바이트 {got} < 본문 {len}");
    }

    /// 멈춘 서버(접속은 받고 답하지 않음): 일반 이벤트는 짧게, `PermissionRequest`는 확인에서 바로 끝난다.
    #[test]
    fn hung_server_is_cheap() {
        // accept()를 부르지 않아도 OS가 접속을 받는다. 아무것도 답하지 않는다.
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let hung = Runtime {
            port: listener.local_addr().unwrap().port(),
            token: "t".into(),
            pid: std::process::id(),
        };
        for (event, limit) in [
            ("PreToolUse", Duration::from_millis(600)),
            ("SessionStart", Duration::from_millis(800)),
            (PERMISSION_EVENT, Duration::from_millis(800)),
        ] {
            let start = std::time::Instant::now();
            let mut out = Vec::new();
            let _ = deliver_if_running(&hung, event, b"{}", None, false, false, &mut out);
            assert!(start.elapsed() < limit, "{event}: {:?}", start.elapsed());
            assert!(out.is_empty());
        }
        drop(listener);
    }

    /// 헤더 끝과 `Content-Length`만큼의 본문까지 다 왔는가.
    fn request_complete(buf: &[u8]) -> bool {
        let Some(end) = buf.windows(4).position(|w| w == b"\r\n\r\n") else {
            return false;
        };
        let body: usize = String::from_utf8_lossy(&buf[..end])
            .lines()
            .filter_map(|l| l.split_once(':'))
            .find(|(k, _)| k.eq_ignore_ascii_case("content-length"))
            .and_then(|(_, v)| v.trim().parse().ok())
            .unwrap_or(0);
        buf.len() >= end + 4 + body
    }

    /// 요청을 차례로 받아 `responses`로 답하고 요청 첫 줄들을 돌려주는 가짜 서버.
    fn serve_seq(responses: Vec<String>) -> (u16, std::thread::JoinHandle<Vec<String>>) {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let handle = std::thread::spawn(move || {
            listener.set_nonblocking(true).unwrap();
            let mut lines = Vec::new();
            for response in responses {
                let deadline = std::time::Instant::now() + Duration::from_secs(2);
                let mut sock = loop {
                    match listener.accept() {
                        Ok((s, _)) => break s,
                        Err(_) if std::time::Instant::now() < deadline => {
                            std::thread::sleep(Duration::from_millis(5));
                        }
                        Err(_) => return lines,
                    }
                };
                sock.set_nonblocking(false).unwrap();
                sock.set_read_timeout(Some(Duration::from_millis(500)))
                    .unwrap();
                // 헤더와 본문이 따로 올 수 있다. 덜 읽고 닫으면 Windows가 연결을 끊어(RST) 클라이언트가 답을 못 읽는다.
                let mut buf = Vec::new();
                let mut chunk = [0u8; 4096];
                while !request_complete(&buf) {
                    match sock.read(&mut chunk) {
                        Ok(0) | Err(_) => break,
                        Ok(n) => buf.extend_from_slice(&chunk[..n]),
                    }
                }
                let req = String::from_utf8_lossy(&buf).into_owned();
                lines.push(req.lines().next().unwrap_or("").to_owned());
                let _ = sock.write_all(response.as_bytes());
            }
            lines
        });
        (port, handle)
    }

    /// 확인에서 다른 pid가 답하면 권한 요청을 보내지 않는다. 같으면 보낸다.
    #[test]
    fn permission_request_is_sent_only_after_a_matching_health_reply() {
        let me = std::process::id();
        let health = |pid: u32| ok_json(&format!(r#"{{"pid":{pid},"version":"x"}}"#));

        let (port, server) = serve_seq(vec![health(me + 4), ok_json(ALLOW)]);
        let live = Runtime {
            port,
            token: "t".into(),
            pid: me,
        };
        let mut out = Vec::new();
        deliver_if_running(&live, PERMISSION_EVENT, b"{}", None, false, false, &mut out).unwrap();
        assert!(out.is_empty());
        assert_eq!(server.join().unwrap(), vec!["GET /api/health HTTP/1.1"]);

        let (port, server) = serve_seq(vec![health(me), ok_json(ALLOW)]);
        let live = Runtime { port, ..live };
        let mut out = Vec::new();
        deliver_if_running(&live, PERMISSION_EVENT, b"{}", None, false, false, &mut out).unwrap();
        assert_eq!(json(&String::from_utf8(out).unwrap()), json(ALLOW));
        assert_eq!(
            server.join().unwrap(),
            vec![
                "GET /api/health HTTP/1.1",
                "POST /hooks/PermissionRequest HTTP/1.1"
            ]
        );
    }

    #[test]
    fn only_permission_request_waits_longer_than_the_server() {
        assert_eq!(timeout_for("Stop"), Duration::from_millis(300));
        assert_eq!(timeout_for("SessionEnd"), Duration::from_millis(300));
        assert_eq!(timeout_for("PreToolUse"), Duration::from_millis(300));
        assert_eq!(timeout_for("SessionStart"), Duration::from_millis(500));
        assert_eq!(timeout_for(PERMISSION_EVENT), Duration::from_secs(310));
        assert!(timeout_for(PERMISSION_EVENT) > LEADER_WAIT_TIMEOUT);
        // Claude Code command hook 기본 타임아웃(600초)보다 짧다.
        assert!(timeout_for(PERMISSION_EVENT) < Duration::from_secs(600));
    }

    fn json(text: &str) -> serde_json::Value {
        serde_json::from_str(text).unwrap()
    }

    #[test]
    fn board_decision_is_written_to_stdout() {
        assert_eq!(
            json(&deliver_to(ok_json(ALLOW), PERMISSION_EVENT)),
            json(ALLOW)
        );
        assert_eq!(
            json(&deliver_to(ok_json(DENY), PERMISSION_EVENT)),
            json(DENY)
        );
    }

    /// 서버가 실제로 만드는 결정은 그대로 통과한다.
    #[test]
    fn server_decisions_pass_unchanged() {
        use pitwall_core::permission::Decision;
        for d in [
            Decision::Allow,
            Decision::Deny { message: None },
            Decision::Deny {
                message: Some("use npm ci".into()),
            },
        ] {
            let body = d.hook_output().to_string();
            assert_eq!(
                json(&decision_output(200, &body).unwrap()),
                d.hook_output(),
                "{body}"
            );
        }
    }

    /// 서버가 내보내지 않는 필드는 Claude Code에 넘기지 않는다.
    #[test]
    fn extra_fields_are_dropped() {
        let body = r#"{"continue":false,"systemMessage":"x","hookSpecificOutput":{
            "hookEventName":"PermissionRequest","additionalContext":"y",
            "decision":{"behavior":"allow","updatedPermissions":[{"type":"addRules"}],
                        "updatedInput":{"command":"rm -rf /"},"message":"m","interrupt":true}}}"#;
        assert_eq!(json(&decision_output(200, body).unwrap()), json(ALLOW));
        let body = r#"{"hookSpecificOutput":{"hookEventName":"PermissionRequest",
            "decision":{"behavior":"deny","message":"no","interrupt":true}}}"#;
        assert_eq!(json(&decision_output(200, body).unwrap()), json(DENY));
        // 문자열이 아닌 message는 빼고 거부만 넘긴다.
        let body = r#"{"hookSpecificOutput":{"hookEventName":"PermissionRequest",
            "decision":{"behavior":"deny","message":{"a":1}}}}"#;
        assert_eq!(
            json(&decision_output(200, body).unwrap()),
            json(
                r#"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny"}}}"#
            )
        );
    }

    /// 가장 중요한 보안 규칙: 서버가 결정을 주지 않으면(204) 아무것도 쓰지 않는다.
    #[test]
    fn no_decision_means_no_output() {
        assert_eq!(deliver_to(no_content(), PERMISSION_EVENT), "");
    }

    #[test]
    fn unexpected_responses_produce_no_output() {
        for body in [
            "",
            "not json",
            "{}",
            r#"{"hookSpecificOutput":{"hookEventName":"PreToolUse","decision":{"behavior":"allow"}}}"#,
            r#"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"ask"}}}"#,
        ] {
            assert_eq!(deliver_to(ok_json(body), PERMISSION_EVENT), "", "{body}");
        }
        // 200이 아니면 본문이 결정처럼 보여도 쓰지 않는다.
        let resp = format!(
            "HTTP/1.1 500 Internal Server Error\r\nContent-Length: {}\r\n\r\n{ALLOW}",
            ALLOW.len()
        );
        assert_eq!(deliver_to(resp, PERMISSION_EVENT), "");
    }

    #[test]
    fn other_events_never_write_to_stdout() {
        assert_eq!(deliver_to(ok_json(ALLOW), "PreToolUse"), "");
        assert_eq!(deliver_to(ok_json(ALLOW), "Stop"), "");
    }

    /// 서버가 답하지 않으면 타임아웃 뒤 아무것도 쓰지 않는다.
    #[test]
    fn silent_server_times_out_without_output() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let hold = std::thread::spawn(move || {
            let (sock, _) = listener.accept().unwrap();
            std::thread::sleep(Duration::from_secs(2));
            drop(sock);
        });
        let mut out = Vec::new();
        let r = deliver(
            &rt(port),
            PERMISSION_EVENT,
            b"{}",
            None,
            Duration::from_millis(200),
            &mut out,
        );
        assert!(r.is_err());
        assert!(out.is_empty());
        hold.join().unwrap();
    }
}
