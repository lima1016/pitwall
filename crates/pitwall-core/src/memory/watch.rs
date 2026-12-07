//! 메모리 파일 변경 감시 (DESIGN.md 6.1 메모리 API 세부, 6.2 `memory.changed`).
//!
//! 프로젝트마다 루트(비재귀), `.claude/`(비재귀), `.claude/` 아래 폴더들(재귀)을 감시한다.
//! `.claude/worktrees/`는 감시하지 않는다: worktree 안 빌드 이벤트가 쏟아져 들어오지 않게 한다(#199).
//! 이벤트 경로는 [`super::check_rel_path`]로 걸러서 REST와 같은 경로 규칙을 쓴다.
//!
//! 이벤트 대기열에는 상한([`QUEUE`])이 있다. 넘치면 버린 이벤트 대신 프로젝트마다 `path`가 빈
//! `memory.changed`를 보낸다(클라이언트는 목록을 다시 읽는다).
//!
//! 이벤트가 몰릴 수 있어서 이벤트 하나마다 하는 일을 줄인다:
//! 루트는 등록할 때 한 번만 정규화하고, 이벤트 경로는 디스크를 보지 않고 조각 비교로 거른다.
//! 감시 상태 잠금은 루트 목록(`Arc`)을 꺼낼 때만 잠깐 잡는다.

use std::collections::{BTreeSet, HashMap};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, RecvTimeoutError, SyncSender, TrySendError};
use std::sync::{Arc, Mutex, MutexGuard, Weak};
use std::time::{Duration, Instant};

use notify::event::{CreateKind, RemoveKind};
use notify::{EventKind, RecommendedWatcher, RecursiveMode, Watcher};

use super::{CLAUDE_DIR, WORKTREES_DIR, check_rel_path, eq_name};
use crate::events::{BoardEvent, EventBus};
use crate::project::{Project, ProjectId};

/// 같은 파일의 연속 이벤트를 모으는 시간.
const DEBOUNCE: Duration = Duration::from_millis(200);
/// 이벤트가 끊이지 않아도 모으기 시작한 뒤 이 시간 안에는 보낸다.
const MAX_DELAY: Duration = Duration::from_secs(1);
/// 처리를 기다리는 이벤트 상한. 넘치면 버리고 전체 다시 확인을 보낸다.
const QUEUE: usize = 4096;

struct Watched {
    /// 등록할 때 한 번 정규화한 루트. 이 경로로 감시를 건다.
    root: PathBuf,
    /// `.claude/` 비재귀 감시를 붙였는가.
    claude: bool,
    /// 재귀 감시를 붙인 `.claude/` 아래 폴더들 (`worktrees` 제외).
    children: Vec<PathBuf>,
}

/// 이벤트 분류에 쓰는 루트 목록 한 줄.
#[derive(Debug, Clone)]
struct Root {
    id: ProjectId,
    root: PathBuf,
}

struct State {
    watcher: RecommendedWatcher,
    projects: HashMap<ProjectId, Watched>,
    /// `projects`의 루트 사본. 이벤트 스레드가 잠금을 오래 잡지 않게 `Arc`로 꺼내 쓴다.
    roots: Arc<[Root]>,
}

impl State {
    /// `.claude`가 진짜 폴더면(링크가 아니면) 비재귀 감시를, 그 아래 진짜 폴더마다(`worktrees` 빼고)
    /// 재귀 감시를 붙인다. 이미 붙어 있으면 다시 붙인다(지웠다 다시 만든 폴더는 Linux에서 감시가 끊긴다).
    fn watch_claude_dir(&mut self, id: &str) {
        let Some(w) = self.projects.get_mut(id) else {
            return;
        };
        let dir = w.root.join(CLAUDE_DIR);
        if w.claude {
            let _ = self.watcher.unwatch(&dir);
            w.claude = false;
        }
        for child in std::mem::take(&mut w.children) {
            let _ = self.watcher.unwatch(&child);
        }
        let is_real_dir = |p: &Path| std::fs::symlink_metadata(p).is_ok_and(|m| m.is_dir());
        if !is_real_dir(&dir)
            || self
                .watcher
                .watch(&dir, RecursiveMode::NonRecursive)
                .is_err()
        {
            return;
        }
        w.claude = true;
        let Ok(entries) = std::fs::read_dir(&dir) else {
            return;
        };
        for entry in entries.flatten() {
            let name = entry.file_name();
            let path = entry.path();
            if eq_name(&name.to_string_lossy(), WORKTREES_DIR) || !is_real_dir(&path) {
                continue;
            }
            if self.watcher.watch(&path, RecursiveMode::Recursive).is_ok() {
                w.children.push(path);
            }
        }
    }

