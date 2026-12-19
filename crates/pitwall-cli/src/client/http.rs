//! REST 클라이언트 (DESIGN.md 4.7, 6.1). `127.0.0.1`에만 접속한다. 블로킹이다.

use std::path::Path;
use std::time::Duration;

use serde_json::Value;

use super::{CliError, CliResult, Exit};
use crate::runtime::Runtime;

const CONNECT_TIMEOUT: Duration = Duration::from_secs(3);
pub const REQUEST_TIMEOUT: Duration = Duration::from_secs(10);
/// spawn은 서버가 git worktree를 만든다.
pub const SPAWN_TIMEOUT: Duration = Duration::from_secs(60);

/// 서버 응답 본문을 읽는 상한.
const MAX_BODY: u64 = 16 * 1024 * 1024;

/// 실행 중인 서버의 주소와 토큰. 토큰은 여기 메모리에만 둔다.
pub struct Conn {
    pub port: u16,
    token: String,
}

pub fn not_running() -> CliError {
    CliError::new(
        Exit::NotRunning,
        "pitwall is not running. Start it with `pitwall` (or open the app) and try again.",
    )
}

/// 세션 안에서 막힌 명령 (DESIGN.md 7장 12).
pub fn from_session() -> CliError {
    CliError::new(
        Exit::Auth,
        "not allowed inside a pitwall session: only sessions, tail, wait and team work here",
    )
}

pub fn auth_failed() -> CliError {
    CliError::new(
        Exit::Auth,
        "the server rejected this client's token. runtime.json may belong to another pitwall; restart pitwall.",
    )
}

impl Conn {
    /// `runtime.json`을 읽는다. 없거나 깨졌으면 "실행 중이 아님".
    pub fn load(runtime_path: &Path) -> CliResult<Conn> {
        let rt = Runtime::read(runtime_path).ok_or_else(not_running)?;
        Ok(Conn {
            port: rt.port,
            token: rt.token,
        })
    }

    pub fn bearer(&self) -> String {
        format!("Bearer {}", self.token)
    }

    pub fn get(&self, path: &str) -> CliResult<Value> {
        self.request("GET", path, None, REQUEST_TIMEOUT)
    }

    pub fn post(&self, path: &str, body: Option<&Value>, timeout: Duration) -> CliResult<Value> {
        self.request("POST", path, body, timeout)
    }

    /// 헤더를 더 붙여 POST한다 (`team` 명령의 세션 tag·리더 키).
    pub fn post_with_headers(
        &self,
        path: &str,
        body: &Value,
        headers: &[(&str, &str)],
    ) -> CliResult<Value> {
        self.request_with("POST", path, Some(body), REQUEST_TIMEOUT, headers)
    }

    /// 헤더를 더 붙여 GET한다.
    pub fn get_with_headers(&self, path: &str, headers: &[(&str, &str)]) -> CliResult<Value> {
        self.request_with("GET", path, None, REQUEST_TIMEOUT, headers)
    }

    /// 2xx면 본문 JSON(빈 본문은 Null). 그 밖은 종료 코드로 나눈 오류.
    fn request(
        &self,
        method: &str,
        path: &str,
        body: Option<&Value>,
        timeout: Duration,
    ) -> CliResult<Value> {
        self.request_with(method, path, body, timeout, &[])
    }

    fn request_with(
        &self,
        method: &str,
        path: &str,
        body: Option<&Value>,
        timeout: Duration,
        extra: &[(&str, &str)],
    ) -> CliResult<Value> {
        let agent = agent(timeout);
        let url = format!("http://127.0.0.1:{}{path}", self.port);
        let result = match method {
            "GET" => {
                let mut req = agent.get(&url).header("Authorization", self.bearer());
                for (name, value) in extra {
                    req = req.header(*name, *value);
                }
                req.call()
            }
            _ => {
                let mut req = agent.post(&url).header("Authorization", self.bearer());
                for (name, value) in extra {
                    req = req.header(*name, *value);
                }
                match body {
                    Some(v) => req
                        .content_type("application/json")
                        .send(v.to_string().as_bytes()),
                    None => req.send_empty(),
                }
            }
        };
        let mut resp = result.map_err(transport_error)?;
        let status = resp.status().as_u16();
        let text = resp
            .body_mut()
            .with_config()
            .limit(MAX_BODY)
            .read_to_string()
            .map_err(|_| CliError::new(Exit::Other, "could not read the server's response"))?;
        if (200..300).contains(&status) {
            if text.trim().is_empty() {
                return Ok(Value::Null);
            }
            return serde_json::from_str(&text)
                .map_err(|_| CliError::new(Exit::Other, "unexpected response from the server"));
        }
        Err(status_error(status, &text))
    }
}

