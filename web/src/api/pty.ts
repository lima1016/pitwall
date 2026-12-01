import type { ClientMessage, PtyOutput, Session } from './types.ts'

/** 터미널 하나를 그리는 쪽 (xterm.js). */
export interface PtyView {
  write: (data: Uint8Array) => void
  /** 화면을 지운다. 다시 연결해서 서버 링버퍼부터 다시 받을 때 부른다 */
  reset: () => void
}

type Send = (msg: ClientMessage) => boolean

interface Entry {
  views: Set<PtyView>
  /** 이 연결에서 받은 출력. 화면을 다시 열 때 다시 그린다 */
  chunks: Uint8Array[]
  size: number
  attached: boolean
  lastSize: { cols: number; rows: number } | null
}

export interface PtyHubOptions {
  /** 터미널마다 보관하는 출력 바이트 수. 서버 링버퍼와 같은 256KB */
  maxBuffer?: number
  /** 아직 어느 터미널인지 모르는 id로 온 출력을 몇 개까지 잡아 둘지 */
  maxPending?: number
}

export function decodeBase64(data: string): Uint8Array {
  const bin = atob(data)
  const out = new Uint8Array(bin.length)
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i)
  return out
}

/**
 * owned 세션 터미널 입출력. 보드와 같은 `/ws` 연결을 쓴다.
 *
 * - 터미널은 owned `tag`로 구분하고, 서버에도 tag로 보낸다 (서버는 id와 tag 둘 다 받는다).
 * - 연결마다 tag당 `pty.attach`를 한 번만 보낸다. 서버에는 detach가 없어서
 *   다시 attach하면 링버퍼가 또 와서 화면에 두 번 그려진다 (DESIGN.md 8장, 13장).
 * - `pty.output`의 `session_id`는 첫 hook 뒤에 tag에서 Claude session_id로 바뀐다.
 *   `session.upserted`로 id → tag를 배우고, 아직 모르는 id의 출력은 잠깐 잡아 둔다.
 */
export class PtyHub {
  private entries = new Map<string, Entry>()
  private idToTag = new Map<string, string>()
  private pending = new Map<string, Uint8Array[]>()
  /** 잡아 둔 출력이 `reset`으로 시작하는 id. 흘려보낼 때 그 터미널을 먼저 지운다 */
  private pendingReset = new Set<string>()
  private pendingCount = 0
  private send: Send | null = null
  private readonly maxBuffer: number
  private readonly maxPending: number

  constructor(opts: PtyHubOptions = {}) {
    this.maxBuffer = opts.maxBuffer ?? 256 * 1024
    this.maxPending = opts.maxPending ?? 256
  }

  /** 연결이 (다시) 열렸다. 이전 출력은 버리고 보고 있는 터미널만 다시 attach한다. */
  connected(send: Send): void {
    this.send = send
    this.pending.clear()
    this.pendingReset.clear()
    this.pendingCount = 0
    for (const [tag, entry] of this.entries) {
      entry.chunks = []
      entry.size = 0
      entry.attached = false
      if (entry.views.size === 0) {
        this.entries.delete(tag)
        continue
      }
      entry.views.forEach((v) => v.reset())
      this.attach(tag, entry)
    }
  }

  disconnected(): void {
    this.send = null
    for (const entry of this.entries.values()) entry.attached = false
  }

  /** 세션 스냅샷에서 id → tag를 배운다. 잡아 둔 출력이 있으면 흘려보낸다. */
  noteSession(session: Session): void {
    if (session.origin.kind !== 'owned') return
    const tag = session.origin.tag
    this.idToTag.set(session.id, tag)
    const held = this.pending.get(session.id)
    if (!held) return
    this.pending.delete(session.id)
    this.pendingCount -= held.length
    if (this.pendingReset.delete(session.id)) this.clear(tag)
    for (const chunk of held) this.append(tag, chunk)
  }

  handleOutput(msg: PtyOutput): void {
    let bytes: Uint8Array
    try {
      bytes = decodeBase64(msg.data)
    } catch {
      return
    }
    const tag = this.entries.has(msg.session_id) ? msg.session_id : this.idToTag.get(msg.session_id)
    if (tag !== undefined) {
      if (msg.reset) this.clear(tag)
      this.append(tag, bytes)
      return
    }
    if (msg.reset) {
      this.dropPending(msg.session_id)
      this.pendingReset.add(msg.session_id)
    }
    if (this.pendingCount >= this.maxPending) return
    const held = this.pending.get(msg.session_id) ?? []
    held.push(bytes)
    this.pending.set(msg.session_id, held)
    this.pendingCount++
  }

  /** 터미널 화면을 붙인다. 보관한 출력을 먼저 그려 준다. 반환값으로 뗀다. */
  subscribe(tag: string, view: PtyView): () => void {
    let entry = this.entries.get(tag)
    if (!entry) {
      entry = { views: new Set(), chunks: [], size: 0, attached: false, lastSize: null }
      this.entries.set(tag, entry)
    }
    entry.views.add(view)
    for (const chunk of entry.chunks) view.write(chunk)
    if (!entry.attached) this.attach(tag, entry)
    const e = entry
    return () => {
      e.views.delete(view)
    }
  }

  /** 키 입력. 연결이 없으면 보내지 못하고 false */
  input(tag: string, data: string): boolean {
    return this.send?.({ type: 'pty.input', session_id: tag, data }) ?? false
  }

  resize(tag: string, cols: number, rows: number): boolean {
    const entry = this.entries.get(tag)
    if (entry) entry.lastSize = { cols, rows }
    return this.send?.({ type: 'pty.resize', session_id: tag, cols, rows }) ?? false
  }

  private attach(tag: string, entry: Entry): void {
    if (!this.send) return
    entry.attached = this.send({ type: 'pty.attach', session_id: tag })
    if (entry.attached && entry.lastSize) {
      const { cols, rows } = entry.lastSize
      this.send({ type: 'pty.resize', session_id: tag, cols, rows })
    }
  }

  /** 서버가 링버퍼부터 다시 보낸다 (`reset`). 보관 출력과 화면을 지운다 */
  private clear(tag: string): void {
    const entry = this.entries.get(tag)
    if (!entry) return
    entry.chunks = []
    entry.size = 0
    entry.views.forEach((v) => v.reset())
  }

  private dropPending(sessionId: string): void {
    const held = this.pending.get(sessionId)
    if (!held) return
    this.pending.delete(sessionId)
    this.pendingCount -= held.length
  }

  private append(tag: string, bytes: Uint8Array): void {
    const entry = this.entries.get(tag)
    if (!entry) return
    entry.chunks.push(bytes)
    entry.size += bytes.length
    while (entry.size > this.maxBuffer && entry.chunks.length > 1) {
      entry.size -= entry.chunks.shift()!.length
    }
    entry.views.forEach((v) => v.write(bytes))
  }
}

/** 앱 전체에서 쓰는 하나. App이 보드 연결에 이어 준다. */
export const ptyHub = new PtyHub()
