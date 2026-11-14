import { act, cleanup, render, screen } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import App from './App.tsx'
import { setToken } from './api/client.ts'
import type { BoardEvent, Session } from './api/types.ts'
import { useLang } from './i18n/index.ts'
import { useBoard } from './store.ts'

afterEach(cleanup)
beforeEach(() => useLang.getState().setLang('en'))

describe('App', () => {
  it('renders the pitwall heading', () => {
    render(<App />)
    expect(screen.getByRole('heading', { level: 1 }).textContent).toBe('pitwall')
  })

  it('explains how to open the board when there is no token', () => {
    render(<App />)
    expect(screen.getByText(/No access token/)).toBeTruthy()
  })
})

/** 테스트용 WebSocket. 서버 이벤트를 직접 흘려 넣는다. */
class FakeSocket {
  static instances: FakeSocket[] = []
  onopen: (() => void) | null = null
  onmessage: ((msg: { data: string }) => void) | null = null
  onclose: (() => void) | null = null
  constructor() {
    FakeSocket.instances.push(this)
  }
  close() {}
  emit(event: BoardEvent) {
    this.onmessage?.({ data: JSON.stringify(event) })
  }
}

function jsonResponse(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

function session(over: Partial<Session> = {}): Session {
  return {
    id: 'abcdef1234567890',
    project_id: null,
    workspace: 'C:/work/app',
    branch: 'main',
    origin: { kind: 'observed' },
    status: 'working',
    current_activity: 'Bash: npm test',
    last_prompt: null,
    pending: null,
    stale: false,
    started_at: '2026-11-10T00:00:00Z',
    updated_at: '2026-11-10T00:00:00Z',
    ...over,
  }
}

describe('App with a token', () => {
  beforeEach(() => {
    setToken('abc123')
    FakeSocket.instances = []
    vi.stubGlobal('WebSocket', FakeSocket)
    useBoard.setState({ sessions: {}, projects: [], connection: 'connecting', filter: 'all' })
  })

  afterEach(() => {
    setToken('')
    vi.unstubAllGlobals()
  })

  it('shows an error when the session list cannot be loaded', async () => {
    vi.stubGlobal(
      'fetch',
      vi.fn((path: string) =>
        Promise.resolve(
          path === '/api/sessions'
            ? jsonResponse(500, { error: 'database is locked' })
            : jsonResponse(200, []),
        ),
      ),
    )
    render(<App />)
    expect(await screen.findByText('Could not load sessions: database is locked')).toBeTruthy()
  })

  it('shows a card when a session.upserted event arrives', async () => {
    vi.stubGlobal('fetch', vi.fn(() => Promise.resolve(jsonResponse(200, []))))
    render(<App />)
    expect(await screen.findByText(/No sessions yet/)).toBeTruthy()
    expect(FakeSocket.instances).toHaveLength(1)

    act(() => FakeSocket.instances[0].emit({ type: 'session.upserted', session: session() }))

    expect(await screen.findByText('Bash: npm test')).toBeTruthy()
    expect(screen.queryByText(/No sessions yet/)).toBeNull()
  })
})
