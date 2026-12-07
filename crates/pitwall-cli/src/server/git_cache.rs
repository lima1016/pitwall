//! git 패널 캐시 (#199). 프로젝트가 많으면 패널·새 세션 창이 같은 요약을 몰아서 읽는다.
//! 끝난 결과는 [`TTL`] 동안 그대로 준다. 오류("git 저장소 아님" 포함)도 같은 시간 담아 두어
//! 요청마다 git을 다시 띄우지 않는다. 같은 저장소를 읽는 중에 온 요청은 새로 읽지 않고 그 결과를 함께 기다린다.
//! worktree를 만들거나 지우는 요청은 캐시를 비운다.

use std::collections::HashMap;
use std::future::Future;
use std::hash::Hash;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use pitwall_core::git::{CleanableReport, GitSummary};
use tokio::sync::OnceCell;

/// 요약을 다시 쓰는 시간.
pub(crate) const TTL: Duration = Duration::from_secs(2);
/// 정리 가능 목록을 다시 쓰는 시간. worktree마다 git과 폴더 훑기가 들어 요약보다 길게 둔다.
pub(crate) const CLEANABLE_TTL: Duration = Duration::from_secs(10);

/// git 요약 결과. 오류도 담는다.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum Summary {
    Ok(GitSummary),
    /// git 저장소가 아니다.
    NotGit,
    /// git이 실패했다 (메시지 그대로).
    Failed(String),
    /// 블로킹 작업이 끝나지 못했다.
    Internal,
}

/// 정리 가능 목록 결과.
pub(crate) type Cleanable = Result<CleanableReport, String>;

/// 정리 가능 목록의 키: 프로젝트 경로와 그때 살아 있던 세션의 작업 폴더(정렬한 비교 키).
pub(crate) type CleanableKey = (PathBuf, Vec<String>);

#[derive(Default)]
pub struct GitCache {
    summaries: Flight<PathBuf, Summary>,
    cleanable: Flight<CleanableKey, Cleanable>,
}

impl GitCache {
    /// `repo`의 요약. 쓸 수 있는 결과가 있거나 읽는 중이면 그것을, 아니면 `load`로 한 번 읽는다.
    pub(crate) async fn summary<F, Fut>(&self, repo: PathBuf, now: Instant, load: F) -> Summary
    where
        F: FnOnce() -> Fut,
        Fut: Future<Output = Summary>,
    {
        self.summaries.get(repo, now, TTL, load).await
    }

    /// 정리 가능 목록. [`GitCache::summary`]와 같되 [`CLEANABLE_TTL`].
    pub(crate) async fn cleanable<F, Fut>(
        &self,
        key: CleanableKey,
        now: Instant,
        load: F,
    ) -> Cleanable
    where
        F: FnOnce() -> Fut,
        Fut: Future<Output = Cleanable>,
    {
        self.cleanable.get(key, now, CLEANABLE_TTL, load).await
    }

    /// worktree가 바뀌었다: 모두 버린다. 읽는 중인 것은 기다리던 요청에만 간다.
    pub(crate) fn clear(&self) {
        self.summaries.clear();
        self.cleanable.clear();
    }
}

/// 한 번만 읽고 결과를 나눠 주는 칸. 끝난 시각과 함께 담는다.
type Slot<V> = Arc<OnceCell<(Instant, V)>>;

/// 키마다 읽는 중이거나 끝난 결과 하나.
struct Flight<K, V> {
    slots: Mutex<HashMap<K, Slot<V>>>,
}

impl<K, V> Default for Flight<K, V> {
    fn default() -> Self {
        Flight {
            slots: Mutex::new(HashMap::new()),
        }
    }
}

/// 읽는 중이거나, 끝난 지 `ttl`이 안 됐다.
fn usable<V>(slot: &Slot<V>, now: Instant, ttl: Duration) -> bool {
    slot.get()
        .is_none_or(|(at, _)| now.saturating_duration_since(*at) < ttl)
}

