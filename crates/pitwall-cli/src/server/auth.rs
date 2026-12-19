//! 요청 검사: Host, Origin, 토큰 (DESIGN.md 7장).

use std::net::SocketAddr;
use std::time::{Duration, Instant};

use axum::extract::{ConnectInfo, Request, State};
use axum::http::{HeaderMap, Method, StatusCode, header};
use axum::middleware::Next;
use axum::response::{IntoResponse, Response};

use super::AppState;

/// WebSocket 하위 프로토콜 이름. 헤더를 못 붙이는 클라이언트용으로 `["pitwall", token]` 연결도 받는다
/// (예전 브라우저 UI가 쓰던 방식. 앱과 CLI는 `Authorization: Bearer`).
pub const WS_PROTOCOL: &str = "pitwall";

/// `/ws` 연결이 CLI(`pitwall tail`·`wait`·`spawn`·`send`)임을 밝히는 헤더와 값 (DESIGN.md 4.4).
/// CLI는 권한에 답하지 못하므로 답할 UI로 세지 않는다. 보안 경계가 아니다(토큰은 어느 클라이언트나 갖는다).
pub const CLIENT_HEADER: &str = "x-pitwall-client";
pub const CLI_CLIENT: &str = "cli";

/// 세션 안에서 온 `/ws` 연결 표시. ws가 보기 전용으로 다룬다 (DESIGN.md 7장 12).
#[derive(Clone, Copy, Debug)]
pub struct FromSession;

/// 세션 안에서 와도 받는 요청 (DESIGN.md 7장 12). hook·상태 줄·팀 명령과 CLI 조회.
/// `/ws`는 받되 보기 전용이다([`FromSession`]).
fn allowed_from_session(method: &Method, path: &str) -> bool {
    path.starts_with("/hooks/")
        || path == "/statusline"
        || path.starts_with("/api/team/")
        || (method == Method::GET
            && matches!(path, "/api/health" | "/api/sessions" | "/api/projects"))
}

/// 연결(상대 주소)별 판정을 잠깐 기억한다. 판정에 TCP 표·프로세스 목록 읽기(약 5 ms)가 들어서
/// keep-alive로 이어지는 앱 요청마다 다시 하지 않는다.
#[derive(Default)]
pub struct CallerCache(std::sync::Mutex<std::collections::HashMap<SocketAddr, (Instant, bool)>>);

const CALLER_CACHE_FOR: Duration = Duration::from_secs(10);

impl CallerCache {
    fn get(&self, addr: SocketAddr, now: Instant) -> Option<bool> {
        let map = self.0.lock().unwrap_or_else(|e| e.into_inner());
        map.get(&addr)
            .filter(|(at, _)| now.duration_since(*at) < CALLER_CACHE_FOR)
            .map(|(_, inside)| *inside)
    }

    fn put(&self, addr: SocketAddr, inside: bool, now: Instant) {
        let mut map = self.0.lock().unwrap_or_else(|e| e.into_inner());
        map.retain(|_, (at, _)| now.duration_since(*at) < CALLER_CACHE_FOR);
        map.insert(addr, (now, inside));
    }
}

/// 연결한 프로세스(루프백 TCP 표의 주인)가 살아 있는 세션의 프로세스인지. 못 찾으면 세션 밖.
pub fn session_caller(st: &AppState, addr: SocketAddr) -> bool {
    if !addr.ip().is_loopback() {
        return false;
    }
    match pitwall_core::process::loopback_peer_pid(addr.port(), st.port) {
        Some(pid) => st.launcher.is_session_process(pid),
        None => {
            tracing::debug!("caller process not found; treated as outside sessions");
            false
        }
    }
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
    if protected && !has_token(headers, &st.token) {
        return (StatusCode::UNAUTHORIZED, "missing or invalid token").into_response();
    }
    let is_ws = path == "/ws";
    if protected
        && (is_ws || !allowed_from_session(req.method(), path))
        && let Some(ConnectInfo(addr)) = req.extensions().get::<ConnectInfo<SocketAddr>>().copied()
    {
        let inside = match st.caller_cache.get(addr, Instant::now()) {
            Some(inside) => inside,
            None => {
                // TCP 표·프로세스 목록 읽기는 blocking 스레드에서 한다.
                let check = st.clone();
                let inside =
                    tokio::task::spawn_blocking(move || (check.caller_in_session)(&check, addr))
                        .await
                        .unwrap_or(false);
                st.caller_cache.put(addr, inside, Instant::now());
                inside
            }
        };
        if inside {
            if !is_ws {
                return (
                    StatusCode::FORBIDDEN,
                    axum::Json(serde_json::json!({ "error": "from_session" })),
                )
                    .into_response();
            }
            req.extensions_mut().insert(FromSession);
        }
    }
    next.run(req).await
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
    fn caller_cache_forgets_after_a_while() {
        let cache = CallerCache::default();
        let a: SocketAddr = "127.0.0.1:50001".parse().unwrap();
        let t0 = Instant::now();
        assert_eq!(cache.get(a, t0), None);
        cache.put(a, true, t0);
        assert_eq!(cache.get(a, t0 + Duration::from_secs(9)), Some(true));
        assert_eq!(cache.get(a, t0 + CALLER_CACHE_FOR), None);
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
