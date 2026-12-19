//! Jira·GitLab 토큰 확인: "나" 조회 한 번 (DESIGN.md 7.3 표).
//!
//! 블로킹이다. 서버는 `spawn_blocking`에서 부른다. 등록된 주소로만, 리디렉트 없이, 10초 안에 끝난다.

use std::time::Duration;

use base64::Engine;
use serde_json::Value;

use super::{Account, JiraKind, Provider, Secret};

const CONNECT_TIMEOUT: Duration = Duration::from_secs(5);
/// 테스트에서는 짧게: 응답 없는 서버를 기다리는 테스트가 10초를 쓰지 않게.
pub(crate) const TOTAL_TIMEOUT: Duration = Duration::from_secs(if cfg!(test) { 3 } else { 10 });
/// 응답 본문 상한.
pub const MAX_BODY: u64 = 256 * 1024;

/// Jira가 400에 준 오류 문구 첫 줄(200자까지). JQL 조각이 들어 있을 수 있어 `Debug`에 내용을 보이지 않는다.
#[derive(Clone, PartialEq, Eq, Default)]
pub struct ErrorText(String);

impl ErrorText {
    /// 최대 글자 수.
    pub const MAX_CHARS: usize = 200;

    /// 첫 줄만, [`ErrorText::MAX_CHARS`]자까지 둔다.
    pub fn new(text: &str) -> Self {
        let line = text.lines().next().unwrap_or("").trim();
        ErrorText(line.chars().take(Self::MAX_CHARS).collect())
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }
}

impl std::fmt::Debug for ErrorText {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("ErrorText(..)")
    }
}

/// 확인 실패 종류. 앱이 문구를 고른다 ([`CheckError::code`]). 토큰·응답 본문은 담지 않는다
/// (예외: [`CheckError::BadRequest`]는 Jira 오류 문구 첫 줄을 담고, 로그에는 `code()`만 쓴다).
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum CheckError {
    #[error("the token was rejected")]
    Unauthorized,
    #[error("the server could not be reached")]
    Unreachable,
    #[error("the server certificate is not trusted")]
    Tls,
    #[error("the API was not found at this address")]
    NotFound,
    #[error("the server redirected to another address")]
    Redirect,
    #[error("the address is not encrypted (http)")]
    Insecure,
    #[error("secure token storage is not supported on this OS")]
    Unsupported,
    #[error("the token belongs to a different user")]
    LoginMismatch,
    #[error("unexpected answer from the server (status {0})")]
    Other(u16),
    /// Jira가 400을 줬다(JQL 오류, 전환 화면 필요 등). 문구는 Jira `errorMessages` 첫 줄.
    #[error("the server rejected the request (400)")]
    BadRequest(ErrorText),
    /// 쓰기 요청을 보낸 뒤 답을 못 받았다(시간 초과·연결 끊김). 썼는지 모른다. 다시 보내지 않는다.
    #[error("no answer after the request was sent")]
    UnknownResult,
    /// 응답 본문이 [`MAX_BODY`]를 넘었다. 코드는 `other`이고 로그에서만 구별한다.
    #[error("the response was larger than 256 KiB")]
    TooLarge,
}

impl CheckError {
    /// API·앱이 쓰는 코드 (DESIGN.md 7.3 "오류 코드").
    pub fn code(&self) -> &'static str {
        match self {
            CheckError::Unauthorized => "unauthorized",
            CheckError::Unreachable => "unreachable",
            CheckError::Tls => "tls",
            CheckError::NotFound => "not_found",
            CheckError::Redirect => "redirect",
            CheckError::Insecure => "http_insecure",
            CheckError::Unsupported => "unsupported_os",
            CheckError::LoginMismatch => "login_mismatch",
            CheckError::Other(_) => "other",
            CheckError::BadRequest(_) => "bad_request",
            CheckError::UnknownResult => "unknown_result",
            CheckError::TooLarge => "other",
        }
    }
}

pub(crate) fn agent() -> ureq::Agent {
    use ureq::tls::{RootCerts, TlsConfig, TlsProvider};
    ureq::Agent::config_builder()
        .timeout_connect(Some(CONNECT_TIMEOUT))
        .timeout_global(Some(TOTAL_TIMEOUT))
        .max_redirects(0)
        .http_status_as_error(false)
        .proxy(ureq::Proxy::try_from_env())
        .tls_config(
            TlsConfig::builder()
                .provider(TlsProvider::NativeTls)
                .root_certs(RootCerts::PlatformVerifier)
                .build(),
        )
        .build()
        .into()
}

