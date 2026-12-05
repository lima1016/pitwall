//! git 패널 요약 캐시 (#199). 프로젝트가 많으면 패널·새 세션 창이 같은 요약을 몰아서 읽는다.
//! [`TTL`] 안에는 지난 요약을 그대로 준다. worktree를 만들거나 지우는 요청은 캐시를 비운다.
//! 성공한 요약만 담는다(오류는 다음 요청에서 다시 확인한다).

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use pitwall_core::git::GitSummary;

/// 요약을 다시 쓰는 시간.
pub(crate) const TTL: Duration = Duration::from_secs(2);

#[derive(Default)]
pub struct GitCache {
    entries: Mutex<HashMap<PathBuf, (Instant, GitSummary)>>,
}

impl GitCache {
    /// `now`에 아직 쓸 수 있는 요약.
    pub(crate) fn get(&self, repo: &Path, now: Instant) -> Option<GitSummary> {
        let map = self.entries.lock().ok()?;
        let (at, summary) = map.get(repo)?;
        (now.saturating_duration_since(*at) < TTL).then(|| summary.clone())
    }

    /// 새 요약을 담는다. 지난 것은 이때 버린다(프로젝트 수만큼만 남는다).
    pub(crate) fn put(&self, repo: PathBuf, summary: GitSummary, now: Instant) {
        if let Ok(mut map) = self.entries.lock() {
            map.retain(|_, (at, _)| now.saturating_duration_since(*at) < TTL);
            map.insert(repo, (now, summary));
        }
    }

    /// worktree가 바뀌었다: 모두 버린다.
    pub(crate) fn clear(&self) {
        if let Ok(mut map) = self.entries.lock() {
            map.clear();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn summary(changed: usize) -> GitSummary {
        GitSummary {
            branch: Some("main".into()),
            default_base: None,
            worktrees: Vec::new(),
            changed_files: changed,
            recent_commits: Vec::new(),
        }
    }

    #[test]
    fn serves_within_ttl_then_expires() {
        let c = GitCache::default();
        let t0 = Instant::now();
        let repo = PathBuf::from("repo");
        assert_eq!(c.get(&repo, t0), None);
        c.put(repo.clone(), summary(1), t0);
        assert_eq!(c.get(&repo, t0 + TTL / 2), Some(summary(1)));
        assert_eq!(c.get(&repo, t0 + TTL), None);
        assert_eq!(c.get(Path::new("other"), t0), None);
    }

    #[test]
    fn clear_drops_everything_and_put_drops_expired() {
        let c = GitCache::default();
        let t0 = Instant::now();
        c.put("a".into(), summary(1), t0);
        c.clear();
        assert_eq!(c.get(Path::new("a"), t0), None);

        c.put("a".into(), summary(1), t0);
        c.put("b".into(), summary(2), t0 + TTL * 2);
        assert_eq!(
            c.entries.lock().unwrap().len(),
            1,
            "지난 요약은 남기지 않는다"
        );
    }
}
