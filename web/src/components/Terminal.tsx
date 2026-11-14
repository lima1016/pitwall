import { FitAddon } from '@xterm/addon-fit'
import { Terminal as XTerm } from '@xterm/xterm'
import '@xterm/xterm/css/xterm.css'
import { useEffect, useRef } from 'react'
import { ptyHub, type PtyHub } from '../api/pty.ts'

interface Props {
  /** owned 세션 tag. session_id가 바뀌어도 같은 값이라 터미널이 끊기지 않는다 */
  tag: string
  /** 끝난 세션: 마지막 화면만 보여 주고 입력은 받지 않는다 */
  readOnly?: boolean
  label?: string
  /** 테스트에서 바꿔 끼운다 */
  hub?: PtyHub
}

/**
 * owned 세션 터미널 (xterm.js + fit addon).
 * 서버가 attach 때 링버퍼를 먼저 보내고 실시간 출력을 이어 보낸다. 출력은 해석하지 않고 그대로 그린다.
 */
export function Terminal({ tag, readOnly = false, label, hub = ptyHub }: Props) {
  const box = useRef<HTMLDivElement>(null)
  const termRef = useRef<XTerm | null>(null)
  const readOnlyRef = useRef(readOnly)

  useEffect(() => {
    const el = box.current
    if (!el) return
    const term = new XTerm({
      cursorBlink: true,
      disableStdin: readOnlyRef.current,
      fontFamily: 'ui-monospace, "Cascadia Mono", Consolas, "SF Mono", Menlo, monospace',
      fontSize: 13,
      scrollback: 5000,
    })
    termRef.current = term
    const fit = new FitAddon()
    term.loadAddon(fit)
    term.open(el)

    const unsubscribe = hub.subscribe(tag, {
      write: (data) => term.write(data),
      reset: () => term.reset(),
    })
    const onData = term.onData((data) => {
      if (!readOnlyRef.current) hub.input(tag, data)
    })
    const onResize = term.onResize(({ cols, rows }) => hub.resize(tag, cols, rows))

    const refit = () => {
      try {
        fit.fit()
      } catch {
        // 화면에 안 보이는 동안(크기 0)에는 맞출 수 없다. 다음 크기 변화 때 다시 한다.
      }
    }
    refit()
    // fit이 크기를 바꾸지 않았어도 서버 PTY 크기는 맞춰 둔다.
    hub.resize(tag, term.cols, term.rows)
    const observer = typeof ResizeObserver === 'undefined' ? null : new ResizeObserver(refit)
    observer?.observe(el)
    window.addEventListener('resize', refit)
    if (!readOnlyRef.current) term.focus()

    return () => {
      window.removeEventListener('resize', refit)
      observer?.disconnect()
      onData.dispose()
      onResize.dispose()
      unsubscribe()
      term.dispose()
      termRef.current = null
    }
  }, [tag, hub])

  useEffect(() => {
    readOnlyRef.current = readOnly
    if (termRef.current) termRef.current.options.disableStdin = readOnly
  }, [readOnly])

  return <div className="terminal" ref={box} role="group" aria-label={label} />
}