pub(crate) fn transport(e: ureq::Error) -> CheckError {
    match e {
        ureq::Error::Timeout(_)
        | ureq::Error::Io(_)
        | ureq::Error::ConnectionFailed
        | ureq::Error::HostNotFound => CheckError::Unreachable,
        ureq::Error::Tls(_) | ureq::Error::NativeTls(_) => CheckError::Tls,
        ureq::Error::TooManyRedirects | ureq::Error::RedirectFailed => CheckError::Redirect,
        _ => CheckError::Other(0),
    }
}

/// 확인된 사용자.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Identity {
    /// 같은 사용자인지 가르는 값. 바뀌지 않는다: Jira Cloud `accountId`, Jira Server `name`, GitLab `username`.
    pub login: String,
    /// 화면에 보일 이름: Jira `displayName`, GitLab `name`(없으면 `login`).
    pub display: String,
}

/// 토큰으로 "나"를 조회한다.
pub fn verify(account: &Account, secret: &Secret) -> Result<Identity, CheckError> {
    if account.base_url.starts_with("http://") && !account.allow_insecure {
        return Err(CheckError::Insecure);
    }
    let base = &account.base_url;
    let agent = agent();
    let (url, header, value) = match (account.provider, account.kind) {
        (Provider::Gitlab, _) => (
            format!("{base}/api/v4/user"),
            "PRIVATE-TOKEN",
            secret.expose().to_owned(),
        ),
        (Provider::Jira, Some(JiraKind::Cloud)) => {
            let user = account.email.as_deref().unwrap_or_default();
            let pair = format!("{user}:{}", secret.expose());
            (
                format!("{base}/rest/api/3/myself"),
                "Authorization",
                format!(
                    "Basic {}",
                    base64::engine::general_purpose::STANDARD.encode(pair)
                ),
            )
        }
        (Provider::Jira, _) => (
            format!("{base}/rest/api/2/myself"),
            "Authorization",
            format!("Bearer {}", secret.expose()),
        ),
    };
    let mut resp = agent
        .get(&url)
        .header(header, &value)
        .header("Accept", "application/json")
        .call()
        .map_err(transport)?;
    drop(value);
    let status = resp.status().as_u16();
    match status {
        200..=299 => {}
        300..=399 => return Err(CheckError::Redirect),
        401 | 403 => return Err(CheckError::Unauthorized),
        404 => return Err(CheckError::NotFound),
        s => return Err(CheckError::Other(s)),
    }
    let text = resp
        .body_mut()
        .with_config()
        .limit(MAX_BODY)
        .read_to_string()
        .map_err(|e| match e {
            ureq::Error::BodyExceedsLimit(_) => CheckError::Other(status),
            e => transport(e),
        })?;
    let json: Value = serde_json::from_str(&text).map_err(|_| CheckError::Other(status))?;
    let field = |k: &str| json.get(k).and_then(Value::as_str).map(str::to_owned);
    let login = match (account.provider, account.kind) {
        (Provider::Gitlab, _) => field("username"),
        (Provider::Jira, Some(JiraKind::Cloud)) => field("accountId"),
        (Provider::Jira, _) => field("name"),
    }
    .filter(|l| !l.is_empty())
    .ok_or(CheckError::Other(status))?;
    let display = match account.provider {
        Provider::Gitlab => field("name"),
        Provider::Jira => field("displayName"),
    }
    .filter(|d| !d.is_empty())
    .unwrap_or_else(|| login.clone());
    Ok(Identity { login, display })
}

#[cfg(test)]
mod tests {
    use std::io::{Read, Write};
    use std::net::TcpListener;
    use std::sync::mpsc;
    use std::time::Instant;

    use super::*;
    use crate::accounts::tests::account;

