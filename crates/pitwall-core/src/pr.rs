//! 크게 보기의 PR·CI 칩 (DESIGN.md M6.5-3). 읽기만: `origin`이 github.com일 때 `gh pr list` 한 번.

use std::path::Path;
use std::time::Duration;

use serde::Serialize;
use serde_json::Value;

/// `gh pr list` 제한 시간 (7.3 전체 10초).
pub const GH_PR_TIMEOUT: Duration = Duration::from_secs(10);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum PrState {
    Open,
    Draft,
    Merged,
    Closed,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Ci {
    Pending,
    Pass,
    Fail,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct PrChip {
    pub number: u64,
    pub title: String,
    pub url: String,
    pub state: PrState,
    /// 체크가 없으면 None.
    pub ci: Option<Ci>,
    /// 실패한 체크 수. GitLab은 세지 않아 0.
    pub failed: u32,
    /// GitLab MR(`!번호`, 파이프라인 주소가 다르다).
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub gitlab: bool,
}

/// `gh pr list` 실행. 없거나 실패하면 None.
pub trait GhPr: Send + Sync {
    fn pr_list(&self, dir: &Path, branch: &str) -> Option<String>;
}

/// PATH의 `gh`.
pub struct SystemGhPr;

impl GhPr for SystemGhPr {
    fn pr_list(&self, dir: &Path, branch: &str) -> Option<String> {
        let gh = crate::pty::find_program("gh")?;
        let mut cmd = crate::process::command(gh);
        cmd.current_dir(dir).args([
            "pr",
            "list",
            &format!("--head={branch}"),
            "--state=all",
            "--limit=1",
            "--json=number,title,state,isDraft,url,statusCheckRollup",
        ]);
        let out = crate::process::output_with_timeout(&mut cmd, GH_PR_TIMEOUT).ok()?;
        out.status
            .success()
            .then(|| String::from_utf8_lossy(&out.stdout).into_owned())
    }
}

/// 그 worktree 브랜치의 PR. `origin`이 github.com이 아니면 `gh`를 부르지 않는다.
pub fn lookup(gh: &dyn GhPr, dir: &Path, branch: &str) -> Option<PrChip> {
    let remote = crate::git::origin_url(dir)?;
    if !is_github_com(&remote) {
        return None;
    }
    parse_pr_list(&gh.pr_list(dir, branch)?)
}

/// `https://github.com/…`, `git@github.com:…`, `ssh://git@github.com/…`.
pub fn is_github_com(remote: &str) -> bool {
    let rest = remote.trim();
    let rest = rest.split_once("://").map_or(rest, |(_, r)| r);
    let host = rest.split(['/', ':']).next().unwrap_or("");
    let host = host.rsplit_once('@').map_or(host, |(_, h)| h);
    host.eq_ignore_ascii_case("github.com")
}

/// `gh pr list --json …` 출력 → 칩. PR이 없거나 모양이 다르면 None.
pub fn parse_pr_list(json: &str) -> Option<PrChip> {
    let v: Value = serde_json::from_str(json).ok()?;
    let pr = v.as_array()?.first()?;
    let url = pr.get("url")?.as_str()?;
    if !url.starts_with("https://") {
        return None;
    }
    let draft = pr.get("isDraft").and_then(Value::as_bool) == Some(true);
    let state = match pr.get("state")?.as_str()? {
        "OPEN" if draft => PrState::Draft,
        "OPEN" => PrState::Open,
        "MERGED" => PrState::Merged,
        "CLOSED" => PrState::Closed,
        _ => return None,
    };
    let (mut pass, mut pending, mut failed) = (0u32, 0u32, 0u32);
    for c in pr
        .get("statusCheckRollup")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
    {
        match check(c) {
            Some(Ci::Pass) => pass += 1,
            Some(Ci::Pending) => pending += 1,
            Some(Ci::Fail) => failed += 1,
            None => {}
        }
    }
    let ci = if failed > 0 {
        Some(Ci::Fail)
    } else if pending > 0 {
        Some(Ci::Pending)
    } else if pass > 0 {
        Some(Ci::Pass)
    } else {
        None
    };
    Some(PrChip {
        number: pr.get("number")?.as_u64()?,
        title: pr
            .get("title")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_owned(),
        url: url.to_owned(),
        state,
        ci,
        failed,
        gitlab: false,
    })
}

/// 체크 하나. 취소·오래됨은 세지 않는다.
fn check(c: &Value) -> Option<Ci> {
    let s = |k: &str| c.get(k).and_then(Value::as_str).unwrap_or("");
    if c.get("__typename").and_then(Value::as_str) == Some("CheckRun") {
        if s("status") != "COMPLETED" {
            return Some(Ci::Pending);
        }
        return match s("conclusion") {
            "SUCCESS" | "NEUTRAL" | "SKIPPED" => Some(Ci::Pass),
            "FAILURE" | "TIMED_OUT" | "ACTION_REQUIRED" | "STARTUP_FAILURE" => Some(Ci::Fail),
            _ => None,
        };
    }
    match s("state") {
        "SUCCESS" => Some(Ci::Pass),
        "FAILURE" | "ERROR" => Some(Ci::Fail),
        "PENDING" | "EXPECTED" => Some(Ci::Pending),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};

    fn run(c: &CheckSpec) -> String {
        match c {
            CheckSpec::Run(status, conclusion) => format!(
                r#"{{"__typename":"CheckRun","status":"{status}","conclusion":"{conclusion}"}}"#
            ),
            CheckSpec::Ctx(state) => {
                format!(r#"{{"__typename":"StatusContext","state":"{state}"}}"#)
            }
        }
    }

    enum CheckSpec {
        Run(&'static str, &'static str),
        Ctx(&'static str),
    }

    fn pr(state: &str, draft: bool, checks: &[CheckSpec]) -> String {
        let checks: Vec<String> = checks.iter().map(run).collect();
        format!(
            r#"[{{"number":208,"title":"t","state":"{state}","isDraft":{draft},"url":"https://github.com/o/r/pull/208","statusCheckRollup":[{}]}}]"#,
            checks.join(",")
        )
    }

    #[test]
    fn github_com_remotes_only() {
        for r in [
            "https://github.com/o/r.git",
            "git@github.com:o/r.git",
            "ssh://git@github.com/o/r",
            "https://x-token@GitHub.com/o/r",
        ] {
            assert!(is_github_com(r), "{r}");
        }
        for r in [
            "https://gitlab.com/o/r",
            "git@github.example.com:o/r",
            "https://notgithub.com/o/r",
            "C:/repos/r",
        ] {
            assert!(!is_github_com(r), "{r}");
        }
    }

    #[test]
    fn no_pr_or_bad_output_is_none() {
        assert_eq!(parse_pr_list("[]"), None);
        assert_eq!(parse_pr_list("not json"), None);
        assert_eq!(
            parse_pr_list(r#"[{"number":1,"state":"OPEN","url":"javascript:x"}]"#),
            None
        );
    }

    #[test]
    fn states() {
        let st = |s, d| parse_pr_list(&pr(s, d, &[])).unwrap().state;
        assert_eq!(st("OPEN", false), PrState::Open);
        assert_eq!(st("OPEN", true), PrState::Draft);
        assert_eq!(st("MERGED", false), PrState::Merged);
        assert_eq!(st("CLOSED", false), PrState::Closed);
        let c = parse_pr_list(&pr("OPEN", false, &[])).unwrap();
        assert_eq!((c.number, c.ci, c.failed), (208, None, 0));
        assert_eq!(c.url, "https://github.com/o/r/pull/208");
    }

    #[test]
    fn ci_fail_beats_pending_beats_pass() {
        use CheckSpec::*;
        let ci = |checks: &[CheckSpec]| {
            let c = parse_pr_list(&pr("OPEN", false, checks)).unwrap();
            (c.ci, c.failed)
        };
        assert_eq!(
            ci(&[Run("COMPLETED", "SUCCESS"), Ctx("SUCCESS")]),
            (Some(Ci::Pass), 0)
        );
        assert_eq!(
            ci(&[Run("COMPLETED", "SUCCESS"), Run("IN_PROGRESS", "")]),
            (Some(Ci::Pending), 0)
        );
        assert_eq!(
            ci(&[
                Run("COMPLETED", "FAILURE"),
                Run("IN_PROGRESS", ""),
                Ctx("ERROR")
            ]),
            (Some(Ci::Fail), 2)
        );
        // 취소만 있으면 체크 없음과 같다.
        assert_eq!(ci(&[Run("COMPLETED", "CANCELLED")]), (None, 0));
        assert_eq!(ci(&[Ctx("PENDING")]), (Some(Ci::Pending), 0));
    }

    struct FakeGh {
        calls: AtomicUsize,
        out: String,
    }

    impl GhPr for FakeGh {
        fn pr_list(&self, _dir: &Path, branch: &str) -> Option<String> {
            assert_eq!(branch, "feat/x");
            self.calls.fetch_add(1, Ordering::SeqCst);
            Some(self.out.clone())
        }
    }

    fn repo(origin: Option<&str>) -> tempfile::TempDir {
        let dir = tempfile::tempdir().unwrap();
        let git = |args: &[&str]| {
            let ok = std::process::Command::new("git")
                .arg("-C")
                .arg(dir.path())
                .args(args)
                .output()
                .unwrap()
                .status
                .success();
            assert!(ok, "git {args:?}");
        };
        git(&["init", "-q"]);
        if let Some(url) = origin {
            git(&["remote", "add", "origin", url]);
        }
        dir
    }

    #[test]
    fn lookup_asks_gh_only_for_github_origin() {
        let gh = FakeGh {
            calls: AtomicUsize::new(0),
            out: pr("OPEN", false, &[]),
        };
        for origin in [None, Some("https://gitlab.com/o/r.git")] {
            let dir = repo(origin);
            assert_eq!(lookup(&gh, dir.path(), "feat/x"), None);
        }
        assert_eq!(
            gh.calls.load(Ordering::SeqCst),
            0,
            "github.com이 아니면 0번"
        );

        let dir = repo(Some("git@github.com:o/r.git"));
        assert_eq!(lookup(&gh, dir.path(), "feat/x").unwrap().number, 208);
        assert_eq!(gh.calls.load(Ordering::SeqCst), 1);
    }
}
