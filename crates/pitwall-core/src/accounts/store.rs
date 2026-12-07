//! `accounts.json`: 연결된 계정 목록 (비밀 없음, DESIGN.md 5장).

use std::io;
use std::path::{Path, PathBuf};

use super::Account;
use crate::paths;

/// `<pitwall_home>/accounts.json`.
pub fn accounts_path() -> PathBuf {
    paths::pitwall_home().join("accounts.json")
}

#[derive(Debug, Clone)]
pub struct AccountStore {
    path: PathBuf,
}

impl AccountStore {
    pub fn new(path: PathBuf) -> Self {
        AccountStore { path }
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    /// 없으면 빈 목록. 깨졌으면 `.bak`로 옮기고 빈 목록 (서버는 그대로 뜬다).
    pub fn load(&self) -> Vec<Account> {
        let text = match std::fs::read_to_string(&self.path) {
            Ok(t) => t,
            Err(_) => return Vec::new(),
        };
        match serde_json::from_str(&text) {
            Ok(list) => list,
            Err(_) => {
                let _ = std::fs::rename(&self.path, self.path.with_extension("json.bak"));
                Vec::new()
            }
        }
    }

    /// 임시 파일에 쓰고 바꿔 끼운다. 빈 목록이면 파일을 지운다(연결이 없으면 파일도 없다).
    pub fn save(&self, list: &[Account]) -> io::Result<()> {
        if list.is_empty() {
            return match std::fs::remove_file(&self.path) {
                Err(e) if e.kind() != io::ErrorKind::NotFound => Err(e),
                _ => Ok(()),
            };
        }
        let text = serde_json::to_string_pretty(list).map_err(io::Error::other)?;
        crate::atomic_file::write_atomic(&self.path, text.as_bytes())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::accounts::Provider;
    use crate::accounts::tests::account;

    #[test]
    fn save_then_load_roundtrip() {
        let dir = tempfile::tempdir().unwrap();
        let store = AccountStore::new(dir.path().join("accounts.json"));
        assert!(store.load().is_empty());
        let list = vec![
            account(Provider::Gitlab, "https://g", Some("kim")),
            account(Provider::Jira, "https://j/jira", None),
        ];
        store.save(&list).unwrap();
        assert_eq!(store.load(), list);
        let text = std::fs::read_to_string(store.path()).unwrap();
        assert!(!text.contains("token"));

        store.save(&[]).unwrap();
        assert!(!store.path().exists());
        store.save(&[]).unwrap();
    }

    /// 바꿔 끼우지 못해도 임시 파일이 남지 않는다.
    #[test]
    fn failed_save_leaves_no_temp_file() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("accounts.json");
        // 대상 자리에 폴더가 있으면 이름 바꾸기가 실패한다.
        std::fs::create_dir(&path).unwrap();
        let list = [account(Provider::Gitlab, "https://g", Some("kim"))];
        assert!(AccountStore::new(path).save(&list).is_err());
        assert_eq!(std::fs::read_dir(dir.path()).unwrap().count(), 1);
    }

    #[test]
    fn broken_file_is_backed_up() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("accounts.json");
        std::fs::write(&path, "{").unwrap();
        let store = AccountStore::new(path.clone());
        assert!(store.load().is_empty());
        assert!(!path.exists());
        assert_eq!(
            std::fs::read_to_string(dir.path().join("accounts.json.bak")).unwrap(),
            "{"
        );
    }
}