    /// 요청 하나를 받아 머리를 돌려보내고 `response`를 쓴다. `None`이면 답하지 않고 잡고 있는다.
    fn fake(response: Option<Vec<u8>>) -> (String, mpsc::Receiver<String>) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        let (tx, rx) = mpsc::channel();
        std::thread::spawn(move || {
            let (mut s, _) = listener.accept().unwrap();
            let mut buf = Vec::new();
            let mut chunk = [0u8; 1024];
            while !buf.windows(4).any(|w| w == b"\r\n\r\n") {
                let n = s.read(&mut chunk).unwrap_or(0);
                if n == 0 {
                    break;
                }
                buf.extend_from_slice(&chunk[..n]);
            }
            let _ = tx.send(String::from_utf8_lossy(&buf).into_owned());
            match response {
                Some(r) => {
                    let _ = s.write_all(&r);
                }
                None => std::thread::sleep(Duration::from_secs(15)),
            }
        });
        (base, rx)
    }

    fn reply(status: &str, body: &str) -> Option<Vec<u8>> {
        Some(
            format!(
                "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                body.len()
            )
            .into_bytes(),
        )
    }

    fn insecure(mut a: Account) -> Account {
        a.allow_insecure = true;
        a
    }

    fn token() -> Secret {
        Secret::new("tok-SECRET-123".into())
    }

    #[test]
    fn gitlab_uses_private_token_and_username() {
        let (base, rx) = fake(reply(
            "200 OK",
            r#"{"username":"kim","name":"Kim Y","id":1}"#,
        ));
        let a = insecure(account(Provider::Gitlab, &format!("{base}/gitlab"), None));
        let id = verify(&a, &token()).unwrap();
        assert_eq!((id.login.as_str(), id.display.as_str()), ("kim", "Kim Y"));
        let req = rx.recv().unwrap();
        assert!(req.starts_with("GET /gitlab/api/v4/user "), "{req}");
        assert!(
            req.to_ascii_lowercase()
                .contains("private-token: tok-secret-123")
        );
    }

    #[test]
    fn jira_cloud_uses_basic_auth() {
        let (base, rx) = fake(reply("200 OK", r#"{"accountId":"a1","displayName":"Kim"}"#));
        let mut a = insecure(account(Provider::Jira, &format!("{base}/jira"), None));
        a.kind = Some(JiraKind::Cloud);
        a.email = Some("me@x".into());
        let id = verify(&a, &token()).unwrap();
        assert_eq!((id.login.as_str(), id.display.as_str()), ("a1", "Kim"));
        let req = rx.recv().unwrap();
        assert!(req.starts_with("GET /jira/rest/api/3/myself "), "{req}");
        let expect = base64::engine::general_purpose::STANDARD.encode("me@x:tok-SECRET-123");
        assert!(req.contains(&format!("Basic {expect}")), "{req}");
    }

    #[test]
    fn jira_server_uses_bearer() {
        let (base, rx) = fake(reply("200 OK", r#"{"name":"kim","displayName":"Kim"}"#));
        let a = insecure(account(Provider::Jira, &base, None));
        let id = verify(&a, &token()).unwrap();
        assert_eq!((id.login.as_str(), id.display.as_str()), ("kim", "Kim"));
        let req = rx.recv().unwrap();
        assert!(req.starts_with("GET /rest/api/2/myself "), "{req}");
        assert!(req.contains("Bearer tok-SECRET-123"));
    }

    #[test]
    fn statuses_are_classified() {
        for (status, want) in [
            ("401 Unauthorized", CheckError::Unauthorized),
            ("403 Forbidden", CheckError::Unauthorized),
            ("404 Not Found", CheckError::NotFound),
            ("500 Internal Server Error", CheckError::Other(500)),
        ] {
            let (base, _rx) = fake(reply(status, "{}"));
            let a = insecure(account(Provider::Jira, &base, None));
            assert_eq!(verify(&a, &token()), Err(want), "{status}");
        }
    }

    #[test]
    fn redirect_is_not_followed() {
        let (base, _rx) = fake(Some(
            b"HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:1/login\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".to_vec(),
        ));
        let a = insecure(account(Provider::Jira, &base, None));
        assert_eq!(verify(&a, &token()), Err(CheckError::Redirect));
    }

    #[test]
    fn silent_server_times_out_as_unreachable() {
        let (base, _rx) = fake(None);
        let a = insecure(account(Provider::Jira, &base, None));
        let started = Instant::now();
        assert_eq!(verify(&a, &token()), Err(CheckError::Unreachable));
        assert!(started.elapsed() < Duration::from_secs(12));
    }

    #[test]
    fn closed_port_is_unreachable() {
        let port = TcpListener::bind("127.0.0.1:0")
            .unwrap()
            .local_addr()
            .unwrap()
            .port();
        let a = insecure(account(
            Provider::Jira,
            &format!("http://127.0.0.1:{port}"),
            None,
        ));
        assert_eq!(verify(&a, &token()), Err(CheckError::Unreachable));
    }

    #[test]
    fn huge_body_is_other() {
        let body = format!(r#"{{"name":"{}"}}"#, "x".repeat(300 * 1024));
        let (base, _rx) = fake(reply("200 OK", &body));
        let a = insecure(account(Provider::Jira, &base, None));
        assert_eq!(verify(&a, &token()), Err(CheckError::Other(200)));
    }

    #[test]
    fn http_without_permission_is_refused_before_connecting() {
        let a = account(Provider::Jira, "http://127.0.0.1:1", None);
        assert_eq!(verify(&a, &token()), Err(CheckError::Insecure));
    }

    #[test]
    fn error_text_has_no_token() {
        let (base, _rx) = fake(reply("401 Unauthorized", r#"{"message":"tok-SECRET-123"}"#));
        let a = insecure(account(Provider::Jira, &base, None));
        let e = verify(&a, &token()).unwrap_err();
        assert!(!format!("{e:?} {e}").contains("tok-SECRET-123"));
    }
}
