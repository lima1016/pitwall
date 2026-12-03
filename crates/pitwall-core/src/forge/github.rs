//! GitHub: 이미 로그인된 `gh`로만 묻는다 (DESIGN.md 7.3, M6.5-3 "요청"). pitwall은 토큰을 갖지 않는다.
//! 명령과 JSON 필드는 `gh` 2.104.0 매뉴얼(`gh pr list/create/checks --help`, `gh run view --help`) 기준.

use std::path::Path;
use std::time::Duration;

use serde_json::Value;

use super::{
    Bucket, Checks, ForgeError, Job, Pr, PrState, RunError, RunOut, first_line, log_tail, run,
};

/// 조회 제한 시간. 만들기·로그는 [`WRITE_TIMEOUT`].
pub const READ_TIMEOUT: Duration = Duration::from_secs(10);
pub const WRITE_TIMEOUT: Duration = Duration::from_secs(30);

/// `gh` 실행. 테스트에서 바꿔 끼운다.
pub trait GhCli: Send + Sync {
    /// `dir`에서 `gh <args>`를 실행한다. `stdin`이 있으면 넣는다.
    fn run(
        &self,
        dir: &Path,
        args: &[&str],
        stdin: Option<&str>,
        timeout: Duration,
    ) -> Result<RunOut, ForgeError>;
}

/// PATH의 `gh`.
pub struct SystemGhCli;

impl GhCli for SystemGhCli {
    fn run(
        &self,
        dir: &Path,
        args: &[&str],
        stdin: Option<&str>,
        timeout: Duration,
    ) -> Result<RunOut, ForgeError> {
        let gh = crate::pty::find_program("gh").ok_or(ForgeError::NotInstalled)?;
        let mut cmd = crate::process::command(gh);
        // 대화형 질문·색·페이저를 끈다.
        cmd.current_dir(dir)
            .args(args)
            .env("GH_PROMPT_DISABLED", "1")
            .env("GH_NO_UPDATE_NOTIFIER", "1")
            .env("NO_COLOR", "1")
            .env("GH_PAGER", "");
        run(cmd, stdin, timeout).map_err(|e| match e {
            RunError::Spawn => ForgeError::NotInstalled,
            RunError::Timeout => ForgeError::Timeout,
        })
    }
}

/// 0이 아닌 종료를 오류로. 4는 로그인 필요(`gh help exit-codes`).
fn fail(out: &RunOut) -> ForgeError {
    match out.code {
        Some(4) => ForgeError::Unauthorized,
        _ => ForgeError::Other(first_line(&out.stderr)),
    }
}

/// 브랜치의 PR (닫힌·합쳐진 것 포함, 가장 최근 하나).
pub fn find_pr(gh: &dyn GhCli, dir: &Path, branch: &str) -> Result<Option<Pr>, ForgeError> {
    let out = gh.run(
        dir,
        &[
            "pr",
            "list",
            &format!("--head={branch}"),
            "--state",
            "all",
            "--limit",
            "1",
            "--json",
            "number,title,state,isDraft,url",
        ],
        None,
        READ_TIMEOUT,
    )?;
    if out.code != Some(0) {
        return Err(fail(&out));
    }
    Ok(parse_pr_list(&out.stdout))
}

pub(crate) fn parse_pr_list(json: &str) -> Option<Pr> {
    let v: Value = serde_json::from_str(json).ok()?;
    let p = v.as_array()?.first()?;
    Some(Pr {
        number: p.get("number")?.as_u64()?,
        title: p
            .get("title")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_owned(),
        state: match p.get("state").and_then(Value::as_str)? {
            "OPEN" => PrState::Open,
            "MERGED" => PrState::Merged,
            _ => PrState::Closed,
        },
        draft: p.get("isDraft").and_then(Value::as_bool).unwrap_or(false),
        url: p
            .get("url")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_owned(),
    })
}

/// PR 만들기. 본문은 stdin으로 넘긴다. 한 번만 실행한다.
pub fn create_pr(
    gh: &dyn GhCli,
    dir: &Path,
    head: &str,
    base: &str,
    title: &str,
    body: &str,
    draft: bool,
) -> Result<(), ForgeError> {
    // 값이 `-`로 시작해도 플래그로 읽히지 않게 `--이름=값`으로 넘긴다.
    let head = format!("--head={head}");
    let base = format!("--base={base}");
    let title = format!("--title={title}");
    let mut args = vec!["pr", "create", &head, &base, &title, "--body-file", "-"];
    if draft {
        args.push("--draft");
    }
    let out = gh.run(dir, &args, Some(body), WRITE_TIMEOUT)?;
    if out.code != Some(0) {
        return Err(fail(&out));
    }
    Ok(())
}

