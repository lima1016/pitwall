//! 서버 하나에 갱신 작업 하나. 앱의 설정 조회는 외부 요청을 만들지 않는다.

use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use axum::Json;
use axum::extract::State;
use axum::http::StatusCode;
use pitwall_core::atomic_file::write_atomic;
use pitwall_core::launch::{Launcher, codex_update::Status};
use serde::{Deserialize, Serialize};
use tokio::sync::Notify;
use tokio::time::Instant;

use super::AppState;

const INTERVAL: Duration = Duration::from_secs(6 * 60 * 60);
const RETRY_BUSY: Duration = Duration::from_secs(15);

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Settings {
    enabled: bool,
}

#[derive(Clone, Serialize)]
pub(super) struct Snapshot {
    enabled: bool,
    #[serde(flatten)]
    status: Status,
}

pub(super) struct Updater {
    path: Option<PathBuf>,
    state: Mutex<Snapshot>,
    wake: Notify,
}

impl Updater {
    pub(super) fn new(path: Option<PathBuf>) -> Self {
        let enabled = path
            .as_ref()
            .and_then(|p| std::fs::read(p).ok())
            .and_then(|data| serde_json::from_slice::<Settings>(&data).ok())
            .is_some_and(|s| s.enabled);
        Self {
            path,
            state: Mutex::new(Snapshot {
                enabled,
                status: if enabled {
                    Status::Checking
                } else {
                    Status::Off
                },
            }),
            wake: Notify::new(),
        }
    }

    fn snapshot(&self) -> Snapshot {
        self.state.lock().unwrap().clone()
    }

    fn save(&self, settings: Settings) -> std::io::Result<Snapshot> {
        let mut state = self.state.lock().unwrap();
        if state.enabled != settings.enabled {
            let path = self.path.as_deref().ok_or(std::io::ErrorKind::NotFound)?;
            write_atomic(path, &serde_json::to_vec(&settings)?)?;
            state.enabled = settings.enabled;
            state.status = if state.enabled {
                Status::Checking
            } else {
                Status::Off
            };
            self.wake.notify_one();
        }
        Ok(state.clone())
    }

    fn publish(&self, status: Status) -> bool {
        let mut state = self.state.lock().unwrap();
        if state.enabled {
            state.status = status;
        }
        state.enabled
    }

    pub(super) fn spawn(self: Arc<Self>, launcher: Arc<Launcher>) {
        tokio::spawn(async move {
            let mut next_check = Instant::now();
            loop {
                let snapshot = self.snapshot();
                if !snapshot.enabled {
                    self.wake.notified().await;
                    continue;
                }
                // 세션이 열려 있어도 정식 버전 조회는 6시간에 한 번만 한다.
                let pending = if matches!(snapshot.status, Status::Waiting { .. })
                    && Instant::now() < next_check
                {
                    snapshot.status
                } else {
                    if !self.publish(Status::Checking) {
                        continue;
                    }
                    let l = launcher.clone();
                    let result = tokio::task::spawn_blocking(move || l.check_codex_update())
                        .await
                        .unwrap_or(Status::Failed);
                    next_check = Instant::now() + INTERVAL;
                    result
                };
                let result = if matches!(pending, Status::Waiting { .. }) {
                    let l = launcher.clone();
                    let worker = self.clone();
                    tokio::task::spawn_blocking(move || {
                        l.install_codex_update(&pending, || worker.publish(Status::Updating))
                    })
                    .await
                    .unwrap_or(Status::Failed)
                } else {
                    pending
                };
                let next = if matches!(result, Status::Waiting { .. }) {
                    next_check.min(Instant::now() + RETRY_BUSY)
                } else {
                    next_check
                };
                self.publish(result);
                tokio::select! {
                    _ = self.wake.notified() => {},
                    _ = tokio::time::sleep_until(next) => {},
                }
            }
        });
    }
}

pub(super) async fn get(State(st): State<AppState>) -> Json<Snapshot> {
    Json(st.codex_update.snapshot())
}

pub(super) async fn put(
    State(st): State<AppState>,
    Json(settings): Json<Settings>,
) -> Result<Json<Snapshot>, StatusCode> {
    tokio::task::spawn_blocking(move || st.codex_update.save(settings))
        .await
        .ok()
        .and_then(Result::ok)
        .map(Json)
        .ok_or(StatusCode::INTERNAL_SERVER_ERROR)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::server::tests::{authed, parse, send, state};
    use axum::body::Body;

    #[tokio::test(start_paused = true)]
    async fn codex_update_worker_wakes_on_enable_and_rechecks_after_six_hours() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let missing = dir.path().join("codex-not-installed");
        let launcher = Arc::new(Launcher::with_program(st.board, missing.to_string_lossy()));
        let worker = Arc::new(Updater::new(Some(dir.path().join("codex_update.json"))));
        worker.clone().spawn(launcher);
        tokio::task::yield_now().await;
        worker.save(Settings { enabled: true }).unwrap();
        let wait_until_checked = async || {
            tokio::time::timeout(Duration::from_secs(10), async {
                while worker.snapshot().status != Status::Unsupported {
                    tokio::time::sleep(Duration::from_millis(100)).await;
                }
            })
            .await
            .unwrap();
        };
        wait_until_checked().await;
        // 다음 조회 전까지 결과를 유지하고, 끄면 이후 예약도 무시한다.
        worker.publish(Status::Failed);
        tokio::time::advance(Duration::from_secs(5 * 3600)).await;
        tokio::task::yield_now().await;
        assert_eq!(worker.snapshot().status, Status::Failed);
        tokio::time::advance(Duration::from_secs(3600)).await;
        wait_until_checked().await;
        worker.save(Settings { enabled: false }).unwrap();
        tokio::time::advance(Duration::from_secs(7 * 3600)).await;
        tokio::task::yield_now().await;
        assert_eq!(worker.snapshot().status, Status::Off);
    }

    #[tokio::test]
    async fn codex_update_persists_only_the_choice_and_cancels_pending_work() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("codex_update.json");
        let mut st = state(dir.path());
        st.codex_update = Arc::new(Updater::new(Some(path.clone())));
        let put = |enabled| {
            authed("PUT", "/api/codex/update")
                .header("Content-Type", "application/json")
                .body(Body::from(
                    serde_json::json!({"enabled":enabled}).to_string(),
                ))
                .unwrap()
        };
        let (code, _, out) = send(&st, put(true)).await;
        assert_eq!(code, StatusCode::OK);
        assert_eq!(
            parse(&out),
            serde_json::json!({"enabled":true,"state":"checking"})
        );
        st.codex_update.publish(Status::Waiting {
            current: "1.1.1".into(),
            latest: "1.1.2".into(),
        });
        assert_eq!(
            Updater::new(Some(path.clone())).snapshot().status,
            Status::Checking
        );
        assert_eq!(send(&st, put(false)).await.0, StatusCode::OK);
        assert!(!st.codex_update.publish(Status::Updating));
        assert_eq!(st.codex_update.snapshot().status, Status::Off);
        assert!(!Updater::new(Some(path.clone())).snapshot().enabled);
        std::fs::write(&path, b"broken").unwrap();
        assert!(!Updater::new(Some(path)).snapshot().enabled);
        st.codex_update = Arc::new(Updater::new(Some(dir.path().to_owned())));
        assert_eq!(
            send(&st, put(true)).await.0,
            StatusCode::INTERNAL_SERVER_ERROR
        );
        assert!(!st.codex_update.snapshot().enabled);
    }
}
