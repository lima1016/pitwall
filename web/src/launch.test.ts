import { describe, expect, it } from 'vitest'
import { commandPreview, defaultBranch, emptyForm, toRequest, validate, worktreeDir, type LaunchForm } from './launch.ts'

const form = (over: Partial<LaunchForm> = {}): LaunchForm => ({ ...emptyForm('p1'), ...over })

describe('defaultBranch', () => {
  it('builds session-YYYYMMDD-HHMMSS from local time with zero padding', () => {
    expect(defaultBranch(new Date(2026, 0, 5, 7, 8, 9))).toBe('session-20260105-070809')
    expect(defaultBranch(new Date(2026, 10, 14, 23, 59, 30))).toBe('session-20261114-235930')
  })

  it('passes the client-side branch checks', () => {
    expect(validate(form({ branch: defaultBranch(new Date()) }))).toBeNull()
  })
})

describe('worktreeDir', () => {
  it('puts <project>-<last branch segment> next to the project, like the server', () => {
    expect(worktreeDir('C:/work/app', 'feat/login')).toBe('C:/work/app-login')
    expect(worktreeDir('/home/me/app/', 'fix')).toBe('/home/me/app-fix')
    expect(worktreeDir('C:\\work\\app', 'feat/login')).toBe('C:\\work\\app-login')
  })
})

describe('validate', () => {
  it('requires a branch without spaces for a new worktree', () => {
    expect(validate(form({ location: 'new_worktree', branch: '  ' }))).toBe('new.branchRequired')
    expect(validate(form({ location: 'new_worktree', branch: 'feat login' }))).toBe('new.branchSpaces')
    expect(validate(form({ location: 'new_worktree', branch: 'feat/login' }))).toBeNull()
  })

  it('requires a worktree path for an existing worktree', () => {
    expect(validate(form({ location: 'existing_worktree' }))).toBe('new.worktreeRequired')
    expect(validate(form({ location: 'existing_worktree', worktree: 'C:/work/app-x' }))).toBeNull()
  })

  it('needs nothing else for the main folder', () => {
    expect(validate(form({ location: 'main_folder' }))).toBeNull()
  })
})

describe('toRequest', () => {
  it('sends only the fields for the chosen location, trimmed', () => {
    expect(toRequest(form({ location: 'new_worktree', branch: ' feat/x ', worktree: 'ignored', prompt: '  ' }))).toEqual({
      project_id: 'p1',
      location: 'new_worktree',
      branch: 'feat/x',
    })
    expect(toRequest(form({ location: 'existing_worktree', worktree: ' C:/w ', prompt: ' go ' }))).toEqual({
      project_id: 'p1',
      location: 'existing_worktree',
      worktree: 'C:/w',
      prompt: 'go',
    })
    expect(toRequest(form({ location: 'main_folder', branch: 'x' }))).toEqual({
      project_id: 'p1',
      location: 'main_folder',
    })
  })
})

describe('commandPreview', () => {
  it('shows worktree creation, folder and claude with the prompt', () => {
    expect(commandPreview('C:/work/app', form({ location: 'new_worktree', branch: 'feat/login', prompt: 'fix "it"' }))).toBe(
      [
        'git -C "C:/work/app" worktree add "C:/work/app-login" -b feat/login',
        'cd "C:/work/app-login"',
        'claude "fix \\"it\\""',
      ].join('\n'),
    )
  })

  it('runs plain claude in an existing worktree or the main folder', () => {
    expect(commandPreview('C:/work/app', form({ location: 'existing_worktree', worktree: 'C:/work/app-x' }))).toBe(
      'cd "C:/work/app-x"\nclaude',
    )
    expect(commandPreview('C:/work/app', form({ location: 'main_folder' }))).toBe('cd "C:/work/app"\nclaude')
  })

  it('uses placeholders until the branch or path is filled in', () => {
    expect(commandPreview('C:/work/app', form({ location: 'new_worktree' }))).toContain('-b <branch>')
    expect(commandPreview('C:/work/app', form({ location: 'existing_worktree' }))).toBe('cd "<worktree>"\nclaude')
  })
})
