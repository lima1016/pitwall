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
