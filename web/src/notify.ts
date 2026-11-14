import { useEffect, useRef } from 'react'
import type { Session, Status } from './api/types.ts'
import { translate, useLang } from './i18n/index.ts'
import { isWaiting, sessionKey, sessionName } from './session.ts'

/**
 * 브라우저 알림 (DESIGN.md 8장).
 * - 세션이 대기 상태(`needs_permission`, `needs_input`)로 바뀔 때 한 번만 알린다.
 * - 보드 창에 포커스가 있으면 알리지 않는다.
 * - 권한은 첫 클릭이나 키 입력 때 요청한다. 거부됐거나 API가 없으면 조용히 포기한다.
 * 어떤 경우에도 예외를 밖으로 내지 않는다. 알림이 실패해도 보드는 계속 돈다.
 */

/**
 * 지금 막 대기 상태가 된 세션을 돌려주고 `seen`을 갱신한다.
 * owned 세션은 tag로 기억해, 첫 hook에서 id가 바뀌어도 다시 알리지 않는다.
 * 목록에서 잠깐 빠진 세션도 기억을 지우지 않는다 (id 변경 중 removed → upserted 사이).
 */
export function trackWaiting(seen: Map<string, Status>, sessions: Session[]): Session[] {
  const entered: Session[] = []
  for (const s of sessions) {
    const key = sessionKey(s)
    const before = seen.get(key)
    if (before !== s.status && isWaiting(s)) entered.push(s)
    seen.set(key, s.status)
  }
  return entered
}

function api(): typeof Notification | undefined {
  return typeof Notification === 'undefined' ? undefined : Notification
}

/** 사용자가 아직 정하지 않았으면 권한을 요청한다. 실패해도 조용히 넘어간다. */
export function requestNotificationPermission(): void {
  try {
    const N = api()
    if (!N || N.permission !== 'default') return
    const result = N.requestPermission() as Promise<NotificationPermission> | undefined
    // 옛 Safari는 Promise 대신 콜백 방식이라 undefined를 돌려준다.
    result?.catch?.(() => {})
  } catch {
    // 막힌 환경: 알림 없이 계속 쓴다
  }
}

function showWaiting(s: Session): void {
  try {
    const N = api()
    if (!N || N.permission !== 'granted') return
    const lang = useLang.getState().lang
    const name = sessionName(s)
    const title =
      s.status === 'needs_permission'
        ? translate(lang, 'notify.permission', { name })
        : translate(lang, 'notify.input', { name })
    const body =
      s.pending?.kind === 'permission'
        ? s.pending.summary || s.pending.tool_name
        : s.pending?.kind === 'input'
          ? s.pending.message
          : ''
    // 같은 세션의 알림은 tag로 하나로 묶는다 (쌓이지 않고 바뀐다).
    const n = new N(title, { body, tag: `pitwall-${sessionKey(s)}` })
    n.onclick = () => {
      window.focus()
      n.close()
    }
  } catch {
    // 일부 브라우저(안드로이드 Chrome 등)는 생성자를 막는다. 알림 없이 계속 쓴다.
  }
}

/** 대기 상태가 된 세션을 브라우저 알림으로 알린다. */
export function useWaitingNotifications(sessions: Session[]): void {
  const seen = useRef(new Map<string, Status>())

  useEffect(() => {
    const entered = trackWaiting(seen.current, sessions)
    if (entered.length === 0) return
    let focused = false
    try {
      focused = document.hasFocus()
    } catch {
      // 알 수 없으면 알린다
    }
    if (!focused) entered.forEach(showWaiting)
  }, [sessions])

  // Firefox 등은 사용자 동작 없이 권한 요청을 막는다. 첫 클릭이나 키 입력 때 한 번만 묻는다.
  useEffect(() => {
    const ask = () => {
      window.removeEventListener('pointerdown', ask)
      window.removeEventListener('keydown', ask)
      requestNotificationPermission()
    }
    window.addEventListener('pointerdown', ask)
    window.addEventListener('keydown', ask)
    return () => {
      window.removeEventListener('pointerdown', ask)
      window.removeEventListener('keydown', ask)
    }
  }, [])
}
