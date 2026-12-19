//! Jira v2 REST·Agile 1.0 GET·POST·PUT (DESIGN.md 7.3). 연결된 계정 확인과 같은 ureq 설정·인증 규칙을 쓴다.
//!
//! 쓰기(POST·PUT)는 부른 쪽이 한 번만 부른다. 이 모듈도 다시 보내지 않는다. 보낸 뒤 답을 못 받으면
//! [`CheckError::UnknownResult`]다.
//!
//! 요청을 여러 번 잇는 읽기 작업은 [`Deadline`]으로 감싸 작업 전체 시간을 묶는다.

use std::time::{Duration, Instant};

use base64::Engine;
use serde_json::Value;

use crate::accounts::probe::{CheckError, ErrorText, MAX_BODY, TOTAL_TIMEOUT, agent, transport};
use crate::accounts::{Account, JiraKind, Secret};

pub trait JiraHttp: Send + Sync {
    /// `path_and_query`는 `/rest/api/2/...` 또는 `/rest/agile/1.0/...`로 시작한다. 등록된 `base_url` 뒤에만 붙인다.
    /// Jira가 400을 주면 [`CheckError::BadRequest`]에 `errorMessages` 첫 줄을 담는다.
    fn get(
        &self,
        account: &Account,
        secret: &Secret,
        path_and_query: &str,
    ) -> Result<Value, CheckError>;

    /// [`JiraHttp::get`]과 같지만 이 요청을 `limit` 안에 끝낸다(요청마다의 10초보다 짧을 때만 의미가 있다).
    /// 기본 구현은 `limit`을 무시한다(테스트용 가짜).
    fn get_within(
        &self,
        account: &Account,
        secret: &Secret,
        path_and_query: &str,
        limit: Duration,
    ) -> Result<Value, CheckError> {
        let _ = limit;
        self.get(account, secret, path_and_query)
    }

    /// JSON 본문 POST. 2xx면 (상태, 본문). 본문이 없으면(204) `Value::Null`.
    /// 보낸 뒤 시간 초과·연결 끊김이면 [`CheckError::UnknownResult`]. 다시 보내지 않는다.
    /// 기본 구현은 쓰기를 하지 않는다(알림 폴러용 가짜는 GET만 쓴다).
    fn post(
        &self,
        _account: &Account,
        _secret: &Secret,
        _path_and_query: &str,
        _body: &Value,
    ) -> Result<(u16, Value), CheckError> {
        Err(CheckError::Other(0))
    }

    /// JSON 본문 PUT. 규칙은 [`JiraHttp::post`]와 같다(한 번만, 답을 못 받으면 `UnknownResult`).
    fn put(
        &self,
        _account: &Account,
        _secret: &Secret,
        _path_and_query: &str,
        _body: &Value,
    ) -> Result<(u16, Value), CheckError> {
        Err(CheckError::Other(0))
    }
}

/// 읽기 작업 하나(요청 여러 개)의 마감. 감싼 `http`로 GET을 보내되, 마감이 지났으면 보내지 않고
/// [`CheckError::Unreachable`]을 돌려주고, 보내는 요청도 남은 시간 안에 끊는다.
/// 쓰기(POST·PUT)는 그대로 넘긴다(한 번만 보내는 규칙이 우선이다).
pub struct Deadline<'a> {
    http: &'a dyn JiraHttp,
    until: Instant,
}

impl<'a> Deadline<'a> {
    pub fn after(http: &'a dyn JiraHttp, limit: Duration) -> Self {
        Deadline {
            http,
            until: Instant::now() + limit,
        }
    }

    /// 남은 시간. 지났으면 `None`.
    fn left(&self) -> Option<Duration> {
        self.until
            .checked_duration_since(Instant::now())
            .filter(|d| !d.is_zero())
    }
}

impl JiraHttp for Deadline<'_> {
    fn get(
        &self,
        account: &Account,
        secret: &Secret,
        path_and_query: &str,
    ) -> Result<Value, CheckError> {
        let left = self.left().ok_or(CheckError::Unreachable)?;
        self.http.get_within(account, secret, path_and_query, left)
    }

    fn get_within(
        &self,
        account: &Account,
        secret: &Secret,
        path_and_query: &str,
        limit: Duration,
    ) -> Result<Value, CheckError> {
        let left = self.left().ok_or(CheckError::Unreachable)?;
        self.http
            .get_within(account, secret, path_and_query, left.min(limit))
    }

    fn post(
        &self,
        account: &Account,
        secret: &Secret,
        path_and_query: &str,
        body: &Value,
    ) -> Result<(u16, Value), CheckError> {
        self.http.post(account, secret, path_and_query, body)
    }

    fn put(
        &self,
        account: &Account,
        secret: &Secret,
        path_and_query: &str,
        body: &Value,
    ) -> Result<(u16, Value), CheckError> {
        self.http.put(account, secret, path_and_query, body)
    }
}

