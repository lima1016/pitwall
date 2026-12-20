//! WebSocket `/ws` (DESIGN.md 6.2).
//! 서버 → 클라이언트: 보드 이벤트, `pty.output`.
//! 클라이언트 → 서버: `pty.attach`, `pty.detach`, `pty.input`, `pty.review_input`, `pty.resize`.

use std::collections::HashMap;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, OnceLock};
use std::time::Duration;

use axum::extract::State;
use axum::extract::ws::{Message, Utf8Bytes, WebSocket, WebSocketUpgrade};
use axum::http::HeaderMap;
use axum::response::Response;
use base64::Engine;
use pitwall_core::events::BoardEvent;
use pitwall_core::launch::PtyAccessError;
use pitwall_core::pty::{Attachment, PtyError, RESYNC_BEHIND, SizeMark};
use pitwall_core::session::registry::Board;
use pitwall_core::team::Team;
use serde::{Deserialize, Serialize};
use tokio::sync::broadcast::error::RecvError;
use tokio::sync::{broadcast, mpsc, watch};
use tokio::task::JoinHandle;
use tokio::time::Instant;
use uuid::Uuid;

use super::AppState;
use super::auth::{CLI_CLIENT, CLIENT_HEADER, WS_PROTOCOL};

/// attach한 터미널 출력이 소켓으로 나가기 전에 쌓이는 메시지 수. 전달 작업이 큐가 찬 동안 출력을 모으므로
/// 작게 둔다: 메시지 하나가 그려 둔 화면(최대 1 MiB 남짓)만큼 클 수 있고, 큐에 오래 머문 출력은 밀림 판단(`reset`)에 늦게 잡힌다.
const OUTPUT_QUEUE: usize = 8;
/// 출력이 이어질 때 터미널 하나의 메시지 사이 최소 간격. Windows 타이머는 약 15ms로 올림된다(화면 한 프레임 정도).
/// 쉬다가 온 첫 출력은 기다리지 않는다.
const SEND_INTERVAL: Duration = Duration::from_millis(5);
/// 모인 출력이 이만큼이면 간격을 기다리지 않고 보낸다.
const SEND_NOW_BYTES: usize = 16 * 1024;
/// 소켓 보내기 하나를 기다리는 최대 시간. 넘으면 연결을 닫는다(앱은 다시 연결해 화면을 받는다).
const SEND_TIMEOUT: Duration = Duration::from_secs(10);
/// 서버가 Ping을 보내는 간격. 앱(Dart WebSocket)은 Pong을 저절로 답한다.
const PING_INTERVAL: Duration = Duration::from_secs(15);
/// 서버가 보낸 Ping 뒤 이만큼 아무것도(Pong 포함) 오지 않으면 연결을 닫는다. 멈춘 앱이 UI 연결로 남지 않게 한다.
const PONG_TIMEOUT: Duration = Duration::from_secs(30);
/// 한 터미널을 그려 둔 화면으로 다시 맞추는(`reset`) 최소 간격.
const RESYNC_MIN_INTERVAL: Duration = Duration::from_millis(500);
/// 직렬화한 보드 이벤트를 연결들에 나눠 주는 채널 크기. 밀린 연결은 전체 상태를 다시 받는다.
const FEED_CAPACITY: usize = 256;

/// 클라이언트 → 서버 메시지 하나의 최대 크기. 가장 큰 정상 메시지는 터미널 붙여넣기(`pty.input`)인데
/// 앱은 나눠 보내지 않으므로 큰 로그를 붙여넣어도 들어가게 넉넉히 둔다. tungstenite 기본값(64 MiB)보다
/// 작게 잡아 메모리를 지킨다. 넘으면 그 연결을 닫는다 (DESIGN.md 6.2).
pub(crate) const MAX_CLIENT_MESSAGE: usize = 8 * 1024 * 1024;

/// 클라이언트 → 서버. 입력 내용은 로그에 남기지 않는다.
#[derive(Debug, Deserialize)]
#[serde(tag = "type")]
enum ClientMessage {
    #[serde(rename = "pty.attach")]
    Attach { session_id: String },
    /// 그 터미널 출력 전달을 멈춘다 (DESIGN.md M6.7). 다시 attach하면 그려 둔 화면부터 온다.
    #[serde(rename = "pty.detach")]
    Detach { session_id: String },
    #[serde(rename = "pty.input")]
    Input {
        session_id: String,
        data: String,
        input_id: Option<u64>,
    },
    #[serde(rename = "pty.review_input")]
    ReviewInput {
        session_id: String,
        conversation_id: String,
        input_id: u64,
        data: String,
    },
    #[serde(rename = "pty.resize")]
    Resize {
        session_id: String,
        cols: u16,
        rows: u16,
    },
}

/// 서버 → 클라이언트 터미널 출력. `data`는 base64.
#[derive(Debug, Serialize)]
#[serde(tag = "type", rename = "pty.output")]
struct PtyOutput<'a> {
    session_id: &'a str,
    data: String,
    /// true면 클라이언트가 그 터미널을 지우고 `data`(그려 둔 화면)부터 다시 그린다 (DESIGN.md 6.2).
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    reset: bool,
    /// 다시 그릴 출력(attach·`reset` 때 그려 둔 화면)을 그릴 크기. 클라이언트는 `offset` 바이트부터를
    /// 그 크기로 그린 뒤 자기 크기로 돌아간다. 실시간 출력에는 없다 (DESIGN.md 6.2).
    #[serde(skip_serializing_if = "<[SizeMark]>::is_empty")]
    sizes: &'a [SizeMark],
}

#[cfg(test)]
fn output_json(session_id: &str, bytes: &[u8]) -> Option<String> {
    output_message(session_id, bytes, false, &[])
}

fn output_message(
    session_id: &str,
    bytes: &[u8],
    reset: bool,
    sizes: &[SizeMark],
) -> Option<String> {
    serde_json::to_string(&PtyOutput {
        session_id,
        data: base64::engine::general_purpose::STANDARD.encode(bytes),
        reset,
        sizes,
    })
    .ok()
}

/// 중계가 연결들에 나눠 주는 것.
#[derive(Debug, Clone)]
enum FeedItem {
    /// 보드 이벤트와 그 JSON. JSON은 한 번만 만들고 모든 연결이 같은 버퍼를 쓴다.
    Event(Arc<BoardEvent>, Utf8Bytes),
    /// 중계가 보드 이벤트를 놓쳤다. 연결마다 전체 상태를 다시 보낸다.
    Resync,
}

/// 보드 이벤트를 한 번만 직렬화해서 모든 WebSocket 연결에 나눠 주는 중계.
/// 첫 연결 때 중계 작업을 띄운다 (그때는 tokio 런타임 안이다).
#[derive(Default)]
pub struct Feed {
    tx: OnceLock<broadcast::Sender<FeedItem>>,
}

impl Feed {
    fn subscribe(&self, board: &Board) -> broadcast::Receiver<FeedItem> {
        self.tx
            .get_or_init(|| {
                let (tx, _) = broadcast::channel(FEED_CAPACITY);
                tokio::spawn(relay(board.subscribe(), tx.clone()));
                tx
            })
            .subscribe()
    }
}

async fn relay(mut rx: broadcast::Receiver<BoardEvent>, tx: broadcast::Sender<FeedItem>) {
    loop {
        let item = match rx.recv().await {
            Ok(event) => match serde_json::to_string(&event) {
                Ok(text) => FeedItem::Event(Arc::new(event), text.into()),
                Err(_) => continue,
            },
            Err(RecvError::Lagged(_)) => FeedItem::Resync,
            Err(RecvError::Closed) => return,
        };
        // 연결이 하나도 없으면 받을 곳이 없다. 오류가 아니다.
        let _ = tx.send(item);
    }
}

