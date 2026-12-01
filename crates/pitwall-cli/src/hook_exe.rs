//! hook 전용 실행 파일 사본 (DESIGN.md 4.1 "hook 실행 파일").
//!
//! Claude Code는 이벤트마다 hook 명령으로 pitwall을 실행한다. Windows는 실행 중인 exe를 덮어쓰지
//! 못하게 하므로, hook이 서버 exe를 직접 가리키면 빌드·업데이트가 "Access is denied"로 부딪힌다.
//! 그래서 hook은 pitwall 홈의 `bin/pitwall-hook(.exe)` 사본을 실행하고, 서버가 켜질 때 이 사본을
//! 자기 exe와 같게 맞춘다. 실행 중인 사본은 이름을 바꿔 치우고(Windows도 허용) 새 사본을 놓는다.

use std::fs::{self, File};
use std::io::{self, Read};
use std::path::{Path, PathBuf};

/// 사본 파일 이름.
pub const FILE_NAME: &str = if cfg!(windows) {
    "pitwall-hook.exe"
} else {
    "pitwall-hook"
};

/// 교체하다 남은 파일 표시(`<이름>.<숫자>.new` / `.old`).
const LEFTOVER: [&str; 2] = [".new", ".old"];

/// `<home>/bin/<FILE_NAME>`을 `src`와 같은 내용으로 맞추고 그 경로를 돌려준다.
/// 이미 같으면 쓰지 않는다. 실패하면 기존 사본은 그대로 남는다.
pub fn ensure(src: &Path, home: &Path) -> io::Result<PathBuf> {
    let dir = home.join("bin");
    fs::create_dir_all(&dir)?;
    let dest = dir.join(FILE_NAME);
    remove_leftovers(&dir);
    if same_content(src, &dest)? {
        return Ok(dest);
    }
    let stamp = format!(
        "{}.{}",
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0)
    );
    let tmp = dir.join(format!("{FILE_NAME}.{stamp}.new"));
    fs::copy(src, &tmp)?;
    let old = dir.join(format!("{FILE_NAME}.{stamp}.old"));
    let moved = if dest.exists() {
        // 실행 중이어도 이름 바꾸기는 된다. 지우기·덮어쓰기는 안 된다.
        if let Err(e) = fs::rename(&dest, &old) {
            let _ = fs::remove_file(&tmp);
            return Err(e);
        }
        true
    } else {
        false
    };
    if let Err(e) = fs::rename(&tmp, &dest) {
        if moved {
            let _ = fs::rename(&old, &dest);
        }
        let _ = fs::remove_file(&tmp);
        return Err(e);
    }
    // 옛 사본이 아직 실행 중이면 지금은 못 지운다. 다음 시작 때 지운다.
    remove_leftovers(&dir);
    Ok(dest)
}

/// 남은 `.new`/`.old` 파일을 지운다. 실행 중이라 못 지우는 것은 그대로 둔다.
fn remove_leftovers(dir: &Path) {
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    for entry in entries.flatten() {
        let name = entry.file_name();
        let name = name.to_string_lossy();
        if name.starts_with(&format!("{FILE_NAME}.")) && LEFTOVER.iter().any(|s| name.ends_with(s))
        {
            let _ = fs::remove_file(entry.path());
        }
    }
}

/// 두 파일 내용이 같은지. `b`가 없으면 false.
fn same_content(a: &Path, b: &Path) -> io::Result<bool> {
    let Ok(mb) = fs::metadata(b) else {
        return Ok(false);
    };
    if fs::metadata(a)?.len() != mb.len() {
        return Ok(false);
    }
    let (mut fa, mut fb) = (File::open(a)?, File::open(b)?);
    let (mut ba, mut bb) = (vec![0u8; 64 * 1024], vec![0u8; 64 * 1024]);
    loop {
        let n = read_full(&mut fa, &mut ba)?;
        let m = read_full(&mut fb, &mut bb)?;
        if n != m || ba[..n] != bb[..m] {
            return Ok(false);
        }
        if n == 0 {
            return Ok(true);
        }
    }
}

fn read_full(f: &mut File, buf: &mut [u8]) -> io::Result<usize> {
    let mut n = 0;
    while n < buf.len() {
        match f.read(&mut buf[n..])? {
            0 => break,
            k => n += k,
        }
    }
    Ok(n)
}

