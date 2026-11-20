import type {
  ApiError,
  CreateSessionRequest,
  DiscoverCandidate,
  GitSummary,
  MemoryListing,
  MemorySave,
  MemorySaved,
  PermissionAnswer,
  Project,
  ProjectSummary,
  ProjectUsage,
  Session,
} from './types.ts'

// 토큰은 시작 URL의 `#token=...`으로 받는다. sessionStorage에 두고 주소창에서는 지운다 (DESIGN.md 7장).
// sessionStorage는 탭을 닫으면 지워지고 다른 탭·사이트와 공유되지 않는다. 새로고침에도 남아 있어야
// M2 완료 기준("새로고침 후에도 화면이 복원된다")을 만족한다 (13장 결정 기록, 2026-11-14).
const STORAGE_KEY = 'pitwall.token'

function readStoredToken(): string {
  try {
    return window.sessionStorage.getItem(STORAGE_KEY) ?? ''
  } catch {
    // sessionStorage가 막힌 환경(프라이빗 모드 등)에서도 죽지 않는다.
    return ''
  }
}

function writeStoredToken(value: string): void {
  try {
    if (value) {
      window.sessionStorage.setItem(STORAGE_KEY, value)
    } else {
      window.sessionStorage.removeItem(STORAGE_KEY)
    }
  } catch {
    // 저장에 실패해도 getToken()은 메모리 값을 계속 돌려준다.
  }
}

let token = ''

export function takeTokenFromLocation(): string {
  const match = /(?:^#|&)token=([0-9a-fA-F]+)/.exec(window.location.hash)
  if (match) {
    token = match[1]
    writeStoredToken(token)
    history.replaceState(null, '', window.location.pathname + window.location.search)
    return token
  }
  if (!token) {
    token = readStoredToken()
  }
  return token
}

export function getToken(): string {
  if (!token) {
    token = readStoredToken()
  }
  return token
}

export function setToken(value: string): void {
  token = value
  writeStoredToken(value)
}

export class HttpError extends Error {
  readonly status: number
  /** 오류 응답 JSON 본문 (예: 409의 `current_hash`). JSON이 아니면 undefined */
  readonly body: unknown
  constructor(status: number, message: string, body?: unknown) {
    super(message)
    this.status = status
    this.body = body
  }
}

async function request<T>(method: string, path: string, body?: unknown): Promise<T> {
  const res = await fetch(path, {
    method,
    headers: {
      Authorization: `Bearer ${token}`,
      ...(body === undefined ? {} : { 'Content-Type': 'application/json' }),
    },
    body: body === undefined ? undefined : JSON.stringify(body),
  })
  if (!res.ok) {
    let message = res.statusText
    let errorBody: unknown
    try {
      errorBody = await res.json()
      message = (errorBody as ApiError).error ?? message
    } catch {
      // 본문이 JSON이 아니면 상태 문구를 쓴다
    }
    throw new HttpError(res.status, message, errorBody)
  }
  return (res.status === 204 ? undefined : await res.json()) as T
}

export const api = {
  projects: () => request<ProjectSummary[]>('GET', '/api/projects'),
  addProject: (path: string) => request<Project>('POST', '/api/projects', { path }),
  /** 홈 아래에서 찾은 git 저장소 후보. 이미 등록된 것은 빠져 있다 */
  discover: () => request<DiscoverCandidate[]>('GET', '/api/discover'),
  removeProject: (id: string) => request<void>('DELETE', `/api/projects/${encodeURIComponent(id)}`),
  sessions: () => request<Session[]>('GET', '/api/sessions'),
  createSession: (body: CreateSessionRequest) => request<Session>('POST', '/api/sessions', body),
  /** owned 세션만. `id`에는 현재 id 또는 owned tag를 쓸 수 있다 */
  stopSession: (id: string) =>
    request<void>('POST', `/api/sessions/${encodeURIComponent(id)}/stop`),
  /** 끝난 세션을 보드에서 지운다. 204 뒤 서버가 `session.removed`를 보낸다. 살아 있으면 400 */
  dismissSession: (id: string) => request<void>('DELETE', `/api/sessions/${encodeURIComponent(id)}`),
  /** 보드의 [허용] / [거부]. `id`에는 현재 id 또는 owned tag를 쓸 수 있다 */
  answerPermission: (id: string, body: PermissionAnswer) =>
    request<void>('POST', `/api/sessions/${encodeURIComponent(id)}/permission`, body),
  /** 프로젝트 메모리 파일 목록과 내용 */
  memory: (projectId: string) =>
    request<MemoryListing>('GET', `/api/projects/${encodeURIComponent(projectId)}/memory`),
  /** 메모리 파일 저장. 충돌이면 409 `HttpError`이고 `body`가 `MemoryConflict` */
  saveMemory: (projectId: string, body: MemorySave) =>
    request<MemorySaved>('PUT', `/api/projects/${encodeURIComponent(projectId)}/memory`, body),
  /** 프로젝트 git 요약. git 실패는 422 */
  git: (projectId: string) => request<GitSummary>('GET', `/api/projects/${encodeURIComponent(projectId)}/git`),
  /** 프로젝트(루트 + worktree)의 토큰 사용량과 비용. 트랜스크립트가 없으면 0과 빈 목록 */
  usage: (projectId: string) =>
    request<ProjectUsage>('GET', `/api/projects/${encodeURIComponent(projectId)}/usage`),
}
