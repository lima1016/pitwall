import { useEffect, useRef } from 'react'

/**
 * 대기 세션 키보드 단축키 (DESIGN.md 8장, 13장 결정 기록).
 * `j`/`k` 다음/이전 대기 세션, `a` 허용, `d` 거부(사유 없이). Enter는 쓰지 않는다.
 * 텍스트 입력 중(입력칸, xterm의 textarea 포함)이나 Ctrl/Alt/Meta/Shift를 누른 상태면 동작하지 않는다.
 * 예외: `Alt+→`/`Alt+←`는 크게 보기에서 같은 프로젝트의 다음/이전 세션 탭 (역시 입력 중이면 무시).
 */
export type Shortcut = 'next' | 'prev' | 'allow' | 'deny' | 'tabNext' | 'tabPrev'

// 한글 두벌식 자판에서 같은 자리의 글자도 받는다 (한/영 전환을 잊어도 동작).
const BY_KEY: Record<string, Shortcut> = {
  j: 'next',
  ㅓ: 'next',
  k: 'prev',
  ㅏ: 'prev',
  a: 'allow',
  ㅁ: 'allow',
  d: 'deny',
  ㅇ: 'deny',
}

// IME가 글자 대신 'Process'를 줄 때만 물리 키 위치로 판단한다.
const BY_CODE: Record<string, Shortcut> = { KeyJ: 'next', KeyK: 'prev', KeyA: 'allow', KeyD: 'deny' }

function isTypingTarget(target: EventTarget | null): boolean {
  if (!(target instanceof HTMLElement)) return false
  if (target.isContentEditable || target.contentEditable === 'true') return true
  return ['INPUT', 'TEXTAREA', 'SELECT'].includes(target.tagName)
}

/** 키 이벤트가 단축키면 그 동작, 아니면 null */
export function shortcutFor(e: KeyboardEvent): Shortcut | null {
  // Alt+→/←: 크게 보기 탭 이동. Ctrl+Tab은 브라우저가 가로채서 쓰지 않는다. 터미널에서는 단어 이동이라 입력 중이면 무시한다.
  if (e.altKey && !e.ctrlKey && !e.metaKey && !e.shiftKey && !e.repeat && !e.isComposing) {
    if (isTypingTarget(e.target)) return null
    if (e.key === 'ArrowRight') return 'tabNext'
    if (e.key === 'ArrowLeft') return 'tabPrev'
    return null
  }
  if (e.ctrlKey || e.altKey || e.metaKey || e.shiftKey || e.repeat || e.isComposing) return null
  if (isTypingTarget(e.target)) return null
  if (e.key === 'Process') return BY_CODE[e.code] ?? null
  return BY_KEY[e.key] ?? null
}

/** 목록에서 다음(1)/이전(-1) 키. 지금 선택이 목록에 없으면 처음(또는 끝)부터. 끝에서는 돌아간다 */
export function nextKey(keys: readonly string[], current: string | null, dir: 1 | -1): string | null {
  if (keys.length === 0) return null
  const i = current === null ? -1 : keys.indexOf(current)
  if (i === -1) return dir === 1 ? keys[0] : keys[keys.length - 1]
  return keys[(i + dir + keys.length) % keys.length]
}

/** window keydown에 단축키를 건다. `enabled`가 false면(새 세션 창 등) 무시한다 */
export function useShortcuts(enabled: boolean, onShortcut: (s: Shortcut) => void | boolean): void {
  const handler = useRef(onShortcut)
  useEffect(() => {
    handler.current = onShortcut
  })
  useEffect(() => {
    if (!enabled) return
    const listener = (e: KeyboardEvent) => {
      const s = shortcutFor(e)
      if (!s) return
      // 핸들러가 false를 돌려주면 처리하지 않은 것이라 브라우저 기본 동작(Alt+←/→ 뒤로/앞으로)을 막지 않는다
      if (handler.current(s) !== false) e.preventDefault()
    }
    window.addEventListener('keydown', listener)
    return () => window.removeEventListener('keydown', listener)
  }, [enabled])
}
