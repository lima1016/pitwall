//! 요청 검사: Host, Origin, 토큰 (DESIGN.md 7장).

use std::net::SocketAddr;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, Instant};

use axum::extract::connect_info::Connected;
use axum::extract::{ConnectInfo, Request, State};
use axum::http::{HeaderMap, Method, StatusCode, header};
use axum::middleware::Next;
use axum::response::{IntoResponse, Response};
use uuid::Uuid;

use super::AppState;

/// WebSocket 하위 프로토콜 이름. 헤더를 못 붙이는 클라이언트용으로 `["pitwall", token]` 연결도 받는다
/// (예전 브라우저 UI가 쓰던 방식. 앱과 CLI는 `Authorization: Bearer`).
pub const WS_PROTOCOL: &str = "pitwall";

/// `/ws` 연결이 CLI(`pitwall tail`·`wait`·`spawn`·`send`)임을 밝히는 헤더와 값 (DESIGN.md 4.4).
/// CLI는 권한에 답하지 못하므로 답할 UI로 세지 않는다. 보안 경계가 아니다(토큰은 어느 클라이언트나 갖는다).
pub const CLIENT_HEADER: &str = "x-pitwall-client";
pub const CLI_CLIENT: &str = "cli";

/// 세션 안에서 온 `/ws` 연결 표시와 그 세션의 tag. ws가 보기 전용으로 다룬다 (DESIGN.md 7장 12).
#[derive(Clone, Copy, Debug)]
pub struct FromSession(pub Uuid);

/// 세션 안에서 와도 받는 요청 (DESIGN.md 7장 12). hook·상태 줄·팀 명령과 CLI 조회.
/// `/ws`는 받되 보기 전용이다([`FromSession`]). 팀 명령은 보낸 세션의 tag여야 한다([`guard`]).
fn allowed_from_session(method: &Method, path: &str) -> bool {
    path.starts_with("/hooks/")
        || path == "/statusline"
        || path.starts_with("/api/team/")
        || (method == Method::GET
            && (matches!(path, "/api/health" | "/api/sessions" | "/api/projects")
                || is_project_teams(path)))
}

/// `/api/projects/{id}/teams` (`pitwall team members`).
fn is_project_teams(path: &str) -> bool {
    path.strip_prefix("/api/projects/")
        .and_then(|rest| rest.strip_suffix("/teams"))
        .is_some_and(|id| !id.is_empty() && !id.contains('/'))
}

/// 팀 명령이 밝힌 세션 tag (`X-Pitwall-Session-Tag`).
fn claimed_tag(headers: &HeaderMap) -> Option<Uuid> {
    headers
        .get("x-pitwall-session-tag")
        .and_then(|v| v.to_str().ok())
        .and_then(|v| Uuid::parse_str(v.trim()).ok())
}

/// TCP 연결 하나: 상대 주소와 연결을 받을 때 매긴 번호. 같은 주소(포트)를 다시 잡은 다른 프로세스의
/// 연결은 번호가 달라 앞 연결의 판정을 물려받지 않는다.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Peer {
    pub addr: SocketAddr,
    pub conn: u64,
}

impl Peer {
    /// 새 번호를 매긴 연결.
    pub fn new(addr: SocketAddr) -> Self {
        static NEXT: AtomicU64 = AtomicU64::new(1);
        Self {
            addr,
            conn: NEXT.fetch_add(1, Ordering::Relaxed),
        }
    }
}

impl Connected<axum::serve::IncomingStream<'_, tokio::net::TcpListener>> for Peer {
    fn connect_info(stream: axum::serve::IncomingStream<'_, tokio::net::TcpListener>) -> Self {
        Peer::new(*stream.remote_addr())
    }
}

/// 연결별 판정을 잠깐 기억한다. 판정에 TCP 표·프로세스 목록 읽기(약 5 ms)가 들어서
/// keep-alive로 이어지는 앱 요청마다 다시 하지 않는다.
#[derive(Default)]
pub struct CallerCache(std::sync::Mutex<std::collections::HashMap<u64, (Instant, Option<Uuid>)>>);

const CALLER_CACHE_FOR: Duration = Duration::from_secs(10);

