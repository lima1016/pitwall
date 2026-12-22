//! 세션 모델. 상태 전환은 `state` 모듈에서만 한다.

pub mod registry;
pub mod state;
pub mod turn;

use std::path::PathBuf;

use jiff::Timestamp;
use serde::Serialize;
use uuid::Uuid;

use crate::agent::Agent;
use crate::project::ProjectId;

use turn::{TurnLog, TurnSummary};

pub use state::Status;

/// Claude Code `session_id`.
pub type SessionId = String;

/// 세션 출처. 보드의 세션은 모두 pitwall이 PTY로 띄운 owned 세션이다 (DESIGN.md 2장).
/// 보내는 모양(`{"kind":"owned","tag":...}`)은 클라이언트와의 약속이라 enum으로 둔다.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum Origin {
    /// `tag`는 spawn 때 `PITWALL_SESSION_TAG`로 심은 값.
    Owned { tag: Uuid },
}

impl Origin {
    pub fn tag(&self) -> Uuid {
        match self {
            Origin::Owned { tag } => *tag,
        }
    }
}

/// 세션이 사용자에게 요청한 것.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum PendingRequest {
    /// `request_id`가 None이면 보드에서 답할 수 없다 (Notification만 왔거나, 터미널로 넘어감).
    Permission {
        request_id: Option<Uuid>,
        tool_name: String,
        summary: String,
        /// 요청을 건 하위 에이전트(hook `agent_id`, 메인은 None). 서버 안에서만 쓴다 (DESIGN.md 4.4).
        #[serde(skip)]
        agent_id: Option<String>,
    },
    Input {
        message: String,
    },
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Session {
    pub id: SessionId,
    /// None이면 미분류.
    pub project_id: Option<ProjectId>,
    pub workspace: PathBuf,
    pub branch: Option<String>,
    pub origin: Origin,
    pub status: Status,
    /// 예: "Bash: ./gradlew test"
    pub current_activity: Option<String>,
    pub last_prompt: Option<String>,
    /// 마지막 `Stop`의 답 첫 줄(hooks `reply_line`). 새 지시·시작에 지운다. 메모리만, 알림·로그에 안 쓴다.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub last_reply: Option<String>,
    /// 차례 요약 (DESIGN.md 4.10). 쉬거나 끝났고 테스트·고친 파일이 있을 때만.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub turn: Option<TurnSummary>,
    /// 이번 차례 기록. 메모리만, `GET /api/sessions/:id/turn`으로만 나간다.
    #[serde(skip)]
    pub turn_log: TurnLog,
    pub pending: Option<PendingRequest>,
    /// 컨텍스트 창 사용률(0~100, 정수). owned 세션의 statusLine에서만 온다.
    /// 아직 모르면 None. 상태가 아니라 표시용 값이다.
    pub context_percent: Option<u8>,
    /// 사용자가 붙인 이름(탭 이름 바꾸기). None이면 화면이 자동 이름을 쓴다. 상태가 아니라 표시용 값이다.
    pub name: Option<String>,
    /// 세션 그룹 id. 그 세션 프로젝트의 그룹만. None이면 "그룹 없음". 표시용 값이다.
    pub group: Option<String>,
    /// 팀 id(DESIGN.md 4.9). None이면 팀 없음. 상태가 아니라 표시용 값이다.
    pub team: Option<String>,
    /// 세션을 돌리는 에이전트 CLI (DESIGN.md 4.8).
    pub agent: Agent,
    pub started_at: Timestamp,
    pub updated_at: Timestamp,
    /// 지금 `status`가 된 시각. 상태가 바뀔 때만 움직인다(state.rs `apply`). 대기 시간 표시용.
    pub status_since: Timestamp,
    /// 늦게 온 도구 이벤트를 무시하기 시작한 시각(권한 요청·Stop). 서버 안에서만 쓴다 (state.rs `LATE_TOOL_EVENT`).
    #[serde(skip)]
    pub late_guard_at: Option<Timestamp>,
    /// 보드에서 방금 답한 권한 요청. 터미널이 그래도 다시 묻는지 보려고 다음 이벤트까지만 둔다 (DESIGN.md 4.4).
    #[serde(skip)]
    pub(crate) answered: Option<PendingRequest>,
    /// 복원 실행 뒤 첫 훅까지, 같은 대화의 중복 실행을 막는 원래 id.
    #[serde(skip)]
    pub(crate) resuming: Option<SessionId>,
    /// 실제로 띄운 시각. `started_at`을 옛 세션에서 물려받았을 때만 있다(새 버전 적용). 첫 hook 시간 로그용.
    #[serde(skip)]
    pub(crate) launched_at: Option<Timestamp>,
    /// 터미널이 살아 있는 동안 대화 종료 직후의 새 시작만 같은 탭에 연결한다.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub(super) conversation_ended: bool,
    /// 운영체제 종료 코드. 종료 확인 자체가 실패하면 -1.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub exit_code: Option<i64>,
}

