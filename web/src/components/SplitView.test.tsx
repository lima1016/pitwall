import { cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { Session } from '../api/types.ts'
import { useLang } from '../i18n/index.ts'
import { SplitView } from './SplitView.tsx'

// 실제 xterm.js는 jsdom에서 그릴 수 없다. 어떤 tag로 몇 개 열렸는지만 본다.
vi.mock('./Terminal.tsx', () => ({
  Terminal: (p: { tag: string; readOnly?: boolean }) => (
    <div data-testid="terminal" data-tag={p.tag} data-readonly={String(Boolean(p.readOnly))} />
  ),
}))

afterEach(cleanup)
beforeEach(() => useLang.getState().setLang('en'))

function observed(id: string, over: Partial<Session> = {}): Session {
  return {
    id,
    project_id: 'p1',
    workspace: `C:/work/${id}`,
    branch: 'main',
    origin: { kind: 'observed' },
    status: 'working',
    current_activity: null,
    last_prompt: null,
    pending: null,
    stale: false,
    started_at: '2026-11-10T00:00:00Z',
    updated_at: '2026-11-10T00:00:00Z',
    ...over,
  }
}
const owned = (tag: string, over: Partial<Session> = {}) =>
  observed(`id-${tag}`, { workspace: `C:/work/${tag}`, origin: { kind: 'owned', tag }, ...over })

function setup(panes: Session[], others: Session[] = [], over: Record<string, unknown> = {}) {
  const props = {
    panes,
    others,
    connection: 'open' as const,
    stopping: new Set<string>(),
    isAnswering: () => false,
    onUnpin: vi.fn(),
    onPin: vi.fn(),
    onStop: vi.fn(),
    onAnswer: vi.fn(),
    ...over,
  }
  const view = render(<SplitView {...props} />)
  return { ...props, ...view }
}

const grid = () => screen.getByRole('region', { name: 'Split view' }).querySelector('.split-grid') as HTMLElement
const panes = () => Array.from(grid().querySelectorAll('article'))

describe('SplitView', () => {
  it('mounts one independent terminal per owned pane, keyed by tag', () => {
    setup([owned('t1'), owned('t2')])
    expect(screen.getAllByTestId('terminal').map((el) => el.dataset.tag)).toEqual(['t1', 't2'])
  })

  it.each([1, 2, 3, 4])('lays out %i pane(s) as a grid with data-count', (n) => {
    setup(Array.from({ length: n }, (_, i) => owned(`t${i}`)))
    expect(grid().dataset.count).toBe(String(n))
    expect(panes()).toHaveLength(n)
  })

  it('shows name, status badge, unpin and stop in each pane header', () => {
    const p = setup([owned('t1', { status: 'needs_input' })])
    const pane = within(panes()[0])
    expect(pane.getByRole('heading', { name: /t1/ })).toBeTruthy()
    expect(pane.getByText('Needs input')).toBeTruthy()
    fireEvent.click(pane.getByRole('button', { name: /Remove from split view/ }))
    expect(p.onUnpin).toHaveBeenCalledWith('t1')
    fireEvent.click(pane.getByRole('button', { name: 'Stop session' }))
    expect(p.onStop).toHaveBeenCalledWith(p.panes[0])
  })

  it('unpins only the pane that was clicked', () => {
    const p = setup([owned('t1'), owned('t2')])
    fireEvent.click(within(panes()[1]).getByRole('button', { name: /Remove from split view/ }))
    expect(p.onUnpin).toHaveBeenCalledTimes(1)
    expect(p.onUnpin).toHaveBeenCalledWith('t2')
  })

  it('has no stop button for observed sessions and no terminal', () => {
    setup([observed('o1')])
    expect(screen.queryByRole('button', { name: 'Stop session' })).toBeNull()
    expect(screen.queryByTestId('terminal')).toBeNull()
    expect(screen.getByText(/Answer in your IDE terminal/)).toBeTruthy()
  })

  it('answers a permission request inside the pane', () => {
    const asking = owned('t2', {
      status: 'needs_permission',
      pending: { kind: 'permission', request_id: 'req-1', tool_name: 'Bash', summary: 'Bash: npm install' },
    })
    const p = setup([owned('t1'), asking])
    expect(within(panes()[0]).queryByRole('button', { name: 'Allow' })).toBeNull()
    fireEvent.click(within(panes()[1]).getByRole('button', { name: 'Allow' }))
    expect(p.onAnswer).toHaveBeenCalledWith(asking, 'allow', undefined)
  })

  it('offers unpinned sessions to add, and blocks adding at the limit with a reason', () => {
    const other = observed('other1')
    const p = setup([owned('t1')], [other])
    fireEvent.click(screen.getByRole('button', { name: /Add to split view: other1/ }))
    expect(p.onPin).toHaveBeenCalledWith('other1')
    cleanup()

    setup([owned('a'), owned('b'), owned('c'), owned('d')], [other])
    const add = screen.getByRole('button', { name: /Add to split view: other1/ }) as HTMLButtonElement
    expect(add.disabled).toBe(true)
    expect(add.title).toMatch(/up to 4 sessions/)
  })

  it('warns when disconnected', () => {
    setup([owned('t1')], [], { connection: 'closed' })
    expect(screen.getByRole('status').textContent).toMatch(/input is paused/)
  })
})
