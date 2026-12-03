//! 파일을 원자적으로 쓴다: 같은 폴더의 임시 파일에 쓰고 디스크에 내린 뒤 이름을 바꿔 끼운다.
//! 중간에 끊기거나 전원이 나가도 반쯤 쓴 파일이 남지 않는다. 설정·기록 파일 저장은 모두 이것을 거친다.

use std::io::{self, Write};
use std::path::{Path, PathBuf};

/// `path`에 `bytes`를 원자적으로 쓴다. 폴더가 없으면 만든다. 실패하면 임시 파일을 지운다.
/// 같은 파일을 동시에 쓰지 않는 것은 부르는 쪽이 맡는다(각 파일은 자기 잠금 아래에서 쓴다).
pub fn write_atomic(path: &Path, bytes: &[u8]) -> io::Result<()> {
    if let Some(dir) = path.parent().filter(|d| !d.as_os_str().is_empty()) {
        std::fs::create_dir_all(dir)?;
    }
    let tmp = temp_path(path);
    let result = (|| {
        {
            let mut file = std::fs::File::create(&tmp)?;
            file.write_all(bytes)?;
            // 이름을 바꾸기 전에 디스크에 내려 둔다.
            file.sync_all()?;
        }
        std::fs::rename(&tmp, path)
    })();
    if result.is_err() {
        let _ = std::fs::remove_file(&tmp);
    }
    result
}

/// `<이름>.tmp`. 같은 폴더라 이름 바꾸기가 한 볼륨 안에서 끝난다. 이름이 늘 같아서
/// 앞 쓰기가 끊겨 남은 임시 파일도 다음 쓰기가 덮어쓰고 치운다.
fn temp_path(path: &Path) -> PathBuf {
    let name = path
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_else(|| "file".to_owned());
    path.with_file_name(format!("{name}.tmp"))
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

    /// 끊긴 쓰기가 남긴 임시 파일은 다음 쓰기가 덮어쓰고 치운다.
    #[test]
    fn leftover_temp_file_is_replaced() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("c.toml");
        let tmp = dir.path().join("c.toml.tmp");
        std::fs::write(&tmp, b"garbage").unwrap();
        write_atomic(&path, b"ok").unwrap();
        assert!(!tmp.exists());
        assert_eq!(std::fs::read(&path).unwrap(), b"ok");
    }
}
