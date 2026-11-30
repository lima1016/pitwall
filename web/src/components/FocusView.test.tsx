import { cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { Session } from '../api/types.ts'
import { useLang } from '../i18n/index.ts'
import { FocusView } from './FocusView.tsx'

// 실제 xterm.js는 jsdom에서 그릴 수 없다. 어떤 tag로 열렸는지만 본다.
vi.mock('./Terminal.tsx', () => ({
  Terminal: (p: { tag: string; readOnly?: boolean }) => (
    <div data-testid="terminal" data-tag={p.tag} data-readonly={String(Boolean(p.readOnly))} />
  ),
}))

afterEach(cleanup)
beforeEach(() => useLang.getState().setLang('en'))

function session(over: Partial<Session> = {}): Session {
  return {
    id: 'abcdef1234567890',
    project_id: 'p1',
    workspace: 'C:/work/app',
    branch: 'main',
    origin: { kind: 'observed' },
    status: 'working',
    current_activity: null,
    last_prompt: null,
    pending: null,
    stale: false,
    started_at: '2026-11-10T00:00:00Z',
    updated_at: '2026-11-10T00:00:00Z',
    ...over,
  }
}

const ownedSession = (over: Partial<Session> = {}) =>
  session({ id: 'tag-1', workspace: 'C:/work/app-login', origin: { kind: 'owned', tag: 'tag-1' }, ...over })

function setup(s: Session, others: Session[] = [], connection: 'open' | 'closed' = 'open') {
  const props = {
    session: s,
    sessions: [s, ...others],
    projectName: 'app',
    connection,
    stopping: false,
    onBack: vi.fn(),
    onSelect: vi.fn(),
    onStop: vi.fn(),
  }
  render(<FocusView {...props} />)
  return props
}

describe('FocusView tabs', () => {
  const tabNames = () => screen.getAllByRole('button', { name: /· / }).map((b) => b.textContent)

  it('lists only sessions of the same project, with the project name as a label', () => {
    setup(
      session({ id: 'aaaaaaaa1', project_id: 'p1' }),
      [
        session({ id: 'bbbbbbbb2', project_id: 'p1' }),
        session({ id: 'cccccccc3', project_id: 'p2' }),
        session({ id: 'dddddddd4', project_id: null }),
      ],
    )
    const nav = screen.getByRole('navigation', { name: 'Other sessions' })
    expect(nav.textContent).toContain('aaaaaaaa')
    expect(nav.textContent).toContain('bbbbbbbb')
    expect(nav.textContent).not.toContain('cccccccc')
    expect(nav.textContent).not.toContain('dddddddd')
    expect(nav.querySelector('.focus-project')?.textContent).toBe('app')
    expect(tabNames()).toHaveLength(2)
  })

  it('groups unclassified sessions with each other and labels them', () => {
    setup(session({ id: 'aaaaaaaa1', project_id: null }), [
      session({ id: 'bbbbbbbb2', project_id: null }),
      session({ id: 'cccccccc3', project_id: 'p1' }),
    ])
    const nav = screen.getByRole('navigation', { name: 'Other sessions' })
    expect(nav.textContent).toContain('bbbbbbbb')
    expect(nav.textContent).not.toContain('cccccccc')
  })

  it('puts the shortcut hint in each tab title', () => {
    setup(session({ id: 'aaaaaaaa1' }), [session({ id: 'bbbbbbbb2' })])
    const tab = screen.getByRole('button', { name: /bbbbbbbb/ })
    expect(tab.getAttribute('title')).toContain('Alt+')
  })
})

describe('FocusView', () => {
  it('opens the terminal for an owned session, keyed by tag', () => {
    setup(ownedSession({ id: 'claude-session-id' }))
    expect(screen.getByTestId('terminal').dataset.tag).toBe('tag-1')
    expect(screen.queryByText(/started outside pitwall/)).toBeNull()
  })

  it('makes the terminal read-only once the session is over', () => {
    setup(ownedSession({ status: 'ended' }))
    expect(screen.getByTestId('terminal').dataset.readonly).toBe('true')
    expect(screen.getByText(/session has ended/)).toBeTruthy()
  })

  it('tells the user to answer in the IDE for observed sessions', () => {
    setup(session({ status: 'needs_input', pending: { kind: 'input', message: 'Which DB?' } }))
    expect(screen.queryByTestId('terminal')).toBeNull()
    expect(screen.getByText('Which DB?')).toBeTruthy()
    expect(screen.getByText(/Answer in your IDE terminal/)).toBeTruthy()
    expect(screen.queryByRole('button', { name: 'Stop session' })).toBeNull()
  })

  const permission = (request_id: string | null) => ({
    status: 'needs_permission' as const,
    pending: { kind: 'permission' as const, request_id, tool_name: 'Bash', summary: 'Bash: npm install' },
  })

  it('answers an observed permission request from the large view', () => {
    const onAnswer = vi.fn()
    const s = session(permission('req-1'))
    render(
      <FocusView
        session={s}
        sessions={[s]}
        projectName="app"
        connection="open"
        stopping={false}
        onBack={vi.fn()}
        onSelect={vi.fn()}
        onStop={vi.fn()}
        onAnswer={onAnswer}
      />,
    )
    expect(screen.getByText('Bash: npm install')).toBeTruthy()
    fireEvent.click(screen.getByRole('button', { name: 'Deny' }))
    fireEvent.click(screen.getByRole('button', { name: 'Send deny' }))
    expect(onAnswer).toHaveBeenCalledWith(s, 'deny', undefined)
  })

  it('answers an owned permission request above its terminal', () => {
    const onAnswer = vi.fn()
    const s = ownedSession(permission('req-1'))
    render(
      <FocusView
        session={s}
        sessions={[s]}
        projectName="app"
        connection="open"
        stopping={false}
        onBack={vi.fn()}
        onSelect={vi.fn()}
        onStop={vi.fn()}
        onAnswer={onAnswer}
      />,
    )
    expect(screen.getByTestId('terminal')).toBeTruthy()
    fireEvent.click(screen.getByRole('button', { name: 'Allow' }))
    expect(onAnswer).toHaveBeenCalledWith(s, 'allow', undefined)
  })

  it('has no answer buttons once the request moved to the terminal', () => {
    setup(session(permission(null)))
    expect(screen.getByText('Bash: npm install')).toBeTruthy()
    expect(screen.queryByRole('button', { name: 'Allow' })).toBeNull()
    expect(screen.getByText(/Answer in your IDE terminal/)).toBeTruthy()
  })

  it('stops an owned session', () => {
    const p = setup(ownedSession())
    fireEvent.click(screen.getByRole('button', { name: 'Stop session' }))
    expect(p.onStop).toHaveBeenCalledWith(p.session)
  })

  it('hides the stop button once the session is stopped', () => {
    setup(ownedSession({ status: 'stopped' }))
    expect(screen.queryByRole('button', { name: 'Stop session' })).toBeNull()
  })

  it('goes back to the board', () => {
    const p = setup(ownedSession())
    fireEvent.click(screen.getByRole('button', { name: /All sessions/ }))
    expect(p.onBack).toHaveBeenCalled()
  })

  it('jumps to another session by its key', () => {
    const other = session({ id: 'other-session-id', workspace: 'C:/work/api' })
    const p = setup(ownedSession(), [other])
    const nav = screen.getByRole('navigation', { name: 'Other sessions' })
    const current = nav.querySelector('[aria-current="page"]')
    expect(current?.textContent).toContain('app-login')
    // 탭마다 [분할 보기에 추가] 버튼도 같은 이름을 담으므로 탭 버튼만 고른다
    const tab = Array.from(nav.querySelectorAll<HTMLButtonElement>('.focus-tab')).find((b) =>
      /api · other-se/.test(b.textContent ?? ''),
    )!
    fireEvent.click(tab)
    expect(p.onSelect).toHaveBeenCalledWith('other-session-id')
  })

  describe('pin to split view', () => {
    function setupPin(pinnedKeys: string[], others: Session[] = []) {
      const s = ownedSession()
      const onTogglePin = vi.fn()
      render(
        <FocusView
          session={s}
          sessions={[s, ...others]}
          projectName="app"
          connection="open"
          stopping={false}
          onBack={vi.fn()}
          onSelect={vi.fn()}
          onStop={vi.fn()}
          pinnedKeys={pinnedKeys}
          onTogglePin={onTogglePin}
        />,
      )
      return onTogglePin
    }

    it('has no pin buttons unless the parent supports the split view', () => {
      setup(ownedSession())
      expect(screen.queryByRole('button', { name: /Add to split view/ })).toBeNull()
    })

    it('toggles a tab by its sessionKey and reports the state with aria-pressed', () => {
      const other = session({ id: 'other-session-id', workspace: 'C:/work/api' })
      const onTogglePin = setupPin(['other-session-id'], [other])
      const mine = screen.getByRole('button', { name: /Add to split view: app-login/ })
      const theirs = screen.getByRole('button', { name: /Add to split view: api/ })
      expect(mine.getAttribute('aria-pressed')).toBe('false')
      expect(theirs.getAttribute('aria-pressed')).toBe('true')
      fireEvent.click(mine)
      expect(onTogglePin).toHaveBeenCalledWith('tag-1')
    })

    it('disables unpinned tabs at the limit with the reason, but still lets pinned ones go', () => {
      const others = ['a', 'b', 'c'].map((id) => session({ id, workspace: `C:/work/${id}` }))
      setupPin(['a', 'b', 'c', 'x'], others)
      const mine = screen.getByRole('button', { name: /Add to split view: app-login/ }) as HTMLButtonElement
      expect(mine.disabled).toBe(true)
      expect(mine.title).toMatch(/up to 4 sessions/)
      expect((screen.getByRole('button', { name: /Add to split view: a ·/ }) as HTMLButtonElement).disabled).toBe(false)
    })
  })

  it('warns that terminal input is paused while disconnected', () => {
    setup(ownedSession(), [], 'closed')
    expect(screen.getByRole('status').textContent).toMatch(/input is paused/)
  })
})
