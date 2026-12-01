//! 토큰 저장 (DESIGN.md 7.3). Windows는 자격 증명 관리자, 그 밖의 OS는 지원하지 않는다.

use std::collections::HashMap;
use std::sync::{Arc, Mutex};

use uuid::Uuid;

use super::Secret;

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum SecretError {
    #[error("secure token storage is not supported on this OS")]
    Unsupported,
    /// 저장소 오류. 내용은 담지 않는다 (비밀이 섞일 수 있는 문구를 옮기지 않는다).
    #[error("the credential store failed")]
    Store,
}

pub trait SecretStore: Send + Sync {
    fn get(&self, id: Uuid) -> Result<Option<Secret>, SecretError>;
    fn set(&self, id: Uuid, secret: &Secret) -> Result<(), SecretError>;
    /// 없어도 성공.
    fn delete(&self, id: Uuid) -> Result<(), SecretError>;
}

/// 메모리 저장 (테스트용).
#[derive(Default)]
pub struct MemorySecrets(Mutex<HashMap<Uuid, String>>);

impl SecretStore for MemorySecrets {
    fn get(&self, id: Uuid) -> Result<Option<Secret>, SecretError> {
        Ok(self.0.lock().unwrap().get(&id).cloned().map(Secret::new))
    }
    fn set(&self, id: Uuid, secret: &Secret) -> Result<(), SecretError> {
        self.0
            .lock()
            .unwrap()
            .insert(id, secret.expose().to_owned());
        Ok(())
    }
    fn delete(&self, id: Uuid) -> Result<(), SecretError> {
        self.0.lock().unwrap().remove(&id);
        Ok(())
    }
}

/// 지원하지 않는 OS.
#[cfg_attr(windows, allow(dead_code))]
struct Unsupported;

impl SecretStore for Unsupported {
    fn get(&self, _: Uuid) -> Result<Option<Secret>, SecretError> {
        Err(SecretError::Unsupported)
    }
    fn set(&self, _: Uuid, _: &Secret) -> Result<(), SecretError> {
        Err(SecretError::Unsupported)
    }
    fn delete(&self, _: Uuid) -> Result<(), SecretError> {
        Err(SecretError::Unsupported)
    }
}

/// 이 OS의 저장소. Windows가 아니면 늘 [`SecretError::Unsupported`].
pub fn system_secrets() -> Arc<dyn SecretStore> {
    #[cfg(windows)]
    {
        Arc::new(windows::WindowsCredentials::new("pitwall:account:"))
    }
    #[cfg(not(windows))]
    {
        Arc::new(Unsupported)
    }
}

#[cfg(windows)]
pub use windows::WindowsCredentials;

#[cfg(windows)]
mod windows {
    use uuid::Uuid;

    use super::{Secret, SecretError, SecretStore};

    /// Windows 자격 증명 관리자 (일반 자격 증명, `keyring` 크레이트). 대상 이름은 `<prefix><id>`.
    pub struct WindowsCredentials {
        prefix: String,
    }

    impl WindowsCredentials {
        pub fn new(prefix: &str) -> Self {
            WindowsCredentials {
                prefix: prefix.to_owned(),
            }
        }

        fn entry(&self, id: Uuid) -> Result<keyring::Entry, SecretError> {
            let target = format!("{}{id}", self.prefix);
            keyring::Entry::new_with_target(&target, "pitwall", &id.to_string())
                .map_err(|_| SecretError::Store)
        }
    }

    impl SecretStore for WindowsCredentials {
        fn get(&self, id: Uuid) -> Result<Option<Secret>, SecretError> {
            match self.entry(id)?.get_password() {
                Ok(v) => Ok(Some(Secret::new(v))),
                Err(keyring::Error::NoEntry) => Ok(None),
                Err(_) => Err(SecretError::Store),
            }
        }

        fn set(&self, id: Uuid, secret: &Secret) -> Result<(), SecretError> {
            self.entry(id)?
                .set_password(secret.expose())
                .map_err(|_| SecretError::Store)
        }

        fn delete(&self, id: Uuid) -> Result<(), SecretError> {
            match self.entry(id)?.delete_credential() {
                Ok(()) | Err(keyring::Error::NoEntry) => Ok(()),
                Err(_) => Err(SecretError::Store),
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn roundtrip(store: &dyn SecretStore) {
        let id = Uuid::new_v4();
        assert!(store.get(id).unwrap().is_none());
        store.set(id, &Secret::new("t-1".into())).unwrap();
        assert_eq!(store.get(id).unwrap().unwrap().expose(), "t-1");
        store.set(id, &Secret::new("t-2".into())).unwrap();
        assert_eq!(store.get(id).unwrap().unwrap().expose(), "t-2");
        store.delete(id).unwrap();
        assert!(store.get(id).unwrap().is_none());
        store.delete(id).unwrap();
    }

    #[test]
    fn memory_secrets_set_get_delete() {
        roundtrip(&MemorySecrets::default());
    }

    /// 실제 자격 증명 관리자. 사용자 항목과 섞이지 않게 테스트 전용 접두사를 쓰고 끝에 지운다.
    #[cfg(windows)]
    #[test]
    fn windows_credentials_roundtrip() {
        roundtrip(&WindowsCredentials::new("pitwall-test:"));
    }

    #[test]
    fn unsupported_store_errors() {
        let s = Unsupported;
        assert_eq!(s.get(Uuid::nil()).unwrap_err(), SecretError::Unsupported);
    }
}
