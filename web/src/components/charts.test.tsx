import { cleanup, render, screen, within } from '@testing-library/react'
import { afterEach, describe, expect, it } from 'vitest'
import { BarList, StackedBar } from './charts.tsx'

afterEach(cleanup)

const num = (el: Element, attr: string) => Number(el.getAttribute(attr))

describe('StackedBar', () => {
  const segments = [
    { key: 'a', label: 'Needs you', value: 2, color: 'var(--hot)' },
    { key: 'b', label: 'Working', value: 2, color: 'var(--accent)' },
    { key: 'c', label: 'Done', value: 1, color: 'var(--ok)' },
  ]

  it('draws one rect per segment, side by side, in proportion', () => {
    render(<StackedBar segments={segments} ariaLabel="Session states" />)
    const svg = screen.getByRole('img', { name: 'Session states' })
    const rects = svg.querySelectorAll('rect[data-key]')
    expect(rects).toHaveLength(3)
    expect([...rects].map((r) => num(r, 'width'))).toEqual([40, 40, 20])
    expect([...rects].map((r) => num(r, 'x'))).toEqual([0, 40, 80])
    expect(rects[0].getAttribute('fill')).toBe('var(--hot)')
  })

  it('leaves out empty segments', () => {
    render(<StackedBar segments={[{ ...segments[0], value: 0 }, segments[1]]} ariaLabel="x" />)
    const rects = screen.getByRole('img').querySelectorAll('rect[data-key]')
    expect(rects).toHaveLength(1)
    expect(num(rects[0], 'width')).toBe(100)
    expect(num(rects[0], 'x')).toBe(0)
  })

  it('treats invalid values as zero and draws nothing when the total is zero', () => {
    render(
      <StackedBar
        segments={[
          { key: 'n', label: 'n', value: Number.NaN, color: 'red' },
          { key: 'neg', label: 'neg', value: -3, color: 'blue' },
        ]}
        ariaLabel="empty"
      />,
    )
    expect(screen.getByRole('img', { name: 'empty' }).querySelectorAll('rect[data-key]')).toHaveLength(0)
  })

  it('has a title for hover with label and value', () => {
    render(<StackedBar segments={segments} ariaLabel="x" />)
    expect(screen.getByRole('img').querySelector('rect[data-key="b"] title')?.textContent).toBe('Working: 2')
  })
})

describe('BarList', () => {
  const rows = [
    { key: 'p1', label: 'big-project', value: 10, valueLabel: '$10.00' },
    { key: 'p2', label: 'half', value: 5, valueLabel: '$5.00' },
    { key: 'p3', label: 'none', value: 0, valueLabel: '$0.00' },
  ]

  it('scales bars to the largest value: longest is full width', () => {
    render(<BarList rows={rows} ariaLabel="Cost by project" />)
    const list = screen.getByRole('list', { name: 'Cost by project' })
    const widths = [...list.querySelectorAll('rect[data-bar]')].map((r) => num(r, 'width'))
    expect(widths).toEqual([100, 50, 0])
  })

  it('shows label, bar and value for every row in the given order', () => {
    render(<BarList rows={rows} ariaLabel="Cost by project" />)
    const items = within(screen.getByRole('list')).getAllByRole('listitem')
    expect(items.map((li) => li.textContent)).toEqual(['big-project$10.00', 'half$5.00', 'none$0.00'])
  })

  it('describes each bar for assistive tech', () => {
    render(<BarList rows={rows} ariaLabel="Cost by project" />)
    expect(screen.getByRole('img', { name: 'big-project: $10.00' })).toBeTruthy()
  })

  it('draws faint gridlines behind every bar and puts the value at the bar end', () => {
    render(<BarList rows={rows} ariaLabel="Cost by project" />)
    const items = within(screen.getByRole('list')).getAllByRole('listitem')
    for (const li of items) expect(li.querySelectorAll('line.bar-gridline')).toHaveLength(5)
    const values = items.map((li) => (li.querySelector('.bar-value') as HTMLElement).style.left)
    expect(values).toEqual(['100%', '50%', '0%'])
  })

  it('does not divide by zero when every value is zero', () => {
    render(<BarList rows={rows.map((r) => ({ ...r, value: 0 }))} ariaLabel="x" />)
    const widths = [...screen.getByRole('list').querySelectorAll('rect[data-bar]')].map((r) => num(r, 'width'))
    expect(widths).toEqual([0, 0, 0])
  })

  it('renders nothing for an empty list', () => {
    const { container } = render(<BarList rows={[]} ariaLabel="x" />)
    expect(container.querySelector('ul')).toBeNull()
  })
})
