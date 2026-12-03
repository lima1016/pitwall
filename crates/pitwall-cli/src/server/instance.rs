//! 서버 한 개만 뜨게 하는 잠금 (`~/.pitwall/server.lock`, DESIGN.md 5장 "서버 한 개").
//!
//! 서버는 시작하자마자 이 파일을 혼자만 쓸 수 있게 열고(Windows: 공유 모드 0, 그 밖: 파일 잠금)
//! 프로세스가 끝날 때까지 쥐고 있다. 강제 종료·크래시여도 OS가 풀어 준다.
//! 못 열면 다른 서버가 쥐고 있는 것이다. `runtime.json` 확인 → bind 사이의 경합이 없다.

use std::fs::File;
use std::io;
use std::path::{Path, PathBuf};

/// 잠금 파일 위치: `runtime.json`과 같은 폴더.
pub fn lock_path(runtime_path: &Path) -> PathBuf {
    runtime_path.with_file_name("server.lock")
}

/// 쥐고 있는 동안 다른 서버가 시작하지 못한다. 버리면(프로세스가 끝나면) 풀린다.
#[derive(Debug)]
pub struct InstanceLock {
    _file: File,
}

/// 잠금을 잡는다. 다른 서버가 쥐고 있으면 `Ok(None)`. 폴더가 없으면 만든다.
pub fn acquire(path: &Path) -> io::Result<Option<InstanceLock>> {
    if let Some(dir) = path.parent().filter(|d| !d.as_os_str().is_empty()) {
        std::fs::create_dir_all(dir)?;
    }
    open_exclusive(path)
}

#[cfg(windows)]
fn open_exclusive(path: &Path) -> io::Result<Option<InstanceLock>> {
    use std::os::windows::fs::OpenOptionsExt;
    /// 다른 프로세스가 이미 열어 둔 파일 (`ERROR_SHARING_VIOLATION`).
    const ERROR_SHARING_VIOLATION: i32 = 32;
    match std::fs::OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .share_mode(0)
        .open(path)
    {
        Ok(file) => Ok(Some(InstanceLock { _file: file })),
        Err(e) if e.raw_os_error() == Some(ERROR_SHARING_VIOLATION) => Ok(None),
        Err(e) => Err(e),
    }
}

#[cfg(not(windows))]
fn open_exclusive(path: &Path) -> io::Result<Option<InstanceLock>> {
    let file = std::fs::OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .open(path)?;
    match file.try_lock() {
        Ok(()) => Ok(Some(InstanceLock { _file: file })),
        Err(std::fs::TryLockError::WouldBlock) => Ok(None),
        Err(std::fs::TryLockError::Error(e)) => Err(e),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn second_lock_fails_until_first_is_released() {
        let dir = tempfile::tempdir().unwrap();
        let path = lock_path(&dir.path().join("home").join("runtime.json"));
        assert_eq!(path, dir.path().join("home").join("server.lock"));

        let first = acquire(&path).unwrap().expect("처음에는 잡힌다");
        assert!(acquire(&path).unwrap().is_none(), "다른 서버가 쥐고 있다");
        drop(first);
        assert!(acquire(&path).unwrap().is_some(), "놓으면 다시 잡힌다");
    }
}