/// hook 명령에 넣을 실행 파일: 사본을 맞추고 그 경로. 사본을 못 만들면 `exe` 그대로(예전 동작).
pub fn for_hooks(exe: PathBuf, home: &Path) -> PathBuf {
    match ensure(&exe, home) {
        Ok(copy) => pitwall_core::paths::normalize(&copy),
        Err(e) => {
            tracing::warn!(
                "could not prepare the hook executable copy, hooks use the server exe: {e}"
            );
            exe
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn setup(content: &[u8]) -> (tempfile::TempDir, PathBuf, PathBuf) {
        let dir = tempfile::tempdir().unwrap();
        let src = dir.path().join("pitwall-src.exe");
        fs::write(&src, content).unwrap();
        let home = dir.path().join("home");
        (dir, src, home)
    }

    #[test]
    fn copies_into_home_bin() {
        let (_d, src, home) = setup(b"v1");
        let dest = ensure(&src, &home).unwrap();
        assert_eq!(dest, home.join("bin").join(FILE_NAME));
        assert_eq!(fs::read(&dest).unwrap(), b"v1");
    }

    #[test]
    fn same_content_is_not_rewritten() {
        let (_d, src, home) = setup(b"same");
        let dest = ensure(&src, &home).unwrap();
        let before = fs::metadata(&dest).unwrap().modified().unwrap();
        std::thread::sleep(std::time::Duration::from_millis(20));
        ensure(&src, &home).unwrap();
        assert_eq!(fs::metadata(&dest).unwrap().modified().unwrap(), before);
    }

    #[test]
    fn changed_content_replaces_and_leaves_no_leftovers() {
        let (_d, src, home) = setup(b"old build");
        ensure(&src, &home).unwrap();
        fs::write(&src, b"new build, longer").unwrap();
        let dest = ensure(&src, &home).unwrap();
        assert_eq!(fs::read(&dest).unwrap(), b"new build, longer");
        let names: Vec<_> = fs::read_dir(home.join("bin"))
            .unwrap()
            .flatten()
            .map(|e| e.file_name().to_string_lossy().into_owned())
            .collect();
        assert_eq!(names, vec![FILE_NAME.to_owned()]);
    }

    #[test]
    fn same_length_different_bytes_is_replaced() {
        let (_d, src, home) = setup(b"aaaa");
        ensure(&src, &home).unwrap();
        fs::write(&src, b"aaab").unwrap();
        assert_eq!(fs::read(ensure(&src, &home).unwrap()).unwrap(), b"aaab");
    }

    #[test]
    fn old_leftovers_are_cleaned_up() {
        let (_d, src, home) = setup(b"x");
        let bin = home.join("bin");
        fs::create_dir_all(&bin).unwrap();
        fs::write(bin.join(format!("{FILE_NAME}.1.2.old")), b"o").unwrap();
        fs::write(bin.join(format!("{FILE_NAME}.1.2.new")), b"n").unwrap();
        fs::write(bin.join("unrelated.txt"), b"keep").unwrap();
        ensure(&src, &home).unwrap();
        assert!(!bin.join(format!("{FILE_NAME}.1.2.old")).exists());
        assert!(!bin.join(format!("{FILE_NAME}.1.2.new")).exists());
        assert!(bin.join("unrelated.txt").exists());
    }

    /// 실제로 실행 중인 사본도 바꿀 수 있다(이 모듈이 있는 이유). Windows에서만 의미가 있다.
    #[cfg(windows)]
    #[test]
    fn replaces_the_copy_while_it_is_running() {
        let sys = PathBuf::from(std::env::var("SystemRoot").unwrap()).join("System32");
        let dir = tempfile::tempdir().unwrap();
        let home = dir.path().join("home");
        let dest = ensure(&sys.join("PING.EXE"), &home).unwrap();
        let mut running = std::process::Command::new(&dest)
            .args(["-n", "4", "127.0.0.1"])
            .stdout(std::process::Stdio::null())
            .spawn()
            .unwrap();
        // 실행 중이면 덮어쓰기는 막힌다.
        assert!(fs::write(&dest, b"x").is_err());
        let replaced = ensure(&sys.join("WHERE.EXE"), &home).unwrap();
        assert_eq!(replaced, dest);
        assert!(same_content(&sys.join("WHERE.EXE"), &dest).unwrap());
        running.wait().unwrap();
        // 옛 사본(.old)은 다음 실행 때 지워진다.
        ensure(&sys.join("WHERE.EXE"), &home).unwrap();
        let leftovers = fs::read_dir(home.join("bin")).unwrap().count();
        assert_eq!(leftovers, 1);
    }

    #[test]
    fn missing_source_falls_back_to_the_given_exe() {
        let dir = tempfile::tempdir().unwrap();
        let missing = dir.path().join("nope.exe");
        assert_eq!(for_hooks(missing.clone(), dir.path()), missing);
    }
}
