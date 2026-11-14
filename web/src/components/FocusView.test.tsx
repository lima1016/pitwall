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
    fireEvent.click(screen.getByRole('button', { name: /api · other-se/ }))
    expect(p.onSelect).toHaveBeenCalledWith('other-session-id')
  })

  it('warns that terminal input is paused while disconnected', () => {
    setup(ownedSession(), [], 'closed')
    expect(screen.getByRole('status').textContent).toMatch(/input is paused/)
  })
})
