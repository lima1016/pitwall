//! 연결된 GitLab 계정으로 MR 찾기·만들기 (DESIGN.md M6.2-2, M6.5-3, 7.3).
//!
//! - 등록된 `base_url` 뒤 `/api/v4/`에만 접속한다. 리디렉트 없음, 요청마다 10초, 응답 256 KiB.
//! - 쓰기는 MR 만들기 하나. 부른 쪽이 한 번만 부르고 여기서도 다시 보내지 않는다.
//! - 토큰은 [`Secret`]으로만 받아 요청 하나에 쓴다. 로그에 남기지 않는다.

use std::time::{Duration, Instant};

use serde_json::{Value, json};

use crate::accounts::probe::{CheckError, MAX_BODY, TOTAL_TIMEOUT, agent, transport};
use crate::accounts::{Account, Provider, Secret};
use crate::jira::client::write_transport;
use crate::pr::{Ci, PrChip, PrState};
use crate::ship::{PrRequest, ShipError, check_pr};

/// 칩 조회(요청 두 번) 전체 마감.
pub const LOOKUP_DEADLINE: Duration = Duration::from_secs(12);

/// 오류 문구 상한(글자).
const DETAIL_MAX: usize = 400;

pub trait GitlabHttp: Send + Sync {
    /// `path`는 `/api/v4/`로 시작한다. 2xx면 본문 JSON.
    fn get(
        &self,
        account: &Account,
        secret: &Secret,
        path: &str,
        limit: Duration,
    ) -> Result<Value, CheckError>;

    /// JSON 본문 POST 한 번. HTTP 답을 받았으면 상태와 본문(못 읽으면 `Null`).
    /// 보낸 뒤 답을 못 받으면 [`CheckError::UnknownResult`].
    fn post(
        &self,
        account: &Account,
        secret: &Secret,
        path: &str,
        body: &Value,
    ) -> Result<(u16, Value), CheckError>;
}

/// 실제 HTTP. 블로킹이다.
pub struct UreqGitlab;

fn insecure(account: &Account) -> bool {
    account.base_url.starts_with("http://") && !account.allow_insecure
}

fn read_json(resp: &mut ureq::http::Response<ureq::Body>) -> Option<Value> {
    let text = resp
        .body_mut()
        .with_config()
        .limit(MAX_BODY)
        .read_to_string()
        .ok()?;
    serde_json::from_str(&text).ok()
}

impl GitlabHttp for UreqGitlab {
    fn get(
        &self,
        account: &Account,
        secret: &Secret,
        path: &str,
        limit: Duration,
    ) -> Result<Value, CheckError> {
        if insecure(account) {
            return Err(CheckError::Insecure);
        }
        debug_assert!(path.starts_with("/api/v4/"));
        let url = format!("{}{path}", account.base_url);
        let mut resp = agent()
            .get(&url)
            .config()
            .timeout_global(Some(limit.min(TOTAL_TIMEOUT)))
            .build()
            .header("PRIVATE-TOKEN", secret.expose())
            .header("Accept", "application/json")
            .call()
            .map_err(transport)?;
        let status = resp.status().as_u16();
        match status {
            200..=299 => read_json(&mut resp).ok_or(CheckError::Other(status)),
            300..=399 => Err(CheckError::Redirect),
            401 | 403 => Err(CheckError::Unauthorized),
            404 => Err(CheckError::NotFound),
            s => Err(CheckError::Other(s)),
        }
    }

    fn post(
        &self,
        account: &Account,
        secret: &Secret,
        path: &str,
        body: &Value,
    ) -> Result<(u16, Value), CheckError> {
        if insecure(account) {
            return Err(CheckError::Insecure);
        }
        debug_assert!(path.starts_with("/api/v4/"));
        let url = format!("{}{path}", account.base_url);
        let mut resp = agent()
            .post(&url)
            .header("PRIVATE-TOKEN", secret.expose())
            .header("Accept", "application/json")
            .header("Content-Type", "application/json")
            .send(body.to_string())
            .map_err(write_transport)?;
        let status = resp.status().as_u16();
        if (300..400).contains(&status) {
            return Err(CheckError::Redirect);
        }
        Ok((status, read_json(&mut resp).unwrap_or(Value::Null)))
    }
}

// ---- 원격 주소 ↔ 계정 ----

