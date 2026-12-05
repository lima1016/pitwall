//! `~/.pitwall/runtime.json`: 실행 중인 서버의 포트와 토큰. hook이 읽는다.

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

/// `127.0.0.1`의 pitwall 서버에 붙는 HTTP 클라이언트 설정 (DESIGN.md 4.2).
/// 프록시 환경 변수(`HTTP(S)_PROXY`, `ALL_PROXY`)를 따르지 않는다: ureq 기본 설정은 이를 읽고
/// 루프백도 예외로 두지 않아, hook 본문·토큰·권한 결정이 프록시를 거쳐 나갈 수 있다.
/// 상태 코드는 오류로 바꾸지 않는다(부르는 쪽이 본다).
pub fn loopback_config() -> ureq::config::ConfigBuilder<ureq::typestate::AgentScope> {
    without_proxy(ureq::Agent::config_builder()).http_status_as_error(false)
}

fn without_proxy(
    builder: ureq::config::ConfigBuilder<ureq::typestate::AgentScope>,
) -> ureq::config::ConfigBuilder<ureq::typestate::AgentScope> {
    builder.proxy(None)
}

/// 이벤트마다 실행되는 클라이언트(hook, statusline)의 접속 타임아웃.
/// 살아 있는 서버면 루프백 접속은 바로 된다. Windows는 닫힌 포트 접속이 거부를 몇 번 다시 시도해
/// 약 2초 걸리므로, 이게 없으면 남은 `runtime.json`(pid가 재사용된 경우) 때문에 hook이 전송
/// 타임아웃을 다 쓴다 (DESIGN.md 4.2).
pub const EVENT_CONNECT_TIMEOUT: std::time::Duration = std::time::Duration::from_millis(250);

impl Runtime {
    /// 토큰을 보내도 되는 서버인지 (DESIGN.md 4.2). 이 파일의 `pid`가 살아 있는 pitwall 서버이고
    /// `127.0.0.1:<port>`를 듣는 것이 그 프로세스일 때만. 아니면 접속하지 않는다.
    /// 앱이 서버를 강제 종료하면 파일이 남고(5장), 그 포트는 다른 프로그램이 들을 수 있다.
    pub fn server_trusted(&self) -> bool {
        crate::procs::is_server_process(self.pid) && listener_owned_by(self.port, self.pid)
    }
}

/// `127.0.0.1:<port>`에서 듣는 소켓이 있고 모두 `pid` 것인지 (`GetExtendedTcpTable`, 약 1 ms).
/// 표를 못 읽으면 false. Windows 밖은 모르므로 true.
#[cfg(windows)]
fn listener_owned_by(port: u16, pid: u32) -> bool {
    use netstat2::{AddressFamilyFlags, ProtocolFlags, ProtocolSocketInfo, TcpState};
    let Ok(sockets) = netstat2::get_sockets_info(AddressFamilyFlags::IPV4, ProtocolFlags::TCP)
    else {
        return false;
    };
    let mut owners = sockets
        .iter()
        .filter_map(|s| match &s.protocol_socket_info {
            ProtocolSocketInfo::Tcp(t)
                if t.state == TcpState::Listen
                    && t.local_port == port
                    && t.local_addr == std::net::Ipv4Addr::LOCALHOST =>
            {
                Some(&s.associated_pids)
            }
            _ => None,
        });
    let mut any = false;
    let all_ours = owners.all(|pids| {
        any = true;
        pids.as_slice() == [pid]
    });
    any && all_ours
}

#[cfg(not(windows))]
fn listener_owned_by(_port: u16, _pid: u32) -> bool {
    true
}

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

    /// 프록시가 설정돼 있어도(환경 변수에서 온 것과 같다) 루프백 설정은 프록시를 쓰지 않는다.
    #[test]
    fn loopback_config_drops_any_proxy() {
        let proxied = ureq::Agent::config_builder()
            .proxy(Some(ureq::Proxy::new("http://10.0.0.1:3128").unwrap()));
        assert!(proxied.build().proxy().is_some());
        let proxied = ureq::Agent::config_builder()
            .proxy(Some(ureq::Proxy::new("http://10.0.0.1:3128").unwrap()));
        assert!(without_proxy(proxied).build().proxy().is_none());
        assert!(loopback_config().build().proxy().is_none());
        assert!(!loopback_config().build().http_status_as_error());
    }

    /// 서버를 흉내 내는 다른 프로세스가 포트를 들어도 토큰을 보내지 않는다.
    #[cfg(windows)]
    #[test]
    fn listener_must_belong_to_the_runtime_pid() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let me = std::process::id();
        assert!(listener_owned_by(port, me));
        assert!(!listener_owned_by(port, me + 4));
        let rt = Runtime {
            port,
            token: "t".into(),
            pid: me,
        };
        assert!(rt.server_trusted());
        assert!(
            !Runtime {
                pid: 4,
                ..rt.clone()
            }
            .server_trusted()
        );
        drop(listener);
        // 아무도 듣지 않으면 아니다.
        assert!(!listener_owned_by(port, me));
        assert!(!rt.server_trusted());
    }

    /// 표 읽기는 hook마다 하므로 싸야 한다.
    #[cfg(windows)]
    #[test]
    fn listener_check_is_cheap() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let start = std::time::Instant::now();
        for _ in 0..10 {
            assert!(listener_owned_by(port, std::process::id()));
        }
        assert!(start.elapsed() < std::time::Duration::from_millis(200));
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
