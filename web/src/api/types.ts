// 서버 API 타입은 이 파일 한 곳에 모은다 (CLAUDE.md 구조 규칙).
// Rust 쪽 정의: crates/pitwall-core/src/session/*.rs, project.rs, events.rs

export type Status =
  | 'starting'
  | 'working'
  | 'needs_permission'
  | 'needs_input'
  | 'idle'
  | 'ended'
  | 'failed'
  | 'stopped'

export const WAITING_STATUSES: readonly Status[] = ['needs_permission', 'needs_input']
export const TERMINAL_STATUSES: readonly Status[] = ['ended', 'failed', 'stopped']

/**
 * observed: 사용자가 직접 띄운 세션. owned: pitwall이 PTY로 띄운 세션.
 * owned 세션의 `id`는 첫 hook 전까지 `tag`와 같고, 첫 hook에서 Claude `session_id`로 바뀐다.
 * 화면은 owned 세션을 `tag`로 식별한다 (DESIGN.md 4.5, 8장).
 */
export type Origin = { kind: 'observed' } | { kind: 'owned'; tag: string }

/**
 * 권한 요청의 `request_id`가 null이면 보드에서 답할 수 없다
 * (Notification만 왔거나, 타임아웃으로 터미널에 넘어감. DESIGN.md 4.4, 5.1).
 */
export type PendingRequest =
  | { kind: 'permission'; request_id: string | null; tool_name: string; summary: string }
  | { kind: 'input'; message: string }

export type Decision = 'allow' | 'deny'

/** `POST /api/sessions/:id/permission` 본문. 응답은 204, 없거나 이미 정리된 요청이면 404 */
export interface PermissionAnswer {
  request_id: string
  decision: Decision
  /** 거부 사유. 없으면 서버가 기본 사유를 넣는다 */
  message?: string
}

/** 대기 요청이 끝난 이유 (`request.resolved`) */
export type Resolution = 'allow' | 'deny' | 'cleared' | 'timed_out'

export interface Session {
  id: string
  /** null이면 미분류 */
  project_id: string | null
  workspace: string
  branch: string | null
  origin: Origin
  status: Status
  current_activity: string | null
  last_prompt: string | null
  pending: PendingRequest | null
  stale: boolean
  /** 컨텍스트 창 사용률 0~100. owned 세션의 statusLine에서만 온다 (DESIGN.md 4.5). 모르면 null. */
  context_percent?: number | null
  started_at: string
  updated_at: string
}

export interface Project {
  id: string
  name: string
  path: string
}

/** `GET /api/discover`: 프로젝트로 추가할 수 있는 git 저장소 후보 (DESIGN.md 6.1) */
export interface DiscoverCandidate {
  path: string
  name: string
}

export interface ProjectSummary extends Project {
  session_count: number
  waiting_count: number
}

/** 새 세션 작업 위치 (DESIGN.md 4.6) */
export type Location = 'new_worktree' | 'existing_worktree' | 'main_folder'

/** `POST /api/sessions` 본문. 응답은 201 + `Session` */
export interface CreateSessionRequest {
  project_id: string
  location: Location
  /** new_worktree일 때 필수 */
  branch?: string
  /** existing_worktree일 때 필수. 그 프로젝트의 `git worktree list`에 있는 경로 */
  worktree?: string
  /** 첫 지시. `claude "<prompt>"` 인자로 넘어간다 */
  prompt?: string
}

/** 프로젝트 메모리 파일 하나. `hash`는 내용의 SHA-256 16진수 (DESIGN.md 6.1 메모리 API) */
export interface MemoryFile {
  /** 프로젝트 루트 기준 상대 경로, 구분자 `/` */
  path: string
  content: string
  hash: string
}

/** 텍스트가 아니어서 내용을 보내지 않은 파일 */
export interface MemorySkipped {
  path: string
  reason: 'binary' | 'too_large'
}

