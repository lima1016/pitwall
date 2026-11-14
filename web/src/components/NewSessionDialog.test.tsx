import { cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { HttpError } from '../api/client.ts'
import type { ProjectSummary, Session } from '../api/types.ts'
import { useLang } from '../i18n/index.ts'
import { NewSessionDialog } from './NewSessionDialog.tsx'

afterEach(cleanup)
beforeEach(() => useLang.getState().setLang('en'))

const projects: ProjectSummary[] = [
  { id: 'p1', name: 'app', path: 'C:/work/app', session_count: 0, waiting_count: 0 },
  { id: 'p2', name: 'api', path: 'C:/work/api', session_count: 0, waiting_count: 0 },
]
const created = { id: 'tag-1', origin: { kind: 'owned', tag: 'tag-1' } } as Session

function setup(over: Partial<Parameters<typeof NewSessionDialog>[0]> = {}) {
  const props = {
    projects,
    defaultProjectId: undefined as string | undefined,
    onClose: vi.fn(),
    onCreated: vi.fn(),
    create: vi.fn(() => Promise.resolve(created)),
    ...over,
  }
  render(<NewSessionDialog {...props} />)
  return props
}

const preview = () => screen.getByTestId('command-preview').textContent

describe('NewSessionDialog', () => {
  it('asks to add a project first when there are none', () => {
    setup({ projects: [] })
    expect(screen.getByText(/Add a project folder first/)).toBeTruthy()
    expect((screen.getByRole('button', { name: 'Start session' }) as HTMLButtonElement).disabled).toBe(true)
  })

  it('starts with a new worktree and previews the git and claude commands', () => {
    setup()
    expect(screen.getByRole('dialog', { name: 'New session' })).toBeTruthy()
    fireEvent.change(screen.getByLabelText('Branch'), { target: { value: 'feat/login' } })
    fireEvent.change(screen.getByLabelText('First prompt (optional)'), { target: { value: 'fix login' } })
    expect(preview()).toBe(
      'git -C "C:/work/app" worktree add "C:/work/app-login" -b feat/login\ncd "C:/work/app-login"\nclaude "fix login"',
    )
  })

  it('switches fields with the location', () => {
    setup({ defaultProjectId: 'p2' })
    fireEvent.click(screen.getByLabelText('Existing worktree'))
    expect(screen.queryByLabelText('Branch')).toBeNull()
    fireEvent.change(screen.getByLabelText('Worktree path'), { target: { value: 'C:/work/api-x' } })
    expect(preview()).toBe('cd "C:/work/api-x"\nclaude')

    fireEvent.click(screen.getByLabelText('Main folder'))
    expect(screen.queryByLabelText('Worktree path')).toBeNull()
    expect(screen.getByText(/other sessions in the main folder/)).toBeTruthy()
    expect(preview()).toBe('cd "C:/work/api"\nclaude')
  })

  it('shows a validation error and does not submit', () => {
    const p = setup()
    fireEvent.change(screen.getByLabelText('Branch'), { target: { value: 'feat login' } })
    fireEvent.click(screen.getByRole('button', { name: 'Start session' }))
    expect(screen.getByRole('alert').textContent).toBe('Branch names cannot contain spaces.')
    expect(p.create).not.toHaveBeenCalled()
  })

  it('submits the request and hands back the new session', async () => {
    const p = setup()
    fireEvent.change(screen.getByLabelText('Project'), { target: { value: 'p2' } })
    fireEvent.change(screen.getByLabelText('Branch'), { target: { value: 'feat/x' } })
    fireEvent.click(screen.getByRole('button', { name: 'Start session' }))
    await vi.waitFor(() => expect(p.onCreated).toHaveBeenCalledWith(created))
    expect(p.create).toHaveBeenCalledWith({ project_id: 'p2', location: 'new_worktree', branch: 'feat/x' })
  })

  it('shows the server error and stays open', async () => {
    const p = setup({
      create: vi.fn(() => Promise.reject(new HttpError(422, "fatal: a branch named 'x' already exists"))),
    })
    fireEvent.change(screen.getByLabelText('Branch'), { target: { value: 'x' } })
    fireEvent.click(screen.getByRole('button', { name: 'Start session' }))
    expect((await screen.findByRole('alert')).textContent).toBe(
      "Could not start the session: fatal: a branch named 'x' already exists",
    )
    expect(p.onCreated).not.toHaveBeenCalled()
    expect(p.onClose).not.toHaveBeenCalled()
  })

  describe('default branch name', () => {
    const now = () => new Date(2026, 10, 14, 9, 5, 7)
    const branch = () => (screen.getByLabelText('Branch') as HTMLInputElement).value

    it('fills a timestamp branch when the dialog opens', () => {
      setup({ now })
      expect(branch()).toBe('session-20261114-090507')
      expect(preview()).toContain('-b session-20261114-090507')
    })

    it('can be edited and is submitted as typed', async () => {
      const p = setup({ now })
      fireEvent.change(screen.getByLabelText('Branch'), { target: { value: 'feat/mine' } })
      fireEvent.click(screen.getByRole('button', { name: 'Start session' }))
      await vi.waitFor(() => expect(p.create).toHaveBeenCalled())
      expect(p.create).toHaveBeenCalledWith({ project_id: 'p1', location: 'new_worktree', branch: 'feat/mine' })
    })

    it('submits the default branch without typing', async () => {
      const p = setup({ now })
      fireEvent.click(screen.getByRole('button', { name: 'Start session' }))
      await vi.waitFor(() => expect(p.create).toHaveBeenCalled())
      expect(p.create).toHaveBeenCalledWith({
        project_id: 'p1',
        location: 'new_worktree',
        branch: 'session-20261114-090507',
      })
    })

    it('refills an emptied branch when new worktree is chosen again, but keeps a typed one', () => {
      let tick = 0
      setup({ now: () => new Date(2026, 10, 14, 9, 5, tick++) })
      fireEvent.change(screen.getByLabelText('Branch'), { target: { value: '' } })
      fireEvent.click(screen.getByLabelText('Main folder'))
      fireEvent.click(screen.getByLabelText('New worktree'))
      expect(branch()).toMatch(/^session-20261114-0905\d\d$/)

      fireEvent.change(screen.getByLabelText('Branch'), { target: { value: 'feat/keep' } })
      fireEvent.click(screen.getByLabelText('Existing worktree'))
      fireEvent.click(screen.getByLabelText('New worktree'))
      expect(branch()).toBe('feat/keep')
    })

    it('still rejects an emptied branch on submit', () => {
      const p = setup({ now })
      fireEvent.change(screen.getByLabelText('Branch'), { target: { value: '  ' } })
      fireEvent.click(screen.getByRole('button', { name: 'Start session' }))
      expect(screen.getByRole('alert').textContent).toBe('Enter a branch name.')
      expect(p.create).not.toHaveBeenCalled()
    })
  })

  it('closes with Cancel or Escape', () => {
    const p = setup()
    fireEvent.click(screen.getByRole('button', { name: 'Cancel' }))
    fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })
    expect(p.onClose).toHaveBeenCalledTimes(2)
  })
})
