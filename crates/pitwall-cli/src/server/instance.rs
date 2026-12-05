//! 서버 한 개만 뜨게 하는 잠금 (`~/.pitwall/server.lock`, DESIGN.md 5장 "서버 한 개").
//!
//! 서버는 시작하자마자 이 파일을 혼자만 쓸 수 있게 열고(Windows: 읽기만 공유, 그 밖: 파일 잠금)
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

/// 공유 위반이면 이 간격으로 이만큼 다시 해 본다(약 250ms). 백신·백업 도구가 잠깐 혼자 연 경우.
#[cfg(windows)]
const SHARING_RETRIES: u32 = 5;
#[cfg(windows)]
const SHARING_RETRY_EVERY: std::time::Duration = std::time::Duration::from_millis(50);

/// 쓰기 권한으로 열고 읽기만 공유한다. 다른 서버(쓰기 권한 요청)는 공유 위반으로 막히고, 읽기로 연
/// 백신·색인기(보통 모두 공유)는 막지도 막히지도 않는다. 공유 위반이 이어지면 다른 서버로 본다.
#[cfg(windows)]
fn open_exclusive(path: &Path) -> io::Result<Option<InstanceLock>> {
    use std::os::windows::fs::OpenOptionsExt;
    /// 다른 프로세스가 이미 열어 둔 파일 (`ERROR_SHARING_VIOLATION`).
    const ERROR_SHARING_VIOLATION: i32 = 32;
    const FILE_SHARE_READ: u32 = 0x1;
    let mut tries = 0;
    loop {
        match std::fs::OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .truncate(false)
            .share_mode(FILE_SHARE_READ)
            .open(path)
        {
            Ok(file) => return Ok(Some(InstanceLock { _file: file })),
            Err(e) if e.raw_os_error() == Some(ERROR_SHARING_VIOLATION) => {
                if tries >= SHARING_RETRIES {
                    return Ok(None);
                }
                tries += 1;
                std::thread::sleep(SHARING_RETRY_EVERY);
            }
            Err(e) => return Err(e),
        }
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

    /// 백신·색인기처럼 읽기로 잠깐 연 프로그램이 있어도 잠금은 잡힌다(전에는 "이미 실행 중"이 됐다).
    #[cfg(windows)]
    #[test]
    fn reader_with_shared_handle_does_not_block() {
        use std::os::windows::fs::OpenOptionsExt;
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("server.lock");
        std::fs::write(&path, "").unwrap();
        let scanner = std::fs::OpenOptions::new()
            .read(true)
            .share_mode(7)
            .open(&path)
            .unwrap();
        let lock = acquire(&path).unwrap();
        assert!(lock.is_some());
        drop(scanner);
    }

    /// 다른 프로그램이 잠깐 혼자 열었다 닫으면 몇 번 다시 해 보고 잡는다.
    #[cfg(windows)]
    #[test]
    fn brief_exclusive_open_is_retried() {
        use std::os::windows::fs::OpenOptionsExt;
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("server.lock");
        let held = std::fs::OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .truncate(false)
            .share_mode(0)
            .open(&path)
            .unwrap();
        let release = std::thread::spawn(move || {
            std::thread::sleep(std::time::Duration::from_millis(80));
            drop(held);
        });
        assert!(acquire(&path).unwrap().is_some());
        release.join().unwrap();
    }
}