/// `origin` 주소가 이 GitLab 계정의 것이면 프로젝트 경로(`group/sub/app`).
///
/// - https·http: 호스트·포트가 같고, 경로가 `base_url`의 경로 아래여야 한다.
/// - ssh(`git@host:g/a.git`, `ssh://git@host:2222/g/a.git`): 호스트만 본다.
pub fn project_path(remote: &str, base_url: &str) -> Option<String> {
    let (_, base_rest) = base_url.split_once("://")?;
    let (base_auth, base_prefix) = base_rest.split_once('/').unwrap_or((base_rest, ""));
    let base_host = base_auth.split(':').next()?;
    let remote = remote.trim();
    let path = if let Some((scheme, rest)) = remote.split_once("://") {
        let (auth, path) = rest.split_once('/')?;
        let auth = auth.rsplit_once('@').map_or(auth, |(_, a)| a);
        match scheme.to_ascii_lowercase().as_str() {
            "https" | "http" => {
                if !auth.eq_ignore_ascii_case(base_auth) {
                    return None;
                }
                if base_prefix.is_empty() {
                    path
                } else {
                    path.strip_prefix(base_prefix)?.strip_prefix('/')?
                }
            }
            "ssh" => {
                let host = auth.split(':').next()?;
                if !host.eq_ignore_ascii_case(base_host) {
                    return None;
                }
                path
            }
            _ => return None,
        }
    } else {
        // scp 모양: [user@]host:path
        let (auth, path) = remote.split_once(':')?;
        let host = auth.rsplit_once('@').map_or(auth, |(_, h)| h);
        if host.contains('/') || !host.eq_ignore_ascii_case(base_host) {
            return None;
        }
        path
    };
    let path = path.trim_matches('/');
    let path = path.strip_suffix(".git").unwrap_or(path);
    let ok = path.contains('/')
        && path
            .split('/')
            .all(|seg| !seg.is_empty() && seg != "." && seg != "..")
        && !path.contains(['?', '#', ' ', '\\']);
    ok.then(|| path.to_owned())
}

/// 확인된 GitLab 계정 중 `origin`에 맞는 첫 계정과 프로젝트 경로.
pub fn match_account<'a>(remote: &str, accounts: &'a [Account]) -> Option<(&'a Account, String)> {
    accounts
        .iter()
        .filter(|a| a.provider == Provider::Gitlab && a.login.is_some())
        .find_map(|a| project_path(remote, &a.base_url).map(|p| (a, p)))
}