pub async fn handler(
    State(st): State<AppState>,
    headers: HeaderMap,
    from_session: Option<axum::Extension<super::auth::FromSession>>,
    ws: WebSocketUpgrade,
) -> Response {
    // 세션 안에서 온 연결은 보기만 한다(DESIGN.md 7장 12): 답할 UI로 세지 않고 입력·크기 메시지는 버린다.
    let caller = from_session.map(|axum::Extension(f)| f.0);
    let ui = !is_cli(&headers) && caller.is_none();
    ws.protocols([WS_PROTOCOL])
        .max_message_size(MAX_CLIENT_MESSAGE)
        .max_frame_size(MAX_CLIENT_MESSAGE)
        .on_upgrade(move |socket| run(socket, st, ui, caller))
}

/// CLI라고 밝힌 연결인지. 권한에 답할 수 없어 답할 UI로 세지 않는다 (DESIGN.md 4.4).
fn is_cli(headers: &HeaderMap) -> bool {
    headers
        .get(CLIENT_HEADER)
        .is_some_and(|v| v.as_bytes() == CLI_CLIENT.as_bytes())
}

/// 보드 스냅샷 앞뒤 틀 (DESIGN.md 6.2). 클라이언트는 그 사이의 `session.upserted`를 모았다가
/// 끝 표시에서 세션 목록을 통째로 바꾼다. 그래서 밀린 동안 놓친 `session.removed`도 맞춰진다.
pub(crate) const SNAPSHOT_BEGIN: &str = r#"{"type":"board.snapshot_begin"}"#;
pub(crate) const SNAPSHOT_END: &str = r#"{"type":"board.snapshot_end"}"#;

/// 연결 직후와 다시 맞출 때 보내는 메시지들: 시작 표시, 지금 세션마다 `session.upserted`, 팀마다
/// `team.upserted`, 끝 표시.
fn snapshot_messages(board: &Board, teams: Vec<Team>) -> Vec<String> {
    let mut out = vec![SNAPSHOT_BEGIN.to_owned()];
    out.extend(board.sessions(None).into_iter().filter_map(|session| {
        serde_json::to_string(&BoardEvent::SessionUpserted {
            session: Box::new(session),
        })
        .ok()
    }));
    out.extend(teams.into_iter().filter_map(|team| {
        serde_json::to_string(&BoardEvent::TeamUpserted {
            team: Box::new(team),
        })
        .ok()
    }));
    out.push(SNAPSHOT_END.to_owned());
    out
}

async fn send_snapshot(socket: &mut WebSocket, st: &AppState) -> bool {
    for text in snapshot_messages(&st.board, st.teams.snapshot()) {
        if !send_text(socket, text).await {
            return false;
        }
    }
    true
}

async fn send_text(socket: &mut WebSocket, text: impl Into<Utf8Bytes>) -> bool {
    send_within(socket.send(Message::Text(text.into()))).await
}

/// 소켓 보내기를 [`SEND_TIMEOUT`]까지만 기다린다. 넘거나 실패하면 false(연결을 닫는다).
/// 받지 않는 클라이언트 하나가 이 연결의 보드 이벤트와 입력 처리를 붙잡지 않게 한다.
async fn send_within<E>(send: impl Future<Output = Result<(), E>>) -> bool {
    matches!(tokio::time::timeout(SEND_TIMEOUT, send).await, Ok(Ok(())))
}

/// 서버 Ping과 답을 잰다. 보낸 Ping 뒤 [`PONG_TIMEOUT`] 동안 아무것도 오지 않으면 끊는다.
struct Heartbeat {
    last_tick: Instant,
    /// 마지막으로 클라이언트에게서 무엇이든(Pong 포함) 받은 때.
    heard: Instant,
    /// 아직 답을 기다리는 가장 이른 Ping을 보낸 때.
    ping_sent: Option<Instant>,
}

impl Heartbeat {
    fn new(now: Instant) -> Self {
        Heartbeat {
            last_tick: now,
            heard: now,
            ping_sent: None,
        }
    }

    fn heard(&mut self, now: Instant) {
        self.heard = now;
    }

    /// Ping 틱. true면 Ping을 보내고 이어 가고, false면 연결을 닫는다.
    fn tick(&mut self, now: Instant) -> bool {
        let gap = now.saturating_duration_since(self.last_tick);
        self.last_tick = now;
        if gap > PING_INTERVAL * 2 {
            // 절전 등으로 틱 사이가 크게 벌어졌다. 그동안 Pong이 올 틈이 없었으니 다시 잰다.
            self.ping_sent = Some(now);
            return true;
        }
        match self.ping_sent {
            Some(sent) if self.heard < sent => now.saturating_duration_since(sent) < PONG_TIMEOUT,
            _ => {
                self.ping_sent = Some(now);
                true
            }
        }
    }
}

// 같은 PTY의 창끼리만 크기 변경을 직렬화한다. 마지막 창을 닫으면 잠금도 해제된다.
type Owner = tokio::sync::Mutex<std::sync::Weak<()>>;
#[derive(Default)]
pub(super) struct SizeOwners(std::sync::Mutex<HashMap<Uuid, std::sync::Weak<Owner>>>);

impl SizeOwners {
    fn window(&self, tag: Uuid) -> WindowSize {
        let mut owners = self.0.lock().unwrap_or_else(|e| e.into_inner());
        owners.retain(|_, entry| entry.strong_count() != 0);
        let entry = owners.entry(tag).or_default();
        let owner = entry.upgrade().unwrap_or_default();
        *entry = Arc::downgrade(&owner);
        WindowSize {
            owner,
            ..Default::default()
        }
    }
}

#[derive(Default)]
struct WindowSize {
    owner: Arc<Owner>,
    token: Arc<()>,
    size: Option<(u16, u16)>,
}

impl WindowSize {
    // None은 이 창에서 입력을 시작한다는 뜻이다. 같은 창의 연속 입력에는 시스템 호출이 없다.
    async fn apply<F: Future<Output = bool>>(
        &mut self,
        size: Option<(u16, u16)>,
        resize: impl FnOnce((u16, u16)) -> F,
    ) {
        if size.is_some() {
            self.size = size;
        }
        let Some(target) = self.size else { return };
        let mut current = self.owner.lock().await;
        if let Some(active) = current.upgrade() {
            let is_owner = Arc::ptr_eq(&active, &self.token);
            // 크기 알림은 현재 창만 적용하고, 입력은 창이 바뀔 때만 크기를 복구한다.
            match size {
                Some(_) if !is_owner => return,
                None if is_owner => return,
                _ => {}
            }
        }
        if resize(target).await {
            *current = Arc::downgrade(&self.token);
        } else {
            *current = Default::default();
        }
    }

    #[cfg(test)]
    async fn request(&mut self, size: Option<(u16, u16)>) -> Option<(u16, u16)> {
        let mut applied = None;
        self.apply(size, |v| {
            applied = Some(v);
            std::future::ready(true)
        })
        .await;
        applied
    }
}

async fn resize_pty(st: &AppState, id: &str, (cols, rows): (u16, u16)) -> bool {
    let launcher = st.launcher.clone();
    let id = id.to_owned();
    match tokio::task::spawn_blocking(move || launcher.resize(&id, cols, rows)).await {
        Ok(Ok(())) => true,
        error => {
            tracing::debug!("pty.resize failed: {error:?}");
            false
        }
    }
}

/// attach한 터미널 하나의 전달 작업.
struct Forward {
    window: WindowSize,
    task: JoinHandle<()>,
    /// 출력에 쓰는 현재 세션 id. 첫 hook에서 tag 문자열이 Claude session_id로 바뀐다.
    /// 출력 조각마다 보드를 뒤지지 않고, 연결이 받는 보드 이벤트로 갱신한다.
    id: watch::Sender<String>,
    /// 이 전달 작업의 번호. 보내기 큐의 출력에도 붙어, 다시 attach하기 전 출력을 가려낸다.
    generation: u64,
}

