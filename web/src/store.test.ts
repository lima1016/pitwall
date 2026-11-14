import { describe, expect, it } from 'vitest'
import type { Session } from './api/types.ts'
import { translate } from './i18n/index.ts'
import { sortSessions, useBoard } from './store.ts'

const s = (id: string, updated_at: string) =>
  ({ id, updated_at, status: 'working' }) as unknown as Session

describe('board store', () => {
  it('upserts and removes sessions from events', () => {
    const { applyEvent } = useBoard.getState()
    applyEvent({ type: 'session.upserted', session: s('a', '1') })
    applyEvent({ type: 'session.upserted', session: { ...s('a', '2'), status: 'idle' } })
    expect(useBoard.getState().sessions.a.status).toBe('idle')
    applyEvent({ type: 'session.removed', session_id: 'a' })
    expect(useBoard.getState().sessions.a).toBeUndefined()
  })

  it('ignores request events without touching sessions', () => {
    const { applyEvent } = useBoard.getState()
    applyEvent({ type: 'session.upserted', session: s('b', '1') })
    const before = useBoard.getState().sessions
    applyEvent({ type: 'request.created', session_id: 'b', request_id: 'r1', tool_name: 'Bash', summary: 'Bash: ls' })
    applyEvent({ type: 'request.resolved', session_id: 'b', request_id: 'r1', resolution: 'timed_out' })
    // 모르는 타입이 와도 죽지 않는다
    applyEvent({ type: 'something.new' } as unknown as Parameters<typeof applyEvent>[0])
    expect(useBoard.getState().sessions).toBe(before)
  })

  it('counts memory.changed events per project without touching sessions', () => {
    const { applyEvent } = useBoard.getState()
    const before = useBoard.getState().sessions
    const rev = (id: string) => useBoard.getState().memoryRevision[id] ?? 0
    const start = rev('p1')
    applyEvent({ type: 'memory.changed', project_id: 'p1', path: 'CLAUDE.md' })
    applyEvent({ type: 'memory.changed', project_id: 'p1', path: '.claude/settings.json' })
    applyEvent({ type: 'memory.changed', project_id: 'p2', path: 'CLAUDE.md' })
    expect(rev('p1')).toBe(start + 2)
    expect(rev('p2')).toBeGreaterThan(0)
    expect(useBoard.getState().sessions).toBe(before)
  })

  it('sorts by most recently updated', () => {
    const sorted = sortSessions([s('old', '2026-01-01'), s('new', '2026-02-01')])
    expect(sorted.map((x) => x.id)).toEqual(['new', 'old'])
  })
})

describe('i18n', () => {
  it('fills variables in both languages', () => {
    expect(translate('en', 'projects.removeConfirm', { name: 'app' })).toContain('"app"')
    expect(translate('ko', 'projects.removeConfirm', { name: 'app' })).toContain('"app"')
  })
})
