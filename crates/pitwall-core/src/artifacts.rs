//! worktree 빌드 결과를 메인 폴더로 복사.
//!
//! 서버가 1초마다 [`ArtifactSync::tick`]을 부른다. 대상 폴더(`build/libs`, `target`) 바로 아래
//! `.jar`·`.war` 일반 파일의 크기·수정 시각만 보고, 바뀐 뒤 한 번 더 그대로면(쓰기 끝남)
//! 메인 폴더의 같은 상대 경로로 복사한다. 처음 본 파일은 기준으로만 삼는다.
//! 링크(junction)는 쓰지 않는다: `git worktree remove`가 링크를 따라가 메인 파일을 지운다.

use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::time::SystemTime;

use crate::paths::{compare_key, is_link};
use crate::project::{Project, ProjectId};

/// 보는 폴더 (worktree 기준, `/` 구분).
pub const DIRS: [&str; 2] = ["build/libs", "target"];
/// 복사하는 확장자 (소문자 비교).
pub const EXTS: [&str; 2] = ["jar", "war"];

/// 복사 대상 worktree 하나.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Target {
    pub project_id: ProjectId,
    /// 세션 workspace (연결된 worktree).
    pub worktree: PathBuf,
    /// 프로젝트 메인 폴더.
    pub main: PathBuf,
}

/// 복사 한 건의 결과.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Copied {
    pub project_id: ProjectId,
    /// 파일 이름.
    pub file: String,
    /// 프로젝트 기준 폴더 (`build/libs`, `target`).
    pub dir: String,
    /// 복사한(하려던) 곳.
    pub dest: PathBuf,
    /// 있으면 복사하지 못했다.
    pub error: Option<String>,
}

/// 파일 크기와 수정 시각.
type Stamp = (u64, Option<SystemTime>);

struct Watched {
    target: Target,
    /// 처음 볼 때 연결된 worktree였는가([`is_linked_worktree`]). 아니면 훑지 않는다.
    linked: bool,
    /// 마지막으로 처리한(기준이거나 복사한) 모습. 키는 `<dir>/<file>`.
    seen: HashMap<String, Stamp>,
    /// 바뀐 뒤 아직 한 번 더 보지 못한 모습.
    pending: HashMap<String, Stamp>,
}

/// 대상 worktree별 상태. 서버가 하나를 들고 1초마다 [`tick`](Self::tick)을 부른다.
#[derive(Default)]
pub struct ArtifactSync {
    watched: HashMap<String, Watched>,
}

/// 연결된 worktree인가: `<dir>/.git`이 파일이다 (메인 체크아웃은 폴더).
pub fn is_linked_worktree(dir: &Path) -> bool {
    fs::symlink_metadata(dir.join(".git")).is_ok_and(|m| m.is_file())
}

/// 복사 후보: 끝나지 않은 owned 세션의 (프로젝트, `workspace`)([`Board::live_owned_workspaces`]) 중
/// 등록된 프로젝트의 것. 파일 시스템은 보지 않는다. 메인 폴더와 같은 곳과 연결된 worktree가 아닌 곳은
/// [`ArtifactSync::tick`]이 건너뛴다.
///
/// [`Board::live_owned_workspaces`]: crate::session::registry::Board::live_owned_workspaces
pub fn targets(owned: &[(ProjectId, PathBuf)], projects: &[Project]) -> Vec<Target> {
    owned
        .iter()
        .filter_map(|(pid, workspace)| {
            let main = &projects.iter().find(|p| &p.id == pid)?.path;
            Some(Target {
                project_id: pid.clone(),
                worktree: workspace.clone(),
                main: main.clone(),
            })
        })
        .collect()
}

impl ArtifactSync {
    pub fn new() -> Self {
        Self::default()
    }