/** `GET /api/projects/:id/memory` */
export interface MemoryListing {
  files: MemoryFile[]
  skipped: MemorySkipped[]
}

/**
 * `PUT /api/projects/:id/memory` 본문. `base_hash`는 편집을 시작한 내용의 해시,
 * null이면 새 파일 만들기. 현재 파일과 다르면 409 `MemoryConflict`
 */
export interface MemorySave {
  path: string
  content: string
  base_hash: string | null
}

/** `PUT memory` 성공 200 */
export interface MemorySaved {
  path: string
  hash: string
}

/** `PUT memory` 409 본문. 파일이 없어졌으면 `current_hash`가 null */
export interface MemoryConflict {
  error: string
  current_hash: string | null
}

export interface Worktree {
  path: string
  head: string | null
  /** `refs/heads/`를 뗀 이름. detached면 null */
  branch: string | null
  detached: boolean
  bare: boolean
}

export interface Commit {
  hash: string
  short_hash: string
  author: string
  /** ISO 8601 */
  date: string
  subject: string
}

/** `GET /api/projects/:id/git`. git 실패는 422 */
export interface GitSummary {
  /** detached HEAD면 null */
  branch: string | null
  worktrees: Worktree[]
  /** `git status --porcelain` 줄 수 */
  changed_files: number
  /** 최근 10개 */
  recent_commits: Commit[]
}

/** 토큰 사용량 묶음. 모델별과 세션별 항목이 공유한다 */
export interface TokenCounts {
  input_tokens: number
  output_tokens: number
  thinking_tokens: number
  cache_read_tokens: number
  cache_creation_tokens: number
}

export interface ModelUsage extends TokenCounts {
  model: string
  cost_usd: number
}

export interface SessionUsage extends TokenCounts {
  session_id: string
  cost_usd: number
}

/**
 * `GET /api/projects/:id/usage` (DESIGN.md 6.1). 트랜스크립트가 없으면 오류가 아니라
 * `total_cost_usd: 0`과 빈 목록이다. `by_model`과 `sessions`는 비용이 큰 순.
 */
export interface ProjectUsage {
  total_cost_usd: number
  by_model: ModelUsage[]
  sessions: SessionUsage[]
}

/** WebSocket `/ws` 서버 → 클라이언트 보드 이벤트 */
export type BoardEvent =
  | { type: 'session.upserted'; session: Session }
  | { type: 'session.removed'; session_id: string }
  /** 메모리 파일이 바뀌었다 (pitwall이 저장한 변경 포함). 해시는 없다 */
  | { type: 'memory.changed'; project_id: string; path: string }
  /** 보드에서 답할 수 있는 권한 요청이 생겼다. 카드는 `session.upserted`로도 갱신된다 */
  | { type: 'request.created'; session_id: string; request_id: string; tool_name: string; summary: string }
  | { type: 'request.resolved'; session_id: string; request_id: string; resolution: Resolution }
  /** Jira 알림 (DESIGN.md M6.5-J1). 웹은 쓰지 않는다(앱 전용) */
  | { type: 'jira.notice'; notice: unknown }
  | { type: 'jira.unread'; count: number }

/** 서버 → 클라이언트 터미널 출력. `session_id`는 보낼 때의 현재 id, `data`는 base64 */
export interface PtyOutput {
  type: 'pty.output'
  session_id: string
  data: string
  /** true면 그 터미널을 지우고 `data`(서버 링버퍼 전체)부터 다시 그린다. 서버가 출력을 놓쳤을 때 온다 */
  reset?: boolean
}

export type ServerMessage = BoardEvent | PtyOutput

/** 클라이언트 → 서버. `session_id`에는 현재 id 또는 owned tag를 쓸 수 있다 */
export type ClientMessage =
  | { type: 'pty.attach'; session_id: string }
  | { type: 'pty.input'; session_id: string; data: string }
  | { type: 'pty.resize'; session_id: string; cols: number; rows: number }

export interface ApiError {
  error: string
}
