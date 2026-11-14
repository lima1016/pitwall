import { cleanup, fireEvent, render, screen } from '@testing-library/react'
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

function setup() {
  const props = {
    projects,
    sessions: [],
    filter: 'all',
    onFilter: vi.fn(),
    onAdd: vi.fn(() => Promise.resolve()),
    onRemove: vi.fn(),
    onNewSession: vi.fn(),
    error: null,
  }
  render(<Sidebar {...props} />)
  return props
}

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
  })
})
