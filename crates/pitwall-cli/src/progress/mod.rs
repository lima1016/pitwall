//! 업데이트·제거 진행 창 (DESIGN.md M6.10). Windows에서는 winsafe 창을 띄우고,
//! 창을 만들 수 없으면(Windows가 아니거나 실패) 같은 일을 창 없이 한다.

// 창을 그리는 쪽(window)은 Windows에서만 있다. 다른 OS에서는 상태·문구 일부가 쓰이지 않는다.
#[cfg_attr(not(windows), allow(dead_code))]
pub mod model;
#[cfg_attr(not(windows), allow(dead_code))]
pub mod text;
#[cfg(windows)]
mod window;

use model::{Action, Event, Report};
use std::path::PathBuf;
use text::{Job, Lang};

/// 일하는 쪽이 창과 주고받는 손잡이.
pub trait Control: Report {
    /// 끝난 뒤 사용자가 누른 버튼([다시 시도]·[닫기])을 기다린다. 창이 없으면 바로 [닫기].
    fn wait_action(&self) -> Action;
    /// 창을 닫는다.
    fn close(&self);
}

/// 창이 없을 때: 알림은 버리고 버튼은 늘 [닫기].
pub struct Headless;

impl Report for Headless {
    fn send(&self, _event: Event) {}
}

impl Control for Headless {
    fn wait_action(&self) -> Action {
        Action::Close
    }
    fn close(&self) {}
}

/// 기록 폴더 `%APPDATA%\pitwall\logs`. APPDATA를 모르면 None.
pub fn logs_dir() -> Option<PathBuf> {
    let appdata = std::env::var_os("APPDATA")?;
    Some(PathBuf::from(appdata).join("pitwall").join("logs"))
}

/// 앱 설정 파일 `%APPDATA%\pitwall\app_settings.json`.
pub fn app_settings_file() -> Option<PathBuf> {
    let appdata = std::env::var_os("APPDATA")?;
    Some(
        PathBuf::from(appdata)
            .join("pitwall")
            .join("app_settings.json"),
    )
}

/// Windows 표시 언어가 한국어인지. Windows가 아니면 LANG 환경 변수로 본다.
pub fn system_is_korean() -> bool {
    #[cfg(windows)]
    {
        window::system_is_korean()
    }
    #[cfg(not(windows))]
    {
        std::env::var("LANG").is_ok_and(|l| l.starts_with("ko"))
    }
}

/// 창을 띄우고 `task`를 돌린다. 창을 띄우지 못하면 창 없이 같은 `task`를 돌린다.
pub fn run<F>(job: &Job, lang: Lang, task: F)
where
    F: Fn(&dyn Control) + Send + Sync + 'static,
{
    let task = std::sync::Arc::new(task);
    #[cfg(windows)]
    {
        // pitwall.exe는 콘솔 프로그램이라 설정 > 앱에서 제거를 누르면 빈 콘솔 창이 함께 뜬다.
        // 진행 창만 보이게 콘솔을 놓는다(이 프로세스만 쓰던 콘솔이면 바로 닫힌다).
        let _ = winsafe::FreeConsole();
        let t = task.clone();
        if window::show(job, lang, move |c: &dyn Control| t(c)).is_some() {
            return;
        }
    }
    let _ = (job, lang);
    task(&Headless);
}
