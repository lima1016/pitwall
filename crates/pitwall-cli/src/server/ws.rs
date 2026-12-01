//! WebSocket `/ws` (DESIGN.md 6.2).
//! 서버 → 브라우저: 보드 이벤트, `pty.output`.
//! 브라우저 → 서버: `pty.attach`, `pty.detach`, `pty.input`, `pty.resize`.

use std::collections::HashMap;

use axum::extract::State;
use axum::extract::ws::{Message, WebSocket, WebSocketUpgrade};
use axum::response::Response;
use base64::Engine;
use pitwall_core::events::BoardEvent;
use serde::{Deserialize, Serialize};
use tokio::sync::broadcast::error::RecvError;
use tokio::sync::mpsc;
use tokio::task::JoinHandle;
use uuid::Uuid;

use super::AppState;
use super::auth::WS_PROTOCOL;

/// attach한 터미널 출력이 소켓으로 나가기 전에 쌓이는 메시지 수.
const OUTPUT_QUEUE: usize = 256;

/// 브라우저 → 서버. 입력 내용은 로그에 남기지 않는다.
#[derive(Debug, Deserialize)]
#[serde(tag = "type")]
enum ClientMessage {
    #[serde(rename = "pty.attach")]
    Attach { session_id: String },
    /// 그 터미널 출력 전달을 멈춘다 (DESIGN.md M6.7). 다시 attach하면 링버퍼부터 온다.
    #[serde(rename = "pty.detach")]
    Detach { session_id: String },
    #[serde(rename = "pty.input")]
    Input { session_id: String, data: String },
    #[serde(rename = "pty.resize")]
    Resize {
        session_id: String,
        cols: u16,
        rows: u16,
    },
}

/// 서버 → 브라우저 터미널 출력. `data`는 base64.
#[derive(Debug, Serialize)]
#[serde(tag = "type", rename = "pty.output")]
struct PtyOutput<'a> {
    session_id: &'a str,
    data: String,
}

fn output_json(session_id: &str, bytes: &[u8]) -> Option<String> {
    serde_json::to_string(&PtyOutput {
        session_id,
        data: base64::engine::general_purpose::STANDARD.encode(bytes),
    })
    .ok()
}

pub async fn handler(State(st): State<AppState>, ws: WebSocketUpgrade) -> Response {
    ws.protocols([WS_PROTOCOL])
        .on_upgrade(move |socket| run(socket, st))
}

async fn send_snapshot(socket: &mut WebSocket, st: &AppState) -> bool {
    for session in st.board.sessions(None) {
        let event = BoardEvent::SessionUpserted {
            session: Box::new(session),
        };
        if !send(socket, &event).await {
            return false;
        }
    }
    true
}

async fn send(socket: &mut WebSocket, event: &BoardEvent) -> bool {
    match serde_json::to_string(event) {
        Ok(text) => send_text(socket, text).await,
        Err(_) => true,
    }
}

async fn send_text(socket: &mut WebSocket, text: String) -> bool {
    socket.send(Message::Text(text.into())).await.is_ok()
}

/// 연결 하나가 attach한 터미널들. 연결이 끝나면 전달 작업을 모두 멈춘다.
struct Attached {
    tasks: HashMap<Uuid, JoinHandle<()>>,
}

impl Drop for Attached {
    fn drop(&mut self) {
        for task in self.tasks.values() {
            task.abort();
        }
    }
}

async fn run(mut socket: WebSocket, st: AppState) {
    // 구독을 먼저 해야 스냅샷과 그 사이의 변경을 놓치지 않는다.
    let mut rx = st.board.subscribe();
    if !send_snapshot(&mut socket, &st).await {
        return;
    }
    let (out_tx, mut out_rx) = mpsc::channel::<String>(OUTPUT_QUEUE);
    let mut attached = Attached {
        tasks: HashMap::new(),
    };
    loop {
        tokio::select! {
            event = rx.recv() => match event {
                Ok(event) => {
                    if !send(&mut socket, &event).await {
                        return;
                    }
                }
                // 너무 밀렸으면 전체 상태를 다시 보낸다.
                Err(RecvError::Lagged(_)) => {
                    if !send_snapshot(&mut socket, &st).await {
                        return;
                    }
                }
                Err(RecvError::Closed) => return,
            },
            Some(text) = out_rx.recv() => {
                if !send_text(&mut socket, text).await {
                    return;
                }
            }
            msg = socket.recv() => match msg {
                Some(Ok(Message::Text(text))) => {
                    if !handle_client(&mut socket, &st, &text, &out_tx, &mut attached).await {
                        return;
                    }
                }
                Some(Ok(Message::Close(_))) | None | Some(Err(_)) => return,
                Some(Ok(_)) => {}
            },
        }
    }
}

