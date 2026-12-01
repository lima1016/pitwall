//! GitHub 연결 = 이미 로그인된 `gh` (DESIGN.md 7.3). pitwall은 GitHub 토큰을 갖지 않는다.

use std::io::Read;
use std::process::Stdio;
use std::time::{Duration, Instant};

use serde::Serialize;
use serde_json::Value;

/// `gh` 실행 제한 시간.
pub const GH_TIMEOUT: Duration = Duration::from_secs(5);

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct GhHost {
    pub host: String,
    pub login: String,
    /// `gh`가 이 호스트 로그인을 정상으로 본다.
    pub ok: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum GhStatus {
    NotInstalled,
    LoggedOut,
    Hosts(Vec<GhHost>),
}

/// `gh auth status --json hosts --active` 실행 결과.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum GhRun {
    NotInstalled,
    /// 실행 실패·시간 초과.
    Failed,
    Output(String),
}

pub trait GhRunner: Send + Sync {
    fn auth_status(&self) -> GhRun;
}

/// PATH의 `gh`를 실행한다.
pub struct SystemGh;

impl GhRunner for SystemGh {
    fn auth_status(&self) -> GhRun {
        let Some(gh) = crate::pty::find_program("gh") else {
            return GhRun::NotInstalled;
        };
        // 토큰을 출력하는 `--show-token`은 절대 넣지 않는다.
        let child = crate::process::command(gh)
            .args(["auth", "status", "--json", "hosts", "--active"])
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn();
        let Ok(mut child) = child else {
            return GhRun::Failed;
        };
        // 출력은 따로 읽는다: 파이프가 차서 gh가 막히지 않게, 그리고 읽기도 제한 시간 안에 끝나게.
        let (tx, rx) = std::sync::mpsc::channel();
        if let Some(stdout) = child.stdout.take() {
            std::thread::spawn(move || {
                let mut out = String::new();
                let ok = stdout.take(256 * 1024).read_to_string(&mut out).is_ok();
                let _ = tx.send(ok.then_some(out));
            });
        }
        let started = Instant::now();
        loop {
            match child.try_wait() {
                Ok(Some(_)) => break,
                Ok(None) if started.elapsed() < GH_TIMEOUT => {
                    std::thread::sleep(Duration::from_millis(20))
                }
                _ => {
                    let _ = child.kill();
                    let _ = child.wait();
                    return GhRun::Failed;
                }
            }
        }
        let left = GH_TIMEOUT
            .saturating_sub(started.elapsed())
            .max(Duration::from_millis(200));
        match rx.recv_timeout(left) {
            Ok(Some(out)) => GhRun::Output(out),
            _ => GhRun::Failed,
        }
    }
}

/// `gh` 출력 → 상태. 출력이 이상하면 로그인 안 됨으로 본다.
pub fn github_status(runner: &dyn GhRunner) -> GhStatus {
    let out = match runner.auth_status() {
        GhRun::NotInstalled => return GhStatus::NotInstalled,
        GhRun::Output(out) => out,
        GhRun::Failed => return GhStatus::LoggedOut,
    };
    let Ok(json) = serde_json::from_str::<Value>(&out) else {
        return GhStatus::LoggedOut;
    };
    let mut hosts = Vec::new();
    if let Some(map) = json.get("hosts").and_then(Value::as_object) {
        for (host, entries) in map {
            for e in entries.as_array().into_iter().flatten() {
                let Some(login) = e.get("login").and_then(Value::as_str) else {
                    continue;
                };
                hosts.push(GhHost {
                    host: host.clone(),
                    login: login.to_owned(),
                    ok: e.get("state").and_then(Value::as_str) == Some("success"),
                });
            }
        }
    }
    if hosts.is_empty() {
        GhStatus::LoggedOut
    } else {
        GhStatus::Hosts(hosts)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Fake(Option<Option<&'static str>>);
    impl GhRunner for Fake {
        fn auth_status(&self) -> GhRun {
            match self.0 {
                None => GhRun::Failed,
                Some(None) => GhRun::NotInstalled,
                Some(Some(o)) => GhRun::Output(o.to_owned()),
            }
        }
    }

    #[test]
    fn no_gh_is_not_installed() {
        assert_eq!(github_status(&Fake(Some(None))), GhStatus::NotInstalled);
    }

    #[test]
    fn empty_hosts_is_logged_out() {
        assert_eq!(
            github_status(&Fake(Some(Some(r#"{"hosts":{}}"#)))),
            GhStatus::LoggedOut
        );
        assert_eq!(github_status(&Fake(None)), GhStatus::LoggedOut);
    }

    #[test]
    fn garbage_output_is_logged_out() {
        assert_eq!(
            github_status(&Fake(Some(Some("not json")))),
            GhStatus::LoggedOut
        );
    }

    #[test]
    fn parses_hosts_and_logins() {
        let out = r#"{"hosts":{
            "github.com":[{"state":"success","active":true,"host":"github.com","login":"octo"}],
            "ghe.corp":[{"state":"error","active":true,"host":"ghe.corp","login":"kim"}]
        }}"#;
        let GhStatus::Hosts(mut hosts) = github_status(&Fake(Some(Some(out)))) else {
            panic!("hosts");
        };
        hosts.sort_by(|a, b| a.host.cmp(&b.host));
        assert_eq!(
            hosts,
            vec![
                GhHost {
                    host: "ghe.corp".into(),
                    login: "kim".into(),
                    ok: false
                },
                GhHost {
                    host: "github.com".into(),
                    login: "octo".into(),
                    ok: true
                },
            ]
        );
    }
}
