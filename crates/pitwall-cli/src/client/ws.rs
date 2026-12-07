//! WebSocket 클라이언트 (DESIGN.md 4.7, 6.2). 동기 소켓에 읽기 시간 제한을 걸어 기다린다.

use std::io::ErrorKind;
use std::net::{Ipv4Addr, SocketAddr, TcpStream};
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use tungstenite::client::IntoClientRequest;
use tungstenite::handshake::HandshakeError;
use tungstenite::http::HeaderValue;
use tungstenite::http::header::AUTHORIZATION;
use tungstenite::{Error, Message, WebSocket};

use super::http::{Conn, auth_failed, not_running};
use super::{CliError, CliResult, Exit};
use crate::server::auth::{CLI_CLIENT, CLIENT_HEADER};

const CONNECT_TIMEOUT: Duration = Duration::from_secs(3);
const HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(10);
/// 서버가 앞선 메시지를 다 처리했는지 Ping/Pong으로 확인할 때 기다리는 최대 시간.
pub const SYNC_TIMEOUT: Duration = Duration::from_secs(5);
/// 시간 제한이 없을 때 소켓 읽기를 끊어 보는 간격.
const TICK: Duration = Duration::from_secs(1);

pub enum Incoming {
    /// 서버가 보낸 JSON 메시지 (`session.upserted`, `pty.output` 등).
    Event(Value),
    Pong,
}

pub struct Ws {
    socket: WebSocket<TcpStream>,
}

fn lost() -> CliError {
    CliError::new(Exit::NotRunning, "the connection to pitwall was lost")
}

impl Ws {
    /// `ws://127.0.0.1:<port>/ws`에 Bearer 토큰으로 붙는다. 서버는 붙자마자 세션 스냅샷을 보낸다.
    pub fn connect(conn: &Conn) -> CliResult<Ws> {
        let addr = SocketAddr::from((Ipv4Addr::LOCALHOST, conn.port));
        let stream =
            TcpStream::connect_timeout(&addr, CONNECT_TIMEOUT).map_err(|_| not_running())?;
        let _ = stream.set_nodelay(true);
        stream
            .set_read_timeout(Some(HANDSHAKE_TIMEOUT))
            .map_err(|_| not_running())?;
        let internal = || CliError::new(Exit::Other, "could not build the websocket request");
        let mut request = format!("ws://127.0.0.1:{}/ws", conn.port)
            .into_client_request()
            .map_err(|_| internal())?;
        let mut bearer = HeaderValue::from_str(&conn.bearer()).map_err(|_| internal())?;
        bearer.set_sensitive(true);
        request.headers_mut().insert(AUTHORIZATION, bearer);
        // 권한에 답하지 못하는 클라이언트라고 밝힌다: 서버가 답할 UI로 세지 않는다 (DESIGN.md 4.4).
        request
            .headers_mut()
            .insert(CLIENT_HEADER, HeaderValue::from_static(CLI_CLIENT));
        match tungstenite::client(request, stream) {
            Ok((socket, _)) => Ok(Ws { socket }),
            Err(HandshakeError::Failure(Error::Http(resp)))
                if matches!(resp.status().as_u16(), 401 | 403) =>
            {
                Err(auth_failed())
            }
            Err(HandshakeError::Failure(Error::Http(resp))) => Err(CliError::new(
                Exit::Other,
                format!(
                    "the server refused the websocket (status {})",
                    resp.status().as_u16()
                ),
            )),
            Err(_) => Err(not_running()),
        }
    }

    pub fn send_json(&mut self, v: &Value) -> CliResult {
        self.socket
            .send(Message::text(v.to_string()))
            .map_err(|_| lost())
    }

    pub fn attach(&mut self, session_id: &str) -> CliResult {
        self.send_json(&json!({"type": "pty.attach", "session_id": session_id}))
    }

    /// 입력 내용은 어디에도 남기지 않는다.
    pub fn input(&mut self, session_id: &str, data: &str) -> CliResult {
        self.send_json(&json!({"type": "pty.input", "session_id": session_id, "data": data}))
    }

    pub fn ping(&mut self) -> CliResult {
        self.socket
            .send(Message::Ping(Vec::new().into()))
            .map_err(|_| lost())
    }

    /// 다음 메시지. `deadline`이 지나면 None. `deadline`이 없으면 올 때까지 기다린다.
    pub fn next(&mut self, deadline: Option<Instant>) -> CliResult<Option<Incoming>> {
        loop {
            let wait = match deadline {
                Some(d) => {
                    let left = d.saturating_duration_since(Instant::now());
                    if left.is_zero() {
                        return Ok(None);
                    }
                    left.min(TICK)
                }
                None => TICK,
            };
            self.socket
                .get_ref()
                .set_read_timeout(Some(wait.max(Duration::from_millis(1))))
                .map_err(|_| lost())?;
            match self.socket.read() {
                Ok(Message::Text(text)) => {
                    if let Ok(v) = serde_json::from_str::<Value>(text.as_str()) {
                        return Ok(Some(Incoming::Event(v)));
                    }
                }
                Ok(Message::Pong(_)) => return Ok(Some(Incoming::Pong)),
                Ok(Message::Close(_)) => return Err(lost()),
                Ok(_) => {}
                Err(Error::Io(e))
                    if matches!(e.kind(), ErrorKind::WouldBlock | ErrorKind::TimedOut) => {}
                Err(_) => return Err(lost()),
            }
        }
    }

    /// Ping을 보내고 Pong이 올 때까지 온 메시지를 `on_event`에 넘긴다. 서버는 메시지를 차례로
    /// 처리하므로 Pong이 오면 앞서 보낸 것(attach의 그려 둔 화면, input 쓰기)이 끝난 것이다.
    /// Pong이 제때 안 오면 그때까지 받은 것으로 끝낸다.
    pub fn sync(&mut self, mut on_event: impl FnMut(Value)) -> CliResult {
        self.ping()?;
        let deadline = Instant::now() + SYNC_TIMEOUT;
        loop {
            match self.next(Some(deadline))? {
                Some(Incoming::Event(v)) => on_event(v),
                Some(Incoming::Pong) | None => return Ok(()),
            }
        }
    }

    pub fn close(mut self) {
        let _ = self.socket.close(None);
        let _ = self.socket.flush();
    }
}
