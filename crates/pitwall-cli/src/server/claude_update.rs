//! Claude Code가 새 버전으로 바뀌면 쉬는 세션을 하나씩 다시 띄운다 (DESIGN.md 4.5).
//! 1분마다 후보를 보고 한 번에 한 세션만 `claude --resume`으로 옮긴다.

use std::time::Duration;

use jiff::Timestamp;
use pitwall_core::claude_update::RESTART_QUIET;
use pitwall_core::restore::ResumeError;
use tokio::time::{self, MissedTickBehavior};

use super::AppState;

const PERIOD: Duration = Duration::from_secs(60);

/// 1분 루프를 띄운다. 켜자마자 돌지 않고 한 주기 뒤부터 본다.
pub fn spawn(st: AppState) {
    tokio::spawn(async move {
        let mut timer = time::interval(PERIOD);
        timer.set_missed_tick_behavior(MissedTickBehavior::Skip);
        timer.tick().await;
        loop {
            timer.tick().await;
            tick(&st).await;
        }
    });
}

/// 다시 띄운 세션 수(0 또는 1).
pub(crate) async fn tick(st: &AppState) -> usize {
    tick_with(st, RESTART_QUIET).await
}

pub(crate) async fn tick_with(st: &AppState, quiet: Duration) -> usize {
    let Some(restore) = st.restore.clone() else {
        return 0;
    };
    if st.launcher.is_shutting_down() {
        return 0;
    }
    let launcher = st.launcher.clone();
    let done = tokio::task::spawn_blocking(move || {
        let id = launcher
            .restart_candidates(Timestamp::now(), quiet)
            .into_iter()
            .next()?;
        Some((restore.restart(&launcher, &id, quiet), id))
    })
    .await;
    match done {
        Ok(Some((Ok(s), _))) => {
            tracing::info!(session = %s.origin.tag(), "claude updated; session restarted");
            1
        }
        // 쓰는 중이거나 다른 곳에서 다루는 중. 실패가 아니고 다음 주기에 다시 본다.
        Ok(Some((Err(ResumeError::NotReady), id))) => {
            tracing::debug!(session = %id, "claude update restart deferred");
            0
        }
        Ok(Some((Err(e), id))) => {
            // 오류 문구에는 경로가 들어갈 수 있다. 로그에는 고정 이름만 남긴다.
            tracing::warn!(session = %id, "restart after claude update failed: {}", e.kind());
            0
        }
        Ok(None) => 0,
        Err(e) => {
            tracing::warn!("claude update restart task failed: {e}");
            0
        }
    }
}

#[cfg(test)]
mod tests {
    use std::path::{Path, PathBuf};
    use std::sync::Arc;

    use pitwall_core::agent::Agent;
    use pitwall_core::hooks::{HookKind, HookPayload};
    use pitwall_core::launch::Launcher;
    use pitwall_core::paths;
    use pitwall_core::restore::{FILE_NAME, Restore};
    use pitwall_core::session::Status;
    use pitwall_core::session::registry::Board;

    use super::*;

    const A: &str = "0b6c5f5e-6d3a-4c0b-9a51-3f1f0c2d9e7a";
    const B: &str = "1c7d6e6f-7e4b-4d1c-8b62-4a2a1d3e0f8b";

    fn git_repo(root: &Path) -> PathBuf {
        let repo = root.join("app");
        std::fs::create_dir_all(&repo).unwrap();
        for args in [
            &["init", "-q"][..],
            &[
                "-c",
                "user.name=t",
                "-c",
                "user.email=t@example.com",
                "-c",
                "commit.gpgsign=false",
                "commit",
                "-q",
                "--allow-empty",
                "-m",
                "init",
            ][..],
        ] {
            let ok = pitwall_core::process::command("git")
                .arg("-C")
                .arg(&repo)
                .args(args)
                .status()
                .unwrap()
                .success();
            assert!(ok);
        }
        repo
    }