/// 전달 작업이 연결의 보내기 큐에 넣는 출력 메시지.
struct Queued {
    tag: Uuid,
    generation: u64,
    text: String,
}

impl Drop for Forward {
    fn drop(&mut self) {
        self.task.abort();
    }
}

/// 연결 하나가 attach한 터미널들. 연결이 끝나면 전달 작업을 모두 멈춘다.
#[derive(Default)]
struct Attached {
    tasks: HashMap<Uuid, Forward>,
    generations: u64,
}

impl Attached {
    fn window(&mut self, st: &AppState, id: &str) -> Option<&mut WindowSize> {
        let tag = id
            .parse::<Uuid>()
            .ok()
            .filter(|t| self.tasks.contains_key(t))
            .or_else(|| st.board.owned_tag(id))?;
        Some(&mut self.tasks.get_mut(&tag)?.window)
    }

    fn next_generation(&mut self) -> u64 {
        self.generations += 1;
        self.generations
    }

    /// 전달 작업을 넣는다. 그 터미널의 이전 작업은 멈춘다(Forward를 버릴 때).
    fn insert(
        &mut self,
        tag: Uuid,
        generation: u64,
        task: JoinHandle<()>,
        window: WindowSize,
        id: watch::Sender<String>,
    ) {
        self.tasks.insert(
            tag,
            Forward {
                window,
                task,
                id,
                generation,
            },
        );
    }

    /// 보내기 큐에서 꺼낸 출력을 보낼지. 그 터미널을 다시 attach했으면 이전 작업의 출력은 버린다
    /// (새 화면 뒤에 옛 출력이 그려지지 않게). 떼었거나 끝난 터미널의 마지막 출력은 보낸다.
    fn current(&self, tag: Uuid, generation: u64) -> bool {
        self.tasks
            .get(&tag)
            .is_none_or(|f| f.generation == generation)
    }

    /// 보드 이벤트에서 attach한 터미널의 현재 id를 갱신한다.
    fn note_event(&self, event: &BoardEvent) {
        match event {
            BoardEvent::SessionUpserted { session } => {
                if let Some(f) = self.tasks.get(&session.origin.tag()) {
                    set_id(&f.id, &session.id);
                }
            }
            // 지워진 세션의 출력은 tag 문자열로 보낸다 (전처럼 보드에 없으면 tag).
            BoardEvent::SessionRemoved { session_id } => {
                for (tag, f) in &self.tasks {
                    if *f.id.borrow() == *session_id {
                        set_id(&f.id, &tag.to_string());
                    }
                }
            }
            _ => {}
        }
    }

    /// 세션 안 연결(`caller`)이 attach해 둔 터미널 중 그새 남의 팀 리더가 된 것을 뗀다(attach 때와 같은 규칙).
    /// 뗀 터미널의 현재 id들.
    fn drop_foreign_leaders(&mut self, st: &AppState, me: Uuid) -> Vec<String> {
        let gone: Vec<Uuid> = self
            .tasks
            .keys()
            .copied()
            .filter(|t| foreign_leader(st, me, *t))
            .collect();
        gone.into_iter()
            .filter_map(|t| self.tasks.remove(&t))
            .map(|f| f.id.borrow().clone())
            .collect()
    }

    /// 보드 이벤트를 놓쳤을 때: 현재 id를 보드에서 다시 읽는다.
    fn refresh_ids(&self, board: &Board) {
        for (tag, f) in &self.tasks {
            let id = board
                .session_id_for_tag(*tag)
                .unwrap_or_else(|| tag.to_string());
            set_id(&f.id, &id);
        }
    }
}

fn set_id(tx: &watch::Sender<String>, id: &str) {
    tx.send_if_modified(|cur| {
        if cur == id {
            false
        } else {
            id.clone_into(cur);
            true
        }
    });
}

/// `target`이 세션 `me`가 아닌 팀 리더의 터미널인지. 세션 안에서는 이런 터미널을 보지 못한다:
/// 리더 권한 안내의 확인 코드가 거기에만 있다(DESIGN.md 4.9, 7장 12).
fn foreign_leader(st: &AppState, me: Uuid, target: Uuid) -> bool {
    target != me
        && st
            .teams
            .team_of(target)
            .is_some_and(|t| t.leader == Some(target))
}

/// 세션 안 연결에서 남의 리더가 된 터미널을 떼고 `pty.attach_failed`로 알린다. 소켓이 끊겼으면 false.
async fn detach_foreign_leaders(
    socket: &mut WebSocket,
    st: &AppState,
    attached: &mut Attached,
    caller: Option<Uuid>,
) -> bool {
    let Some(me) = caller else {
        return true;
    };
    for id in attached.drop_foreign_leaders(st, me) {
        let text = serde_json::json!({
            "type": "pty.attach_failed", "session_id": id, "error": "from_session"
        });
        if !send_text(socket, text.to_string()).await {
            return false;
        }
    }
    true
}

/// 권한에 답할 수 있는 `/ws` 연결(앱) 수를 센다(Jira 알림 폴러, 권한 대기가 본다). CLI 연결은 세지 않는다.
/// 연결이 끝나면 줄인다.
/// 마지막 연결이 끝나면 보드에서 답을 기다리던 권한 요청을 결정 없이 만료시킨다 (DESIGN.md 4.4).
/// 리더가 답할 수 있는 팀원 요청은 남긴다(4.9).
struct ClientCount {
    count: Arc<AtomicUsize>,
    board: Arc<Board>,
    teams: Arc<pitwall_core::team::TeamHub>,
}

impl ClientCount {
    fn new(st: &AppState) -> Self {
        st.ws_clients.fetch_add(1, Ordering::SeqCst);
        ClientCount {
            count: st.ws_clients.clone(),
            board: st.board.clone(),
            teams: st.teams.clone(),
        }
    }
}

impl Drop for ClientCount {
    fn drop(&mut self) {
        if self.count.fetch_sub(1, Ordering::SeqCst) == 1 {
            let teams = &self.teams;
            self.board
                .expire_waiting_permissions(jiff::Timestamp::now(), |id| {
                    teams.leader_can_answer(id)
                });
        }
    }
}

/// `caller`: 세션 안에서 온 연결이면 그 세션 tag(보기 전용).
async fn run(mut socket: WebSocket, st: AppState, ui: bool, caller: Option<Uuid>) {
    let _count = ui.then(|| ClientCount::new(&st));
    // 구독을 먼저 해야 스냅샷과 그 사이의 변경을 놓치지 않는다.
    let mut rx = st.ws_feed.subscribe(&st.board);
    if !send_snapshot(&mut socket, &st).await {
        return;
    }
    let (out_tx, mut out_rx) = mpsc::channel::<Queued>(OUTPUT_QUEUE);
    let mut attached = Attached::default();
    let mut ping = tokio::time::interval_at(Instant::now() + PING_INTERVAL, PING_INTERVAL);
    ping.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
    let mut heartbeat = Heartbeat::new(Instant::now());
    loop {
        tokio::select! {
            _ = ping.tick() => {
                if !heartbeat.tick(Instant::now()) {
                    tracing::debug!("websocket client silent; closing");
                    return;
                }
                if !send_within(socket.send(Message::Ping(Default::default()))).await {
                    return;
                }
            }
            item = rx.recv() => match item {
                Ok(FeedItem::Event(event, text)) => {
                    attached.note_event(&event);
                    if !send_text(&mut socket, text).await {
                        return;
                    }
                    // 리더는 세션을 보드에 넣은 뒤에 정해진다: 그 사이 attach한 것도 뗀다.
                    if matches!(*event, BoardEvent::TeamUpserted { .. })
                        && !detach_foreign_leaders(&mut socket, &st, &mut attached, caller).await
                    {
                        return;
                    }
                }
                // 너무 밀렸으면 전체 상태를 다시 보낸다.
                Ok(FeedItem::Resync) | Err(RecvError::Lagged(_)) => {
                    attached.refresh_ids(&st.board);
                    if !send_snapshot(&mut socket, &st).await
                        || !detach_foreign_leaders(&mut socket, &st, &mut attached, caller).await
                    {
                        return;
                    }
                }
                Err(RecvError::Closed) => return,
            },
            Some(q) = out_rx.recv() => {
                if attached.current(q.tag, q.generation) && !send_text(&mut socket, q.text).await {
                    return;
                }
            }
            msg = socket.recv() => {
                // Pong·Ping 포함 무엇이든 오면 살아 있다.
                heartbeat.heard(Instant::now());
                match msg {
                    Some(Ok(Message::Text(text))) => {
                        if !handle_client(&mut socket, &st, &text, &out_tx, &mut attached, caller).await {
                            return;
                        }
                    }
                    Some(Ok(Message::Close(_))) | None | Some(Err(_)) => return,
                    Some(Ok(_)) => {}
                }
            }
        }
    }
}

