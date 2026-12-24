//! Claude Code가 새 버전으로 바뀌면 쉬는 세션을 하나씩 다시 띄운다 (DESIGN.md 4.5).
//! 1분마다 후보를 보고 한 번에 한 세션만 `claude --resume`으로 옮긴다.

use std::path::Path;
use std::time::Duration;

use jiff::Timestamp;
use pitwall_core::claude_update::{RESTART_QUIET, Warmed, warm};
use pitwall_core::launch::Launcher;
use pitwall_core::restore::ResumeError;
use tokio::time::{self, MissedTickBehavior};

use super::AppState;

const PERIOD: Duration = Duration::from_secs(60);

/// 서버가 켜지면 바로, 그 뒤로는 exe가 바뀌었을 때 claude를 한 번 미리 실행한다
/// ([`pitwall_core::claude_update::warm`]). 1분에 한 번 파일 정보만 본다.
/// `Interrupt`를 아는 버전이면 세션 hook 파일에 그 hook을 넣는다(그 뒤에 띄우는 세션부터).
fn spawn_warm(st: &AppState) {
    let (launcher, exe, port) = (st.launcher.clone(), st.hook_exe.clone(), st.port);
    tokio::spawn(async move {
        let mut timer = time::interval(PERIOD);
        timer.set_missed_tick_behavior(MissedTickBehavior::Delay);
        let mut state = (None, false);
        loop {
            timer.tick().await;
            if launcher.is_shutting_down() {
                return;
            }
            let (l, exe) = (launcher.clone(), exe.clone());
            let run = tokio::task::spawn_blocking(move || {
                let (mut warmed, mut written) = state;
                warm_tick(&l, exe.as_deref(), port, &mut warmed, &mut written);
                (warmed, written)
            });
            match run.await {
                Ok(s) => state = s,
                Err(_) => return,
            }
        }
    });
}

/// `written`: 세션 hook 파일에 `Interrupt`가 있는지(서버가 켜질 때는 없이 쓴다). 블로킹.
fn warm_tick(
    launcher: &Launcher,
    hook_exe: Option<&Path>,
    port: u16,
    warmed: &mut Option<Warmed>,
    written: &mut bool,
) {
    let Some(claude) = launcher.claude_exe() else {
        return;
    };
    if !warm(&claude, warmed) {
        return;
    }
    let want = warmed.as_ref().is_some_and(Warmed::knows_interrupt);
    if want == *written {
        return;
    }
    if let (Some(file), Some(exe)) = (launcher.session_settings_file(), hook_exe) {
        match crate::init::write_session_settings(file, exe, port, want) {
            Ok(()) => *written = want,
            Err(e) => tracing::warn!("session hooks were not updated: {e}"),
        }
    }
}