impl<K: Eq + Hash + Clone, V: Clone> Flight<K, V> {
    async fn get<F, Fut>(&self, key: K, now: Instant, ttl: Duration, load: F) -> V
    where
        F: FnOnce() -> Fut,
        Fut: Future<Output = V>,
    {
        let slot = {
            let Ok(mut map) = self.slots.lock() else {
                return load().await;
            };
            match map.get(&key) {
                Some(slot) if usable(slot, now, ttl) => slot.clone(),
                _ => {
                    // 지난 것은 이때 버린다(키 수만큼만 남는다).
                    map.retain(|_, s| usable(s, now, ttl));
                    let slot = Slot::default();
                    map.insert(key, slot.clone());
                    slot
                }
            }
        };
        slot.get_or_init(|| async {
            let value = load().await;
            (Instant::now(), value)
        })
        .await
        .1
        .clone()
    }

    fn clear(&self) {
        if let Ok(mut map) = self.slots.lock() {
            map.clear();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};

    fn ok(changed: usize) -> Summary {
        Summary::Ok(GitSummary {
            branch: Some("main".into()),
            default_base: None,
            last_fetch: None,
            worktrees: Vec::new(),
            changed_files: changed,
            recent_commits: Vec::new(),
        })
    }

    /// `value`를 돌려주며 몇 번 불렸는지 센다.
    fn counting(
        calls: &Arc<AtomicUsize>,
        value: Summary,
    ) -> impl FnOnce() -> std::future::Ready<Summary> {
        let calls = calls.clone();
        move || {
            calls.fetch_add(1, Ordering::SeqCst);
            std::future::ready(value)
        }
    }

    #[tokio::test]
    async fn serves_within_ttl_then_reloads() {
        let c = GitCache::default();
        let calls = Arc::new(AtomicUsize::new(0));
        let repo = PathBuf::from("repo");
        let t0 = Instant::now();
        assert_eq!(
            c.summary(repo.clone(), t0, counting(&calls, ok(1))).await,
            ok(1)
        );
        assert_eq!(
            c.summary(repo.clone(), t0, counting(&calls, ok(2))).await,
            ok(1)
        );
        assert_eq!(calls.load(Ordering::SeqCst), 1);
        let later = Instant::now() + TTL;
        assert_eq!(
            c.summary(repo.clone(), later, counting(&calls, ok(3)))
                .await,
            ok(3)
        );
        assert_eq!(calls.load(Ordering::SeqCst), 2);
        assert_eq!(
            c.summary("other".into(), later, counting(&calls, ok(4)))
                .await,
            ok(4)
        );
    }

    /// 다시 쓰는 시간은 읽기가 끝난 때부터 센다. 오래 걸리는 저장소도 끝난 뒤 `TTL` 동안 캐시를 쓴다.
    #[tokio::test]
    async fn ttl_counts_from_when_the_load_finished() {
        let c = GitCache::default();
        let calls = Arc::new(AtomicUsize::new(0));
        let t0 = Instant::now();
        let slow = {
            let calls = calls.clone();
            move || async move {
                calls.fetch_add(1, Ordering::SeqCst);
                std::thread::sleep(Duration::from_millis(50));
                ok(1)
            }
        };
        assert_eq!(c.summary("repo".into(), t0, slow).await, ok(1));
        // 읽기 시작에서 TTL이 지났지만 끝난 때에서는 아직 안 지났다.
        const EARLY: Duration = Duration::from_millis(10);
        let got = c
            .summary("repo".into(), t0 + TTL + EARLY, counting(&calls, ok(2)))
            .await;
        assert_eq!(got, ok(1));
        assert_eq!(calls.load(Ordering::SeqCst), 1);
    }

    /// git 저장소가 아니라는 결과도 담아 둔다. 요청마다 git 4번 + 1번을 띄우지 않는다.
    #[tokio::test]
    async fn not_git_and_failures_are_cached_too() {
        let c = GitCache::default();
        let calls = Arc::new(AtomicUsize::new(0));
        let t0 = Instant::now();
        for _ in 0..3 {
            let got = c
                .summary("plain".into(), t0, counting(&calls, Summary::NotGit))
                .await;
            assert_eq!(got, Summary::NotGit);
        }
        let fail = || Summary::Failed("boom".into());
        for _ in 0..3 {
            assert_eq!(
                c.summary("bad".into(), t0, counting(&calls, fail())).await,
                fail()
            );
        }
        assert_eq!(calls.load(Ordering::SeqCst), 2);
    }

    /// 같은 저장소를 읽는 중에 온 요청은 git을 다시 띄우지 않고 그 결과를 기다린다.
    #[tokio::test]
    async fn concurrent_requests_for_one_repo_load_once() {
        let c = Arc::new(GitCache::default());
        let calls = Arc::new(AtomicUsize::new(0));
        let (tx, rx) = tokio::sync::oneshot::channel::<()>();
        let t0 = Instant::now();
        let first = {
            let (c, calls) = (c.clone(), calls.clone());
            tokio::spawn(async move {
                c.summary("repo".into(), t0, || async move {
                    calls.fetch_add(1, Ordering::SeqCst);
                    rx.await.ok();
                    ok(1)
                })
                .await
            })
        };
        // 첫 요청이 읽기 시작할 때까지 기다린다.
        while calls.load(Ordering::SeqCst) == 0 {
            tokio::task::yield_now().await;
        }
        let second = {
            let (c, calls) = (c.clone(), calls.clone());
            tokio::spawn(async move { c.summary("repo".into(), t0, counting(&calls, ok(2))).await })
        };
        tokio::task::yield_now().await;
        tx.send(()).unwrap();
        assert_eq!(first.await.unwrap(), ok(1));
        assert_eq!(second.await.unwrap(), ok(1));
        assert_eq!(calls.load(Ordering::SeqCst), 1);
    }

    #[tokio::test]
    async fn clear_drops_everything_and_expired_slots_are_dropped() {
        let c = GitCache::default();
        let calls = Arc::new(AtomicUsize::new(0));
        let t0 = Instant::now();
        c.summary("a".into(), t0, counting(&calls, ok(1))).await;
        c.clear();
        assert_eq!(
            c.summary("a".into(), t0, counting(&calls, ok(2))).await,
            ok(2)
        );

        let later = Instant::now() + TTL * 2;
        c.summary("b".into(), later, counting(&calls, ok(3))).await;
        assert_eq!(
            c.summaries.slots.lock().unwrap().len(),
            1,
            "지난 결과는 남기지 않는다"
        );
    }

    #[tokio::test]
    async fn cleanable_is_keyed_by_live_workspaces() {
        let c = GitCache::default();
        let calls = Arc::new(AtomicUsize::new(0));
        let t0 = Instant::now();
        let load = |v: Cleanable| {
            let calls = calls.clone();
            move || {
                calls.fetch_add(1, Ordering::SeqCst);
                std::future::ready(v)
            }
        };
        let none = (PathBuf::from("p"), Vec::new());
        let one = (PathBuf::from("p"), vec!["c:/p-x".to_owned()]);
        let a = CleanableReport {
            paths: vec![PathBuf::from("p-x")],
            blocked: Vec::new(),
            archived: Vec::new(),
        };
        let empty = CleanableReport::default;
        assert_eq!(
            c.cleanable(none.clone(), t0, load(Ok(a.clone()))).await,
            Ok(a.clone())
        );
        assert_eq!(
            c.cleanable(none.clone(), t0, load(Ok(empty()))).await,
            Ok(a)
        );
        assert_eq!(c.cleanable(one, t0, load(Ok(empty()))).await, Ok(empty()));
        assert_eq!(calls.load(Ordering::SeqCst), 2);
        c.clear();
        assert_eq!(c.cleanable(none, t0, load(Ok(empty()))).await, Ok(empty()));
    }
}