impl CallerCache {
    fn get(&self, peer: Peer, now: Instant) -> Option<Option<Uuid>> {
        let map = self.0.lock().unwrap_or_else(|e| e.into_inner());
        map.get(&peer.conn)
            .filter(|(at, _)| now.duration_since(*at) < CALLER_CACHE_FOR)
            .map(|(_, session)| *session)
    }

    fn put(&self, peer: Peer, session: Option<Uuid>, now: Instant) {
        let mut map = self.0.lock().unwrap_or_else(|e| e.into_inner());
        map.retain(|_, (at, _)| now.duration_since(*at) < CALLER_CACHE_FOR);
        map.insert(peer.conn, (now, session));
    }
}

/// 연결한 프로세스(루프백 TCP 표의 주인)가 든 살아 있는 세션의 tag. 세션 밖이거나 주인을 못 찾으면 None.
pub fn session_caller(st: &AppState, addr: SocketAddr) -> Option<Uuid> {
    if !addr.ip().is_loopback() || !st.launcher.any_live() {
        return None;
    }
    // 연결이 막 열린 순간에는 표에 아직 없을 수 있어 한 번 더 본다.
    let pid = pitwall_core::process::loopback_peer_pid(addr.port(), st.port).or_else(|| {
        std::thread::sleep(Duration::from_millis(20));
        pitwall_core::process::loopback_peer_pid(addr.port(), st.port)
    });
    match pid {
        Some(pid) => st.launcher.session_of_process(pid),
        None => {
            tracing::debug!("caller process not found; treated as outside sessions");
            None
        }
    }
}

fn refuse(error: &str) -> Response {
    (
        StatusCode::FORBIDDEN,
        axum::Json(serde_json::json!({ "error": error })),
    )
        .into_response()
}

pub async fn guard(State(st): State<AppState>, mut req: Request, next: Next) -> Response {
    let headers = req.headers();
    let expected_host = format!("127.0.0.1:{}", st.port);
    let host = headers.get(header::HOST).and_then(|v| v.to_str().ok());
    if host != Some(expected_host.as_str()) {
        return (StatusCode::FORBIDDEN, "forbidden host").into_response();
    }
    // Origin이 없으면 비브라우저 클라이언트(`pitwall hook`)다. 있으면 반드시 우리 주소여야 한다.
    if let Some(origin) = headers.get(header::ORIGIN)
        && origin.to_str().ok() != Some(format!("http://{expected_host}").as_str())
    {
        return (StatusCode::FORBIDDEN, "forbidden origin").into_response();
    }

    let path = req.uri().path();
    let protected = path.starts_with("/api/")
        || path.starts_with("/hooks/")
        || path == "/statusline"
        || path == "/ws";
    if protected && !has_token(headers, &st.token) && !has_hook_key(&st, path, headers) {
        return (StatusCode::UNAUTHORIZED, "missing or invalid token").into_response();
    }
    let is_ws = path == "/ws";
    let is_team = path.starts_with("/api/team/");
    if protected
        && (is_ws || is_team || !allowed_from_session(req.method(), path))
        && let Some(ConnectInfo(peer)) = req.extensions().get::<ConnectInfo<Peer>>().copied()
    {
        let session = match st.caller_cache.get(peer, Instant::now()) {
            Some(session) => session,
            None => {
                // TCP 표·프로세스 목록 읽기는 blocking 스레드에서 한다.
                let check = st.clone();
                let session = tokio::task::spawn_blocking(move || {
                    (check.caller_in_session)(&check, peer.addr)
                })
                .await
                .unwrap_or(None);
                st.caller_cache.put(peer, session, Instant::now());
                session
            }
        };
        if let Some(tag) = session {
            if is_ws {
                req.extensions_mut().insert(FromSession(tag));
            } else if is_team {
                // 다른 세션의 tag를 흉내 내 그 팀에 글을 넣지 못하게 한다.
                if claimed_tag(req.headers()) != Some(tag) {
                    return refuse("tag_mismatch");
                }
            } else {
                return refuse("from_session");
            }
        }
    }
    next.run(req).await
}