/// URL 경로 조각 하나로 쓰도록 인코딩한다(`/`도 `%2F`).
fn encode(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'.' | b'_' | b'~') {
            out.push(b as char);
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

// ---- 칩 ----

fn pipeline_ci(status: &str) -> Option<Ci> {
    match status {
        "success" => Some(Ci::Pass),
        "failed" => Some(Ci::Fail),
        "created" | "waiting_for_resource" | "preparing" | "pending" | "running" | "scheduled" => {
            Some(Ci::Pending)
        }
        _ => None,
    }
}

fn web_url(v: &Value) -> Option<String> {
    let url = v.get("web_url")?.as_str()?;
    (url.starts_with("https://") || url.starts_with("http://")).then(|| url.to_owned())
}

/// 그 브랜치의 가장 최근 MR과 파이프라인 상태. MR이 없으면 `Ok(None)`.
/// 파이프라인을 못 읽으면 `ci` 없이 돌려준다.
pub fn find_mr(
    http: &dyn GitlabHttp,
    account: &Account,
    secret: &Secret,
    project: &str,
    branch: &str,
) -> Result<Option<PrChip>, CheckError> {
    let until = Instant::now() + LOOKUP_DEADLINE;
    let left = || {
        until
            .checked_duration_since(Instant::now())
            .filter(|d| !d.is_zero())
    };
    let base = format!("/api/v4/projects/{}/merge_requests", encode(project));
    let list = http.get(
        account,
        secret,
        &format!(
            "{base}?source_branch={}&state=all&order_by=updated_at&per_page=1",
            encode(branch)
        ),
        left().ok_or(CheckError::Unreachable)?,
    )?;
    let Some(mr) = list.as_array().and_then(|a| a.first()) else {
        return Ok(None);
    };
    let (Some(iid), Some(url)) = (mr.get("iid").and_then(Value::as_u64), web_url(mr)) else {
        return Ok(None);
    };
    let draft = mr.get("draft").and_then(Value::as_bool) == Some(true)
        || mr.get("work_in_progress").and_then(Value::as_bool) == Some(true);
    let state = match mr.get("state").and_then(Value::as_str) {
        Some("opened") if draft => PrState::Draft,
        Some("opened") => PrState::Open,
        Some("merged") => PrState::Merged,
        Some("closed" | "locked") => PrState::Closed,
        _ => return Ok(None),
    };
    let ci = left()
        .and_then(|l| http.get(account, secret, &format!("{base}/{iid}"), l).ok())
        .and_then(|one| {
            one.get("head_pipeline")?
                .get("status")?
                .as_str()
                .and_then(pipeline_ci)
        });
    Ok(Some(PrChip {
        number: iid,
        title: mr
            .get("title")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_owned(),
        url,
        state,
        ci,
        failed: 0,
        gitlab: true,
    }))
}

// ---- MR 만들기 ----

/// GitLab 오류 본문 `{ "message": … }`·`{ "error": … }`의 첫 줄.
fn message(v: &Value) -> String {
    fn first(v: &Value) -> Option<String> {
        match v {
            Value::String(s) => Some(s.clone()),
            Value::Array(a) => a.iter().find_map(first),
            Value::Object(o) => o.iter().find_map(|(k, v)| {
                first(v).map(|m| {
                    if matches!(k.as_str(), "message" | "error" | "base") {
                        m
                    } else {
                        format!("{k} {m}")
                    }
                })
            }),
            _ => None,
        }
    }
    let m = v
        .get("message")
        .or_else(|| v.get("error"))
        .and_then(first)
        .unwrap_or_default();
    m.lines()
        .next()
        .unwrap_or("")
        .chars()
        .take(DETAIL_MAX)
        .collect()
}

/// MR 하나를 만든다. 돌려주는 것은 MR 주소.
pub fn create_mr(
    http: &dyn GitlabHttp,
    account: &Account,
    secret: &Secret,
    project: &str,
    branch: &str,
    req: &PrRequest,
) -> Result<String, ShipError> {
    let (base, title) = check_pr(req)?;
    let title = if req.draft {
        format!("Draft: {title}")
    } else {
        title.to_owned()
    };
    let body = json!({
        "source_branch": branch,
        "target_branch": base,
        "title": title,
        "description": req.body,
    });
    let path = format!("/api/v4/projects/{}/merge_requests", encode(project));
    let (status, v) = match http.post(account, secret, &path, &body) {
        Ok(r) => r,
        Err(CheckError::UnknownResult) => return Err(ShipError::UnknownResult),
        Err(CheckError::Unreachable) => return Err(ShipError::Network),
        Err(e) => return Err(ShipError::Failed(e.code().to_owned())),
    };
    match status {
        200..=299 => web_url(&v).ok_or_else(|| ShipError::Failed(String::new())),
        401 | 403 => Err(ShipError::Auth),
        409 => Err(ShipError::Exists),
        _ => {
            let m = message(&v);
            Err(ShipError::Failed(if m.is_empty() {
                format!("HTTP {status}")
            } else {
                m
            }))
        }
    }
}

#[cfg(test)]
mod tests {
    use std::sync::Mutex;

    use super::*;
    use crate::accounts::tests::account;

    fn gitlab(base: &str) -> Account {
        account(Provider::Gitlab, base, Some("kim"))
    }

    #[test]
    fn project_path_matches_remote_forms() {
        let base = "https://gitlab.corp";
        for (remote, want) in [
            ("https://gitlab.corp/team/app.git", Some("team/app")),
            ("https://kim@gitlab.corp/team/sub/app", Some("team/sub/app")),
            ("HTTPS://GitLab.Corp/team/app/", Some("team/app")),
            ("git@gitlab.corp:team/app.git", Some("team/app")),
            ("ssh://git@gitlab.corp:2222/team/app.git", Some("team/app")),
            ("https://gitlab.corp:8443/team/app.git", None),
            ("https://github.com/team/app.git", None),
            ("git@other:team/app.git", None),
            ("https://gitlab.corp/app.git", None),
            ("https://gitlab.corp/team/../app", None),
            ("C:/repos/app", None),
            ("file:///gitlab.corp/team/app", None),
        ] {
            assert_eq!(project_path(remote, base).as_deref(), want, "{remote}");
        }
    }

    #[test]
    fn project_path_respects_base_prefix_and_port() {
        let base = "https://corp:8443/gitlab";
        assert_eq!(
            project_path("https://corp:8443/gitlab/team/app.git", base).as_deref(),
            Some("team/app")
        );
        assert_eq!(project_path("https://corp:8443/team/app.git", base), None);
        assert_eq!(
            project_path("git@corp:team/app.git", base).as_deref(),
            Some("team/app")
        );
    }

    #[test]
    fn match_account_needs_a_checked_gitlab_account() {
        let mut unchecked = gitlab("https://gitlab.corp");
        unchecked.login = None;
        let jira = account(Provider::Jira, "https://gitlab.corp", Some("kim"));
        let good = gitlab("https://gitlab.corp");
        let list = vec![unchecked, jira, good.clone()];
        let (a, p) = match_account("git@gitlab.corp:g/app.git", &list).unwrap();
        assert_eq!((a.id, p.as_str()), (good.id, "g/app"));
        assert!(match_account("git@else:g/app.git", &list).is_none());
    }

    #[test]
    fn encodes_project_and_branch() {
        assert_eq!(encode("team/sub/app"), "team%2Fsub%2Fapp");
        assert_eq!(encode("feat/한"), "feat%2F%ED%95%9C");
        assert_eq!(encode("a b&c"), "a%20b%26c");
    }

    /// 요청을 적고 정해 둔 답을 차례로 준다.
    #[derive(Default)]
    struct Fake {
        gets: Mutex<Vec<String>>,
        get_answers: Mutex<Vec<Result<Value, CheckError>>>,
        posts: Mutex<Vec<(String, Value)>>,
        post_answer: Mutex<Option<Result<(u16, Value), CheckError>>>,
    }

    impl GitlabHttp for Fake {
        fn get(
            &self,
            _: &Account,
            _: &Secret,
            path: &str,
            _: Duration,
        ) -> Result<Value, CheckError> {
            self.gets.lock().unwrap().push(path.to_owned());
            let mut a = self.get_answers.lock().unwrap();
            if a.is_empty() {
                Err(CheckError::NotFound)
            } else {
                a.remove(0)
            }
        }

        fn post(
            &self,
            _: &Account,
            _: &Secret,
            path: &str,
            body: &Value,
        ) -> Result<(u16, Value), CheckError> {
            self.posts
                .lock()
                .unwrap()
                .push((path.to_owned(), body.clone()));
            self.post_answer.lock().unwrap().take().unwrap()
        }
    }

    fn secret() -> Secret {
        Secret::new("glpat-x".into())
    }

    #[test]
    fn find_mr_reads_list_then_pipeline() {
        let http = Fake::default();
        *http.get_answers.lock().unwrap() = vec![
            Ok(
                json!([{ "iid": 7, "title": "feat: x", "state": "opened", "draft": true,
                         "web_url": "https://gitlab.corp/g/app/-/merge_requests/7" }]),
            ),
            Ok(json!({ "iid": 7, "head_pipeline": { "status": "running" } })),
        ];
        let a = gitlab("https://gitlab.corp");
        let chip = find_mr(&http, &a, &secret(), "g/app", "feat/x")
            .unwrap()
            .unwrap();
        assert_eq!(
            (chip.number, chip.state, chip.ci, chip.gitlab),
            (7, PrState::Draft, Some(Ci::Pending), true)
        );
        let gets = http.gets.lock().unwrap();
        assert_eq!(
            gets[0],
            "/api/v4/projects/g%2Fapp/merge_requests?source_branch=feat%2Fx&state=all&order_by=updated_at&per_page=1"
        );
        assert_eq!(gets[1], "/api/v4/projects/g%2Fapp/merge_requests/7");
    }

    #[test]
    fn find_mr_without_mr_or_pipeline() {
        let http = Fake::default();
        *http.get_answers.lock().unwrap() = vec![Ok(json!([]))];
        let a = gitlab("https://gitlab.corp");
        assert_eq!(find_mr(&http, &a, &secret(), "g/app", "b").unwrap(), None);
        assert_eq!(http.gets.lock().unwrap().len(), 1);

        let http = Fake::default();
        *http.get_answers.lock().unwrap() = vec![
            Ok(
                json!([{ "iid": 3, "state": "merged", "web_url": "https://gitlab.corp/g/app/-/merge_requests/3" }]),
            ),
            Err(CheckError::Unreachable),
        ];
        let chip = find_mr(&http, &a, &secret(), "g/app", "b")
            .unwrap()
            .unwrap();
        assert_eq!((chip.state, chip.ci), (PrState::Merged, None));

        let http = Fake::default();
        *http.get_answers.lock().unwrap() = vec![Err(CheckError::Unauthorized)];
        assert_eq!(
            find_mr(&http, &a, &secret(), "g/app", "b"),
            Err(CheckError::Unauthorized)
        );
    }

    fn req<'a>(draft: bool) -> PrRequest<'a> {
        PrRequest {
            base: "origin/develop",
            title: " feat: x ",
            body: "body",
            draft,
        }
    }

    #[test]
    fn create_mr_sends_once_and_returns_url() {
        let http = Fake::default();
        *http.post_answer.lock().unwrap() = Some(Ok((
            201,
            json!({ "web_url": "https://gitlab.corp/g/app/-/merge_requests/9" }),
        )));
        let a = gitlab("https://gitlab.corp");
        let url = create_mr(&http, &a, &secret(), "g/app", "feat/x", &req(true)).unwrap();
        assert_eq!(url, "https://gitlab.corp/g/app/-/merge_requests/9");
        let posts = http.posts.lock().unwrap();
        assert_eq!(posts.len(), 1);
        assert_eq!(posts[0].0, "/api/v4/projects/g%2Fapp/merge_requests");
        assert_eq!(
            posts[0].1,
            json!({ "source_branch": "feat/x", "target_branch": "develop",
                    "title": "Draft: feat: x", "description": "body" })
        );
    }

    #[test]
    fn create_mr_maps_errors() {
        let a = gitlab("https://gitlab.corp");
        for (answer, want) in [
            (
                Ok((
                    409,
                    json!({ "message": ["Another open merge request already exists"] }),
                )),
                "exists",
            ),
            (Ok((401, json!({ "message": "401 Unauthorized" }))), "auth"),
            (Err(CheckError::UnknownResult), "unknown_result"),
            (Err(CheckError::Unreachable), "network"),
            (
                Ok((
                    422,
                    json!({ "message": { "target_branch": ["is invalid"] } }),
                )),
                "failed",
            ),
        ] {
            let http = Fake::default();
            *http.post_answer.lock().unwrap() = Some(answer);
            let e = create_mr(&http, &a, &secret(), "g/app", "b", &req(false)).unwrap_err();
            assert_eq!(e.code(), want);
            if want == "failed" {
                assert_eq!(e.detail(), Some("target_branch is invalid"));
            }
        }
        let http = Fake::default();
        let bad = PrRequest {
            base: "-x",
            ..req(false)
        };
        assert_eq!(
            create_mr(&http, &a, &secret(), "g/app", "b", &bad)
                .unwrap_err()
                .code(),
            "invalid"
        );
        assert!(http.posts.lock().unwrap().is_empty());
    }

    /// 요청 하나를 받아 적고 `status`·`body`로 답하는 가짜 서버.
    fn serve(
        status: &'static str,
        body: &'static str,
    ) -> (String, std::sync::mpsc::Receiver<String>) {
        use std::io::Write;
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let base = format!("http://{}/gitlab", listener.local_addr().unwrap());
        let (tx, rx) = std::sync::mpsc::channel();
        std::thread::spawn(move || {
            let (mut s, _) = listener.accept().unwrap();
            let _ = tx.send(crate::jira::client::tests::read_request(&mut s));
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

    #[test]
    fn ureq_sends_private_token_under_base_path() {
        let (base, rx) = serve("200 OK", "[]");
        let mut a = gitlab(&base);
        a.allow_insecure = true;
        let v = UreqGitlab
            .get(
                &a,
                &secret(),
                "/api/v4/projects/g%2Fapp/merge_requests",
                Duration::from_secs(3),
            )
            .unwrap();
        assert_eq!(v, json!([]));
        let req = rx.recv().unwrap();
        assert!(
            req.starts_with("GET /gitlab/api/v4/projects/g%2Fapp/merge_requests "),
            "{req}"
        );
        assert!(
            req.to_ascii_lowercase().contains("private-token: glpat-x"),
            "{req}"
        );

        let (base, rx) = serve("409 Conflict", r#"{"message":["exists"]}"#);
        let mut a = gitlab(&base);
        a.allow_insecure = true;
        let (status, v) = UreqGitlab
            .post(
                &a,
                &secret(),
                "/api/v4/projects/1/merge_requests",
                &json!({"title": "t"}),
            )
            .unwrap();
        assert_eq!((status, v), (409, json!({"message": ["exists"]})));
        assert!(rx.recv().unwrap().ends_with(r#"{"title":"t"}"#));

        let mut plain = gitlab("http://x");
        plain.allow_insecure = false;
        assert_eq!(
            UreqGitlab.get(&plain, &secret(), "/api/v4/user", Duration::from_secs(1)),
            Err(CheckError::Insecure)
        );
    }
}
