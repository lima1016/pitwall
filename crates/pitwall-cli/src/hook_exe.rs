//! hook 전용 실행 파일 사본.
//!
//! Claude Code는 이벤트마다 hook 명령으로 pitwall을 실행한다. Windows는 실행 중인 exe를 덮어쓰지
//! 못하게 하므로, hook이 서버 exe를 직접 가리키면 빌드·업데이트가 "Access is denied"로 부딪힌다.
//! 그래서 hook은 pitwall 홈의 `bin/pitwall-hook(.exe)` 사본을 실행하고, 서버가 켜질 때 이 사본을
//! 서버 exe 옆의 작은 hook exe(crate `pitwall-hook`, 없으면 서버 exe 자신)와 같게 맞춘다. 새 사본(`.new`)을 옆에 쓰고 한 번의 이름 바꾸기로 덮는다. 사본이 실행
//! 중이라 막히면 잠깐 다시 해 보고, 그래도 안 되면 실행 중인 사본을 `.old`로 옮기고 놓는다 (DESIGN.md 4.1).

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
    // 한 번의 이름 바꾸기(Windows `MoveFileEx` + 덮어쓰기)로 바꾼다: 사본 경로가 비는 순간이 없다.
    // 사본이 실행 중이면 막히므로(hook 하나는 짧다) 잠깐 다시 해 본다.
    let mut tries = 0;
    let busy = loop {
        match fs::rename(&tmp, &dest) {
            Ok(()) => return Ok(dest),
            Err(_) if dest.exists() && tries < REPLACE_TRIES => {
                tries += 1;
                std::thread::sleep(REPLACE_WAIT);
            }
            Err(e) if dest.exists() => break e,
            Err(e) => {
                let _ = fs::remove_file(&tmp);
                return Err(e);
            }
        }
    };
    // 계속 실행 중이면(statusline 체인 등) 옛 사본 버전이 다음 시작까지 남지 않게, 실행 중인 사본을
    // `.old`로 옮기고(실행 중이어도 이름 바꾸기는 된다) 새 사본을 놓는다. 그 사이의 짧은 틈은 이때만 생긴다.
    let old = dir.join(format!("{FILE_NAME}.{stamp}.old"));
    if let Err(e) = fs::rename(&dest, &old) {
        let _ = fs::remove_file(&tmp);
        tracing::warn!("hook executable copy is in use, keeping the old one: {busy}; {e}");
        return Ok(dest);
    }
    if let Err(e) = fs::rename(&tmp, &dest) {
        let _ = fs::rename(&old, &dest);
        let _ = fs::remove_file(&tmp);
        return Err(e);
    }
    // 옛 사본이 아직 실행 중이면 지금은 못 지운다. 다음 시작 때 지운다.
    remove_leftovers(&dir);
    Ok(dest)
}

/// 실행 중인 사본 위로 바꾸기를 다시 해 보는 횟수와 간격(합쳐 약 0.3초).
const REPLACE_TRIES: u32 = 10;
const REPLACE_WAIT: std::time::Duration = std::time::Duration::from_millis(30);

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
/// 사본의 원본은 `exe` 옆의 작은 hook exe(`pitwall-hook.exe`, crate `pitwall-hook`)가 이 서버와 같은
/// 빌드(빌드 표시가 같음)일 때 그것, 아니면 `exe` 자신.
pub fn for_hooks(exe: PathBuf, home: &Path) -> PathBuf {
    let small = exe.with_file_name(FILE_NAME);
    let src = if same_build(&small) { &small } else { &exe };
    match ensure(src, home) {
        Ok(copy) => pitwall_core::paths::normalize(&copy),
        Err(e) => {
            tracing::warn!(
                "could not prepare the hook executable copy, hooks use the server exe: {e}"
            );
            exe
        }
    }
}

/// `path`(작은 hook exe)에 이 서버와 같은 빌드 표시([`pitwall_hook::BUILD_MARKER`])가 있는지. 없으면 false.
fn same_build(path: &Path) -> bool {
    let marker = pitwall_hook::BUILD_MARKER.as_bytes();
    fs::read(path).is_ok_and(|bytes| bytes.windows(marker.len()).any(|w| w == marker))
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

    /// 사본이 오래 실행 중이면(statusline 체인은 5초까지) 덮기가 계속 막힌다. 그래도 이번에 바꾼다:
    /// 실행 중인 사본을 `.old`로 옮기고(Windows도 허용) 새 사본을 놓는다. `.old`는 다음 시작 때 지운다.
    /// Windows에서만 의미가 있다(실행 중인 exe 위로 이름 바꾸기가 막힌다).
    #[cfg(windows)]
    #[test]
    fn long_running_copy_is_moved_aside_and_replaced() {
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
        ensure(&sys.join("WHERE.EXE"), &home).unwrap();
        let names: Vec<_> = fs::read_dir(home.join("bin"))
            .unwrap()
            .flatten()
            .map(|e| e.file_name().to_string_lossy().into_owned())
            .collect();
        assert_eq!(names, vec![FILE_NAME.to_owned()]);
    }

    /// 짧게 실행 중인 사본(hook 하나는 수십 ms)은 기다렸다가 한 번의 이름 바꾸기로 바꾼다.
    #[cfg(windows)]
    #[test]
    fn briefly_running_copy_is_replaced_atomically() {
        let sys = PathBuf::from(std::env::var("SystemRoot").unwrap()).join("System32");
        let dir = tempfile::tempdir().unwrap();
        let home = dir.path().join("home");
        let dest = ensure(&sys.join("WHERE.EXE"), &home).unwrap();
        let mut running = std::process::Command::new(&dest)
            .args(["/?"])
            .stdout(std::process::Stdio::null())
            .spawn()
            .unwrap();
        let replaced = ensure(&sys.join("PING.EXE"), &home).unwrap();
        running.wait().unwrap();
        assert_eq!(replaced, dest);
        assert!(same_content(&sys.join("PING.EXE"), &dest).unwrap());
    }

    #[test]
    fn missing_source_falls_back_to_the_given_exe() {
        let dir = tempfile::tempdir().unwrap();
        let missing = dir.path().join("nope.exe");
        assert_eq!(for_hooks(missing.clone(), dir.path()), missing);
    }

    /// 서버 exe 옆에 작은 hook exe(`pitwall-hook.exe`, 릴리스 zip에 함께 든다)가 있으면 그것을 사본으로.
    #[test]
    fn small_hook_exe_next_to_the_server_is_copied() {
        let dir = tempfile::tempdir().unwrap();
        let install = dir.path().join("install");
        fs::create_dir_all(&install).unwrap();
        let server = install.join("pitwall.exe");
        fs::write(&server, b"big server").unwrap();
        let home = dir.path().join("home");
        // 옆에 없으면(개발 빌드 등) 서버 exe를 복사한다(예전 동작).
        let copy = for_hooks(server.clone(), &home);
        assert_eq!(fs::read(&copy).unwrap(), b"big server");
        // 다른 빌드의 hook exe(표시가 없거나 다름, 개발 중 다시 빌드하지 않은 것)는 쓰지 않는다.
        fs::write(install.join(FILE_NAME), b"small hook, old build").unwrap();
        let copy = for_hooks(server.clone(), &home);
        assert_eq!(fs::read(&copy).unwrap(), b"big server");
        let same_build = [
            b"small hook ".as_slice(),
            pitwall_hook::BUILD_MARKER.as_bytes(),
        ]
        .concat();
        fs::write(install.join(FILE_NAME), &same_build).unwrap();
        let copy = for_hooks(server, &home);
        assert_eq!(fs::read(&copy).unwrap(), same_build);
    }
}
