import { cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { HttpError } from '../api/client.ts'
import type { GitSummary } from '../api/types.ts'
import { useLang } from '../i18n/index.ts'
import { GitPanel } from './GitPanel.tsx'

afterEach(cleanup)
beforeEach(() => useLang.getState().setLang('en'))

const summary = (over: Partial<GitSummary> = {}): GitSummary => ({
  branch: 'main',
  worktrees: [
    { path: 'C:/work/app', head: 'aaa', branch: 'main', detached: false, bare: false },
    { path: 'C:/work/app-login', head: 'bbb', branch: null, detached: true, bare: false },
  ],
  changed_files: 3,
  recent_commits: Array.from({ length: 10 }, (_, i) => ({
    hash: `hash${i}`,
    short_hash: `abc${i}`,
    author: 'kim',
    date: '2026-11-14T09:00:00+09:00',
    subject: `commit ${i}`,
  })),
  ...over,
})

describe('GitPanel', () => {
  it('shows branch, changed files, worktrees and recent commits', async () => {
    const load = vi.fn(() => Promise.resolve(summary()))
    render(<GitPanel projectId="p1" load={load} />)
    expect(await screen.findByText('commit 0')).toBeTruthy()
    expect(load).toHaveBeenCalledWith('p1')
    expect(screen.getByTestId('git-branch').textContent).toBe('main')
    expect(screen.getByTestId('git-changed').textContent).toBe('3')

    const worktrees = within(screen.getByRole('list', { name: 'Worktrees' })).getAllByRole('listitem')
    expect(worktrees).toHaveLength(2)
    expect(worktrees[0].textContent).toContain('C:/work/app')
    expect(worktrees[1].textContent).toContain('detached')

    const commits = within(screen.getByRole('list', { name: 'Recent commits' })).getAllByRole('listitem')
    expect(commits).toHaveLength(10)
    expect(commits[0].textContent).toContain('abc0')
    expect(commits[0].textContent).toContain('kim')
  })

  it('marks a detached HEAD and an empty history', async () => {
    render(<GitPanel projectId="p1" load={() => Promise.resolve(summary({ branch: null, recent_commits: [] }))} />)
    expect((await screen.findByTestId('git-branch')).textContent).toBe('detached HEAD')
    expect(screen.getByText('No commits yet.')).toBeTruthy()
  })

  it('shows the git error as is', async () => {
    const load = () => Promise.reject(new HttpError(422, 'fatal: not a git repository'))
    render(<GitPanel projectId="p1" load={load} />)
    expect((await screen.findByRole('alert')).textContent).toContain('fatal: not a git repository')
  })

  it('reloads on refresh and when the project changes', async () => {
    const load = vi.fn(() => Promise.resolve(summary()))
    const { rerender } = render(<GitPanel projectId="p1" load={load} />)
    await screen.findByText('commit 0')
    fireEvent.click(screen.getByRole('button', { name: 'Refresh' }))
    await vi.waitFor(() => expect(load).toHaveBeenCalledTimes(2))
    rerender(<GitPanel projectId="p2" load={load} />)
    await vi.waitFor(() => expect(load).toHaveBeenLastCalledWith('p2'))
  })
})
