import { describe, expect, it } from 'vitest'
import { nextKey, shortcutFor } from './shortcuts.ts'

const key = (k: string, over: Partial<KeyboardEventInit> = {}) => new KeyboardEvent('keydown', { key: k, ...over })

describe('nextKey', () => {
  it('starts from the first or last entry when nothing is selected', () => {
    expect(nextKey(['a', 'b', 'c'], null, 1)).toBe('a')
    expect(nextKey(['a', 'b', 'c'], null, -1)).toBe('c')
    expect(nextKey(['a', 'b', 'c'], 'gone', 1)).toBe('a')
  })

  it('moves and wraps around', () => {
    expect(nextKey(['a', 'b', 'c'], 'a', 1)).toBe('b')
    expect(nextKey(['a', 'b', 'c'], 'c', 1)).toBe('a')
    expect(nextKey(['a', 'b', 'c'], 'a', -1)).toBe('c')
  })

  it('returns null when nobody is waiting', () => {
    expect(nextKey([], 'a', 1)).toBeNull()
  })
})

describe('shortcutFor', () => {
  it('maps j/k/a/d', () => {
    expect(shortcutFor(key('j'))).toBe('next')
    expect(shortcutFor(key('k'))).toBe('prev')
    expect(shortcutFor(key('a'))).toBe('allow')
    expect(shortcutFor(key('d'))).toBe('deny')
    expect(shortcutFor(key('x'))).toBeNull()
  })

  it('works with the Korean keyboard layout', () => {
    expect(shortcutFor(key('ㅓ'))).toBe('next')
    expect(shortcutFor(key('ㅏ'))).toBe('prev')
    expect(shortcutFor(key('ㅁ'))).toBe('allow')
    expect(shortcutFor(key('ㅇ'))).toBe('deny')
    expect(shortcutFor(key('Process', { code: 'KeyA' }))).toBe('allow')
  })

  it('ignores modifiers, Enter, repeats and composition', () => {
    expect(shortcutFor(key('a', { ctrlKey: true }))).toBeNull()
    expect(shortcutFor(key('a', { metaKey: true }))).toBeNull()
    expect(shortcutFor(key('a', { altKey: true }))).toBeNull()
    expect(shortcutFor(key('A', { shiftKey: true }))).toBeNull()
    expect(shortcutFor(key('Enter'))).toBeNull()
    expect(shortcutFor(key('a', { repeat: true }))).toBeNull()
    expect(shortcutFor(key('a', { isComposing: true }))).toBeNull()
  })

  it('ignores keys typed into text fields and the terminal', () => {
    for (const tag of ['input', 'textarea', 'select']) {
      const el = document.createElement(tag)
      document.body.append(el)
      const e = key('a', { bubbles: true })
      Object.defineProperty(e, 'target', { value: el })
      expect(shortcutFor(e), tag).toBeNull()
      el.remove()
    }
    const editable = document.createElement('div')
    editable.contentEditable = 'true'
    const e = key('a')
    Object.defineProperty(e, 'target', { value: editable })
    expect(shortcutFor(e)).toBeNull()
  })

  it('maps Alt+Right / Alt+Left to tab moves, and nothing else with Alt', () => {
    expect(shortcutFor(key('ArrowRight', { altKey: true }))).toBe('tabNext')
    expect(shortcutFor(key('ArrowLeft', { altKey: true }))).toBe('tabPrev')
    expect(shortcutFor(key('ArrowRight'))).toBeNull()
    expect(shortcutFor(key('ArrowRight', { altKey: true, ctrlKey: true }))).toBeNull()
    expect(shortcutFor(key('ArrowRight', { altKey: true, shiftKey: true }))).toBeNull()
    expect(shortcutFor(key('ArrowRight', { altKey: true, metaKey: true }))).toBeNull()
    expect(shortcutFor(key('ArrowRight', { altKey: true, isComposing: true }))).toBeNull()
    expect(shortcutFor(key('ArrowUp', { altKey: true }))).toBeNull()
  })

  it('ignores Alt+arrows typed into the terminal and text fields', () => {
    for (const tag of ['input', 'textarea']) {
      const e = key('ArrowRight', { altKey: true })
      Object.defineProperty(e, 'target', { value: document.createElement(tag) })
      expect(shortcutFor(e), tag).toBeNull()
    }
  })

  it('still works when a button has focus', () => {
    const e = key('a')
    Object.defineProperty(e, 'target', { value: document.createElement('button') })
    expect(shortcutFor(e)).toBe('allow')
  })
})