    fn refresh_roots(&mut self) {
        self.roots = self
            .projects
            .iter()
            .map(|(id, w)| Root {
                id: id.clone(),
                root: w.root.clone(),
            })
            .collect();
    }
}

/// 등록된 프로젝트들의 메모리 파일을 감시하고 바뀌면 `memory.changed`를 보낸다.
pub struct MemoryWatcher {
    state: Arc<Mutex<State>>,
}

fn lock(state: &Mutex<State>) -> MutexGuard<'_, State> {
    state.lock().unwrap_or_else(|e| e.into_inner())
}

impl MemoryWatcher {
    pub fn new(bus: EventBus) -> notify::Result<Self> {
        let (tx, rx) = mpsc::sync_channel::<notify::Event>(QUEUE);
        let overflow = Arc::new(AtomicBool::new(false));
        let flag = overflow.clone();
        let watcher = notify::recommended_watcher(move |res: notify::Result<notify::Event>| {
            if let Ok(event) = res {
                forward(&tx, &flag, event);
            }
        })?;
        let state = Arc::new(Mutex::new(State {
            watcher,
            projects: HashMap::new(),
            roots: Arc::from([]),
        }));
        let weak = Arc::downgrade(&state);
        std::thread::Builder::new()
            .name("pitwall-memory-watch".into())
            .spawn(move || run(rx, overflow, weak, bus))
            .map_err(notify::Error::io)?;
        Ok(MemoryWatcher { state })
    }

    /// 감시 대상을 `projects`로 맞춘다. 빠진 프로젝트는 감시를 떼고 새 프로젝트는 붙인다.
    /// 감시를 붙이지 못한 프로젝트와 오류를 돌려준다 (다음 sync에서 다시 시도한다).
    pub fn sync(&self, projects: &[Project]) -> Vec<(ProjectId, notify::Error)> {
        let mut failed = Vec::new();
        let mut st = lock(&self.state);
        let gone: Vec<ProjectId> = st
            .projects
            .keys()
            .filter(|id| !projects.iter().any(|p| &p.id == *id))
            .cloned()
            .collect();
        for id in gone {
            if let Some(w) = st.projects.remove(&id) {
                let _ = st.watcher.unwatch(&w.root);
                if w.claude {
                    let _ = st.watcher.unwatch(&w.root.join(CLAUDE_DIR));
                }
                for child in &w.children {
                    let _ = st.watcher.unwatch(child);
                }
            }
        }
        for p in projects {
            if st.projects.contains_key(&p.id) {
                continue;
            }
            // 한 번만 정규화한다. 이벤트 경로는 이 경로 아래로 오므로 조각 비교만 하면 된다.
            let root = dunce::canonicalize(&p.path).unwrap_or_else(|_| p.path.clone());
            if let Err(e) = st.watcher.watch(&root, RecursiveMode::NonRecursive) {
                failed.push((p.id.clone(), e));
                continue;
            }
            st.projects.insert(
                p.id.clone(),
                Watched {
                    root,
                    claude: false,
                    children: Vec::new(),
                },
            );
            st.watch_claude_dir(&p.id);
        }
        st.refresh_roots();
        failed
    }
}

/// 모으는 중인 이벤트의 보낼 시각. 마지막 이벤트 뒤 `DEBOUNCE`, 늦어도 첫 이벤트 뒤 `MAX_DELAY`.
#[derive(Debug, Default)]
struct Debounce {
    first: Option<Instant>,
    last: Option<Instant>,
}

impl Debounce {
    fn touch(&mut self, now: Instant) {
        self.first.get_or_insert(now);
        self.last = Some(now);
    }

    fn deadline(&self) -> Option<Instant> {
        Some((self.last? + DEBOUNCE).min(self.first? + MAX_DELAY))
    }

    fn reset(&mut self) {
        *self = Debounce::default();
    }
}

/// 감시기 콜백: 대기열에 넣는다. 차 있으면 버리고 넘쳤다고 표시한다(감시기 스레드를 막지 않는다).
fn forward(tx: &SyncSender<notify::Event>, overflow: &AtomicBool, event: notify::Event) {
    if let Err(TrySendError::Full(_)) = tx.try_send(event) {
        overflow.store(true, Ordering::Relaxed);
    }
}

