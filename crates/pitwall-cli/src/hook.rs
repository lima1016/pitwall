//! `pitwall hook <event>`: Claude Code가 실행하는 명령.
//! stdin의 hook JSON을 서버로 보낸다. 어떤 경우에도 Claude Code를 막지 않는다:
//! 서버가 꺼져 있거나, 응답이 없거나, 오류가 나도 아무것도 출력하지 않고 exit 0.

use std::io::Read;
use std::time::Duration;

use crate::runtime::{self, Runtime};
use crate::server::TAG_HEADER;

/// 일반 이벤트 전송 타임아웃. SessionEnd hook 전체 예산(1.5초)보다 짧다.
const SEND_TIMEOUT: Duration = Duration::from_secs(1);
/// stdin 최대 크기. 이보다 큰 입력은 잘라내지 않고 보내지 않는다.
const MAX_INPUT: u64 = 4 * 1024 * 1024;

pub fn run(event: &str) {
    let mut body = Vec::new();
    if std::io::stdin()
        .take(MAX_INPUT + 1)
        .read_to_end(&mut body)
        .is_err()
        || body.len() as u64 > MAX_INPUT
    {
        return;
    }
    let Some(rt) = Runtime::read(&runtime::path()) else {
        return;
    };
    // pitwall이 띄운 claude면 spawn 때 심은 tag를 물려받는다 (DESIGN.md 4.5).
    let tag = tag_from(std::env::var(pitwall_core::pty::SESSION_TAG_ENV).ok());
    let _ = send(&rt, event, &body, tag.as_deref());
}

/// 환경 변수 값을 헤더로 보낼 수 있는 tag로. 검증(uuid)은 서버가 한다.
fn tag_from(value: Option<String>) -> Option<String> {
    let v = value?.trim().to_owned();
    let ok = !v.is_empty() && v.len() <= 64 && v.bytes().all(|b| b.is_ascii_graphic());
    ok.then_some(v)
}

fn send(rt: &Runtime, event: &str, body: &[u8], tag: Option<&str>) -> Result<(), ureq::Error> {
    let agent: ureq::Agent = ureq::Agent::config_builder()
        .timeout_global(Some(SEND_TIMEOUT))
        .http_status_as_error(false)
        .build()
        .into();
    let mut req = agent
        .post(format!("http://127.0.0.1:{}/hooks/{event}", rt.port))
        .header("Authorization", format!("Bearer {}", rt.token))
        .content_type("application/json");
    if let Some(tag) = tag {
        req = req.header(TAG_HEADER, tag);
    }
    req.send(body)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 요청 하나를 받아 원문을 돌려주는 가짜 서버.
    fn capture_one_request() -> (u16, std::thread::JoinHandle<String>) {
        use std::io::Write;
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
            let _ = sock.write_all(b"HTTP/1.1 204 No Content\r\nContent-Length: 0\r\n\r\n");
            String::from_utf8_lossy(&buf).into_owned()
        });
        (port, handle)
    }

    fn rt(port: u16) -> Runtime {
        Runtime {
            port,
            token: "t".into(),
            pid: 0,
        }
    }

    #[test]
    fn session_tag_is_sent_as_header() {
        let (port, server) = capture_one_request();
        send(&rt(port), "SessionStart", b"{}", Some("abc-123")).unwrap();
        let req = server.join().unwrap().to_ascii_lowercase();
        assert!(req.starts_with("post /hooks/sessionstart "), "{req}");
        assert!(req.contains("x-pitwall-session-tag: abc-123\r\n"), "{req}");
        assert!(req.contains("authorization: bearer t\r\n"), "{req}");
    }

    #[test]
    fn no_tag_means_no_header() {
        let (port, server) = capture_one_request();
        send(&rt(port), "Stop", b"{}", None).unwrap();
        let req = server.join().unwrap().to_ascii_lowercase();
        assert!(!req.contains("x-pitwall-session-tag"), "{req}");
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
        assert!(send(&rt(port), "Stop", b"{}", None).is_err());
        assert!(start.elapsed() < Duration::from_secs(3));
    }
}
