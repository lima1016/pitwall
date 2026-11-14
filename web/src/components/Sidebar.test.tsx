import { act, cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { ProjectSummary } from '../api/types.ts'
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
    onQuickStart: vi.fn(onQuickStart),
    error: null,
  }
  render(<Sidebar {...props} />)
  return props
}

const quickButton = (name: string) =>
  screen.getByRole('button', { name: `Start Claude in ${name} now` }) as HTMLButtonElement

describe('Sidebar', () => {
  it('opens a new session for the project from its row', () => {
    const p = setup()
    fireEvent.click(screen.getByRole('button', { name: 'New session in api' }))
    expect(p.onNewSession).toHaveBeenCalledWith('p2')
    // 줄 선택(필터)은 바뀌지 않는다
    expect(p.onFilter).not.toHaveBeenCalled()
  })

  it('has no new session shortcut on the "all" row', () => {
    setup()
    expect(screen.getAllByRole('button', { name: /^New session in/ })).toHaveLength(2)
    expect(screen.getAllByRole('button', { name: /^Start Claude in/ })).toHaveLength(2)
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
