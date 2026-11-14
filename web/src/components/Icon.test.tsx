import { cleanup, render, screen } from '@testing-library/react'
import { afterEach, describe, expect, it } from 'vitest'
import { EmptyState } from './EmptyState.tsx'
import { Icon, type IconName } from './Icon.tsx'

afterEach(cleanup)

const REQUIRED: IconName[] = [
  'play',
  'more-horizontal',
  'x',
  'plus',
  'folder',
  'chevron-down',
  'git-branch',
  'file-text',
  'layout-dashboard',
  'columns',
  'check-circle',
  'clock',
  'alert-circle',
]

describe('Icon', () => {
  it.each(REQUIRED)('draws %s as a stroke svg that inherits the text color', (name) => {
    const { container } = render(<Icon name={name} />)
    const svg = container.querySelector('svg')!
    expect(svg.getAttribute('stroke')).toBe('currentColor')
    expect(svg.getAttribute('fill')).toBe('none')
    expect(svg.getAttribute('aria-hidden')).toBe('true')
    expect(svg.children.length).toBeGreaterThan(0)
  })

  it('takes a size', () => {
    const { container } = render(<Icon name="play" size={20} />)
    expect(container.querySelector('svg')!.getAttribute('width')).toBe('20')
  })
})

describe('EmptyState', () => {
  it('shows title, description and action', () => {
    render(<EmptyState icon="inbox" title="Nothing here" description="Add one." action={<button>Go</button>} />)
    expect(screen.getByText('Nothing here')).toBeTruthy()
    expect(screen.getByText('Add one.')).toBeTruthy()
    expect(screen.getByRole('button', { name: 'Go' })).toBeTruthy()
  })

  it('leaves out the optional parts', () => {
    const { container } = render(<EmptyState icon="inbox" title="Only title" />)
    expect(container.querySelector('.empty-desc')).toBeNull()
    expect(container.querySelector('.empty-action')).toBeNull()
  })
})
