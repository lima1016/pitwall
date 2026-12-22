//! Codex CLI 정식 버전 확인과 설치. 실행 인자와 조회 주소는 외부에서 받지 않는다.

use std::path::Path;
use std::sync::atomic::Ordering;
use std::time::Duration;

use serde::Serialize;

use super::Launcher;
use crate::maintenance::CodexCli;
use crate::process;

const RELEASE: &str = "https://api.github.com/repos/openai/codex/releases/latest";
const PROBE_TIMEOUT: Duration = Duration::from_secs(5);
const INSTALL_TIMEOUT: Duration = Duration::from_secs(180);

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(tag = "state", rename_all = "snake_case")]
pub enum Status {
    Off,
    Checking,
    Current { current: String },
    Waiting { current: String, latest: String },
    Updating,
    Updated { current: String },
    Unsupported,
    Failed,
}

fn version(s: &str) -> Option<[u32; 3]> {
    let mut parts = s.split('.');
    let mut v = [0; 3];
    for n in &mut v {
        let part = parts.next()?;
        if !part.bytes().all(|b| b.is_ascii_digit()) || (part.len() > 1 && part.starts_with('0')) {
            return None;
        }
        *n = part.parse().ok()?;
    }
    (parts.next().is_none() && v != [0; 3]).then_some(v)
}

fn release_version(body: &str) -> Option<String> {
    #[derive(serde::Deserialize)]
    struct Release {
        tag_name: String,
        draft: bool,
        prerelease: bool,
    }
    let r: Release = serde_json::from_str(body).ok()?;
    if r.draft || r.prerelease {
        return None;
    }
    let value = r.tag_name.strip_prefix("rust-v")?;
    version(value)?;
    Some(value.to_owned())
}

fn latest_release() -> Option<String> {
    let mut response = crate::accounts::probe::agent()
        .get(RELEASE)
        .header("User-Agent", "pitwall")
        .header("Accept", "application/vnd.github+json")
        .call()
        .ok()?;
    if response.status().as_u16() != 200 {
        return None;
    }
    // 플랫폼별 설치 파일 목록이 크다. URL과 파일은 사용하지 않는다.
    release_version(
        &response
            .body_mut()
            .with_config()
            .limit(2 * 1024 * 1024)
            .read_to_string()
            .ok()?,
    )
}

fn run(cli: &CodexCli, dir: &Path, arg: &str, timeout: Duration) -> Option<Vec<u8>> {
    if !cli.program.is_absolute() || cli.pre.iter().any(|p| !Path::new(p).is_absolute()) {
        return None;
    }
    let path = process::search_path()?;
    let path =
        std::env::join_paths(std::env::split_paths(&path).filter(|p| p.is_absolute())).ok()?;
    let mut cmd = process::command(&cli.program);
    cmd.args(&cli.pre)
        .arg(arg)
        .current_dir(dir)
        .env("PATH", path);
    let out = process::output_with_timeout(&mut cmd, timeout).ok()?;
    out.status.success().then_some(out.stdout)
}

fn installed(cli: &CodexCli, dir: &Path) -> Option<String> {
    let out = run(cli, dir, "--version", PROBE_TIMEOUT)?;
    let value = std::str::from_utf8(&out)
        .ok()?
        .trim()
        .strip_prefix("codex-cli ")?;
    version(value)?;
    Some(value.to_owned())
}

impl Launcher {
    pub fn check_codex_update(&self) -> Status {
        self.check_codex_with(latest_release)
    }

    pub(super) fn check_codex_with(&self, latest: impl FnOnce() -> Option<String>) -> Status {
        let Ok(dir) = tempfile::tempdir() else {
            return Status::Failed;
        };
        let Some(current) = self.codex_cli().and_then(|cli| installed(&cli, dir.path())) else {
            return Status::Unsupported;
        };
        let Some(latest) = latest() else {
            return Status::Failed;
        };
        if version(&current) >= version(&latest) {
            Status::Current { current }
        } else {
            Status::Waiting { current, latest }
        }
    }

    /// 이미 다른 방법으로 설치했거나 설정이 꺼졌으면 실행하지 않는다.
    /// 사용 중인 세션이 있으면 잠금을 기다리지 않고 대기 상태로 돌려준다.
    pub fn install_codex_update(&self, pending: &Status, start: impl FnOnce() -> bool) -> Status {
        let Status::Waiting { latest, .. } = pending else {
            return pending.clone();
        };
        let Ok(_guard) = self.codex_use.try_write() else {
            return pending.clone();
        };
        let Some(cli) = self.codex_cli() else {
            return Status::Unsupported;
        };
        let Ok(dir) = tempfile::tempdir() else {
            return Status::Failed;
        };
        let Some(current) = installed(&cli, dir.path()) else {
            return Status::Unsupported;
        };
        if version(&current) >= version(latest) {
            return Status::Current { current };
        }
        // 이전 CLI가 update를 첫 프롬프트로 해석하지 않게 하위 명령부터 확인한다.
        let Some(help) = run(&cli, dir.path(), "--help", PROBE_TIMEOUT) else {
            return Status::Unsupported;
        };
        if !String::from_utf8_lossy(&help)
            .lines()
            .any(|line| line.split_whitespace().next() == Some("update"))
        {
            return Status::Unsupported;
        }
        if self.shutting_down.load(Ordering::SeqCst) || !start() {
            return Status::Off;
        }
        let ok = run(&cli, dir.path(), "update", INSTALL_TIMEOUT).is_some();
        *self.codex_context.lock().unwrap_or_else(|e| e.into_inner()) = None;
        // 업데이트가 실행 파일이나 npm 심을 바꿀 수 있어 세션처럼 PATH에서 다시 찾는다.
        let after = self.codex_cli().and_then(|cli| installed(&cli, dir.path()));
        match after {
            Some(current) if ok && version(&current) >= version(latest) => {
                Status::Updated { current }
            }
            _ => Status::Failed,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn codex_update_reads_only_stable_release_tags() {
        assert_eq!(
            release_version(r#"{"tag_name":"rust-v1.1.2","draft":false,"prerelease":false}"#)
                .as_deref(),
            Some("1.1.2")
        );
        for input in [
            r#"{"tag_name":"rust-v1.1.2","draft":false,"prerelease":true}"#,
            r#"{"tag_name":"rust-v1.1.2","draft":true,"prerelease":false}"#,
            r#"{"tag_name":"rust-v1.1.2-beta.1","draft":false,"prerelease":false}"#,
            r#"{"tag_name":"rust-v1.1.2 --other","draft":false,"prerelease":false}"#,
            r#"{"tag_name":"v1.1.2","draft":false,"prerelease":false}"#,
        ] {
            assert_eq!(release_version(input), None);
        }
    }
}
