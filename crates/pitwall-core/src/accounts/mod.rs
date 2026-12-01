//! 연결된 계정: GitHub(`gh`)·GitLab·Jira (DESIGN.md M6.5, 7.3).
//!
//! - 비밀이 아닌 정보는 `accounts.json`([`store`]), 토큰은 Windows 자격 증명 관리자([`secret`]).
//! - 외부 확인은 사용자가 화면을 열거나 누를 때만 부른다. 이 모듈은 스스로 접속하지 않는다.
//! - 토큰은 [`Secret`]으로만 다룬다. `Debug`에 값이 나오지 않고 직렬화되지 않는다.

pub mod github;
pub mod probe;
pub mod secret;
pub mod store;

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

pub use secret::{MemorySecrets, SecretError, SecretStore, system_secrets};
pub use store::{AccountStore, accounts_path};

/// 토큰으로 연결하는 서비스. GitHub은 `gh`가 맡아서 여기에 없다.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Provider {
    Gitlab,
    Jira,
}

/// Jira 종류. 인증 방식과 API 버전이 다르다 (7.3 표).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum JiraKind {
    Cloud,
    Server,
}

/// `accounts.json`의 한 줄. 비밀은 없다.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Account {
    pub id: Uuid,
    pub provider: Provider,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub kind: Option<JiraKind>,
    /// [`normalize_base_url`]을 거친 주소.
    pub base_url: String,
    /// Jira Cloud의 Atlassian 이메일 (Basic 인증 사용자 이름).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub email: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub label: Option<String>,
    /// 사용자가 `http://`를 허용했다 (사내망 전용).
    #[serde(default)]
    pub allow_insecure: bool,
    /// 마지막으로 확인된 사용자 식별자(바뀌지 않는 값, [`probe::Identity::login`]).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub login: Option<String>,
    /// 화면에 보일 이름 ([`probe::Identity::display`]).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub display_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub verified_at: Option<DateTime<Utc>>,
}

/// 토큰. 값은 [`Secret::expose`]로만 꺼낸다.
#[derive(Clone, Deserialize)]
#[serde(transparent)]
pub struct Secret(String);

impl Secret {
    pub fn new(value: String) -> Self {
        Secret(value)
    }

    pub fn expose(&self) -> &str {
        &self.0
    }

    pub fn is_empty(&self) -> bool {
        self.0.trim().is_empty()
    }
}

impl std::fmt::Debug for Secret {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("Secret(***)")
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, thiserror::Error)]
pub enum UrlError {
    #[error("the address must look like https://host[/path] without a query or fragment")]
    Invalid,
    #[error("the address is not encrypted (http)")]
    Insecure,
}

/// 사용자가 넣은 주소를 `scheme://host[:port][/path]`(끝 `/` 없음)로 맞춘다.
/// `http://`는 `allow_insecure`일 때만 받는다. 쿼리·프래그먼트·공백은 거절한다.
pub fn normalize_base_url(raw: &str, allow_insecure: bool) -> Result<String, UrlError> {
    let raw = raw.trim();
    let lower = raw.to_ascii_lowercase();
    let (scheme, rest) = if lower.starts_with("https://") {
        ("https", &raw["https://".len()..])
    } else if lower.starts_with("http://") {
        ("http", &raw["http://".len()..])
    } else {
        return Err(UrlError::Invalid);
    };
    if rest.contains(['?', '#']) || rest.chars().any(char::is_whitespace) {
        return Err(UrlError::Invalid);
    }
    let rest = rest.trim_end_matches('/');
    let host = rest.split('/').next().unwrap_or_default();
    if host.is_empty() || host.contains('@') {
        return Err(UrlError::Invalid);
    }
    if scheme == "http" && !allow_insecure {
        return Err(UrlError::Insecure);
    }
    Ok(format!("{scheme}://{rest}"))
}

/// `new`와 같은 계정(provider·주소·사용자)이 이미 있으면 그 id.
pub fn existing_id(list: &[Account], new: &Account) -> Option<Uuid> {
    list.iter()
        .find(|a| {
            a.provider == new.provider
                && a.base_url == new.base_url
                && a.login.is_some()
                && a.login == new.login
        })
        .map(|a| a.id)
}

/// 같은 provider·주소·사용자 항목이 있으면 그 id를 쓰고 정보만 바꾼다. 없으면 `new`를 더한다.
/// 돌려주는 id로 토큰을 저장한다.
pub fn upsert(list: &mut Vec<Account>, new: Account) -> Uuid {
    if let Some(old) = list.iter_mut().find(|a| {
        a.provider == new.provider
            && a.base_url == new.base_url
            && a.login.is_some()
            && a.login == new.login
    }) {
        let id = old.id;
        *old = Account { id, ..new };
        return id;
    }
    let id = new.id;
    list.push(new);
    id
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    pub(crate) fn account(provider: Provider, base: &str, login: Option<&str>) -> Account {
        Account {
            id: Uuid::new_v4(),
            provider,
            kind: (provider == Provider::Jira).then_some(JiraKind::Server),
            base_url: base.into(),
            email: None,
            label: None,
            allow_insecure: false,
            login: login.map(str::to_owned),
            display_name: None,
            verified_at: None,
        }
    }

    #[test]
    fn normalizes_base_url() {
        assert_eq!(
            normalize_base_url("https://corp/jira/", false).unwrap(),
            "https://corp/jira"
        );
        assert_eq!(
            normalize_base_url("  HTTPS://gitlab.corp:8443  ", false).unwrap(),
            "https://gitlab.corp:8443"
        );
        assert_eq!(normalize_base_url("corp", false), Err(UrlError::Invalid));
        assert_eq!(
            normalize_base_url("https://", false),
            Err(UrlError::Invalid)
        );
        assert_eq!(
            normalize_base_url("http://x", false),
            Err(UrlError::Insecure)
        );
        assert_eq!(normalize_base_url("http://x", true).unwrap(), "http://x");
        assert_eq!(
            normalize_base_url("https://x/?a=1", false),
            Err(UrlError::Invalid)
        );
        assert_eq!(
            normalize_base_url("https://x/#f", false),
            Err(UrlError::Invalid)
        );
        assert_eq!(
            normalize_base_url("https://u:p@x", false),
            Err(UrlError::Invalid)
        );
        assert_eq!(normalize_base_url("ftp://x", false), Err(UrlError::Invalid));
    }

    #[test]
    fn secret_debug_is_masked() {
        let s = Secret::new("abc-token".into());
        assert!(!format!("{s:?}").contains("abc-token"));
        assert_eq!(s.expose(), "abc-token");
    }

    #[test]
    fn same_account_updates_in_place() {
        let mut list = vec![account(Provider::Gitlab, "https://g", Some("kim"))];
        let first = list[0].id;
        let mut again = account(Provider::Gitlab, "https://g", Some("kim"));
        again.label = Some("work".into());
        assert_eq!(upsert(&mut list, again), first);
        assert_eq!(list.len(), 1);
        assert_eq!(list[0].label.as_deref(), Some("work"));

        let other = account(Provider::Gitlab, "https://g", Some("lee"));
        let other_id = other.id;
        assert_eq!(upsert(&mut list, other), other_id);
        assert_eq!(list.len(), 2);
    }
}