/// 브라우저 메시지 하나를 처리한다. 잘못된 메시지는 무시한다. 소켓이 끊겼으면 false.
async fn handle_client(
    socket: &mut WebSocket,
    st: &AppState,
    text: &str,
    out_tx: &mpsc::Sender<String>,
    attached: &mut Attached,
) -> bool {
    let msg = match serde_json::from_str::<ClientMessage>(text) {
        Ok(m) => m,
        Err(e) => {
            tracing::debug!("ignored websocket message: {e}");
            return true;
        }
    };
    match msg {
        ClientMessage::Attach { session_id } => {
            let Ok((tag, attachment)) = st.launcher.attach(&session_id) else {
                tracing::debug!(session = %session_id, "pty.attach: not an owned session");
                return true;
            };
            if let Some(old) = attached.tasks.remove(&tag) {
                old.abort();
            }
            // 끝난 PTY의 전달 작업은 스스로 끝난다. 목록에서도 치운다.
            attached.tasks.retain(|_, task| !task.is_finished());
            // 링버퍼 먼저. 그 뒤 실시간 출력 (attach가 둘 사이를 빈틈없이 잇는다).
            let id = st.board.session_id_for_tag(tag).unwrap_or(session_id);
            if !attachment.backlog.is_empty()
                && let Some(text) = output_json(&id, &attachment.backlog)
                && !send_text(socket, text).await
            {
                return false;
            }
            let board = st.board.clone();
            let out = out_tx.clone();
            let mut live = attachment.live;
            let task = tokio::spawn(async move {
                loop {
                    match live.recv().await {
                        Ok(chunk) => {
                            // id는 첫 hook에서 바뀔 수 있으니 보낼 때마다 현재 id를 쓴다.
                            let id = board
                                .session_id_for_tag(tag)
                                .unwrap_or_else(|| tag.to_string());
                            let Some(text) = output_json(&id, &chunk) else {
                                continue;
                            };
                            if out.send(text).await.is_err() {
                                return;
                            }
                        }
                        Err(RecvError::Lagged(n)) => {
                            tracing::debug!(skipped = n, "pty output lagged");
                        }
                        Err(RecvError::Closed) => return,
                    }
                }
            });
            attached.tasks.insert(tag, task);
        }
        ClientMessage::Detach { session_id } => {
            // 보드에서 이미 지운 세션이면 tag 문자열로 온 것만 찾는다.
            let tag = st
                .board
                .owned_tag(&session_id)
                .or_else(|| session_id.parse::<Uuid>().ok());
            if let Some(task) = tag.and_then(|tag| attached.tasks.remove(&tag)) {
                task.abort();
            }
        }
        ClientMessage::Input { session_id, data } => {
            // PTY마다 있는 쓰기 스레드의 큐에 넣기만 한다 (순서는 큐가 지킨다).
            // 프로세스가 입력을 안 읽어 쓰기가 막혀도 이 연결은 멈추지 않는다.
            if let Err(e) = st.launcher.input(&session_id, data.as_bytes()) {
                tracing::debug!("pty.input failed: {e}");
            }
        }
        ClientMessage::Resize {
            session_id,
            cols,
            rows,
        } => {
            if cols == 0 || rows == 0 {
                return true;
            }
            // 시스템 호출이라 비동기 작업 스레드를 붙잡지 않게 따로 돌린다. 순서를 지키려고 기다린다.
            let launcher = st.launcher.clone();
            let result =
                tokio::task::spawn_blocking(move || launcher.resize(&session_id, cols, rows)).await;
            if let Ok(Err(e)) = result {
                tracing::debug!("pty.resize failed: {e}");
            }
        }
    }
    true
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn client_messages_parse() {
        let m: ClientMessage =
            serde_json::from_str(r#"{"type":"pty.input","session_id":"s","data":"ls\r"}"#).unwrap();
        assert!(matches!(m, ClientMessage::Input { ref data, .. } if data == "ls\r"));
        let m: ClientMessage =
            serde_json::from_str(r#"{"type":"pty.resize","session_id":"s","cols":80,"rows":24}"#)
                .unwrap();
        assert!(matches!(
            m,
            ClientMessage::Resize {
                cols: 80,
                rows: 24,
                ..
            }
        ));
        let m: ClientMessage =
            serde_json::from_str(r#"{"type":"pty.attach","session_id":"s"}"#).unwrap();
        assert!(matches!(m, ClientMessage::Attach { .. }));
        let m: ClientMessage =
            serde_json::from_str(r#"{"type":"pty.detach","session_id":"s"}"#).unwrap();
        assert!(matches!(m, ClientMessage::Detach { ref session_id } if session_id == "s"));
        assert!(serde_json::from_str::<ClientMessage>(r#"{"type":"pty.nope"}"#).is_err());
    }

    #[test]
    fn output_is_base64() {
        let text = output_json("s1", b"\x1b[31mhi").unwrap();
        let v: serde_json::Value = serde_json::from_str(&text).unwrap();
        assert_eq!(v["type"], "pty.output");
        assert_eq!(v["session_id"], "s1");
        assert_eq!(v["data"], "G1szMW1oaQ==");
    }
}
