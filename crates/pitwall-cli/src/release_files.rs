//! 릴리스가 설치 폴더 맨 위에 두는 이름과 설치 목록(DESIGN.md M6.10). 제거(`uninstall`)와 업데이트(`update`)는
//! pitwall 것만 옮기고 지운다: zip에 맨 위 폴더가 없어 다운로드 폴더 같은 곳에 풀었을 수 있다.
//! 설치 목록(`pitwall-files.txt`)이 있으면 거기 적힌 이름 중 릴리스 이름만, 없으면(옛 설치본) 릴리스 이름 전부가 pitwall 것이다.
//! 이름을 바꾸면 install.ps1·release.yml 목록도 같이 바꾼다(테스트가 본다). 이름은 빼지 않는다: 옛 목록 파일이 그 이름을 적고 있다.

use std::fs;
use std::io::{self, Write};
use std::path::Path;

/// 교체 뒤 띄우는 앱. 업데이트는 이것을 처음에 빼고 마지막에 넣는다.
pub const APP_EXE: &str = "pitwall_app.exe";

/// 통째로 pitwall 것인 폴더(Flutter `data`). 이 아래만 들어가 지운다.
pub const DATA_DIR: &str = "data";

/// 설치 목록: install.ps1과 업데이트가 넣은 맨 위 이름을 한 줄씩 적는다. zip에는 없다.
pub const MANIFEST: &str = "pitwall-files.txt";

/// 릴리스 이름. `uninstall.ps1`은 zip에 없고 install.ps1이 쓴다(업데이트 준비가 `new`에 복사해 둔다).
pub const NAMES: [&str; 13] = [
    APP_EXE,
    "pitwall.exe",
    "pitwall-hook.exe",
    "flutter_windows.dll",
    "msvcp140.dll",
    "vcruntime140.dll",
    "vcruntime140_1.dll",
    // 새 ConPTY(Microsoft `Microsoft.Windows.Console.ConPTY`). portable-pty가 실행 파일 옆의 것을 먼저 연다.
    "conpty.dll",
    "OpenConsole.exe",
    "LICENSE",
    "uninstall.ps1",
    DATA_DIR,
    MANIFEST,
];

/// pitwall 실행 파일. 설치 폴더 아래 다른 프로그램은 끄거나 기다리지 않는다.
/// `OpenConsole.exe`는 세션마다 서버가 띄우는 터미널 호스트다.
const OWN_EXES: [&str; 4] = [
    "pitwall.exe",
    APP_EXE,
    "pitwall-hook.exe",
    "OpenConsole.exe",
];

/// 설치 목록 상한. 이보다 크면 깨진 것으로 보고 앞부분만 읽는다.
const MANIFEST_MAX: usize = 4 * 1024;

/// 프로세스 이름이 pitwall 실행 파일인지(대소문자 무시).
pub fn is_own_exe(name: &str) -> bool {
    OWN_EXES.iter().any(|e| name.eq_ignore_ascii_case(e))
}

/// 릴리스 이름이면 그 표기(`NAMES`의 것)를 돌려준다(대소문자 무시).
pub fn release_name(name: &str) -> Option<&'static str> {
    NAMES.iter().copied().find(|k| k.eq_ignore_ascii_case(name))
}

/// `dir`에서 pitwall 것으로 보는 릴리스 이름(`NAMES` 차례). 설치 목록이 없으면 전부(옛 설치본),
/// 있으면 거기 적힌 이름과 릴리스 이름의 교집합과 목록 파일 자신. 깨졌거나 목록 밖 이름은 버린다.
/// 목록 읽기가 실패하면 교체·삭제를 중단한다.
pub fn owned(dir: &Path) -> io::Result<Vec<&'static str>> {
    let path = dir.join(MANIFEST);
    match fs::symlink_metadata(&path) {
        Ok(m) if m.is_file() => {}
        Ok(_) => return Err(io::Error::from(io::ErrorKind::InvalidData)),
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(NAMES.to_vec()),
        Err(e) => return Err(e),
    };
    let bytes = fs::read(path)?;
    let text = String::from_utf8_lossy(&bytes[..bytes.len().min(MANIFEST_MAX)]);
    let listed: Vec<&'static str> = text
        .lines()
        .filter_map(|l| release_name(l.trim_start_matches('\u{feff}').trim()))
        .collect();
    Ok(NAMES
        .iter()
        .copied()
        .filter(|n| *n == MANIFEST || listed.contains(n))
        .collect())
}