/// PR의 체크. 진행 중이면 종료 코드 8이라 오류가 아니다. 체크가 없으면 [`Checks::none`].
pub fn checks(gh: &dyn GhCli, dir: &Path, number: u64) -> Result<Checks, ForgeError> {
    let n = number.to_string();
    let out = gh.run(
        dir,
        &[
            "pr",
            "checks",
            &n,
            "--json",
            "name,state,bucket,link,workflow",
        ],
        None,
        READ_TIMEOUT,
    )?;
    match out.code {
        Some(0) | Some(8) => Ok(parse_checks(&out.stdout)),
        // 체크가 하나도 없으면 gh가 "no checks reported …"로 끝난다.
        _ if out
            .stderr
            .to_ascii_lowercase()
            .contains("no checks reported") =>
        {
            Ok(Checks::none())
        }
        _ => Err(fail(&out)),
    }
}

pub(crate) fn parse_checks(json: &str) -> Checks {
    let Ok(Value::Array(items)) = serde_json::from_str::<Value>(json) else {
        return Checks::none();
    };
    let jobs = items
        .iter()
        .filter_map(|c| {
            let name = c.get("name").and_then(Value::as_str)?.to_owned();
            let bucket = match c.get("bucket").and_then(Value::as_str).unwrap_or("") {
                "pass" => Bucket::Pass,
                "fail" => Bucket::Fail,
                "skipping" => Bucket::Skipping,
                "cancel" => Bucket::Cancel,
                _ => Bucket::Pending,
            };
            let url = c
                .get("link")
                .and_then(Value::as_str)
                .filter(|l| !l.is_empty())
                .map(str::to_owned);
            let id = url.as_deref().and_then(actions_job_id).unwrap_or_default();
            Some(Job {
                has_log: !id.is_empty() && bucket == Bucket::Fail,
                id,
                name,
                bucket,
                url,
            })
        })
        .collect();
    Checks::from_jobs(jobs)
}

/// GitHub Actions job 주소(`…/actions/runs/<run>/job/<job>`)의 job id. 다른 CI면 None.
pub(crate) fn actions_job_id(link: &str) -> Option<String> {
    let (_, rest) = link.split_once("/actions/runs/")?;
    let (_, job) = rest.split_once("/job/")?;
    let id: String = job.chars().take_while(char::is_ascii_digit).collect();
    (!id.is_empty()).then_some(id)
}

/// 실패한 job 로그 끝. `job`은 숫자 id만 받는다.
pub fn job_log(gh: &dyn GhCli, dir: &Path, job: &str) -> Result<String, ForgeError> {
    if job.is_empty() || !job.chars().all(|c| c.is_ascii_digit()) {
        return Err(ForgeError::NotFound);
    }
    let out = gh.run(
        dir,
        &["run", "view", "--job", job, "--log-failed"],
        None,
        WRITE_TIMEOUT,
    )?;
    if out.code != Some(0) {
        return Err(fail(&out));
    }
    Ok(log_tail(&strip_log_prefix(&out.stdout)))
}

/// `--log-failed` 줄은 `job\t단계\t시각 내용`이다. 앞 두 칸과 시각을 뗀다.
fn strip_log_prefix(raw: &str) -> String {
    raw.lines()
        .map(|line| {
            let text = line.splitn(3, '\t').nth(2).unwrap_or(line);
            match text.split_once(' ') {
                Some((ts, rest))
                    if ts.len() >= 20 && ts.ends_with('Z') && ts.as_bytes()[4] == b'-' =>
                {
                    rest
                }
                _ => text,
            }
        })
        .collect::<Vec<_>>()
        .join("\n")
}

#[cfg(test)]
pub(crate) mod tests {
    use std::sync::Mutex;

    use super::*;

    /// 인자에 따라 정해 둔 출력을 돌려주는 가짜 `gh`. 받은 인자·stdin을 기록한다.
    #[derive(Default)]
    pub(crate) struct FakeGh {
        pub replies: Mutex<Vec<(String, RunOut)>>,
        pub calls: Mutex<Vec<(Vec<String>, Option<String>)>>,
    }

    impl FakeGh {
        /// 인자를 공백으로 이은 문자열이 `prefix`로 시작하면 이 출력.
        pub(crate) fn on(self, prefix: &str, code: i32, stdout: &str, stderr: &str) -> Self {
            self.replies.lock().unwrap().push((
                prefix.to_owned(),
                RunOut {
                    code: Some(code),
                    stdout: stdout.to_owned(),
                    stderr: stderr.to_owned(),
                },
            ));
            self
        }
    }

    impl GhCli for FakeGh {
        fn run(
            &self,
            _dir: &Path,
            args: &[&str],
            stdin: Option<&str>,
            _t: Duration,
        ) -> Result<RunOut, ForgeError> {
            let line = args.join(" ");
            self.calls.lock().unwrap().push((
                args.iter().map(|a| a.to_string()).collect(),
                stdin.map(str::to_owned),
            ));
            self.replies
                .lock()
                .unwrap()
                .iter()
                .find(|(p, _)| line.starts_with(p.as_str()))
                .map(|(_, o)| o.clone())
                .ok_or(ForgeError::NotInstalled)
        }
    }