    /// 오래 떠 있는 가짜 claude. `extra`를 덧붙여 파일 길이를 바꾼다(새 버전 흉내).
    fn lasting_claude(dir: &Path, extra: &str) -> PathBuf {
        if cfg!(windows) {
            let p = dir.join("lasting-claude.cmd");
            let body = format!("@echo ARGS=%*\r\n@ping -n 120 127.0.0.1 > nul\r\nrem {extra}\r\n");
            std::fs::write(&p, body).unwrap();
            p
        } else {
            let p = dir.join("lasting-claude");
            let body = format!("#!/bin/sh\necho \"ARGS=$*\"\n# {extra}\nexec sleep 120\n");
            std::fs::write(&p, body).unwrap();
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                std::fs::set_permissions(&p, std::fs::Permissions::from_mode(0o755)).unwrap();
            }
            p
        }
    }

    fn bind_idle(board: &Board, tag: uuid::Uuid, sid: &str) {
        for kind in [
            HookKind::SessionStart,
            HookKind::UserPromptSubmit,
            HookKind::Stop,
        ] {
            let p = HookPayload::parse(
                serde_json::json!({"session_id": sid})
                    .to_string()
                    .as_bytes(),
            )
            .unwrap();
            board.handle_terminal_hook(kind, &p, tag, Timestamp::now());
        }
        let s = board
            .sessions(None)
            .into_iter()
            .find(|s| s.id == sid)
            .unwrap();
        assert_eq!(s.status, Status::Idle);
    }

    #[tokio::test]
    async fn tick_restarts_one_outdated_idle_session() {
        let dir = tempfile::tempdir().unwrap();
        let root = paths::normalize(dir.path());
        let repo = git_repo(&root);
        let board = Arc::new(Board::load(root.join("config.toml")).unwrap());
        let project_id = board.add_project(&repo).unwrap().id;
        let exe = lasting_claude(&root, "");
        let launcher = Launcher::with_program(board.clone(), exe.to_string_lossy());
        let mut st = AppState::new(board.clone(), launcher, "t".into(), 7311);
        st.restore = Some(Arc::new(Restore::open(root.join(FILE_NAME)).0));
        assert_eq!(tick_with(&st, Duration::ZERO).await, 0, "후보 없음");

        let launcher = st.launcher.clone();
        for sid in [A, B] {
            let s = launcher
                .launch_in(&project_id, None, repo.clone(), Agent::Claude, Vec::new())
                .unwrap();
            bind_idle(&board, s.origin.tag(), sid);
        }
        assert_eq!(tick_with(&st, Duration::ZERO).await, 0, "exe가 그대로");

        // 새 버전이 깔린 것처럼 exe를 바꾼다. 경로는 그대로.
        lasting_claude(&root, "new version");
        assert_eq!(
            tick_with(&st, Duration::ZERO).await,
            0,
            "처음 본 새 exe는 아직 쓰는 중일 수 있다"
        );
        assert_eq!(tick_with(&st, Duration::ZERO).await, 1);
        assert_eq!(tick_with(&st, Duration::ZERO).await, 1);
        assert_eq!(tick_with(&st, Duration::ZERO).await, 0);
        launcher.end_all();
    }

    #[tokio::test]
    async fn tick_skips_typing_and_shutdown() {
        let dir = tempfile::tempdir().unwrap();
        let root = paths::normalize(dir.path());
        let repo = git_repo(&root);
        let board = Arc::new(Board::load(root.join("config.toml")).unwrap());
        let project_id = board.add_project(&repo).unwrap().id;
        let exe = lasting_claude(&root, "");
        let launcher = Launcher::with_program(board.clone(), exe.to_string_lossy());
        let mut st = AppState::new(board.clone(), launcher, "t".into(), 7311);
        st.restore = Some(Arc::new(Restore::open(root.join(FILE_NAME)).0));
        let launcher = st.launcher.clone();
        let s = launcher
            .launch_in(&project_id, None, repo.clone(), Agent::Claude, Vec::new())
            .unwrap();
        bind_idle(&board, s.origin.tag(), A);
        lasting_claude(&root, "new version");

        // 글을 쓰다 만 세션은 건드리지 않는다.
        launcher.input(A, b"abc").unwrap();
        assert_eq!(tick_with(&st, Duration::ZERO).await, 0);
        let kept = board
            .sessions(None)
            .into_iter()
            .find(|x| x.id == A)
            .unwrap();
        assert_eq!(kept.status, Status::Idle);

        // 끝나는 중에는 다시 띄우지 않는다.
        launcher.end_all();
        assert!(launcher.is_shutting_down());
        assert_eq!(tick_with(&st, Duration::ZERO).await, 0);
    }

    #[test]
    fn error_kind_has_no_path() {
        let p = PathBuf::from("/fake-user/secret-folder");
        let e = ResumeError::UnknownWorktree(p);
        assert!(!e.kind().contains("secret-folder"));
        assert!(
            e.to_string().contains("secret-folder"),
            "Display엔 경로가 있다"
        );
    }
}