    /// 지금 대상 목록으로 한 번 확인한다. 새 대상은 기준만 잡고, 빠진 대상은 잊는다.
    /// 같은 worktree가 두 번 오면 먼저 온 것만 쓴다. worktree와 메인이 같은 곳이면 건너뛴다.
    pub fn tick(&mut self, targets: &[Target]) -> Vec<Copied> {
        let mut keep = HashSet::new();
        let mut out = Vec::new();
        for t in targets {
            let key = compare_key(&t.worktree);
            if key == compare_key(&t.main) || !keep.insert(key.clone()) {
                continue;
            }
            match self.watched.get_mut(&key) {
                Some(w) if w.target == *t => {
                    if w.linked {
                        w.step(&mut out);
                    }
                }
                _ => {
                    // `.git`은 처음 볼 때 한 번만 본다.
                    let linked = is_linked_worktree(&t.worktree);
                    let seen = if linked {
                        scan(&t.worktree)
                    } else {
                        HashMap::new()
                    };
                    self.watched.insert(
                        key,
                        Watched {
                            target: t.clone(),
                            linked,
                            seen,
                            pending: HashMap::new(),
                        },
                    );
                }
            }
        }
        self.watched.retain(|k, _| keep.contains(k));
        out
    }
}

impl Watched {
    fn step(&mut self, out: &mut Vec<Copied>) {
        let now = scan(&self.target.worktree);
        self.seen.retain(|k, _| now.contains_key(k));
        self.pending.retain(|k, _| now.contains_key(k));
        for (rel, stamp) in now {
            if self.seen.get(&rel) == Some(&stamp) {
                self.pending.remove(&rel);
                continue;
            }
            if self.pending.get(&rel) != Some(&stamp) {
                self.pending.insert(rel, stamp); // 바뀌었다: 다음 확인까지 그대로인지 본다.
                continue;
            }
            self.pending.remove(&rel);
            self.seen.insert(rel.clone(), stamp);
            out.push(copy_one(&self.target, &rel));
        }
    }
}

/// 대상 폴더들의 `.jar`·`.war` 일반 파일. 폴더가 없거나 못 읽으면 그 폴더는 비어 있다.
fn scan(worktree: &Path) -> HashMap<String, Stamp> {
    let mut found = HashMap::new();
    for dir in DIRS {
        let Ok(entries) = fs::read_dir(worktree.join(dir)) else {
            continue;
        };
        for e in entries.flatten() {
            let Ok(meta) = fs::symlink_metadata(e.path()) else {
                continue;
            };
            if !meta.is_file() {
                continue;
            }
            let name = e.file_name().to_string_lossy().into_owned();
            if !has_ext(&name) {
                continue;
            }
            found.insert(format!("{dir}/{name}"), (meta.len(), meta.modified().ok()));
        }
    }
    found
}

/// 메인 폴더 아래 `dir` 조각들(`build`, `build/libs`) 중 링크·정션이 있으면 오류. 따라가 메인 밖에 쓰지 않는다.
fn no_link_below(main: &Path, dir: &str) -> std::io::Result<()> {
    let mut p = main.to_path_buf();
    for part in dir.split('/').filter(|s| !s.is_empty()) {
        p.push(part);
        if fs::symlink_metadata(&p).is_ok_and(|md| is_link(&md)) {
            return Err(std::io::Error::other(
                "the destination folder is a link or junction",
            ));
        }
    }
    Ok(())
}

fn has_ext(name: &str) -> bool {
    Path::new(name)
        .extension()
        .map(|e| e.to_string_lossy().to_lowercase())
        .is_some_and(|e| EXTS.contains(&e.as_str()))
}