/// 설치 목록을 쓴다: `names`(목록 파일 자신 포함)를 한 줄씩. 다른 이름에 다 쓴 뒤 바꿔치기한다.
pub fn write_manifest<'a>(dir: &Path, names: impl IntoIterator<Item = &'a str>) -> io::Result<()> {
    let mut text = String::new();
    for n in names.into_iter().chain([MANIFEST]) {
        if !text.lines().any(|l| l == n) {
            text.push_str(n);
            text.push_str("\r\n");
        }
    }
    let tmp = dir.join(format!("{MANIFEST}.tmp"));
    let mut f = fs::File::create(&tmp)?;
    f.write_all(text.as_bytes())?;
    f.sync_all()?;
    drop(f);
    fs::rename(tmp, dir.join(MANIFEST))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::BTreeSet;

    /// `text`에서 `start`로 시작하는 문장(줄 끝 `,`이면 다음 줄로 이어짐)의 작은따옴표 이름들.
    fn quoted_after(text: &str, start: &str) -> BTreeSet<String> {
        let at = text.find(start).unwrap_or_else(|| panic!("{start} 없음"));
        let mut out = BTreeSet::new();
        for line in text[at..].lines() {
            out.extend(line.split('\'').skip(1).step_by(2).map(str::to_owned));
            if !line.trim_end().ends_with(',') {
                break;
            }
        }
        out
    }

    fn names_without(skip: &[&str]) -> BTreeSet<String> {
        NAMES
            .iter()
            .filter(|n| !skip.contains(n))
            .map(|n| n.to_string())
            .collect()
    }

    /// 제거·업데이트(여기), install.ps1(설치 검사·옛 제거 스크립트), release.yml(릴리스 검사) 목록이 같다.
    #[test]
    fn lists_in_install_ps1_and_release_yml_match() {
        let install = include_str!("../../../install.ps1");
        let release = include_str!("../../../.github/workflows/release.yml");
        assert_eq!(
            quoted_after(install, "$releaseNames = @("),
            names_without(&[])
        );
        assert_eq!(
            quoted_after(install, "$files = "),
            names_without(&[DATA_DIR]),
            "옛 제거 스크립트는 data를 따로 지운다"
        );
        assert_eq!(
            quoted_after(release, "$known = "),
            names_without(&["uninstall.ps1", MANIFEST]),
            "uninstall.ps1과 설치 목록은 zip에 없다"
        );
    }

    /// 새 ConPTY 두 파일도 pitwall 것이고, 세션의 터미널 호스트(`OpenConsole.exe`)는 끄거나 기다릴 대상이다.
    #[test]
    fn conpty_files_belong_to_pitwall() {
        assert_eq!(release_name("CONPTY.DLL"), Some("conpty.dll"));
        assert_eq!(release_name("openconsole.exe"), Some("OpenConsole.exe"));
        assert!(is_own_exe("openconsole.exe"));
        assert!(!is_own_exe("conhost.exe"));
    }

    #[test]
    fn without_manifest_every_release_name_is_owned() {
        let tmp = tempfile::tempdir().unwrap();
        assert_eq!(owned(tmp.path()).unwrap(), NAMES.to_vec());
    }

    /// 목록에 적힌 릴리스 이름만(대소문자 무시, 공백 무시). 목록 밖 이름·깨진 줄은 버린다.
    #[test]
    fn manifest_limits_owned_names_to_release_names() {
        let tmp = tempfile::tempdir().unwrap();
        fs::write(
            tmp.path().join(MANIFEST),
            b"PITWALL_APP.EXE\r\n  pitwall.exe \nnotes.txt\n..\\x\n\xff\xfe\ndata\n",
        )
        .unwrap();
        assert_eq!(
            owned(tmp.path()).unwrap(),
            vec![APP_EXE, "pitwall.exe", DATA_DIR, MANIFEST]
        );
        fs::write(tmp.path().join(MANIFEST), b"").unwrap();
        assert_eq!(
            owned(tmp.path()).unwrap(),
            vec![MANIFEST],
            "빈 목록이면 목록 파일만"
        );
    }

    #[test]
    fn manifest_round_trips_and_is_small() {
        let tmp = tempfile::tempdir().unwrap();
        write_manifest(tmp.path(), NAMES.iter().copied()).unwrap();
        assert_eq!(owned(tmp.path()).unwrap(), NAMES.to_vec());
        let len = fs::metadata(tmp.path().join(MANIFEST)).unwrap().len();
        assert!(len < 256, "{len}");
        assert_eq!(
            fs::read_dir(tmp.path()).unwrap().count(),
            1,
            "임시 파일 없음"
        );
    }
}
