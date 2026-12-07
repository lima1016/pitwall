//! 릴리스가 설치 폴더 맨 위에 두는 이름(DESIGN.md M6.10). 제거(`uninstall`)와 업데이트(`update`)는 이 이름만
//! 옮기고 지운다: zip에 맨 위 폴더가 없어 다운로드 폴더 같은 곳에 풀었을 수 있다.
//! 바꾸면 install.ps1·release.yml 목록도 같이 바꾼다.

/// 교체 뒤 띄우는 앱. 업데이트는 이것을 처음에 빼고 마지막에 넣는다.
pub const APP_EXE: &str = "pitwall_app.exe";

/// 통째로 pitwall 것인 폴더(Flutter `data`). 이 아래만 들어가 지운다.
pub const DATA_DIR: &str = "data";

/// 릴리스 이름. `uninstall.ps1`은 zip에 없고 install.ps1이 쓴다(업데이트 준비가 `new`에 복사해 둔다).
pub const NAMES: [&str; 10] = [
    APP_EXE,
    "pitwall.exe",
    "pitwall-hook.exe",
    "flutter_windows.dll",
    "msvcp140.dll",
    "vcruntime140.dll",
    "vcruntime140_1.dll",
    "LICENSE",
    "uninstall.ps1",
    DATA_DIR,
];

/// pitwall 실행 파일. 설치 폴더 아래 다른 프로그램은 끄거나 기다리지 않는다.
const OWN_EXES: [&str; 3] = ["pitwall.exe", APP_EXE, "pitwall-hook.exe"];

/// 프로세스 이름이 pitwall 실행 파일인지(대소문자 무시).
pub fn is_own_exe(name: &str) -> bool {
    OWN_EXES.iter().any(|e| name.eq_ignore_ascii_case(e))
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

    fn names_without(skip: &str) -> BTreeSet<String> {
        NAMES
            .iter()
            .filter(|n| **n != skip)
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
            names_without("")
        );
        assert_eq!(
            quoted_after(install, "$files = "),
            names_without(DATA_DIR),
            "옛 제거 스크립트는 data를 따로 지운다"
        );
        assert_eq!(
            quoted_after(release, "$known = "),
            names_without("uninstall.ps1"),
            "uninstall.ps1은 zip에 없다"
        );
    }
}