/// 모은 변경을 보낸다. 넘쳤으면(`rescan`) 어떤 파일이 바뀌었는지 모르므로 프로젝트마다 `path`가 빈
/// 이벤트 하나만 보낸다.
fn publish(bus: &EventBus, pending: BTreeSet<(ProjectId, String)>, rescan: bool, roots: &[Root]) {
    if rescan {
        for r in roots {
            bus.publish(BoardEvent::MemoryChanged {
                project_id: r.id.clone(),
                path: String::new(),
            });
        }
        return;
    }
    for (project_id, path) in pending {
        bus.publish(BoardEvent::MemoryChanged { project_id, path });
    }
}

/// 이벤트를 모아 두었다가 보낸다. 감시기가 사라지면 끝난다.
/// 허용되지 않는 경로의 이벤트는 모으는 시간을 늘리지 않는다.
fn run(
    rx: mpsc::Receiver<notify::Event>,
    overflow: Arc<AtomicBool>,
    state: Weak<Mutex<State>>,
    bus: EventBus,
) {
    let mut pending: BTreeSet<(ProjectId, String)> = BTreeSet::new();
    let mut rescan = false;
    let mut debounce = Debounce::default();
    loop {
        let received = match debounce.deadline() {
            Some(at) => rx.recv_timeout(at.saturating_duration_since(Instant::now())),
            None => rx.recv().map_err(|_| RecvTimeoutError::Disconnected),
        };
        match received {
            Ok(event) => {
                let Some(state) = state.upgrade() else { return };
                if collect(&state, &event, &mut pending) {
                    debounce.touch(Instant::now());
                }
                if overflow.swap(false, Ordering::Relaxed) {
                    rescan = true;
                    debounce.touch(Instant::now());
                }
                if debounce.deadline().is_none_or(|at| Instant::now() < at) {
                    continue;
                }
            }
            Err(RecvTimeoutError::Timeout) => {}
            Err(RecvTimeoutError::Disconnected) => return,
        }
        let roots = match state.upgrade() {
            Some(s) => lock(&s).roots.clone(),
            None => return,
        };
        publish(&bus, std::mem::take(&mut pending), rescan, &roots);
        rescan = false;
        debounce.reset();
    }
}

/// 이벤트 경로 분류 결과.
#[derive(Debug, PartialEq, Eq)]
enum Hit {
    /// 프로젝트의 `.claude` 폴더 자체.
    ClaudeDir,
    /// 경로 규칙을 통과한 상대 경로.
    File(String),
}

/// 이벤트 경로가 어느 루트의 무엇인가. 디스크를 보지 않는다.
fn classify(roots: &[Root], path: &Path) -> Option<(usize, Hit)> {
    roots.iter().enumerate().find_map(|(i, r)| {
        let rel = crate::paths::relative_to_lexical(path, &r.root)?;
        if eq_name(&rel, CLAUDE_DIR) {
            Some((i, Hit::ClaudeDir))
        } else if check_rel_path(&rel).is_ok() {
            Some((i, Hit::File(rel)))
        } else {
            None
        }
    })
}

/// 이벤트를 `pending`에 모은다. 메모리 파일 변경을 하나라도 넣었으면 true.
fn collect(
    state: &Mutex<State>,
    event: &notify::Event,
    pending: &mut BTreeSet<(ProjectId, String)>,
) -> bool {
    if matches!(event.kind, EventKind::Access(_)) {
        return false;
    }
    let roots = lock(state).roots.clone();
    let mut added = false;
    for path in &event.paths {
        match classify(&roots, path) {
            Some((i, Hit::ClaudeDir)) => {
                // `.claude`가 새로 생겼거나 다시 만들어졌다. 안의 파일이 바뀌어 폴더 자체의
                // 수정 이벤트가 온 경우(Windows)는 감시가 살아 있으니 건드리지 않는다.
                let id = &roots[i].id;
                let mut st = lock(state);
                let watching = st.projects.get(id).is_some_and(|w| w.claude);
                if matches!(event.kind, EventKind::Create(_)) || !watching {
                    st.watch_claude_dir(id);
                    drop(st);
                    added |= scan_new_dir(&roots[i], path, pending);
                }
            }
            Some((i, Hit::File(rel))) if !is_folder(&event.kind, path) => {
                pending.insert((roots[i].id.clone(), rel));
                added = true;
            }
            Some((i, Hit::File(rel)))
                if matches!(event.kind, EventKind::Create(_)) && rel.matches('/').count() == 1 =>
            {
                // `.claude/` 바로 아래에 새 폴더가 생겼다: 재귀 감시를 다시 붙인다(`worktrees`는 빼고).
                lock(state).watch_claude_dir(&roots[i].id);
                added |= scan_new_dir(&roots[i], path, pending);
            }
            _ => {}
        }
    }
    added
}

