//! 파일을 원자적으로 쓴다: 같은 폴더의 임시 파일에 쓰고 디스크에 내린 뒤 이름을 바꿔 끼운다.
//! 중간에 끊기거나 전원이 나가도 반쯤 쓴 파일이 남지 않는다. 설정·기록 파일 저장은 모두 이것을 거친다.

use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, SystemTime};

/// `path`에 `bytes`를 원자적으로 쓴다. 폴더가 없으면 만든다. 실패하면 임시 파일을 지운다.
/// 같은 파일을 동시에 쓰지 않는 것은 부르는 쪽이 맡는다(각 파일은 자기 잠금 아래에서 쓴다).
pub fn write_atomic(path: &Path, bytes: &[u8]) -> io::Result<()> {
    write_atomic_checked(path, bytes, || Ok(()))
}

/// `write_atomic`과 같되, 임시 파일을 디스크에 내린 뒤 이름을 바꾸기 바로 전에 `check`를 부른다.
/// `check`가 실패하면 바꾸지 않고(원래 파일 그대로) 임시 파일을 지운 뒤 그 오류를 돌려준다.
/// 다른 프로그램이 그 사이 원래 파일을 고쳤는지 마지막으로 보는 데 쓴다.
pub fn write_atomic_checked(
    path: &Path,
    bytes: &[u8],
    check: impl FnOnce() -> io::Result<()>,
) -> io::Result<()> {
    write_replacing(path, bytes, true, check)
}

/// `write_atomic`과 같되 디스크에 내리지 않는다(fsync 없음). 전원이 나가면 잃어도 되는 작은 파일용
/// (`jobs.json`): 이름 바꾸기라 반쯤 쓴 파일은 남지 않는다.
pub fn write_replace(path: &Path, bytes: &[u8]) -> io::Result<()> {
    write_replacing(path, bytes, false, || Ok(()))
}

/// 끊긴 쓰기가 `path`에 남긴 1분 넘은 임시 파일을 지운다. 실패는 무시한다.
pub fn remove_leftover_temps(path: &Path) {
    remove_leftovers(path);
}

fn write_replacing(
    path: &Path,
    bytes: &[u8],
    sync: bool,
    check: impl FnOnce() -> io::Result<()>,
) -> io::Result<()> {
    if let Some(dir) = path.parent().filter(|d| !d.as_os_str().is_empty()) {
        std::fs::create_dir_all(dir)?;
    }
    let tmp = temp_path(path);
    let result = (|| {
        {
            let mut file = std::fs::File::create(&tmp)?;
            file.write_all(bytes)?;
            // 이름을 바꾸기 전에 디스크에 내려 둔다.
            if sync {
                file.sync_all()?;
            }
        }
        check()?;
        std::fs::rename(&tmp, path)
    })();
    if result.is_err() {
        let _ = std::fs::remove_file(&tmp);
    } else {
        remove_leftovers(path);
    }
    result
}

/// 이보다 오래된 남의 임시 파일은 끊긴 쓰기가 남긴 것으로 본다.
const LEFTOVER_AGE: Duration = Duration::from_secs(60);

fn file_name(path: &Path) -> String {
    path.file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_else(|| "file".to_owned())
}

/// `<이름>.<pid>-<번호>.tmp`. 같은 폴더라 이름 바꾸기가 한 볼륨 안에서 끝나고, 쓰기마다 이름이 달라
/// 두 쓰기가 서로의 임시 파일을 덮지 않는다.
fn temp_path(path: &Path) -> PathBuf {
    static SEQ: AtomicU64 = AtomicU64::new(0);
    let n = SEQ.fetch_add(1, Ordering::Relaxed);
    let name = file_name(path);
    path.with_file_name(format!("{name}.{}-{n}.tmp", std::process::id()))
}

/// 앞 쓰기가 끊겨 남긴 같은 파일의 임시 파일 중 1분 넘은 것을 지운다: 예전 고정 이름 `<이름>.tmp`와
/// `<이름>.<pid>-<번호>.tmp`. 막 생긴 것은 다른 프로그램(예전 버전)이 쓰는 중일 수 있어 둔다.
/// 실패해도 무시한다(다음 쓰기가 다시 본다).
fn remove_leftovers(path: &Path) {
    let Some(dir) = path.parent() else {
        return;
    };
    let dir = if dir.as_os_str().is_empty() {
        Path::new(".")
    } else {
        dir
    };
    let name = file_name(path);
    let Ok(entries) = std::fs::read_dir(dir) else {
        return;
    };
    let now = SystemTime::now();
    for entry in entries.flatten() {
        let entry_name = entry.file_name().to_string_lossy().into_owned();
        let Some(rest) = entry_name.strip_prefix(&name) else {
            continue;
        };
        let ours = rest == ".tmp"
            || rest
                .strip_prefix('.')
                .and_then(|r| r.strip_suffix(".tmp"))
                .and_then(|mid| mid.split_once('-'))
                .is_some_and(|(a, b)| is_digits(a) && is_digits(b));
        let old = entry
            .metadata()
            .and_then(|m| m.modified())
            .is_ok_and(|m| now.duration_since(m).is_ok_and(|age| age > LEFTOVER_AGE));
        let leftover = ours && old;
        if leftover && entry.file_type().is_ok_and(|t| t.is_file()) {
            let _ = std::fs::remove_file(entry.path());
        }
    }
}