/// http 세션 hook: `/hooks/*`이고 Bearer 값이 `X-Pitwall-Session-Tag`의 hook 비밀값이다 (DESIGN.md 4.5, 7장 2).
fn has_hook_key(st: &AppState, path: &str, headers: &HeaderMap) -> bool {
    if !path.starts_with("/hooks/") {
        return false;
    }
    let (Some(tag), Some(key)) = (
        claimed_tag(headers),
        headers
            .get(header::AUTHORIZATION)
            .and_then(|v| v.to_str().ok())
            .and_then(|v| v.strip_prefix("Bearer ")),
    ) else {
        return false;
    };
    st.launcher.is_hook_key(tag, key)
}

fn has_token(headers: &HeaderMap, token: &str) -> bool {
    let bearer = headers
        .get(header::AUTHORIZATION)
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.strip_prefix("Bearer "));
    if bearer.is_some_and(|t| constant_time_eq(t, token)) {
        return true;
    }
    // WebSocket: Sec-WebSocket-Protocol: pitwall, <token>
    headers
        .get(header::SEC_WEBSOCKET_PROTOCOL)
        .and_then(|v| v.to_str().ok())
        .is_some_and(|v| {
            let mut parts = v.split(',').map(str::trim);
            parts.any(|p| p == WS_PROTOCOL)
                && v.split(',').any(|p| constant_time_eq(p.trim(), token))
        })
}

fn constant_time_eq(a: &str, b: &str) -> bool {
    a.len() == b.len()
        && a.bytes()
            .zip(b.bytes())
            .fold(0u8, |acc, (x, y)| acc | (x ^ y))
            == 0
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn project_teams_path_is_one_segment() {
        assert!(is_project_teams("/api/projects/p1/teams"));
        assert!(!is_project_teams("/api/projects//teams"));
        assert!(!is_project_teams("/api/projects/p1/x/teams"));
        assert!(!is_project_teams("/api/projects/p1/teams/x"));
    }

    #[test]
    fn caller_cache_forgets_after_a_while() {
        let cache = CallerCache::default();
        let a = Peer::new("127.0.0.1:50001".parse().unwrap());
        let t0 = Instant::now();
        assert_eq!(cache.get(a, t0), None);
        let tag = Uuid::new_v4();
        cache.put(a, Some(tag), t0);
        assert_eq!(cache.get(a, t0 + Duration::from_secs(9)), Some(Some(tag)));
        assert_eq!(cache.get(a, t0 + CALLER_CACHE_FOR), None);
    }

    /// 같은 주소(포트)에서 온 다른 연결은 앞 연결의 판정을 물려받지 않는다.
    #[test]
    fn caller_cache_is_per_connection_not_per_address() {
        let cache = CallerCache::default();
        let addr: SocketAddr = "127.0.0.1:50002".parse().unwrap();
        let (first, second) = (Peer::new(addr), Peer::new(addr));
        assert_ne!(first.conn, second.conn);
        let t0 = Instant::now();
        cache.put(first, None, t0);
        assert_eq!(cache.get(first, t0), Some(None));
        assert_eq!(cache.get(second, t0), None, "새 연결은 다시 판정한다");
    }

    #[test]
    fn constant_time_eq_works() {
        assert!(constant_time_eq("abc", "abc"));
        assert!(!constant_time_eq("abc", "abd"));
        assert!(!constant_time_eq("abc", "abcd"));
    }

    #[test]
    fn token_from_bearer_or_ws_protocol() {
        let mut h = HeaderMap::new();
        assert!(!has_token(&h, "t0k"));
        h.insert(header::AUTHORIZATION, "Bearer t0k".parse().unwrap());
        assert!(has_token(&h, "t0k"));

        let mut h = HeaderMap::new();
        h.insert(
            header::SEC_WEBSOCKET_PROTOCOL,
            "pitwall, t0k".parse().unwrap(),
        );
        assert!(has_token(&h, "t0k"));
        h.insert(
            header::SEC_WEBSOCKET_PROTOCOL,
            "other, t0k".parse().unwrap(),
        );
        assert!(!has_token(&h, "t0k"));
    }
}
