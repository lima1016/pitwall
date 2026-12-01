import { beforeEach, describe, expect, it } from 'vitest'
import { decodeBase64, PtyHub, type PtyView } from './pty.ts'
import type { ClientMessage, Session } from './types.ts'

const b64 = (text: string) => btoa(text)
const text = (bytes: Uint8Array) => new TextDecoder().decode(bytes)

class View implements PtyView {
  out = ''
  resets = 0
  write(data: Uint8Array) {
    this.out += text(data)
  }
  reset() {
    this.resets++
    this.out = ''
  }
}

function owned(id: string, tag: string): Session {
  return { id, origin: { kind: 'owned', tag } } as unknown as Session
}

let sent: ClientMessage[]
let hub: PtyHub
const send = (m: ClientMessage) => {
  sent.push(m)
  return true
}

beforeEach(() => {
  sent = []
  hub = new PtyHub({ maxBuffer: 10 })
})

describe('decodeBase64', () => {
  it('decodes to raw bytes, including split UTF-8', () => {
    expect(Array.from(decodeBase64('G1szMW1oaQ=='))).toEqual([0x1b, 0x5b, 0x33, 0x31, 0x6d, 0x68, 0x69])
    expect(Array.from(decodeBase64('7ZWc'))).toEqual([0xed, 0x95, 0x9c])
  })
})

describe('PtyHub', () => {
  it('attaches by tag once the connection opens', () => {
    const v = new View()
    hub.subscribe('t1', v)
    expect(sent).toEqual([])
    hub.connected(send)
    expect(sent).toEqual([{ type: 'pty.attach', session_id: 't1' }])
  })

  it('attaches only once per connection even if views come and go', () => {
    hub.connected(send)
    const unsub = hub.subscribe('t1', new View())
    unsub()
    hub.subscribe('t1', new View())
    expect(sent.filter((m) => m.type === 'pty.attach')).toHaveLength(1)
  })

  it('writes output to views and replays it to late views', () => {
    hub.connected(send)
    const a = new View()
    hub.subscribe('t1', a)
    hub.handleOutput({ type: 'pty.output', session_id: 't1', data: b64('hello') })
    expect(a.out).toBe('hello')
    const b = new View()
    hub.subscribe('t1', b)
    expect(b.out).toBe('hello')
  })

  it('stops writing to a view after it unsubscribes', () => {
    hub.connected(send)
    const v = new View()
    const unsub = hub.subscribe('t1', v)
    unsub()
    hub.handleOutput({ type: 'pty.output', session_id: 't1', data: b64('x') })
    expect(v.out).toBe('')
  })

  it('follows the session id change from tag to claude session id', () => {
    hub.connected(send)
    const v = new View()
    hub.subscribe('t1', v)
    hub.handleOutput({ type: 'pty.output', session_id: 't1', data: b64('a') })
    hub.noteSession(owned('real-id', 't1'))
    hub.handleOutput({ type: 'pty.output', session_id: 'real-id', data: b64('b') })
    expect(v.out).toBe('ab')
  })

  it('holds output for an unknown id until the session arrives', () => {
    hub.connected(send)
    const v = new View()
    hub.subscribe('t1', v)
    hub.handleOutput({ type: 'pty.output', session_id: 'real-id', data: b64('early') })
    expect(v.out).toBe('')
    hub.noteSession(owned('real-id', 't1'))
    expect(v.out).toBe('early')
  })

  it('reset output clears the terminal and replays from the new data', () => {
    hub.connected(send)
    const v = new View()
    hub.subscribe('t1', v)
    hub.noteSession(owned('real-id', 't1'))
    hub.handleOutput({ type: 'pty.output', session_id: 'real-id', data: b64('old') })
    hub.handleOutput({ type: 'pty.output', session_id: 'real-id', data: b64('SNAP'), reset: true })
    expect(v.resets).toBe(1)
    expect(v.out).toBe('SNAP')
    const late = new View()
    hub.subscribe('t1', late)
    expect(late.out).toBe('SNAP')
  })

  it('reset output for an unknown id drops what was held and clears on arrival', () => {
    hub.connected(send)
    const v = new View()
    hub.subscribe('t1', v)
    hub.handleOutput({ type: 'pty.output', session_id: 't1', data: b64('before ') })
    hub.handleOutput({ type: 'pty.output', session_id: 'real-id', data: b64('early') })
    hub.handleOutput({ type: 'pty.output', session_id: 'real-id', data: b64('SNAP'), reset: true })
    hub.noteSession(owned('real-id', 't1'))
    expect(v.resets).toBe(1)
    expect(v.out).toBe('SNAP')
  })

  it('keeps at most maxBuffer bytes for replay, dropping old chunks', () => {
    hub.connected(send)
    hub.subscribe('t1', new View())
    hub.handleOutput({ type: 'pty.output', session_id: 't1', data: b64('123456') })
    hub.handleOutput({ type: 'pty.output', session_id: 't1', data: b64('abcdef') })
    const late = new View()
    hub.subscribe('t1', late)
    expect(late.out).toBe('abcdef')
  })

  it('clears views and re-attaches with the last size after reconnecting', () => {
    hub.connected(send)
    const v = new View()
    hub.subscribe('t1', v)
    hub.resize('t1', 100, 40)
    hub.handleOutput({ type: 'pty.output', session_id: 't1', data: b64('old') })
    hub.disconnected()
    sent = []
    hub.connected(send)
    expect(v.resets).toBe(1)
    expect(v.out).toBe('')
    expect(sent).toEqual([
      { type: 'pty.attach', session_id: 't1' },
      { type: 'pty.resize', session_id: 't1', cols: 100, rows: 40 },
    ])
  })

  it('forgets terminals nobody is watching when reconnecting', () => {
    hub.connected(send)
    hub.subscribe('t1', new View())()
    sent = []
    hub.connected(send)
    expect(sent).toEqual([])
  })

  it('sends input and resize by tag and reports whether it was sent', () => {
    expect(hub.input('t1', 'ls\r')).toBe(false)
    hub.connected(send)
    expect(hub.input('t1', 'ls\r')).toBe(true)
    expect(hub.resize('t1', 80, 24)).toBe(true)
    expect(sent).toEqual([
      { type: 'pty.input', session_id: 't1', data: 'ls\r' },
      { type: 'pty.resize', session_id: 't1', cols: 80, rows: 24 },
    ])
    hub.disconnected()
    expect(hub.input('t1', 'x')).toBe(false)
  })
})