fn is_digits(s: &str) -> bool {
    !s.is_empty() && s.bytes().all(|c| c.is_ascii_digit())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn writes_and_replaces_without_leaving_temp_files() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("sub").join("a.toml");
        write_atomic(&path, b"one").unwrap();
        write_atomic(&path, b"two").unwrap();
        assert_eq!(std::fs::read(&path).unwrap(), b"two");
        let names: Vec<_> = std::fs::read_dir(path.parent().unwrap())
            .unwrap()
            .flatten()
            .map(|e| e.file_name())
            .collect();
        assert_eq!(names, vec![std::ffi::OsString::from("a.toml")]);
    }

    /// fsync 없는 쓰기도 바꿔 끼우고 임시 파일을 남기지 않는다.
    #[test]
    fn write_replace_replaces_without_temp_files() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("jobs.json");
        write_replace(&path, b"one").unwrap();
        write_replace(&path, b"two").unwrap();
        assert_eq!(std::fs::read(&path).unwrap(), b"two");
        assert_eq!(std::fs::read_dir(dir.path()).unwrap().count(), 1);
    }

    /// 쓰기에 실패하면 원래 파일은 그대로고 임시 파일도 남지 않는다.
    #[test]
    fn failed_write_keeps_original() {
        let dir = tempfile::tempdir().unwrap();
        // 대상 자리에 폴더가 있으면 이름 바꾸기가 실패한다.
        let path = dir.path().join("taken");
        std::fs::create_dir(&path).unwrap();
        std::fs::write(path.join("keep"), b"x").unwrap();
        assert!(write_atomic(&path, b"new").is_err());
        assert!(path.join("keep").is_file());
        let count = std::fs::read_dir(dir.path()).unwrap().count();
        assert_eq!(count, 1, "임시 파일이 남았다");
    }

    /// 끊긴 쓰기가 남긴 임시 파일(예전 고정 이름, 1분 넘은 pid 이름)은 다음 쓰기가 치운다.
    /// 막 생긴 다른 쓰기의 임시 파일과 다른 파일의 임시 파일은 건드리지 않는다.
    #[test]
    fn leftover_temp_files_are_cleaned() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("c.toml");
        let legacy = dir.path().join("c.toml.tmp");
        let stale = dir.path().join("c.toml.999999-0.tmp");
        let fresh = dir.path().join("c.toml.999998-0.tmp");
        let fresh_legacy = dir.path().join("d.toml.tmp");
        let other = dir.path().join("d.toml.999999-0.tmp");
        for f in [&legacy, &stale, &fresh, &other, &fresh_legacy] {
            std::fs::write(f, b"garbage").unwrap();
        }
        let old = std::time::SystemTime::now() - std::time::Duration::from_secs(3600);
        for f in [&legacy, &stale, &other] {
            let file = std::fs::OpenOptions::new().write(true).open(f).unwrap();
            file.set_modified(old).unwrap();
        }
        write_atomic(&path, b"ok").unwrap();
        assert!(!legacy.exists());
        assert!(!stale.exists());
        assert!(fresh.exists());
        assert!(other.exists());
        assert_eq!(std::fs::read(&path).unwrap(), b"ok");
        // 막 생긴 예전 고정 이름(`<이름>.tmp`)은 예전 버전이 쓰는 중일 수 있어 남긴다.
        write_atomic(&dir.path().join("d.toml"), b"ok").unwrap();
        assert!(fresh_legacy.exists());
    }

    /// 임시 파일 이름은 쓰기마다 다르다(같은 파일을 두 곳에서 써도 서로의 임시 파일을 덮지 않는다).
    #[test]
    fn temp_names_are_unique() {
        let path = Path::new("x").join("a.json");
        let a = temp_path(&path);
        let b = temp_path(&path);
        assert_ne!(a, b);
        let name = a.file_name().unwrap().to_string_lossy().into_owned();
        assert!(
            name.starts_with("a.json.") && name.ends_with(".tmp"),
            "{name}"
        );
    }

    /// 이름을 바꾸기 직전 확인이 실패하면 원래 파일은 그대로고 임시 파일도 남지 않는다.
    #[test]
    fn failed_check_keeps_original() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("s.json");
        std::fs::write(&path, b"old").unwrap();
        let r = write_atomic_checked(&path, b"new", || Err(io::Error::other("changed")));
        assert!(r.is_err());
        assert_eq!(std::fs::read(&path).unwrap(), b"old");
        assert_eq!(std::fs::read_dir(dir.path()).unwrap().count(), 1);
    }
}
