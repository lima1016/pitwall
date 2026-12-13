//! 진행 창 문구 (DESIGN.md M6.10 문구 표). 짧게, 설명·부연 없이.

use super::model::{Action, Status};
use std::path::Path;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Lang {
    Ko,
    En,
}

impl Lang {
    /// `--lang ko|en`. 모르는 값이면 None.
    pub fn parse(s: &str) -> Option<Lang> {
        match s.trim().to_ascii_lowercase().as_str() {
            "ko" => Some(Lang::Ko),
            "en" => Some(Lang::En),
            _ => None,
        }
    }

    /// 앱 설정(`%APPDATA%\pitwall\app_settings.json`의 `language`). `system`이거나 없으면 [system_is_korean].
    pub fn from_app_settings(path: &Path, system_is_korean: bool) -> Lang {
        let chosen = std::fs::read_to_string(path)
            .ok()
            .and_then(|t| serde_json::from_str::<serde_json::Value>(&t).ok())
            .and_then(|v| {
                v.get("language")
                    .and_then(|l| l.as_str())
                    .and_then(Lang::parse)
            });
        chosen.unwrap_or(if system_is_korean { Lang::Ko } else { Lang::En })
    }
}

/// 진행 창이 하는 일.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Job {
    Update { from: String, to: String },
    Uninstall { folder: String },
}

impl Job {
    pub fn title(&self, lang: Lang) -> &'static str {
        match (self, lang) {
            (Job::Update { .. }, Lang::Ko) => "pitwall을 업데이트하는 중",
            (Job::Update { .. }, Lang::En) => "Updating pitwall",
            (Job::Uninstall { .. }, Lang::Ko) => "pitwall을 제거하는 중",
            (Job::Uninstall { .. }, Lang::En) => "Removing pitwall",
        }
    }

    /// 제목 아래 둘째 줄.
    pub fn sub(&self) -> String {
        match self {
            Job::Update { from, to } => format!("{} → {}", tag(from), tag(to)),
            Job::Uninstall { folder } => folder.clone(),
        }
    }

    pub fn window_title(&self, lang: Lang) -> &'static str {
        match (self, lang) {
            (Job::Update { .. }, Lang::Ko) => "pitwall 업데이트",
            (Job::Update { .. }, Lang::En) => "pitwall update",
            (Job::Uninstall { .. }, Lang::Ko) => "pitwall 제거",
            (Job::Uninstall { .. }, Lang::En) => "Remove pitwall",
        }
    }

    pub fn steps(&self, lang: Lang) -> [&'static str; 4] {
        match (self, lang) {
            (Job::Update { .. }, Lang::Ko) => [
                "pitwall 끄기",
                "옛 파일 치우기",
                "새 버전 넣기",
                "다시 켜기",
            ],
            (Job::Update { .. }, Lang::En) => [
                "Close pitwall",
                "Move old files",
                "Put new version",
                "Restart",
            ],
            (Job::Uninstall { .. }, Lang::Ko) => [
                "실행 상태 확인",
                "Claude Code · Codex 연결 해제",
                "바로가기 지우기",
                "설치 폴더 지우기",
            ],
            (Job::Uninstall { .. }, Lang::En) => [
                "Check running apps",
                "Disconnect Claude Code and Codex",
                "Remove shortcuts",
                "Delete install folder",
            ],
        }
    }
}

/// `0.3.3` → `v0.3.3`. 모르면 `?`.
fn tag(v: &str) -> String {
    if v.is_empty() || v == "-" {
        "?".to_owned()
    } else if v.starts_with('v') {
        v.to_owned()
    } else {
        format!("v{v}")
    }
}

pub fn status(s: &Status, lang: Lang) -> String {
    match (s, lang) {
        (Status::Waiting, Lang::Ko) => "다른 프로그램이 파일을 쓰는 중 · 기다리는 중".into(),
        (Status::Waiting, Lang::En) => "Another program is using the files · waiting".into(),
        (Status::Updated { to }, Lang::Ko) => format!("{} 버전으로 업데이트했습니다", tag(to)),
        (Status::Updated { to }, Lang::En) => format!("Updated to {}", tag(to)),
        (Status::RolledBack { from }, Lang::Ko) => {
            format!(
                "다른 프로그램이 새 파일을 쓰고 있었습니다 · {} 버전으로 되돌림",
                tag(from)
            )
        }
        (Status::RolledBack { from }, Lang::En) => {
            format!(
                "Another program was using the new files · rolled back to {}",
                tag(from)
            )
        }
        (Status::NotRestored, Lang::Ko) => "옛 버전으로 되돌리지 못했습니다 · 다시 시도".into(),
        (Status::NotRestored, Lang::En) => "Could not roll back · retry".into(),
        (Status::NotChanged, Lang::Ko) => {
            "다른 프로그램이 설치 폴더를 쓰고 있었습니다 · 바꾸지 않음".into()
        }
        (Status::NotChanged, Lang::En) => {
            "Another program was using the install folder · nothing changed".into()
        }
        (Status::StillRunning, Lang::Ko) => "pitwall과 세션을 종료하고 다시 시도하세요".into(),
        (Status::StillRunning, Lang::En) => "Quit pitwall and stop its sessions, then retry".into(),
        (Status::DisconnectFailed, Lang::Ko) => "연결 해제 실패 · 설정 파일을 확인하세요".into(),
        (Status::DisconnectFailed, Lang::En) => "Check hook settings and retry".into(),
        (Status::RegistrationFailed, Lang::Ko) => {
            "바로가기 또는 앱 등록 제거 실패 · 다시 시도하세요".into()
        }
        (Status::RegistrationFailed, Lang::En) => {
            "Shortcut or registration removal failed. Retry.".into()
        }
        (Status::ManifestFailed, Lang::Ko) => {
            "설치 목록을 읽을 수 없습니다 · 다시 시도하세요".into()
        }
        (Status::ManifestFailed, Lang::En) => "Cannot read install list. Retry.".into(),
        (Status::Removed, Lang::Ko) => "pitwall을 제거했습니다".into(),
        (Status::Removed, Lang::En) => "pitwall was removed".into(),
        (Status::FilesLeft { count }, Lang::Ko) => {
            format!("파일 {count}개 남음 · 폴더를 쓰는 창을 닫고 다시 시도")
        }
        (Status::FilesLeft { count }, Lang::En) => {
            format!("{count} files left · close windows using the folder and retry")
        }
    }
}

