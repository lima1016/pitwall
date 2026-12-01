//! Jira v2 REST GET (DESIGN.md 7.3). 연결된 계정 확인과 같은 ureq 설정·인증 규칙을 쓴다.

use base64::Engine;
use serde_json::Value;

use crate::accounts::probe::{CheckError, MAX_BODY, agent, transport};
use crate::accounts::{Account, JiraKind, Secret};

pub trait JiraHttp: Send + Sync {
    /// `path_and_query`는 `/rest/api/2/...`로 시작한다. 등록된 `base_url` 뒤에만 붙인다.
    fn get(
        &self,
        account: &Account,
        secret: &Secret,
        path_and_query: &str,
    ) -> Result<Value, CheckError>;
}

/// 실제 HTTP. 블로킹이다.
pub struct UreqJira;

impl JiraHttp for UreqJira {
    fn get(
        &self,
        account: &Account,
        secret: &Secret,
        path_and_query: &str,
    ) -> Result<Value, CheckError> {
        if account.base_url.starts_with("http://") && !account.allow_insecure {
            return Err(CheckError::Insecure);
        }
        debug_assert!(path_and_query.starts_with("/rest/api/2/"));
        let auth = match account.kind {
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
        };
        let url = format!("{}{path_and_query}", account.base_url);
        let mut resp = agent()
            .get(&url)
            .header("Authorization", &auth)
            .header("Accept", "application/json")
            .call()
            .map_err(transport)?;
        drop(auth);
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
        serde_json::from_str(&text).map_err(|_| CheckError::Other(status))
    }
}

#[cfg(test)]
mod tests {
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
}
