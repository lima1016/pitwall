import { useEffect, useState } from 'react'
import { api } from '../api/client.ts'
import type { ProjectSummary, ProjectUsage, Session } from '../api/types.ts'
import { formatTokens, formatUsd } from '../format.ts'
import { useT } from '../i18n/index.ts'
import { countByGroup } from '../session.ts'
import { SERIES_COLORS } from './chartColors.ts'
import { BarList, StackedBar, type BarRow, type Segment } from './charts.tsx'
import { EmptyState } from './EmptyState.tsx'
import { Icon } from './Icon.tsx'

/** 카드에 보여 주는 모델 수. 나머지는 "외 N개" (막대에서는 "기타" 한 칸) */
const TOP_MODELS = 3
/** 막대에서 상위 모델이 아닌 나머지를 합친 칸의 key. 모델 이름과 겹치지 않게 한다 */
const OTHER_KEY = '\u0000other'

type Loaded =
  | { state: 'loading' }
  | { state: 'ok'; usage: ProjectUsage }
  | { state: 'error'; message: string }

/**
 * 프로젝트마다 `GET /api/projects/:id/usage`를 불러 모은다 (집계 전용 API는 없다, DESIGN.md 8장).
 * 프로젝트 목록이 바뀌거나 reload를 부르면 다시 읽고, 늦게 온 옛 응답은 버린다.
 */
function useUsages(projects: ProjectSummary[]) {
  const [tick, setTick] = useState(0)
  const [results, setResults] = useState<{ key: string; data: Record<string, Loaded> }>({ key: '', data: {} })
  // 프로젝트 이름이나 세션 수가 바뀌어도 다시 부르지 않도록 id 목록으로만 판단한다
  const requestKey = `${tick}|${projects.map((p) => p.id).join('\n')}`

  useEffect(() => {
    let cancelled = false
    const put = (id: string, value: Loaded) => {
      if (cancelled) return
      setResults((prev) => ({ key: requestKey, data: { ...(prev.key === requestKey ? prev.data : {}), [id]: value } }))
    }
    for (const id of requestKey.split('|')[1].split('\n').filter(Boolean)) {
      api.usage(id).then(
        (usage) => put(id, { state: 'ok', usage }),
        (e: unknown) => put(id, { state: 'error', message: e instanceof Error ? e.message : String(e) }),
      )
    }
    return () => {
      cancelled = true
    }
  }, [requestKey])

  // 이번 요청의 응답이 아직 없는 프로젝트는 비어 있고, 화면에서는 "불러오는 중"이 된다
  const byProject = results.key === requestKey ? results.data : {}
  return { byProject, reload: () => setTick((n) => n + 1) }
}

const sum = (xs: number[]) => xs.reduce((a, b) => a + b, 0)

type Model = ProjectUsage['by_model'][number]
/** 토큰 종류별 합계. 비용과 같은 비중으로 보여 준다 */
const tokenTotals = (models: Model[]) => ({
  input: sum(models.map((m) => m.input_tokens)),
  output: sum(models.map((m) => m.output_tokens)),
  cacheRead: sum(models.map((m) => m.cache_read_tokens)),
  cacheWrite: sum(models.map((m) => m.cache_creation_tokens)),
})
type TokenTotals = ReturnType<typeof tokenTotals>

/** 비용이 API 환산값이라는 안내. 정액제 사용자의 실제 청구액이 아니다 (DESIGN.md 8장) */
function CostNote() {
  const t = useT()
  return (
    <span className="cost-note" title={t('dashboard.costNoteTip')}>
      <Icon name="info" size={12} />
      {t('dashboard.costNote')}
    </span>
  )
}

/** 패널: 제목 표시줄 + 내용 영역. Grafana식 모니터링 보드의 기본 단위 (DESIGN.md 8장) */
function Panel({
  title,
  className = '',
  children,
  ...rest
}: {
  title?: React.ReactNode
  className?: string
  children: React.ReactNode
  role?: string
  'aria-label'?: string
}) {
  return (
    <div className={`panel ${className}`} {...rest}>
      {title && <div className="panel-head">{title}</div>}
      <div className="panel-body">{children}</div>
    </div>
  )
}

/** 큰 숫자 하나를 담는 독립 타일. 라벨은 숫자 아래에 보인다 */
function StatTile({ label, children }: { label: React.ReactNode; children: React.ReactNode }) {
  return (
    <div className="panel stat-tile">
      <div className="stat-value">{children}</div>
      <div className="stat-label">{label}</div>
    </div>
  )
}

