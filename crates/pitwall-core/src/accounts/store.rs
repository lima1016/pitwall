//! `accounts.json`: 연결된 계정 목록 (비밀 없음, DESIGN.md 5장).

use std::io;
use std::path::{Path, PathBuf};

use uuid::Uuid;

use super::Account;
use crate::paths;

/// `<pitwall_home>/accounts.json`.
pub fn accounts_path() -> PathBuf {
    paths::pitwall_home().join("accounts.json")
}

/// 읽은 목록과, 빼낸 옛 항목의 id.
#[derive(Debug, Default)]
pub struct Loaded {
    pub accounts: Vec<Account>,
    /// `provider: "gitlab"` 항목 (id를 읽을 수 있는 것만). 토큰을 지우는 데 쓴다.
    pub dropped: Vec<Uuid>,
}

/// 없앤 provider. 이 항목은 깨진 것으로 보지 않고 뺀다.
const DROPPED_PROVIDERS: [&str; 1] = ["gitlab"];

fn parse(text: &str) -> Option<Loaded> {
    let items: Vec<serde_json::Value> = serde_json::from_str(text).ok()?;
    let mut loaded = Loaded::default();
    for item in items {
        let provider = item.get("provider").and_then(serde_json::Value::as_str);
        if provider.is_some_and(|p| DROPPED_PROVIDERS.contains(&p)) {
            if let Some(id) = item
                .get("id")
                .and_then(serde_json::Value::as_str)
                .and_then(|s| Uuid::parse_str(s).ok())
            {
                loaded.dropped.push(id);
            }
            continue;
        }
        loaded.accounts.push(serde_json::from_value(item).ok()?);
    }
    Some(loaded)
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
        self.load_all().accounts
    }

    /// [`load`](Self::load)와 같고, 없앤 provider(`gitlab`) 항목의 id도 돌려준다. 파일은 고쳐 쓰지 않는다.
    pub fn load_all(&self) -> Loaded {
        self.try_load_all().unwrap_or_default()
    }

    /// 파일이 없는 경우에만 새 목록으로 시작한다. 읽기 오류가 난 목록은 덮어쓰지 않는다.
    pub fn try_load_all(&self) -> io::Result<Loaded> {
        let text = match std::fs::read_to_string(&self.path) {
            Ok(t) => t,
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(Loaded::default()),
            Err(e) => return Err(e),
        };
        match parse(&text) {
            Some(loaded) => Ok(loaded),
            None => {
                std::fs::rename(&self.path, self.path.with_extension("json.bak"))?;
                Ok(Loaded::default())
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
            account(Provider::Jira, "https://g", Some("kim")),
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
        let list = [account(Provider::Jira, "https://g", Some("kim"))];
        assert!(AccountStore::new(path).save(&list).is_err());
        assert_eq!(std::fs::read_dir(dir.path()).unwrap().count(), 1);
    }

    /// GitLab 연결을 없앴다(2026-12-08). 옛 파일의 `gitlab` 항목은 빼고, 토큰을 지울 수 있게 id를 돌려준다.
    #[test]
    fn old_gitlab_entries_are_dropped_with_their_ids() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("accounts.json");
        let jira = account(Provider::Jira, "https://j", Some("kim"));
        let gitlab_id = Uuid::new_v4();
        let mut list = vec![serde_json::to_value(&jira).unwrap()];
        list.push(serde_json::json!({
            "id": gitlab_id, "provider": "gitlab", "base_url": "https://g", "allow_insecure": false
        }));
        list.push(serde_json::json!({ "provider": "gitlab" }));
        std::fs::write(&path, serde_json::to_string(&list).unwrap()).unwrap();

        let loaded = AccountStore::new(path.clone()).load_all();
        assert_eq!(loaded.accounts, vec![jira.clone()]);
        assert_eq!(loaded.dropped, vec![gitlab_id]);
        assert!(path.exists(), "load does not rewrite the file");
        assert_eq!(AccountStore::new(path).load(), vec![jira]);
    }

    #[test]
    fn read_error_is_not_an_empty_account_list() {
        let dir = tempfile::tempdir().unwrap();
        assert!(
            AccountStore::new(dir.path().to_owned())
                .try_load_all()
                .is_err()
        );
        assert!(
            AccountStore::new(dir.path().join("missing"))
                .try_load_all()
                .unwrap()
                .accounts
                .is_empty()
        );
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
