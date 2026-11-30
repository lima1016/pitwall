import { act, cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { ProjectSummary, Session } from '../api/types.ts'
import { useLang } from '../i18n/index.ts'
import { Sidebar } from './Sidebar.tsx'

afterEach(cleanup)
beforeEach(() => useLang.getState().setLang('en'))

const projects: ProjectSummary[] = [
  { id: 'p1', name: 'app', path: 'C:/work/app', session_count: 0, waiting_count: 0 },
  { id: 'p2', name: 'api', path: 'C:/work/api', session_count: 0, waiting_count: 0 },
]

function setup(onQuickStart: (projectId: string) => Promise<void> = vi.fn(() => Promise.resolve())) {
  const props = {
    projects,
    sessions: [],
    filter: 'all',
    onFilter: vi.fn(),
    onAdd: vi.fn(() => Promise.resolve()),
    onRemove: vi.fn(),
    onNewSession: vi.fn(),
    onOpenPanel: vi.fn(),
    onQuickStart: vi.fn(onQuickStart),
    error: null,
  }
  render(<Sidebar {...props} />)
  return props
}

const quickButton = (name: string) =>
  screen.getByRole('button', { name: `Start Claude in ${name} now` }) as HTMLButtonElement

const moreButton = (name: string) => screen.getByRole('button', { name: `More actions for ${name}` })
const openMenu = (name: string) => fireEvent.click(moreButton(name))

function sess(id: string, project_id: string | null, status: Session['status']): Session {
  return {
    id,
    project_id,
    workspace: 'C:/work/app',
    branch: 'main',
    origin: { kind: 'observed' },
    status,
    current_activity: null,
    last_prompt: null,
    pending: null,
    stale: false,
    started_at: '2026-11-10T00:00:00Z',
    updated_at: '2026-11-10T00:00:00Z',
  }
}

describe('Sidebar status dots', () => {
  const renderWith = (sessions: Session[]) =>
    render(
      <Sidebar
        projects={projects}
        sessions={sessions}
        filter="all"
        onFilter={vi.fn()}
        onAdd={vi.fn(() => Promise.resolve())}
        onRemove={vi.fn()}
        error={null}
      />,
    )

  it('shows one dot per live status with its count on a project row', () => {
    renderWith([
      sess('a', 'p1', 'working'),
      sess('b', 'p1', 'working'),
      sess('c', 'p1', 'needs_permission'),
      sess('d', 'p1', 'ended'),
      sess('e', 'p2', 'idle'),
    ])
    const app = screen.getByRole('button', { name: /^app/ })
    expect(within(app).getByRole('img', { name: 'Working: 2' })).toBeTruthy()
    expect(within(app).getByRole('img', { name: 'Needs permission: 1' })).toBeTruthy()
    // 끝난 세션은 살아 있는 상태 점이 아니라 done 표시로 보이고, 다른 프로젝트 세션은 섞이지 않는다
    expect(within(app).queryByRole('img', { name: /Ended|Idle/ })).toBeNull()
    expect(within(app).getByRole('img', { name: 'Done: 1' })).toBeTruthy()
    const api = screen.getByRole('button', { name: /^api/ })
    expect(within(api).getByRole('img', { name: 'Idle: 1' })).toBeTruthy()
  })

  it('counts ended and stopped sessions as done and failed ones separately, after the live dots', () => {
    renderWith([
      sess('a', 'p1', 'working'),
      sess('b', 'p1', 'ended'),
      sess('c', 'p1', 'stopped'),
      sess('d', 'p1', 'failed'),
    ])
    const app = screen.getByRole('button', { name: /^app/ })
    const dots = within(app).getAllByRole('img')
    expect(dots.map((d) => d.getAttribute('aria-label'))).toEqual(['Working: 1', 'Done: 2', 'Failed: 1'])
    expect(dots[2].className).toContain('dot-failed')
    expect(dots[1].className).toContain('dot-done')
    // 숫자 배지는 살아 있는 세션만 센다
    expect(app.querySelector('.nav-count')?.textContent).toBe('1')
  })

  it('lists every status count in the row title', () => {
    renderWith([
      sess('a', 'p1', 'working'),
      sess('b', 'p1', 'ended'),
      sess('c', 'p1', 'stopped'),
      sess('d', 'p1', 'failed'),
    ])
    expect(screen.getByRole('button', { name: /^app/ }).getAttribute('title')).toBe(
      'Working 1 · Done 2 · Failed 1',
    )
  })

  it('shows a done dot even when nothing is alive', () => {
    renderWith([sess('a', 'p1', 'ended')])
    expect(within(screen.getByRole('button', { name: /^app/ })).getByRole('img', { name: 'Done: 1' })).toBeTruthy()
  })

  it('draws no dots on All sessions or when there are no live sessions', () => {
    renderWith([sess('a', 'p1', 'working')])
    const all = screen.getByRole('button', { name: /^All sessions/ })
    expect(within(all).queryByRole('img')).toBeNull()
    const api = screen.getByRole('button', { name: /^api/ })
    expect(within(api).queryByRole('img')).toBeNull()
    expect(api.getAttribute('title')).toBeNull()
  })
})

describe('Sidebar add project placement', () => {
  it('puts Add project above All sessions', () => {
    setup()
    const add = screen.getByRole('button', { name: 'Add project' })
    const all = screen.getByRole('button', { name: /^All sessions/ })
    expect(add.compareDocumentPosition(all) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy()
  })
})

describe('Sidebar add project', () => {
  afterEach(() => vi.unstubAllGlobals())

  const stubDiscover = (found: { path: string; name: string }[]) =>
    vi.stubGlobal(
      'fetch',
      vi.fn(() =>
        Promise.resolve(
          new Response(JSON.stringify(found), { status: 200, headers: { 'Content-Type': 'application/json' } }),
        ),
      ),
    )

  it('has no inline path form any more, only an add button', () => {
    setup()
    expect(screen.queryByLabelText('Add folder')).toBeNull()
    expect(screen.queryByPlaceholderText(/Folder path/)).toBeNull()
    expect(screen.getByRole('button', { name: 'Add project' })).toBeTruthy()
    expect(screen.queryByRole('dialog')).toBeNull()
  })

  it('opens the picker, registers the chosen repo and closes the dialog', async () => {
    stubDiscover([{ path: 'C:/git/new-app', name: 'new-app' }])
    const p = setup()
    fireEvent.click(screen.getByRole('button', { name: 'Add project' }))
    expect(screen.getByRole('dialog', { name: 'Add project' })).toBeTruthy()
    fireEvent.click(await screen.findByRole('button', { name: /^new-app/ }))
    expect(p.onAdd).toHaveBeenCalledWith('C:/git/new-app')
    await vi.waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
  })

  it('closes the picker with Escape without registering anything', async () => {
    stubDiscover([])
    const p = setup()
    fireEvent.click(screen.getByRole('button', { name: 'Add project' }))
    await screen.findByText('No repositories found')
    fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })
    expect(screen.queryByRole('dialog')).toBeNull()
    expect(p.onAdd).not.toHaveBeenCalled()
  })

  it('still shows an app-level error under the project list', () => {
    render(
      <Sidebar
        projects={projects}
        sessions={[]}
        filter="all"
        onFilter={vi.fn()}
        onAdd={vi.fn(() => Promise.resolve())}
        onRemove={vi.fn()}
        error="Could not load projects"
      />,
    )
    expect(screen.getByText('Could not load projects')).toBeTruthy()
  })
})