/// 쓰기 방법.
#[derive(Clone, Copy)]
enum WriteMethod {
    Post,
    Put,
}

/// 실제 HTTP. 블로킹이다.
pub struct UreqJira;

fn auth_header(account: &Account, secret: &Secret) -> String {
    match account.kind {
        Some(JiraKind::Cloud) => {
            let pair = format!(
                "{}:{}",
                account.email.as_deref().unwrap_or_default(),
                secret.expose()
            );
            format!(
                "Basic {}",
                base64::engine::general_purpose::STANDARD.encode(pair)
            )
        }
        _ => format!("Bearer {}", secret.expose()),
    }
}

/// 보내기 전에 실패한 것(연결·이름 찾기·TLS)은 쓰지 않은 게 확실하다. 그 밖은 썼는지 모른다.
pub(crate) fn write_transport(e: ureq::Error) -> CheckError {
    use ureq::Timeout;
    match e {
        ureq::Error::Timeout(Timeout::Resolve | Timeout::Connect)
        | ureq::Error::ConnectionFailed
        | ureq::Error::HostNotFound
        | ureq::Error::Tls(_)
        | ureq::Error::NativeTls(_)
        | ureq::Error::TooManyRedirects
        | ureq::Error::RedirectFailed => transport(e),
        // 연결을 맺지 못한 입출력 오류도 보내기 전이다.
        ureq::Error::Io(ref io)
            if matches!(
                io.kind(),
                std::io::ErrorKind::ConnectionRefused
                    | std::io::ErrorKind::AddrNotAvailable
                    | std::io::ErrorKind::NetworkUnreachable
                    | std::io::ErrorKind::HostUnreachable
            ) =>
        {
            transport(e)
        }
        _ => CheckError::UnknownResult,
    }
}

/// Jira 오류 본문 `{ "errorMessages": [..], "errors": { .. } }`에서 첫 문구.
fn first_error_message(text: &str) -> ErrorText {
    let v: Value = serde_json::from_str(text).unwrap_or(Value::Null);
    let msg = v
        .get("errorMessages")
        .and_then(Value::as_array)
        .and_then(|a| a.iter().find_map(Value::as_str))
        .or_else(|| {
            v.get("errors")
                .and_then(Value::as_object)
                .and_then(|o| o.values().find_map(Value::as_str))
        })
        .unwrap_or("");
    ErrorText::new(msg)
}

fn read_body(resp: &mut ureq::http::Response<ureq::Body>) -> Result<String, ureq::Error> {
    resp.body_mut()
        .with_config()
        .limit(MAX_BODY)
        .read_to_string()
}

impl UreqJira {
    fn send(
        &self,
        account: &Account,
        secret: &Secret,
        path_and_query: &str,
        body: Option<(WriteMethod, &Value)>,
        limit: Option<Duration>,
    ) -> Result<(u16, Value), CheckError> {
        if account.base_url.starts_with("http://") && !account.allow_insecure {
            return Err(CheckError::Insecure);
        }
        debug_assert!(
            path_and_query.starts_with("/rest/api/2/")
                || path_and_query.starts_with("/rest/agile/1.0/")
        );
        let auth = auth_header(account, secret);
        let url = format!("{}{path_and_query}", account.base_url);
        let agent = agent();
        let sent = match body {
            None => agent
                .get(&url)
                .config()
                .timeout_global(Some(limit.map_or(TOTAL_TIMEOUT, |l| l.min(TOTAL_TIMEOUT))))
                .build()
                .header("Authorization", &auth)
                .header("Accept", "application/json")
                .call()
                .map_err(transport),
            Some((WriteMethod::Post, b)) => agent
                .post(&url)
                .header("Authorization", &auth)
                .header("Accept", "application/json")
                .header("Content-Type", "application/json")
                .send(b.to_string())
                .map_err(write_transport),
            Some((WriteMethod::Put, b)) => agent
                .put(&url)
                .header("Authorization", &auth)
                .header("Accept", "application/json")
                .header("Content-Type", "application/json")
                .send(b.to_string())
                .map_err(write_transport),
        };
        drop(auth);
        let mut resp = sent?;
        let status = resp.status().as_u16();
        match status {
            200..=299 => {}
            300..=399 => return Err(CheckError::Redirect),
            400 => {
                let text = read_body(&mut resp).unwrap_or_default();
                return Err(CheckError::BadRequest(first_error_message(&text)));
            }
            401 | 403 => return Err(CheckError::Unauthorized),
            404 => return Err(CheckError::NotFound),
            s => return Err(CheckError::Other(s)),
        }
        let text = match read_body(&mut resp) {
            Ok(t) => t,
            // 쓰기는 2xx를 받았으면 이미 쓰였다. 본문을 못 읽어도 성공으로 둔다.
            Err(_) if body.is_some() => return Ok((status, Value::Null)),
            Err(ureq::Error::BodyExceedsLimit(_)) => return Err(CheckError::TooLarge),
            Err(e) => return Err(transport(e)),
        };
        if text.trim().is_empty() {
            return Ok((status, Value::Null));
        }
        match serde_json::from_str(&text) {
            Ok(v) => Ok((status, v)),
            Err(_) if body.is_some() => Ok((status, Value::Null)),
            Err(_) => Err(CheckError::Other(status)),
        }
    }
}

