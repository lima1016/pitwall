//! GitLab: 등록된 `base_url`과 토큰(`PRIVATE-TOKEN`)으로만 묻는다 (DESIGN.md 7.3, M6.5-3 "요청").
//! 엔드포인트와 필드는 docs.gitlab.com/api/merge_requests·jobs·pipelines·rest 기준.
//! 초안 MR은 API 파라미터가 아니라 제목 앞 `Draft: `(docs.gitlab.com/user/project/merge_requests/drafts).

use serde_json::{Value, json};

use super::{Bucket, Checks, ForgeError, Job, Pr, PrState, first_line, log_tail};
use crate::accounts::Secret;
use crate::accounts::probe::{MAX_BODY, agent};

/// 로그는 1 MiB까지 받아 끝만 남긴다.
const MAX_TRACE: u64 = 1024 * 1024;

/// 한 저장소에 대한 요청 묶음. 토큰은 요청마다 헤더에만 쓴다.
pub struct GitLab<'a> {
    base: &'a str,
    token: &'a Secret,
    /// URL 인코딩한 `group/sub/project`.
    project: String,
}

impl<'a> GitLab<'a> {
    /// `base`는 [`crate::accounts::normalize_base_url`]을 거친 주소, `path`는 `origin` 경로.
    pub fn new(base: &'a str, token: &'a Secret, path: &str) -> Self {
        GitLab {
            base,
            token,
            project: encode(path),
        }
    }

    fn url(&self, rest: &str) -> String {
        format!("{}/api/v4/projects/{}{rest}", self.base, self.project)
    }

    fn get(&self, rest: &str, limit: u64) -> Result<String, ForgeError> {
        let mut resp = agent()
            .get(&self.url(rest))
            .header("PRIVATE-TOKEN", self.token.expose())
            .call()
            .map_err(transport)?;
        status(resp.status().as_u16(), None)?;
        resp.body_mut()
            .with_config()
            .limit(limit)
            .read_to_string()
            .map_err(transport)
    }

    fn get_json(&self, rest: &str) -> Result<Value, ForgeError> {
        let text = self.get(rest, MAX_BODY)?;
        serde_json::from_str(&text).map_err(|_| ForgeError::Other("invalid response".into()))
    }

    /// 브랜치의 MR (닫힌·합쳐진 것 포함, 가장 최근 하나).
    pub fn find_mr(&self, branch: &str) -> Result<Option<Pr>, ForgeError> {
        let v = self.get_json(&format!(
            "/merge_requests?source_branch={}&state=all&per_page=1",
            encode(branch)
        ))?;
        Ok(v.as_array().and_then(|a| a.first()).and_then(parse_mr))
    }

    /// MR 만들기. 한 번만 보낸다. 초안이면 제목 앞에 `Draft: `.
    pub fn create_mr(
        &self,
        source: &str,
        target: &str,
        title: &str,
        description: &str,
        draft: bool,
    ) -> Result<Pr, ForgeError> {
        let title = if draft {
            format!("Draft: {title}")
        } else {
            title.to_owned()
        };
        let body = json!({
            "source_branch": source,
            "target_branch": target,
            "title": title,
            "description": description,
        });
        let mut resp = agent()
            .post(&self.url("/merge_requests"))
            .header("PRIVATE-TOKEN", self.token.expose())
            .header("Content-Type", "application/json")
            .send(body.to_string())
            .map_err(transport)?;
        let code = resp.status().as_u16();
        let text = resp
            .body_mut()
            .with_config()
            .limit(MAX_BODY)
            .read_to_string()
            .unwrap_or_default();
        status(code, Some(&text))?;
        serde_json::from_str::<Value>(&text)
            .ok()
            .as_ref()
            .and_then(parse_mr)
            .ok_or_else(|| ForgeError::Other("invalid response".into()))
    }

    /// 브랜치 최근 파이프라인의 job. 파이프라인이 없으면 [`Checks::none`].
    pub fn checks(&self, branch: &str) -> Result<Checks, ForgeError> {
        let v = self.get_json(&format!("/pipelines?ref={}&per_page=1", encode(branch)))?;
        let Some(id) = v
            .as_array()
            .and_then(|a| a.first())
            .and_then(|p| p.get("id"))
            .and_then(Value::as_u64)
        else {
            return Ok(Checks::none());
        };
        let jobs = self.get_json(&format!("/pipelines/{id}/jobs?per_page=100"))?;
        Ok(parse_jobs(&jobs))
    }

    /// job 로그 끝. `job`은 숫자 id만 받는다.
    pub fn job_log(&self, job: &str) -> Result<String, ForgeError> {
        if job.is_empty() || !job.chars().all(|c| c.is_ascii_digit()) {
            return Err(ForgeError::NotFound);
        }
        let text = self.get(&format!("/jobs/{job}/trace"), MAX_TRACE)?;
        Ok(log_tail(&text))
    }
}