describe('Sidebar', () => {
  it('keeps the row quiet: new session and remove live in the closed more menu', () => {
    setup()
    expect(screen.queryByRole('menu')).toBeNull()
    expect(screen.queryByRole('menuitem')).toBeNull()
    expect(screen.getAllByRole('button', { name: /^More actions for/ })).toHaveLength(2)
  })

  it('opens a new session for the project from the more menu', () => {
    const p = setup()
    openMenu('api')
    fireEvent.click(screen.getByRole('menuitem', { name: 'New session in api' }))
    expect(p.onNewSession).toHaveBeenCalledWith('p2')
    // 줄 선택(필터)은 바뀌지 않는다
    expect(p.onFilter).not.toHaveBeenCalled()
    // 항목을 고르면 메뉴가 닫힌다
    expect(screen.queryByRole('menu')).toBeNull()
  })

  it('opens the memory/git panel from the more menu without filtering', () => {
    const p = setup()
    openMenu('api')
    fireEvent.click(screen.getByRole('menuitem', { name: 'Memory and Git for api' }))
    expect(p.onOpenPanel).toHaveBeenCalledWith('p2')
    expect(p.onFilter).not.toHaveBeenCalled()
    expect(screen.queryByRole('menu')).toBeNull()
  })

  it('filters only when the project name is clicked', () => {
    const p = setup()
    fireEvent.click(screen.getByRole('button', { name: /^api/ }))
    expect(p.onFilter).toHaveBeenCalledWith('p2')
    expect(p.onOpenPanel).not.toHaveBeenCalled()
  })

  it('removes the project from the more menu', () => {
    const p = setup()
    openMenu('api')
    fireEvent.click(screen.getByRole('menuitem', { name: 'Remove: api' }))
    expect(p.onRemove).toHaveBeenCalledWith(projects[1])
    expect(screen.queryByRole('menu')).toBeNull()
  })

  it('closes the menu with Escape and returns focus to its trigger', () => {
    setup()
    openMenu('api')
    fireEvent.keyDown(screen.getByRole('menu'), { key: 'Escape' })
    expect(screen.queryByRole('menu')).toBeNull()
    expect(document.activeElement).toBe(moreButton('api'))
  })

  it('closes the menu on an outside click and shows one menu at a time', () => {
    setup()
    openMenu('api')
    openMenu('app')
    expect(screen.getAllByRole('menu')).toHaveLength(1)
    fireEvent.mouseDown(document.body)
    expect(screen.queryByRole('menu')).toBeNull()
  })

  it('has quick start and more only on project rows, not on the "all" row', () => {
    setup()
    expect(screen.getAllByRole('button', { name: /^Start Claude in/ })).toHaveLength(2)
    expect(screen.getAllByRole('button', { name: /^More actions for/ })).toHaveLength(2)
  })

  describe('quick start', () => {
    it('starts a session for the project without changing the filter', async () => {
      const p = setup()
      fireEvent.click(quickButton('api'))
      expect(p.onQuickStart).toHaveBeenCalledWith('p2')
      expect(p.onFilter).not.toHaveBeenCalled()
      expect(p.onNewSession).not.toHaveBeenCalled()
      await act(async () => {})
    })

    it('disables the button while starting and blocks double clicks', async () => {
      let finish: () => void = () => {}
      const p = setup(() => new Promise<void>((resolve) => (finish = resolve)))
      fireEvent.click(quickButton('api'))
      fireEvent.click(quickButton('api'))
      expect(p.onQuickStart).toHaveBeenCalledTimes(1)
      expect(quickButton('api').disabled).toBe(true)
      // 다른 프로젝트 줄은 막지 않는다
      expect(quickButton('app').disabled).toBe(false)
      await act(async () => finish())
      expect(quickButton('api').disabled).toBe(false)
    })

    it('shows the server error when starting fails and clears it on retry', async () => {
      let fail = true
      setup(() => (fail ? Promise.reject(new Error('not a git repository')) : Promise.resolve()))
      fireEvent.click(quickButton('api'))
      expect((await screen.findByRole('alert')).textContent).toBe(
        'Could not start Claude in api: not a git repository',
      )
      expect(quickButton('api').disabled).toBe(false)
      fail = false
      fireEvent.click(quickButton('api'))
      await act(async () => {})
      expect(screen.queryByRole('alert')).toBeNull()
    })
  })
})