/// 터미널 출력을 연결의 보내기 큐로 넘기는 작업 (DESIGN.md 6.2 "출력 모아 보내기").
/// 조각마다 메시지를 만들지 않고, 큐에 자리가 날 때까지 온 조각을 모아 한 메시지로 보낸다.
/// 못 보낸 출력이 [`RESYNC_BEHIND`]를 넘거나 실시간 채널이 밀리면(Lagged) 그것을 버리고, 큐에 자리가 날 때
/// `resync`로 그려 둔 화면과 새 구독을 한 번 받아 `reset`으로 보낸다. 그때까지 온 출력은 버린다.
/// 밀린 동안은 옛 구독을 놓는다. 쥐고 있으면 실시간 채널이 읽지 않은 출력(최대 1024조각 × 8KB)을 세션마다
/// 들고 있는다. 화면과 새 구독은 `resync`가 출력 잠금 안에서 함께 만드므로 빠지거나 겹치는 출력이 없다.
/// 다시 맞추기는 터미널마다 [`RESYNC_MIN_INTERVAL`]에 한 번까지다 (느린 연결에 화면을 거듭 만들어 쌓지 않게).
/// `stamp`는 보낼 메시지를 큐 항목으로 감싼다(전달 작업 번호를 붙인다).
fn forward<T: Send + 'static>(
    live: broadcast::Receiver<Arc<[u8]>>,
    id: watch::Receiver<String>,
    out: mpsc::Sender<T>,
    stamp: impl Fn(String) -> T + Send + 'static,
    resync: impl Fn() -> Option<Attachment> + Send + Sync + 'static,
) -> JoinHandle<()> {
    let resync = Arc::new(resync);
    tokio::spawn(async move {
        let mut pending = Pending::default();
        // 마지막 메시지를 보낸 때. 쉬다가 온 출력(키 입력 되울림)은 바로 보낸다.
        let mut sent_at: Option<Instant> = None;
        // None이면 많이 밀려 그려 둔 화면으로 다시 맞춰야 한다. 그동안은 구독 없이 출력을 받지 않는다.
        let mut live = Some(live);
        let mut resynced_at: Option<Instant> = None;
        loop {
            let stale = live.is_none();
            let wait = if stale {
                resynced_at.map(|t| t + RESYNC_MIN_INTERVAL)
            } else {
                // 출력이 이어지는 동안은 [SEND_INTERVAL]에 한 번만 보낸다(그동안 온 조각을 모은다).
                sent_at
                    .map(|t| t + SEND_INTERVAL)
                    .filter(|_| pending.data.len() < SEND_NOW_BYTES)
            }
            .filter(|due| *due > Instant::now());
            let ready = async {
                if let Some(due) = wait {
                    tokio::time::sleep_until(due).await;
                }
                out.reserve().await
            };
            tokio::select! {
                // 자리가 났으면 모인 것(또는 다시 맞출 화면)부터 보낸다.
                biased;
                permit = ready, if stale || !pending.data.is_empty() => {
                    let Ok(permit) = permit else { return };
                    let text = if stale {
                        let current = id.borrow().clone();
                        let Some((text, fresh)) = snapshot_message(&resync, current).await else {
                            return;
                        };
                        live = Some(fresh);
                        resynced_at = Some(Instant::now());
                        text
                    } else {
                        pending.take(&id.borrow())
                    };
                    if let Some(text) = text {
                        permit.send(stamp(text));
                        sent_at = Some(Instant::now());
                    }
                }
                chunk = recv_live(&mut live), if !stale => match chunk {
                    Ok(chunk) => {
                        pending.push(&chunk);
                        if pending.behind > RESYNC_BEHIND {
                            // 많이 밀렸다. 놓친 출력 대신 그려 둔 화면으로 다시 맞춘다.
                            tracing::debug!(behind = pending.behind, "pty output behind; resending screen snapshot");
                            pending = Pending::default();
                            live = None;
                        }
                    }
                    Err(RecvError::Lagged(n)) => {
                        // 놓친 출력을 건너뛰면 xterm 상태(대체 화면, 커서, 색)가 어긋난다.
                        // attach처럼 그려 둔 화면부터 다시 보내고 클라이언트가 화면을 지우게 한다.
                        tracing::debug!(skipped = n, "pty output lagged; resending screen snapshot");
                        pending = Pending::default();
                        live = None;
                    }
                    Err(RecvError::Closed) => {
                        // PTY가 끝났다. 모인 것은 보내고 끝낸다.
                        let text = pending.take(&id.borrow());
                        if let Some(text) = text {
                            let _ = out.send(stamp(text)).await;
                        }
                        return;
                    }
                },
            }
        }
    })
}

/// 구독이 있으면 다음 출력. 없으면(다시 맞추기를 기다리는 중) 오지 않는다.
async fn recv_live(
    live: &mut Option<broadcast::Receiver<Arc<[u8]>>>,
) -> Result<Arc<[u8]>, RecvError> {
    match live {
        Some(rx) => rx.recv().await,
        None => std::future::pending().await,
    }
}

/// 그려 둔 화면을 다시 받아 `reset` 메시지와 새 구독으로 만든다. PTY가 없어졌으면 None.
/// 화면 만들기(출력 잠금 안)와 base64·JSON은 오래 걸릴 수 있어(최대 1 MiB 남짓) 비동기 작업 스레드가 아니라
/// blocking 스레드에서 한다. 보내는 내용은 attach와 같다.
async fn snapshot_message<R>(
    resync: &Arc<R>,
    id: String,
) -> Option<(Option<String>, broadcast::Receiver<Arc<[u8]>>)>
where
    R: Fn() -> Option<Attachment> + Send + Sync + 'static,
{
    let resync = resync.clone();
    tokio::task::spawn_blocking(move || {
        let again = resync()?;
        Some((reset_message(&id, &again), again.live))
    })
    .await
    .ok()
    .flatten()
}

/// 그려 둔 화면을 `reset` 메시지로. 화면이 비었으면 None.
fn reset_message(id: &str, a: &Attachment) -> Option<String> {
    if a.backlog.is_empty() {
        return None;
    }
    output_message(id, &a.backlog, true, &a.sizes)
}

/// 한 터미널의 아직 보내지 않은 출력.
#[derive(Default)]
struct Pending {
    data: Vec<u8>,
    /// 마지막으로 보내거나 다시 맞춘 뒤 모인 바이트 수. [`RESYNC_BEHIND`]를 넘으면 다시 맞춘다.
    behind: usize,
}

impl Pending {
    fn push(&mut self, chunk: &[u8]) {
        self.data.extend_from_slice(chunk);
        self.behind += chunk.len();
    }

    /// 모인 출력을 메시지 하나로 꺼낸다. 비었으면 None.
    fn take(&mut self, id: &str) -> Option<String> {
        if self.data.is_empty() {
            return None;
        }
        let text = output_message(id, &self.data, false, &[]);
        *self = Pending::default();
        text
    }
}