/// 새 폴더를 한 번 훑을 때 볼 항목 상한. 넘으면 그만 본다.
const SCAN_MAX: usize = 1000;

/// 감시를 새로 붙인 폴더를 한 번 훑어 메모리 파일을 `pending`에 넣는다. 감시가 붙기 전에
/// 쓴 파일은 이벤트가 오지 않기 때문이다. 링크와 `worktrees`는 따라가지 않는다. 하나라도 넣었으면 true.
fn scan_new_dir(root: &Root, dir: &Path, pending: &mut BTreeSet<(ProjectId, String)>) -> bool {
    let mut added = false;
    let mut stack = vec![dir.to_path_buf()];
    let mut seen = 0;
    while let Some(d) = stack.pop() {
        let Ok(entries) = std::fs::read_dir(&d) else {
            continue;
        };
        for entry in entries.flatten() {
            seen += 1;
            if seen > SCAN_MAX {
                return added;
            }
            let path = entry.path();
            let Some(rel) = crate::paths::relative_to_lexical(&path, &root.root) else {
                continue;
            };
            let Ok(ft) = entry.file_type() else { continue };
            if ft.is_dir() {
                let worktrees = rel
                    .split('/')
                    .nth(1)
                    .is_some_and(|n| eq_name(n, WORKTREES_DIR));
                if !worktrees {
                    stack.push(path);
                }
            } else if ft.is_file() && check_rel_path(&rel).is_ok() {
                pending.insert((root.id.clone(), rel));
                added = true;
            }
        }
    }
    added
}