function TokenStats({ totals, testId, mini = false }: { totals: TokenTotals; testId?: string; mini?: boolean }) {
  const t = useT()
  const cells: [string, number][] = [
    [t('dashboard.tokenInput'), totals.input],
    [t('dashboard.tokenOutput'), totals.output],
    [t('dashboard.tokenCacheRead'), totals.cacheRead],
    [t('dashboard.tokenCacheWrite'), totals.cacheWrite],
  ]
  return (
    <dl className={`token-stats ${mini ? 'mini' : 'stat-row cols-4'}`} data-testid={testId} aria-label={t('dashboard.tokens')}>
      {cells.map(([label, value]) => (
        <div key={label} className={mini ? 'token-stat mini-tile' : 'token-stat panel stat-tile'}>
          <dt className="stat-label">{label}</dt>
          <dd className="stat-value">{formatTokens(value)}</dd>
        </div>
      ))}
    </dl>
  )
}

/** 보드 대신 보이는 전체 프로젝트 사용량/비용 화면 (DESIGN.md 8장) */
export function Dashboard({ projects, sessions }: { projects: ProjectSummary[]; sessions: Session[] }) {
  const t = useT()
  const { byProject, reload } = useUsages(projects)
  const all = countByGroup(sessions)

  const loaded = projects.flatMap((p) => {
    const l = byProject[p.id]
    return l?.state === 'ok' ? [l.usage] : []
  })
  const total = sum(loaded.map((u) => u.total_cost_usd))
  const totalTokens = tokenTotals(loaded.flatMap((u) => u.by_model))
  const anyFailed = projects.some((p) => byProject[p.id]?.state === 'error')

  // 프로젝트별 비용 비교: 불러온 프로젝트만, 비용이 큰 순 (같으면 목록 순서 유지)
  const costRows: BarRow[] = projects
    .flatMap((p) => {
      const l = byProject[p.id]
      return l?.state === 'ok' ? [{ key: p.id, label: p.name, value: l.usage.total_cost_usd }] : []
    })
    .sort((a, b) => b.value - a.value)
    .map((r) => ({ ...r, valueLabel: formatUsd(r.value) }))

  const stateSegments: Segment[] = [
    { key: 'waiting', label: t('top.waiting'), value: all.waiting, color: 'var(--hot)' },
    { key: 'working', label: t('top.working'), value: all.working, color: 'var(--accent)' },
    { key: 'done', label: t('top.done'), value: all.done, color: 'var(--ok)' },
  ]
  const stateTotal = all.waiting + all.working + all.done
  const stateLabel = `${t('dashboard.statusChart')}: ${stateSegments.map((s) => `${s.value} ${s.label}`).join(', ')}`

  return (
    <section className="dashboard" aria-label={t('dashboard.title')}>
      <div className="dash-head">
        <h2 className="dash-title">{t('dashboard.title')}</h2>
        <button type="button" className="secondary" onClick={reload}>
          {t('dashboard.refresh')}
        </button>
      </div>
      <div className="stat-grid">
        <StatTile
          label={
            <>
              {t('dashboard.totalCost')}
              <CostNote />
            </>
          }
        >
          <strong data-testid="dashboard-total">{formatUsd(total)}</strong>
        </StatTile>
        <dl className="stat-row cols-3">
          <div className={all.waiting > 0 ? 'panel stat-tile hot' : 'panel stat-tile'}>
            <dt className="stat-label">{t('top.waiting')}</dt>
            <dd className="stat-value" data-testid="summary-waiting">
              {all.waiting}
            </dd>
          </div>
          <div className="panel stat-tile">
            <dt className="stat-label">{t('top.working')}</dt>
            <dd className="stat-value" data-testid="summary-working">
              {all.working}
            </dd>
          </div>
          <div className="panel stat-tile">
            <dt className="stat-label">{t('top.done')}</dt>
            <dd className="stat-value" data-testid="summary-done">
              {all.done}
            </dd>
          </div>
        </dl>
      </div>
      <div className="dash-section-label">{t('dashboard.totalTokens')}</div>
      <TokenStats totals={totalTokens} testId="dashboard-tokens" />
      {stateTotal > 0 && (
        <Panel title={t('dashboard.statusChart')}>
          <StackedBar segments={stateSegments} ariaLabel={stateLabel} height={12} />
          <ul className="legend">
            {stateSegments.map((s) => (
              <li key={s.key}>
                <span className="swatch" style={{ background: s.color }} aria-hidden="true" />
                {s.label} <strong>{s.value}</strong>
              </li>
            ))}
          </ul>
        </Panel>
      )}
      {anyFailed && <p className="muted">{t('dashboard.partial')}</p>}
      <ModelOverview models={loaded.flatMap((u) => u.by_model)} />
      {costRows.length > 0 && (
        <Panel
          title={
            <>
              {t('dashboard.byProject')}
              <CostNote />
            </>
          }
        >
          <BarList rows={costRows} ariaLabel={t('dashboard.byProject')} />
        </Panel>
      )}
      {projects.length === 0 ? (
        <EmptyState icon="folder" title={t('dashboard.empty.title')} description={t('dashboard.empty')} />
      ) : (
        <div className="dash-grid">
          {projects.map((p) => (
            <ProjectCard
              key={p.id}
              project={p}
              counts={countByGroup(sessions.filter((s) => s.project_id === p.id))}
              loaded={byProject[p.id] ?? { state: 'loading' }}
            />
          ))}
        </div>
      )}
    </section>
  )
}