impl JiraHttp for UreqJira {
    fn get(
        &self,
        account: &Account,
        secret: &Secret,
        path_and_query: &str,
    ) -> Result<Value, CheckError> {
        self.send(account, secret, path_and_query, None, None)
            .map(|(_, v)| v)
    }

    fn get_within(
        &self,
        account: &Account,
        secret: &Secret,
        path_and_query: &str,
        limit: Duration,
    ) -> Result<Value, CheckError> {
        self.send(account, secret, path_and_query, None, Some(limit))
            .map(|(_, v)| v)
    }

    fn post(
        &self,
        account: &Account,
        secret: &Secret,
        path_and_query: &str,
        body: &Value,
    ) -> Result<(u16, Value), CheckError> {
        self.send(
            account,
            secret,
            path_and_query,
            Some((WriteMethod::Post, body)),
            None,
        )
    }

    fn put(
        &self,
        account: &Account,
        secret: &Secret,
        path_and_query: &str,
        body: &Value,
    ) -> Result<(u16, Value), CheckError> {
        self.send(
            account,
            secret,
            path_and_query,
            Some((WriteMethod::Put, body)),
            None,
        )
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use std::io::{Read, Write};
    use std::net::TcpListener;

    use super::*;
    use crate::jira::check_once;
    use crate::jira::tests::jira;

    /// 요청을 순서대로 받아 기록하고, 경로에 맞는 JSON을 돌려주는 진짜 TCP 서버.
    fn serve(
        replies: Vec<(&'static str, &'static str)>,
    ) -> (String, std::sync::mpsc::Receiver<String>) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        let (tx, rx) = std::sync::mpsc::channel();
        std::thread::spawn(move || {
            for stream in listener.incoming().take(4) {
                let mut s = stream.unwrap();
                let mut buf = Vec::new();
                let mut chunk = [0u8; 2048];
                while !buf.windows(4).any(|w| w == b"\r\n\r\n") {
                    let n = s.read(&mut chunk).unwrap_or(0);
                    if n == 0 {
                        break;
                    }
                    buf.extend_from_slice(&chunk[..n]);
                }
                let req = String::from_utf8_lossy(&buf).into_owned();
                let body = replies
                    .iter()
                    .find(|(p, _)| req.contains(p))
                    .map(|(_, b)| *b)
                    .unwrap_or(r#"{"issues":[]}"#);
                let _ = tx.send(req);
                let _ = s.write_all(
                    format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                        body.len()
                    )
                    .as_bytes(),
                );
            }
        });
        (base, rx)
    }