fn status(code: u16, body: Option<&str>) -> Result<(), ForgeError> {
    match code {
        200..=299 => Ok(()),
        300..=399 => Err(ForgeError::Redirect),
        401 | 403 => Err(ForgeError::Unauthorized),
        404 => Err(ForgeError::NotFound),
        _ => Err(ForgeError::Other(
            body.and_then(error_message)
                .unwrap_or_else(|| format!("HTTP {code}")),
        )),
    }
}

/// GitLab 오류 본문의 `message`(문자열 또는 목록) 첫 줄.
fn error_message(body: &str) -> Option<String> {
    let v: Value = serde_json::from_str(body).ok()?;
    let m = v.get("message")?;
    let text = match m {
        Value::String(s) => s.clone(),
        Value::Array(a) => a
            .iter()
            .filter_map(Value::as_str)
            .collect::<Vec<_>>()
            .join(", "),
        other => other.to_string(),
    };
    Some(first_line(&text)).filter(|s| !s.is_empty())
}

fn transport(e: ureq::Error) -> ForgeError {
    match e {
        ureq::Error::Timeout(_) => ForgeError::Timeout,
        ureq::Error::Io(_) | ureq::Error::ConnectionFailed | ureq::Error::HostNotFound => {
            ForgeError::Unreachable
        }
        ureq::Error::Tls(_) | ureq::Error::NativeTls(_) => ForgeError::Tls,
        ureq::Error::TooManyRedirects | ureq::Error::RedirectFailed => ForgeError::Redirect,
        _ => ForgeError::Other("request failed".into()),
    }
}