    fn dir() -> &'static Path {
        Path::new(".")
    }

    #[test]
    fn find_pr_parses_state_and_draft() {
        let gh = FakeGh::default().on(
            "pr list",
            0,
            r#"[{"number":151,"title":"로그인","state":"OPEN","isDraft":true,"url":"https://github.com/a/b/pull/151"}]"#,
            "",
        );
        let pr = find_pr(&gh, dir(), "issue-142").unwrap().unwrap();
        assert_eq!((pr.number, pr.state, pr.draft), (151, PrState::Open, true));
        let args = &gh.calls.lock().unwrap()[0].0;
        assert_eq!(args[..3], ["pr", "list", "--head=issue-142"]);
        assert!(args.contains(&"all".to_owned()));

        let none = FakeGh::default().on("pr list", 0, "[]", "");
        assert_eq!(find_pr(&none, dir(), "x").unwrap(), None);
        let merged = FakeGh::default().on("pr list", 0, r#"[{"number":1,"state":"MERGED"}]"#, "");
        assert_eq!(
            find_pr(&merged, dir(), "x").unwrap().unwrap().state,
            PrState::Merged
        );
        let logged_out = FakeGh::default().on(
            "pr list",
            4,
            "",
            "To get started with GitHub CLI, please run:  gh auth login",
        );
        assert_eq!(
            find_pr(&logged_out, dir(), "x"),
            Err(ForgeError::Unauthorized)
        );
    }

    #[test]
    fn create_pr_sends_body_on_stdin_and_draft_flag() {
        let gh = FakeGh::default().on("pr create", 0, "https://github.com/a/b/pull/9\n", "");
        create_pr(
            &gh,
            dir(),
            "issue-1",
            "develop",
            "제목",
            "Closes #1\n- a",
            true,
        )
        .unwrap();
        let (args, stdin) = gh.calls.lock().unwrap()[0].clone();
        assert_eq!(
            args,
            [
                "pr",
                "create",
                "--head=issue-1",
                "--base=develop",
                "--title=제목",
                "--body-file",
                "-",
                "--draft"
            ]
        );
        assert_eq!(stdin.as_deref(), Some("Closes #1\n- a"));
        let failed = FakeGh::default().on(
            "pr create",
            1,
            "",
            "a pull request for branch \"x\" already exists",
        );
        assert!(
            matches!(create_pr(&failed, dir(), "x", "main", "t", "", false), Err(ForgeError::Other(m)) if m.contains("already exists"))
        );
    }

    #[test]
    fn checks_pending_exit_8_none_and_actions_log() {
        let json = r#"[
          {"name":"clippy","state":"SUCCESS","bucket":"pass","link":"https://github.com/a/b/actions/runs/11/job/21","workflow":"ci"},
          {"name":"test (windows-latest)","state":"FAILURE","bucket":"fail","link":"https://github.com/a/b/actions/runs/11/job/22","workflow":"ci"},
          {"name":"Amazon Q","state":"SUCCESS","bucket":"pass","link":"https://example.com/x","workflow":""},
          {"name":"build","state":"IN_PROGRESS","bucket":"pending","link":"","workflow":"ci"}
        ]"#;
        let gh = FakeGh::default().on("pr checks", 8, json, "");
        let c = checks(&gh, dir(), 151).unwrap();
        assert_eq!(c.state, super::super::ChecksState::Fail);
        assert_eq!(c.jobs[0].name, "test (windows-latest)");
        assert_eq!((c.jobs[0].id.as_str(), c.jobs[0].has_log), ("22", true));
        let q = c.jobs.iter().find(|j| j.name == "Amazon Q").unwrap();
        assert_eq!(
            (q.id.as_str(), q.has_log),
            ("", false),
            "다른 CI는 로그 없이 링크만"
        );
        assert_eq!(c.jobs.iter().find(|j| j.name == "build").unwrap().url, None);

        let none = FakeGh::default().on("pr checks", 1, "", "no checks reported on the 'x' branch");
        assert_eq!(checks(&none, dir(), 1).unwrap(), Checks::none());
        let empty = FakeGh::default().on("pr checks", 0, "[]", "");
        assert_eq!(checks(&empty, dir(), 1).unwrap(), Checks::none());
    }

    #[test]
    fn job_log_strips_prefixes_and_rejects_bad_ids() {
        let raw = "test\tRun tests\t2026-12-04T01:02:03.4567890Z running 3 tests\ntest\tRun tests\t2026-12-04T01:02:04.0000000Z test x ... FAILED\n";
        let gh = FakeGh::default().on("run view", 0, raw, "");
        assert_eq!(
            job_log(&gh, dir(), "22").unwrap(),
            "running 3 tests\ntest x ... FAILED"
        );
        assert_eq!(
            gh.calls.lock().unwrap()[0].0,
            ["run", "view", "--job", "22", "--log-failed"]
        );
        assert_eq!(job_log(&gh, dir(), "--web"), Err(ForgeError::NotFound));
    }
}
