//! 빌드 결과 메인으로 복사 작업.
//! 판단·복사는 `pitwall_core::artifacts`가 하고, 여기서는 1초마다 불러 결과를 이벤트로 보낸다.

use std::sync::{Arc, Mutex};
use std::time::Duration;

use pitwall_core::artifacts::{self, ArtifactSync, Copied};
use pitwall_core::events::BoardEvent;
use pitwall_core::session::registry::Board;

/// 확인 간격. 빌드가 끝나고 1~2초 뒤 메인에 생긴다.
const EVERY: Duration = Duration::from_secs(1);

pub(crate) fn spawn(board: Arc<Board>) {
    tokio::spawn(async move {
        let sync = Arc::new(Mutex::new(ArtifactSync::new()));
        let mut t = tokio::time::interval(EVERY);
        t.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        loop {
            t.tick().await;
            // 끝나지 않은 owned 세션이 없으면 세션을 복제해 훑지 않는다(#199). 지켜보던 것만 잊는다.
            if !board.has_live_owned() {
                forget(&sync);
                continue;
            }
            let (b, s) = (board.clone(), sync.clone());
            let Ok(copied) = tokio::task::spawn_blocking(move || check(&b, &s)).await else {
                continue;
            };
            let events = board.events();
            for c in copied {
                if let Some(e) = &c.error {
                    tracing::warn!(file = %c.file, "cannot copy a build output to the main folder: {e}");
                }
                events.publish(event(c));
            }
        }
    });
}

fn check(board: &Board, sync: &Mutex<ArtifactSync>) -> Vec<Copied> {
    // 세션 전체를 복제하지 않고 (프로젝트, 작업 폴더)만 받는다. 프로젝트는 그중 하나라도 있을 때만.
    let owned = board.live_owned_workspaces();
    if owned.is_empty() {
        return sync.lock().map(|mut s| s.tick(&[])).unwrap_or_default();
    }
    let projects: Vec<_> = owned
        .iter()
        .filter_map(|(id, _)| board.project(id))
        .collect();
    let targets = artifacts::targets(&owned, &projects);
    sync.lock()
        .map(|mut s| s.tick(&targets))
        .unwrap_or_default()
}

/// 대상이 없을 때: 파일을 훑지 않고 지켜보던 worktree만 잊는다.
fn forget(sync: &Mutex<ArtifactSync>) {
    if let Ok(mut s) = sync.lock() {
        s.tick(&[]);
    }
}

fn event(c: Copied) -> BoardEvent {
    BoardEvent::ArtifactCopied {
        project_id: c.project_id,
        file: c.file,
        dir: c.dir,
        dest: c.dest.to_string_lossy().into_owned(),
        error: c.error,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn event_serializes_with_type_and_skips_missing_error() {
        let v = serde_json::to_value(event(Copied {
            project_id: "p1".into(),
            file: "app.jar".into(),
            dir: "build/libs".into(),
            dest: "C:/git/app/build/libs/app.jar".into(),
            error: None,
        }))
        .unwrap();
        assert_eq!(
            v,
            serde_json::json!({
                "type": "artifact.copied",
                "project_id": "p1",
                "file": "app.jar",
                "dir": "build/libs",
                "dest": "C:/git/app/build/libs/app.jar",
            })
        );
    }
}