/// 서버로 보내는 클라이언트. 프록시를 쓰지 않는다 ([`crate::runtime::loopback_config`]).
fn agent(timeout: Duration) -> ureq::Agent {
    crate::runtime::loopback_config()
        .timeout_connect(Some(CONNECT_TIMEOUT))
        .timeout_global(Some(timeout))
        .build()
        .into()
}

/// 접속 자체가 안 되면 "실행 중이 아님", 응답이 늦으면 그 밖의 오류.
fn transport_error(e: ureq::Error) -> CliError {
    match e {
        ureq::Error::Timeout(ureq::Timeout::Connect)
        | ureq::Error::Io(_)
        | ureq::Error::ConnectionFailed
        | ureq::Error::HostNotFound => not_running(),
        ureq::Error::Timeout(_) => CliError::new(Exit::Other, "the server did not answer in time"),
        _ => CliError::new(Exit::Other, "request to the server failed"),
    }
}

/// 서버 본문의 `error`만 보여 준다. 없으면 상태 코드.
pub fn status_error(status: u16, body: &str) -> CliError {
    let exit = match status {
        403 if error_code(body).as_deref() == Some("not_in_team") => {
            return CliError::new(Exit::Auth, "this session is not in a team");
        }
        403 if error_code(body).as_deref() == Some("not_leader") => {
            return CliError::new(Exit::Auth, "not_leader");
        }
        403 if error_code(body).as_deref() == Some("from_session") => return from_session(),
        403 if error_code(body).as_deref() == Some("tag_mismatch") => {
            return CliError::new(
                Exit::Auth,
                "PITWALL_SESSION_TAG does not belong to the session running this command",
            );
        }
        401 | 403 => return auth_failed(),
        404 => Exit::NotFound,
        400 | 409 | 422 => Exit::Refused,
        _ => Exit::Other,
    };
    let message =
        error_code(body).unwrap_or_else(|| format!("the server answered with status {status}"));
    CliError::new(exit, message)
}

/// 서버 오류 본문의 `error` 값.
fn error_code(body: &str) -> Option<String> {
    let v: Value = serde_json::from_str(body).ok()?;
    v.get("error").and_then(Value::as_str).map(str::to_owned)
}

/// URL 경로 조각이나 쿼리 값에 넣을 수 있게 바꾼다 (영숫자와 `-._~` 외에는 `%XX`).
pub fn encode(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for b in text.bytes() {
        if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'.' | b'_' | b'~') {
            out.push(b as char);
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn status_maps_to_exit_codes_and_shows_only_the_error_field() {
        let e = status_error(404, r#"{"error":"session not found"}"#);
        assert_eq!(e, CliError::new(Exit::NotFound, "session not found"));
        for status in [400, 409, 422] {
            assert_eq!(status_error(status, "{}").exit, Exit::Refused, "{status}");
        }
        assert_eq!(
            status_error(401, "missing or invalid token").exit,
            Exit::Auth
        );
        assert_eq!(status_error(403, "forbidden host").exit, Exit::Auth);
        assert_eq!(
            status_error(403, r#"{"error":"from_session"}"#),
            from_session(),
            "세션 안에서 막힌 명령은 토큰 문제로 보이지 않는다"
        );
        assert_eq!(
            status_error(403, r#"{"error":"tag_mismatch"}"#).exit,
            Exit::Auth
        );
        let e = status_error(500, "<html>");
        assert_eq!(e.exit, Exit::Other);
        assert_eq!(e.message, "the server answered with status 500");
    }

    #[test]
    fn agent_ignores_proxy_settings() {
        let a = agent(REQUEST_TIMEOUT);
        assert!(a.config().proxy().is_none());
        assert_eq!(a.config().timeouts().connect, Some(CONNECT_TIMEOUT));
    }

    #[test]
    fn encode_escapes_everything_but_unreserved() {
        assert_eq!(encode("abc-DEF_1.2~"), "abc-DEF_1.2~");
        assert_eq!(encode("a/b c?d&e"), "a%2Fb%20c%3Fd%26e");
        assert_eq!(encode("한"), "%ED%95%9C");
    }
}