/// 입력 큐가 차서 입력을 버렸는지 (프로세스가 입력을 안 읽거나 너무 많이 붙여넣음).
fn input_dropped(e: &PtyAccessError) -> bool {
    matches!(e, PtyAccessError::Pty(PtyError::InputBusy))
}

/// 클라이언트 메시지 하나를 처리한다. 잘못된 메시지는 무시한다. 소켓이 끊겼으면 false.
async fn handle_client(
    socket: &mut WebSocket,
    st: &AppState,
    text: &str,
    out_tx: &mpsc::Sender<Queued>,
    attached: &mut Attached,
    caller: Option<Uuid>,
) -> bool {
    let msg = match serde_json::from_str::<ClientMessage>(text) {
        Ok(m) => m,
        Err(e) => {
            tracing::debug!("ignored websocket message: {e}");
            return true;
        }
    };
    if caller.is_some()
        && !matches!(
            msg,
            ClientMessage::Attach { .. } | ClientMessage::Detach { .. }
        )
    {
        tracing::debug!("ignored websocket message from a session process");
        // 입력은 버렸다고 알린다: `pitwall send`가 성공으로 보이지 않게.
        if let ClientMessage::Input { session_id, .. }
        | ClientMessage::ReviewInput { session_id, .. } = &msg
        {
            let text = serde_json::json!({
                "type": "pty.input_failed", "session_id": session_id, "error": "from_session"
            });
            return send_text(socket, text.to_string()).await;
        }
        return true;
    }
    match msg {
        ClientMessage::Attach { session_id } => {
            // 세션 안에서는 남의 리더 터미널을 보지 못한다.
            if let Some(me) = caller
                && let Some(target) = st.board.owned_tag(&session_id)
                && foreign_leader(st, me, target)
            {
                let text = serde_json::json!({
                    "type": "pty.attach_failed", "session_id": session_id, "error": "from_session"
                });
                return send_text(socket, text.to_string()).await;
            }
            // 화면 만들기와 base64·JSON은 blocking 스레드에서 한다 ([`snapshot_message`]와 같은 까닭).
            let launcher = st.launcher.clone();
            let board = st.board.clone();
            let attached_now = tokio::task::spawn_blocking(move || {
                let (tag, a) = launcher.attach(&session_id).ok()?;
                let id = board.session_id_for_tag(tag).unwrap_or(session_id);
                let text = reset_message(&id, &a);
                Some((tag, id, text, a.live))
            })
            .await
            .ok()
            .flatten();
            let Some((tag, id, text, live)) = attached_now else {
                tracing::debug!("pty.attach: not an owned session");
                return true;
            };
            // 이전 전달 작업은 Forward를 버릴 때 멈춘다.
            let window = attached
                .tasks
                .remove(&tag)
                .map(|mut old| std::mem::take(&mut old.window))
                .unwrap_or_else(|| st.size_owners.window(tag));
            // 끝난 PTY의 전달 작업은 스스로 끝난다. 목록에서도 치운다.
            attached.tasks.retain(|_, f| !f.task.is_finished());
            // 그려 둔 화면 먼저, `reset`으로: 다시 attach하면(화면을 다시 열 때) 클라이언트가 지우고 새로 그린다.
            // 그 뒤 실시간 출력 (attach가 둘 사이를 빈틈없이 잇는다).
            if let Some(text) = text
                && !send_text(socket, text).await
            {
                return false;
            }
            let (id_tx, id_rx) = watch::channel(id);
            let launcher = st.launcher.clone();
            let resync = move || launcher.attach(&tag.to_string()).ok().map(|(_, a)| a);
            let generation = attached.next_generation();
            let stamp = move |text| Queued {
                tag,
                generation,
                text,
            };
            let task = forward(live, id_rx, out_tx.clone(), stamp, resync);
            attached.insert(tag, generation, task, window, id_tx);
        }
        ClientMessage::Detach { session_id } => {
            // 보드에서 이미 지운 세션이면 tag 문자열로 온 것만 찾는다.
            let tag = st
                .board
                .owned_tag(&session_id)
                .or_else(|| session_id.parse::<Uuid>().ok());
            if let Some(tag) = tag {
                attached.tasks.remove(&tag);
            }
        }
        ClientMessage::Input {
            session_id,
            data,
            input_id,
        } => {
            if let Some(window) = attached.window(st, &session_id) {
                window
                    .apply(None, |size| resize_pty(st, &session_id, size))
                    .await;
            }
            // PTY마다 있는 쓰기 스레드의 큐에 넣기만 한다 (순서는 큐가 지킨다).
            // 프로세스가 입력을 안 읽어 쓰기가 막혀도 이 연결은 멈추지 않는다.
            let start = std::time::Instant::now();
            let sent = st.launcher.input(&session_id, data.as_bytes());
            let dropped = sent.as_ref().err().is_some_and(input_dropped);
            super::api::count_input(
                start.elapsed().as_micros() as u64,
                dropped,
                sent.is_err() && !dropped,
            );
            match &sent {
                // 사용자가 친 것만 허브에 알린다(허브가 넣은 것은 이 길로 오지 않는다). 팀원이 아니면 바로 돌아온다.
                Ok(()) => st.teams.on_user_input(&session_id, data.as_bytes()),
                // 입력이 버려졌다(큐가 참). 사용자가 알아챌 수 있게 info로 남긴다. 내용은 남기지 않는다.
                Err(e) if input_dropped(e) => {
                    tracing::info!(bytes = data.len(), "pty.input dropped: {e}");
                }
                Err(e) => tracing::debug!("pty.input failed: {e}"),
            }
            // owned 세션에 친 글을 버렸으면 보낸 연결에 알린다 (DESIGN.md 6.2). 보드에 없는 id는 지금처럼 무시한다.
            if matches!(sent, Err(PtyAccessError::Pty(_))) {
                let mut text =
                    serde_json::json!({"type": "pty.input_failed", "session_id": session_id});
                if let Some(id) = input_id {
                    text["input_id"] = id.into();
                }
                return send_text(socket, text.to_string()).await;
            }
        }
        ClientMessage::ReviewInput {
            session_id,
            conversation_id,
            input_id,
            data,
        } => {
            if let Some(window) = attached.window(st, &session_id) {
                window
                    .apply(None, |size| resize_pty(st, &session_id, size))
                    .await;
            }
            let accepted = input_id != 0
                && st
                    .launcher
                    .review_input(&session_id, &conversation_id, data.as_bytes());
            if accepted {
                st.teams.on_user_input(&session_id, data.as_bytes());
            }
            let result = serde_json::json!({
                "type": "pty.review_result", "session_id": session_id, "input_id": input_id, "accepted": accepted
            });
            return send_text(socket, result.to_string()).await;
        }
        ClientMessage::Resize {
            session_id,
            cols,
            rows,
        } => {
            if cols == 0 || rows == 0 {
                return true;
            }
            if let Some(window) = attached.window(st, &session_id) {
                window
                    .apply(Some((cols, rows)), |size| resize_pty(st, &session_id, size))
                    .await;
            } else {
                resize_pty(st, &session_id, (cols, rows)).await;
            }
        }
    }
    true
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn input_window_controls_pty_size() {
        let owners = SizeOwners::default();
        let tag = Uuid::new_v4();
        let mut portrait = owners.window(tag);
        let mut wide = owners.window(tag);
        assert_eq!(portrait.request(Some((90, 79))).await, Some((90, 79)));
        assert_eq!(wide.request(Some((120, 36))).await, None);
        assert_eq!(portrait.request(None).await, None);
        assert_eq!(wide.request(None).await, Some((120, 36)));
        assert_eq!(portrait.request(Some((80, 70))).await, None);
        assert_eq!(portrait.request(None).await, Some((80, 70)));
        assert_eq!(portrait.request(Some((78, 65))).await, Some((78, 65)));
        let mut other = owners.window(Uuid::new_v4());
        assert_eq!(other.request(Some((55, 60))).await, Some((55, 60)));
        drop(portrait);
        assert_eq!(wide.request(Some((110, 36))).await, Some((110, 36)));
    }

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

    #[test]
    fn reset_is_sent_only_when_set() {
        let v: serde_json::Value = serde_json::from_str(&output_json("s1", b"x").unwrap()).unwrap();
        assert!(v.get("reset").is_none());
        let v: serde_json::Value =
            serde_json::from_str(&output_message("s1", b"x", true, &[]).unwrap()).unwrap();
        assert_eq!(v["reset"], true);
    }

    /// 다시 그릴 출력(attach·reset)에는 크기 표시가 붙는다. 실시간 출력에는 없다 (DESIGN.md 6.2).
    #[test]
    fn backlog_carries_size_marks() {
        let sizes = [
            SizeMark {
                offset: 0,
                cols: 120,
                rows: 30,
            },
            SizeMark {
                offset: 4,
                cols: 120,
                rows: 41,
            },
        ];
        let v: serde_json::Value =
            serde_json::from_str(&output_message("s1", b"abcdef", false, &sizes).unwrap()).unwrap();
        assert_eq!(
            v["sizes"],
            serde_json::json!([
                { "offset": 0, "cols": 120, "rows": 30 },
                { "offset": 4, "cols": 120, "rows": 41 },
            ])
        );
        let v: serde_json::Value = serde_json::from_str(&output_json("s1", b"x").unwrap()).unwrap();
        assert!(v.get("sizes").is_none());
    }

    /// 실시간 출력이 밀리면(Lagged) 그려 둔 화면을 `reset`으로 다시 보내고 새 구독으로 이어 간다.
    #[tokio::test]
    async fn lagged_output_is_resynced_from_ring_buffer() {
        use base64::Engine;
        let (tx, live) = broadcast::channel::<Arc<[u8]>>(2);
        for i in 0..5u8 {
            tx.send(Arc::from(&[b'0' + i][..])).unwrap();
        }
        let (tx2, live2) = broadcast::channel::<Arc<[u8]>>(8);
        let fresh = std::sync::Mutex::new(Some(live2));
        let (_id_tx, id) = watch::channel("s1".to_owned());
        let (out, mut out_rx) = mpsc::channel(8);
        let _task = forward(live, id, out, std::convert::identity, move || {
            Some(Attachment {
                backlog: b"SNAP".to_vec(),
                sizes: vec![SizeMark {
                    offset: 0,
                    cols: 80,
                    rows: 24,
                }],
                live: fresh.lock().unwrap().take()?,
            })
        });
        let wait = std::time::Duration::from_secs(5);
        let next = |text: Option<String>| -> serde_json::Value {
            serde_json::from_str(&text.expect("출력이 와야 한다")).unwrap()
        };
        let first = next(tokio::time::timeout(wait, out_rx.recv()).await.unwrap());
        assert_eq!(first["reset"], true);
        assert_eq!(first["session_id"], "s1");
        let data = base64::engine::general_purpose::STANDARD
            .decode(first["data"].as_str().unwrap())
            .unwrap();
        assert_eq!(data, b"SNAP");
        assert_eq!(first["sizes"][0]["rows"], 24, "reset에도 크기 표시");

        tx2.send(Arc::from(&b"after"[..])).unwrap();
        let second = next(tokio::time::timeout(wait, out_rx.recv()).await.unwrap());
        assert!(second.get("reset").is_none());
        assert_eq!(second["data"], "YWZ0ZXI=");
    }

    fn payload(text: &str) -> (Vec<u8>, bool) {
        let v: serde_json::Value = serde_json::from_str(text).unwrap();
        let data = base64::engine::general_purpose::STANDARD
            .decode(v["data"].as_str().unwrap())
            .unwrap();
        (data, v.get("reset").is_some())
    }

    /// 다른 작업(전달 작업)이 받은 것을 다 처리할 때까지 기다린다.
    async fn settle() {
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }

    async fn next_out(rx: &mut mpsc::Receiver<String>) -> (Vec<u8>, bool) {
        let wait = std::time::Duration::from_secs(5);
        let text = tokio::time::timeout(wait, rx.recv())
            .await
            .unwrap()
            .expect("출력이 와야 한다");
        payload(&text)
    }

    /// 보내기 큐가 차 있는 동안 온 조각은 모았다가 자리가 나면 한 메시지로 보낸다 (DESIGN.md 6.2 "출력 모아 보내기").
    #[tokio::test]
    async fn output_is_coalesced_while_the_queue_is_full() {
        let (tx, live) = broadcast::channel::<Arc<[u8]>>(64);
        let (_id_tx, id) = watch::channel("s1".to_owned());
        let (out, mut out_rx) = mpsc::channel(1);
        let _task = forward(live, id, out, std::convert::identity, || None);
        tx.send(Arc::from(&b"a"[..])).unwrap();
        settle().await;
        for c in [&b"b"[..], b"c", b"d"] {
            tx.send(Arc::from(c)).unwrap();
        }
        settle().await;
        assert_eq!(next_out(&mut out_rx).await, (b"a".to_vec(), false));
        assert_eq!(next_out(&mut out_rx).await, (b"bcd".to_vec(), false));
    }

    /// 출력이 이어지면 터미널마다 [SEND_INTERVAL]에 한 번만 보낸다. 쉬다가 온 첫 출력(키 입력 되울림)은 바로 간다.
    #[tokio::test(start_paused = true)]
    async fn streaming_output_is_sent_at_most_once_per_interval() {
        async fn run_others() {
            for _ in 0..20 {
                tokio::task::yield_now().await;
            }
        }
        let (tx, live) = broadcast::channel::<Arc<[u8]>>(64);
        let (_id_tx, id) = watch::channel("s1".to_owned());
        let (out, mut out_rx) = mpsc::channel(OUTPUT_QUEUE);
        let _task = forward(live, id, out, std::convert::identity, || None);
        tx.send(Arc::from(&b"a"[..])).unwrap();
        run_others().await;
        assert_eq!(payload(&out_rx.try_recv().unwrap()).0, b"a", "바로 보낸다");

        tx.send(Arc::from(&b"b"[..])).unwrap();
        tx.send(Arc::from(&b"c"[..])).unwrap();
        run_others().await;
        assert!(out_rx.try_recv().is_err(), "간격 안에서는 모은다");
        assert_eq!(next_out(&mut out_rx).await, (b"bc".to_vec(), false));

        tokio::time::sleep(Duration::from_secs(1)).await;
        tx.send(Arc::from(&b"d"[..])).unwrap();
        run_others().await;
        assert_eq!(
            payload(&out_rx.try_recv().unwrap()).0,
            b"d",
            "쉬었다 온 출력은 바로"
        );

        // 간격 안이라도 많이 모이면 기다리지 않는다.
        let big: Arc<[u8]> = Arc::from(vec![b'x'; SEND_NOW_BYTES]);
        tx.send(big).unwrap();
        run_others().await;
        assert_eq!(payload(&out_rx.try_recv().unwrap()).0.len(), SEND_NOW_BYTES);
    }

    /// 못 보낸 출력이 [`RESYNC_BEHIND`]를 넘으면 버리고 그려 둔 화면을 `reset`으로 보낸다. 그 뒤 출력은 이어 붙인다.
    /// 실시간 채널이 밀리기(Lagged) 전이라도 그렇다.
    #[tokio::test]
    async fn falling_behind_more_than_the_ring_resets_once() {
        use std::sync::atomic::{AtomicUsize, Ordering};
        let (tx, live) = broadcast::channel::<Arc<[u8]>>(64);
        let (tx2, live2) = broadcast::channel::<Arc<[u8]>>(64);
        let fresh = std::sync::Mutex::new(Some(live2));
        let calls = Arc::new(AtomicUsize::new(0));
        let counted = calls.clone();
        let (_id_tx, id) = watch::channel("s1".to_owned());
        let (out, mut out_rx) = mpsc::channel(1);
        let _task = forward(live, id, out, std::convert::identity, move || {
            counted.fetch_add(1, Ordering::SeqCst);
            Some(Attachment {
                backlog: b"SNAP".to_vec(),
                sizes: vec![],
                live: fresh.lock().unwrap().take()?,
            })
        });
        tx.send(Arc::from(&b"a"[..])).unwrap();
        settle().await;
        let big: Arc<[u8]> = Arc::from(vec![b'x'; 100 * 1024]);
        for _ in 0..3 {
            tx.send(big.clone()).unwrap();
        }
        settle().await;
        tx2.send(Arc::from(&b"after"[..])).unwrap();
        settle().await;
        assert_eq!(next_out(&mut out_rx).await, (b"a".to_vec(), false));
        assert_eq!(next_out(&mut out_rx).await, (b"SNAP".to_vec(), true));
        assert_eq!(next_out(&mut out_rx).await, (b"after".to_vec(), false));
        assert_eq!(calls.load(Ordering::SeqCst), 1, "reset은 한 번");
    }

    /// 밀려서 다시 맞추기를 기다리는 동안은 옛 구독을 놓는다 (실시간 채널이 읽지 않은 출력을 쥐지 않게).
    #[tokio::test]
    async fn stale_forward_drops_its_live_receiver_until_resync() {
        let (tx, live) = broadcast::channel::<Arc<[u8]>>(64);
        let (tx2, live2) = broadcast::channel::<Arc<[u8]>>(64);
        let fresh = std::sync::Mutex::new(Some(live2));
        let (_id_tx, id) = watch::channel("s1".to_owned());
        let (out, mut out_rx) = mpsc::channel(1);
        let _task = forward(live, id, out, std::convert::identity, move || {
            Some(Attachment {
                backlog: b"SNAP".to_vec(),
                sizes: vec![],
                live: fresh.lock().unwrap().take()?,
            })
        });
        tx.send(Arc::from(&b"a"[..])).unwrap();
        settle().await;
        let big: Arc<[u8]> = Arc::from(vec![b'x'; 100 * 1024]);
        for _ in 0..3 {
            tx.send(big.clone()).unwrap();
        }
        settle().await;
        assert_eq!(tx.receiver_count(), 0, "밀린 동안 옛 구독을 놓는다");
        assert!(tx.send(big.clone()).is_err(), "채널이 출력을 쥐지 않는다");

        assert_eq!(next_out(&mut out_rx).await, (b"a".to_vec(), false));
        assert_eq!(next_out(&mut out_rx).await, (b"SNAP".to_vec(), true));
        tx2.send(Arc::from(&b"after"[..])).unwrap();
        assert_eq!(next_out(&mut out_rx).await, (b"after".to_vec(), false));
        assert_eq!(
            tx2.receiver_count(),
            1,
            "다시 맞춘 뒤엔 새 구독으로 이어 간다"
        );
    }

    /// 보내기 큐가 막힌 동안 계속 밀려도 화면은 다시 만들지 않는다. 자리가 날 때 한 번만 만들고,
    /// 다음 다시 맞추기는 [`RESYNC_MIN_INTERVAL`]이 지나야 한다 (느린 연결에 화면을 거듭 쌓지 않게).
    #[tokio::test]
    async fn resync_is_built_once_per_free_slot_and_rate_limited() {
        use std::collections::VecDeque;
        use std::sync::atomic::{AtomicUsize, Ordering};
        let (tx, live) = broadcast::channel::<Arc<[u8]>>(64);
        let (tx2, live2) = broadcast::channel::<Arc<[u8]>>(64);
        let (_tx3, live3) = broadcast::channel::<Arc<[u8]>>(64);
        let fresh = std::sync::Mutex::new(VecDeque::from([live2, live3]));
        let calls = Arc::new(AtomicUsize::new(0));
        let counted = calls.clone();
        let (_id_tx, id) = watch::channel("s1".to_owned());
        let (out, mut out_rx) = mpsc::channel(1);
        let _task = forward(live, id, out, std::convert::identity, move || {
            counted.fetch_add(1, Ordering::SeqCst);
            Some(Attachment {
                backlog: b"SNAP".to_vec(),
                sizes: vec![],
                live: fresh.lock().unwrap().pop_front()?,
            })
        });
        tx.send(Arc::from(&b"a"[..])).unwrap();
        settle().await;
        let big: Arc<[u8]> = Arc::from(vec![b'x'; 100 * 1024]);
        for _ in 0..20 {
            // 밀리면 옛 구독을 놓으므로 받는 쪽이 없을 수 있다.
            let _ = tx.send(big.clone());
            settle().await;
        }
        assert_eq!(
            calls.load(Ordering::SeqCst),
            0,
            "큐가 막힌 동안은 만들지 않는다"
        );
        assert_eq!(next_out(&mut out_rx).await, (b"a".to_vec(), false));
        assert_eq!(next_out(&mut out_rx).await, (b"SNAP".to_vec(), true));
        assert_eq!(calls.load(Ordering::SeqCst), 1);

        // 바로 또 밀린다(첫 조각은 빈 큐로 나가고 나머지가 밀린다). 최소 간격 전에는 다시 만들지 않는다.
        for _ in 0..4 {
            tx2.send(big.clone()).unwrap();
        }
        tokio::time::sleep(Duration::from_millis(200)).await;
        assert_eq!(calls.load(Ordering::SeqCst), 1, "최소 간격 전");
        assert_eq!(next_out(&mut out_rx).await, (big.to_vec(), false));
        assert_eq!(next_out(&mut out_rx).await, (b"SNAP".to_vec(), true));
        assert_eq!(calls.load(Ordering::SeqCst), 2);
    }

    /// PTY가 끝나도 모아 둔 출력은 보내고 끝낸다.
    #[tokio::test]
    async fn pending_output_is_sent_when_the_pty_ends() {
        let (tx, live) = broadcast::channel::<Arc<[u8]>>(64);
        let (_id_tx, id) = watch::channel("s1".to_owned());
        let (out, mut out_rx) = mpsc::channel(1);
        let _task = forward(live, id, out, std::convert::identity, || None);
        tx.send(Arc::from(&b"a"[..])).unwrap();
        settle().await;
        tx.send(Arc::from(&b"bye"[..])).unwrap();
        drop(tx);
        settle().await;
        assert_eq!(next_out(&mut out_rx).await, (b"a".to_vec(), false));
        assert_eq!(next_out(&mut out_rx).await, (b"bye".to_vec(), false));
        assert!(out_rx.recv().await.is_none(), "전달 작업이 끝난다");
    }

    /// 받지 않는 클라이언트에 보내기가 막히면 시간 제한 뒤 그만둔다(연결을 닫는다). 앱은 다시 연결해 화면을 받는다.
    #[tokio::test(start_paused = true)]
    async fn stalled_send_gives_up_after_the_limit() {
        let start = Instant::now();
        assert!(!send_within(std::future::pending::<Result<(), ()>>()).await);
        assert!(start.elapsed() >= SEND_TIMEOUT);
        assert!(send_within(async { Ok::<(), ()>(()) }).await);
        assert!(!send_within(async { Err::<(), ()>(()) }).await);
    }

    /// 서버가 보낸 Ping에 [`PONG_TIMEOUT`] 동안 아무것도(Pong 포함) 오지 않으면 끊는다. 멈춘 앱이
    /// UI 연결로 남아 권한 요청이 보드에서 기다리지 않게 한다. 답이 오면 끊지 않는다.
    #[test]
    fn unanswered_ping_closes_and_answered_ping_does_not() {
        let t0 = Instant::now();
        let mut hb = Heartbeat::new(t0);
        let t1 = t0 + PING_INTERVAL;
        assert!(hb.tick(t1), "첫 Ping");
        hb.heard(t1 + Duration::from_millis(10));
        assert!(hb.tick(t1 + PING_INTERVAL), "답이 왔다");
        // 이제 답이 없다.
        let sent = t1 + PING_INTERVAL;
        assert!(hb.tick(sent + PING_INTERVAL), "아직 기다린다");
        assert!(
            !hb.tick(sent + PING_INTERVAL * 2),
            "Ping 뒤 30초 넘게 답이 없다"
        );
        assert!(PONG_TIMEOUT <= PING_INTERVAL * 2);
    }

    /// 절전 뒤 깨어난 첫 틱(앞 틱과 간격이 크게 벌어짐)에는 끊지 않고 다시 잰다. 깨어난 직후는 Pong이 올 틈이 없었다.
    #[test]
    fn wake_from_sleep_does_not_close() {
        let t0 = Instant::now();
        let mut hb = Heartbeat::new(t0);
        let t1 = t0 + PING_INTERVAL;
        assert!(hb.tick(t1));
        // Ping을 보낸 직후 한 시간 잠들었다가 깼다.
        let woke = t1 + Duration::from_secs(3600);
        assert!(hb.tick(woke), "깨어난 첫 틱은 끊지 않는다");
        assert!(
            hb.tick(woke + PING_INTERVAL),
            "깨어난 뒤 Ping에 아직 기다린다"
        );
        assert!(
            !hb.tick(woke + PING_INTERVAL * 2),
            "깨어난 뒤에도 답이 없으면 끊는다"
        );
        // 깨어난 뒤 답하면 끊지 않는다.
        let mut hb = Heartbeat::new(t0);
        assert!(hb.tick(t1));
        assert!(hb.tick(woke));
        hb.heard(woke + Duration::from_secs(1));
        assert!(hb.tick(woke + PING_INTERVAL));
        assert!(hb.tick(woke + PING_INTERVAL * 2));
    }

    fn board(dir: &std::path::Path) -> Arc<Board> {
        Arc::new(Board::load(dir.join("config.toml")).unwrap())
    }

    /// 스냅샷은 시작·끝 표시로 감싼다. 세션이 없어도 두 표시는 온다.
    #[test]
    fn snapshot_is_framed_with_begin_and_end() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let types = |msgs: Vec<String>| -> Vec<String> {
            msgs.iter()
                .map(|m| {
                    let v: serde_json::Value = serde_json::from_str(m).unwrap();
                    v["type"].as_str().unwrap().to_owned()
                })
                .collect()
        };
        assert_eq!(
            types(snapshot_messages(&b, Vec::new())),
            vec!["board.snapshot_begin", "board.snapshot_end"]
        );
        assert_eq!(SNAPSHOT_BEGIN, r#"{"type":"board.snapshot_begin"}"#);
        assert_eq!(SNAPSHOT_END, r#"{"type":"board.snapshot_end"}"#);

        for id in ["s1", "s2"] {
            crate::server::tests::owned_hook(
                &b,
                pitwall_core::hooks::HookKind::Stop,
                id,
                dir.path(),
                jiff::Timestamp::now(),
            );
        }
        assert_eq!(
            types(snapshot_messages(&b, Vec::new())),
            vec![
                "board.snapshot_begin",
                "session.upserted",
                "session.upserted",
                "board.snapshot_end"
            ]
        );
    }

    /// 보드 이벤트는 한 번만 직렬화하고 모든 연결이 같은 버퍼를 받는다.
    #[tokio::test]
    async fn feed_serializes_each_event_once() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let feed = Feed::default();
        let mut a = feed.subscribe(&b);
        let mut c = feed.subscribe(&b);
        b.events().publish(BoardEvent::MemoryChanged {
            project_id: "p".into(),
            path: "CLAUDE.md".into(),
        });
        let wait = std::time::Duration::from_secs(5);
        let (Ok(Ok(FeedItem::Event(_, ta))), Ok(Ok(FeedItem::Event(_, tc)))) = (
            tokio::time::timeout(wait, a.recv()).await,
            tokio::time::timeout(wait, c.recv()).await,
        ) else {
            panic!("두 연결 모두 이벤트를 받아야 한다");
        };
        assert_eq!(ta.as_str(), tc.as_str());
        assert!(ta.as_str().contains("memory.changed"));
        assert_eq!(ta.as_str().as_ptr(), tc.as_str().as_ptr(), "같은 버퍼");
    }

    fn forward_with(tag: Uuid, id: &str) -> (Attached, watch::Receiver<String>) {
        let (id_tx, id_rx) = watch::channel(id.to_owned());
        let mut attached = Attached::default();
        attached.tasks.insert(
            tag,
            Forward {
                window: WindowSize::default(),
                task: tokio::spawn(async {}),
                id: id_tx,
                generation: 0,
            },
        );
        (attached, id_rx)
    }

    /// 다시 attach하면 이전 전달 작업이 보내기 큐에 남긴 출력은 버린다. 새 화면(`reset`) 뒤에 옛 출력이
    /// 그려지면 화면이 어긋난다. 다른 터미널과 지금 전달 작업의 출력은 보낸다.
    #[tokio::test]
    async fn output_queued_before_reattach_is_dropped() {
        let tag = Uuid::new_v4();
        let other = Uuid::new_v4();
        let mut attached = Attached::default();
        let attach = |attached: &mut Attached, tag| {
            let generation = attached.next_generation();
            let (id, _) = watch::channel(String::new());
            attached.insert(
                tag,
                generation,
                tokio::spawn(async {}),
                WindowSize::default(),
                id,
            );
            generation
        };
        let old = attach(&mut attached, tag);
        assert!(attached.current(tag, old));
        let new = attach(&mut attached, tag);
        assert_ne!(old, new);
        assert!(!attached.current(tag, old), "다시 attach하기 전 출력");
        assert!(attached.current(tag, new));
        let o = attach(&mut attached, other);
        assert!(attached.current(other, o));
        assert!(attached.current(tag, new));
    }

    /// 입력 큐가 차서 버린 입력만 info로 남긴다(내용 없이). 없는 세션 등은 debug.
    #[test]
    fn only_full_input_queue_counts_as_dropped_input() {
        assert!(input_dropped(&PtyAccessError::Pty(PtyError::InputBusy)));
        assert!(!input_dropped(&PtyAccessError::Pty(PtyError::Exited)));
        assert!(!input_dropped(&PtyAccessError::NotFound));
    }

    /// 출력의 현재 id는 보드 이벤트로 바뀐다 (출력 조각마다 보드를 뒤지지 않는다).
    #[tokio::test]
    async fn current_id_follows_board_events() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let tag = Uuid::new_v4();
        let session = b.register_owned(tag, dir.path().to_owned(), None, jiff::Timestamp::now());
        let (attached, id) = forward_with(tag, &session.id);

        let mut bound = session.clone();
        bound.id = "claude-1".into();
        attached.note_event(&BoardEvent::SessionRemoved {
            session_id: session.id.clone(),
        });
        assert_eq!(*id.borrow(), tag.to_string());
        attached.note_event(&BoardEvent::SessionUpserted {
            session: Box::new(bound),
        });
        assert_eq!(*id.borrow(), "claude-1");

        // 다른 세션의 이벤트는 건드리지 않는다.
        let mut other = session.clone();
        other.id = "x".into();
        other.origin = pitwall_core::session::Origin::Owned {
            tag: Uuid::new_v4(),
        };
        attached.note_event(&BoardEvent::SessionUpserted {
            session: Box::new(other),
        });
        assert_eq!(*id.borrow(), "claude-1");

        // 이벤트를 놓쳤으면 보드에서 다시 읽는다 (보드에는 아직 tag 문자열).
        attached.refresh_ids(&b);
        assert_eq!(*id.borrow(), tag.to_string());
    }
}
