//! 서버 로그 파일.
//! `<pitwall_home>/logs/server.log`에 쓰고, 넘치면 `server.log.1` 하나로 돌린다.
//! 새 의존성 없이 `tracing_subscriber` writer로 붙인다. 쓰기에 실패해도 서버는 계속 돈다.

use std::fs::{self, File, OpenOptions};
use std::io::{self, Write};
use std::path::{Path, PathBuf};

/// 파일 하나의 최대 크기. 넘으면 `.1`로 돌린다.
pub const MAX_BYTES: u64 = 5 * 1024 * 1024;

/// 기본 로그 파일 위치.
pub fn default_path() -> PathBuf {
    pitwall_core::paths::pitwall_home()
        .join("logs")
        .join("server.log")
}

/// 크기가 넘으면 이전 파일 하나만 남기고 새로 쓰는 로그 파일.
pub struct RotatingFile {
    path: PathBuf,
    max: u64,
    file: Option<File>,
    len: u64,
}

impl RotatingFile {
    /// 폴더가 없으면 만든다. 이어 쓴다.
    pub fn open(path: PathBuf, max: u64) -> io::Result<Self> {
        if let Some(dir) = path.parent() {
            fs::create_dir_all(dir)?;
        }
        let file = append(&path)?;
        let len = file.metadata()?.len();
        Ok(RotatingFile {
            path,
            max,
            file: Some(file),
            len,
        })
    }

    /// 지금 파일을 `.1`로 옮기고 새 파일을 연다. 옮기지 못하면 지금 파일에 계속 쓴다.
    fn rotate(&mut self) {
        // Windows는 열린 파일 이름을 바꾸지 못하므로 먼저 닫는다.
        self.file = None;
        let old = rotated(&self.path);
        let _ = fs::remove_file(&old);
        let _ = fs::rename(&self.path, &old);
        self.file = append(&self.path).ok();
        // 옮기지 못했어도 다시 상한만큼 쓴 뒤에 시도한다 (쓸 때마다 시도하지 않게).
        self.len = 0;
    }

    /// 닫혀 있는 파일을 다시 연다(폴더가 없어졌으면 만든다). 못 열면 그대로 둔다.
    fn reopen(&mut self) {
        if let Some(dir) = self.path.parent() {
            let _ = fs::create_dir_all(dir);
        }
        if let Ok(file) = append(&self.path) {
            self.len = file.metadata().map(|m| m.len()).unwrap_or(0);
            self.file = Some(file);
        }
    }
}

impl Write for RotatingFile {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        if self.file.is_none() {
            self.reopen();
        }
        if self.len > 0 && self.len + buf.len() as u64 > self.max {
            self.rotate();
        }
        let Some(file) = self.file.as_mut() else {
            // 파일을 열 수 없으면 버린다. 로그 때문에 서버가 멈추면 안 된다.
            return Ok(buf.len());
        };
        let n = file.write(buf)?;
        self.len += n as u64;
        Ok(n)
    }

    fn flush(&mut self) -> io::Result<()> {
        match self.file.as_mut() {
            Some(file) => file.flush(),
            None => Ok(()),
        }
    }
}

fn append(path: &Path) -> io::Result<File> {
    OpenOptions::new().create(true).append(true).open(path)
}

/// `server.log` → `server.log.1`.
pub fn rotated(path: &Path) -> PathBuf {
    let mut name = path.as_os_str().to_owned();
    name.push(".1");
    PathBuf::from(name)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn read(path: &Path) -> String {
        fs::read_to_string(path).unwrap_or_default()
    }

    #[test]
    fn rotates_into_a_single_previous_file() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("logs").join("server.log");
        let mut f = RotatingFile::open(path.clone(), 10).unwrap();
        f.write_all(b"12345678").unwrap();
        f.write_all(b"abcdefgh").unwrap();
        f.flush().unwrap();
        assert_eq!(read(&path), "abcdefgh");
        assert_eq!(read(&rotated(&path)), "12345678");

        f.write_all(b"ZZZZ").unwrap();
        f.flush().unwrap();
        assert_eq!(read(&path), "ZZZZ", "이전 파일은 하나만 남는다");
        assert_eq!(read(&rotated(&path)), "abcdefgh");
        assert!(!dir.path().join("logs").join("server.log.1.1").exists());
    }

    #[test]
    fn appends_to_existing_file_and_counts_its_size() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("server.log");
        fs::write(&path, "0123456789").unwrap();
        let mut f = RotatingFile::open(path.clone(), 12).unwrap();
        f.write_all(b"xyz").unwrap();
        f.flush().unwrap();
        assert_eq!(read(&path), "xyz", "이미 있던 크기도 센다");
        assert_eq!(read(&rotated(&path)), "0123456789");
    }

    /// 돌리다가 새 파일을 못 열었어도 다음 쓰기에서 다시 연다 (재시작까지 로그를 버리지 않는다).
    #[test]
    fn reopens_after_a_failed_open() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("logs").join("server.log");
        let mut f = RotatingFile::open(path.clone(), 100).unwrap();
        f.write_all(
            b"one
",
        )
        .unwrap();
        f.file = None;
        fs::remove_dir_all(dir.path().join("logs")).unwrap();
        f.write_all(
            b"two
",
        )
        .unwrap();
        f.flush().unwrap();
        assert_eq!(
            read(&path),
            "two
"
        );
    }

    #[test]
    fn a_single_write_larger_than_the_limit_is_kept() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("server.log");
        let mut f = RotatingFile::open(path.clone(), 4).unwrap();
        f.write_all(b"long line").unwrap();
        f.flush().unwrap();
        assert_eq!(read(&path), "long line");
        assert!(!rotated(&path).exists());
    }
}
