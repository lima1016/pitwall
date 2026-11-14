import { describe, expect, it } from 'vitest'
import type { Session } from './api/types.ts'
import { canStop, findByKey, sessionKey } from './session.ts'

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