/// `rel`(`<dir>/<file>`)을 메인 폴더 같은 경로로 복사한다. 임시 이름으로 복사한 뒤 이름을 바꿔 끼운다.
fn copy_one(t: &Target, rel: &str) -> Copied {
    let (dir, file) = rel.rsplit_once('/').unwrap_or(("", rel));
    let dest_dir = dir.split('/').fold(t.main.clone(), |p, part| p.join(part));
    let dest = dest_dir.join(file);
    let src = dir
        .split('/')
        .fold(t.worktree.clone(), |p, part| p.join(part))
        .join(file);
    let tmp = dest_dir.join(format!(".{file}.pitwall-tmp"));
    let result = no_link_below(&t.main, dir)
        .and_then(|()| fs::create_dir_all(&dest_dir))
        .and_then(|()| fs::copy(&src, &tmp))
        .and_then(|_| {
            fs::rename(&tmp, &dest).inspect_err(|_| {
                let _ = fs::remove_file(&tmp);
            })
        });
    if result.is_err() {
        let _ = fs::remove_file(&tmp);
    }
    Copied {
        project_id: t.project_id.clone(),
        file: file.to_string(),
        dir: dir.to_string(),
        dest,
        error: result.err().map(|e| e.to_string()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Fx {
        _dir: tempfile::TempDir,
        main: PathBuf,
        wt: PathBuf,
    }

    fn fx() -> Fx {
        let dir = tempfile::tempdir().unwrap();
        let main = dir.path().join("app");
        let wt = dir.path().join("app-monza");
        fs::create_dir_all(main.join(".git")).unwrap();
        fs::create_dir_all(&wt).unwrap();
        fs::write(wt.join(".git"), "gitdir: x").unwrap();
        Fx {
            _dir: dir,
            main,
            wt,
        }
    }

    fn target(f: &Fx) -> Target {
        Target {
            project_id: "p1".into(),
            worktree: f.wt.clone(),
            main: f.main.clone(),
        }
    }

    fn put(root: &Path, rel: &str, body: &str) {
        let p = root.join(rel);
        fs::create_dir_all(p.parent().unwrap()).unwrap();
        fs::write(p, body).unwrap();
    }

    #[test]
    fn targets_are_owned_workspaces_of_known_projects() {
        let f = fx();
        let project = Project {
            id: "p1".into(),
            name: "app".into(),
            path: f.main.clone(),
        };
        let owned = [
            ("p1".to_owned(), f.wt.clone()),   // 대상
            ("gone".to_owned(), f.wt.clone()), // 없는 프로젝트
        ];
        let got = targets(&owned, std::slice::from_ref(&project));
        assert_eq!(
            got,
            [Target {
                project_id: "p1".into(),
                worktree: f.wt.clone(),
                main: f.main.clone(),
            }]
        );
    }

    /// 연결된 worktree가 아니면(`.git` 파일 없음) 훑지도 복사하지도 않는다. `.git`은 처음 볼 때만 본다.
    #[test]
    fn non_linked_workspace_is_not_copied() {
        let f = fx();
        let plain = f.main.parent().unwrap().join("plain");
        fs::create_dir_all(&plain).unwrap();
        let t = [Target {
            project_id: "p1".into(),
            worktree: plain.clone(),
            main: f.main.clone(),
        }];
        let mut s = ArtifactSync::new();
        s.tick(&t);
        put(&plain, "build/libs/app.jar", "v1");
        s.tick(&t);
        assert!(s.tick(&t).is_empty());
        assert!(!f.main.join("build/libs/app.jar").exists());
    }

    /// 메인 쪽 대상 폴더가 링크(정션)면 따라가 복사하지 않는다.
    #[test]
    fn linked_destination_folder_is_not_followed() {
        let f = fx();
        let outside = f.main.parent().unwrap().join("outside");
        fs::create_dir_all(&outside).unwrap();
        fs::create_dir_all(f.main.join("build")).unwrap();
        crate::paths::make_link(&outside, &f.main.join("build").join("libs"));
        let t = [target(&f)];
        let mut s = ArtifactSync::new();
        s.tick(&t);
        put(&f.wt, "build/libs/app.jar", "v1");
        s.tick(&t);
        let got = s.tick(&t);
        assert_eq!(got.len(), 1);
        assert!(got[0].error.is_some());
        assert!(!outside.join("app.jar").exists(), "링크 너머에 썼다");
    }

    #[test]
    fn linked_worktree_has_git_file() {
        let f = fx();
        assert!(is_linked_worktree(&f.wt));
        assert!(!is_linked_worktree(&f.main));
        assert!(!is_linked_worktree(&f.main.join("nope")));
    }

    #[test]
    fn copies_new_jar_after_it_stays_the_same_for_one_tick() {
        let f = fx();
        let t = [target(&f)];
        let mut s = ArtifactSync::new();
        assert!(s.tick(&t).is_empty(), "첫 확인은 기준만");
        put(&f.wt, "build/libs/app-1.0.jar", "v1");
        assert!(s.tick(&t).is_empty(), "바뀐 직후에는 기다린다");
        let got = s.tick(&t);
        assert_eq!(got.len(), 1);
        assert_eq!(got[0].file, "app-1.0.jar");
        assert_eq!(got[0].dir, "build/libs");
        assert_eq!(got[0].project_id, "p1");
        assert_eq!(got[0].error, None);
        let dest = f.main.join("build").join("libs").join("app-1.0.jar");
        assert_eq!(got[0].dest, dest);
        assert_eq!(fs::read_to_string(&dest).unwrap(), "v1");
        assert!(s.tick(&t).is_empty(), "그대로면 다시 복사하지 않는다");
        assert!(
            !f.main.join("build/libs/.app-1.0.jar.pitwall-tmp").exists(),
            "임시 파일이 남지 않는다"
        );
    }

    #[test]
    fn existing_files_at_first_tick_are_not_copied() {
        let f = fx();
        put(&f.wt, "build/libs/old.jar", "old");
        let t = [target(&f)];
        let mut s = ArtifactSync::new();
        s.tick(&t);
        s.tick(&t);
        assert!(s.tick(&t).is_empty());
        assert!(!f.main.join("build/libs/old.jar").exists());
    }

    #[test]
    fn rebuilt_jar_overwrites_main_copy() {
        let f = fx();
        put(&f.main, "build/libs/app.jar", "main-old");
        let t = [target(&f)];
        let mut s = ArtifactSync::new();
        s.tick(&t);
        put(&f.wt, "build/libs/app.jar", "first");
        s.tick(&t);
        assert_eq!(s.tick(&t).len(), 1);
        put(&f.wt, "build/libs/app.jar", "second build");
        assert!(s.tick(&t).is_empty());
        assert_eq!(s.tick(&t).len(), 1);
        assert_eq!(
            fs::read_to_string(f.main.join("build/libs/app.jar")).unwrap(),
            "second build"
        );
    }

    #[test]
    fn maven_target_war_and_case_are_copied_other_files_are_not() {
        let f = fx();
        let t = [target(&f)];
        let mut s = ArtifactSync::new();
        s.tick(&t);
        put(&f.wt, "target/web.WAR", "w");
        put(&f.wt, "target/notes.txt", "n");
        put(&f.wt, "target/classes/inner.jar", "i");
        put(&f.wt, "build/other/x.jar", "x");
        s.tick(&t);
        let got = s.tick(&t);
        assert_eq!(
            got.iter().map(|c| c.file.as_str()).collect::<Vec<_>>(),
            ["web.WAR"]
        );
        assert!(f.main.join("target/web.WAR").exists());
        assert!(!f.main.join("target/notes.txt").exists());
    }

    #[test]
    fn worktree_same_as_main_is_skipped_and_dropped_targets_are_forgotten() {
        let f = fx();
        let same = Target {
            project_id: "p1".into(),
            worktree: f.main.clone(),
            main: f.main.clone(),
        };
        let mut s = ArtifactSync::new();
        s.tick(std::slice::from_ref(&same));
        put(&f.main, "build/libs/a.jar", "a");
        s.tick(std::slice::from_ref(&same));
        assert!(s.tick(std::slice::from_ref(&same)).is_empty());

        let t = [target(&f)];
        s.tick(&t);
        s.tick(&[]); // 세션이 끝났다: 잊는다.
        put(&f.wt, "build/libs/b.jar", "b");
        s.tick(&t); // 다시 대상이 되면 지금 파일이 기준이다.
        assert!(s.tick(&t).is_empty());
        assert!(!f.main.join("build/libs/b.jar").exists());
    }

    #[test]
    fn failed_copy_reports_error_once() {
        let f = fx();
        // 메인 쪽 `build`가 파일이라 폴더를 만들 수 없다.
        fs::write(f.main.join("build"), "not a dir").unwrap();
        let t = [target(&f)];
        let mut s = ArtifactSync::new();
        s.tick(&t);
        put(&f.wt, "build/libs/app.jar", "v1");
        s.tick(&t);
        let got = s.tick(&t);
        assert_eq!(got.len(), 1);
        assert!(got[0].error.is_some());
        assert!(s.tick(&t).is_empty(), "같은 파일은 다시 시도하지 않는다");
    }
}
