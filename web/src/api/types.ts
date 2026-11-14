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

export type PendingRequest =
  | { kind: 'permission'; tool_name: string; summary: string }
  | { kind: 'input'; message: string }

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
  started_at: string
  updated_at: string
}

export interface Project {
  id: string
  name: string
  path: string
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

/** WebSocket `/ws` 서버 → 클라이언트 보드 이벤트 */
export type BoardEvent =
  | { type: 'session.upserted'; session: Session }
  | { type: 'session.removed'; session_id: string }

/** 서버 → 클라이언트 터미널 출력. `session_id`는 보낼 때의 현재 id, `data`는 base64 */
export interface PtyOutput {
  type: 'pty.output'
  session_id: string
  data: string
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
