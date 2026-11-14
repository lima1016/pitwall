import { TERMINAL_STATUSES, type Session } from './api/types.ts'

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

/** 중지 버튼: pitwall이 띄웠고 아직 끝나지 않은 세션만 */
export function canStop(s: Session): boolean {
  return isOwned(s) && !isFinished(s)
}
