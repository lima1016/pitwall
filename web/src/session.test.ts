import { describe, expect, it } from 'vitest'
import type { Session } from './api/types.ts'
import { canStop, countByGroup, findByKey, MAX_PINNED, pinnedSessions, prunePinned, sessionKey } from './session.ts'

describe('countByGroup', () => {
  const s = (status: Session['status']) => ({ id: status, origin: { kind: 'observed' }, status }) as Session
  it('splits sessions into waiting, working and done like the top bar', () => {
    const list = [s('needs_permission'), s('needs_input'), s('working'), s('starting'), s('idle'), s('ended')]
    expect(countByGroup(list)).toEqual({ waiting: 2, working: 2, done: 2 })
  })
  it('does not count failed or stopped sessions', () => {
    expect(countByGroup([s('failed'), s('stopped')])).toEqual({ waiting: 0, working: 0, done: 0 })
  })
  it('is all zero for no sessions', () => {
    expect(countByGroup([])).toEqual({ waiting: 0, working: 0, done: 0 })
  })
})

const observed = (id: string) => ({ id, origin: { kind: 'observed' }, status: 'working' }) as Session
const owned = (id: string, tag: string, status = 'working') =>
  ({ id, origin: { kind: 'owned', tag }, status }) as Session

describe('session keys', () => {
  it('uses the tag for owned sessions and the id for observed ones', () => {
    expect(sessionKey(owned('claude-id', 'tag-1'))).toBe('tag-1')
    expect(sessionKey(observed('obs-1'))).toBe('obs-1')
  })

  it('finds an owned session by tag after its id changed', () => {
    const list = [observed('obs-1'), owned('claude-id', 'tag-1')]
    expect(findByKey(list, 'tag-1')?.id).toBe('claude-id')
    expect(findByKey(list, 'obs-1')?.id).toBe('obs-1')
    expect(findByKey(list, 'nope')).toBeUndefined()
  })

  it('only owned sessions that are still running can be stopped', () => {
    expect(canStop(owned('a', 't'))).toBe(true)
    expect(canStop(owned('a', 't', 'stopped'))).toBe(false)
    expect(canStop(owned('a', 't', 'ended'))).toBe(false)
    expect(canStop(observed('o'))).toBe(false)
  })
})

describe('pinned sessions (split view)', () => {
  it('limits the split view to four panes', () => {
    expect(MAX_PINNED).toBe(4)
  })

  it('resolves pinned keys to live sessions in pin order', () => {
    const list = [observed('a'), owned('claude-id', 'tag-1'), owned('old', 'tag-2', 'ended')]
    expect(pinnedSessions(['tag-1', 'a', 'tag-2', 'gone'], list).map(sessionKey)).toEqual(['tag-1', 'a'])
  })

  it('prunes removed and finished sessions', () => {
    const list = [observed('a'), owned('x', 'tag-2', 'stopped')]
    expect(prunePinned(['a', 'b', 'tag-2'], list, new Set())).toEqual(['a'])
  })

  it('keeps a missing owned session while its id is being replaced', () => {
    expect(prunePinned(['tag-1', 'b'], [], new Set(['tag-1']))).toEqual(['tag-1'])
  })

  it('returns the same array when nothing changes', () => {
    const keys = ['a']
    expect(prunePinned(keys, [observed('a')], new Set())).toBe(keys)
  })
})