function ProjectCard({
  project,
  counts,
  loaded,
}: {
  project: ProjectSummary
  counts: ReturnType<typeof countByGroup>
  loaded: Loaded
}) {
  const t = useT()
  return (
    <article className="panel dash-card" aria-label={project.name}>
      <header className="dash-card-head">
        <h3 className="dash-card-title" title={project.path}>
          {project.name}
        </h3>
        {loaded.state === 'ok' && (
          <strong className="dash-cost" data-testid="project-cost" title={t('dashboard.costNoteTip')}>
            {formatUsd(loaded.usage.total_cost_usd)}
          </strong>
        )}
      </header>
      <div className="panel-body dash-card-body">
        <dl className="token-stats mini status-tiles">
          <div className={counts.waiting > 0 ? 'mini-tile hot' : 'mini-tile'}>
            <dt className="stat-label">{t('top.waiting')}</dt>
            <dd className="stat-value" data-testid="waiting">
              {counts.waiting}
            </dd>
          </div>
          <div className="mini-tile">
            <dt className="stat-label">{t('top.working')}</dt>
            <dd className="stat-value" data-testid="working">
              {counts.working}
            </dd>
          </div>
          <div className="mini-tile">
            <dt className="stat-label">{t('top.done')}</dt>
            <dd className="stat-value" data-testid="done">
              {counts.done}
            </dd>
          </div>
        </dl>
        {loaded.state === 'loading' && <p className="muted">{t('dashboard.loading')}</p>}
        {loaded.state === 'error' && (
          <p className="error" role="alert">
            {t('dashboard.failed', { message: loaded.message })}
          </p>
        )}
        {loaded.state === 'ok' && <UsageDetail usage={loaded.usage} />}
      </div>
    </article>
  )
}

function UsageDetail({ usage }: { usage: ProjectUsage }) {
  const t = useT()
  if (usage.by_model.length === 0) {
    return <EmptyState icon="bar-chart" title={t('dashboard.noUsage')} description={t('dashboard.noUsageHint')} compact />
  }
  const top = usage.by_model.slice(0, TOP_MODELS)
  const rest = usage.by_model.length - top.length
  // 모델별 비용 비율: 상위 모델은 각자 색, 나머지는 "기타" 한 칸으로 합친다
  const otherCost = sum(usage.by_model.slice(TOP_MODELS).map((m) => m.cost_usd))
  const modelSegments: Segment[] = [
    ...top.map((m, i) => ({ key: m.model, label: m.model, value: m.cost_usd, color: SERIES_COLORS[i] })),
    ...(rest > 0
      ? [{ key: OTHER_KEY, label: t('dashboard.otherModels'), value: otherCost, color: SERIES_COLORS[TOP_MODELS] }]
      : []),
  ]
  const modelTotal = sum(modelSegments.map((s) => s.value))
  const modelLabel = `${t('dashboard.models')}: ${modelSegments
    .map((s) => `${s.label} ${formatUsd(s.value)} (${Math.round((s.value / modelTotal) * 100)}%)`)
    .join(', ')}`
  return (
    <>
      <TokenStats totals={tokenTotals(usage.by_model)} testId="project-tokens" mini />
      <div className="dash-subhead dash-divider">
        {t('dashboard.models')}
        <CostNote />
      </div>
      {modelTotal > 0 && <StackedBar segments={modelSegments} ariaLabel={modelLabel} height={12} />}
      <table className="dash-models" aria-label={t('dashboard.models')}>
        <tbody>
          {top.map((m, i) => (
            <tr key={m.model}>
              <th scope="row">
                <span className="swatch" style={{ background: SERIES_COLORS[i] }} aria-hidden="true" />
                {m.model}
              </th>
              <td>{formatUsd(m.cost_usd)}</td>
            </tr>
          ))}
        </tbody>
      </table>
      {rest > 0 && (
        <p className="muted">
          <span className="swatch" style={{ background: SERIES_COLORS[TOP_MODELS] }} aria-hidden="true" />
          {t('dashboard.moreModels', { count: String(rest) })}
        </p>
      )}
      <ModelDetails models={usage.by_model} />
    </>
  )
}

