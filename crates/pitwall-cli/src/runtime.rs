//! `~/.pitwall/runtime.json`: 실행 중인 서버의 포트와 토큰. hook(`pitwall-hook`)이 읽는다.

use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Runtime {
    pub port: u16,
    pub token: String,
    pub pid: u32,
}

pub fn path() -> PathBuf {
    pitwall_core::paths::pitwall_home().join("runtime.json")
}

/// 256비트 랜덤 토큰 (hex 64자).
pub fn new_token() -> String {
    let mut bytes = [0u8; 32];
    getrandom::fill(&mut bytes).expect("OS random number generator failed");
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

impl Runtime {
    pub fn write(&self, path: &Path) -> std::io::Result<()> {
        if let Some(dir) = path.parent() {
            std::fs::create_dir_all(dir)?;
        }
        let json = serde_json::to_vec_pretty(self).map_err(std::io::Error::other)?;
        write_private(path, &json)
    }

    /// 없거나 읽을 수 없으면 None.
    pub fn read(path: &Path) -> Option<Runtime> {
        serde_json::from_slice(&std::fs::read(path).ok()?).ok()
    }
}

/// 루프백 HTTP 설정은 hook과 같은 것 하나 (DESIGN.md 4.2). 토큰을 보내기 전 서버 확인
/// (`server_trusted`)도 `pitwall-hook`에 있다.
pub use pitwall_hook::runtime::loopback_config;

/// 살아 있는 서버 확인에 쓰는 짧은 타임아웃.
const HEALTH_TIMEOUT: std::time::Duration = std::time::Duration::from_millis(1500);

/// `rt`가 가리키는 서버가 그 토큰으로 `GET /api/health`에 200을 주면 true (DESIGN.md 5장, 7.2).
/// 접속 거부·타임아웃·401 등은 모두 "죽은 파일"이다. 블로킹이다.
pub fn server_alive(rt: &Runtime) -> bool {
    let agent: ureq::Agent = loopback_config()
        .timeout_global(Some(HEALTH_TIMEOUT))
        .build()
        .into();
    agent
        .get(format!("http://127.0.0.1:{}/api/health", rt.port))
        .header("Authorization", format!("Bearer {}", rt.token))
        .call()
        .is_ok_and(|r| r.status() == 200)
}

/// Unix는 0600으로 만든다. Windows는 사용자 프로필의 기본 ACL에 맡긴다 (DESIGN.md 결정 기록).
#[cfg(unix)]
fn write_private(path: &Path, data: &[u8]) -> std::io::Result<()> {
    use std::io::Write;
    use std::os::unix::fs::OpenOptionsExt;
    let mut f = std::fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(path)?;
    f.write_all(data)
}

#[cfg(not(unix))]
fn write_private(path: &Path, data: &[u8]) -> std::io::Result<()> {
    std::fs::write(path, data)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn token_is_256_bit_hex_and_random() {
        let a = new_token();
        assert_eq!(a.len(), 64);
        assert!(a.chars().all(|c| c.is_ascii_hexdigit()));
        assert_ne!(a, new_token());
    }

    /// 죽은 서버가 남긴 파일도 새 서버가 통째로 덮어쓴다 (DESIGN.md 5장).
    #[test]
    fn write_overwrites_stale_file() {
        let dir = tempfile::tempdir().unwrap();
        let p = dir.path().join("runtime.json");
        std::fs::write(
            &p,
            r#"{"port": 7311, "token": "old-token-with-a-much-longer-value", "pid": 99999, "extra": "x"}"#,
        )
        .unwrap();
        let rt = Runtime {
            port: 50123,
            token: "new".into(),
            pid: 2,
        };
        rt.write(&p).unwrap();
        assert_eq!(Runtime::read(&p), Some(rt));
        let text = std::fs::read_to_string(&p).unwrap();
        assert!(!text.contains("old-token"), "{text}");
        assert!(!text.contains("extra"), "{text}");
    }

    #[test]
    fn round_trip_and_missing() {
        let dir = tempfile::tempdir().unwrap();
        let p = dir.path().join("sub").join("runtime.json");
        assert_eq!(Runtime::read(&p), None);
        let rt = Runtime {
            port: 7311,
            token: new_token(),
            pid: 1,
        };
        rt.write(&p).unwrap();
        assert_eq!(Runtime::read(&p), Some(rt));
    }

    /// 서버가 쓴 파일을 hook(`pitwall-hook`)이 같은 값으로 읽는다. 두 구조체가 어긋나면 hook이 조용히 멈춘다.
    #[test]
    fn hook_reads_what_the_server_writes() {
        let dir = tempfile::tempdir().unwrap();
        let p = dir.path().join("runtime.json");
        let rt = Runtime {
            port: 50123,
            token: new_token(),
            pid: 77,
        };
        rt.write(&p).unwrap();
        assert_eq!(
            pitwall_hook::runtime::Runtime::read(&p),
            Some(pitwall_hook::runtime::Runtime {
                port: rt.port,
                token: rt.token.clone(),
                pid: rt.pid,
            })
        );
        assert_eq!(path(), pitwall_hook::runtime::path());
    }

    #[cfg(unix)]
    #[test]
    fn file_is_owner_only() {
        use std::os::unix::fs::PermissionsExt;
        let dir = tempfile::tempdir().unwrap();
        let p = dir.path().join("runtime.json");
        Runtime {
            port: 1,
            token: "t".into(),
            pid: 1,
        }
        .write(&p)
        .unwrap();
        let mode = std::fs::metadata(&p).unwrap().permissions().mode();
        assert_eq!(mode & 0o777, 0o600);
    }
}
