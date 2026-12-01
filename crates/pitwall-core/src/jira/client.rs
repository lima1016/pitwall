//! Jira v2 REST GET (DESIGN.md 7.3). 연결된 계정 확인과 같은 ureq 설정·인증 규칙을 쓴다.

use base64::Engine;
use serde_json::Value;

use crate::accounts::probe::{CheckError, MAX_BODY, agent, transport};
use crate::accounts::{Account, JiraKind, Secret};

pub trait JiraHttp: Send + Sync {
    /// `path_and_query`는 `/rest/api/2/...`로 시작한다. 등록된 `base_url` 뒤에만 붙인다.
    fn get(
        &self,
        account: &Account,
        secret: &Secret,
        path_and_query: &str,
    ) -> Result<Value, CheckError>;
}

/// 실제 HTTP. 블로킹이다.
pub struct UreqJira;

impl JiraHttp for UreqJira {
    fn get(
        &self,
        account: &Account,
        secret: &Secret,
        path_and_query: &str,
    ) -> Result<Value, CheckError> {
        if account.base_url.starts_with("http://") && !account.allow_insecure {
            return Err(CheckError::Insecure);
        }
        debug_assert!(path_and_query.starts_with("/rest/api/2/"));
        let auth = match account.kind {
            Some(JiraKind::Cloud) => {
                let pair = format!(
                    "{}:{}",
                    account.email.as_deref().unwrap_or_default(),
                    secret.expose()
                );
                format!(
                    "Basic {}",
                    base64::engine::general_purpose::STANDARD.encode(pair)
                )
            }
            _ => format!("Bearer {}", secret.expose()),
        };
        let url = format!("{}{path_and_query}", account.base_url);
        let mut resp = agent()
            .get(&url)
            .header("Authorization", &auth)
            .header("Accept", "application/json")
            .call()
            .map_err(transport)?;
        drop(auth);
        let status = resp.status().as_u16();
        match status {
            200..=299 => {}
            300..=399 => return Err(CheckError::Redirect),
            401 | 403 => return Err(CheckError::Unauthorized),
            404 => return Err(CheckError::NotFound),
            s => return Err(CheckError::Other(s)),
        }
        let text = resp
            .body_mut()
            .with_config()
            .limit(MAX_BODY)
            .read_to_string()
            .map_err(|e| match e {
                ureq::Error::BodyExceedsLimit(_) => CheckError::Other(status),
                e => transport(e),
            })?;
        serde_json::from_str(&text).map_err(|_| CheckError::Other(status))
    }
}