/// 1분 루프를 띄운다. 켜자마자 돌지 않고 한 주기 뒤부터 본다.
pub fn spawn(st: AppState) {
    spawn_warm(&st);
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
        // 로그에는 대화 id 대신 옛 tag만 남긴다.
        let old_tag = launcher.board().owned_tag(&id)?;
        Some((restore.restart(&launcher, &id, quiet), old_tag))
    })
    .await;
    match done {
        Ok(Some((Ok(s), old_tag))) => {
            tracing::info!(session = %s.origin.tag(), old = %old_tag, "claude updated; session restarted");
            1
        }
        // 쓰는 중이거나 다른 곳에서 다루는 중. 실패가 아니고 다음 주기에 다시 본다.
        Ok(Some((Err(ResumeError::NotReady), old_tag))) => {
            tracing::debug!(session = %old_tag, "claude update restart deferred");
            0
        }
        Ok(Some((Err(e), old_tag))) => {
            // 오류 문구에는 경로가 들어갈 수 있다. 로그에는 고정 이름만 남긴다.
            tracing::warn!(session = %old_tag, "restart after claude update failed: {}", e.kind());
            0
        }
        Ok(None) => 0,
        // 패닉 문구에는 경로가 들어갈 수 있다. 고정 문구만 남긴다.
        Err(_) => {
            tracing::warn!("claude update restart task failed");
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

    /// 아는 버전일 때만 세션 hook 파일에 `Interrupt`가 들어가고, 옛 버전으로 바뀌면 빠진다.
    #[cfg(windows)]
    #[test]
    fn interrupt_hook_follows_the_claude_version() {
        let dir = tempfile::tempdir().unwrap();
        let claude = dir.path().join("claude.cmd");
        let file = dir.path().join("session-hooks.json");
        let board = Arc::new(Board::load(dir.path().join("config.toml")).unwrap());
        let launcher = Launcher::with_program(board, claude.to_string_lossy())
            .with_session_settings(file.clone());
        let exe = Path::new("C:/tools/pitwall-hook.exe");
        crate::init::write_session_settings(&file, exe, 7311, false).unwrap();
        let (mut warmed, mut written) = (None, false);
        for (version, want) in [("2.1.334", false), ("2.1.3350", true), ("2.1.90", false)] {
            std::fs::write(&claude, format!("@echo {version} (Claude Code)\r\n")).unwrap();
            warm_tick(&launcher, Some(exe), 7311, &mut warmed, &mut written);
            let text = std::fs::read_to_string(&file).unwrap();
            assert_eq!(text.contains("hooks/Interrupt"), want, "{version}");
        }
    }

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

    /// 막 실행되는 중이거나(Linux `ETXTBSY`) cmd.exe·백신이 잠깐 쥐고 있으면 쓰기가 거절된다(CI). 잠시 뒤 다시 한다.
    fn write_retrying(p: &Path, body: &str) {
        let mut tries = 0;
        while let Err(e) = std::fs::write(p, body) {
            tries += 1;
            assert!(tries < 100, "가짜 claude를 바꾸지 못함: {e}");
            std::thread::sleep(std::time::Duration::from_millis(50));
        }
    }

    /// 오래 떠 있는 가짜 claude. `extra`를 덧붙여 파일 길이를 바꾼다(새 버전 흉내).
    fn lasting_claude(dir: &Path, extra: &str) -> PathBuf {
        if cfg!(windows) {
            let p = dir.join("lasting-claude.cmd");
            let body = format!("@echo ARGS=%*\r\n@ping -n 120 127.0.0.1 > nul\r\nrem {extra}\r\n");
            write_retrying(&p, &body);
            p
        } else {
            let p = dir.join("lasting-claude");
            let body = format!("#!/bin/sh\necho \"ARGS=$*\"\n# {extra}\nexec sleep 120\n");
            write_retrying(&p, &body);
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

    struct Rig {
        _dir: tempfile::TempDir,
        board: Arc<Board>,
        st: AppState,
    }

    /// 쉬는 세션 하나(대화 A)와 이미 새로 깔린 claude.
    fn rig_with_outdated_idle() -> Rig {
        let dir = tempfile::tempdir().unwrap();
        let root = paths::normalize(dir.path());
        let repo = git_repo(&root);
        let board = Arc::new(Board::load(root.join("config.toml")).unwrap());
        let project_id = board.add_project(&repo).unwrap().id;
        let exe = lasting_claude(&root, "");
        let launcher = Launcher::with_program(board.clone(), exe.to_string_lossy());
        let mut st = AppState::new(board.clone(), launcher, "t".into(), 7311);
        st.restore = Some(Arc::new(Restore::open(root.join(FILE_NAME)).0));
        let s = st
            .launcher
            .launch_in(&project_id, None, repo.clone(), Agent::Claude, Vec::new())
            .unwrap();
        bind_idle(&board, s.origin.tag(), A);
        lasting_claude(&root, "new version");
        Rig {
            _dir: dir,
            board,
            st,
        }
    }

    fn status_of_a(board: &Board) -> Status {
        board
            .sessions(None)
            .into_iter()
            .find(|x| x.id == A)
            .unwrap()
            .status
    }

    #[tokio::test]
    async fn tick_skips_typing() {
        let r = rig_with_outdated_idle();
        // 글을 쓰다 만 세션은 건드리지 않는다.
        r.st.launcher.input(A, b"abc").unwrap();
        for _ in 0..2 {
            assert_eq!(tick_with(&r.st, Duration::ZERO).await, 0);
        }
        assert_eq!(status_of_a(&r.board), Status::Idle);
        r.st.launcher.end_all();
    }

    #[tokio::test]
    async fn tick_skips_shutdown() {
        let r = rig_with_outdated_idle();
        let launcher = r.st.launcher.clone();
        // 새 exe를 한 번 봐 두어 다음 주기엔 다시 켤 수 있는 상태로 만든다.
        assert_eq!(tick_with(&r.st, Duration::ZERO).await, 0);
        assert_eq!(
            launcher.restart_candidates(Timestamp::now(), Duration::ZERO),
            vec![A.to_owned()],
            "끄지 않았으면 다시 켤 세션"
        );
        // 끝나는 중에는 다시 띄우지 않는다: 끄지도 않는다.
        launcher.end_all();
        assert!(launcher.is_shutting_down());
        assert_eq!(tick_with(&r.st, Duration::ZERO).await, 0);
        assert_eq!(status_of_a(&r.board), Status::Idle, "끄지 않는다");
        assert!(
            launcher.restart_ready(A, Duration::ZERO),
            "건너뛰지도 않는다"
        );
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
