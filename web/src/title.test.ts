import { cleanup, renderHook } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it } from 'vitest'
import { badgeTitle, useTitleBadge } from './title.ts'

beforeEach(() => {
  document.title = 'pitwall'
})
afterEach(cleanup)

describe('badgeTitle', () => {
  it('prefixes the waiting count and leaves the title alone at zero', () => {
    expect(badgeTitle('pitwall', 2)).toBe('(2) pitwall')
    expect(badgeTitle('pitwall', 0)).toBe('pitwall')
  })
})

describe('useTitleBadge', () => {
  it('updates document.title as the count changes and restores it on unmount', () => {
    const { rerender, unmount } = renderHook(({ n }) => useTitleBadge(n), { initialProps: { n: 0 } })
    expect(document.title).toBe('pitwall')
    rerender({ n: 3 })
    expect(document.title).toBe('(3) pitwall')
    rerender({ n: 1 })
    expect(document.title).toBe('(1) pitwall')
    rerender({ n: 0 })
    expect(document.title).toBe('pitwall')
    rerender({ n: 2 })
    unmount()
    expect(document.title).toBe('pitwall')
  })
})