/// 경로 한 조각 인코딩(`/`도 `%2F`로, docs.gitlab.com/api/rest "Namespaced paths").
fn encode(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.' | b'~') {
            out.push(b as char);
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

pub(crate) fn parse_mr(m: &Value) -> Option<Pr> {
    Some(Pr {
        number: m.get("iid")?.as_u64()?,
        title: m
            .get("title")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_owned(),
        state: match m.get("state").and_then(Value::as_str)? {
            "opened" => PrState::Open,
            "merged" => PrState::Merged,
            _ => PrState::Closed,
        },
        draft: m
            .get("draft")
            .or_else(|| m.get("work_in_progress"))
            .and_then(Value::as_bool)
            .unwrap_or(false),
        url: m
            .get("web_url")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_owned(),
    })
}

pub(crate) fn parse_jobs(v: &Value) -> Checks {
    let jobs = v
        .as_array()
        .map(|a| {
            a.iter()
                .filter_map(|j| {
                    let id = j.get("id")?.as_u64()?.to_string();
                    let bucket = match j.get("status").and_then(Value::as_str).unwrap_or("") {
                        "success" => Bucket::Pass,
                        "failed" => Bucket::Fail,
                        "canceled" | "canceling" => Bucket::Cancel,
                        "skipped" | "manual" => Bucket::Skipping,
                        _ => Bucket::Pending,
                    };
                    Some(Job {
                        has_log: bucket == Bucket::Fail,
                        name: j
                            .get("name")
                            .and_then(Value::as_str)
                            .unwrap_or("")
                            .to_owned(),
                        url: j.get("web_url").and_then(Value::as_str).map(str::to_owned),
                        id,
                        bucket,
                    })
                })
                .collect()
        })
        .unwrap_or_default();
    Checks::from_jobs(jobs)
}

#[cfg(test)]
mod tests {
    use std::io::{Read, Write};
    use std::net::TcpListener;
    use std::sync::mpsc;

    use super::*;
    use crate::forge::ChecksState;

    /// 요청마다 `(경로 앞부분, 상태, 본문)` 중 맞는 것으로 답하는 가짜 GitLab. 받은 요청 줄·본문을 보낸다.
    fn fake(
        routes: Vec<(&'static str, u16, String)>,
    ) -> (String, mpsc::Receiver<(String, String)>) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        let (tx, rx) = mpsc::channel();
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut s) = stream else { return };
                let mut buf = Vec::new();
                let mut chunk = [0u8; 4096];
                loop {
                    let n = s.read(&mut chunk).unwrap_or(0);
                    if n == 0 {
                        break;
                    }
                    buf.extend_from_slice(&chunk[..n]);
                    let text = String::from_utf8_lossy(&buf);
                    if let Some(end) = text.find("\r\n\r\n") {
                        let len = text
                            .lines()
                            .find_map(|l| {
                                l.to_ascii_lowercase()
                                    .strip_prefix("content-length:")
                                    .map(|v| v.trim().parse::<usize>().unwrap_or(0))
                            })
                            .unwrap_or(0);
                        if buf.len() >= end + 4 + len {
                            break;
                        }
                    }
                }
                let text = String::from_utf8_lossy(&buf).into_owned();
                let line = text.lines().next().unwrap_or("").to_owned();
                let body = text
                    .split_once("\r\n\r\n")
                    .map(|(_, b)| b.to_owned())
                    .unwrap_or_default();
                let path = line.split(' ').nth(1).unwrap_or("").to_owned();
                let _ = tx.send((line, body));
                let (code, out) = routes
                    .iter()
                    .find(|(p, _, _)| path.starts_with(p))
                    .map(|(_, c, b)| (*c, b.clone()))
                    .unwrap_or((404, "{}".into()));
                let _ = s.write_all(
                    format!("HTTP/1.1 {code} X\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{out}", out.len())
                        .as_bytes(),
                );
            }
        });
        (base, rx)
    }

    const P: &str = "/api/v4/projects/group%2Fsub%2Fapp";

    #[test]
    fn find_and_create_mr() {
        let mr = r#"{"iid":7,"title":"Draft: 로그인","state":"opened","draft":true,"web_url":"https://gl/x/-/merge_requests/7"}"#;
        let (base, rx) = fake(vec![
            (
                "/api/v4/projects/group%2Fsub%2Fapp/merge_requests?",
                200,
                format!("[{mr}]"),
            ),
            (
                "/api/v4/projects/group%2Fsub%2Fapp/merge_requests",
                201,
                mr.to_owned(),
            ),
        ]);
        let token = Secret::new("tok".into());
        let gl = GitLab::new(&base, &token, "group/sub/app");
        let pr = gl.find_mr("issue-142/login").unwrap().unwrap();
        assert_eq!((pr.number, pr.state, pr.draft), (7, PrState::Open, true));
        let (line, _) = rx.recv().unwrap();
        assert_eq!(
            line,
            format!(
                "GET {P}/merge_requests?source_branch=issue-142%2Flogin&state=all&per_page=1 HTTP/1.1"
            )
        );

        let pr = gl
            .create_mr("issue-142", "main", "로그인", "Closes #142", true)
            .unwrap();
        assert_eq!(pr.number, 7);
        let (line, body) = rx.recv().unwrap();
        assert!(line.starts_with(&format!("POST {P}/merge_requests ")));
        let sent: Value = serde_json::from_str(&body).unwrap();
        assert_eq!(sent["title"], "Draft: 로그인");
        assert_eq!(sent["target_branch"], "main");
        assert_eq!(sent["description"], "Closes #142");
    }

    #[test]
    fn errors_map_and_never_contain_the_token() {
        let (base, _rx) = fake(vec![
            ("/api/v4/projects/a%2Fb/merge_requests?", 401, "{}".into()),
            ("/api/v4/projects/a%2Fb/merge_requests", 409, r#"{"message":["Another open merge request already exists for this source branch: !7"]}"#.into()),
        ]);
        let token = Secret::new("secret-token".into());
        let gl = GitLab::new(&base, &token, "a/b");
        assert_eq!(gl.find_mr("x"), Err(ForgeError::Unauthorized));
        let e = gl.create_mr("x", "main", "t", "", false).unwrap_err();
        assert!(matches!(&e, ForgeError::Other(m) if m.contains("already exists")));
        assert!(!format!("{e:?}{e}").contains("secret-token"));
    }

    #[test]
    fn checks_from_latest_pipeline_or_none() {
        let jobs = r#"[
          {"id":31,"name":"lint","status":"success","duration":4.2,"web_url":"https://gl/j/31"},
          {"id":32,"name":"test","status":"failed","duration":61.0,"web_url":"https://gl/j/32"},
          {"id":33,"name":"deploy","status":"manual","web_url":"https://gl/j/33"}
        ]"#;
        let (base, _rx) = fake(vec![
            (
                "/api/v4/projects/a%2Fb/pipelines?ref=ci",
                200,
                r#"[{"id":900,"status":"failed"}]"#.into(),
            ),
            (
                "/api/v4/projects/a%2Fb/pipelines/900/jobs",
                200,
                jobs.into(),
            ),
            (
                "/api/v4/projects/a%2Fb/pipelines?ref=noci",
                200,
                "[]".into(),
            ),
            (
                "/api/v4/projects/a%2Fb/jobs/32/trace",
                200,
                "a\n\u{1b}[31mFAILED\u{1b}[0m".into(),
            ),
        ]);
        let token = Secret::new("t".into());
        let gl = GitLab::new(&base, &token, "a/b");
        let c = gl.checks("ci").unwrap();
        assert_eq!(c.state, ChecksState::Fail);
        assert_eq!((c.jobs[0].id.as_str(), c.jobs[0].has_log), ("32", true));
        assert_eq!(
            c.jobs.iter().find(|j| j.name == "deploy").unwrap().bucket,
            Bucket::Skipping
        );
        assert_eq!(gl.checks("noci").unwrap(), Checks::none());
        assert_eq!(gl.job_log("32").unwrap(), "a\nFAILED");
        assert_eq!(gl.job_log("../x"), Err(ForgeError::NotFound));
    }
}
