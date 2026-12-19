//! 서버가 끝나는 이유를 기다리고 남긴다. 조용히 꺼지면 원인을 알 수 없었다.
//!
//! Windows 콘솔 닫기·로그오프·시스템 종료는 처리하지 않으면 기본 처리기가 곧바로 프로세스를 끝내
//! 로그도 남지 않고 `runtime.json`도 남는다. 이 신호들은 처리기가 돌아온 뒤 약 5초면 OS가 끝내므로
//! 로그 한 줄 → `runtime.json` 지우기 → 세션 프로세스 끝내기만 먼저 하고, 느린 정리는 하지 않는다.

use std::future::Future;
use std::path::PathBuf;

use super::remove_runtime_if_ours;

/// 서버가 끝난 이유. 로그에는 [`StopReason::as_str`]로 쓴다.
/// Windows 밖에서는 Ctrl+Break·콘솔 닫기·로그오프가 오지 않는다.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[cfg_attr(not(windows), allow(dead_code))]
pub(crate) enum StopReason {
    CtrlC,
    CtrlBreak,
    ConsoleClose,
    Logoff,
    Shutdown,
    /// 앱이 `POST /api/shutdown`으로 끄라고 했다 (DESIGN.md 7.2).
    Request,
    Error,
}

impl StopReason {
    pub(crate) fn as_str(self) -> &'static str {
        match self {
            Self::CtrlC => "ctrl_c",
            Self::CtrlBreak => "ctrl_break",
            Self::ConsoleClose => "console_close",
            Self::Logoff => "logoff",
            Self::Shutdown => "shutdown",
            Self::Request => "request",
            Self::Error => "error",
        }
    }
}

/// `server stopped reason=<이유>` 한 줄.
pub(crate) fn stop_line(reason: StopReason) -> String {
    format!("server stopped reason={}", reason.as_str())
}

/// 끝내라는 신호 중 먼저 온 것. 등록하지 못한 신호는 오지 않는 것으로 본다.
pub(super) async fn signal() -> StopReason {
    let ctrl_c = async {
        match tokio::signal::ctrl_c().await {
            Ok(()) => StopReason::CtrlC,
            Err(_) => std::future::pending().await,
        }
    };
    #[cfg(windows)]
    {
        use tokio::signal::windows as w;
        macro_rules! wait {
            ($make:expr, $reason:expr) => {
                async {
                    match $make {
                        Ok(mut s) => {
                            s.recv().await;
                            $reason
                        }
                        Err(_) => std::future::pending().await,
                    }
                }
            };
        }
        tokio::select! {
            r = ctrl_c => r,
            r = wait!(w::ctrl_break(), StopReason::CtrlBreak) => r,
            r = wait!(w::ctrl_close(), StopReason::ConsoleClose) => r,
            r = wait!(w::ctrl_logoff(), StopReason::Logoff) => r,
            r = wait!(w::ctrl_shutdown(), StopReason::Shutdown) => r,
        }
    }
    #[cfg(unix)]
    {
        use tokio::signal::unix::{SignalKind, signal};
        // SIGTERM(`kill`, 시스템 종료)은 Windows의 시스템 종료와 같은 이유로 남긴다.
        let term = async {
            match signal(SignalKind::terminate()) {
                Ok(mut s) => {
                    s.recv().await;
                    StopReason::Shutdown
                }
                Err(_) => std::future::pending().await,
            }
        };
        tokio::select! {
            r = ctrl_c => r,
            r = term => r,
        }
    }
    #[cfg(not(any(windows, unix)))]
    {
        ctrl_c.await
    }
}

/// 신호가 오면 먼저 로그를 쓰고, 자기 `runtime.json`을 지우고, 세션 프로세스를 끝낸다(`end_sessions`,
/// 창 없는 손자가 남지 않게, DESIGN.md 4.5). 연결 정리는 그 뒤에 axum이 한다.
pub(super) async fn on_stop(
    signal: impl Future<Output = StopReason>,
    runtime_path: PathBuf,
    pid: u32,
    end_sessions: impl FnOnce(),
) -> StopReason {
    let reason = signal.await;
    tracing::info!("{}", stop_line(reason));
    remove_runtime_if_ours(&runtime_path, pid);
    end_sessions();
    reason
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::runtime::{Runtime, RuntimeFile};

    #[test]
    fn stop_line_names_reason() {
        let cases = [
            (StopReason::CtrlC, "server stopped reason=ctrl_c"),
            (StopReason::CtrlBreak, "server stopped reason=ctrl_break"),
            (
                StopReason::ConsoleClose,
                "server stopped reason=console_close",
            ),
            (StopReason::Logoff, "server stopped reason=logoff"),
            (StopReason::Shutdown, "server stopped reason=shutdown"),
            (StopReason::Request, "server stopped reason=request"),
            (StopReason::Error, "server stopped reason=error"),
        ];
        for (reason, line) in cases {
            assert_eq!(stop_line(reason), line);
        }
    }

    /// 콘솔 닫기도 Ctrl+C처럼 자기 runtime.json을 지운다(axum 정리를 기다리지 않고).
    #[tokio::test]
    async fn on_stop_removes_own_runtime_file() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("runtime.json");
        Runtime {
            port: 7311,
            token: "t".into(),
            pid: 42,
        }
        .write(&path)
        .unwrap();
        let ended = std::cell::Cell::new(false);
        let got = on_stop(async { StopReason::ConsoleClose }, path.clone(), 42, || {
            // 세션 끝내기는 runtime.json을 지운 뒤에 한다(콘솔 닫기는 약 5초만 준다).
            assert!(!path.exists());
            ended.set(true);
        })
        .await;
        assert_eq!(got, StopReason::ConsoleClose);
        assert!(!path.exists());
        assert!(ended.get(), "세션을 끝내야 한다");
    }

    /// 다른 서버(다른 pid)의 runtime.json은 남긴다.
    #[tokio::test]
    async fn on_stop_keeps_other_runtime_file() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("runtime.json");
        Runtime {
            port: 7311,
            token: "t".into(),
            pid: 42,
        }
        .write(&path)
        .unwrap();
        on_stop(async { StopReason::Logoff }, path.clone(), 7, || {}).await;
        assert!(path.exists());
    }
}