/// 폴더 이벤트인가. `.claude/` 아래 폴더는 경로 규칙은 통과하지만 메모리 파일이 아니다.
/// 이벤트 종류가 폴더라고 알려 주지 않는 OS(Windows 등)가 있어 지금 폴더인지도 본다.
/// 지워진 폴더는 종류로만 알 수 있어서, 종류를 모르면 알리는 쪽으로 둔다.
fn is_folder(kind: &EventKind, path: &Path) -> bool {
    matches!(
        kind,
        EventKind::Create(CreateKind::Folder) | EventKind::Remove(RemoveKind::Folder)
    ) || std::fs::metadata(path).is_ok_and(|m| m.is_dir())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use tokio::sync::broadcast;

    const WAIT: Duration = Duration::from_secs(10);

    fn project(root: &Path) -> Project {
        let root = crate::paths::normalize(root);
        Project::new(crate::paths::display_name(&root), root)
    }

    /// `want` 경로의 memory.changed가 올 때까지 받는다. 그 사이 받은 경로를 모두 돌려준다.
    fn wait_for(
        rx: &mut broadcast::Receiver<BoardEvent>,
        project: &str,
        want: &str,
    ) -> Vec<String> {
        let deadline = std::time::Instant::now() + WAIT;
        let mut seen = Vec::new();
        while std::time::Instant::now() < deadline {
            match rx.try_recv() {
                Ok(BoardEvent::MemoryChanged { project_id, path }) => {
                    assert_eq!(project_id, project);
                    let done = path == want;
                    seen.push(path);
                    if done {
                        return seen;
                    }
                }
                Ok(_) => {}
                Err(_) => std::thread::sleep(Duration::from_millis(20)),
            }
        }
        panic!("no memory.changed for {want}; saw {seen:?}");
    }

    /// 감시가 실제로 붙을 때까지 조금 기다린다 (macOS FSEvents는 시작이 늦다).
    fn settle() {
        std::thread::sleep(Duration::from_millis(300));
    }

    #[test]
    fn debounce_waits_for_quiet_but_not_forever() {
        let t0 = Instant::now();
        let mut d = Debounce::default();
        assert_eq!(d.deadline(), None);
        d.touch(t0);
        assert_eq!(d.deadline(), Some(t0 + DEBOUNCE));
        // 이벤트가 끊이지 않아도 첫 이벤트 뒤 MAX_DELAY에는 보낸다.
        let mut t = t0;
        while t < t0 + MAX_DELAY * 3 {
            t += Duration::from_millis(50);
            d.touch(t);
            assert!(d.deadline().unwrap() <= t0 + MAX_DELAY, "{t:?}");
        }
        d.reset();
        assert_eq!(d.deadline(), None);
    }

    #[test]
    fn classify_matches_roots_without_touching_disk() {
        let root = if cfg!(windows) {
            PathBuf::from(r"C:\Work\App")
        } else {
            PathBuf::from("/work/app")
        };
        let roots = vec![Root {
            id: "p".into(),
            root: root.clone(),
        }];
        let rel = |p: PathBuf| classify(&roots, &p).map(|(i, r)| (roots[i].id.clone(), r));
        assert_eq!(
            rel(root.join("CLAUDE.md")),
            Some(("p".into(), Hit::File("CLAUDE.md".into())))
        );
        assert_eq!(
            rel(root.join(".claude").join("agents").join("a.md")),
            Some(("p".into(), Hit::File(".claude/agents/a.md".into())))
        );
        assert_eq!(
            rel(root.join(".claude")),
            Some(("p".into(), Hit::ClaudeDir))
        );
        for ignored in [
            root.join("src").join("main.rs"),
            root.join(".claude")
                .join("worktrees")
                .join("w")
                .join("CLAUDE.md"),
            root.join(".claude")
                .join("worktrees")
                .join("w")
                .join("target")
                .join("x.o"),
            root.parent().unwrap().join("other").join("CLAUDE.md"),
        ] {
            assert_eq!(rel(ignored.clone()), None, "{ignored:?}");
        }
        if cfg!(windows) {
            assert_eq!(
                rel(PathBuf::from(r"c:\work\app\claude.md")),
                Some(("p".into(), Hit::File("claude.md".into())))
            );
        }
    }

    /// worktree 체크아웃 안이 계속 바뀌어도 메모리 파일 변경은 늦지 않게 나간다.
    #[test]
    fn worktree_churn_is_ignored_and_does_not_starve_flush() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join("app");
        let target = root
            .join(".claude")
            .join("worktrees")
            .join("feat")
            .join("target");
        fs::create_dir_all(&target).unwrap();
        let p = project(&root);
        let bus = EventBus::default();
        let mut rx = bus.subscribe();
        let w = MemoryWatcher::new(bus).unwrap();
        w.sync(std::slice::from_ref(&p));
        settle();

        let stop = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let churn = {
            let stop = stop.clone();
            let target = target.clone();
            std::thread::spawn(move || {
                let mut i = 0u32;
                while !stop.load(std::sync::atomic::Ordering::Relaxed) {
                    let _ = fs::write(target.join(format!("o{}", i % 50)), i.to_string());
                    i += 1;
                    std::thread::sleep(Duration::from_millis(5));
                }
            })
        };
        std::thread::sleep(Duration::from_millis(100));
        fs::write(root.join("CLAUDE.md"), "x").unwrap();
        let seen = wait_for(&mut rx, &p.id, "CLAUDE.md");
        stop.store(true, std::sync::atomic::Ordering::Relaxed);
        churn.join().unwrap();
        assert!(seen.iter().all(|s| s == "CLAUDE.md"), "{seen:?}");
    }

    #[test]
    fn reports_allowed_files_only() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join("app");
        fs::create_dir_all(root.join(".claude").join("commands")).unwrap();
        fs::create_dir_all(root.join("src")).unwrap();
        let p = project(&root);
        let bus = EventBus::default();
        let mut rx = bus.subscribe();
        let w = MemoryWatcher::new(bus).unwrap();
        w.sync(std::slice::from_ref(&p));
        settle();

        fs::write(root.join("src").join("main.rs"), "x").unwrap();
        fs::write(root.join("README.md"), "x").unwrap();
        fs::write(root.join("CLAUDE.md"), "# hi").unwrap();
        let seen = wait_for(&mut rx, &p.id, "CLAUDE.md");
        assert!(seen.iter().all(|s| s == "CLAUDE.md"), "{seen:?}");

        fs::write(root.join(".claude").join("commands").join("fix.md"), "x").unwrap();
        let seen = wait_for(&mut rx, &p.id, ".claude/commands/fix.md");
        assert!(
            seen.iter().all(|s| s == ".claude/commands/fix.md"),
            "{seen:?}"
        );

        fs::remove_file(root.join("CLAUDE.md")).unwrap();
        wait_for(&mut rx, &p.id, "CLAUDE.md");
    }

    #[test]
    fn folders_under_claude_dir_are_not_reported() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join("app");
        fs::create_dir_all(root.join(".claude")).unwrap();
        let p = project(&root);
        let bus = EventBus::default();
        let mut rx = bus.subscribe();
        let w = MemoryWatcher::new(bus).unwrap();
        w.sync(std::slice::from_ref(&p));
        settle();

        // 폴더는 메모리 파일이 아니다. 같은 묶음에 들어가면 `.claude/agents`가 먼저 나온다.
        fs::create_dir(root.join(".claude").join("agents")).unwrap();
        fs::write(root.join("CLAUDE.md"), "x").unwrap();
        let seen = wait_for(&mut rx, &p.id, "CLAUDE.md");
        assert!(seen.iter().all(|s| s == "CLAUDE.md"), "{seen:?}");
    }

    #[test]
    fn rapid_writes_are_coalesced() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join("app");
        fs::create_dir_all(&root).unwrap();
        let p = project(&root);
        let bus = EventBus::default();
        let mut rx = bus.subscribe();
        let w = MemoryWatcher::new(bus).unwrap();
        w.sync(std::slice::from_ref(&p));
        settle();

        for i in 0..20 {
            fs::write(root.join("CLAUDE.md"), format!("v{i}")).unwrap();
        }
        wait_for(&mut rx, &p.id, "CLAUDE.md");
        std::thread::sleep(DEBOUNCE * 3);
        let extra = std::iter::from_fn(|| rx.try_recv().ok()).count();
        assert!(extra <= 1, "20번 쓰기가 {extra}개 이벤트로 더 나왔다");
    }

    #[test]
    fn claude_dir_created_later_is_watched() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join("app");
        fs::create_dir_all(&root).unwrap();
        let p = project(&root);
        let bus = EventBus::default();
        let mut rx = bus.subscribe();
        let w = MemoryWatcher::new(bus).unwrap();
        w.sync(std::slice::from_ref(&p));
        settle();

        fs::create_dir(root.join(".claude")).unwrap();
        settle();
        fs::write(root.join(".claude").join("settings.json"), "{}").unwrap();
        wait_for(&mut rx, &p.id, ".claude/settings.json");
    }

    /// `.claude/worktrees/`는 감시하지 않는다. 다른 `.claude/` 아래 폴더는 재귀로 감시한다 (#199).
    #[test]
    fn worktrees_dir_is_not_watched() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join("app");
        fs::create_dir_all(root.join(".claude").join("agents")).unwrap();
        fs::create_dir_all(root.join(".claude").join("worktrees").join("feat")).unwrap();
        let p = project(&root);
        let w = MemoryWatcher::new(EventBus::default()).unwrap();
        w.sync(std::slice::from_ref(&p));
        let st = lock(&w.state);
        let watched = &st.projects[&p.id];
        assert!(watched.claude);
        let names: Vec<String> = watched
            .children
            .iter()
            .map(|c| c.file_name().unwrap().to_string_lossy().into_owned())
            .collect();
        assert_eq!(names, ["agents"]);
    }

    /// 감시를 붙인 뒤 `.claude/` 아래에 생긴 폴더의 파일도 알린다.
    #[test]
    fn folder_created_later_under_claude_dir_is_watched() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join("app");
        fs::create_dir_all(root.join(".claude")).unwrap();
        let p = project(&root);
        let bus = EventBus::default();
        let mut rx = bus.subscribe();
        let w = MemoryWatcher::new(bus).unwrap();
        w.sync(std::slice::from_ref(&p));
        settle();

        fs::create_dir(root.join(".claude").join("rules")).unwrap();
        settle();
        fs::write(root.join(".claude").join("rules").join("a.md"), "x").unwrap();
        wait_for(&mut rx, &p.id, ".claude/rules/a.md");
    }

    /// 새 폴더를 만들자마자 쓴 파일도 놓치지 않는다(감시가 붙기 전에 쓴 파일).
    #[test]
    fn file_written_right_after_new_folder_is_reported() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join("app");
        fs::create_dir_all(root.join(".claude")).unwrap();
        let p = project(&root);
        let bus = EventBus::default();
        let mut rx = bus.subscribe();
        let w = MemoryWatcher::new(bus).unwrap();
        w.sync(std::slice::from_ref(&p));
        settle();

        let rules = root.join(".claude").join("rules");
        fs::create_dir(&rules).unwrap();
        fs::write(rules.join("a.md"), "x").unwrap();
        wait_for(&mut rx, &p.id, ".claude/rules/a.md");
    }

    /// `.claude`와 그 아래 폴더를 한꺼번에 만들고 바로 쓴 파일도 알린다.
    #[test]
    fn file_written_right_after_new_claude_dir_is_reported() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join("app");
        fs::create_dir_all(&root).unwrap();
        let p = project(&root);
        let bus = EventBus::default();
        let mut rx = bus.subscribe();
        let w = MemoryWatcher::new(bus).unwrap();
        w.sync(std::slice::from_ref(&p));
        settle();

        let agents = root.join(".claude").join("agents");
        fs::create_dir_all(&agents).unwrap();
        fs::write(agents.join("a.md"), "x").unwrap();
        wait_for(&mut rx, &p.id, ".claude/agents/a.md");
    }

    /// 대기열이 차면 버리고 넘쳤다고 표시한다. 감시기 스레드는 막히지 않는다.
    #[test]
    fn full_queue_drops_and_marks_overflow() {
        let (tx, rx) = mpsc::sync_channel(1);
        let overflow = AtomicBool::new(false);
        forward(&tx, &overflow, notify::Event::new(EventKind::Any));
        assert!(!overflow.load(Ordering::Relaxed));
        forward(&tx, &overflow, notify::Event::new(EventKind::Any));
        assert!(overflow.load(Ordering::Relaxed));
        assert_eq!(rx.try_iter().count(), 1);
    }

    /// 넘쳤으면 모은 경로 대신 프로젝트마다 `path`가 빈 이벤트 하나 (다시 확인).
    #[test]
    fn rescan_publishes_one_empty_path_per_project() {
        let bus = EventBus::default();
        let mut rx = bus.subscribe();
        let roots = [
            Root {
                id: "a".into(),
                root: PathBuf::from("a"),
            },
            Root {
                id: "b".into(),
                root: PathBuf::from("b"),
            },
        ];
        let pending = BTreeSet::from([("a".to_string(), "CLAUDE.md".to_string())]);
        publish(&bus, pending.clone(), true, &roots);
        let got: Vec<_> = std::iter::from_fn(|| rx.try_recv().ok())
            .map(|e| match e {
                BoardEvent::MemoryChanged { project_id, path } => (project_id, path),
                other => panic!("{other:?}"),
            })
            .collect();
        assert_eq!(
            got,
            [("a".into(), String::new()), ("b".into(), String::new())]
        );

        publish(&bus, pending, false, &roots);
        assert!(matches!(
            rx.try_recv(),
            Ok(BoardEvent::MemoryChanged { path, .. }) if path == "CLAUDE.md"
        ));
    }

    #[test]
    fn removed_project_is_no_longer_watched() {
        let dir = tempfile::tempdir().unwrap();
        let a = dir.path().join("a");
        let b = dir.path().join("b");
        fs::create_dir_all(&a).unwrap();
        fs::create_dir_all(&b).unwrap();
        let (pa, pb) = (project(&a), project(&b));
        let bus = EventBus::default();
        let mut rx = bus.subscribe();
        let w = MemoryWatcher::new(bus).unwrap();
        w.sync(&[pa.clone(), pb.clone()]);
        w.sync(std::slice::from_ref(&pb));
        settle();

        fs::write(a.join("CLAUDE.md"), "x").unwrap();
        fs::write(b.join("CLAUDE.md"), "x").unwrap();
        // b의 이벤트가 오기 전에 a의 이벤트가 섞이면 wait_for의 project 검사에서 실패한다.
        wait_for(&mut rx, &pb.id, "CLAUDE.md");
        std::thread::sleep(DEBOUNCE * 3);
        while let Ok(e) = rx.try_recv() {
            assert!(
                !matches!(&e, BoardEvent::MemoryChanged { project_id, .. } if *project_id == pa.id),
                "{e:?}"
            );
        }
    }
}