impl Session {
    /// 실제로 띄운 시각. 옛 세션의 `started_at`을 물려받았으면(새 버전 적용) 그 전 값이 아니라 이번에 띄운 때.
    pub fn launched_at(&self) -> Timestamp {
        self.launched_at.unwrap_or(self.started_at)
    }

    /// pitwall이 `tag`로 띄운 세션. 첫 hook 전까지 `id`는 tag 문자열이다.
    pub fn new(id: SessionId, workspace: PathBuf, tag: Uuid, now: Timestamp) -> Self {
        Session {
            id,
            project_id: None,
            workspace,
            branch: None,
            origin: Origin::Owned { tag },
            status: Status::Starting,
            current_activity: None,
            last_prompt: None,
            last_reply: None,
            turn: None,
            turn_log: TurnLog::default(),
            pending: None,
            context_percent: None,
            name: None,
            group: None,
            team: None,
            agent: Agent::Claude,
            started_at: now,
            updated_at: now,
            status_since: now,
            late_guard_at: None,
            resuming: None,
            launched_at: None,
            answered: None,
            conversation_ended: false,
            exit_code: None,
        }
    }
}

/// hook에서 나온, 상태 머신 입력 이벤트.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SessionEvent {
    Started,
    PromptSubmitted {
        prompt: String,
    },
    /// `agent_id`: 하위 에이전트에서 났으면 그 id(hook `agent_id`), 메인이면 None.
    ToolStarting {
        activity: String,
        agent_id: Option<String>,
    },
    ToolFinished {
        agent_id: Option<String>,
    },
    /// `request_id`는 보드가 응답을 기다릴 때만 있다.
    PermissionRequested {
        request_id: Option<Uuid>,
        tool_name: String,
        summary: String,
        agent_id: Option<String>,
    },
    /// 사용자가 보드에서 허용 또는 거부했다.
    PermissionAnswered {
        request_id: Uuid,
    },
    /// hook이 더 기다리지 않는다 (타임아웃, 연결 끊김). 터미널이 계속 묻는다.
    PermissionExpired {
        request_id: Uuid,
    },
    /// Notification(permission_prompt). PermissionRequest의 보조 신호.
    PermissionPrompt {
        message: String,
        agent_id: Option<String>,
    },
    /// Notification(elicitation_dialog, agent_needs_input).
    InputRequested {
        message: String,
    },
    /// `reply`: 답 첫 줄(`last_reply`). None이면 `last_reply`를 그대로 둔다(`StopFailure` 등).
    Stopped {
        reply: Option<String>,
    },
    /// Stop인데 백그라운드 작업(셸·하위 에이전트 등)이 아직 돈다. 끝나면 Claude가 스스로 다시 일한다
    /// (DESIGN.md 4.3). `tasks`는 그 개수.
    WaitingOnBackground {
        tasks: usize,
        reply: Option<String>,
    },
    Ended,
    /// Codex 대화만 끝났다. 터미널은 계속 쓸 수 있다.
    ConversationEnded,
    /// owned 프로세스가 끝남. exit code 0이면 success.
    ProcessExited {
        success: bool,
    },
    /// 사용자가 pitwall에서 중지.
    StopRequested,
}
