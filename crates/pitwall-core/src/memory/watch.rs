//! 메모리 파일 변경 감시 (DESIGN.md 6.1 메모리 API 세부, 6.2 `memory.changed`).
//!
//! 프로젝트마다 루트(비재귀)와 `.claude/`(재귀)를 감시한다. 이벤트 경로는
//! [`super::rel_path_of`]로 걸러서 REST와 같은 경로 규칙을 쓴다.

use std::collections::{BTreeSet, HashMap};
use std::path::{Path, PathBuf};
use std::sync::mpsc::{self, RecvTimeoutError};
use std::sync::{Arc, Mutex, MutexGuard, Weak};
use std::time::Duration;

use notify::event::{CreateKind, RemoveKind};
use notify::{EventKind, RecommendedWatcher, RecursiveMode, Watcher};

use super::{CLAUDE_DIR, rel_path_of};
use crate::events::{BoardEvent, EventBus};
use crate::project::{Project, ProjectId};

/// 같은 파일의 연속 이벤트를 모으는 시간.
const DEBOUNCE: Duration = Duration::from_millis(200);

struct Watched {
    root: PathBuf,
    /// `.claude/` 재귀 감시를 붙였는가.
    claude: bool,
}

struct State {
    watcher: RecommendedWatcher,
    projects: HashMap<ProjectId, Watched>,
}

impl State {
    /// `.claude`가 진짜 폴더면(링크가 아니면) 재귀 감시를 붙인다. 이미 붙어 있으면 다시 붙인다
    /// (지웠다 다시 만든 폴더는 Linux에서 감시가 끊긴다).
    fn watch_claude_dir(&mut self, id: &str) {
        let Some(w) = self.projects.get_mut(id) else {
            return;
        };
        let dir = w.root.join(CLAUDE_DIR);
        if w.claude {
            let _ = self.watcher.unwatch(&dir);
            w.claude = false;
        }
        let is_real_dir = std::fs::symlink_metadata(&dir).is_ok_and(|m| m.is_dir());
        if is_real_dir && self.watcher.watch(&dir, RecursiveMode::Recursive).is_ok() {
            w.claude = true;
        }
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
        let (tx, rx) = mpsc::channel::<notify::Event>();
        let watcher = notify::recommended_watcher(move |res: notify::Result<notify::Event>| {
            if let Ok(event) = res {
                let _ = tx.send(event);
            }
        })?;
        let state = Arc::new(Mutex::new(State {
            watcher,
            projects: HashMap::new(),
        }));
        let weak = Arc::downgrade(&state);
        std::thread::Builder::new()
            .name("pitwall-memory-watch".into())
            .spawn(move || run(rx, weak, bus))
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
            }
        }
        for p in projects {
            if st.projects.contains_key(&p.id) {
                continue;
            }
            if let Err(e) = st.watcher.watch(&p.path, RecursiveMode::NonRecursive) {
                failed.push((p.id.clone(), e));
                continue;
            }
            st.projects.insert(
                p.id.clone(),
                Watched {
                    root: p.path.clone(),
                    claude: false,
                },
            );
            st.watch_claude_dir(&p.id);
        }
        failed
    }
}

/// 이벤트를 모아 두었다가 조용해지면 보낸다. 감시기가 사라지면 끝난다.
fn run(rx: mpsc::Receiver<notify::Event>, state: Weak<Mutex<State>>, bus: EventBus) {
    let mut pending: BTreeSet<(ProjectId, String)> = BTreeSet::new();
    loop {
        match rx.recv_timeout(DEBOUNCE) {
            Ok(event) => {
                let Some(state) = state.upgrade() else { return };
                collect(&state, &event, &mut pending);
            }
            Err(RecvTimeoutError::Timeout) => {
                for (project_id, path) in std::mem::take(&mut pending) {
                    bus.publish(BoardEvent::MemoryChanged { project_id, path });
                }
            }
            Err(RecvTimeoutError::Disconnected) => return,
        }
    }
}

fn collect(
    state: &Mutex<State>,
    event: &notify::Event,
    pending: &mut BTreeSet<(ProjectId, String)>,
) {
    if matches!(event.kind, EventKind::Access(_)) {
        return;
    }
    let mut st = lock(state);
    let roots: Vec<(ProjectId, PathBuf)> = st
        .projects
        .iter()
        .map(|(id, w)| (id.clone(), w.root.clone()))
        .collect();
    for path in &event.paths {
        for (id, root) in &roots {
            if is_claude_dir(root, path) {
                // `.claude`가 새로 생겼거나 다시 만들어졌다. 안의 파일이 바뀌어 폴더 자체의
                // 수정 이벤트가 온 경우(Windows)는 감시가 살아 있으니 건드리지 않는다.
                let watching = st.projects.get(id).is_some_and(|w| w.claude);
                if matches!(event.kind, EventKind::Create(_)) || !watching {
                    st.watch_claude_dir(id);
                }
            } else if let Some(rel) = rel_path_of(root, path)
                && !is_folder(&event.kind, path)
            {
                pending.insert((id.clone(), rel));
            }
        }
    }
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

fn is_claude_dir(root: &Path, path: &Path) -> bool {
    crate::paths::relative_to(path, root).is_some_and(|rel| {
        if cfg!(windows) {
            rel.eq_ignore_ascii_case(CLAUDE_DIR)
        } else {
            rel == CLAUDE_DIR
        }
    })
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
