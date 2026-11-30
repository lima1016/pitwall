import { cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { Session, Status } from '../api/types.ts'
import { useLang } from '../i18n/index.ts'
import { SessionCard } from './SessionCard.tsx'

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
    current_activity: 'Bash: npm test',
    last_prompt: 'fix the tests',
    pending: null,
    stale: false,
    started_at: '2026-11-10T00:00:00Z',
    updated_at: '2026-11-10T00:00:00Z',
    ...over,
  }
}

const LABELS: Record<Status, string> = {
  starting: 'Starting',
  working: 'Working',
  needs_permission: 'Needs permission',
  needs_input: 'Needs input',
  idle: 'Idle',
  ended: 'Ended',
  failed: 'Failed',
  stopped: 'Stopped',
}

describe('SessionCard', () => {
  it('shows a text label for every status, not only a color', () => {
    for (const [status, label] of Object.entries(LABELS)) {
      render(<SessionCard session={session({ status: status as Status })} projectName="app" />)
      expect(screen.getByText(label), status).toBeTruthy()
      cleanup()
    }
  })

  it('shows name, project, branch, activity and last prompt', () => {
    render(<SessionCard session={session()} projectName="app" />)
    expect(screen.getByText('app · abcdef12')).toBeTruthy()
    expect(screen.getByText('main')).toBeTruthy()
    expect(screen.getByText('Bash: npm test')).toBeTruthy()
    expect(screen.getByText(/fix the tests/)).toBeTruthy()
  })

  it('shows the permission summary and points to the IDE terminal when the board cannot answer', () => {
    const s = session({
      status: 'needs_permission',
      pending: { kind: 'permission', request_id: null, tool_name: 'Bash', summary: 'Bash: rm -rf node_modules' },
    })
    render(<SessionCard session={s} projectName="app" />)
    expect(screen.getByText('Bash: rm -rf node_modules')).toBeTruthy()
    expect(screen.getByText(/Answer in your IDE terminal/)).toBeTruthy()
    expect(screen.queryByRole('button', { name: /allow/i })).toBeNull()
  })

  const answerable = (over: Partial<Session> = {}) =>
    session({
      status: 'needs_permission',
      pending: { kind: 'permission', request_id: 'req-1', tool_name: 'Bash', summary: 'Bash: npm install' },
      ...over,
    })

  it('offers allow and deny when the board can answer the request', () => {
    const onAnswer = vi.fn()
    const s = answerable()
    render(<SessionCard session={s} projectName="app" onAnswer={onAnswer} />)
    expect(screen.getByText('Bash: npm install')).toBeTruthy()
    expect(screen.queryByText(/Answer in your IDE terminal/)).toBeNull()
    fireEvent.click(screen.getByRole('button', { name: 'Allow' }))
    expect(onAnswer).toHaveBeenCalledWith(s, 'allow', undefined)
  })

  it('disables the answer buttons while answering', () => {
    render(<SessionCard session={answerable()} projectName="app" onAnswer={vi.fn()} answering />)
    expect((screen.getByRole('button', { name: 'Allow' }) as HTMLButtonElement).disabled).toBe(true)
  })

  it('does not offer buttons unless the status is needs_permission', () => {
    render(<SessionCard session={answerable({ status: 'working' })} projectName="app" onAnswer={vi.fn()} />)
    expect(screen.queryByRole('button', { name: 'Allow' })).toBeNull()
  })

  it('marks the keyboard-selected card', () => {
    const { container } = render(<SessionCard session={answerable()} projectName="app" selected />)
    expect(container.querySelector('.card-selected')).toBeTruthy()
  })

  it('shows the question for needs_input', () => {
    const s = session({ status: 'needs_input', pending: { kind: 'input', message: 'Which DB?' } })
    render(<SessionCard session={s} projectName="app" />)
    expect(screen.getByText('Which DB?')).toBeTruthy()
  })

  it('offers to register the folder for unclassified sessions', () => {
    const onRegister = vi.fn()
    render(<SessionCard session={session({ project_id: null })} projectName={null} onRegister={onRegister} />)
    expect(screen.getByText('Unclassified')).toBeTruthy()
    fireEvent.click(screen.getByRole('button', { name: 'Register this folder as a project' }))
    expect(onRegister).toHaveBeenCalledWith('C:/work/app')
  })

  it('marks stale sessions', () => {
    render(<SessionCard session={session({ stale: true })} projectName="app" />)
    expect(screen.getByText(/No updates for 30\+ min/)).toBeTruthy()
  })

  it('opens the large view from the title', () => {
    const onOpen = vi.fn()
    render(<SessionCard session={session()} projectName="app" onOpen={onOpen} />)
    fireEvent.click(screen.getByRole('button', { name: 'app · abcdef12' }))
    expect(onOpen).toHaveBeenCalled()
  })

  it('opens the large view once when the title is clicked (no double fire from the card)', () => {
    const onOpen = vi.fn()
    render(<SessionCard session={session()} projectName="app" onOpen={onOpen} />)
    fireEvent.click(screen.getByRole('button', { name: 'app · abcdef12' }))
    expect(onOpen).toHaveBeenCalledTimes(1)
  })

  it('opens the large view when an empty part of the card is clicked', () => {
    const onOpen = vi.fn()
    render(<SessionCard session={session()} projectName="app" onOpen={onOpen} />)
    fireEvent.click(screen.getByText('Bash: npm test'))
    expect(onOpen).toHaveBeenCalledTimes(1)
  })

  it('does not open the large view when a button or link inside the card is clicked', () => {
    const onOpen = vi.fn()
    const onAnswer = vi.fn()
    const onRegister = vi.fn()
    const onStop = vi.fn()
    const owned = session({
      project_id: null,
      origin: { kind: 'owned', tag: 'tag-1' },
      status: 'needs_permission',
      pending: { kind: 'permission', request_id: 'req-1', tool_name: 'Bash', summary: 'Bash: npm install' },
    })
    render(
      <SessionCard
        session={owned}
        projectName={null}
        onOpen={onOpen}
        onAnswer={onAnswer}
        onRegister={onRegister}
        onStop={onStop}
      />,
    )
    fireEvent.click(screen.getByRole('button', { name: 'Allow' }))
    fireEvent.click(screen.getByRole('button', { name: 'Register this folder as a project' }))
    fireEvent.click(screen.getByRole('button', { name: 'Stop session' }))
    expect(onAnswer).toHaveBeenCalled()
    expect(onRegister).toHaveBeenCalled()
    expect(onStop).toHaveBeenCalled()
    expect(onOpen).not.toHaveBeenCalled()
  })

  it('does not open the large view when dismissing a finished card', () => {
    const onOpen = vi.fn()
    const onDismiss = vi.fn()
    render(
      <SessionCard session={session({ status: 'ended' })} projectName="app" onOpen={onOpen} onDismiss={onDismiss} />,
    )
    fireEvent.click(screen.getByRole('button', { name: /^Remove from board/ }))
    expect(onDismiss).toHaveBeenCalled()
    expect(onOpen).not.toHaveBeenCalled()
  })

  it('offers a stop button only for running owned sessions', () => {
    const onStop = vi.fn()
    const owned = session({ origin: { kind: 'owned', tag: 'tag-1' } })
    render(<SessionCard session={owned} projectName="app" onStop={onStop} />)
    expect(screen.getByText('Started by pitwall')).toBeTruthy()
    fireEvent.click(screen.getByRole('button', { name: 'Stop session' }))
    expect(onStop).toHaveBeenCalledWith(owned)
    cleanup()

    render(<SessionCard session={session()} projectName="app" onStop={onStop} />)
    expect(screen.queryByRole('button', { name: 'Stop session' })).toBeNull()
    cleanup()

    render(<SessionCard session={{ ...owned, status: 'stopped' }} projectName="app" onStop={onStop} />)
    expect(screen.queryByRole('button', { name: 'Stop session' })).toBeNull()
  })

  it('disables the stop button while stopping', () => {
    const owned = session({ origin: { kind: 'owned', tag: 'tag-1' } })
    render(<SessionCard session={owned} projectName="app" onStop={vi.fn()} stopping />)
    expect((screen.getByRole('button', { name: 'Stopping…' }) as HTMLButtonElement).disabled).toBe(true)
  })

  it('points owned sessions waiting for input to the terminal, not the IDE', () => {
    const owned = session({
      origin: { kind: 'owned', tag: 'tag-1' },
      status: 'needs_input',
      pending: { kind: 'input', message: 'Which DB?' },
    })
    render(<SessionCard session={owned} projectName="app" />)
    expect(screen.getByText(/answer in its terminal/)).toBeTruthy()
    expect(screen.queryByText(/Answer in your IDE terminal/)).toBeNull()
  })

  it('renders in Korean', () => {
    useLang.getState().setLang('ko')
    render(<SessionCard session={session({ status: 'needs_input', pending: { kind: 'input', message: 'q' } })} projectName="app" />)
    expect(screen.getByText('입력 대기')).toBeTruthy()
    expect(screen.getByText('IDE 터미널에서 답하세요.')).toBeTruthy()
  })

  it('offers a dismiss button only for ended, failed or stopped sessions', () => {
    const onDismiss = vi.fn()
    const live: Status[] = ['starting', 'working', 'needs_permission', 'needs_input', 'idle']
    for (const status of live) {
      render(<SessionCard session={session({ status })} projectName="app" onDismiss={onDismiss} />)
      expect(screen.queryByRole('button', { name: /Remove from board/ }), status).toBeNull()
      cleanup()
    }
    for (const status of ['ended', 'failed', 'stopped'] as Status[]) {
      const s = session({ status })
      render(<SessionCard session={s} projectName="app" onDismiss={onDismiss} />)
      fireEvent.click(screen.getByRole('button', { name: 'Remove from board: app · abcdef12' }))
      expect(onDismiss).toHaveBeenLastCalledWith(s)
      cleanup()
    }
    expect(onDismiss).toHaveBeenCalledTimes(3)
  })

  it('disables the dismiss button while removing', () => {
    render(<SessionCard session={session({ status: 'ended' })} projectName="app" onDismiss={vi.fn()} dismissing />)
    expect((screen.getByRole('button', { name: /Remove from board/ }) as HTMLButtonElement).disabled).toBe(true)
  })

  describe('pin to split view', () => {
    it('toggles the pin without opening the large view', () => {
      const onOpen = vi.fn()
      const onTogglePin = vi.fn()
      render(<SessionCard session={session()} projectName="app" onOpen={onOpen} onTogglePin={onTogglePin} />)
      const pin = screen.getByRole('button', { name: 'Add to split view: app · abcdef12' })
      expect(pin.getAttribute('aria-pressed')).toBe('false')
      fireEvent.click(pin)
      expect(onTogglePin).toHaveBeenCalledTimes(1)
      expect(onOpen).not.toHaveBeenCalled()
    })

    it('shows the pressed state and stays usable at the limit when already pinned', () => {
      render(<SessionCard session={session()} projectName="app" onTogglePin={vi.fn()} pinned pinFull />)
      const pin = screen.getByRole('button', { name: /Add to split view/ }) as HTMLButtonElement
      expect(pin.getAttribute('aria-pressed')).toBe('true')
      expect(pin.disabled).toBe(false)
    })

    it('is disabled with a reason when the split view is full', () => {
      render(<SessionCard session={session()} projectName="app" onTogglePin={vi.fn()} pinFull />)
      const pin = screen.getByRole('button', { name: /Add to split view/ }) as HTMLButtonElement
      expect(pin.disabled).toBe(true)
      expect(pin.title).toMatch(/up to 4 sessions/)
    })

    it('is hidden without a handler and on finished sessions', () => {
      render(<SessionCard session={session()} projectName="app" />)
      expect(screen.queryByRole('button', { name: /Add to split view/ })).toBeNull()
      cleanup()
      render(<SessionCard session={session({ status: 'ended' })} projectName="app" onTogglePin={vi.fn()} />)
      expect(screen.queryByRole('button', { name: /Add to split view/ })).toBeNull()
    })
  })
})
