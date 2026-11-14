import { describe, expect, it } from 'vitest'
import { formatTokens, formatUsd } from './format.ts'

describe('formatUsd', () => {
  it('uses two decimals', () => {
    expect(formatUsd(0)).toBe('$0.00')
    expect(formatUsd(1.5)).toBe('$1.50')
    expect(formatUsd(0.004)).toBe('$0.00')
    expect(formatUsd(12.345)).toBe('$12.35')
  })
  it('groups thousands', () => {
    expect(formatUsd(1234.5)).toBe('$1,234.50')
  })
})

describe('formatTokens', () => {
  it('groups thousands with commas', () => {
    expect(formatTokens(0)).toBe('0')
    expect(formatTokens(999)).toBe('999')
    expect(formatTokens(1234567)).toBe('1,234,567')
  })
})