    #[test]
    fn real_http_server_check_sends_bearer_and_encoded_jql() {
        let (base, rx) = serve(vec![
            (
                "comment%20~",
                r#"{"issues":[{"key":"PW-7","fields":{"summary":"s"}}]}"#,
            ),
            ("/issue/PW-7/comment", r#"{"comments":[]}"#),
        ]);
        let mut a = jira(JiraKind::Server, "me");
        a.base_url = base;
        a.allow_insecure = true;
        let n = check_once(&UreqJira, &a, &Secret::new("pat-1".into()), 6).unwrap();
        assert!(n.notices.is_empty() && n.complete);
        let reqs: Vec<String> = rx.iter().take(4).collect();
        assert!(
            reqs[0].starts_with("GET /rest/api/2/myself "),
            "{}",
            reqs[0]
        );
        assert!(reqs[1].starts_with("GET /rest/api/2/search?jql=%28assignee%20CHANGED%20TO%20currentUser%28%29%20AFTER%20-6m%29"), "{}", reqs[1]);
        assert!(reqs[1].contains("expand=changelog"));
        assert!(reqs.iter().all(|r| r.contains("Bearer pat-1")));
        assert!(
            reqs[3]
                .starts_with("GET /rest/api/2/issue/PW-7/comment?orderBy=-created&maxResults=10 "),
            "{}",
            reqs[3]
        );
    }

    /// 한 요청만 받아 정한 상태·본문으로 답하는 서버. 요청(머리+본문)을 돌려준다.
    fn serve_once(
        status: &'static str,
        body: String,
    ) -> (String, std::sync::mpsc::Receiver<String>) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        let (tx, rx) = std::sync::mpsc::channel();
        std::thread::spawn(move || {
            let (mut s, _) = listener.accept().unwrap();
            let req = read_request(&mut s);
            let _ = tx.send(req);
            let _ = s.write_all(
                format!(
                    "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                )
                .as_bytes(),
            );
        });
        (base, rx)
    }

    /// 머리와 `Content-Length`만큼의 본문을 읽는다.
    pub(crate) fn read_request(s: &mut std::net::TcpStream) -> String {
        let mut buf = Vec::new();
        let mut chunk = [0u8; 2048];
        loop {
            if let Some(end) = buf.windows(4).position(|w| w == b"\r\n\r\n") {
                let head = String::from_utf8_lossy(&buf[..end]).to_lowercase();
                let len: usize = head
                    .lines()
                    .find_map(|l| l.strip_prefix("content-length:"))
                    .and_then(|v| v.trim().parse().ok())
                    .unwrap_or(0);
                if buf.len() >= end + 4 + len {
                    break;
                }
            }
            let n = s.read(&mut chunk).unwrap_or(0);
            if n == 0 {
                break;
            }
            buf.extend_from_slice(&chunk[..n]);
        }
        String::from_utf8_lossy(&buf).into_owned()
    }

    fn local(base: String) -> Account {
        let mut a = jira(JiraKind::Server, "me");
        a.base_url = base;
        a.allow_insecure = true;
        a
    }

    fn pat() -> Secret {
        Secret::new("pat-1".into())
    }

    #[test]
    fn post_201_parses_body_and_sends_json() {
        let (base, rx) = serve_once("201 Created", r#"{"id":"10002"}"#.into());
        let body = serde_json::json!({ "body": "hi" });
        let (status, v) = UreqJira
            .post(
                &local(base),
                &pat(),
                "/rest/api/2/issue/PW-1/comment",
                &body,
            )
            .unwrap();
        assert_eq!(status, 201);
        assert_eq!(v["id"], "10002");
        let req = rx.recv().unwrap();
        assert!(
            req.starts_with("POST /rest/api/2/issue/PW-1/comment "),
            "{req}"
        );
        assert!(req.contains("Bearer pat-1"));
        assert!(
            req.to_lowercase()
                .contains("content-type: application/json")
        );
        assert!(req.ends_with(r#"{"body":"hi"}"#), "{req}");
    }

    #[test]
    fn put_204_sends_json_once() {
        let (base, rx) = serve_once("204 No Content", String::new());
        let (status, v) = UreqJira
            .put(
                &local(base),
                &pat(),
                "/rest/api/2/issue/PW-1/assignee",
                &serde_json::json!({ "name": "kim" }),
            )
            .unwrap();
        assert_eq!((status, v), (204, Value::Null));
        let req = rx.recv().unwrap();
        assert!(
            req.starts_with("PUT /rest/api/2/issue/PW-1/assignee "),
            "{req}"
        );
        assert!(req.ends_with(r#"{"name":"kim"}"#), "{req}");
    }

    #[test]
    fn agile_get_is_allowed() {
        let (base, rx) = serve_once("200 OK", r#"{"values":[]}"#.into());
        let v = UreqJira
            .get(&local(base), &pat(), "/rest/agile/1.0/board?maxResults=50")
            .unwrap();
        assert_eq!(v["values"], serde_json::json!([]));
        assert!(
            rx.recv()
                .unwrap()
                .starts_with("GET /rest/agile/1.0/board?maxResults=50 ")
        );
    }

    #[test]
    fn post_204_is_null() {
        let (base, _rx) = serve_once("204 No Content", String::new());
        let (status, v) = UreqJira
            .post(
                &local(base),
                &pat(),
                "/rest/api/2/issue/PW-1/transitions",
                &serde_json::json!({ "transition": { "id": "21" } }),
            )
            .unwrap();
        assert_eq!((status, v), (204, Value::Null));
    }

    #[test]
    fn bad_request_keeps_first_error_message() {
        let long = format!(
            r#"{{"errorMessages":["Error in the JQL Query: '{}'\nsecond line"],"errors":{{}}}}"#,
            "x".repeat(300)
        );
        let (base, _rx) = serve_once("400 Bad Request", long);
        let err = UreqJira
            .get(&local(base), &pat(), "/rest/api/2/search?jql=x")
            .unwrap_err();
        let CheckError::BadRequest(text) = &err else {
            panic!("{err:?}")
        };
        assert!(text.as_str().starts_with("Error in the JQL Query"));
        assert_eq!(text.as_str().chars().count(), ErrorText::MAX_CHARS);
        assert!(!format!("{err:?}").contains("JQL"), "Debug에 문구가 없다");
        assert_eq!(err.code(), "bad_request");

        let (base, _rx) = serve_once(
            "400 Bad Request",
            r#"{"errors":{"x":"Field x is required"}}"#.into(),
        );
        let err = UreqJira
            .post(
                &local(base),
                &pat(),
                "/rest/api/2/issue/PW-1/transitions",
                &Value::Null,
            )
            .unwrap_err();
        assert_eq!(
            err,
            CheckError::BadRequest(ErrorText::new("Field x is required"))
        );
    }

    #[test]
    fn redirect_is_rejected_for_get_and_post() {
        let (base, _rx) = serve_once("302 Found", String::new());
        assert_eq!(
            UreqJira.get(&local(base), &pat(), "/rest/api/2/myself"),
            Err(CheckError::Redirect)
        );
        let (base, _rx) = serve_once("302 Found", String::new());
        assert_eq!(
            UreqJira.post(
                &local(base),
                &pat(),
                "/rest/api/2/issue/PW-1/comment",
                &Value::Null
            ),
            Err(CheckError::Redirect)
        );
    }

    #[test]
    fn post_without_answer_is_unknown_result_and_sent_once() {
        // 요청을 읽고 답 없이 연결을 끊는다.
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        let count = std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let c = count.clone();
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let mut s = stream.unwrap();
                read_request(&mut s);
                c.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
                drop(s);
            }
        });
        let r = UreqJira.post(
            &local(base),
            &pat(),
            "/rest/api/2/issue/PW-1/comment",
            &serde_json::json!({ "body": "x" }),
        );
        assert_eq!(r, Err(CheckError::UnknownResult));
        std::thread::sleep(std::time::Duration::from_millis(100));
        assert_eq!(count.load(std::sync::atomic::Ordering::SeqCst), 1);
    }

    #[test]
    fn post_to_closed_port_is_unreachable_not_unknown() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        drop(listener);
        assert_eq!(
            UreqJira.post(
                &local(base),
                &pat(),
                "/rest/api/2/issue/PW-1/comment",
                &Value::Null
            ),
            Err(CheckError::Unreachable)
        );
    }

    #[test]
    fn deadline_cuts_a_get_that_never_answers() {
        // 연결은 받고 답하지 않는다.
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        std::thread::spawn(move || {
            let (mut s, _) = listener.accept().unwrap();
            read_request(&mut s);
            std::thread::sleep(Duration::from_secs(5));
        });
        let started = Instant::now();
        let r = Deadline::after(&UreqJira, Duration::from_millis(300)).get(
            &local(base),
            &pat(),
            "/rest/api/2/myself",
        );
        assert_eq!(r, Err(CheckError::Unreachable));
        // 요청마다의 시간(테스트 3초)이 아니라 마감에 끊긴다.
        assert!(
            started.elapsed() < Duration::from_secs(2),
            "{:?}",
            started.elapsed()
        );
    }

    #[test]
    fn deadline_passed_sends_nothing() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        listener.set_nonblocking(true).unwrap();
        let r = Deadline::after(&UreqJira, Duration::ZERO).get(
            &local(base),
            &pat(),
            "/rest/api/2/myself",
        );
        assert_eq!(r, Err(CheckError::Unreachable));
        assert!(listener.accept().is_err(), "연결하지 않았다");
    }

    #[test]
    fn body_over_limit_is_too_large_with_code_other() {
        let big = format!(
            r#"{{"issues":[],"pad":"{}"}}"#,
            "x".repeat(MAX_BODY as usize)
        );
        let (base, _rx) = serve_once("200 OK", big);
        let err = UreqJira
            .get(&local(base), &pat(), "/rest/api/2/search?jql=x")
            .unwrap_err();
        assert_eq!(err, CheckError::TooLarge);
        assert_eq!(err.code(), "other");
    }
}
