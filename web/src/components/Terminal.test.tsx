import { cleanup, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { PtyHub } from '../api/pty.ts'
import type { ClientMessage } from '../api/types.ts'
import { Terminal } from './Terminal.tsx'

// jsdom에는 canvas와 레이아웃이 없어 실제 xterm.js를 그릴 수 없다. 겉모습만 흉내 낸다.
const fake = vi.hoisted(() => {
  type Listener<T> = (e: T) => void
  class FakeTerm {
    static all: FakeTerm[] = []
    options: Record<string, unknown>
    cols = 80
    rows = 24
    written: string[] = []
    resets = 0
    disposed = false
    opened: HTMLElement | null = null
    private dataListeners: Listener<string>[] = []
    private resizeListeners: Listener<{ cols: number; rows: number }>[] = []
    constructor(options: Record<string, unknown>) {
      this.options = { ...options }
      FakeTerm.all.push(this)
    }
    loadAddon() {}
    open(el: HTMLElement) {
      this.opened = el
    }
    write(data: Uint8Array | string) {
      this.written.push(typeof data === 'string' ? data : new TextDecoder().decode(data))
    }
    reset() {
      this.resets++
    }
    focus() {}
    onData(l: Listener<string>) {
      this.dataListeners.push(l)
      return { dispose: () => {} }
    }
    onResize(l: Listener<{ cols: number; rows: number }>) {
      this.resizeListeners.push(l)
      return { dispose: () => {} }
    }
    dispose() {
      this.disposed = true
    }
    type(data: string) {
      this.dataListeners.forEach((l) => l(data))
    }
    resizeTo(cols: number, rows: number) {
      this.cols = cols
      this.rows = rows
      this.resizeListeners.forEach((l) => l({ cols, rows }))
    }
  }
  class FakeFit {
    fit() {}
  }
  return { FakeTerm, FakeFit }
})

vi.mock('@xterm/xterm', () => ({ Terminal: fake.FakeTerm }))
vi.mock('@xterm/addon-fit', () => ({ FitAddon: fake.FakeFit }))
vi.mock('@xterm/xterm/css/xterm.css', () => ({}))

let sent: ClientMessage[]
let hub: PtyHub

beforeEach(() => {
  fake.FakeTerm.all = []
  sent = []
  hub = new PtyHub()
  hub.connected((m) => {
    sent.push(m)
    return true
  })
})
afterEach(cleanup)

const term = () => fake.FakeTerm.all[0]

describe('Terminal', () => {
  it('attaches by tag and reports its size', () => {
    render(<Terminal tag="t1" hub={hub} />)
    expect(term().opened).toBeTruthy()
    expect(sent).toContainEqual({ type: 'pty.attach', session_id: 't1' })
    expect(sent).toContainEqual({ type: 'pty.resize', session_id: 't1', cols: 80, rows: 24 })
  })

  it('writes the backlog first, then live output', () => {
    hub.handleOutput({ type: 'pty.output', session_id: 't1', data: btoa('ignored') })
    render(<Terminal tag="t1" hub={hub} />)
    hub.handleOutput({ type: 'pty.output', session_id: 't1', data: btoa('backlog') })
    hub.handleOutput({ type: 'pty.output', session_id: 't1', data: btoa('live') })
    expect(term().written).toEqual(['backlog', 'live'])
  })

  it('sends typed keys as pty.input', () => {
    render(<Terminal tag="t1" hub={hub} />)
    term().type('hi\r')
    expect(sent).toContainEqual({ type: 'pty.input', session_id: 't1', data: 'hi\r' })
  })

  it('sends pty.resize when the terminal size changes', () => {
    render(<Terminal tag="t1" hub={hub} />)
    term().resizeTo(132, 40)
    expect(sent).toContainEqual({ type: 'pty.resize', session_id: 't1', cols: 132, rows: 40 })
  })

  it('does not send input when read-only', () => {
    render(<Terminal tag="t1" hub={hub} readOnly />)
    expect(term().options.disableStdin).toBe(true)
    term().type('x')
    expect(sent.filter((m) => m.type === 'pty.input')).toEqual([])
  })

  it('stops listening and disposes xterm on unmount', () => {
    const { unmount } = render(<Terminal tag="t1" hub={hub} />)
    unmount()
    expect(term().disposed).toBe(true)
    hub.handleOutput({ type: 'pty.output', session_id: 't1', data: btoa('after') })
    expect(term().written).toEqual([])
  })

  it('keeps the same xterm instance when re-rendered with the same tag', () => {
    const { rerender } = render(<Terminal tag="t1" hub={hub} />)
    rerender(<Terminal tag="t1" hub={hub} />)
    expect(fake.FakeTerm.all).toHaveLength(1)
  })
})
