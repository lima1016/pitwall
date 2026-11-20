import { act, cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { setToken } from '../api/client.ts'
import type { ModelUsage, ProjectSummary, ProjectUsage, Session } from '../api/types.ts'
import { useLang } from '../i18n/index.ts'
import { Dashboard } from './Dashboard.tsx'

afterEach(() => {
  cleanup()
  setToken('')
  vi.unstubAllGlobals()
})
beforeEach(() => {
  useLang.getState().setLang('en')
  setToken('tok')
})

const projects: ProjectSummary[] = [
  { id: 'p1', name: 'app', path: 'C:/work/app', session_count: 0, waiting_count: 0 },
  { id: 'p2', name: 'api', path: 'C:/work/api', session_count: 0, waiting_count: 0 },
]

const session = (id: string, project_id: string | null, status: Session['status']) =>
  ({ id, project_id, status, origin: { kind: 'observed' } }) as Session

const model = (name: string, cost: number, over: Partial<ModelUsage> = {}): ModelUsage => ({
  model: name,
  input_tokens: 0,
  output_tokens: 0,
  thinking_tokens: 0,
  cache_read_tokens: 0,
  cache_creation_tokens: 0,
  cost_usd: cost,
  ...over,
})

const usage = (total: number, by_model: ModelUsage[] = []): ProjectUsage => ({
  total_cost_usd: total,
  by_model,
  sessions: [],
})

function json(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
}

/** 프로젝트 id별 응답을 돌려주는 fetch. 값이 Response면 그대로, 아니면 200 JSON */
function stubUsage(byProject: Record<string, ProjectUsage | Response>) {
  const fetchMock = vi.fn((path: string) => {
    const id = /\/api\/projects\/([^/]+)\/usage/.exec(path)?.[1] ?? ''
    const r = byProject[id]
    return Promise.resolve(r instanceof Response ? r : json(200, r))
  })
  vi.stubGlobal('fetch', fetchMock)
  return fetchMock
}

const card = (name: string) => screen.getByRole('article', { name })

describe('Dashboard', () => {
  it('shows a loading state, then per-project and total costs', async () => {
    stubUsage({
      p1: usage(1234.5, [model('claude-opus', 1000), model('claude-sonnet', 234.5)]),
      p2: usage(0.25),
    })
    render(<Dashboard projects={projects} sessions={[]} />)
    expect(within(card('app')).getByText('Loading…')).toBeTruthy()

    expect((await screen.findByTestId('dashboard-total')).textContent).toBe('$1,234.75')
    expect(within(card('app')).getByTestId('project-cost').textContent).toBe('$1,234.50')
    expect(within(card('api')).getByTestId('project-cost').textContent).toBe('$0.25')
    expect(within(card('app')).getByText('claude-opus')).toBeTruthy()
    expect(within(card('app')).getByText('$1,000.00')).toBeTruthy()
  })

  it('counts session states overall and per project', async () => {
    stubUsage({ p1: usage(0), p2: usage(0) })
    render(
      <Dashboard
        projects={projects}
        sessions={[
          session('a', 'p1', 'needs_permission'),
          session('b', 'p1', 'working'),
          session('c', 'p1', 'idle'),
          session('d', 'p2', 'working'),
          session('e', null, 'needs_input'),
        ]}
      />,
    )
    await screen.findByTestId('dashboard-total')
    expect(screen.getByTestId('summary-waiting').textContent).toBe('2')
    expect(screen.getByTestId('summary-working').textContent).toBe('2')
    expect(screen.getByTestId('summary-done').textContent).toBe('1')
    const app = within(card('app'))
    expect(app.getByTestId('waiting').textContent).toBe('1')
    expect(app.getByTestId('working').textContent).toBe('1')
    expect(app.getByTestId('done').textContent).toBe('1')
    expect(within(card('api')).getByTestId('working').textContent).toBe('1')
  })

  it('treats an empty result as zero, not as an error', async () => {
    stubUsage({ p1: usage(0), p2: usage(0) })
    render(<Dashboard projects={projects} sessions={[]} />)
    expect((await screen.findByTestId('dashboard-total')).textContent).toBe('$0.00')
    expect(within(card('app')).getByText('No usage recorded yet.')).toBeTruthy()
    expect(screen.queryByRole('alert')).toBeNull()
  })

  it('shows only the top three models and counts the rest', async () => {
    stubUsage({
      p1: usage(10, [model('m1', 5), model('m2', 3), model('m3', 1.5), model('m4', 0.4), model('m5', 0.1)]),
      p2: usage(0),
    })
    render(<Dashboard projects={projects} sessions={[]} />)
    await screen.findByTestId('dashboard-total')
    const app = within(card('app'))
    expect(app.getByText('m3')).toBeTruthy()
    expect(app.queryByText('m4')).toBeNull()
    expect(app.getByText('+2 more')).toBeTruthy()
  })

  describe('model detail in the card', () => {
    const many = () =>
      stubUsage({
        p1: usage(10, [
          model('claude-opus', 5, { input_tokens: 1234567, output_tokens: 2000, cache_read_tokens: 30000, cache_creation_tokens: 4567 }),
          model('m2', 3),
          model('m3', 1.5),
          model('m4-hidden', 0.4, { input_tokens: 99 }),
          model('m5', 0.1),
        ]),
        p2: usage(0),
      })

    it('is collapsed by default and draws no detail table', async () => {
      many()
      render(<Dashboard projects={projects} sessions={[]} />)
      await screen.findByTestId('dashboard-total')
      const toggle = within(card('app')).getByRole('button', { name: 'Model details' })
      expect(toggle.getAttribute('aria-expanded')).toBe('false')
      expect(within(card('app')).queryByRole('table', { name: 'Model details' })).toBeNull()
      expect(within(card('app')).queryByText('m4-hidden')).toBeNull()
    })

    it('lists every model with tokens and cost once expanded', async () => {
      many()
      render(<Dashboard projects={projects} sessions={[]} />)
      await screen.findByTestId('dashboard-total')
      const app = within(card('app'))
      fireEvent.click(app.getByRole('button', { name: 'Model details' }))
      expect(app.getByRole('button', { name: 'Model details' }).getAttribute('aria-expanded')).toBe('true')
      const table = app.getByRole('table', { name: 'Model details' })
      const rows = within(table).getAllByRole('row').slice(1) // 머리글 줄 제외
      expect(rows).toHaveLength(5)
      expect(within(table).getByText('m4-hidden')).toBeTruthy()
      const first = rows[0].textContent ?? ''
      expect(first).toContain('claude-opus')
      for (const n of ['1,234,567', '2,000', '30,000', '4,567', '$5.00']) expect(first).toContain(n)
      fireEvent.click(app.getByRole('button', { name: 'Model details' }))
      expect(app.queryByRole('table', { name: 'Model details' })).toBeNull()
    })

    it('has no toggle when the project has no models', async () => {
      stubUsage({ p1: usage(0), p2: usage(0) })
      render(<Dashboard projects={projects} sessions={[]} />)
      await screen.findByTestId('dashboard-total')
      expect(within(card('app')).queryByRole('button', { name: 'Model details' })).toBeNull()
    })
  })

  describe('usage by model across projects', () => {
    const stubTwo = () =>
      stubUsage({
        p1: usage(6, [
          model('claude-opus', 4, { input_tokens: 100, output_tokens: 50 }),
          model('claude-sonnet', 2, { input_tokens: 1000, cache_read_tokens: 3000 }),
        ]),
        p2: usage(5, [
          model('claude-opus', 1, { output_tokens: 50, cache_creation_tokens: 100 }),
          model('claude-haiku', 0.5, { input_tokens: 10 }),
        ]),
      })

    it('merges same-named models across projects and ranks them by cost', async () => {
      stubTwo()
      render(<Dashboard projects={projects} sessions={[]} />)
      const list = await screen.findByRole('list', { name: 'Model cost' })
      expect(within(list).getAllByRole('listitem').map((li) => li.textContent)).toEqual([
        'claude-opus$5.00',
        'claude-sonnet$2.00',
        'claude-haiku$0.50',
      ])
      expect([...list.querySelectorAll('rect[data-bar]')].map((r) => Number(r.getAttribute('width')))).toEqual([100, 40, 10])
    })

    it('ranks models by total tokens (input+output+cache) in a second chart', async () => {
      stubTwo()
      render(<Dashboard projects={projects} sessions={[]} />)
      const list = await screen.findByRole('list', { name: 'Model tokens' })
      // opus 100+50+50+100=300, sonnet 1000+3000=4000, haiku 10
      expect(within(list).getAllByRole('listitem').map((li) => li.textContent)).toEqual([
        'claude-sonnet4,000',
        'claude-opus300',
        'claude-haiku10',
      ])
    })

    it('is hidden when no model has usage', async () => {
      stubUsage({ p1: usage(0), p2: usage(0) })
      render(<Dashboard projects={projects} sessions={[]} />)
      await screen.findByTestId('dashboard-total')
      expect(screen.queryByRole('list', { name: 'Model cost' })).toBeNull()
      expect(screen.queryByRole('list', { name: 'Model tokens' })).toBeNull()
    })

    it('leaves failed projects out of the merge', async () => {
      stubUsage({ p1: usage(2, [model('claude-opus', 2, { input_tokens: 5 })]), p2: json(500, { error: 'x' }) })
      render(<Dashboard projects={projects} sessions={[]} />)
      const list = await screen.findByRole('list', { name: 'Model cost' })
      expect(within(list).getAllByRole('listitem')).toHaveLength(1)
    })
  })

  it('formats token totals with thousands separators', async () => {
    stubUsage({
      p1: usage(1, [
        model('m1', 1, { input_tokens: 1000000, output_tokens: 200000, cache_read_tokens: 30000, cache_creation_tokens: 4567 }),
        model('m2', 0.5, { input_tokens: 234567 }),
      ]),
      p2: usage(0),
    })
    render(<Dashboard projects={projects} sessions={[]} />)
    await screen.findByTestId('dashboard-total')
    const text = within(card('app')).getByTestId('project-tokens').textContent
    expect(text).toContain('1,234,567')
    expect(text).toContain('200,000')
    expect(text).toContain('30,000')
    expect(text).toContain('4,567')
  })

  it('labels cost as an API equivalent and shows token totals in the summary', async () => {
    stubUsage({
      p1: usage(1, [model('m1', 1, { input_tokens: 1000, output_tokens: 500 })]),
      p2: usage(0, [model('m2', 0, { input_tokens: 24 })]),
    })
    render(<Dashboard projects={projects} sessions={[]} />)
    await screen.findByTestId('dashboard-total')
    expect(screen.getAllByText('(API equivalent, for reference)').length).toBeGreaterThan(0)
    const tokens = screen.getByTestId('dashboard-tokens').textContent
    expect(tokens).toContain('1,024')
    expect(tokens).toContain('500')
  })

  it('shows a failed project on its card and leaves it out of the total', async () => {
    stubUsage({ p1: usage(2), p2: json(500, { error: 'disk on fire' }) })
    render(<Dashboard projects={projects} sessions={[]} />)
    expect((await screen.findByTestId('dashboard-total')).textContent).toBe('$2.00')
    expect(within(card('api')).getByRole('alert').textContent).toBe('Could not load usage: disk on fire')
    expect(within(card('app')).getByTestId('project-cost').textContent).toBe('$2.00')
    expect(screen.getByText(/left out of the total/)).toBeTruthy()
  })

  it('reloads every project with the refresh button', async () => {
    const fetchMock = stubUsage({ p1: usage(1), p2: usage(2) })
    render(<Dashboard projects={projects} sessions={[]} />)
    await screen.findByTestId('dashboard-total')
    expect(fetchMock).toHaveBeenCalledTimes(2)
    fireEvent.click(screen.getByRole('button', { name: 'Refresh' }))
    await act(async () => {})
    await vi.waitFor(() => expect(fetchMock).toHaveBeenCalledTimes(4))
  })

  describe('charts', () => {
    const widths = (root: Element, selector: string) =>
      [...root.querySelectorAll(selector)].map((r) => Number(r.getAttribute('width')))

    it('draws session states as a stacked bar next to the counters', async () => {
      stubUsage({ p1: usage(0), p2: usage(0) })
      render(
        <Dashboard
          projects={projects}
          sessions={[
            session('a', 'p1', 'needs_permission'),
            session('b', 'p1', 'working'),
            session('c', 'p1', 'idle'),
            session('d', 'p2', 'working'),
            session('e', null, 'needs_input'),
          ]}
        />,
      )
      await screen.findByTestId('dashboard-total')
      const bar = screen.getByRole('img', { name: 'Session states: 2 Needs you, 2 Working, 1 Done' })
      expect(widths(bar, 'rect[data-key]')).toEqual([40, 40, 20])
      // 기존 상태 색 변수를 쓴다
      expect([...bar.querySelectorAll('rect[data-key]')].map((r) => r.getAttribute('fill'))).toEqual([
        'var(--hot)',
        'var(--accent)',
        'var(--ok)',
      ])
    })

    it('skips the state bar when there are no sessions', async () => {
      stubUsage({ p1: usage(0), p2: usage(0) })
      render(<Dashboard projects={projects} sessions={[]} />)
      await screen.findByTestId('dashboard-total')
      expect(screen.queryByRole('img', { name: /^Session states/ })).toBeNull()
    })

    it('compares cost per project: biggest first with the longest bar', async () => {
      stubUsage({ p1: usage(2), p2: usage(8) })
      render(<Dashboard projects={projects} sessions={[]} />)
      const list = await screen.findByRole('list', { name: 'Cost by project' })
      const items = within(list).getAllByRole('listitem')
      expect(items.map((li) => li.textContent)).toEqual(['api$8.00', 'app$2.00'])
      expect(widths(list, 'rect[data-bar]')).toEqual([100, 25])
    })

    it('leaves loading and failed projects out of the cost chart', async () => {
      stubUsage({ p1: usage(2), p2: json(500, { error: 'nope' }) })
      render(<Dashboard projects={projects} sessions={[]} />)
      const list = await screen.findByRole('list', { name: 'Cost by project' })
      expect(within(list).getAllByRole('listitem')).toHaveLength(1)
      expect(within(list).queryByText('api')).toBeNull()
    })

    it('shows no cost chart before anything has loaded', () => {
      stubUsage({ p1: usage(1), p2: usage(1) })
      render(<Dashboard projects={projects} sessions={[]} />)
      expect(screen.queryByRole('list', { name: 'Cost by project' })).toBeNull()
    })

    it('shows model cost shares as a stacked bar in the card, merging the tail into Other', async () => {
      stubUsage({
        p1: usage(10, [model('m1', 5), model('m2', 3), model('m3', 1.5), model('m4', 0.4), model('m5', 0.1)]),
        p2: usage(0),
      })
      render(<Dashboard projects={projects} sessions={[]} />)
      await screen.findByTestId('dashboard-total')
      const bar = within(card('app')).getByRole('img', { name: /^Cost by model/ })
      expect(widths(bar, 'rect[data-key]')).toEqual([50, 30, 15, 5])
      expect(bar.getAttribute('aria-label')).toContain('m1 $5.00 (50%)')
      expect(bar.getAttribute('aria-label')).toContain('Other $0.50 (5%)')
      // 표는 범례로 남는다
      expect(within(card('app')).getByText('m3')).toBeTruthy()
    })

    it('has no model bar when every model cost is zero', async () => {
      stubUsage({ p1: usage(0, [model('m1', 0, { input_tokens: 5 })]), p2: usage(0) })
      render(<Dashboard projects={projects} sessions={[]} />)
      await screen.findByTestId('dashboard-total')
      expect(within(card('app')).queryByRole('img', { name: /^Cost by model/ })).toBeNull()
    })
  })

  it('asks for a project folder when none are registered', () => {
    const fetchMock = stubUsage({})
    render(<Dashboard projects={[]} sessions={[session('a', null, 'working')]} />)
    expect(screen.getByText(/No projects yet/)).toBeTruthy()
    expect(screen.getByTestId('dashboard-total').textContent).toBe('$0.00')
    expect(screen.getByTestId('summary-working').textContent).toBe('1')
    expect(fetchMock).not.toHaveBeenCalled()
  })
})
