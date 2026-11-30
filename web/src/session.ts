import { TERMINAL_STATUSES, WAITING_STATUSES, type Session, type Status } from './api/types.ts'

/** 카드 제목: 작업 폴더 이름 + 세션 id 앞 8자 */
export function sessionName(s: Session): string {
  const parts = s.workspace.split(/[\\/]/).filter(Boolean)
  return `${parts.at(-1) ?? s.workspace} · ${s.id.slice(0, 8)}`
}

/**
 * 화면에서 세션을 가리키는 값. owned 세션은 `origin.tag`(첫 hook에서 id가 바뀌어도 그대로),
 * observed 세션은 id (DESIGN.md 4.5, 8장).
 */
export function sessionKey(s: Session): string {
  return s.origin.kind === 'owned' ? s.origin.tag : s.id
}

export function findByKey(list: Session[], key: string): Session | undefined {
  return list.find((s) => sessionKey(s) === key)
}

export function isOwned(s: Session): boolean {
  return s.origin.kind === 'owned'
}

export function isFinished(s: Session): boolean {
  return TERMINAL_STATUSES.includes(s.status)
}

export function isWaiting(s: Session): boolean {
  return WAITING_STATUSES.includes(s.status)
}

/** 상단 바와 대시보드가 같이 쓰는 상태 분류 개수 (failed, stopped는 어느 쪽에도 넣지 않는다) */
export function countByGroup(list: Session[]): { waiting: number; working: number; done: number } {
  const count = (statuses: readonly Status[]) => list.filter((s) => statuses.includes(s.status)).length
  return {
    waiting: count(WAITING_STATUSES),
    working: count(['working', 'starting']),
    done: count(['idle', 'ended']),
  }
}

/**
 * 보드에서 답할 수 있는 권한 요청의 id. `needs_permission`이고 `request_id`가 있을 때만.
 * null이면 Notification만 왔거나 타임아웃으로 터미널에 넘어간 요청이다 (DESIGN.md 4.4).
 */
export function answerableRequestId(s: Session): string | null {
  if (s.status !== 'needs_permission' || s.pending?.kind !== 'permission') return null
  return s.pending.request_id
}

/** 분할 보기에 고정할 수 있는 최대 세션 수. 이유는 DESIGN.md 8장 "4개 제한의 이유" */
export const MAX_PINNED = 4

/** 고정한 키를 지금 살아 있는 세션으로 바꾼다. 고정한 순서를 지키고 없어졌거나 끝난 세션은 뺀다 */
export function pinnedSessions(keys: readonly string[], list: Session[]): Session[] {
  return keys.flatMap((k) => {
    const s = findByKey(list, k)
    return s && !isFinished(s) ? [s] : []
  })
}

/**
 * 고정 목록에서 없어졌거나 끝난 세션을 뺀다. owned 세션은 첫 hook에서 `session.removed`와
 * `session.upserted`가 따로 와서 잠깐 목록에 없을 수 있으므로, 전에 본 owned 키(`ownedSeen`)는
 * 없어도 남겨 둔다 (DESIGN.md 8장). 바뀐 게 없으면 같은 배열을 돌려준다.
 */
export function prunePinned(
  keys: readonly string[],
  list: Session[],
  ownedSeen: ReadonlySet<string>,
): readonly string[] {
  const kept = keys.filter((k) => {
    const s = findByKey(list, k)
    return s ? !isFinished(s) : ownedSeen.has(k)
  })
  return kept.length === keys.length ? keys : kept
}

/** `current`와 같은 프로젝트의 세션들 (미분류는 미분류끼리). 크게 보기 탭 줄과 Alt+←/→가 쓴다 */
export function sameProject(list: Session[], current: Session): Session[] {
  return list.filter((s) => s.project_id === current.project_id)
}

/** 중지 버튼: pitwall이 띄웠고 아직 끝나지 않은 세션만 */
export function canStop(s: Session): boolean {
  return isOwned(s) && !isFinished(s)
}
