import { act, cleanup, fireEvent, render, screen } from '@testing-library/react'
import { useEffect } from 'react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import App from './App.tsx'

// 실제 xterm.js는 jsdom에서 그릴 수 없다. 몇 번 새로 만들어졌는지만 센다.
const terminal = vi.hoisted(() => ({ mounts: 0 }))
vi.mock('./components/Terminal.tsx', () => ({
  Terminal: function FakeTerminal(p: { tag: string }) {
    useEffect(() => {
      terminal.mounts++
    }, [])
    return <div data-testid="terminal" data-tag={p.tag} />
  },
}))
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

  const owned = (id: string, over: Partial<Session> = {}) =>
    session({ id, workspace: 'C:/work/app-login', origin: { kind: 'owned', tag: 'tag-1234' }, ...over })

  async function renderWith(...sessions: Session[]) {
    render(<App />)
    await screen.findByText(/No sessions yet/)
    const ws = FakeSocket.instances[0]
    act(() => ws.onopen?.())
    for (const s of sessions) act(() => ws.emit({ type: 'session.upserted', session: s }))
    return ws
  }

  it('adds a discovered repo as a project and refreshes the sidebar', async () => {
    let registered = false
    const summary = { id: 'p-new', name: 'new-app', path: 'C:/git/new-app', session_count: 0, waiting_count: 0 }
    const fetchMock = vi.fn((path: string, init?: RequestInit) => {
      if (path === '/api/discover') return Promise.resolve(jsonResponse(200, [{ path: summary.path, name: summary.name }]))
      if (path === '/api/projects' && init?.method === 'POST') {
        registered = true
        return Promise.resolve(jsonResponse(201, { id: summary.id, name: summary.name, path: summary.path }))
      }
      if (path === '/api/projects') return Promise.resolve(jsonResponse(200, registered ? [summary] : []))
      return Promise.resolve(jsonResponse(200, []))
    })
    vi.stubGlobal('fetch', fetchMock)
    await renderWith()

    fireEvent.click(screen.getByRole('button', { name: 'Add project' }))
    fireEvent.click(await screen.findByRole('button', { name: /^new-app/ }))

    await vi.waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
    const post = fetchMock.mock.calls.find(([p, i]) => p === '/api/projects' && i?.method === 'POST')
    expect(JSON.parse(String(post?.[1]?.body))).toEqual({ path: 'C:/git/new-app' })
    expect(await screen.findByRole('button', { name: /^new-app/ })).toBeTruthy()
  })

  it('keeps the picker open and shows the server error when registering fails', async () => {
    const fetchMock = vi.fn((path: string, init?: RequestInit) => {
      if (path === '/api/discover') return Promise.resolve(jsonResponse(200, [{ path: 'C:/git/dup', name: 'dup' }]))
      if (path === '/api/projects' && init?.method === 'POST')
        return Promise.resolve(jsonResponse(409, { error: 'project already registered' }))
      return Promise.resolve(jsonResponse(200, []))
    })
    vi.stubGlobal('fetch', fetchMock)
    await renderWith()

    fireEvent.click(screen.getByRole('button', { name: 'Add project' }))
    fireEvent.click(await screen.findByRole('button', { name: /^dup/ }))
    expect((await screen.findByRole('alert')).textContent).toBe(
      'Could not add the project: project already registered',
    )
    expect(screen.getByRole('dialog')).toBeTruthy()
  })

  it('opens the large view from a card and goes back', async () => {
    vi.stubGlobal('fetch', vi.fn(() => Promise.resolve(jsonResponse(200, []))))
    await renderWith(owned('tag-1234'))
    fireEvent.click(screen.getByRole('button', { name: 'app-login · tag-1234' }))
    expect(screen.getByTestId('terminal').dataset.tag).toBe('tag-1234')
    fireEvent.click(screen.getByRole('button', { name: 'All sessions' }))
    expect(screen.queryByTestId('terminal')).toBeNull()
  })

  it('keeps the same terminal when the owned session id changes', async () => {
    vi.stubGlobal('fetch', vi.fn(() => Promise.resolve(jsonResponse(200, []))))
    const ws = await renderWith(owned('tag-1234'))
    fireEvent.click(screen.getByRole('button', { name: 'app-login · tag-1234' }))
    terminal.mounts = 0

    // 첫 hook: 서버는 옛 id(tag)를 지우고 새 id로 다시 보낸다 (DESIGN.md 4.5).
    act(() => ws.emit({ type: 'session.removed', session_id: 'tag-1234' }))
    act(() => ws.emit({ type: 'session.upserted', session: owned('claude-session-1', { status: 'idle' }) }))

    expect(screen.getByTestId('terminal').dataset.tag).toBe('tag-1234')
    expect(screen.getByRole('heading', { name: 'app-login · claude-s' })).toBeTruthy()
    expect(terminal.mounts).toBe(0)
  })

  describe('split view', () => {
    const idle = () => vi.stubGlobal('fetch', vi.fn(() => Promise.resolve(jsonResponse(200, []))))
    const second = (id: string, over: Partial<Session> = {}) =>
      session({ id, workspace: `C:/work/${id}`, origin: { kind: 'owned', tag: `tag-${id}` }, ...over })
    const pin = (name: RegExp | string) => fireEvent.click(screen.getByRole('button', { name }))

    it('replaces the board with a split view once a session is pinned, and unpinning the last one restores it', async () => {
      idle()
      await renderWith(owned('claude-session-1'))
      pin('Add to split view: app-login · claude-s')
      expect(screen.getByRole('region', { name: 'Split view' })).toBeTruthy()
      expect(screen.getByTestId('terminal').dataset.tag).toBe('tag-1234')
      expect(screen.queryByText('Started by pitwall')).toBeNull()

      fireEvent.click(screen.getByRole('button', { name: /Remove from split view/ }))
      expect(screen.queryByRole('region', { name: 'Split view' })).toBeNull()
      expect(screen.getByText('Started by pitwall')).toBeTruthy()
    })

    it('pins several sessions side by side and unpins only one', async () => {
      idle()
      await renderWith(owned('claude-session-1'), second('two'), second('three'))
      pin(/Add to split view: app-login/)
      fireEvent.click(screen.getByRole('button', { name: /Add to split view: two/ }))
      fireEvent.click(screen.getByRole('button', { name: /Add to split view: three/ }))
      expect(screen.getAllByTestId('terminal').map((t) => t.dataset.tag)).toEqual(['tag-1234', 'tag-two', 'tag-three'])

      fireEvent.click(screen.getByRole('button', { name: /Remove from split view: two/ }))
      expect(screen.getAllByTestId('terminal').map((t) => t.dataset.tag)).toEqual(['tag-1234', 'tag-three'])
    })

    it('stops accepting pins at four', async () => {
      idle()
      await renderWith(...['a', 'b', 'c', 'd', 'e'].map((id) => second(id)))
      for (const id of ['a', 'b', 'c', 'd']) {
        const target = screen.queryByRole('button', { name: new RegExp(`Add to split view: ${id}`) })
        if (target) fireEvent.click(target)
      }
      expect(screen.getAllByTestId('terminal')).toHaveLength(4)
      expect((screen.getByRole('button', { name: /Add to split view: e/ }) as HTMLButtonElement).disabled).toBe(true)
    })

    it('answers a permission request from inside a pane', async () => {
      const fetchMock = vi.fn((path: string) =>
        Promise.resolve(path.endsWith('/permission') ? new Response(null, { status: 204 }) : jsonResponse(200, [])),
      )
      vi.stubGlobal('fetch', fetchMock)
      await renderWith(second('one'), second('two', { ...asking(), id: 'two', origin: { kind: 'owned', tag: 'tag-two' } }))
      pin(/Add to split view: one/)
      fireEvent.click(screen.getByRole('button', { name: /Add to split view: .* two/ }))
      fireEvent.click(screen.getByRole('button', { name: 'Allow' }))
      await vi.waitFor(() =>
        expect(fetchMock.mock.calls.some(([p]) => p === '/api/sessions/tag-two/permission')).toBe(true),
      )
    })

    it('drops a pin when the session is removed or ends, back to the board when none are left', async () => {
      idle()
      const ws = await renderWith(session({ id: 'obs-1', workspace: 'C:/work/obs' }), second('two'))
      pin(/Add to split view: obs/)
      fireEvent.click(screen.getByRole('button', { name: /Add to split view: two/ }))
      expect(screen.getAllByRole('article')).toHaveLength(2)

      act(() => ws.emit({ type: 'session.removed', session_id: 'obs-1' }))
      expect(screen.getAllByRole('article')).toHaveLength(1)

      act(() => ws.emit({ type: 'session.upserted', session: second('two', { status: 'ended' }) }))
      expect(screen.queryByRole('region', { name: 'Split view' })).toBeNull()
    })

    it('keeps an owned pane and its terminal when its id is replaced on the first hook', async () => {
      idle()
      const ws = await renderWith(owned('tag-1234'))
      pin(/Add to split view: app-login/)
      terminal.mounts = 0
      act(() => ws.emit({ type: 'session.removed', session_id: 'tag-1234' }))
      expect(screen.getByRole('region', { name: 'Split view' })).toBeTruthy()
      act(() => ws.emit({ type: 'session.upserted', session: owned('claude-session-1', { status: 'idle' }) }))
      expect(screen.getByTestId('terminal').dataset.tag).toBe('tag-1234')
      expect(screen.getByRole('heading', { name: 'app-login · claude-s' })).toBeTruthy()
      expect(terminal.mounts).toBe(0)
    })

    it('ignores the a/d shortcuts while the split view is showing', async () => {
      const fetchMock = vi.fn((path: string) =>
        Promise.resolve(path.endsWith('/permission') ? new Response(null, { status: 204 }) : jsonResponse(200, [])),
      )
      vi.stubGlobal('fetch', fetchMock)
      await renderWith(asking({ id: 'first-session' }))
      fireEvent.keyDown(window, { key: 'j' })
      pin(/Add to split view: app/)
      fireEvent.keyDown(window, { key: 'a' })
      expect(fetchMock.mock.calls.some(([p]) => String(p).endsWith('/permission'))).toBe(false)
    })
  })

  it('stops an owned session by tag after confirming', async () => {
    const fetchMock = vi.fn((path: string, _init?: RequestInit) =>
      Promise.resolve(path.endsWith('/stop') ? new Response(null, { status: 204 }) : jsonResponse(200, [])),
    )
    vi.stubGlobal('fetch', fetchMock)
    vi.stubGlobal('confirm', vi.fn(() => true))
    await renderWith(owned('claude-session-1'))
    fireEvent.click(screen.getByRole('button', { name: 'Stop session' }))
    await vi.waitFor(() =>
      expect(fetchMock.mock.calls.some(([p]) => p === '/api/sessions/tag-1234/stop')).toBe(true),
    )
  })

  it('shows an error when stopping fails', async () => {
    vi.stubGlobal(
      'fetch',
      vi.fn((path: string) =>
        Promise.resolve(
          path.endsWith('/stop') ? jsonResponse(404, { error: 'session not found' }) : jsonResponse(200, []),
        ),
      ),
    )
    vi.stubGlobal('confirm', vi.fn(() => true))
    await renderWith(owned('claude-session-1'))
    fireEvent.click(screen.getByRole('button', { name: 'Stop session' }))
    expect((await screen.findByRole('alert')).textContent).toContain(
      'Could not stop the session: session not found',
    )
  })

  it('creates a session from the new session dialog and opens its terminal', async () => {
    const project = { id: 'p1', name: 'app', path: 'C:/work/app', session_count: 0, waiting_count: 0 }
    const created = owned('tag-1234', { project_id: 'p1', status: 'starting' })
    const fetchMock = vi.fn((path: string, init?: RequestInit) =>
      Promise.resolve(
        path === '/api/projects'
          ? jsonResponse(200, [project])
          : path === '/api/sessions' && init?.method === 'POST'
            ? jsonResponse(201, created)
            : jsonResponse(200, []),
      ),
    )
    vi.stubGlobal('fetch', fetchMock)
    await renderWith()
    await vi.waitFor(() => expect(useBoard.getState().projects).toHaveLength(1))

    fireEvent.click(screen.getByRole('button', { name: 'New session' }))
    fireEvent.change(screen.getByLabelText('Branch'), { target: { value: 'feat/login' } })
    fireEvent.click(screen.getByRole('button', { name: 'Start session' }))

    expect((await screen.findByTestId('terminal')).dataset.tag).toBe('tag-1234')
    expect(screen.queryByRole('dialog')).toBeNull()
    const post = fetchMock.mock.calls.find(([, i]) => i?.method === 'POST')
    expect(JSON.parse(String(post?.[1]?.body))).toEqual({
      project_id: 'p1',
      location: 'new_worktree',
      branch: 'feat/login',
    })
  })

  it('opens the new session dialog with the project chosen from the sidebar', async () => {
    const projects = [
      { id: 'p1', name: 'app', path: 'C:/work/app', session_count: 0, waiting_count: 0 },
      { id: 'p2', name: 'api', path: 'C:/work/api', session_count: 0, waiting_count: 0 },
    ]
    vi.stubGlobal(
      'fetch',
      vi.fn((path: string) => Promise.resolve(jsonResponse(200, path === '/api/projects' ? projects : []))),
    )
    await renderWith()
    await vi.waitFor(() => expect(useBoard.getState().projects).toHaveLength(2))
    fireEvent.click(screen.getByRole('button', { name: 'More actions for api' }))
    fireEvent.click(screen.getByRole('menuitem', { name: 'New session in api' }))
    expect((screen.getByLabelText('Project') as HTMLSelectElement).value).toBe('p2')
  })

  it('starts claude in the main folder from the sidebar and opens its terminal', async () => {
    const project = { id: 'p1', name: 'app', path: 'C:/work/app', session_count: 0, waiting_count: 0 }
    const created = owned('tag-1234', { project_id: 'p1', status: 'starting' })
    const fetchMock = vi.fn((path: string, init?: RequestInit) =>
      Promise.resolve(
        path === '/api/projects'
          ? jsonResponse(200, [project])
          : path === '/api/sessions' && init?.method === 'POST'
            ? jsonResponse(201, created)
            : jsonResponse(200, []),
      ),
    )
    vi.stubGlobal('fetch', fetchMock)
    await renderWith()
    await vi.waitFor(() => expect(useBoard.getState().projects).toHaveLength(1))

    fireEvent.click(screen.getByRole('button', { name: 'Start Claude in app now' }))

    expect((await screen.findByTestId('terminal')).dataset.tag).toBe('tag-1234')
    expect(screen.queryByRole('dialog')).toBeNull()
    const post = fetchMock.mock.calls.find(([, i]) => i?.method === 'POST')
    expect(JSON.parse(String(post?.[1]?.body))).toEqual({ project_id: 'p1', location: 'main_folder' })
  })

  it('shows the server error when starting from the sidebar fails', async () => {
    const project = { id: 'p1', name: 'app', path: 'C:/work/app', session_count: 0, waiting_count: 0 }
    vi.stubGlobal(
      'fetch',
      vi.fn((path: string, init?: RequestInit) =>
        Promise.resolve(
          path === '/api/projects'
            ? jsonResponse(200, [project])
            : init?.method === 'POST'
              ? jsonResponse(422, { error: 'not a git repository' })
              : jsonResponse(200, []),
        ),
      ),
    )
    await renderWith()
    await vi.waitFor(() => expect(useBoard.getState().projects).toHaveLength(1))
    fireEvent.click(screen.getByRole('button', { name: 'Start Claude in app now' }))
    expect((await screen.findByRole('alert')).textContent).toBe('Could not start Claude in app: not a git repository')
    expect(screen.queryByTestId('terminal')).toBeNull()
  })

  describe('project panel (M4)', () => {
    const project = { id: 'p1', name: 'app', path: 'C:/work/app', session_count: 0, waiting_count: 0 }

    function setupProject() {
      let memory = { files: [{ path: 'CLAUDE.md', content: '# rules', hash: 'h1' }], skipped: [] }
      const fetchMock = vi.fn((path: string, init?: RequestInit) => {
        if (path === '/api/projects') return Promise.resolve(jsonResponse(200, [project]))
        if (path === '/api/projects/p1/memory' && init?.method === 'PUT') {
          const body = JSON.parse(String(init.body)) as { content: string }
          memory = { files: [{ path: 'CLAUDE.md', content: body.content, hash: 'h-saved' }], skipped: [] }
          return Promise.resolve(jsonResponse(200, { path: 'CLAUDE.md', hash: 'h-saved' }))
        }
        if (path === '/api/projects/p1/memory') return Promise.resolve(jsonResponse(200, memory))
        if (path === '/api/projects/p1/git')
          return Promise.resolve(
            jsonResponse(200, { branch: 'main', worktrees: [], changed_files: 2, recent_commits: [] }),
          )
        return Promise.resolve(jsonResponse(200, []))
      })
      vi.stubGlobal('fetch', fetchMock)
      return {
        fetchMock,
        sessionWrites: (content: string) => {
          memory = { files: [{ path: 'CLAUDE.md', content, hash: 'h-session' }], skipped: [] }
        },
      }
    }

    const openPanelFor = (name: string) => {
      fireEvent.click(screen.getByRole('button', { name: `More actions for ${name}` }))
      fireEvent.click(screen.getByRole('menuitem', { name: `Memory and Git for ${name}` }))
    }

    async function openProject() {
      const ws = await renderWith()
      await vi.waitFor(() => expect(useBoard.getState().projects).toHaveLength(1))
      openPanelFor('app')
      return ws
    }

    it('is hidden until opened from the more menu', async () => {
      setupProject()
      await renderWith()
      expect(screen.queryByRole('tab', { name: 'Memory' })).toBeNull()
    })

    it('does not open the panel when a project is clicked to filter', async () => {
      setupProject()
      await renderWith()
      await vi.waitFor(() => expect(useBoard.getState().projects).toHaveLength(1))
      fireEvent.click(screen.getByRole('button', { name: /^app/ }))
      expect(useBoard.getState().filter).toBe('p1')
      expect(screen.queryByRole('tab', { name: 'Memory' })).toBeNull()
    })

    it('keeps the panel open independent of the filter and closes it with the close button', async () => {
      setupProject()
      await openProject()
      expect(await screen.findByRole('tab', { name: 'Memory' })).toBeTruthy()
      fireEvent.click(screen.getByRole('button', { name: /^All sessions/ }))
      expect(screen.getByRole('tab', { name: 'Memory' })).toBeTruthy()
      fireEvent.click(screen.getByRole('button', { name: 'Close panel' }))
      expect(screen.queryByRole('tab', { name: 'Memory' })).toBeNull()
    })

    it('switches the panel to another project from its more menu', async () => {
      const second = { id: 'p2', name: 'api', path: 'C:/work/api', session_count: 0, waiting_count: 0 }
      vi.stubGlobal(
        'fetch',
        vi.fn((path: string) =>
          Promise.resolve(
            path === '/api/projects'
              ? jsonResponse(200, [project, second])
              : path.endsWith('/memory')
                ? jsonResponse(200, { files: [], skipped: [] })
                : jsonResponse(200, []),
          ),
        ),
      )
      await renderWith()
      await vi.waitFor(() => expect(useBoard.getState().projects).toHaveLength(2))
      openPanelFor('app')
      expect(screen.getByRole('complementary', { name: 'app project panel' })).toBeTruthy()
      openPanelFor('api')
      expect(screen.getByRole('complementary', { name: 'api project panel' })).toBeTruthy()
      expect(screen.queryByRole('complementary', { name: 'app project panel' })).toBeNull()
    })

    it('shows "just changed" when a session edits CLAUDE.md', async () => {
      const server = setupProject()
      const ws = await openProject()
      expect(((await screen.findByRole('textbox', { name: 'Contents of CLAUDE.md' })) as HTMLTextAreaElement).value).toBe(
        '# rules',
      )
      server.sessionWrites('# rules\nfrom a session')
      act(() => ws.emit({ type: 'memory.changed', project_id: 'p1', path: 'CLAUDE.md' }))
      expect(await screen.findByText('Just changed')).toBeTruthy()
    })

    it('saves an edit from the board and does not flag its own change', async () => {
      const server = setupProject()
      const ws = await openProject()
      const editor = (await screen.findByRole('textbox', { name: 'Contents of CLAUDE.md' })) as HTMLTextAreaElement
      fireEvent.change(editor, { target: { value: '# rules\nfrom the board' } })
      fireEvent.click(screen.getByRole('button', { name: 'Save' }))
      await vi.waitFor(() =>
        expect(server.fetchMock.mock.calls.some(([p, i]) => p === '/api/projects/p1/memory' && i?.method === 'PUT')).toBe(
          true,
        ),
      )
      const put = server.fetchMock.mock.calls.find(([, i]) => i?.method === 'PUT')
      expect(JSON.parse(String(put?.[1]?.body))).toEqual({
        path: 'CLAUDE.md',
        content: '# rules\nfrom the board',
        base_hash: 'h1',
      })
      await vi.waitFor(() => expect((screen.getByRole('button', { name: 'Save' }) as HTMLButtonElement).disabled).toBe(true))
      act(() => ws.emit({ type: 'memory.changed', project_id: 'p1', path: 'CLAUDE.md' }))
      await act(async () => {})
      await vi.waitFor(() =>
        expect(server.fetchMock.mock.calls.filter(([p, i]) => p === '/api/projects/p1/memory' && i?.method === 'GET')).toHaveLength(
          2,
        ),
      )
      expect(screen.queryByText('Just changed')).toBeNull()
    })

    it('switches to the git tab', async () => {
      setupProject()
      await openProject()
      fireEvent.click(screen.getByRole('tab', { name: 'Git' }))
      expect((await screen.findByTestId('git-changed')).textContent).toBe('2')
    })
  })

  describe('dashboard view', () => {
    const project = { id: 'p1', name: 'app', path: 'C:/work/app', session_count: 0, waiting_count: 0 }

    function setupUsage() {
      const fetchMock = vi.fn((path: string) => {
        if (path === '/api/projects') return Promise.resolve(jsonResponse(200, [project]))
        if (path === '/api/projects/p1/usage')
          return Promise.resolve(
            jsonResponse(200, {
              total_cost_usd: 3.5,
              by_model: [
                {
                  model: 'claude-opus',
                  input_tokens: 10,
                  output_tokens: 20,
                  thinking_tokens: 0,
                  cache_read_tokens: 0,
                  cache_creation_tokens: 0,
                  cost_usd: 3.5,
                },
              ],
              sessions: [],
            }),
          )
        if (path === '/api/projects/p1/memory') return Promise.resolve(jsonResponse(200, { files: [], skipped: [] }))
        return Promise.resolve(jsonResponse(200, []))
      })
      vi.stubGlobal('fetch', fetchMock)
      return fetchMock
    }

    const showDashboard = () => fireEvent.click(screen.getByRole('button', { name: 'Dashboard' }))

    it('switches the main area between the board and the dashboard', async () => {
      setupUsage()
      await renderWith(session({ project_id: 'p1' }))
      await vi.waitFor(() => expect(useBoard.getState().projects).toHaveLength(1))
      expect(screen.getByText('Bash: npm test')).toBeTruthy()
      expect(screen.getByRole('button', { name: 'Board' }).getAttribute('aria-pressed')).toBe('true')

      showDashboard()
      expect((await screen.findByTestId('dashboard-total')).textContent).toBe('$3.50')
      expect(screen.queryByText('Bash: npm test')).toBeNull()
      expect(screen.getByRole('button', { name: 'Dashboard' }).getAttribute('aria-pressed')).toBe('true')

      fireEvent.click(screen.getByRole('button', { name: 'Board' }))
      expect(screen.getByText('Bash: npm test')).toBeTruthy()
      expect(screen.queryByTestId('dashboard-total')).toBeNull()
    })

    it('returns to the board when a project is picked in the sidebar', async () => {
      setupUsage()
      await renderWith()
      await vi.waitFor(() => expect(useBoard.getState().projects).toHaveLength(1))
      showDashboard()
      await screen.findByTestId('dashboard-total')
      fireEvent.click(screen.getByRole('button', { name: /^app/ }))
      expect(screen.queryByTestId('dashboard-total')).toBeNull()
      expect(useBoard.getState().filter).toBe('p1')
    })

    it('hides the project panel on the dashboard and shows it again on the board', async () => {
      setupUsage()
      await renderWith()
      await vi.waitFor(() => expect(useBoard.getState().projects).toHaveLength(1))
      fireEvent.click(screen.getByRole('button', { name: 'More actions for app' }))
      fireEvent.click(screen.getByRole('menuitem', { name: 'Memory and Git for app' }))
      expect(screen.getByRole('tab', { name: 'Memory' })).toBeTruthy()
      showDashboard()
      await screen.findByTestId('dashboard-total')
      expect(screen.queryByRole('tab', { name: 'Memory' })).toBeNull()
      fireEvent.click(screen.getByRole('button', { name: 'Board' }))
      expect(screen.getByRole('tab', { name: 'Memory' })).toBeTruthy()
    })
  })

  const asking = (over: Partial<Session> = {}) =>
    session({
      status: 'needs_permission',
      pending: { kind: 'permission', request_id: 'req-1', tool_name: 'Bash', summary: 'Bash: npm install' },
      ...over,
    })

  it('allows a permission request from a card and blocks double clicks', async () => {
    let finish: (r: Response) => void = () => {}
    const fetchMock = vi.fn((path: string, _init?: RequestInit) =>
      path.endsWith('/permission')
        ? new Promise<Response>((resolve) => (finish = resolve))
        : Promise.resolve(jsonResponse(200, [])),
    )
    vi.stubGlobal('fetch', fetchMock)
    await renderWith(asking())
    const allow = screen.getByRole('button', { name: 'Allow' }) as HTMLButtonElement
    fireEvent.click(allow)
    fireEvent.click(allow)
    const posts = () => fetchMock.mock.calls.filter(([p]) => String(p).endsWith('/permission'))
    expect(posts()).toHaveLength(1)
    expect(posts()[0][0]).toBe('/api/sessions/abcdef1234567890/permission')
    expect(JSON.parse(String(posts()[0][1]?.body))).toEqual({ request_id: 'req-1', decision: 'allow' })
    expect((screen.getByRole('button', { name: 'Allow' }) as HTMLButtonElement).disabled).toBe(true)

    await act(async () => finish(new Response(null, { status: 204 })))
    expect(screen.queryByRole('alert')).toBeNull()
  })

  it('shows an error when the request is already gone', async () => {
    vi.stubGlobal(
      'fetch',
      vi.fn((path: string) =>
        Promise.resolve(
          path.endsWith('/permission')
            ? jsonResponse(404, { error: 'permission request not found' })
            : jsonResponse(200, []),
        ),
      ),
    )
    await renderWith(asking())
    fireEvent.click(screen.getByRole('button', { name: 'Allow' }))
    expect((await screen.findByRole('alert')).textContent).toMatch(/already answered or handed to the terminal/)
    // 다시 누를 수 있게 풀린다
    expect((screen.getByRole('button', { name: 'Allow' }) as HTMLButtonElement).disabled).toBe(false)
  })

  it('shows other answer failures with the server message', async () => {
    vi.stubGlobal(
      'fetch',
      vi.fn((path: string) =>
        Promise.resolve(path.endsWith('/permission') ? jsonResponse(500, { error: 'boom' }) : jsonResponse(200, [])),
      ),
    )
    await renderWith(asking())
    fireEvent.click(screen.getByRole('button', { name: 'Allow' }))
    expect((await screen.findByRole('alert')).textContent).toContain('Could not send the answer: boom')
  })

  it('sends a browser notification when a session starts asking for permission', async () => {
    vi.stubGlobal('fetch', vi.fn(() => Promise.resolve(jsonResponse(200, []))))
    const created: string[] = []
    vi.stubGlobal(
      'Notification',
      Object.assign(
        function FakeNotification(this: object, title: string) {
          created.push(title)
        },
        { permission: 'granted' },
      ),
    )
    const hasFocus = vi.spyOn(document, 'hasFocus').mockReturnValue(false)
    const ws = await renderWith(session())
    act(() => ws.emit({ type: 'session.upserted', session: asking() }))
    act(() => ws.emit({ type: 'session.upserted', session: asking({ updated_at: '2026-11-10T00:00:01Z' }) }))
    expect(created).toEqual(['app · abcdef12 needs permission'])
    hasFocus.mockRestore()
  })

  it('shows the waiting count in the tab title', async () => {
    vi.stubGlobal('fetch', vi.fn(() => Promise.resolve(jsonResponse(200, []))))
    document.title = 'pitwall'
    const ws = await renderWith(asking(), session({ id: 'other', status: 'needs_input' }))
    expect(document.title).toBe('(2) pitwall')
    act(() => ws.emit({ type: 'session.upserted', session: asking({ status: 'working', pending: null }) }))
    expect(document.title).toBe('(1) pitwall')
    act(() => ws.emit({ type: 'session.removed', session_id: 'other' }))
    expect(document.title).toBe('pitwall')
  })

  describe('keyboard shortcuts', () => {
    const permissionPosts = (fetchMock: ReturnType<typeof vi.fn>) =>
      fetchMock.mock.calls.filter(([p]) => String(p).endsWith('/permission'))

    function setupFetch() {
      const fetchMock = vi.fn((path: string, _init?: RequestInit) =>
        Promise.resolve(path.endsWith('/permission') ? new Response(null, { status: 204 }) : jsonResponse(200, [])),
      )
      vi.stubGlobal('fetch', fetchMock)
      return fetchMock
    }

    const first = () => asking({ id: 'first-session', updated_at: '2026-11-10T00:00:02Z' })
    const second = () =>
      asking({
        id: 'second-session',
        updated_at: '2026-11-10T00:00:01Z',
        pending: { kind: 'permission', request_id: 'req-2', tool_name: 'Bash', summary: 'Bash: ls' },
      })
    const selected = () => document.querySelector('article[aria-current="true"]')?.getAttribute('data-session')

    it('moves between waiting sessions with j/k and allows with a', async () => {
      const fetchMock = setupFetch()
      await renderWith(session({ id: 'busy' }), first(), second())
      expect(selected()).toBeUndefined()
      fireEvent.keyDown(window, { key: 'j' })
      expect(selected()).toBe('first-session')
      fireEvent.keyDown(window, { key: 'j' })
      expect(selected()).toBe('second-session')
      fireEvent.keyDown(window, { key: 'k' })
      fireEvent.keyDown(window, { key: 'k' })
      expect(selected()).toBe('second-session')

      fireEvent.keyDown(window, { key: 'a' })
      await vi.waitFor(() => expect(permissionPosts(fetchMock)).toHaveLength(1))
      expect(permissionPosts(fetchMock)[0][0]).toBe('/api/sessions/second-session/permission')
      expect(JSON.parse(String(permissionPosts(fetchMock)[0][1]?.body))).toEqual({
        request_id: 'req-2',
        decision: 'allow',
      })
    })

    it('denies without a reason with d', async () => {
      const fetchMock = setupFetch()
      await renderWith(first())
      fireEvent.keyDown(window, { key: 'j' })
      fireEvent.keyDown(window, { key: 'd' })
      await vi.waitFor(() => expect(permissionPosts(fetchMock)).toHaveLength(1))
      expect(JSON.parse(String(permissionPosts(fetchMock)[0][1]?.body))).toEqual({
        request_id: 'req-1',
        decision: 'deny',
      })
    })

    it('does nothing until a session is selected', async () => {
      const fetchMock = setupFetch()
      await renderWith(first())
      fireEvent.keyDown(window, { key: 'a' })
      expect(permissionPosts(fetchMock)).toHaveLength(0)
    })

    it('ignores keys typed into a text field', async () => {
      const fetchMock = setupFetch()
      await renderWith(first())
      fireEvent.keyDown(window, { key: 'j' })
      fireEvent.click(screen.getByRole('button', { name: 'Add project' }))
      const input = await screen.findByRole('searchbox', { name: 'Search repositories' })
      fireEvent.keyDown(input, { key: 'a' })
      expect(permissionPosts(fetchMock)).toHaveLength(0)
    })

    it('switches the large view between waiting sessions and answers the open one', async () => {
      const fetchMock = setupFetch()
      await renderWith(first(), second())
      fireEvent.click(screen.getByRole('button', { name: 'app · first-se' }))
      fireEvent.keyDown(window, { key: 'j' })
      expect(screen.getByRole('heading', { level: 2, name: 'app · second-s' })).toBeTruthy()
      fireEvent.keyDown(window, { key: 'a' })
      await vi.waitFor(() => expect(permissionPosts(fetchMock)).toHaveLength(1))
      expect(permissionPosts(fetchMock)[0][0]).toBe('/api/sessions/second-session/permission')
    })

    it('moves between sessions of the same project with Alt+arrows in the large view', async () => {
      setupFetch()
      const inProject = (id: string, project_id: string | null, at: string) =>
        session({ id, project_id, workspace: `C:/work/${id}`, updated_at: at })
      await renderWith(
        inProject('one-aaaaaaa', 'p1', '2026-11-10T00:00:03Z'),
        inProject('other-bbbbb', 'p2', '2026-11-10T00:00:02Z'),
        inProject('two-ccccccc', 'p1', '2026-11-10T00:00:01Z'),
      )
      fireEvent.click(screen.getByRole('button', { name: 'one-aaaaaaa · one-aaaa' }))
      const heading = () => document.querySelector('.focus-head h2')?.textContent
      expect(heading()).toBe('one-aaaaaaa · one-aaaa')
      fireEvent.keyDown(window, { key: 'ArrowRight', altKey: true })
      expect(heading()).toBe('two-ccccccc · two-cccc')
      fireEvent.keyDown(window, { key: 'ArrowRight', altKey: true })
      expect(heading()).toBe('one-aaaaaaa · one-aaaa')
      fireEvent.keyDown(window, { key: 'ArrowLeft', altKey: true })
      expect(heading()).toBe('two-ccccccc · two-cccc')
    })

    it('ignores Alt+arrows on the board and while typing', async () => {
      setupFetch()
      await renderWith(session({ id: 'one-aaaaaaa' }), session({ id: 'two-bbbbbbb' }))
      const prevented = !fireEvent.keyDown(window, { key: 'ArrowRight', altKey: true })
      // 보드에서는 브라우저의 앞으로 가기를 막지 않는다
      expect(prevented).toBe(false)
      expect(screen.queryByRole('heading', { level: 2, name: /one-aaaa/ })).toBeNull()
    })

    it('explains the keys', async () => {
      setupFetch()
      await renderWith()
      expect(screen.getByText(/j \/ k/)).toBeTruthy()
    })
  })

  it('survives request events from the server', async () => {
    vi.stubGlobal('fetch', vi.fn(() => Promise.resolve(jsonResponse(200, []))))
    const ws = await renderWith(asking())
    act(() =>
      ws.emit({ type: 'request.created', session_id: 'abcdef1234567890', request_id: 'req-1', tool_name: 'Bash', summary: 'Bash: npm install' }),
    )
    act(() =>
      ws.emit({ type: 'request.resolved', session_id: 'abcdef1234567890', request_id: 'req-1', resolution: 'timed_out' }),
    )
    expect(screen.getByText('Bash: npm install')).toBeTruthy()
  })

  it('removes an ended card through the API and drops it on session.removed', async () => {
    const fetchMock = vi.fn((_path: string, init?: RequestInit) =>
      Promise.resolve(init?.method === 'DELETE' ? new Response(null, { status: 204 }) : jsonResponse(200, [])),
    )
    vi.stubGlobal('fetch', fetchMock)
    const ws = await renderWith(owned('claude-session-1', { status: 'ended' }))
    fireEvent.click(screen.getByRole('button', { name: 'Remove from board: app-login · claude-s' }))
    await vi.waitFor(() =>
      expect(fetchMock.mock.calls.some(([p, i]) => p === '/api/sessions/tag-1234' && i?.method === 'DELETE')).toBe(
        true,
      ),
    )
    // 카드는 서버 이벤트가 와야 사라진다.
    expect(screen.getByRole('heading', { name: 'app-login · claude-s' })).toBeTruthy()
    act(() => ws.emit({ type: 'session.removed', session_id: 'claude-session-1' }))
    expect(screen.queryByRole('heading', { name: 'app-login · claude-s' })).toBeNull()
  })

  it('shows an error when removing a card fails', async () => {
    vi.stubGlobal(
      'fetch',
      vi.fn((_path: string, init?: RequestInit) =>
        Promise.resolve(
          init?.method === 'DELETE' ? jsonResponse(400, { error: 'session is still running' }) : jsonResponse(200, []),
        ),
      ),
    )
    await renderWith(session({ status: 'failed' }))
    fireEvent.click(screen.getByRole('button', { name: /Remove from board/ }))
    expect((await screen.findByRole('alert')).textContent).toContain(
      'Could not remove the session: session is still running',
    )
  })

  describe('auto-removing a stopped session', () => {
    const deletes = (fetchMock: ReturnType<typeof vi.fn>) =>
      fetchMock.mock.calls.filter(([, i]) => (i as RequestInit | undefined)?.method === 'DELETE')
    const setup = (deleteResponse: () => Response = () => new Response(null, { status: 204 })) => {
      const fetchMock = vi.fn((path: string, init?: RequestInit) => {
        if (init?.method === 'DELETE') return Promise.resolve(deleteResponse())
        return Promise.resolve(path.endsWith('/stop') ? new Response(null, { status: 204 }) : jsonResponse(200, []))
      })
      vi.stubGlobal('fetch', fetchMock)
      vi.stubGlobal('confirm', vi.fn(() => true))
      return fetchMock
    }
    const stopIt = async () => {
      fireEvent.click(screen.getByRole('button', { name: 'Stop session' }))
      await vi.waitFor(() => expect(screen.getByRole('button', { name: 'Stop session' })).toBeTruthy())
    }

    it('waits for the terminal status before deleting', async () => {
      const fetchMock = setup()
      const ws = await renderWith(owned('claude-session-1'))
      await stopIt()
      await vi.waitFor(() => expect(fetchMock.mock.calls.some(([p]) => String(p).endsWith('/stop'))).toBe(true))
      expect(deletes(fetchMock)).toHaveLength(0)

      act(() => ws.emit({ type: 'session.upserted', session: owned('claude-session-1', { status: 'stopped' }) }))
      await vi.waitFor(() => expect(deletes(fetchMock)).toHaveLength(1))
      expect(deletes(fetchMock)[0][0]).toBe('/api/sessions/tag-1234')
      // 같은 상태가 다시 와도 두 번 부르지 않는다
      act(() => ws.emit({ type: 'session.upserted', session: owned('claude-session-1', { status: 'stopped' }) }))
      expect(deletes(fetchMock)).toHaveLength(1)
    })

    it('does not delete a session that ended on its own', async () => {
      const fetchMock = setup()
      const ws = await renderWith(owned('claude-session-1'))
      act(() => ws.emit({ type: 'session.upserted', session: owned('claude-session-1', { status: 'ended' }) }))
      await Promise.resolve()
      expect(deletes(fetchMock)).toHaveLength(0)
    })

    it('does not delete when the stop request fails', async () => {
      const fetchMock = vi.fn((path: string, init?: RequestInit) =>
        Promise.resolve(
          path.endsWith('/stop') ? jsonResponse(404, { error: 'session not found' }) : init?.method === 'DELETE' ? new Response(null, { status: 204 }) : jsonResponse(200, []),
        ),
      )
      vi.stubGlobal('fetch', fetchMock)
      vi.stubGlobal('confirm', vi.fn(() => true))
      const ws = await renderWith(owned('claude-session-1'))
      fireEvent.click(screen.getByRole('button', { name: 'Stop session' }))
      await screen.findByRole('alert')
      act(() => ws.emit({ type: 'session.upserted', session: owned('claude-session-1', { status: 'ended' }) }))
      await Promise.resolve()
      expect(deletes(fetchMock)).toHaveLength(0)
    })

    it('keeps the card and shows an error when the delete fails', async () => {
      const fetchMock = setup(() => jsonResponse(500, { error: 'boom' }))
      const ws = await renderWith(owned('claude-session-1'))
      await stopIt()
      act(() => ws.emit({ type: 'session.upserted', session: owned('claude-session-1', { status: 'stopped' }) }))
      expect((await screen.findByRole('alert')).textContent).toContain('Could not remove the session: boom')
      expect(deletes(fetchMock)).toHaveLength(1)
      expect(screen.getByRole('button', { name: /Remove from board/ })).toBeTruthy()
    })

    it('returns from the large view to the board once the stopped session is removed', async () => {
      setup()
      const ws = await renderWith(owned('claude-session-1'))
      fireEvent.click(screen.getByRole('button', { name: 'app-login · claude-s' }))
      fireEvent.click(screen.getByRole('button', { name: 'Stop session' }))
      await vi.waitFor(() => expect(screen.getByRole('button', { name: 'Stop session' })).toBeTruthy())
      act(() => ws.emit({ type: 'session.upserted', session: owned('claude-session-1', { status: 'stopped' }) }))
      act(() => ws.emit({ type: 'session.removed', session_id: 'claude-session-1' }))
      await vi.waitFor(() => expect(screen.queryByRole('heading', { level: 2, name: /app-login/ })).toBeNull())
      expect(screen.getByText(/No sessions yet/)).toBeTruthy()
    })

    it('tells the user the card disappears in the confirm text', async () => {
      setup()
      const confirm = vi.fn(() => false)
      vi.stubGlobal('confirm', confirm)
      await renderWith(owned('claude-session-1'))
      fireEvent.click(screen.getByRole('button', { name: 'Stop session' }))
      expect(String((confirm.mock.calls[0] as unknown[])[0])).toMatch(/card.*removed/i)
    })
  })

  it('does not stop when the user cancels', async () => {
    const fetchMock = vi.fn((_path: string, _init?: RequestInit) => Promise.resolve(jsonResponse(200, [])))
    vi.stubGlobal('fetch', fetchMock)
    vi.stubGlobal('confirm', vi.fn(() => false))
    await renderWith(owned('claude-session-1'))
    fireEvent.click(screen.getByRole('button', { name: 'Stop session' }))
    expect(fetchMock.mock.calls.some(([p]) => String(p).endsWith('/stop'))).toBe(false)
  })
})