/** 카드 안의 접이식 표: 모든 모델의 토큰 종류별 사용량과 비용. 접혀 있으면 그리지 않는다 */
function ModelDetails({ models }: { models: Model[] }) {
  const t = useT()
  const [open, setOpen] = useState(false)
  return (
    <div className="model-details">
      <button type="button" className="secondary" aria-expanded={open} onClick={() => setOpen((v) => !v)}>
        {t('dashboard.modelDetails')}
      </button>
      {open && (
        <table className="dash-models model-detail-table" aria-label={t('dashboard.modelDetails')}>
          <thead>
            <tr>
              <th scope="col">{t('dashboard.modelCol')}</th>
              <th scope="col">{t('dashboard.tokenInput')}</th>
              <th scope="col">{t('dashboard.tokenOutput')}</th>
              <th scope="col">{t('dashboard.tokenCacheRead')}</th>
              <th scope="col">{t('dashboard.tokenCacheWrite')}</th>
              <th scope="col">{t('dashboard.costCol')}</th>
            </tr>
          </thead>
          <tbody>
            {models.map((m) => (
              <tr key={m.model}>
                <th scope="row" title={m.model}>
                  {m.model}
                </th>
                <td>{formatTokens(m.input_tokens)}</td>
                <td>{formatTokens(m.output_tokens)}</td>
                <td>{formatTokens(m.cache_read_tokens)}</td>
                <td>{formatTokens(m.cache_creation_tokens)}</td>
                <td>{formatUsd(m.cost_usd)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
    </div>
  )
}

/** 같은 이름의 모델을 프로젝트를 가로질러 합산한다. thinking은 출력에 포함 여부가 미확인이라 총 토큰에서 뺀다 */
function mergeModels(models: Model[]) {
  const byName = new Map<string, { model: string; cost: number; tokens: number }>()
  for (const m of models) {
    const cur = byName.get(m.model) ?? { model: m.model, cost: 0, tokens: 0 }
    cur.cost += m.cost_usd
    cur.tokens += m.input_tokens + m.output_tokens + m.cache_read_tokens + m.cache_creation_tokens
    byName.set(m.model, cur)
  }
  return [...byName.values()]
}

/** 대시보드 상단: 전 프로젝트 합산 모델별 비용·토큰 막대 */
function ModelOverview({ models }: { models: Model[] }) {
  const t = useT()
  const merged = mergeModels(models)
  if (merged.length === 0) return null
  const rows = (pick: (m: (typeof merged)[number]) => number, fmt: (n: number) => string): BarRow[] =>
    merged
      .map((m) => ({ key: m.model, label: m.model, value: pick(m), valueLabel: fmt(pick(m)) }))
      .sort((a, b) => b.value - a.value)
  return (
    <Panel title={t('dashboard.modelUsage')} aria-label={t('dashboard.modelUsage')} role="group">
      <div className="chart-pair">
        <div className="chart-block">
          <div className="chart-title">
            {t('dashboard.modelCostChart')}
            <CostNote />
          </div>
          <BarList rows={rows((m) => m.cost, formatUsd)} ariaLabel={t('dashboard.modelCostChart')} />
        </div>
        <div className="chart-block">
          <div className="chart-title">
            {t('dashboard.modelTokenChart')}
            <span className="cost-note">({t('dashboard.modelTokenHint')})</span>
          </div>
          <BarList rows={rows((m) => m.tokens, formatTokens)} ariaLabel={t('dashboard.modelTokenChart')} />
        </div>
      </div>
    </Panel>
  )
}
