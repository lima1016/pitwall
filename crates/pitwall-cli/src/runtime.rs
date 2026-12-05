//! `~/.pitwall/runtime.json`: 실행 중인 서버의 포트와 토큰. hook(`pitwall-hook`)이 읽는다.

use std::path::Path;

/// 파일 모양과 읽기는 hook과 같은 것 하나(`pitwall-hook`). 쓰기는 서버만 한다([`RuntimeFile`]).
pub use pitwall_hook::runtime::{Runtime, path};

/// 256비트 랜덤 토큰 (hex 64자).
pub fn new_token() -> String {
    let mut bytes = [0u8; 32];
    getrandom::fill(&mut bytes).expect("OS random number generator failed");
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// `runtime.json` 쓰기(서버만). 읽기는 [`Runtime::read`].
pub trait RuntimeFile {
    fn write(&self, path: &Path) -> std::io::Result<()>;
}

impl RuntimeFile for Runtime {
    fn write(&self, path: &Path) -> std::io::Result<()> {
        if let Some(dir) = path.parent() {
            std::fs::create_dir_all(dir)?;
        }
        let json = serde_json::to_vec_pretty(self).map_err(std::io::Error::other)?;
        write_private(path, &json)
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

/// Windows에서 `runtime.json`에 따로 ACL을 걸어야 하는지. 프로필(홈) 아래는 기본 ACL이 이미 사용자
/// 전용이라 그대로 두고, `PITWALL_HOME`이 `C:\pitwall`처럼 프로필 밖이면(Authenticated Users 상속) 건다.
/// 홈을 모르면 건다.
#[cfg_attr(not(windows), allow(dead_code))]
fn needs_private_acl(dir: &Path, home: Option<&Path>) -> bool {
    !home.is_some_and(|h| pitwall_core::paths::is_within(dir, h))
}

/// Unix는 0600으로 만든다. Windows는 프로필 밖이면 빈 파일을 만들어 사용자·SYSTEM·Administrators만
/// 남기고(`restrict_to_user`) 그 뒤에 토큰을 쓴다. 프로필 아래는 기본 ACL에 맡긴다 (DESIGN.md 결정 기록).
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

#[cfg(windows)]
fn write_private(path: &Path, data: &[u8]) -> std::io::Result<()> {
    write_private_in(
        path,
        data,
        pitwall_core::paths::home_dir().as_deref(),
        restrict_to_user,
    )
}

#[cfg(windows)]
fn write_private_in(
    path: &Path,
    data: &[u8],
    home: Option<&Path>,
    restrict: fn(&Path) -> std::io::Result<()>,
) -> std::io::Result<()> {
    let dir = path.parent().unwrap_or(Path::new("."));
    if needs_private_acl(dir, home) {
        // 남은 파일에 다른 사람 권한이 붙어 있을 수 있으니 지우고 새로 만든 뒤, 토큰을 쓰기 전에 잠근다.
        match std::fs::remove_file(path) {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(e),
            _ => {}
        }
        std::fs::File::create_new(path)?;
        // 네트워크 드라이브·FAT/exFAT처럼 ACL을 못 거는 곳이면 경고만 하고 그대로 쓴다(서버는 뜬다).
        if let Err(e) = restrict(path) {
            tracing::warn!("could not restrict runtime.json to the current user: {e}");
        }
    }
    std::fs::write(path, data)
}

#[cfg(not(any(unix, windows)))]
fn write_private(path: &Path, data: &[u8]) -> std::io::Result<()> {
    std::fs::write(path, data)
}

/// 상속을 끊고 지금 사용자·SYSTEM·Administrators만 모든 권한을 갖게 한다. `icacls`를 쓴다
/// (ACL을 직접 만들려면 unsafe가 필요하고, 이 저장소는 unsafe를 막는다).
#[cfg(windows)]
fn restrict_to_user(path: &Path) -> std::io::Result<()> {
    let sid = current_user_sid().ok_or_else(|| std::io::Error::other("no user SID"))?;
    let status = pitwall_core::process::command("icacls.exe")
        .arg(path)
        .args(["/inheritance:r", "/grant:r"])
        .arg(format!("*{sid}:F"))
        .args(["*S-1-5-18:F", "*S-1-5-32-544:F", "/q"])
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .status()?;
    if status.success() {
        Ok(())
    } else {
        Err(std::io::Error::other("icacls failed"))
    }
}

/// 이 프로세스 사용자의 SID 문자열(`S-1-5-21-…`).
#[cfg(windows)]
fn current_user_sid() -> Option<String> {
    use winsafe::{self as w, co};
    let token = w::HACCESSTOKEN::GetCurrentProcessToken();
    let w::TokenInfo::User(user) = token
        .GetTokenInformation(co::TOKEN_INFORMATION_CLASS::User)
        .ok()?
    else {
        return None;
    };
    user.User.Sid().map(|sid| sid.to_string())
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

    #[test]
    fn private_acl_only_outside_the_profile() {
        let home = Path::new(if cfg!(windows) {
            r"C:\Users\kim"
        } else {
            "/home/kim"
        });
        let inside = home.join(".pitwall");
        let outside = Path::new(if cfg!(windows) {
            r"C:\pitwall"
        } else {
            "/pitwall"
        });
        assert!(!needs_private_acl(&inside, Some(home)));
        assert!(needs_private_acl(outside, Some(home)));
        assert!(needs_private_acl(&inside, None));
    }

    /// 잠근 파일에는 상속된 항목이 없고 세 주체(사용자·SYSTEM·Administrators)만 있다.
    #[cfg(windows)]
    #[test]
    fn restricted_file_has_only_three_explicit_entries() {
        let dir = tempfile::tempdir().unwrap();
        let p = dir.path().join("runtime.json");
        std::fs::write(&p, "{}").unwrap();
        restrict_to_user(&p).unwrap();
        let out = std::process::Command::new("icacls")
            .arg(&p)
            .output()
            .unwrap();
        let text = String::from_utf8_lossy(&out.stdout);
        let entries = text.lines().filter(|l| l.contains(":(")).count();
        assert_eq!(entries, 3, "{text}");
        assert!(!text.contains("(I)"), "{text}");
        assert!(current_user_sid().unwrap().starts_with("S-1-5-"));
        // 잠근 뒤에도 이 사용자는 읽고 쓸 수 있다.
        std::fs::write(&p, "{\"a\":1}").unwrap();
        assert_eq!(std::fs::read_to_string(&p).unwrap(), "{\"a\":1}");
    }

    /// 프로필 밖이면 남은 파일도 새로 만들어 잠그고 쓴다.
    #[cfg(windows)]
    #[test]
    fn write_outside_profile_locks_before_writing() {
        let dir = tempfile::tempdir().unwrap();
        let p = dir.path().join("runtime.json");
        std::fs::write(&p, "old").unwrap();
        write_private_in(&p, b"new", None, restrict_to_user).unwrap();
        assert_eq!(std::fs::read_to_string(&p).unwrap(), "new");
        let out = std::process::Command::new("icacls")
            .arg(&p)
            .output()
            .unwrap();
        let text = String::from_utf8_lossy(&out.stdout);
        assert!(!text.contains("(I)"), "{text}");
    }

    /// ACL을 못 걸어도(FAT·네트워크 드라이브) 파일을 지우거나 실패하지 않고 그대로 쓴다.
    #[cfg(windows)]
    #[test]
    fn acl_failure_still_writes() {
        let dir = tempfile::tempdir().unwrap();
        let p = dir.path().join("runtime.json");
        std::fs::write(&p, "old").unwrap();
        let fail: fn(&Path) -> std::io::Result<()> = |_| Err(std::io::Error::other("no acl"));
        write_private_in(&p, b"new", None, fail).unwrap();
        assert_eq!(std::fs::read_to_string(&p).unwrap(), "new");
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