pub fn action(a: Action, lang: Lang) -> &'static str {
    match (a, lang) {
        (Action::CopyLog, Lang::Ko) => "기록 복사",
        (Action::CopyLog, Lang::En) => "Copy log",
        (Action::OpenLogs, Lang::Ko) => "기록 폴더 열기",
        (Action::OpenLogs, Lang::En) => "Open log folder",
        (Action::Remove, Lang::Ko) => "제거하기",
        (Action::Remove, Lang::En) => "Remove",
        (Action::Retry, Lang::Ko) => "다시 시도",
        (Action::Retry, Lang::En) => "Retry",
        (Action::Close, Lang::Ko) => "닫기",
        (Action::Close, Lang::En) => "Close",
    }
}

/// [기록 복사]를 누른 뒤 잠깐 보이는 글.
pub fn copied(lang: Lang) -> &'static str {
    match lang {
        Lang::Ko => "복사했습니다",
        Lang::En => "Copied",
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_lang() {
        assert_eq!(Lang::parse("ko"), Some(Lang::Ko));
        assert_eq!(Lang::parse(" EN "), Some(Lang::En));
        assert_eq!(Lang::parse("system"), None);
    }

    #[test]
    fn reads_app_settings_language() {
        let dir = tempfile::tempdir().unwrap();
        let p = dir.path().join("app_settings.json");
        assert_eq!(
            Lang::from_app_settings(&p, true),
            Lang::Ko,
            "파일이 없으면 시스템"
        );
        assert_eq!(Lang::from_app_settings(&p, false), Lang::En);
        std::fs::write(&p, r#"{"theme":"dark","language":"en"}"#).unwrap();
        assert_eq!(Lang::from_app_settings(&p, true), Lang::En);
        std::fs::write(&p, r#"{"language":"system"}"#).unwrap();
        assert_eq!(Lang::from_app_settings(&p, true), Lang::Ko);
        std::fs::write(&p, "{broken").unwrap();
        assert_eq!(Lang::from_app_settings(&p, false), Lang::En);
    }

    #[test]
    fn update_texts() {
        let j = Job::Update {
            from: "0.3.2".into(),
            to: "0.3.3".into(),
        };
        assert_eq!(j.title(Lang::Ko), "pitwall을 업데이트하는 중");
        assert_eq!(j.sub(), "v0.3.2 → v0.3.3");
        assert_eq!(j.steps(Lang::Ko)[2], "새 버전 넣기");
        assert_eq!(
            status(&Status::Updated { to: "0.3.3".into() }, Lang::Ko),
            "v0.3.3 버전으로 업데이트했습니다"
        );
        assert_eq!(
            status(
                &Status::RolledBack {
                    from: "0.3.2".into()
                },
                Lang::Ko
            ),
            "다른 프로그램이 새 파일을 쓰고 있었습니다 · v0.3.2 버전으로 되돌림"
        );
        assert_eq!(
            status(&Status::Updated { to: "0.3.3".into() }, Lang::En),
            "Updated to v0.3.3"
        );
        // zip 설치는 새 버전을 모른다.
        assert_eq!(
            Job::Update {
                from: "0.3.2".into(),
                to: "-".into()
            }
            .sub(),
            "v0.3.2 → ?"
        );
    }

    #[test]
    fn uninstall_texts() {
        let j = Job::Uninstall {
            folder: r"C:\Users\me\AppData\Local\Programs\pitwall".into(),
        };
        assert_eq!(j.title(Lang::Ko), "pitwall을 제거하는 중");
        assert_eq!(j.steps(Lang::En)[3], "Delete install folder");
        assert_eq!(
            status(&Status::FilesLeft { count: 3 }, Lang::Ko),
            "파일 3개 남음 · 폴더를 쓰는 창을 닫고 다시 시도"
        );
        assert_eq!(status(&Status::Removed, Lang::En), "pitwall was removed");
    }

    #[test]
    fn button_labels() {
        assert_eq!(action(Action::CopyLog, Lang::Ko), "기록 복사");
        assert_eq!(action(Action::OpenLogs, Lang::En), "Open log folder");
    }
}
